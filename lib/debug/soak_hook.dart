import 'dart:async';
import 'dart:convert';
import 'dart:typed_data' show BytesBuilder, Uint8List;
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:veil_flutter/veil_flutter.dart' as veil;

import '../core/ids.dart';
import '../core/continuous_elapsed_clock.dart';
import '../core/diagnostic_journal.dart';
import 'build_identity.dart';
import '../crypto/blake3.dart';
import '../data/node/embedded_node.dart';
import '../core/log.dart';
import '../core/posix_file_facts.dart' show posixChmod;
import '../data/runtime_dir_sweep.dart' show sweepStaleRuntimeDirs;
import '../data/serve_source.dart';
import '../data/veil_stack.dart'
    show
        claimRuntimeDirUnder,
        adoptCeremonyDocument,
        DocumentRevocation,
        RealVeilStack,
        TombstonedDeviceException;
import '../data/transport/bootstrap_invite.dart';
import '../data/node/network_flavor.dart';
import '../data/node/identity_config_fields.dart';
import '../data/transport/device_link_invite.dart';
import '../data/node/sovereign_identity_material.dart'
    show
        decodeSovereignIdentity,
        kDeviceSigKeyIdxFile,
        kIdentityDocumentFile,
        kInstanceIdFile,
        kMasterConfigSetting,
        readSovereignMaterial;
import '../data/storage/storage.dart'
    show OutboxFrame, Storage, kIdentityOriginSetting;
import '../data/storage/storage_write_census.dart';
import 'package:veil_media/veil_media.dart';

import '../state/thumbnail.dart' show makeRgbaThumbB64, makeInlineImageB64;
import '../domain/clear_policy.dart';
import '../domain/clear_request.dart';
import '../domain/event.dart';
import '../domain/group_message.dart' show GroupMessage, MediaObject;

import '../data/transport/veil_flutter_transport.dart';
import '../data/transport/wire_envelope.dart';
import '../domain/call_signal.dart';
import '../domain/call.dart' show CallEndOrigin;
import '../domain/chat.dart';
import '../domain/content_manifest.dart' show ContentManifest;
import '../domain/device_sync.dart';
import '../domain/group.dart';
import '../domain/space_channel.dart';
import '../domain/space_moderation.dart';
import '../domain/space_retention.dart';
import '../domain/group_policy.dart';
import '../domain/p2p_policy.dart';
import '../domain/peer_authorization.dart';
import '../state/group_crypto.dart';
import '../domain/device_link.dart';
import '../state/group_service_providers.dart';
import '../state/group_call_service.dart';
import '../routing/router.dart';
import '../domain/call_log.dart';
import '../domain/cloud.dart';
import '../domain/cloud_capability.dart';
import '../domain/cloud_collection_crdt.dart';
import '../domain/cloud_rich_text_crdt.dart';
import '../domain/cloud_document.dart';
import '../state/api_server.dart';
import '../state/app_controller.dart';
import '../state/device_silence.dart';
import '../state/call_log.dart';
import '../state/call_service.dart';
import '../state/call_slot.dart';
import 'native_media_trace.dart';
import '../state/cloud_service.dart';
import '../state/cloud_capability_service.dart';
import '../state/public_directory_providers.dart';
import '../state/cloud_document_providers.dart';
import '../state/cloud_document_replication_service.dart';
import '../state/device_delegation_health.dart'
    show delegationPublicationTimeProvider;
import '../state/device_settings_sync.dart';
import '../state/locale_controller.dart';
import '../state/reactions_visibility_controller.dart';
import '../state/signature_policy_controller.dart';
import '../state/mac_media_permissions.dart';
import '../state/messaging.dart';
import '../state/p2p_endpoint_service.dart';
import '../state/p2p_policy_controller.dart';
import '../state/nickname_peers.dart';
import '../state/veil_call_media.dart'
    show
        pullRemoteVideoFrameForDiagnostics,
        setActiveMediaBatchingForDiagnostics,
        setActiveVideoTargetForDiagnostics,
        repairActiveCallMediaForDiagnostics,
        observeActiveCallRoutesForDiagnostics,
        mirrorActiveCallAudioForDiagnostics;
import '../state/veil_group_call_media.dart';
import '../state/folder_sync_controller.dart';
import '../state/providers.dart';
import '../state/sticker_message.dart';
import '../state/sticker_store.dart';
import '../state/vnote_message.dart';
import '../state/vnote_record_controller.dart' show NativeVnoteRecorder;
import '../state/vnote_play_controller.dart';
import '../state/voice_message.dart';
import '../state/transcription_controller.dart';
import '../state/whisper_ffi.dart';
import '../state/voice_play_controller.dart';
import 'ui_driver.dart';

// Default-OFF (audit X-06). This hook answers commands that drive the whole
// app — unlock, send, and handing out the automation API token — over loopback
// HTTP. Release builds never contain it (`_hookBuildAllowed` excludes
// kReleaseMode and every use site is gated), so this is not a release-surface
// question. It is a STAND question: the debug builds that carry it run against
// real containers and real identities, on machines where any other local
// process could reach the port.
//
// It used to default ON, so that a `flutter build macos` which forgot the
// define could not silently compile the hook out — a stand launched from such
// a build looks exactly like "the node won't bootstrap". That failure mode is
// real, and it is addressed by [debugHookDisabledExplanation] rather than by
// leaving a full control plane on for everyone who builds in debug.
const _debugHookEnabled = bool.fromEnvironment('XVEIL_DEBUG_HOOK');

/// What to tell someone whose stand cannot reach the hook, or null when the
/// hook is on (or could never be present).
///
/// The silent-compile-out trap is what default-ON was protecting against, so
/// turning it off has to come with the diagnosis attached. `main` logs this
/// once at startup.
String? debugHookDisabledExplanation() {
  if (!_hookBuildAllowed || _debugHookEnabled) return null;
  return 'xVeil[debug-hook]: NOT listening — build with '
      '--dart-define=XVEIL_DEBUG_HOOK=true to enable it. (If a soak stand is '
      'polling /health and seeing nothing, this is why, not a node that '
      'failed to bootstrap.)';
}

/// Per-run secret every hook request must present as `?k=` or `X-Soak-Key`.
///
/// Regenerated on each start and never persisted anywhere but the key file
/// below, so a stale value from a previous run is useless and there is nothing
/// to leak between runs. Without it, ANY local process could drive the app and
/// ask for the automation API token — the hook's own commands are the
/// privilege, so a bearer secret is the whole gate.
String? _soakKey;

/// Where the stand reads the per-run key from. Beside the runtime dir, owner
/// readable only, replaced every start.
String soakKeyPath(String runtimeDir) => '$runtimeDir/soak.key';

/// Query parameters whose VALUE is a secret and must never reach a log.
///
/// `k` is the hook's own bearer key. The rest are the store password under the
/// spellings a driver might reach for. Redaction is keyed on the NAME rather
/// than on the endpoint for a reason worth stating: the request line is logged
/// before any handler runs, so an endpoint that refuses a `?password=` has
/// already lost — the value was in the dev-log ring that `/dev_log` serves by
/// the time the handler saw it. Refusing it at the endpoint (which `/compact`
/// now does) stops the habit; only this stops the leak. And the next endpoint
/// to take a secret will not remember to ask.
const Set<String> kSecretQueryParams = {
  'k',
  'password',
  'passphrase',
  'phrase',
  'pass',
  'secret',
  'token',
  'invite',
};

/// Whether a query parameter's value is a secret, case-insensitively.
bool isSecretQueryParam(String name) =>
    kSecretQueryParams.contains(name.toLowerCase());

/// Render [uri] for a log line with every secret parameter removed.
///
/// Whole-value replacement, not a prefix trim: a partial secret in a log is
/// still a partial secret, and `?k=` is accepted from the query precisely
/// because a stand driver cannot always set a header.
@visibleForTesting
String redactSecrets(Uri uri) {
  if (!uri.queryParameters.keys.any(isSecretQueryParam)) return uri.toString();
  return uri
      .replace(
        queryParameters: {
          for (final e in uri.queryParameters.entries)
            e.key: isSecretQueryParam(e.key) ? 'REDACTED' : e.value,
        },
      )
      .toString();
}

/// Constant-time compare. One guess per request is not a practical oracle, but
/// this is the kind of check that acquires a retry path later.
///
/// Exposed (not private) because the choke point that calls it lives inside a
/// widget the test build compiles out — `_debugHookEnabled` is a const `false`
/// there, so the server never starts and no test can drive a request through
/// it. The comparison is at least covered on its own; the wiring is
/// compile-checked and reasoned.
@visibleForTesting
bool soakKeyMatches(String? expected, String? presented) {
  if (expected == null || presented == null) return false;
  if (expected.isEmpty) return false;
  if (expected.length != presented.length) return false;
  var diff = 0;
  for (var i = 0; i < expected.length; i++) {
    diff |= expected.codeUnitAt(i) ^ presented.codeUnitAt(i);
  }
  return diff == 0;
}

bool _soakKeyMatches(String? presented) => soakKeyMatches(_soakKey, presented);
// Profile-build opt-in (default OFF): an AOT profile build behaves like
// production Dart, which debug builds cannot represent — the RTT-stall
// campaign needed /call_state measurements on AOT to separate app-runtime
// jank from the veil stack. Release builds stay hook-free unconditionally
// (kReleaseMode is excluded by [_hookBuildAllowed]); a profile build only
// gains the hook when BOTH defines opt in.
const _debugHookProfileOptIn = bool.fromEnvironment('XVEIL_DEBUG_HOOK_PROFILE');
// Every hook use site gates on this instead of raw [kDebugMode]. Debug =
// same behavior as before; profile = explicit double opt-in; release =
// always false, so the whole hook tree-shakes out of store builds.
const _hookBuildAllowed =
    kDebugMode || (kProfileMode && _debugHookProfileOptIn);
// 0 = "define absent" (a real hook port is never 0): fall through to the
// stand's per-platform convention — desktop 38765, phone 38766 — so an APK
// built without the PORT define no longer silently binds the desktop port
// (adb forward tcp:38766 then reaches nothing, which reads as a dead phone).
const _debugHookPortDefine = int.fromEnvironment('XVEIL_DEBUG_HOOK_PORT');
int get _debugHookPort => _debugHookPortDefine != 0
    ? _debugHookPortDefine
    : ((Platform.isAndroid || Platform.isIOS) ? 38766 : 38765);

/// Text accepted by the group-post debug hook. `text` is the documented
/// automation spelling used by the other send hooks; `body` remains accepted
/// for compatibility with the original G1 device-verify recipe.
@visibleForTesting
String groupPostHookText(Uri uri) {
  final q = uri.queryParameters;
  return q['text'] ?? q['body'] ?? '';
}

/// What `/folder_sync_add` answers — the REFUSAL included.
///
/// `addPair` returns why it would not take a folder: a root another local
/// account can write to, or one that overlaps a pair already mirrored. Neither
/// creates a pair. The hook used to await that answer, drop it, and reply
/// `{"ok": true, "id": ...}` regardless — so a stand went on believing it had a
/// pair that does not exist, and the first thing to actually fail was several
/// steps later and somewhere else. The UI caller had the same bug and it was
/// fixed there ([FolderSyncScreen]); this is the hook's copy of it.
///
/// The CODE, not a sentence: a stand asserts on `refused`, and the wording
/// belongs to the app's translations. Answered with `ok: false` at HTTP 200,
/// like the other refusals here — the request was well formed, the answer is
/// simply no.
@visibleForTesting
Map<String, Object?> folderSyncAddHookAnswer({
  required String id,
  required FolderSyncRefusal? refusal,
}) => refusal == null
    ? {'ok': true, 'id': id}
    : {
        'ok': false,
        'error': 'refused',
        'refused': refusal.code.name,
        if (refusal.path != null) 'path': refusal.path,
        if (refusal.detail != null) 'detail': refusal.detail,
      };

/// Submit a request using the same contact invite and Outbox admission as the
/// app. A bare peer ID still supports fixtures that already warmed discovery.
@visibleForTesting
Future<Map<String, Object?>> contactRequestHookAnswer({
  required Map<String, String> params,
  required Future<void> Function(BootstrapInvite) addContact,
  required Future<ContactRequestSubmission> Function(NodeId, String) submit,
}) async {
  final peerHex = params['peer'];
  final inviteText = params['invite'];
  if (peerHex == null && inviteText == null) {
    return {'ok': false, 'error': 'peer or invite required'};
  }
  final BootstrapInvite? invite;
  final NodeId peer;
  try {
    invite = inviteText == null ? null : BootstrapInvite.parse(inviteText);
    peer = peerHex == null ? invite!.nodeId : NodeId.fromHex(peerHex);
  } catch (error) {
    if (error is! FormatException && error is! ArgumentError) rethrow;
    return {'ok': false, 'error': 'invalid peer or invite'};
  }
  if (invite != null) {
    if (peer != invite.nodeId) {
      return {'ok': false, 'error': 'peer does not match invite'};
    }
    await addContact(invite);
  }
  final outcome = await submit(peer, params['text'] ?? 'hello');
  return {
    'ok': outcome.admitted,
    'submission': outcome.name,
    'deposited': outcome == ContactRequestSubmission.deposited,
  };
}

/// What one purge run managed to do (report17 XV17-L6).
///
/// The legs of a purge used to be a plain `await` chain, and the FIRST of them
/// is not supported at all in all-online: `storageProvider` hands back a
/// multi-space view whose erase throws by contract, because a space is erased
/// through the single-space path. The endpoint answered 500 and the four legs
/// after it — the message log, the resume registry, the settings sweep — never
/// ran, so a soak series wedged on IndexFull with the relief it had been told
/// it had.
///
/// Split out of the handler so the independence can be driven against a
/// storage that refuses one leg, which is the whole property.
@visibleForTesting
class PurgeFilesOutcome {
  PurgeFilesOutcome();

  int? erased;
  int? erasedLog;
  int? erasedPending;
  int? sweptSettings;
  Map<String, int>? before;
  Map<String, int>? after;

  /// Legs the storage refuses in this mode. Not a failure — an answer.
  final List<String> unsupported = [];

  /// Legs that threw for any other reason, with what they said.
  final Map<String, String> failed = <String, String>{};

  bool get ranSomething =>
      erased != null ||
      erasedLog != null ||
      erasedPending != null ||
      sweptSettings != null;

  Map<String, Object?> toJson() => {
    'ok': failed.isEmpty && unsupported.isEmpty,
    'erased': erased,
    'erasedLog': erasedLog,
    'erasedPending': erasedPending,
    'sweptSettings': sweptSettings,
    if (unsupported.isNotEmpty) 'unsupported': unsupported,
    if (failed.isNotEmpty) 'failed': failed,
    'before': before,
    'after': after,
  };

  /// Nothing at all could be done — every leg refused. That is a 409 about the
  /// mode, not a 500 about a bug.
  int get status => ranSomething ? 200 : 409;
}

/// Run every relief leg, independently, and report what happened.
@visibleForTesting
Future<PurgeFilesOutcome> runPurgeFiles({
  required Storage storage,
  required Future<int> Function() clearPendingDownloads,
}) async {
  final out = PurgeFilesOutcome();
  Future<T?> leg<T>(String name, Future<T> Function() run) async {
    try {
      return await run();
    } on UnsupportedError {
      out.unsupported.add(name);
      return null;
    } catch (e) {
      out.failed[name] = '$e';
      return null;
    }
  }

  out.before = await leg('countsBefore', storage.namespaceCounts);
  out.erased = await leg('files', storage.purgeFileStore);
  // The message log fills with filePost/status/tombstone rows one per run;
  // per-record tombstones never free index slots, so a multi-day soak series
  // eventually wedges every send on IndexFull. Wipe it too — bench chats are
  // disposable, contacts and seq cursors survive.
  out.erasedLog = await leg('messageLog', storage.purgeMessageLog);
  // Clear the durable auto-resume registry too: a zombie download whose holder
  // is gone (dead ephemeral serve identity → never answers content-GONE)
  // otherwise lingers the whole 14-day window, re-opening stream circuits that
  // crowd out live transfers.
  out.erasedPending = await leg('pendingDownloads', clearPendingDownloads);
  // The wholesale erases above drop the CHUNK/LOG namespaces but leave their
  // per-content bookkeeping keys in settings; those keys are what eventually
  // wedge the settings B+ index on IndexFull. Sweep them in the same call.
  out.sweptSettings = await leg(
    'settingsGarbage',
    () => storage.sweepSettingsGarbage(wholesale: true),
  );
  out.after = await leg('countsAfter', storage.namespaceCounts);
  return out;
}

/// Debug-only loopback HTTP hook for automated soak tests.
///
/// Disabled unless the app is launched with:
///
///   --dart-define=XVEIL_DEBUG_HOOK=true
///
/// Android access from the host:
///
///   adb forward tcp:38765 tcp:38765
///
/// Endpoints:
///   GET /health
///   GET /wait_ready[?timeout_ms=60000]
///   POST /unlock                 body: {"password":"..."} or raw password
///   GET /warmup_onion            construct messaging/onion stream services
///   GET /identity
///   GET /contacts
///   GET /wait_offer?cid=CONTENT_ID[&peer=NODE_HEX][&timeout_ms=120000]
///   `POST/GET /send_file?peer=NODE_HEX&path=SOURCE_PATH[&name=NAME]`
///   `POST/GET /download_file?peer=NODE_HEX|any&cid=CONTENT_ID&path=DEST_PATH
///      [&peers=NODE_HEX,NODE_HEX][&timeout_ms=1800000][&expect_size=BYTES]`
///
/// UI-driver endpoints (full remote control of the running UI):
///   GET  /screenshot[?scale=1.0]      → PNG (scale=1 → logical-pixel coords)
///   GET  /ui_tree                     → semantics tree, global logical rects
///   POST /tap?node=ID|label=TEXT[&index=N]|x=&y=  [&long=true]
///   POST /scroll?dx=&dy=[&x=&y=|&label=TEXT][&steps=16]
///   POST /enter_text?text=...[&node=ID|label=TEXT]   (or JSON body)
///   POST /navigate?path=/chat/HEX[&bare=1]     GET /route     POST /back
///     (/chat/ and /space/ paths are rooted at /home and pushed, matching
///      what a user sees on a flat router; bare=1 keeps the raw go() for
///      diagnostics that deliberately model an orphaned stack)
///   GET  /messages?peer=NODE_HEX[&limit=50]
///   POST /send_message?peer=NODE_HEX&text=...        (or JSON body)
///   GET  /call_devices
///   POST /call_select_device?kind=camera|microphone|screen|window&id=OPAQUE_ID
///
/// If [path] is omitted for /download_file, the file is downloaded into the
/// encrypted app tier. If present, a new plaintext file is reserved at that
/// path. A partial download keeps its destination for resume.
/// `peer=any` uses all accepted contacts as candidate holders; `peers` can add
/// an explicit comma-separated/repeated holder list.
class DebugSoakHookHost extends ConsumerStatefulWidget {
  const DebugSoakHookHost({required this.child, this.port, super.key});

  final Widget child;

  /// Isolated stand workers choose a port at runtime, so ephemeral ports do
  /// not create a distinct compiled test kernel for every process. This does
  /// not enable the hook: the same build opt-in and authentication still apply.
  @visibleForTesting
  final int? port;

  @override
  ConsumerState<DebugSoakHookHost> createState() => _DebugSoakHookHostState();
}

class _DebugSoakHookHostState extends ConsumerState<DebugSoakHookHost> {
  HttpServer? _server;
  StreamSubscription<HttpRequest>? _sub;
  final GlobalKey _screenshotKey = GlobalKey();
  UiDriver? _uiDriver;
  final ScreenshotOperationGate _screenshotGate = ScreenshotOperationGate();

  /// Open media datagram channels keyed by peer node hex (Phase 2 probe).
  final Map<String, int> _mediaChannels = {};
  final Map<
    String,
    ({
      VeilCapabilityEndpoint endpoint,
      StreamSubscription<Uint8List> subscription,
      int slot,
    })
  >
  _multiProviderProbes = {};

  UiDriver get _driver => _uiDriver ??= UiDriver(_screenshotKey);

  @override
  void initState() {
    super.initState();
    if (_hookBuildAllowed && _debugHookEnabled) {
      unawaited(_start());
    }
  }

  Future<void> _start() async {
    try {
      // Mint the per-run key BEFORE the socket exists, so there is no instant
      // where the port answers and the gate is not armed.
      final rnd = Random.secure();
      _soakKey = List.generate(
        32,
        (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      if (!await _publishSoakKey()) {
        _soakKey = null;
        devLog(
          () =>
              'xVeil[debug-hook]: NOT listening — the per-run key is not on '
              'disk owner-only, and an ungated hook drives the whole app. '
              'The line above says which step failed; this one used to name '
              'the permissions step regardless, which pointed at chmod when '
              'the real answer was that no runtime directory existed at all.',
        );
        return;
      }

      final server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        widget.port ?? _debugHookPort,
        // Exclusive, for the same reason the API server is: SO_REUSEPORT hands
        // a share of the connections to any other process of this user that
        // binds the port. Debug-only, but a debug build runs against real data.
        shared: false,
      );
      _server = server;
      _sub = server.listen(_handle);
      devLog(
        () =>
            'xVeil[debug-hook]: listening on '
            '127.0.0.1:${server.port} (key at ${_soakKeyFile ?? "<unwritable>"})',
      );
    } catch (e) {
      devLog(() => 'xVeil[debug-hook]: start failed: $e');
      // ALSO to stderr, because devLog is only readable through /dev_log —
      // which is served by the listener that just failed to start. A stand
      // whose hook cannot bind sees a running app, a written soak.key, and no
      // answer on the port, with nothing anywhere saying why. That is how a
      // second desktop instance silently kept the platform default port and
      // cost an hour of looking in the wrong place.
      stderr.writeln(
        'xVeil[debug-hook]: could not listen on 127.0.0.1:${widget.port ?? _debugHookPort}: $e',
      );
    }
  }

  String? _soakKeyFile;

  /// A private directory of our own, for the boots that claim none.
  ///
  /// Only the DENIABLE boot claims a runtime dir (lib/main.dart). The
  /// config-file boot — `XVEIL_VEIL_CLI` + `XVEIL_VEIL_CONFIG`, which is how a
  /// stand points the app at an external node — takes a different branch and
  /// claims nothing, so `deniableBootProvider` was null, the key had nowhere to
  /// go, and the hook refused to arm. Nothing about that looked wrong from
  /// outside: same build, same `XVEIL_DEBUG_HOOK=true`, the app came up, showed
  /// its window and served the Dart VM service. Only the hook port was never
  /// bound, and the two env vars that caused it are the ones a stand always
  /// sets. That was diagnosed as "the stand never came up" for a whole session.
  ///
  /// The define is an explicit request for the hook. An unrelated choice of
  /// node plumbing must not overrule it.
  ///
  /// Named with the bare pid — `xveil-rt-<pid>`, the same convention
  /// `claimRuntimeDirUnder` produces for everyone else, collision suffix and
  /// all. A distinguishing name like `<pid>-hook` would read as ours to a human
  /// and match nothing in the launch sweeper's `xveil-rt-(\d+)(?:-(\d+))?`, so
  /// it would never be reaped on any launch — which is the leak that file
  /// already documents at length.
  Future<String?> _claimRuntimeDir() async {
    try {
      final base =
          Platform.environment['XVEIL_RUNTIME_DIR'] ??
          Directory.systemTemp.path;
      final dir = await claimRuntimeDirUnder(base, uniqueSuffix: '$pid');
      // Nobody sweeps on this boot path either, so leftovers from previous
      // non-graceful exits would accumulate under the same base forever.
      unawaited(sweepStaleRuntimeDirs(base));
      return dir;
    } catch (e) {
      devLog(() => 'xVeil[debug-hook]: no runtime dir for the key: $e');
      return null;
    }
  }

  /// Write the per-run key where the stand can read it, owner-only.
  ///
  /// False means the key is NOT safely on disk and the hook must not start.
  Future<bool> _publishSoakKey() async {
    // The deniable boot claims a runtime dir and the hook borrows it. Every
    // OTHER boot claims none, and this used to give up there — which is how the
    // hook came to be off in exactly the mode a stand uses.
    final runtimeDir =
        ref.read(deniableBootProvider)?.runtimeDir ?? await _claimRuntimeDir();
    if (runtimeDir == null) return false;
    try {
      final path = soakKeyPath(runtimeDir);
      await Directory(runtimeDir).create(recursive: true);
      final f = File(path);
      await f.writeAsString(_soakKey!, flush: true);
      if (!Platform.isWindows) {
        // VERIFIED, not attempted (audit XV-15). A chmod reporting success is
        // not evidence the mode took — the same lesson as the runtime dir. A
        // key file every local user can read is the hole this file exists to
        // close, so if it cannot be made owner-only the hook does not start: a
        // stand that fails loudly beats one that runs with an open control
        // plane.
        //
        // Through libc, never `Process.run('chmod', …)`. Besides the PATH
        // oracle audit C-01 was about, iOS cannot start a subprocess at all —
        // `Starting new processes is not supported on iOS` — so the throw
        // landed in the catch below, deleted the key, and reported the hook as
        // not listening. The debug control plane could therefore never arm on
        // iOS, on any build, which is not a hardening failure but a whole
        // platform's worth of stand missing.
        final applied = posixChmod(path, 0x180); // 0600
        final mode = f.statSync().mode;
        if (mode & 0x3F != 0) {
          throw StateError(
            'soak key at $path is mode ${(mode & 0x1FF).toRadixString(8)}, '
            'not 600 (chmod(2) returned $applied) — refusing to arm the debug '
            'hook',
          );
        }
      }
      _soakKeyFile = path;
      return true;
    } catch (e) {
      // Leave nothing readable behind: a key file that could not be locked down
      // is worse than no hook at all.
      try {
        final leftover = File(soakKeyPath(runtimeDir));
        if (leftover.existsSync()) leftover.deleteSync();
      } catch (_) {}
      devLog(() => 'xVeil[debug-hook]: could not publish the key: $e');
      return false;
    }
  }

  @override
  void dispose() {
    _uiDriver?.dispose();
    for (final probe in _multiProviderProbes.values) {
      unawaited(probe.subscription.cancel());
      unawaited(probe.endpoint.close());
    }
    _multiProviderProbes.clear();
    unawaited(_sub?.cancel());
    unawaited(_server?.close(force: true));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _hookBuildAllowed && _debugHookEnabled
      ? RepaintBoundary(key: _screenshotKey, child: widget.child)
      : widget.child;

  Future<void> _handle(HttpRequest req) async {
    final sw = Stopwatch()..start();
    // REDACTED, and logged in this order on purpose (audit XV-15). This line
    // ran BEFORE the gate below and printed the whole URI — including the `?k=`
    // the gate accepts — so the per-run key landed in the dev-log ring, which
    // this same hook serves over `/dev_log`. The secret leaked through the
    // diagnostic channel it was meant to protect.
    devLog(() => 'xVeil[debug-hook]: ${req.method} ${redactSecrets(req.uri)}');
    // ONE choke point for the per-run key (audit X-06). Every route below is a
    // privileged command — unlock, send, hand over the automation API token —
    // so the gate belongs here rather than route by route, where the next
    // route added would be the one that forgets it.
    final presented =
        req.uri.queryParameters['k'] ?? req.headers.value('x-soak-key');
    if (!_soakKeyMatches(presented)) {
      req.response.statusCode = 401;
      req.response.headers.contentType = ContentType.json;
      req.response.write(
        jsonEncode({
          'error': 'soak key required',
          'hint':
              'read it from ${_soakKeyFile ?? "<key file unavailable>"} '
              'and pass ?k=<key> or X-Soak-Key',
        }),
      );
      await req.response.close();
      return;
    }
    try {
      switch (req.uri.path) {
        case '/health':
          // `ready` is the SESSION phase and says nothing about the node. A
          // failed node boot leaves the app on the loopback fake — talking to
          // itself, dropping everything as unauthenticated — and this used to
          // answer a flat `ready:true` for it, which is how a stand spent an
          // afternoon measuring a node that was not there. `realStack` is the
          // fact that distinguishes them; `nodeBoot` carries the reason when
          // it is false.
          final boot = ref.read(nodeBootStateProvider);
          await _json(req, {
            'ok': true,
            'phase': ref.read(appControllerProvider).phase.name,
            'ready': ref.read(appControllerProvider).phase == AppPhase.ready,
            'realStack': ref.read(realStackProvider) != null,
            // Phones have no process environment: an omitted Dart define can
            // leave a debug app on testnet while its native SDK targets prod.
            // Expose the resolved choice before a stand attempts a call.
            'network': veilNetwork.name,
            'build': debugCompiledBuildIdentity(),
            if (boot != null) 'nodeBoot': boot.phase.name,
            if (boot?.message != null) 'nodeBootError': boot!.message,
          });
          return;
        case '/dev_log':
          await _devLogTail(req);
          return;
        case '/diagnostic_report':
          // The existing authenticated, loopback-only stand endpoint. Export
          // exactly the same allow-listed counters as the settings report,
          // without touching the user's clipboard or opening a file picker.
          await _json(req, diagnosticJournal.toJson());
          return;
        case '/wait_ready':
          await _waitReady(req);
          return;
        case '/unlock':
          await _unlock(req);
          return;
        case '/lock':
          await _lock(req);
          return;
        case '/warmup_onion':
          await _warmupOnion(req);
          return;
        case '/record_voice':
          await _recordVoice(req);
          return;
        case '/record_vnote':
          await _recordVnote(req);
          return;
        case '/send_vnote':
          await _sendVnote(req);
          return;
        case '/send_sticker':
          await _sendStickerHook(req);
          return;
        case '/import_sticker':
          await _importStickerHook(req);
          return;
        case '/share_pack':
          await _sharePackHook(req);
          return;
        case '/install_last_pack':
          await _installLastPackHook(req);
          return;
        case '/group_selftest':
          await _groupSelftestHook(req);
          return;
        case '/space_observability':
          await _spaceObservabilityHook(req);
          return;
        case '/group_create':
          await _groupCreateHook(req);
          return;
        case '/group_op':
          await _groupOpHook(req);
          return;
        case '/group_post':
          await _groupPostHook(req);
          return;
        case '/group_clear_policy':
          await _groupClearPolicyHook(req);
          return;
        case '/group_erase':
          await _groupEraseHook(req);
          return;
        case '/clear_requests':
          await _clearRequestsHook(req);
          return;
        case '/group_post_image':
          await _groupPostImageHook(req);
          return;
        case '/group_post_reply':
          await _groupPostReplyHook(req);
          return;
        case '/group_leave':
          await _groupLeaveHook(req);
          return;
        case '/group_react':
          await _groupReactHook(req);
          return;
        case '/group_rename':
          await _groupRenameHook(req);
          return;
        case '/api_enable':
          await _apiEnableHook(req);
          return;
        case '/api_token':
          await _apiTokenHook(req);
          return;
        case '/api_token_add':
          await _apiTokenAddHook(req);
          return;
        case '/api_token_revoke':
          await _apiTokenRevokeHook(req);
          return;
        case '/group_post_sticker':
          await _groupPostStickerHook(req);
          return;
        case '/group_post_voice':
          await _groupPostVoiceHook(req);
          return;
        case '/group_post_ref':
          await _groupPostRefHook(req);
          return;
        case '/group_post_image_ref':
          await _groupPostImageRefHook(req);
          return;
        case '/group_post_vnote':
          await _groupPostVnoteHook(req);
          return;
        case '/group_play_vnote':
          await _groupPlayVnoteHook(req);
          return;
        case '/group_fetch_content':
          await _groupFetchContentHook(req);
          return;
        case '/group_request_content':
          await _groupRequestContentHook(req);
          return;
        case '/content_grants':
          await _contentGrantsHook(req);
          return;
        case '/content_served':
          await _contentServedHook(req);
          return;
        case '/group_unread':
          await _groupUnreadHook(req);
          return;
        case '/group_mute':
          await _groupMuteHook(req);
          return;
        case '/device_invite':
          await _deviceInviteHook(req);
          return;
        case '/device_link_prepare':
          await _deviceLinkPrepareHook(req);
          return;
        case '/device_adopt_prepare':
          await _deviceAdoptPrepareHook(req);
          return;
        case '/device_snapshot_send':
          await _deviceSnapshotSendHook(req);
          return;
        case '/device_link':
          await _deviceLinkHook(req);
          return;
        case '/sovereign_probe':
          await _sovereignProbeHook(req);
          return;
        case '/identity_probe':
          await _identityProbeHook(req);
          return;
        case '/doc_lookup_probe':
          await _docLookupProbeHook(req);
          return;
        case '/device_group_clear':
          await _deviceGroupClearHook(req);
          return;
        case '/device_adopt':
          await _deviceAdoptHook(req);
          return;
        case '/device_revoke':
          await _deviceRevokeHook(req);
          return;
        case '/group_index_repair':
          await _groupIndexRepairHook(req);
          return;
        case '/group_trace':
          await _groupTraceHook(req);
          return;
        case '/epoch_probe':
          await _epochProbeHook(req);
          return;
        case '/why_invalid':
          await _whyInvalidHook(req);
          return;
        case '/group_index':
          await _groupIndexHook(req);
          return;
        case '/devices':
          await _devicesHook(req);
          return;
        case '/device_post_event':
          await _devicePostEventHook(req);
          return;
        case '/device_seed_probe':
          await _deviceSeedProbeHook(req);
          return;
        case '/device_events':
          await _deviceEventsHook(req);
          return;
        case '/cloud_put':
          await _cloudPutHook(req);
          return;
        case '/cloud_thumbs':
          await _cloudThumbsHook(req);
          return;
        case '/cloud_state':
          await _cloudStateHook(req);
          return;
        case '/folder_sync_state':
          await _folderSyncStateHook(req);
          return;
        case '/folder_sync_add':
          await _folderSyncAddHook(req);
          return;
        case '/folder_sync_remove':
          await _folderSyncRemoveHook(req);
          return;
        case '/folder_sync_run':
          await _folderSyncRunHook(req);
          return;
        case '/folder_sync_resolve':
          await _folderSyncResolveHook(req);
          return;
        case '/cloud_note_save':
          await _cloudNoteSaveHook(req);
          return;
        case '/cloud_note_probe':
          await _cloudNoteProbeHook(req);
          return;
        case '/cloud_folder':
          await _cloudFolderHook(req);
          return;
        case '/cloud_move':
          await _cloudMoveHook(req);
          return;
        case '/cloud_document_state':
          await _cloudDocumentStateHook(req);
          return;
        case '/cloud_document_outbox':
          await _cloudDocumentOutboxHook(req);
          return;
        case '/cloud_document_create':
          await _cloudDocumentCreateHook(req);
          return;
        case '/cloud_document_acl':
          await _cloudDocumentAclHook(req);
          return;
        case '/cloud_document_compact':
          await _cloudDocumentCompactHook(req);
          return;
        case '/cloud_document_quiesce':
          await _cloudDocumentQuiesceHook(req);
          return;
        case '/cloud_document_adopt':
          await _cloudDocumentAdoptHook(req);
          return;
        case '/cloud_document_rich':
          await _cloudDocumentRichHook(req);
          return;
        case '/cloud_document_collection':
          await _cloudDocumentCollectionHook(req);
          return;
        case '/cloud_fetch':
          await _cloudFetchHook(req);
          return;
        case '/cloud_verify':
          await _cloudVerifyHook(req);
          return;
        case '/cloud_delete':
          await _cloudDeleteHook(req);
          return;
        case '/cloud_profile':
          await _cloudProfileHook(req);
          return;
        case '/cloud_share':
          await _cloudShareHook(req);
          return;
        case '/cloud_public_create':
          await _cloudPublicCreateHook(req);
          return;
        case '/cloud_public_list':
          await _cloudPublicListHook(req);
          return;
        case '/cloud_public_revoke':
          await _cloudPublicRevokeHook(req);
          return;
        case '/cloud_folder_share':
          await _cloudFolderShareHook(req);
          return;
        case '/cloud_folder_share_list':
          await _cloudFolderShareListHook(req);
          return;
        case '/cloud_folder_open':
          await _cloudFolderOpenHook(req);
          return;
        case '/cloud_folder_fetch':
          await _cloudFolderFetchHook(req);
          return;
        case '/cloud_public_download':
          await _cloudPublicDownloadHook(req);
          return;
        case '/cloud_capability_probe':
          await _cloudCapabilityProbeHook(req);
          return;
        case '/cloud_shared_folder':
          await _cloudSharedFolderHook(req);
          return;
        case '/cloud_public_dir':
          await _cloudPublicDirHook(req);
          return;
        case '/cloud_multi_provider_host':
          await _cloudMultiProviderHostHook(req);
          return;
        case '/cloud_multi_provider_request':
          await _cloudMultiProviderRequestHook(req);
          return;
        case '/cloud_multi_provider_close':
          await _cloudMultiProviderCloseHook(req);
          return;
        case '/conv_messages':
          await _convMessagesHook(req);
          return;
        case '/contact_request':
          await _contactRequestHook(req);
          return;
        case '/contact_accept':
          await _contactAcceptHook(req);
          return;
        case '/contact_set':
          await _contactSetHook(req);
          return;
        case '/contact_info':
          await _contactInfoHook(req);
          return;
        case '/disappearing':
          await _disappearingHook(req);
          return;
        case '/react':
          await _reactHook(req);
          return;
        case '/pin':
          await _pinHook(req);
          return;
        case '/stickers':
          return _stickersHook(req);
        case '/held':
          return _heldHook(req);
        case '/ratchet_sizes':
          return _ratchetSizesHook(req);
        case '/msg_state':
          await _msgStateHook(req);
          return;
        case '/group_header_sizes':
          await _groupHeaderSizesHook(req);
          return;
        case '/reactions':
          await _reactionsHook(req);
          return;
        case '/anon_routing':
          await _anonRoutingHook(req);
          return;
        case '/pref_set':
          await _prefSetHook(req);
          return;
        case '/prefs':
          await _prefsHook(req);
          return;
        case '/call_log':
          await _callLogHook(req);
          return;
        case '/rt_trace':
          await _rtTraceHook(req);
          return;
        case '/native_media_trace':
          await _nativeMediaTraceHook(req);
          return;
        case '/call_log_add':
          await _callLogAddHook(req);
          return;
        case '/mirror_pull':
          await _mirrorPullHook(req);
          return;
        case '/read_conv':
          await _readConvHook(req);
          return;
        case '/clear_conv':
          await _clearConvHook(req);
          return;
        case '/contact_block':
          await _contactBlockHook(req);
          return;
        case '/add_peer':
          await _addPeerHook(req);
          return;
        case '/device_sync_now':
          await _deviceSyncNowHook(req);
          return;
        case '/group_sync_now':
          await _groupSyncNowHook(req);
          return;
        case '/group_compact':
          await _groupCompactHook(req);
          return;
        case '/read_state':
          await _readStateHook(req);
          return;
        case '/group_play_voice':
          await _groupPlayVoiceHook(req);
          return;
        case '/group_state':
          await _groupStateHook(req);
          return;
        case '/group_timing':
          await _groupTimingHook(req);
          return;
        case '/group_invite':
          await _groupInviteHook(req);
          return;
        case '/play_vnote':
          await _playVnoteHook(req);
          return;
        case '/vnote_state':
          await _vnoteStateHook(req);
          return;
        case '/send_voice':
          await _sendVoice(req);
          return;
        case '/play_voice':
          await _playVoiceHook(req);
          return;
        case '/seek_voice':
          await _seekVoiceHook(req);
          return;
        case '/voice_state':
          await _voiceStateHook(req);
          return;
        case '/voice_speed':
          await _voiceSpeedHook(req);
          return;
        case '/transcribe_voice':
          await _transcribeVoiceHook(req);
          return;
        case '/identity':
          await _identity(req);
          return;
        case '/contacts':
          await _contacts(req);
          return;
        case '/wait_offer':
          await _waitOffer(req);
          return;
        case '/purge_files':
          await _purgeFiles(req);
          return;
        case '/send_file':
          await _sendFile(req);
          return;
        case '/download_file':
          await _downloadFile(req);
          return;
        case '/downloads_pending':
          if (!_requireReady(req)) return;
          await _json(req, {
            'ok': true,
            'contentIds': await ref
                .read(messagingServiceProvider)
                .pendingAutoResumeContentIds(),
          });
          return;
        case '/download_cancel':
          await _cancelDownload(req);
          return;
        case '/call_place':
          await _callPlace(req);
          return;
        case '/call_accept':
          await _callAction(req, (svc) async {
            if (await svc.accept() == CallSetupResult.failed) {
              throw StateError('could not accept call');
            }
          });
          return;
        case '/call_reject':
          await _callAction(
            req,
            (svc) => svc.reject(origin: CallEndOrigin.diagnosticApi),
          );
          return;
        case '/call_hangup':
          await _callAction(
            req,
            (svc) => svc.hangup(origin: CallEndOrigin.diagnosticApi),
          );
          return;
        case '/call_mic':
          await _callAction(
            req,
            (svc) => svc.setMicEnabled(req.uri.queryParameters['on'] != '0'),
          );
          return;
        case '/call_screen':
          await _callAction(
            req,
            (svc) =>
                svc.setScreenShareEnabled(req.uri.queryParameters['on'] != '0'),
          );
          return;
        case '/call_camera':
          await _callAction(
            req,
            (svc) => svc.setCameraEnabled(req.uri.queryParameters['on'] != '0'),
          );
          return;
        case '/call_devices':
          await _callDevices(req);
          return;
        case '/call_select_device':
          await _callSelectDevice(req);
          return;
        case '/call_state':
          await _callState(req);
          return;
        case '/ratchet_positions':
          await _ratchetPositionsHook(req);
          return;
        case '/peer_authorization_probe':
          await _peerAuthorizationProbe(req);
          return;
        case '/ratchet_forget':
          await _ratchetForgetHook(req);
          return;
        case '/p2p_status':
          await _p2pStatus(req);
          return;
        case '/p2p_policy':
          await _p2pPolicy(req);
          return;
        case '/p2p_exchange':
          await _p2pExchange(req);
          return;
        case '/group_call_start':
          await _groupCallStart(req);
          return;
        case '/group_call_join':
          await _groupCallAction(req, (service) => service.join());
          return;
        case '/group_call_join_room':
          await _groupCallJoinRoom(req);
          return;
        case '/group_call_leave':
          await _groupCallAction(req, (service) async {
            await service.leave();
            return true;
          });
          return;
        case '/group_call_end':
          await _groupCallAction(req, (service) => service.endForEveryone());
          return;
        case '/group_call_mic':
          await _groupCallAction(req, (service) async {
            final enabled = req.uri.queryParameters['on'] != '0';
            await service.setMicEnabled(enabled);
            return service.current?.isLive == true &&
                service.current?.micOn == enabled;
          });
          return;
        case '/group_call_camera':
          await _groupCallAction(req, (service) async {
            final enabled = req.uri.queryParameters['on'] != '0';
            await service.setCameraEnabled(enabled);
            return service.current?.isLive == true &&
                service.current?.cameraOn == enabled;
          });
          return;
        case '/group_call_state':
          await _groupCallState(req);
          return;
        case '/space_retention_sweep':
          await _spaceRetentionSweep(req);
          return;
        case '/space_create':
          await _spaceCreate(req);
          return;
        case '/space_channel_create':
          await _spaceChannelCreate(req);
          return;
        case '/outbox_depth':
          await _outboxDepth(req);
          return;
        case '/space_channel_keys':
          await _spaceChannelKeys(req);
          return;
        case '/space_retention_set':
          await _spaceRetentionSet(req);
          return;
        case '/space_profile_media':
          await _spaceProfileMedia(req);
          return;
        case '/space_invite':
          await _spaceInvite(req);
          return;
        case '/space_invites':
          await _spaceInvites(req);
          return;
        case '/space_invite_decide':
          await _spaceInviteDecide(req);
          return;
        case '/space_members':
          await _spaceMembers(req);
          return;
        case '/space_channel_messages':
          await _spaceChannelMessages(req);
          return;
        case '/space_ban':
          await _spaceBan(req);
          return;
        case '/space_convert':
          await _spaceConvert(req);
          return;
        case '/media_open':
          await _mediaOpen(req);
          return;
        case '/media_send':
          await _mediaSend(req);
          return;
        case '/media_recv_count':
          await _mediaRecvCount(req);
          return;
        case '/media_close':
          await _mediaClose(req);
          return;
        case '/media_engine_version':
          await _mediaEngineVersion(req);
          return;
        case '/media_batching':
          await _mediaBatching(req);
          return;
        case '/media_video_target':
          await _mediaVideoTarget(req);
          return;
        case '/media_repair':
          if (!_requireReady(req)) return;
          await _json(req, {'ok': await repairActiveCallMediaForDiagnostics()});
          return;
        case '/call_relay_recovery':
          if (!_requireReady(req)) return;
          await _json(req, {
            'ok': await ref
                .read(callServiceProvider)
                .requestRelayRecoveryForDiagnostics(),
          });
          return;
        case '/call_audio_mirror':
          if (!_requireReady(req)) return;
          final on = req.uri.queryParameters['on'];
          final seconds = int.tryParse(
            req.uri.queryParameters['seconds'] ?? '30',
          );
          if ((on != '0' && on != '1') ||
              seconds == null ||
              seconds < 1 ||
              seconds > 60) {
            await _json(req, {
              'ok': false,
              'error': 'on must be 0/1; seconds must be 1..60',
            }, status: 400);
            return;
          }
          await _json(
            req,
            await mirrorActiveCallAudioForDiagnostics(
              enabled: on == '1',
              seconds: seconds,
            ),
          );
          return;
        case '/call_route_delivery':
          if (!_requireReady(req)) return;
          final samples = int.tryParse(
            req.uri.queryParameters['samples'] ?? '20',
          );
          if (samples == null || samples < 1 || samples > 30) {
            await _json(req, {
              'ok': false,
              'error': 'samples must be 1..30',
            }, status: 400);
            return;
          }
          await _json(
            req,
            await observeActiveCallRoutesForDiagnostics(samples: samples),
          );
          return;
        case '/media_engine_selftest':
          await _mediaEngineSelftest(req);
          return;
        case '/media_last_frame':
          await _mediaLastFrame(req);
          break;
        case '/media_request_mic':
          await _mediaRequestMic(req);
          return;
        case '/media_request_camera':
          await _mediaRequestCamera(req);
          return;
        case '/screenshot':
          await _screenshot(req);
          return;
        case '/ui_tree':
          await _uiTree(req);
          return;
        case '/tap':
          await _tap(req);
          return;
        case '/scroll':
          await _scroll(req);
          return;
        case '/enter_text':
          await _enterText(req);
          return;
        case '/navigate':
          await _navigate(req);
          return;
        case '/back':
          await _back(req);
          return;
        case '/route':
          await _json(req, {'ok': true, 'route': _currentRoute()});
          return;
        case '/messages':
          await _messages(req);
          return;
        case '/send_message':
          await _sendMessage(req);
          return;
        case '/live_send':
          await _liveSend(req);
          return;
        case '/nickname_claim':
          await _nicknameClaim(req);
          return;
        case '/nickname_resolve':
          await _nicknameResolve(req);
          return;
        case '/nickname_recheck':
          await _nicknameRecheck(req);
          return;
        case '/delete_message':
          await _deleteMessage(req);
          return;
        case '/edit_message':
          await _editMessage(req);
          return;
        case '/has_file':
          await _hasFile(req);
          return;
        case '/compact':
          await _compact(req);
          return;
        case '/storage_writes':
          await _storageWrites(req);
          return;
        case '/settings_keys':
          await _settingsKeys(req);
          return;
        default:
          await _json(req, {'ok': false, 'error': 'not found'}, status: 404);
          return;
      }
    } catch (e, st) {
      devLog(() => 'xVeil[debug-hook]: request failed: $e\n$st');
      try {
        return await _json(req, {'ok': false, 'error': '$e'}, status: 500);
      } catch (writeError) {
        devLog(
          () =>
              'xVeil[debug-hook]: failed to write error response after '
              '${sw.elapsedMilliseconds}ms: $writeError',
        );
        return;
      }
    } finally {
      devLog(
        () =>
            'xVeil[debug-hook]: ${req.method} ${req.uri.path} done '
            'in ${sw.elapsedMilliseconds}ms',
      );
    }
  }

  Future<void> _waitReady(HttpRequest req) async {
    final timeoutMs =
        int.tryParse(req.uri.queryParameters['timeout_ms']?.trim() ?? '') ??
        60000;
    final elapsed = startContinuousElapsedClock();
    final timeout = Duration(milliseconds: timeoutMs);
    while (mounted && elapsed() < timeout) {
      final state = ref.read(appControllerProvider);
      if (state.phase == AppPhase.ready) {
        return _json(req, {
          'ok': true,
          'phase': state.phase.name,
          'identity': _identityJson(state),
        });
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    final state = ref.read(appControllerProvider);
    return _json(req, {
      'ok': false,
      'error': 'app is not ready',
      'phase': state.phase.name,
      'identity': _identityJson(state),
    }, status: 409);
  }

  /// Lock the app (tear the session down, close the container). Smoke-driver
  /// counterpart of /unlock — enables automated lock→unlock cycling to chase
  /// the intermittent "won't unlock until restart" class (ROADMAP bug #9).
  Future<void> _lock(HttpRequest req) async {
    if (req.method != 'POST') {
      return _json(req, {'ok': false, 'error': 'POST required'}, status: 405);
    }
    await ref.read(appControllerProvider.notifier).lock();
    return _json(req, {
      'ok': true,
      'phase': ref.read(appControllerProvider).phase.name,
    });
  }

  /// Smoke-drive the native voice recorder end-to-end (Dart -> FFI -> native):
  /// record for `?ms=` (default 2000), then report the byte length, duration,
  /// packet count from the VOICE_OPUS header, and the waveform. Verifies brick
  /// 2 (bindings + controller) against the real mic without any UI.
  /// Record a video note for ?ms= (camera+mic where available) and report the
  /// VN01 header fields — verifies the whole native capture chain in-app.
  Future<void> _recordVnote(HttpRequest req) async {
    final ms = int.tryParse(req.uri.queryParameters['ms'] ?? '') ?? 2000;
    // NativeVnoteRecorder (not the raw FFI class) so Android runs the Dart
    // camera capturer — the hook exercises exactly what the UI does.
    final rec = NativeVnoteRecorder.create();
    if (rec == null) {
      return _json(req, {
        'ok': false,
        'error': 'recorder unavailable',
      }, status: 500);
    }
    await MacMediaPermissions.requestMicrophone().timeout(
      const Duration(seconds: 5),
      onTimeout: () => false,
    );
    await MacMediaPermissions.requestCamera().timeout(
      const Duration(seconds: 5),
      onTimeout: () => false,
    );
    if (!await rec.start()) {
      rec.dispose();
      return _json(req, {'ok': false, 'error': 'start failed'}, status: 500);
    }
    // Time already on the recorder's clock the instant start() returned. The
    // clip's clock is stamped INSIDE start(); anything start() still does after
    // stamping it (bringing the microphone up) is recorded before the caller's
    // own timer even begins. That is the difference between "the clip runs long
    // because the clock started too early" and "the clip runs long because this
    // timer fired late", which delayMs measures separately.
    final startCostMs = rec.elapsedMs;
    final delayWatch = Stopwatch()..start();
    await Future<void>.delayed(Duration(milliseconds: ms));
    final delayMs = delayWatch.elapsedMilliseconds;
    final preview = rec.frame();
    final clip = rec.stop();
    rec.dispose();
    if (clip == null) {
      return _json(req, {'ok': false, 'error': 'empty clip'});
    }
    final b = clip.bytes;
    final vn =
        b.length >= 24 &&
        b[0] == 0x56 &&
        b[1] == 0x4E &&
        b[2] == 0x30 &&
        b[3] == 0x31;
    return _json(req, {
      'ok': true,
      'bytes': b.length,
      'durationMs': clip.durationMs,
      'magic': vn ? 'VN01' : '',
      'flags': vn ? b[5] : 0,
      'width': vn ? (b[6] | (b[7] << 8)) : 0,
      'height': vn ? (b[8] | (b[9] << 8)) : 0,
      'frames': vn ? (b[20] | (b[21] << 8) | (b[22] << 16) | (b[23] << 24)) : 0,
      // Audio block size (VN01 header bytes 16..19). Audio only starts once the
      // microphone is up, so a clip whose audio is short against its duration
      // was running its clock before the microphone reached it.
      'audioBytes': vn
          ? (b[16] | (b[17] << 8) | (b[18] << 16) | (b[19] << 24))
          : 0,
      'startCostMs': startCostMs,
      'delayMs': delayMs,
      'previewW': preview?.width ?? 0,
    });
  }

  /// Play the most recent VIDEO NOTE via the play controller (bypasses tap
  /// geometry) — verifies bytes -> VNOTE1 player -> audio (voice path) +
  /// frame pulls end to end.
  Future<void> _playVnoteHook(HttpRequest req) async {
    final storage = ref.read(storageProvider);
    Message? last;
    for (final c in await storage.loadConversations()) {
      for (final m in await storage.loadMessages(c.id)) {
        if (isVnoteFileName(m.fileName) &&
            (m.fileId ?? m.fileContentId) != null) {
          last = m;
        }
      }
    }
    if (last == null) {
      return _json(req, {'ok': false, 'error': 'no video note'});
    }
    final fileKey = last.fileId ?? last.fileContentId!;
    final ctrl = ref.read(vnotePlayControllerProvider.notifier);
    await ctrl.toggle(last.id, fileKey);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final st = ref.read(vnotePlayControllerProvider);
    return _json(req, {
      'ok': st.isActive(last.id),
      'messageId': last.id,
      'durationMs': st.durationMs,
      'positionMs': st.positionMs,
      'playing': st.isPlaying(last.id),
      'frameW': ctrl.frame.value?.width ?? 0,
    });
  }

  /// Snapshot of the video-note play controller (poll to watch position).
  Future<void> _vnoteStateHook(HttpRequest req) async {
    final ctrl = ref.read(vnotePlayControllerProvider.notifier);
    final st = ref.read(vnotePlayControllerProvider);
    return _json(req, {
      'ok': true,
      'playingId': st.playingId,
      'durationMs': st.durationMs,
      'positionMs': st.positionMs,
      'paused': st.paused,
      'frameW': ctrl.frame.value?.width ?? 0,
    });
  }

  GroupService? _groupSvc() => ref.read(groupServiceProvider);

  Future<void> _spaceObservabilityHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = _groupSvc();
    if (service == null) {
      return _json(req, {'ok': false, 'error': 'no signer'}, status: 409);
    }
    return _json(req, {
      'ok': true,
      ...(await service.spaceObservabilitySnapshot()).toJson(),
    });
  }

  /// Create a group named ?name= with the real identity; report id + members.
  Future<void> _groupCreateHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final name = req.uri.queryParameters['name']?.trim() ?? 'Group';
    final gid = await svc.createGroup(name);
    final st = await svc.stateOf(gid);
    return _json(req, {
      'ok': true,
      'groupId': gid.hex,
      'members': st?.members.length ?? 0,
      'epoch': st?.epoch ?? 0,
      'encrypted': st?.epochDescriptor != null,
    });
  }

  /// Apply a control op: `?group=&op=addMember&target=<hex>&role=member`.
  Future<void> _groupOpHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final q = req.uri.queryParameters;
    final gidHex = q['group'];
    final op = ControlOp.fromName(q['op']);
    if (gidHex == null || op == null) {
      return _json(req, {'ok': false, 'error': 'bad group/op'});
    }
    NodeId? target;
    if (q['target'] != null) {
      try {
        target = NodeId.fromHex(q['target']!);
      } catch (_) {}
    }
    final role = GroupRole.fromName(q['role']);
    final gid = NodeId.fromHex(gidHex);
    final applied = await svc.addControlOp(gid, op, target: target, role: role);
    final st = await svc.stateOf(gid);
    return _json(req, {
      'ok': applied,
      'members': st?.members.length ?? 0,
      'epoch': st?.epoch ?? 0,
    });
  }

  /// Post a message: ?group=&text= (`body` is a legacy alias); reports
  /// success + total validated msgs.
  Future<void> _groupPostHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final q = req.uri.queryParameters;
    final gidHex = q['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final gid = NodeId.fromHex(gidHex);
    // ?channel=<hex> targets a specific Space channel (e.g. a restricted one);
    // absent = the default channel / legacy group.
    NodeId? channelId;
    if (q['channel'] != null) {
      try {
        channelId = NodeId.fromHex(q['channel']!);
      } catch (_) {
        return _json(req, {'ok': false, 'error': 'bad channel'});
      }
    }
    // ?silent=1 skips the delta fanout — a deterministic "lost delta" for
    // gap-fill verification (brick G1).
    final posted = await svc.postMessage(
      gid,
      groupPostHookText(req.uri),
      channelId: channelId,
      broadcast: q['silent'] != '1',
    );
    final msgs = await svc.messagesOf(gid, channelId: channelId);
    return _json(req, {'ok': posted, 'messages': msgs.length});
  }

  /// Read the materialized messages of a Space channel (`?space=&channel=`),
  /// so a two-device restricted-channel decrypt can be confirmed on the
  /// recipient device. Returns count + plaintext bodies (stand-only).
  Future<void> _spaceChannelMessages(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(groupServiceProvider);
    final spaceHex = req.uri.queryParameters['space'];
    if (service == null || spaceHex == null) {
      return _json(req, {
        'ok': false,
        'error': 'space required',
      }, status: service == null ? 409 : 400);
    }
    final NodeId spaceId;
    NodeId? channelId;
    try {
      spaceId = NodeId.fromHex(spaceHex);
      final channelHex = req.uri.queryParameters['channel'];
      channelId = channelHex == null ? null : NodeId.fromHex(channelHex);
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'bad id'}, status: 400);
    }
    final messages = await service.messagesOf(spaceId, channelId: channelId);
    await _json(req, {
      'ok': true,
      'count': messages.length,
      'bodies': [for (final message in messages) message.body],
    });
  }

  /// Stand driver: explicit owner conversion of one group chat into a Space
  /// (`?group=<hex>`). Reports the resulting kind + channel count so the
  /// convert-to-community flow can be verified live.
  Future<void> _spaceConvert(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(groupServiceProvider);
    final groupHex = req.uri.queryParameters['group'];
    if (service == null || groupHex == null) {
      return _json(req, {
        'ok': false,
        'error': 'group required',
      }, status: service == null ? 409 : 400);
    }
    final NodeId groupId;
    try {
      groupId = NodeId.fromHex(groupHex);
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'bad id'}, status: 400);
    }
    try {
      final ok = await service.convertGroupToSpace(groupId);
      final bundle = await service.load(groupId);
      final channels = await service.channelsOf(groupId);
      await _json(req, {
        'ok': ok,
        'isSpace': bundle?.manifest.isSpace ?? false,
        'channels': channels.length,
      });
    } catch (error) {
      await _json(req, {'ok': false, 'error': '$error'}, status: 500);
    }
  }

  /// Stand driver: permanently ban a member (`?space=&target=<hex>&reason=`)
  /// through the real moderation path (moderation row + membership removal +
  /// epoch/key rotation in one signed step).
  Future<void> _spaceBan(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(groupServiceProvider);
    final spaceHex = req.uri.queryParameters['space'];
    final targetHex = req.uri.queryParameters['target'];
    if (service == null || spaceHex == null || targetHex == null) {
      return _json(req, {
        'ok': false,
        'error': 'space and target required',
      }, status: service == null ? 409 : 400);
    }
    final NodeId spaceId;
    final NodeId target;
    try {
      spaceId = NodeId.fromHex(spaceHex);
      target = NodeId.fromHex(targetHex);
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'bad id'}, status: 400);
    }
    try {
      final actionId = await service.moderateSpace(
        spaceId,
        kind: SpaceModerationKind.permanentBan,
        target: target,
        scope: SpaceModerationScope.space,
        reason: req.uri.queryParameters['reason'] ?? 'stand cut-off verify',
      );
      final state = await service.stateOf(spaceId);
      await _json(req, {
        'ok': actionId != null,
        'actionId': actionId,
        'epoch': state?.epoch ?? 0,
        'stillMember': state?.isMember(target) ?? false,
      });
    } catch (error) {
      await _json(req, {'ok': false, 'error': '$error'}, status: 500);
    }
  }

  /// Toggle the automation API: ?on=1 enables (mints a token if none) + starts
  /// the loopback server; ?on=0 disables. Reports enabled/running/port.
  Future<void> _apiEnableHook(HttpRequest req) async {
    final ctrl = ref.read(apiServerControllerProvider.notifier);
    if (req.uri.queryParameters['on'] == '0') {
      await ctrl.disable();
    } else {
      await ctrl.enable();
    }
    final cfg = ref.read(apiServerControllerProvider);
    return _json(req, {
      'ok': true,
      'enabled': cfg.enabled,
      'running': ctrl.running,
      'port': kApiPort,
    });
  }

  /// Report the current automation-API bearer token (empty until enabled once).
  Future<void> _apiTokenHook(HttpRequest req) async {
    final cfg = ref.read(apiServerControllerProvider);
    var full = '';
    String? ro;
    for (final t in cfg.tokens) {
      if (t.readOnly) {
        ro ??= t.token;
      } else if (full.isEmpty) {
        full = t.token;
      }
    }
    if (full.isEmpty && cfg.tokens.isNotEmpty) full = cfg.tokens.first.token;
    return _json(req, {
      'ok': true,
      'token': full,
      'readonlyToken': ?ro,
      'tokens': [
        for (final t in cfg.tokens)
          {'id': t.id, 'name': t.name, 'readOnly': t.readOnly},
      ],
    });
  }

  /// Issue a new token: ?name=&ro=1 → returns its secret.
  Future<void> _apiTokenAddHook(HttpRequest req) async {
    final q = req.uri.queryParameters;
    final tok = await ref
        .read(apiServerControllerProvider.notifier)
        .addToken(q['name'] ?? 'hook', readOnly: q['ro'] == '1');
    return _json(req, {'ok': true, 'token': tok});
  }

  /// Revoke a token by ?id=.
  Future<void> _apiTokenRevokeHook(HttpRequest req) async {
    final id = req.uri.queryParameters['id'];
    if (id != null) {
      await ref.read(apiServerControllerProvider.notifier).revokeToken(id);
    }
    return _json(req, {'ok': true});
  }

  /// Leave ?group= — appends a self-leave op + broadcasts. Reports whether we
  /// still appear in our own (member-filtered) group list afterward.
  Future<void> _groupLeaveHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final gidHex = req.uri.queryParameters['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final gid = NodeId.fromHex(gidHex);
    final left = await svc.leaveGroup(gid);
    final listed = (await svc.listGroups()).any((g) => g.groupId == gid);
    return _json(req, {'ok': left, 'stillListed': listed});
  }

  /// Toggle a reaction ?emoji= on the LAST message of ?group=. Reports the
  /// aggregated reactions on that message so a 2-device test can confirm counts.
  Future<void> _groupReactHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final q = req.uri.queryParameters;
    final gidHex = q['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final gid = NodeId.fromHex(gidHex);
    final msgs = await svc.messagesOf(gid);
    if (msgs.isEmpty) {
      return _json(req, {'ok': false, 'error': 'nothing to react to'});
    }
    final ref = msgs.last.ref;
    // ?silent=1 stores the signed reaction WITHOUT the delta fanout — the
    // deterministic "lost reaction" for the gap-fill device-verify (mirrors
    // /group_post?silent=1).
    final ok = await svc.react(
      gid,
      ref,
      q['emoji'] ?? '👍',
      broadcast: q['silent'] != '1',
    );
    final agg = await svc.reactionsOf(gid);
    return _json(req, {
      'ok': ok,
      'target': ref,
      'reactions': {
        for (final e in (agg[ref] ?? const {}).entries) e.key: e.value.length,
      },
    });
  }

  /// Rename ?group= to ?name= (admins+ only). Reports the folded name back so a
  /// 2-device test can confirm the setName op propagated and folded on both ends.
  Future<void> _groupRenameHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final q = req.uri.queryParameters;
    final gidHex = q['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final gid = NodeId.fromHex(gidHex);
    final ok = await svc.renameGroup(gid, q['name'] ?? '');
    final st = await svc.stateOf(gid);
    return _json(req, {'ok': ok, 'name': st?.name});
  }

  /// Post a message replying to the LAST message in ?group= (?body=). Reports
  /// the reply ref so a 2-device test can confirm the quote resolves.
  Future<void> _groupPostReplyHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final q = req.uri.queryParameters;
    final gidHex = q['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final gid = NodeId.fromHex(gidHex);
    final existing = await svc.messagesOf(gid);
    if (existing.isEmpty) {
      return _json(req, {'ok': false, 'error': 'nothing to reply to'});
    }
    final target = existing.last;
    final posted = await svc.postMessage(
      gid,
      q['body'] ?? '',
      replyTo: target.ref,
    );
    return _json(req, {'ok': posted, 'replyTo': target.ref});
  }

  /// Post an inline image (groups media brick 1): ?group=&path=&body=; reads the
  /// file, downscales it into a size-capped inline attachment, posts, then
  /// reports the encoded dims + base64 length so a 2-device test can confirm the
  /// picture rode WHOLE inside the signed message (no content fetch).
  Future<void> _groupPostImageHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final q = req.uri.queryParameters;
    final gidHex = q['group'], path = q['path'];
    if (gidHex == null || path == null) {
      return _json(req, {'ok': false, 'error': 'need group+path'});
    }
    Uint8List bytes;
    try {
      bytes = await File(path).readAsBytes();
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'unreadable path'});
    }
    final img = await makeInlineImageB64(bytes);
    if (img == null) {
      return _json(req, {'ok': false, 'error': 'not-image-or-too-large'});
    }
    final gid = NodeId.fromHex(gidHex);
    final posted = await svc.postMessage(
      gid,
      q['body'] ?? '',
      attachment: MediaObject(
        kind: 'image',
        dataB64: img.b64,
        w: img.w,
        h: img.h,
      ),
    );
    return _json(req, {
      'ok': posted,
      'w': img.w,
      'h': img.h,
      'b64len': img.b64.length,
    });
  }

  /// Post an inline STICKER (kind='sticker' → borderless render): ?group=&path=;
  /// reads the image file and posts it as a sticker attachment (no caption).
  Future<void> _groupPostStickerHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final q = req.uri.queryParameters;
    final gidHex = q['group'], path = q['path'];
    if (gidHex == null || path == null) {
      return _json(req, {'ok': false, 'error': 'need group+path'});
    }
    Uint8List bytes;
    try {
      bytes = await File(path).readAsBytes();
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'unreadable path'});
    }
    final img = await makeInlineImageB64(bytes);
    if (img == null) {
      return _json(req, {'ok': false, 'error': 'not-image-or-too-large'});
    }
    final posted = await svc.postMessage(
      NodeId.fromHex(gidHex),
      '',
      attachment: MediaObject(
        kind: 'sticker',
        dataB64: img.b64,
        w: img.w,
        h: img.h,
      ),
    );
    return _json(req, {'ok': posted, 'w': img.w, 'h': img.h});
  }

  /// Record ?ms= (default 2000) from the REAL mic and post it to ?group= as an
  /// inline `voice` attachment — the same payload the composer mic produces.
  /// Reports the clip's duration, byte length and sha8 so the receiving device
  /// can prove byte-exactness via /group_state.
  Future<void> _groupPostVoiceHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final gidHex = req.uri.queryParameters['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final ms = int.tryParse(req.uri.queryParameters['ms'] ?? '') ?? 2000;
    final rec = VeilAudioRecorder.create();
    if (rec == null) {
      return _json(req, {
        'ok': false,
        'error': 'recorder unavailable',
      }, status: 500);
    }
    await MacMediaPermissions.requestMicrophone().timeout(
      const Duration(seconds: 5),
      onTimeout: () => false,
    );
    if (!rec.start()) {
      rec.dispose();
      return _json(req, {
        'ok': false,
        'error': 'start failed (permission?)',
      }, status: 500);
    }
    await Future<void>.delayed(Duration(milliseconds: ms));
    final clip = rec.stop();
    rec.dispose();
    if (clip == null || clip.bytes.isEmpty) {
      return _json(req, {'ok': false, 'error': 'empty clip'});
    }
    // ?ref=1 forces the content-path form — the composer's over-cap branch —
    // without recording 45+ seconds of real audio.
    final asRef = req.uri.queryParameters['ref'] == '1';
    String? cid;
    if (asRef) {
      cid = await ref
          .read(messagingServiceProvider)
          .registerGroupContent(clip.bytes, name: 'voice.vop1');
    }
    final posted = await svc.postMessage(
      NodeId.fromHex(gidHex),
      '',
      attachment: MediaObject(
        kind: 'voice',
        dataB64: asRef ? 'QQ==' : base64Encode(clip.bytes),
        w: clip.durationMs > 0 ? clip.durationMs : 1,
        h: 1,
        cid: cid,
      ),
    );
    return _json(req, {
      'ok': posted,
      'cid': ?cid,
      'durationMs': clip.durationMs,
      'bytes': clip.bytes.length,
      'sha8': _sha8(clip.bytes),
    });
  }

  /// Play the LAST inline voice clip of ?group= through the real playback
  /// controller (toggleBytes — no file-store key exists for inline clips),
  /// then report the live play state — proves decode + playback without ears.
  Future<void> _groupPlayVoiceHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final gidHex = req.uri.queryParameters['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final msgs = await svc.messagesOf(NodeId.fromHex(gidHex));
    var last = msgs.where((m) => m.attachment?.kind == 'voice').lastOrNull;
    if (last == null) {
      return _json(req, {'ok': false, 'error': 'no voice message'});
    }
    final refCid = last.attachment!.cid;
    final Uint8List bytes;
    if (refCid != null) {
      // Ref clip: play from the fetched file-store blob (its key = cid).
      final held = await ref.read(storageProvider).loadFile(refCid);
      if (held == null) {
        return _json(req, {
          'ok': false,
          'error': 'blob not held (fetch first)',
        });
      }
      bytes = held;
      await ref
          .read(voicePlayControllerProvider.notifier)
          .toggle(last.ref, refCid);
    } else {
      try {
        bytes = base64Decode(last.attachment!.dataB64);
      } catch (_) {
        return _json(req, {'ok': false, 'error': 'corrupt attachment'});
      }
      await ref
          .read(voicePlayControllerProvider.notifier)
          .toggleBytes(last.ref, bytes);
    }
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final st = ref.read(voicePlayControllerProvider);
    return _json(req, {
      'ok': st.isActive(last.ref),
      'ref': last.ref,
      'cid': ?refCid,
      'durationMs': st.durationMs,
      'positionMs': st.positionMs,
      'playing': st.isPlaying(last.ref),
      'bytes': bytes.length,
      'sha8': _sha8(bytes),
    });
  }

  static String _sha8(Uint8List bytes) =>
      crypto.sha256.convert(bytes).toString().substring(0, 16);

  /// Post a message to ?group= carrying a content-path REF (?cid=) with a
  /// placeholder micro-thumb — the brick-2 verify helper (the real ref-send
  /// path lands with brick 3).
  Future<void> _groupPostRefHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final q = req.uri.queryParameters;
    final gidHex = q['group'], cid = q['cid'];
    if (gidHex == null || cid == null || cid.isEmpty) {
      return _json(req, {'ok': false, 'error': 'need group+cid'});
    }
    final posted = await svc.postMessage(
      NodeId.fromHex(gidHex),
      '',
      attachment: MediaObject(
        kind: 'image',
        dataB64: 'QUFBQQ==',
        w: 1,
        h: 1,
        cid: cid,
      ),
    );
    return _json(req, {'ok': posted, 'cid': cid});
  }

  /// Mint + sign + ship a membership-authorized fetch request for ?cid= of
  /// ?group= to ?holder= — drives the real wire path end to end.
  Future<void> _groupRequestContentHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final q = req.uri.queryParameters;
    final gidHex = q['group'], cid = q['cid'], holder = q['holder'];
    if (gidHex == null || cid == null || holder == null) {
      return _json(req, {'ok': false, 'error': 'need group+cid+holder'});
    }
    final ok = await svc.requestGroupContent(
      NodeId.fromHex(gidHex),
      cid,
      NodeId.fromHex(holder),
    );
    return _json(req, {'ok': ok, 'cid': cid});
  }

  /// The active membership serve grants (holder side) — brick-2 verify.
  Future<void> _contentGrantsHook(HttpRequest req) async {
    final grants = ref.read(messagingServiceProvider).debugGroupServeGrants();
    return _json(req, {'ok': true, 'grants': grants});
  }

  // ── Device group hooks (multi-device epic) ────────────────────────────────

  /// Device-safe crypto smoke: fresh phrase exists only in RAM, signs one
  /// fixed probe through the opaque handle, verifies, then closes/zeroizes.
  Future<void> _sovereignProbeHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    NativeSovereignGroupSigner? signer;
    NativeSovereignGroupSigner? recovered;
    try {
      final phrase = veil.generateMasterPhrase();
      final bundle = veil.createHybrid512SovereignBundle(phrase);
      signer = NativeSovereignGroupSigner.openBundle(bundle, phrase);
      final recoveryCode = veil.generateSovereignRecoveryCode();
      final certificate = veil.exportSovereignRecoveryCertificate(
        bundle,
        phrase,
        recoveryCode,
      );
      recovered = NativeSovereignGroupSigner.openRecoveryCertificate(
        certificate,
        recoveryCode,
      );
      final message = Uint8List.fromList(utf8.encode('xveil-sovereign-probe'));
      final signature = recovered.sign(message);
      final valid = veil.verifySovereignSignature(
        algorithm: recovered.algorithm,
        nodeId: recovered.nodeId.bytes,
        publicKey: recovered.publicKey,
        message: message,
        signature: signature,
      );
      final sameNode = recovered.nodeId == signer.nodeId;
      return _json(req, {
        'ok': valid && sameNode,
        'algorithm': recovered.algorithm,
        'node': recovered.nodeId.short,
        'sameNodeAfterRecovery': sameNode,
        'certificateBytes': certificate.length,
        'publicKeyBytes': recovered.publicKey.length,
        'signatureBytes': signature.length,
      });
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'sovereign probe failed'});
    } finally {
      recovered?.close();
      signer?.close();
    }
  }

  static String? _hexOf(Uint8List? bytes) =>
      bytes?.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

  /// This device's stored identity document, or null when it has none.
  Future<Uint8List?> _ownDocument() =>
      RealVeilStack.storedSovereignDocument(ref.read(storageProvider));

  /// THIS device's own bootstrap invite — its transport key and nonce, out of
  /// the config it booted on.
  ///
  /// Not [RealVeilStack.myInvite]: that one carries the IDENTITY's key by
  /// design, so every device of an identity produces the same string and the
  /// ceremony cannot tell two of them apart, nor address one.
  Future<BootstrapInvite?> _ownDeviceInvite() async {
    final toml = await ref.read(storageProvider).loadNodeConfig();
    if (toml == null) return null;
    final f = identityConfigFields(toml);
    if (f == null) return null;
    return BootstrapInvite(
      publicKey: f.publicKey,
      nonce: f.nonce,
      algo: f.algo,
    );
  }

  /// The three identifiers this device answers to, each from its own source.
  ///
  /// They are easy to confuse and were, for a while, the same number — which is
  /// exactly the defect: two devices restored from one phrase derived one
  /// keypair, so they were not two devices but one node running twice. What
  /// this reports:
  ///
  ///   transport — what the node IS on the wire. Asked of the RUNNING node, not
  ///               recomputed from the config, so a probe cannot agree with
  ///               itself while the node believes something else.
  ///   invite    — what a contact writes down. On a restored device this is the
  ///               MASTER's key, not this device's.
  ///   receive   — where mail is collected, read out of the identity document
  ///               through the FFI.
  ///
  /// On a second device `transport` must differ from the first device's while
  /// `receive` matches it. Equal transport ids across two devices is the bug.
  /// STAND ONLY. Where each ratchet conversation's sending chain stands.
  ///
  /// Read-only cache evidence. A byte match is structural, not authorization;
  /// do not invoke the proof check here, since it can observe a DHT document
  /// and thereby repair the very cold-start state the stand is measuring.
  Future<void> _peerAuthorizationProbe(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peer = req.uri.queryParameters['peer']?.toLowerCase();
    final device = req.uri.queryParameters['device']?.toLowerCase();
    final hex = RegExp(r'^[0-9a-f]{64}$');
    if (peer == null ||
        device == null ||
        !hex.hasMatch(peer) ||
        !hex.hasMatch(device)) {
      return _json(req, {
        'ok': false,
        'error': 'invalid peer/device',
      }, status: 400);
    }
    final native = ref.read(realStackProvider)?.ratchetState;
    if (native == null || native is! PeerAuthorizationStateHandle) {
      return _json(req, {
        'ok': false,
        'error': 'authorization probe unavailable',
      });
    }
    try {
      final authorization = native as PeerAuthorizationStateHandle;
      final snapshot = authorization.exportPeerAuthorization();
      final stored = await ref.read(storageProvider).loadPeerAuthorization();
      final deviceBytes = Uint8List.fromList([
        for (var i = 0; i < 64; i += 2)
          int.parse(device.substring(i, i + 2), radix: 16),
      ]);
      PeerAuthorizationEntry? find(List<PeerAuthorizationEntry> entries) {
        for (final entry in entries) {
          if (entry.peer == peer) return entry;
        }
        return null;
      }

      bool containsDeviceBytes(PeerAuthorizationEntry? entry) {
        if (entry == null) return false;
        final bytes = entry.document;
        for (var i = 0; i <= bytes.length - deviceBytes.length; i++) {
          var matches = true;
          for (var j = 0; j < deviceBytes.length; j++) {
            if (bytes[i + j] != deviceBytes[j]) {
              matches = false;
              break;
            }
          }
          if (matches) return true;
        }
        return false;
      }

      final nativePeer = find(snapshot.entries);
      final storedPeer = find(stored);
      return _json(req, {
        'ok': true,
        'native_entries': snapshot.entries.length,
        'stored_entries': stored.length,
        'peer_in_native': nativePeer != null,
        'peer_in_storage': storedPeer != null,
        'device_bytes_in_native_document': containsDeviceBytes(nativePeer),
        'device_bytes_in_stored_document': containsDeviceBytes(storedPeer),
        'native_parent_documents_with_device_bytes': snapshot.entries
            .where(
              (entry) => entry.peer != device && containsDeviceBytes(entry),
            )
            .length,
        'stored_parent_documents_with_device_bytes': stored
            .where(
              (entry) => entry.peer != device && containsDeviceBytes(entry),
            )
            .length,
      });
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'authorization probe failed'});
    }
  }

  /// A conversation is named by a short hash of its key, never by the key:
  /// the key names who this device talks to. Answers how far a sender has
  /// run ahead of what the other side can still skip to (`MAX_SKIP`).
  Future<void> _ratchetPositionsHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final native = ref.read(realStackProvider)?.ratchetState;
    if (native == null) return _json(req, {'ok': false, 'error': 'no ratchet'});
    String short(List<int> bytes) => blake3Hash(
      Uint8List.fromList(bytes),
    ).take(4).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return _json(req, {
      'ok': true,
      'conversations': [
        for (final key in native.list())
          {
            'conv': short(key),
            // `local_instance ‖ peer_node ‖ peer_instance`: the middle is a
            // public node id, and which NAME the conversation was keyed by
            // (an identity or a device) is exactly what this probe is for.
            if (key.length == 64)
              'peer': key
                  .sublist(16, 20)
                  .map((b) => b.toRadixString(16).padLeft(2, '0'))
                  .join(),
            if (native.sendPosition(key) case final at?) ...{
              'chain': short(at.chain),
              'next': at.next,
            },
            if (native.export(key) case final blob?)
              'tree': _ratchetTreeSummary(blob),
          },
      ],
    });
  }

  /// Which chains of one stored conversation are key trees — read out of the
  /// exported blob, because no FFI call answers it and the stand needs to see
  /// a live conversation move from hash chains to trees.
  ///
  /// Walks `VRC1` to the session, then the `VSR1` layout veil documents on
  /// `RatchetSession::export_state` up to its version-2 tail. Counts and
  /// modes only; no key byte leaves this function.
  static Map<String, Object?> _ratchetTreeSummary(Uint8List blob) {
    var at = 0;
    int u8() => blob[at++];
    int u16() => (u8() << 8) | u8();
    int u32() => (u16() << 16) | u16();
    void skip(int n) => at += n;
    void opt32() {
      if (u8() == 1) skip(32);
    }

    try {
      skip(4 + 1 + 32 + 1 + 8); // VRC1, version, peer_ik, proven, last_used
      if (u8() == 1) skip(u16()); // pending prologue
      skip(4); // session length
      skip(4); // VSR1
      final version = u8();
      if (version < 2) return {'state': version};
      skip(32); // dh_sk
      opt32(); // dh_pk_remote
      skip(32); // rk
      opt32(); // cks
      opt32(); // ckr
      skip(12 + 1); // ns, nr, pn, sent_any
      skip(u32() * 68); // banked hash-chain keys
      skip(64); // pq seed
      if (u8() == 1) skip(1088); // pending ML-KEM ciphertext
      final peerTree = u8() == 1;
      final sendMode = switch (u8()) {
        0 => 'undecided',
        1 => 'chain',
        2 => 'tree',
        final other => 'bad:$other',
      };
      final recvTree = u8() == 1;
      final sendNodes = u32();
      skip(sendNodes * 37);
      final chains = u32();
      var nodes = 0;
      for (var i = 0; i < chains; i++) {
        skip(32);
        final n = u32();
        nodes += n;
        skip(n * 37);
      }
      return {
        'state': version,
        'peer_tree': peerTree,
        'send': sendMode,
        'recv_tree': recvTree,
        'send_nodes': sendNodes,
        'tree_chains': chains,
        'tree_nodes': nodes,
      };
    } on RangeError {
      return {'error': 'blob shorter than its layout'};
    }
  }

  /// STAND ONLY. Drop every ratchet conversation with one peer, the way a
  /// device that lost its state (a reinstall, a restore) has none: from
  /// memory AND from the container, through the same path deleting a chat
  /// takes, so it does not re-persist itself on the next flush. What the live
  /// checks of a peer starting over, and of a frame for a conversation this
  /// side no longer holds, need one end to be.
  ///
  /// `peer` is the full node id, identity or device, as the conversation key
  /// names it (see `/ratchet_positions`).
  Future<void> _ratchetForgetHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final hex = req.uri.queryParameters['peer'] ?? '';
    if (hex.length != 64) {
      return _json(req, {'ok': false, 'error': 'peer must be 64 hex'});
    }
    final ratchet = ref.read(messagingServiceProvider).ratchet;
    if (ratchet == null) {
      return _json(req, {'ok': false, 'error': 'no ratchet'});
    }
    final dropped = await ratchet.forgetPeer(NodeId.fromHex(hex));
    return _json(req, {'ok': true, 'dropped': dropped});
  }

  /// What the installed document lookup answers for a given identity, plus
  /// the native authorize verdict for an optional (identity, pubkey) pair —
  /// the two invisible halves of sibling-row verification.
  Future<void> _docLookupProbeHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final idHex = req.uri.queryParameters['identity'];
    if (idHex == null) return _json(req, {'ok': false, 'error': 'no identity'});
    final id = NodeId.fromHex(idHex);
    final bytes = debugDocumentLookupBytes(id);
    Object? authorizes;
    final pkHex = req.uri.queryParameters['pk'];
    if (pkHex != null && bytes != null) {
      final doc = await RealVeilStack.storedSovereignDocument(
        ref.read(storageProvider),
      );
      if (doc != null) {
        try {
          authorizes = EmbeddedNode.identityDocumentAuthorizes(
            document: doc,
            nodeId: id.bytes,
            publicKey: Uint8List.fromList([
              for (var i = 0; i < pkHex.length; i += 2)
                int.parse(pkHex.substring(i, i + 2), radix: 16),
            ]),
          );
        } catch (caught) {
          authorizes = '$caught';
        }
      }
    }
    return _json(req, {
      'ok': true,
      'identity': idHex,
      'lookupBytes': bytes,
      'authorizes': ?authorizes,
    });
  }

  Future<void> _identityProbeHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final stack = ref.read(realStackProvider);
    if (stack == null) return _json(req, {'ok': false, 'error': 'no stack'});
    final storage = ref.read(storageProvider);

    final transport = (await stack.transport.nodeId()).hex;
    final invite = stack.myInvite.nodeId.hex;
    final receiveBytes = await RealVeilStack.sovereignReceiveAddress(storage);
    final receive = receiveBytes == null ? null : NodeId(receiveBytes).hex;

    final raw = await readSovereignMaterial(storage);
    final files = raw == null ? null : decodeSovereignIdentity(raw);
    final doc = files?[kIdentityDocumentFile];
    final instance = files?[kInstanceIdFile];
    final sigIdx = files?[kDeviceSigKeyIdxFile];

    return _json(req, {
      'ok': true,
      'transport': transport,
      'invite': invite,
      'receive': receive,
      'origin': await storage.getSetting(kIdentityOriginSetting),
      'instance': _hexOf(instance),
      'sigKeyIdx': _hexOf(sigIdx),
      'documentBytes': doc?.length ?? 0,
      'hasMasterConfig':
          (await storage.getSetting(kMasterConfigSetting)) != null,
      // Spelled out so a stand run reads as a verdict rather than three hex
      // strings to compare by eye.
      'inviteIsReceive': receive != null && invite == receive,
      'transportIsInvite': transport == invite,
    });
  }

  /// Link ?peer= as one of MY devices (creates the device group on first use).
  /// The guided QR ceremony without a camera.
  ///
  /// These four hooks are the SAME sequence `DevicesScreen` runs — the QR is
  /// only how the two strings normally travel between two screens, and a
  /// stand has no camera. Nothing here weakens the ceremony: the target still
  /// admits exactly one adoption, and only for a token that a source holding
  /// the encrypted sovereign bundle produced. Debug-only, like every hook in
  /// this file, so release builds have no such surface at all.
  ///
  /// Order: target `/device_invite` → source `/device_link_prepare?invite=`
  /// with the phrase in the body → target `/device_adopt_prepare` with the
  /// token in the body → source `/device_snapshot_send`.
  Future<void> _deviceInviteHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final stack = ref.read(realStackProvider);
    if (stack == null) return _json(req, {'ok': false, 'error': 'no stack'});
    // The DEVICE-LINK spelling, not the contact one. Both devices of an
    // identity hand out the same contact invite by design, so the ceremony
    // cannot open on it — see [DeviceLinkInvite]. This one carries THIS
    // device's own transport key, read from the config it actually booted on.
    final own = await _ownDeviceInvite();
    if (own == null) {
      return _json(req, {'ok': false, 'error': 'no device config'});
    }
    // The document travels WITH the invite — see [DeviceLinkInvite.document]
    // for the deadlock that breaks.
    final link = DeviceLinkInvite(device: own, document: await _ownDocument());
    return _json(req, {
      'ok': true,
      'invite': link.toUri(),
      'nodeId': link.nodeId.hex,
      'identity': stack.myInvite.nodeId.hex,
      // The contact invite too, so a stand can assert the two differ.
      'contactInvite': stack.myInvite.toUri(),
    });
  }

  Future<void> _deviceLinkPrepareHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final invite = req.uri.queryParameters['invite'];
    if (invite == null || invite.isEmpty) {
      return _json(req, {'ok': false, 'error': 'no invite'});
    }
    final phrase = await utf8.decoder.bind(req).join();
    if (phrase.trim().isEmpty) {
      return _json(req, {'ok': false, 'error': 'phrase required'});
    }
    final stack = ref.read(realStackProvider);
    if (stack == null) return _json(req, {'ok': false, 'error': 'no stack'});
    NativeSovereignGroupSigner? sovereign;
    try {
      final link = DeviceLinkInvite.parse(invite);
      final target = link.device;
      final mine = await _ownDeviceInvite();
      if (link.isSelf(
        myDeviceNodeId: mine?.nodeId ?? svc.selfId,
        myIdentityId: svc.selfId,
      )) {
        return _json(req, {'ok': false, 'error': 'self device'});
      }
      // MERGE THE DOCUMENT FIRST. Until this device's document names the
      // sibling, the registry it publishes lists one instance, sealing for
      // "my other devices" finds none, and the snapshot below is deposited
      // for nobody. The sibling's own document arrives with its invite
      // precisely so this can happen before anything is sent.
      final theirDoc = link.document;
      final publicationTime = ref.read(delegationPublicationTimeProvider);
      if (theirDoc != null && theirDoc.isNotEmpty) {
        await adoptCeremonyDocument(
          svc.storage,
          document: theirDoc,
          stagingBase: Directory.systemTemp.path,
          publicationTimeConfig: publicationTime,
        );
      }
      await stack.addContact(target);
      // THE DOCUMENT HALF FIRST, fail-closed — see devices_screen: without
      // it the registry, the mailbox fan-out and every third device's
      // verifier keep living in the document's past. And it must come
      // BEFORE the group half: a tombstoned device refuses here, and when
      // the group had already admitted the id the refusal used to vanish
      // into "linked ok" — measured live as a half-ghost member (control
      // seq 11) frames queue to that no verifier accepts. The reverse
      // mismatch (document names it, group add fails below) is harmless:
      // nothing queues to a non-member, and a retry is idempotent.
      try {
        final outcome = await RealVeilStack.delegateDeviceIntoDocument(
          svc.storage,
          secret: phrase.trim(),
          devicePubkey: target.publicKey,
          stagingBase: Directory.systemTemp.path,
          publicationTimeConfig: publicationTime,
        );
        if (!outcome.documentNamesDevice) {
          // FAIL CLOSED. A group membership added on top of a document that
          // does not name the device is the half-linked state: the group
          // trusts a key no master certified, and every row that device
          // signs fails verification on every peer.
          return _json(req, {
            'ok': false,
            'error':
                'the identity document was not amended — the ceremony '
                'would leave a device the identity does not vouch for',
          });
        }
      } on TombstonedDeviceException catch (e) {
        return _json(req, {'ok': false, 'error': '$e'});
      }
      sovereign = await svc.openLocalSovereign(phrase.trim());
      // RETRO-delegation: members the group admitted before the document
      // learned to grow (measured live: the second device's 17 rows dropped
      // as "signature verify failed" on every newly linked device, because
      // no document any of them received ever named its subkey).
      for (final entry in (await svc.deviceWriterKeys()).entries) {
        if (entry.key == target.nodeId) continue;
        try {
          await RealVeilStack.delegateDeviceIntoDocument(
            svc.storage,
            secret: phrase.trim(),
            devicePubkey: entry.value,
            stagingBase: Directory.systemTemp.path,
            publicationTimeConfig: publicationTime,
          );
        } on TombstonedDeviceException {
          // A revoked OLD member still listed by the group is its own
          // cleanup, not this ceremony's failure.
        }
      }
      final document = await stack.refreshSovereignDocument(svc.storage);
      if (document == null) {
        return _json(req, {'ok': false, 'error': 'identity document was not loaded'});
      }
      // No snapshot yet: the target must record its admission first, or it
      // will refuse the snapshot exactly as it refuses a stranger's.
      if (!await svc.linkDevice(
        target.nodeId,
        sovereign: sovereign,
        broadcastSnapshot: false,
      )) {
        return _json(req, {'ok': false, 'error': 'membership rejected'});
      }
      final token = await svc.createDeviceLinkToken(
        stack.myInvite,
        sourceDevice: mine?.nodeId,
        document: document,
      );
      if (token == null) {
        return _json(req, {'ok': false, 'error': 'token unavailable'});
      }
      return _json(req, {
        'ok': true,
        'token': token.toUri(),
        'deviceGroup': await svc.deviceGroupIdHex(),
      });
    } catch (caught) {
      return _json(req, {'ok': false, 'error': '$caught'});
    } finally {
      sovereign?.close();
    }
  }

  Future<void> _deviceAdoptPrepareHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final raw = await utf8.decoder.bind(req).join();
    if (raw.trim().isEmpty) {
      return _json(req, {'ok': false, 'error': 'token required'});
    }
    try {
      final token = DeviceLinkToken.parse(raw.trim());
      if (token.isExpired(DateTime.now().millisecondsSinceEpoch)) {
        return _json(req, {'ok': false, 'error': 'expired'});
      }
      final stack = ref.read(realStackProvider);
      if (stack == null) return _json(req, {'ok': false, 'error': 'no stack'});
      await stack.addContact(token.sourceInvite);
      final restart = adoptionNeedsNodeRestart(
        runningIdentity: stack.myInvite.nodeId,
        token: token,
      );
      // The mirror of what the source did with our invite's document. Both
      // devices have to end up holding the document that names both, or the
      // link is one-directional: this one would publish a registry of itself
      // alone and have nowhere to send a sync.
      final theirDoc = token.document;
      if (theirDoc != null && theirDoc.isNotEmpty) {
        final merged = await adoptCeremonyDocument(
          ref.read(storageProvider),
          document: theirDoc,
          stagingBase: Directory.systemTemp.path,
          publicationTimeConfig: ref.read(delegationPublicationTimeProvider),
        );
        devLog(() => 'xVeil[link]: source document merged=$merged');
        if (merged && !restart) {
          await stack.refreshSovereignIdentity(ref.read(storageProvider));
        }
      }
      if (!await svc.prepareDeviceAdoption(
        token,
        myDevice: (await _ownDeviceInvite())?.nodeId,
      )) {
        return _json(req, {'ok': false, 'error': 'admission rejected'});
      }
      // Same step as the sheet: a node still running as the throwaway
      // identity restarts as the one it joined.
      await _json(req, {
        'ok': true,
        'group': token.groupId.hex,
        'restarting': restart,
      });
      if (restart) {
        unawaited(ref.read(appControllerProvider.notifier).rebootHostedNodes());
      }
      return;
    } catch (caught) {
      return _json(req, {'ok': false, 'error': '$caught'});
    }
  }

  Future<void> _deviceSnapshotSendHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final count = await svc.broadcastDeviceGroup();
    // Membership first, then everything the identity already holds. The device
    // group says WHO the siblings are and nothing about what was ever said, so
    // a device linked without this adopts the group correctly and shows an
    // empty history — which looks like a working link right up until somebody
    // opens a conversation.
    var seeded = 0;
    for (final device in await svc.otherDeviceIds()) {
      seeded += await svc.seedDevice(device);
    }
    return _json(req, {'ok': count > 0, 'sent': count, 'seeded': seeded});
  }

  Future<void> _deviceLinkHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final peer = req.uri.queryParameters['peer'];
    if (peer == null) return _json(req, {'ok': false, 'error': 'no peer'});
    final phrase = await utf8.decoder.bind(req).join();
    if (phrase.trim().isEmpty) {
      return _json(req, {'ok': false, 'error': 'phrase required'});
    }
    NativeSovereignGroupSigner? sovereign;
    var ok = false;
    String? error;
    Map<String, Object?>? diag;
    try {
      sovereign = await svc.openLocalSovereign(phrase.trim());
      ok = await svc.linkDevice(NodeId.fromHex(peer), sovereign: sovereign);
      if (!ok) {
        diag = await svc.debugSovereignLinkDiagnostics(
          sovereign,
          NodeId.fromHex(peer),
        );
      }
    } catch (caught) {
      ok = false;
      error = '$caught';
    } finally {
      sovereign?.close();
    }
    return _json(req, {
      'ok': ok,
      'deviceGroup': await svc.deviceGroupIdHex(),
      'error': ?error,
      'diag': ?diag,
    });
  }

  /// Stand repair: drop a devices.gid pointer whose bundle is gone (refused
  /// for a live group). Reports the sovereign credential kind so the operator
  /// can tell whether a link phrase must match an existing blob.
  Future<void> _deviceGroupClearHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final cleared = await svc.clearStaleDeviceGroupPointer();
    final gid = await svc.deviceGroupIdHex();
    return _json(req, {
      'ok': cleared,
      'deviceGroup': gid,
      'credential': await svc.sovereignCredentialKind(),
      // What "false" means here, because it is not a failure. This clears a
      // pointer that nothing backs; a group this identity really holds is left
      // alone on purpose. Without the sentence the answer reads as a broken
      // endpoint, and on the stand it cost a detour: the same `{"ok":false}`
      // arrived for "nothing to clear" and for "refused to clear a live one".
      if (!cleared)
        'note': gid == null
            ? 'nothing to clear — this identity has no device group'
            : 'the device group is live and backed by state, so the pointer '
                  'was left alone; use device_revoke to remove a member, or '
                  'start over on this identity to drop the group',
    });
  }

  /// Stand probe for the seed-content gap: build the REAL own-device seed
  /// for ?peer= and report, per writer key, how many of the bundle's rows
  /// ship in its 'g' — so "the seeder withholds another writer's rows" is a
  /// number, not a theory. Metadata only, no bodies.
  Future<void> _deviceSeedProbeHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final peerHex = req.uri.queryParameters['peer'];
    if (peerHex == null) return _json(req, {'ok': false, 'error': 'no peer'});
    final gidHex = await svc.deviceGroupIdHex();
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final gid = NodeId.fromHex(gidHex);
    final bundle = await svc.load(gid);
    if (bundle == null) return _json(req, {'ok': false, 'error': 'no bundle'});
    Map<String, int> byWriter(Iterable<dynamic> rows) {
      final out = <String, int>{};
      for (final row in rows) {
        String writer;
        int? epoch;
        bool enc;
        if (row is GroupMessage) {
          writer = row.authorPubKey.isEmpty
              ? 'identity'
              : NodeId(blake3Hash(row.authorPubKey)).short;
          epoch = row.membershipEpoch;
          enc = row.isEncrypted;
        } else {
          final m = row as Map;
          final pk = (m['apk'] ?? m['authorPubKey']) as String?;
          writer = pk == null
              ? 'identity'
              : NodeId(blake3Hash(base64Decode(pk))).short;
          epoch = (m['me'] as num?)?.toInt();
          enc = m['e'] != null || m['enc'] != null;
        }
        final key = '$writer|${enc ? 'enc:$epoch' : 'clear'}';
        out[key] = (out[key] ?? 0) + 1;
      }
      return out;
    }

    final seed =
        jsonDecode(
              svc.snapshotJson(
                bundle,
                recipient: NodeId.fromHex(peerHex),
                ownDevice: true,
              ),
            )
            as Map<String, dynamic>;
    // The receive-side first act, run here against our own wire: every row
    // that fails the parse round-trip is a row every ingest silently loses.
    final parsed = <GroupMessage>[];
    var parseNulls = 0;
    for (final row in (seed['g'] as List? ?? const [])) {
      final m = GroupMessage.fromJson(row);
      if (m == null) {
        parseNulls++;
      } else {
        parsed.add(m);
      }
    }
    final gid2 = bundle.manifest.groupId;
    final invalid = [
      for (final m in parsed)
        if (!(m.groupId == gid2 && svc.debugValidMessage(gid2, m))) m,
    ];
    return _json(req, {
      'ok': true,
      'bundleRows': bundle.messages.length,
      'bundleByWriter': byWriter(bundle.messages),
      'shippedRows': (seed['g'] as List? ?? const []).length,
      'shippedByWriter': byWriter(seed['g'] as List? ?? const []),
      'parseNulls': parseNulls,
      'parsedByWriter': byWriter(parsed),
      'invalidAfterParse': invalid.length,
      'invalidByWriter': byWriter(invalid),
      'kkEpochs': bundle.localEpochKeys.keys.toList(),
      'envelopes': bundle.epochEnvelopes.length,
    });
  }

  /// NEW device side of the handshake: adopt ?group= as MY device group (the
  /// id travels the QR channel in the real flow).
  Future<void> _deviceAdoptHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final gidHex = req.uri.queryParameters['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final ok = await svc.adoptDeviceGroup(NodeId.fromHex(gidHex));
    return _json(req, {'ok': ok, 'deviceGroup': ok ? gidHex : null});
  }

  /// Revoke device ?peer= (removeMember → the fold rotates the epoch).
  Future<void> _deviceRevokeHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final peer = req.uri.queryParameters['peer'];
    if (peer == null) return _json(req, {'ok': false, 'error': 'no peer'});
    final phrase = await utf8.decoder.bind(req).join();
    if (phrase.trim().isEmpty) {
      return _json(req, {'ok': false, 'error': 'phrase required'});
    }
    NativeSovereignGroupSigner? sovereign;
    var ok = false;
    // Why it did not work, kept. `catch (_) { ok = false }` answered a bare
    // `{"ok":false}` to a wrong phrase, a peer that is not a member, and a
    // signer that would not open — three different things to do next, told
    // apart by nothing. Hit on the stand: a revoke refused and there was no
    // way to learn whether the phrase or the peer was the problem.
    String? why;
    var docRevoked = false;
    try {
      sovereign = await svc.openLocalSovereign(phrase);
      // The TOMBSTONE first, mirroring the production screen: a group that
      // still lists a device whose key is dead is cosmetic, while a group
      // that forgot a device the document still certifies is the dangerous
      // half — and it used to be reported as a successful revoke.
      final revocation = await RealVeilStack.revokeDeviceFromDocument(
        ref.read(storageProvider),
        secret: phrase.trim(),
        deviceId: NodeId.fromHex(peer).bytes,
        stagingBase: Directory.systemTemp.path,
      );
      docRevoked = revocation == DocumentRevocation.tombstoned;
      if (!revocation.keyIsRetired) {
        why =
            'the document still certifies this device key — a certificate '
            'identity cannot be revoked through the phrase path, and no '
            'membership change was made';
      } else {
        ok = await svc.revokeDevice(NodeId.fromHex(peer), sovereign: sovereign);
        if (!ok) {
          why =
              'the key is tombstoned, but the group refused the membership '
              'removal — the peer may not be a member, or this identity may '
              'not own the device group';
        }
        final stack = ref.read(realStackProvider);
        final announced = stack != null &&
            await svc.announceCurrentIdentityDocument(
              stack,
              isCurrent: () =>
                  identical(_groupSvc(), svc) &&
                  identical(ref.read(realStackProvider), stack),
            );
        if (ok && !announced) {
          ok = false;
          why = 'the device was removed locally but publication was not confirmed';
        }
      }
    } catch (caught) {
      ok = false;
      why = '$caught';
    } finally {
      sovereign?.close();
    }
    return _json(req, {'ok': ok, 'docRevoked': docRevoked, 'error': ?why});
  }

  /// My device group's state: id + members + epoch (null id = not linked).
  /// Stand repair: drop index entries that nothing backs (`?apply=1`).
  ///
  /// Dry by default — an accidental call reports and changes nothing. One
  /// unbacked entry disables shared-content GC entirely, and these are debris
  /// from the index race; the race itself is closed, so this is a one-time
  /// clean-up rather than a recurring sweep.
  Future<void> _groupIndexRepairHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final apply = req.uri.queryParameters['apply'] == '1';
    final ghosts = await svc.repairIndexGhosts(apply: apply);
    return _json(req, {
      'ok': true,
      'applied': apply,
      'count': ghosts.length,
      'ids': ghosts,
    });
  }

  /// Stand observer: every trace one group id has left in the store
  /// (`?group=<hex>`).
  ///
  /// For a "ghost" — indexed, no bundle, no tombstone — the question is
  /// whether the bundle blob was never written or was written and lost. The
  /// settings namespace answers it: a `file:`/`ondisk:` key for the bundle
  /// means chunks existed, a kind hint means the group was known well enough
  /// to classify. Read-only, and it reports key NAMES, never values.
  Future<void> _groupTraceHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final hex = req.uri.queryParameters['group']?.trim();
    if (hex == null || hex.isEmpty) {
      return _json(req, {'ok': false, 'error': 'group required'}, status: 400);
    }
    final storage = ref.read(storageProvider);
    final keys = await storage.settingsKeys();
    final hits = [
      for (final key in keys)
        if (key.contains(hex)) key,
    ];
    final svc = _groupSvc();
    return _json(req, {
      'ok': true,
      'group': hex,
      'settingsKeysMentioning': hits,
      'hasBundleBlob': await storage.hasFile('group:$hex'),
      'indexed': svc == null
          ? null
          : (await svc.indexedGroups()).any((row) => row.hex == hex),
    });
  }

  /// Stand observer: the group index with the one fact it cannot otherwise
  /// show — whether a bundle actually backs each id.
  ///
  /// An indexed id with no bundle and no deletion tombstone stops
  /// shared-content GC outright, and nothing else can name one.
  /// What this device can actually SHOW for each group, keyed by group hex.
  ///
  /// The count of stored rows says a message arrived. It says nothing about
  /// whether the person will see it: an encrypted row whose epoch key is
  /// missing is stored, counted, and invisible. Measuring the first and
  /// reporting the second is how a broken device sync passes for a working one
  /// — it did here, twice.
  ///
  /// The preview is what the chat list itself renders, so it answers the
  /// question the person is actually asking.
  Future<Map<String, String>> _previews(GroupService svc) async {
    final out = <String, String>{};
    for (final row in await svc.listGroups()) {
      out[row.groupId.hex] = row.preview;
    }
    return out;
  }

  /// Why the newest message in a group does or does not verify.
  ///
  /// Every layer above this reports the same thing for a message that fails its
  /// author binding — nothing at all. It is stored, filtered out of every read
  /// and skipped by every send, and none of those say why. This asks the
  /// predicate itself and prints its inputs, so the answer is a measurement
  /// rather than a deduction from three silences.
  /// Every epoch descriptor this device accepts for a group, and whether the
  /// key it holds matches each — the measurement that told two "epoch 1"s
  /// apart. `/group_state` reports ONE epoch number and one key list, and both
  /// devices answered "epoch 1, one key", which is exactly how a forked group
  /// looks from there.
  Future<void> _epochProbeHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final gidHex = req.uri.queryParameters['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final gid = NodeId.fromHex(gidHex);
    final bundle = await svc.load(gid);
    if (bundle == null) {
      return _json(req, {'ok': false, 'error': 'unknown group'});
    }
    final state = await svc.stateOf(gid);
    return _json(req, {
      'ok': true,
      'foldedEpoch': state?.epoch,
      'foldedCommitment': state?.epochDescriptor?.keyCommitment.substring(
        0,
        16,
      ),
      'heldEpochs': bundle.localEpochKeys.keys.toList()..sort(),
      'descriptors': svc.debugEpochDescriptors(bundle),
      'chains': svc.debugMessageChains(bundle),
      'control': svc.debugControlLog(bundle),
    });
  }

  Future<void> _whyInvalidHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final gid = req.uri.queryParameters['group'];
    if (gid == null) return _json(req, {'ok': false, 'error': 'no group'});
    final b = await svc.load(NodeId.fromHex(gid));
    if (b == null || b.messages.isEmpty) {
      return _json(req, {'ok': false, 'error': 'no messages'});
    }
    final m = b.messages.last;
    final doc = await RealVeilStack.storedSovereignDocument(
      ref.read(storageProvider),
    );
    return _json(req, {
      'ok': true,
      'author': m.author.hex,
      'authorShort': m.author.hex.substring(0, 8),
      'selfId': svc.selfId.hex.substring(0, 8),
      'authorPubKey': m.authorPubKey.length,
      // Does the ORIGINAL rule hold — is the signing key the author's own?
      'hashBinds':
          m.authorPubKey.length == 32 &&
          NodeId(blake3Hash(m.authorPubKey)) == m.author,
      'haveDocument': doc != null && doc.isNotEmpty,
      // And does the document vouch for this key on the author's behalf?
      'documentAuthorizes': doc == null || m.authorPubKey.length != 32
          ? false
          : EmbeddedNode.identityDocumentAuthorizes(
              document: doc,
              nodeId: m.author.bytes,
              publicKey: m.authorPubKey,
            ),
      'verdict': svc.debugMessageIsValid(b.manifest.groupId, m),
    });
  }

  Future<void> _groupIndexHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final rows = await svc.indexedGroups();
    final previews = await _previews(svc);
    return _json(req, {
      'ok': true,
      'total': rows.length,
      'ghosts': [
        for (final row in rows)
          if (!row.hasBundle && !row.tombstoned) row.hex,
      ],
      'groups': [
        for (final row in rows)
          {
            'id': row.hex,
            'short': row.hex.length >= 8 ? row.hex.substring(0, 8) : row.hex,
            'bundle': row.hasBundle,
            'tombstoned': row.tombstoned,
            // WHAT IS IN IT, not just that a bundle exists. "The group is on
            // both devices" was the question this hook could answer, and the
            // one worth asking is "the same CONTENT is". A seeded device with
            // an empty bundle passes the first and fails the second, and the
            // difference is the whole of a history backfill.
            'messages':
                (await svc.load(NodeId.fromHex(row.hex)))?.messages.length ?? 0,
            // READABLE, not merely present. A row that is stored and cannot be
            // decrypted counts the same as one that can, so a count answers
            // "did it arrive" and never "can it be shown" — and the difference
            // is the whole of a device that displays an empty conversation.
            // Reported as the number of messages whose text this device can
            // actually produce, beside the number it holds.
            'preview': previews[row.hex] ?? '',
          },
      ],
    });
  }

  Future<void> _devicesHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final hex = await svc.deviceGroupIdHex();
    if (hex == null) {
      return _json(req, {'ok': true, 'deviceGroup': null, 'members': []});
    }
    final gid = NodeId.fromHex(hex);
    final bundle = await svc.load(gid);
    final st = await svc.stateOf(gid);
    final messaging = ref.read(messagingServiceProvider);
    final now = DateTime.now();
    final members = <Map<String, dynamic>>[];
    for (final m in (st?.members ?? {}).values) {
      if (bundle?.manifest.isSovereignDevice == true &&
          m.nodeId == bundle?.manifest.owner) {
        continue;
      }
      // How long a device has been away is what tells you it is safe to unlink
      // — a member list alone cannot distinguish "my other phone" from "a
      // handset wiped in August that still collects every snapshot".
      final seen = await messaging.lastSeen(m.nodeId);
      // What the devices screen judges an unlink offer by: the queue's own
      // silence, which a never-heard device has too.
      final silent = await messaging.silentSince(m.nodeId);
      final silence = await messaging.silentFor(m.nodeId);
      members.add({
        'id': m.nodeId.hex,
        'short': m.nodeId.short,
        'role': m.role.name,
        'lastSeenMs': seen?.millisecondsSinceEpoch,
        'awayMs': seen == null ? null : now.difference(seen).inMilliseconds,
        'queued': messaging.debugPendingFor(m.nodeId.hex),
        'silentSinceMs': silent?.millisecondsSinceEpoch,
        'unlinkOffered': suggestUnlinkingAfter(silence),
      });
    }
    return _json(req, {
      'ok': true,
      'deviceGroup': hex,
      'sovereign': bundle?.manifest.isSovereignDevice ?? false,
      'sovereignOwner': bundle?.manifest.isSovereignDevice == true
          ? bundle!.manifest.owner.hex
          : null,
      'epoch': st?.epoch,
      'members': members,
    });
  }

  /// Append a sync event (?kind=&key=&v=) to my device group — brick verify.
  Future<void> _devicePostEventHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final q = req.uri.queryParameters;
    final kind = DeviceSyncKind.fromName(q['kind']);
    final key = q['key'];
    if (kind == null || key == null || key.isEmpty) {
      return _json(req, {'ok': false, 'error': 'need kind+key'});
    }
    // ?p= carries a RAW JSON payload (event-order test scenarios); the legacy
    // ?v= single-value form stays for the older bricks' verifies.
    Map<String, dynamic> payload = {'v': q['v'] ?? ''};
    final rawP = q['p'];
    if (rawP != null && rawP.isNotEmpty) {
      try {
        final d = jsonDecode(rawP);
        if (d is Map) payload = Map<String, dynamic>.from(d);
      } catch (_) {
        return _json(req, {'ok': false, 'error': 'bad p json'});
      }
    }
    final ok = await svc.postDeviceEvent(
      DeviceSyncEvent(
        kind: kind,
        key: key,
        tsMs: DateTime.now().millisecondsSinceEpoch,
        payload: payload,
      ),
    );
    return _json(req, {'ok': ok});
  }

  /// The folded device-sync state (kind|key → payload/ts) — brick verify.
  Future<void> _deviceEventsHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final folded = await svc.deviceSyncState();
    return _json(req, {
      'ok': true,
      'events': {
        for (final e in folded.entries)
          '${e.key.$1.name}|${e.key.$2}': {
            'ts': e.value.tsMs,
            'payload': e.value.payload,
          },
      },
    });
  }

  // ── Personal cloud hooks ────────────────────────────────────────────────

  /// Import deterministic in-memory bytes into the real deniable cloud path.
  /// Small and debug-only: this lets the two-device stand prove index + blob
  /// replication without writing a cleartext fixture to either device.
  /// Per-row preview report: which rows name a preview, and whether this
  /// device actually holds its bytes. `?pull=1` asks for the missing ones
  /// first, which is what a Storage row does when it scrolls into view — so
  /// one call answers "can a preview reach this device" without a screenshot.
  Future<void> _cloudThumbsHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudServiceProvider);
    if (service == null) {
      return _json(req, {'ok': false, 'error': 'cloud unavailable'});
    }
    final pull = (req.uri.queryParameters['pull'] ?? '') == '1';
    final storage = ref.read(storageProvider);
    final rows = <Map<String, Object?>>[];
    for (final item in await service.listItems()) {
      final thumb = item.thumbContentId;
      if (thumb == null) continue;
      var here = await storage.hasFile(thumb);
      var pulled = false;
      if (!here && pull) {
        pulled = await service.ensureThumbnail(item);
        here = await storage.hasFile(thumb);
      }
      rows.add({
        'name': item.name,
        'thumb': thumb,
        'here': here,
        'local':
            item.contentId != null && await storage.hasFile(item.contentId!),
        if (pull) 'pulled': pulled,
      });
    }
    return _json(req, {
      'ok': true,
      'vouched': (await service.thumbnailContentIds()).length,
      'rows': rows,
    });
  }

  Future<void> _cloudPutHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudServiceProvider);
    if (service == null) {
      return _json(req, {'ok': false, 'error': 'cloud unavailable'});
    }
    final q = req.uri.queryParameters;
    final size = int.tryParse(q['size'] ?? '') ?? 32768;
    final seed = int.tryParse(q['seed'] ?? '') ?? 17;
    if (size < 0 || size > 4 * 1024 * 1024) {
      return _json(req, {'ok': false, 'error': 'size must be 0..4194304'});
    }
    final name = (q['name']?.trim().isNotEmpty ?? false)
        ? q['name']!.trim()
        : 'cloud-probe-$seed.bin';
    final bytes = Uint8List.fromList([
      for (var i = 0; i < size; i++) (seed + i * 31) & 0xff,
    ]);
    try {
      final item = await service.importContent(
        name: name,
        size: bytes.length,
        readRange: (offset, length) async =>
            Uint8List.fromList(bytes.sublist(offset, offset + length)),
      );
      return _json(req, {
        'ok': true,
        'id': item.id,
        'cid': item.contentId,
        'size': item.size,
        'replicas': service.replicaCount(item),
      });
    } catch (e) {
      return _json(req, {
        'ok': false,
        'error': 'cloud import failed',
        'detail': '$e',
      });
    }
  }

  /// Materialized cloud index and verified local replica state.
  /// Folder sync, headless. The screen needs a native directory picker and a
  /// human; these drive the same controller so a pass can be verified on the
  /// stand rather than only in tests.
  Future<void> _folderSyncStateHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final views = ref.read(folderSyncControllerProvider);
    return _json(req, {
      'ok': true,
      'pairs': [
        for (final view in views)
          {
            'id': view.pair.id,
            'local': view.pair.localPath,
            'folder': view.pair.cloudFolderId,
            'conflicts': view.conflicts.toList()..sort(),
            'lastPassAtMs': view.lastPassAtMs,
            'refused': view.lastRefusal,
            'busy': view.busy,
          },
      ],
    });
  }

  Future<void> _folderSyncAddHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final path = req.uri.queryParameters['path'];
    if (path == null || path.isEmpty) {
      return _json(req, {'ok': false, 'error': 'no path'}, status: 400);
    }
    final id =
        req.uri.queryParameters['id'] ??
        'pair-${DateTime.now().microsecondsSinceEpoch}';
    final refusal = await ref
        .read(folderSyncControllerProvider.notifier)
        .addPair(
          localPath: path,
          cloudFolderId: req.uri.queryParameters['folder'],
          id: id,
        );
    return _json(req, folderSyncAddHookAnswer(id: id, refusal: refusal));
  }

  Future<void> _folderSyncRemoveHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final id = req.uri.queryParameters['pair'];
    if (id == null || id.isEmpty) {
      return _json(req, {'ok': false, 'error': 'no pair'}, status: 400);
    }
    await ref.read(folderSyncControllerProvider.notifier).removePair(id);
    return _json(req, {'ok': true});
  }

  Future<void> _folderSyncRunHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final id = req.uri.queryParameters['pair'];
    // The controller loads its pairs asynchronously on first read, so a hook
    // called right after launch would otherwise be told the pair is unknown.
    await ref.read(folderSyncControllerProvider.notifier).reload();
    final views = ref.read(folderSyncControllerProvider);
    final match = views.where((view) => view.pair.id == id);
    if (match.isEmpty) {
      return _json(req, {'ok': false, 'error': 'unknown pair'});
    }
    final report = await ref
        .read(folderSyncControllerProvider.notifier)
        .runOnce(match.first.pair);
    if (report == null) {
      return _json(req, {'ok': false, 'error': 'cloud unavailable or busy'});
    }
    return _json(req, {
      'ok': true,
      'refused': report.refusedReason,
      'applied': [
        for (final action in report.applied)
          '${action.kind.name}:${action.path}',
      ],
      'failed': [
        for (final entry in report.failed)
          '${entry.$1.kind.name}:${entry.$1.path}: ${entry.$2}',
      ],
      'conflicts': report.conflicts.toList()..sort(),
      'ambiguous': report.ambiguous.toList()..sort(),
    });
  }

  Future<void> _folderSyncResolveHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final q = req.uri.queryParameters;
    final id = q['pair'];
    final path = q['path'];
    if (id == null || path == null) {
      return _json(req, {'ok': false, 'error': 'need pair+path'}, status: 400);
    }
    await ref
        .read(folderSyncControllerProvider.notifier)
        .resolveConflict(id, path, keepLocal: q['keep'] != 'cloud');
    return _json(req, {'ok': true});
  }

  Future<void> _cloudStateHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudServiceProvider);
    if (service == null) {
      return _json(req, {'ok': false, 'error': 'cloud unavailable'});
    }
    final rows = await service.listItems(
      includeDeleted: req.uri.queryParameters['deleted'] == '1',
    );
    final items = <Map<String, Object?>>[];
    for (final item in rows) {
      items.add({
        'id': item.id,
        'name': item.name,
        'kind': item.kind.name,
        'cid': item.contentId,
        'size': item.size,
        'revision': item.revision,
        'heads': item.kind == CloudItemKind.note
            ? service.noteHeads(item).length
            : 1,
        'deleted': item.deleted,
        'folder': item.folderId,
        'folderEffective': service.effectiveFolderId(item),
        'local': await service.isLocal(item),
        'replicas': service.replicaCount(item),
      });
    }
    return _json(req, {
      'ok': true,
      'mode': service.profile.mode.name,
      'selected': service.profile.selectedItemIds.toList()..sort(),
      'folders': [
        for (final folder in service.listFolders())
          {
            'id': folder.id,
            'name': folder.name,
            'revision': folder.revision,
            'parent': folder.parentId,
            'parentEffective': service.effectiveFolderParents()[folder.id],
          },
      ],
      'items': items,
    });
  }

  /// Shared-document metadata only: no epoch keys, sealed envelopes,
  /// ciphertext or decrypted operation bytes ever leave the process.
  Future<void> _cloudDocumentStateHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudDocumentReplicationServiceProvider);
    final nodeBoot = ref.read(nodeBootStateProvider);
    if (service == null) {
      return _json(req, {'ok': false, 'error': 'documents unavailable'});
    }
    final documents = await service.listDocuments();
    final pending = await service.pendingInvites();
    return _json(req, {
      'ok': true,
      'canMutate': service.canMutate,
      'realTransport': ref.read(realStackProvider) != null,
      'node': nodeBoot == null
          ? null
          : {'phase': nodeBoot.phase.name, 'message': nodeBoot.message},
      'documents': [
        for (final document in documents)
          {
            'id': document.root.documentId.hex,
            'owner': document.root.owner.hex,
            'kind': document.root.kind.name,
            'codec': document.root.codec,
            'generation': document.root.generation,
            'epoch': document.currentEpoch,
            'role': document.localRole?.name,
            'members': {
              for (final member in document.members.entries)
                member.key: member.value.name,
            },
          },
      ],
      'pending': [
        for (final invite in pending)
          {
            'id': invite.frame.root.documentId.hex,
            'owner': invite.sender.hex,
            'kind': invite.frame.root.kind.name,
            'receivedAt': invite.receivedAtMs,
          },
      ],
    });
  }

  /// Durable shared-document frame metadata only. The exact wire payload is
  /// deliberately never exposed by the debug hook.
  Future<void> _cloudDocumentOutboxHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final documentId = req.uri.queryParameters['id'];
    final frames = (await ref.read(storageProvider).pendingOutboxFrames())
        .where(
          (frame) =>
              (frame.frameId.startsWith('doc:') ||
                  frame.frameId.startsWith('docc:')) &&
              (documentId == null || frame.frameId.contains(documentId)),
        )
        .toList(growable: false);
    return _json(req, {
      'ok': true,
      'count': frames.length,
      'frames': [
        for (final frame in frames)
          {'id': frame.frameId, 'peer': frame.peerHex},
      ],
    });
  }

  Future<void> _cloudDocumentCreateHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudDocumentReplicationServiceProvider);
    if (service == null || !service.canMutate) {
      return _json(req, {'ok': false, 'error': 'documents unavailable'});
    }
    final q = req.uri.queryParameters;
    final role =
        CloudDocumentRole.fromName(q['role']) ?? CloudDocumentRole.editor;
    if (role == CloudDocumentRole.owner) {
      return _json(req, {'ok': false, 'error': 'role must be editor/viewer'});
    }
    try {
      final kind = switch (q['kind']) {
        null || 'note' => CloudDocumentKind.note,
        'tasks' || 'taskList' => CloudDocumentKind.taskList,
        'calendar' => CloudDocumentKind.calendar,
        'files' || 'fileCollection' => CloudDocumentKind.fileCollection,
        _ => null,
      };
      if (kind == null) {
        return _json(req, {'ok': false, 'error': 'bad kind'});
      }
      final codec = switch (kind) {
        CloudDocumentKind.note => cloudRichTextCodecV1,
        CloudDocumentKind.taskList => cloudTaskListCodecV1,
        CloudDocumentKind.calendar => cloudCalendarCodecV1,
        CloudDocumentKind.fileCollection => cloudFileCollectionCodecV1,
      };
      final created = await service.createDocument(kind: kind, codec: codec);
      if (created == null) {
        return _json(req, {'ok': false, 'error': 'create rejected'});
      }
      CloudDocumentMutationResult? granted;
      final peerHex = q['peer'];
      if (peerHex != null) {
        granted = await service.grant(
          created.documentId,
          NodeId.fromHex(peerHex),
          role,
        );
      }
      return _json(req, {
        'ok': peerHex == null || granted != null,
        'id': created.documentId,
        'granted': granted != null,
        'fullyQueued': granted?.fullyQueued,
        'failed': granted?.failedRecipients.map((peer) => peer.hex).toList(),
      });
    } catch (error) {
      return _json(req, {'ok': false, 'error': '$error'});
    }
  }

  Future<void> _cloudDocumentAclHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudDocumentReplicationServiceProvider);
    final q = req.uri.queryParameters;
    final documentId = q['id'];
    final action = q['action'];
    if (service == null || documentId == null || action == null) {
      return _json(req, {'ok': false, 'error': 'need documents+id+action'});
    }
    try {
      CloudDocumentMutationResult? result;
      if (action == 'rotate') {
        result = await service.rotateEpoch(documentId);
      } else {
        final peerHex = q['peer'];
        if (peerHex == null) {
          return _json(req, {'ok': false, 'error': 'need peer'});
        }
        final peer = NodeId.fromHex(peerHex);
        switch (action) {
          case 'grant':
            final role = CloudDocumentRole.fromName(q['role']);
            if (role != CloudDocumentRole.editor &&
                role != CloudDocumentRole.viewer) {
              return _json(req, {'ok': false, 'error': 'bad role'});
            }
            result = await service.grant(documentId, peer, role!);
            break;
          case 'role':
            final role = CloudDocumentRole.fromName(q['role']);
            if (role != CloudDocumentRole.editor &&
                role != CloudDocumentRole.viewer) {
              return _json(req, {'ok': false, 'error': 'bad role'});
            }
            result = await service.setRole(documentId, peer, role!);
            break;
          case 'revoke':
            result = await service.revoke(documentId, peer);
            break;
          case 'resend':
            final ok = await service.resendInvite(documentId, peer);
            return _json(req, {'ok': ok, 'id': documentId});
          default:
            return _json(req, {'ok': false, 'error': 'bad action'});
        }
      }
      return _json(req, {
        'ok': result != null,
        'id': documentId,
        'fullyQueued': result?.fullyQueued,
        'failed': result?.failedRecipients.map((peer) => peer.hex).toList(),
      });
    } catch (error) {
      return _json(req, {'ok': false, 'error': '$error'});
    }
  }

  /// Owner-only physical compaction. The response is structural metadata;
  /// neither checkpoint cleartext nor encrypted payload bytes are exposed.
  Future<void> _cloudDocumentCompactHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudDocumentReplicationServiceProvider);
    final id = req.uri.queryParameters['id'];
    if (service == null || id == null) {
      return _json(req, {'ok': false, 'error': 'need documents+id'});
    }
    final result = await service.compactDocument(id);
    return _json(req, {
      'ok': result != null,
      'id': id,
      'generation': result?.generation,
      'controlsBefore': result?.controlsBefore,
      'operationsBefore': result?.operationsBefore,
      'envelopesBefore': result?.envelopesBefore,
      'payloadsBefore': result?.payloadsBefore,
      'operationsAfter': result?.operationsAfter,
      'fullyQueued': result?.fullyQueued,
      'failed': result?.failedRecipients.map((peer) => peer.hex).toList(),
    });
  }

  /// Starts the same signed convergence round used by automatic compaction.
  /// Only bounded structural counters are exposed on this loopback debug hook.
  Future<void> _cloudDocumentQuiesceHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudDocumentReplicationServiceProvider);
    final id = req.uri.queryParameters['id'];
    if (service == null || id == null) {
      return _json(req, {'ok': false, 'error': 'need documents+id'});
    }
    final started = await service.requestQuiescence(id, ignoreThreshold: true);
    final status = service.quiescenceStatus(id);
    return _json(req, {
      'ok': started,
      'id': id,
      'required': status?.requiredEditors.length,
      'acknowledged': status?.acknowledgedEditors.length,
      'complete': status?.complete,
    });
  }

  Future<void> _cloudDocumentAdoptHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudDocumentReplicationServiceProvider);
    final id = req.uri.queryParameters['id'];
    if (service == null || id == null) {
      return _json(req, {'ok': false, 'error': 'need documents+id'});
    }
    return _json(req, {'ok': await service.adopt(id), 'id': id});
  }

  /// Drives the encrypted rich-text layer while returning only length/digest
  /// metadata. Decrypted text exists in RAM for this loopback-only request and
  /// is never echoed or written to disk by the hook.
  Future<void> _cloudDocumentRichHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudDocumentReplicationServiceProvider);
    final q = req.uri.queryParameters;
    final id = q['id'];
    final action = q['action'] ?? 'probe';
    if (service == null || id == null) {
      return _json(req, {'ok': false, 'error': 'need documents+id'});
    }
    try {
      var state = await service.loadRichText(id);
      if (state == null) {
        return _json(req, {'ok': false, 'error': 'rich document unavailable'});
      }
      CloudDocumentMutationResult? mutation;
      if (action == 'save') {
        final text = q['text'];
        if (text == null) {
          return _json(req, {'ok': false, 'error': 'need text'});
        }
        final style = q['style'] == 'bold'
            ? const CloudRichTextStyle(bold: true)
            : const CloudRichTextStyle();
        mutation = await service.saveRichText(
          id,
          base: state.snapshot,
          text: text,
          styles: List.filled(text.characters.length, style),
        );
      } else if (action == 'delete') {
        mutation = await service.deleteRichTextDocument(
          id,
          parentOperationIds: state.snapshot.headOperationIds,
        );
      } else if (action != 'probe') {
        return _json(req, {'ok': false, 'error': 'bad action'});
      }
      if (action != 'probe' && mutation == null) {
        return _json(req, {'ok': false, 'error': 'mutation rejected'});
      }
      if (mutation != null) state = await service.loadRichText(id);
      if (state == null) {
        return _json(req, {'ok': false, 'error': 'reload failed'});
      }
      final bytes = utf8.encode(state.snapshot.text);
      return _json(req, {
        'ok': true,
        'id': id,
        'bytes': bytes.length,
        'sha256': crypto.sha256.convert(bytes).toString(),
        'heads': state.snapshot.headOperationIds.length,
        'epoch': state.currentEpoch,
        'role': state.localRole?.name,
        'deleted': state.snapshot.isDeleted,
        'recovered': state.snapshot.hasConcurrentRecovery,
        'invalid': state.snapshot.invalidOperationIds.length,
        'unavailable': state.snapshot.unavailableOperationIds.length,
        'fullyQueued': mutation?.fullyQueued,
      });
    } catch (error) {
      return _json(req, {'ok': false, 'error': '$error'});
    }
  }

  /// Drives encrypted task/calendar collections. Cleartext fields are accepted
  /// only on loopback, materialized only in RAM, and never echoed. The response
  /// contains bounded structural metadata plus a digest of canonical rows.
  Future<void> _cloudDocumentCollectionHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudDocumentReplicationServiceProvider);
    final q = req.uri.queryParameters;
    final id = q['id'];
    final action = q['action'] ?? 'probe';
    if (service == null || id == null) {
      return _json(req, {'ok': false, 'error': 'need documents+id'});
    }
    try {
      var state = await service.loadCollection(id);
      if (state == null) {
        return _json(req, {
          'ok': false,
          'error': 'collection document unavailable',
        });
      }
      CloudDocumentMutationResult? mutation;
      final heads = state.snapshot.headOperationIds;
      switch (action) {
        case 'probe':
          break;
        case 'task_create':
          if (state.kind != CloudDocumentKind.taskList) {
            return _json(req, {'ok': false, 'error': 'not tasks'});
          }
          final title = q['title']?.trim();
          if (title == null || title.isEmpty) {
            return _json(req, {'ok': false, 'error': 'need title'});
          }
          final entityId = service.newCollectionEntityId();
          mutation = await service.appendCollectionEdits(id, [
            CloudCollectionEdit.create(
              entityId,
              CloudTask(
                id: entityId,
                title: title,
                notes: q['notes'] ?? '',
                completed: false,
                dueAtMs: int.tryParse(q['due'] ?? ''),
                position: state.tasks.length,
              ).toFields(),
            ),
          ], parentOperationIds: heads);
          break;
        case 'task_toggle_first':
          if (state.kind != CloudDocumentKind.taskList || state.tasks.isEmpty) {
            return _json(req, {'ok': false, 'error': 'no task'});
          }
          final task = state.tasks.first;
          mutation = await service.appendCollectionEdits(id, [
            CloudCollectionEdit.patch(task.id, {'completed': !task.completed}),
          ], parentOperationIds: heads);
          break;
        case 'event_create':
          if (state.kind != CloudDocumentKind.calendar) {
            return _json(req, {'ok': false, 'error': 'not calendar'});
          }
          final title = q['title']?.trim();
          final start = int.tryParse(q['start'] ?? '');
          final end = int.tryParse(q['end'] ?? '');
          if (title == null ||
              title.isEmpty ||
              start == null ||
              end == null ||
              end < start) {
            return _json(req, {'ok': false, 'error': 'need title/start/end'});
          }
          final entityId = service.newCollectionEntityId();
          mutation = await service.appendCollectionEdits(id, [
            CloudCollectionEdit.create(
              entityId,
              CloudCalendarEvent(
                id: entityId,
                title: title,
                notes: q['notes'] ?? '',
                startAtMs: start,
                endAtMs: end,
                allDay: q['all_day'] == '1',
                location: q['location'] ?? '',
              ).toFields(),
            ),
          ], parentOperationIds: heads);
          break;
        case 'delete_first':
          final firstId = state.snapshot.rows.firstOrNull?.id;
          if (firstId == null) {
            return _json(req, {'ok': false, 'error': 'collection empty'});
          }
          mutation = await service.appendCollectionEdits(id, [
            CloudCollectionEdit.delete(firstId),
          ], parentOperationIds: heads);
          break;
        default:
          return _json(req, {'ok': false, 'error': 'bad action'});
      }
      if (action != 'probe' && mutation == null) {
        return _json(req, {'ok': false, 'error': 'mutation rejected'});
      }
      if (mutation != null) state = await service.loadCollection(id);
      if (state == null) {
        return _json(req, {'ok': false, 'error': 'reload failed'});
      }
      final canonical = Uint8List.fromList(
        utf8.encode(
          jsonEncode([
            for (final row in state.snapshot.rows)
              {
                'id': row.id,
                'fields': {
                  for (final key in row.fields.keys.toList()..sort())
                    key: row.fields[key],
                },
              },
          ]),
        ),
      );
      try {
        return _json(req, {
          'ok': true,
          'id': id,
          'kind': state.kind.name,
          'count': state.snapshot.rows.length,
          'sha256': crypto.sha256.convert(canonical).toString(),
          'heads': state.snapshot.headOperationIds.length,
          'epoch': state.currentEpoch,
          'role': state.localRole?.name,
          'invalid': state.snapshot.invalidOperationIds.length,
          'unavailable': state.snapshot.unavailableOperationIds.length,
          'fullyQueued': mutation?.fullyQueued,
        });
      } finally {
        canonical.fillRange(0, canonical.length, 0);
      }
    } catch (error) {
      return _json(req, {'ok': false, 'error': '$error'});
    }
  }

  Future<void> _cloudNoteSaveHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudServiceProvider);
    final q = req.uri.queryParameters;
    final title = q['title'];
    final body = q['body'];
    if (service == null || title == null || body == null) {
      return _json(req, {'ok': false, 'error': 'need cloud+title+body'});
    }
    try {
      final item = await service.saveTextNote(
        itemId: q['id'],
        expectedRevision: int.tryParse(q['revision'] ?? ''),
        expectedContentId: q['cid'],
        mergeParentContentIds: q['parents']
            ?.split(',')
            .where((value) => value.isNotEmpty),
        title: title,
        body: body,
      );
      return _json(req, {
        'ok': true,
        'id': item.id,
        'cid': item.contentId,
        'size': item.size,
        'revision': item.revision,
        'heads': service.noteHeads(item).length,
      });
    } on CloudEditConflict catch (conflict) {
      return _json(req, {
        'ok': false,
        'error': 'conflict',
        'revision': conflict.current.revision,
        'cid': conflict.current.contentId,
      });
    } catch (error) {
      return _json(req, {'ok': false, 'error': '$error'});
    }
  }

  /// Verify/decrypt a note entirely in RAM and return only a digest/length;
  /// the debug hook never writes or returns cleartext note content.
  Future<void> _cloudNoteProbeHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudServiceProvider);
    final id = req.uri.queryParameters['id'];
    if (service == null || id == null) {
      return _json(req, {'ok': false, 'error': 'need cloud+id'});
    }
    final item = (await service.listItems())
        .where((candidate) => candidate.id == id)
        .firstOrNull;
    if (item == null || item.kind != CloudItemKind.note) {
      return _json(req, {'ok': false, 'error': 'note not found'});
    }
    try {
      final body = await service.loadTextNote(item);
      final bytes = utf8.encode(body);
      return _json(req, {
        'ok': true,
        'id': item.id,
        'revision': item.revision,
        'heads': service.noteHeads(item).length,
        'bytes': bytes.length,
        'sha256': crypto.sha256.convert(bytes).toString(),
      });
    } catch (error) {
      return _json(req, {'ok': false, 'error': '$error'});
    }
  }

  /// Folder metadata mutations for the stand: create/rename/delete a flat
  /// personal-cloud folder. Names travel as query text; no content bytes.
  Future<void> _cloudFolderHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudServiceProvider);
    final q = req.uri.queryParameters;
    if (service == null) {
      return _json(req, {'ok': false, 'error': 'cloud unavailable'});
    }
    try {
      switch (q['action'] ?? 'create') {
        case 'create':
          final name = q['name'];
          if (name == null) {
            return _json(req, {'ok': false, 'error': 'need name'});
          }
          final folder = await service.createFolder(
            name,
            parentId: q['parent'],
          );
          return _json(req, {
            'ok': true,
            'id': folder.id,
            'name': folder.name,
            'revision': folder.revision,
            'parent': folder.parentId,
          });
        case 'move':
          final id = q['id'];
          if (id == null) {
            return _json(req, {'ok': false, 'error': 'need id'});
          }
          final parent = q['parent'];
          final moved = await service.moveFolder(
            id,
            parent == null || parent.isEmpty ? null : parent,
          );
          return _json(req, {
            'ok': true,
            'id': moved.id,
            'parent': moved.parentId,
            'revision': moved.revision,
          });
        case 'rename':
          final id = q['id'];
          final name = q['name'];
          if (id == null || name == null) {
            return _json(req, {'ok': false, 'error': 'need id+name'});
          }
          final folder = await service.renameFolder(id, name);
          return _json(req, {
            'ok': true,
            'id': folder.id,
            'name': folder.name,
            'revision': folder.revision,
          });
        case 'delete':
          final id = q['id'];
          if (id == null) {
            return _json(req, {'ok': false, 'error': 'need id'});
          }
          await service.deleteFolder(id);
          return _json(req, {'ok': true, 'id': id});
        default:
          return _json(req, {'ok': false, 'error': 'bad action'});
      }
    } catch (error) {
      return _json(req, {'ok': false, 'error': '$error'});
    }
  }

  Future<void> _cloudMoveHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudServiceProvider);
    final q = req.uri.queryParameters;
    final id = q['id'];
    if (service == null || id == null) {
      return _json(req, {'ok': false, 'error': 'need cloud+id'});
    }
    final folder = q['folder'];
    try {
      final moved = await service.moveItemToFolder(
        id,
        folder == null || folder.isEmpty ? null : folder,
      );
      return _json(req, {
        'ok': true,
        'id': moved.id,
        'folder': moved.folderId,
        'folderEffective': service.effectiveFolderId(moved),
        'revision': moved.revision,
      });
    } catch (error) {
      return _json(req, {'ok': false, 'error': '$error'});
    }
  }

  Future<void> _cloudFetchHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudServiceProvider);
    final id = req.uri.queryParameters['id'];
    if (service == null || id == null) {
      return _json(req, {'ok': false, 'error': 'need cloud+id'});
    }
    final item = (await service.listItems())
        .where((row) => row.id == id)
        .firstOrNull;
    if (item == null) return _json(req, {'ok': false, 'error': 'not found'});
    final started = await service.ensureLocal(item);
    return _json(req, {
      'ok': started,
      'id': id,
      'local': await service.isLocal(item),
    });
  }

  Future<void> _cloudVerifyHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudServiceProvider);
    if (service == null) {
      return _json(req, {'ok': false, 'error': 'cloud unavailable'});
    }
    final result = await service.verifyAll(
      repair: req.uri.queryParameters['repair'] == '1',
    );
    return _json(req, {'ok': true, 'verified': result});
  }

  Future<void> _cloudDeleteHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudServiceProvider);
    final id = req.uri.queryParameters['id'];
    if (service == null || id == null) {
      return _json(req, {'ok': false, 'error': 'need cloud+id'});
    }
    await service.deleteItem(id);
    return _json(req, {'ok': true, 'id': id});
  }

  Future<void> _cloudProfileHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudServiceProvider);
    if (service == null) {
      return _json(req, {'ok': false, 'error': 'cloud unavailable'});
    }
    final raw = req.uri.queryParameters['mode'];
    final mode = CloudReplicationMode.values
        .where((candidate) => candidate.name == raw)
        .firstOrNull;
    if (mode == null) {
      return _json(req, {'ok': false, 'error': 'bad mode'});
    }
    await service.setReplicationMode(mode);
    return _json(req, {'ok': true, 'mode': mode.name});
  }

  Future<void> _cloudShareHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudServiceProvider);
    final q = req.uri.queryParameters;
    final id = q['id'];
    final peer = q['peer'];
    if (service == null || id == null || peer == null) {
      return _json(req, {'ok': false, 'error': 'need cloud+id+peer'});
    }
    final item = (await service.listItems())
        .where((candidate) => candidate.id == id)
        .firstOrNull;
    if (item == null) return _json(req, {'ok': false, 'error': 'not found'});
    final ok = await service.shareWithContact(item, NodeId.fromHex(peer));
    return _json(req, {
      'ok': ok,
      'id': id,
      'cid': item.contentId,
      'peer': peer,
    });
  }

  Future<void> _cloudPublicCreateHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final cloud = ref.read(cloudServiceProvider);
    final capabilities = ref.read(cloudCapabilityServiceProvider);
    final id = req.uri.queryParameters['id'];
    if (cloud == null || capabilities == null || id == null) {
      return _json(req, {
        'ok': false,
        'error': 'need cloud capability service+id',
      });
    }
    final item = (await cloud.listItems())
        .where((candidate) => candidate.id == id)
        .firstOrNull;
    if (item == null) return _json(req, {'ok': false, 'error': 'not found'});
    try {
      final share = await capabilities.createShare(item);
      return _json(req, {
        'ok': true,
        'shareId': share.shareId,
        'itemId': share.itemId,
        'cid': share.contentId,
        'expiresAtMs': share.expiresAtMs,
        'historyRecorded': share.historyRecorded,
        'hostingState': share.hostingState.name,
        'link': share.link,
      });
    } catch (error) {
      return _json(req, {'ok': false, 'error': '$error'});
    }
  }

  Future<void> _cloudPublicListHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudCapabilityServiceProvider);
    if (service == null) {
      return _json(req, {'ok': false, 'error': 'unavailable'});
    }
    final shares = await service.listShares();
    return _json(req, {
      'ok': true,
      'shares': [
        for (final share in shares)
          {
            'shareId': share.shareId,
            'itemId': share.itemId,
            'cid': share.contentId,
            'expiresAtMs': share.expiresAtMs,
            'historyRecorded': share.historyRecorded,
            'hostingState': share.hostingState.name,
          },
      ],
    });
  }

  Future<void> _cloudPublicRevokeHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudCapabilityServiceProvider);
    final shareId = req.uri.queryParameters['share'];
    if (service == null || shareId == null) {
      return _json(req, {'ok': false, 'error': 'need service+share'});
    }
    final result = await service.revokeWithStatus(shareId);
    return _json(req, {
      'ok': result.revoked,
      'cleanupPending': result.cleanupPending,
    });
  }

  Future<void> _cloudPublicDownloadHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final cloud = ref.read(cloudServiceProvider);
    final capabilities = ref.read(cloudCapabilityServiceProvider);
    final link = req.uri.queryParameters['link'];
    if (cloud == null || capabilities == null || link == null) {
      return _json(req, {
        'ok': false,
        'error': 'need cloud capability service+link',
      });
    }
    try {
      final capability = await capabilities.download(link);
      final item = await cloud.adoptCapability(capability);
      return _json(req, {
        'ok': true,
        'id': item.id,
        'cid': item.contentId,
        'size': item.size,
      });
    } catch (error) {
      return _json(req, {'ok': false, 'error': '$error'});
    }
  }

  /// Folder bearer share: create (?id=folderId), revoke (?action=revoke&share=)
  /// or refresh (?action=refresh&share=&id=folderId) — the last re-publishes
  /// the listing from the folder's current tree.
  Future<void> _cloudFolderShareHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final cloud = ref.read(cloudServiceProvider);
    final capabilities = ref.read(cloudCapabilityServiceProvider);
    final q = req.uri.queryParameters;
    if (cloud == null || capabilities == null) {
      return _json(req, {
        'ok': false,
        'error': 'need cloud capability service',
      });
    }
    try {
      switch (q['action'] ?? 'create') {
        case 'create':
          final folderId = q['id'];
          if (folderId == null) {
            return _json(req, {'ok': false, 'error': 'need id'});
          }
          final folder = cloud
              .listFolders()
              .where((entry) => entry.id == folderId)
              .firstOrNull;
          final entries = await cloud.buildFolderListingEntries(folderId);
          if (folder == null || entries == null) {
            return _json(req, {'ok': false, 'error': 'folder not found'});
          }
          final share = await capabilities.createFolderShare(
            folderId: folderId,
            folderName: folder.name,
            entries: entries,
          );
          return _json(req, {
            'ok': true,
            'shareId': share.shareId,
            'folderId': share.folderId,
            'listingRevision': share.listingRevision,
            'hostingState': share.hostingState.name,
            'link': share.link,
          });
        case 'refresh':
          final share = q['share'];
          final folderId = q['id'];
          if (share == null || folderId == null) {
            return _json(req, {'ok': false, 'error': 'need share+id'});
          }
          final folder = cloud
              .listFolders()
              .where((entry) => entry.id == folderId)
              .firstOrNull;
          final entries = await cloud.buildFolderListingEntries(folderId);
          if (folder == null || entries == null) {
            return _json(req, {'ok': false, 'error': 'folder not found'});
          }
          final ok = await capabilities.refreshFolderShare(
            share,
            folderName: folder.name,
            entries: entries,
          );
          return _json(req, {'ok': ok});
        case 'revoke':
          final share = q['share'];
          if (share == null) {
            return _json(req, {'ok': false, 'error': 'need share'});
          }
          final result = await capabilities.revokeFolderShareWithStatus(share);
          return _json(req, {
            'ok': result.revoked,
            'cleanupPending': result.cleanupPending,
          });
        default:
          return _json(req, {'ok': false, 'error': 'bad action'});
      }
    } catch (error) {
      return _json(req, {'ok': false, 'error': '$error'});
    }
  }

  Future<void> _cloudFolderShareListHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudCapabilityServiceProvider);
    if (service == null) {
      return _json(req, {'ok': false, 'error': 'unavailable'});
    }
    return _json(req, {
      'ok': true,
      'shares': [
        for (final share in await service.listFolderSharesSettled())
          {
            'shareId': share.shareId,
            'folderId': share.folderId,
            'name': share.folderName,
            'listingRevision': share.listingRevision,
            'hostingState': share.hostingState.name,
            'expiresAtMs': share.expiresAtMs,
          },
      ],
    });
  }

  /// Open a received folder link and return its listing tree (names/sizes,
  /// no content bytes).
  Future<void> _cloudFolderOpenHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudCapabilityServiceProvider);
    final link = req.uri.queryParameters['link'];
    if (service == null || link == null) {
      return _json(req, {'ok': false, 'error': 'need service+link'});
    }
    try {
      final listing = await service.fetchFolderListing(link);
      return _json(req, {
        'ok': true,
        'name': listing.name,
        'revision': listing.revision,
        'entries': _listingJson(listing.entries),
      });
    } catch (error) {
      return _json(req, {'ok': false, 'error': '$error'});
    }
  }

  List<Map<String, Object?>> _listingJson(
    List<CloudFolderListingEntry> entries,
  ) => [
    for (final entry in entries)
      if (entry.isFolder)
        {
          'type': 'folder',
          'name': entry.name,
          'entries': _listingJson(entry.entries!),
        }
      else
        {
          'type': 'file',
          'name': entry.name,
          'size': entry.size,
          'cid': entry.manifest!.contentId,
          if (entry.mime != null) 'mime': entry.mime,
        },
  ];

  /// Fetch one file from a folder link (?link=&cid=) into the content store
  /// and adopt it into the local cloud index.
  Future<void> _cloudFolderFetchHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final cloud = ref.read(cloudServiceProvider);
    final capabilities = ref.read(cloudCapabilityServiceProvider);
    final q = req.uri.queryParameters;
    final link = q['link'];
    final cid = q['cid'];
    if (cloud == null || capabilities == null || link == null || cid == null) {
      return _json(req, {'ok': false, 'error': 'need service+link+cid'});
    }
    try {
      final listing = await capabilities.fetchFolderListing(link);
      final entry = _findListingFile(listing.entries, cid);
      if (entry == null) {
        return _json(req, {'ok': false, 'error': 'file not in listing'});
      }
      final capability = await capabilities.downloadFolderFile(link, entry);
      final item = await cloud.adoptCapability(capability);
      return _json(req, {
        'ok': true,
        'id': item.id,
        'cid': item.contentId,
        'size': item.size,
      });
    } catch (error) {
      return _json(req, {'ok': false, 'error': '$error'});
    }
  }

  CloudFolderListingEntry? _findListingFile(
    List<CloudFolderListingEntry> entries,
    String contentId,
  ) {
    for (final entry in entries) {
      if (entry.isFolder) {
        final found = _findListingFile(entry.entries!, contentId);
        if (found != null) return found;
      } else if (entry.manifest!.contentId == contentId) {
        return entry;
      }
    }
    return null;
  }

  /// Native CLOUD-2B F0 smoke: bind/register the same secret alias and identity
  /// on two endpoint ids. Both app id and service key must stay stable without
  /// depending on sovereign node id; seed buffers are always scrubbed.
  Future<void> _cloudCapabilityProbeHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final transport = ref.read(veilTransportProvider);
    if (transport is! VeilFlutterTransport) {
      return _json(req, {'ok': false, 'error': 'native transport unavailable'});
    }
    final random = Random.secure();
    if (req.uri.queryParameters['bind_only'] == '1') {
      final name =
          'probe-${List.generate(12, (_) => random.nextInt(256)).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';
      final firstApp = await transport.bindCapabilityEndpoint(
        name: name,
        endpointId: 37,
      );
      final firstAppId = Uint8List.fromList(firstApp.appId);
      final secondApp = await transport.bindCapabilityEndpoint(
        name: name,
        endpointId: 39,
      );
      final stable = listEquals(firstAppId, secondApp.appId);
      await firstApp.close();
      await secondApp.close();
      return _json(req, {
        'ok': stable,
        'stableCapabilityAppId': stable,
        'capabilityAppId': firstAppId
            .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
            .join(),
      });
    }
    final seedMaterial = Uint8List.fromList([
      for (var i = 0; i < 32; i++) random.nextInt(256),
    ]);
    final firstSeed = Uint8List.fromList(seedMaterial);
    final secondSeed = Uint8List.fromList(seedMaterial);
    seedMaterial.fillRange(0, seedMaterial.length, 0);
    final name =
        'probe-${List.generate(12, (_) => random.nextInt(256)).map((byte) => byte.toRadixString(16).padLeft(2, '0')).join()}';
    VeilCapabilityEndpoint? first;
    VeilCapabilityEndpoint? second;
    try {
      first = await transport.hostCapabilityEndpoint(
        identitySeed: firstSeed,
        name: name,
        endpointId: 50,
      );
      final firstPublicKey = Uint8List.fromList(first.servicePublicKey);
      final firstAppId = Uint8List.fromList(first.appId);
      second = await transport.hostCapabilityEndpoint(
        identitySeed: secondSeed,
        name: name,
        endpointId: 51,
      );
      final stableServiceKey = listEquals(
        firstPublicKey,
        second.servicePublicKey,
      );
      final stableCapabilityAppId = listEquals(firstAppId, second.appId);
      await first.close();
      await second.close();
      await second.close();
      return _json(req, {
        'ok': stableServiceKey && stableCapabilityAppId,
        'servicePublicKey': firstPublicKey
            .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
            .join(),
        'capabilityAppId': firstAppId
            .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
            .join(),
        'seedZeroized':
            firstSeed.every((byte) => byte == 0) &&
            secondSeed.every((byte) => byte == 0),
        'stableServiceKey': stableServiceKey,
        'stableCapabilityAppId': stableCapabilityAppId,
        'withdrawIdempotent': true,
      });
    } catch (error) {
      return _json(req, {
        'ok': false,
        'error': 'capability service probe failed',
        'detail': '$error',
        'seedZeroized':
            firstSeed.every((byte) => byte == 0) &&
            secondSeed.every((byte) => byte == 0),
      });
    } finally {
      firstSeed.fillRange(0, firstSeed.length, 0);
      secondSeed.fillRange(0, secondSeed.length, 0);
      await first?.close();
      await second?.close();
    }
  }

  /// Debug-only cross-device proof for the native provider-slot protocol.
  /// Every device derives the same ephemeral service identity and app id from
  /// a public test tag, but publishes it in its explicit distinct slot. The
  /// request/response stays anonymous and carries only the slot as proof; no
  /// sovereign identity or secret seed is returned or written to disk.
  /// Public file directory under a nickname.
  /// `?action=publish&id=<folderId>&title=<t>` | withdraw | status
  ///        | `resolve&nick=<nickname>` | `resolve&node=<hex>`
  Future<void> _cloudPublicDirHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final dir = ref.read(publicDirectoryServiceProvider);
    final cloud = ref.read(cloudServiceProvider);
    final capabilities = ref.read(cloudCapabilityServiceProvider);
    final q = req.uri.queryParameters;
    final action = q['action'] ?? 'status';
    if (dir == null) {
      return _json(req, {'ok': false, 'error': 'public directory unavailable'});
    }
    try {
      await dir.start();
      switch (action) {
        case 'status':
          final s = dir.status;
          return _json(req, {
            'ok': true,
            'published': s.isPublished,
            'withdrawalPending': s.withdrawalPending,
            'publicationPending': s.publicationPending,
            'cleanupPending': s.cleanupPending,
            if (s.title != null) 'title': s.title,
            if (s.shareId != null) 'shareId': s.shareId,
            if (s.lastPublishedAtMs != null) 'ts': s.lastPublishedAtMs,
          });
        case 'publish':
          final folderId = q['id'];
          if (cloud == null || capabilities == null || folderId == null) {
            return _json(req, {'ok': false, 'error': 'need cloud+id'});
          }
          final folder = cloud
              .listFolders()
              .where((entry) => entry.id == folderId)
              .firstOrNull;
          final entries = await cloud.buildFolderListingEntries(folderId);
          if (folder == null || entries == null) {
            return _json(req, {'ok': false, 'error': 'folder not found'});
          }
          final share = await capabilities.createFolderShare(
            folderId: folderId,
            folderName: folder.name,
            entries: entries,
          );
          // The service replaces + revokes any prior directory's share; we
          // only clean up THIS share if publishing itself failed.
          final result = await dir.publishWithStatus(
            folderId: folderId,
            shareId: share.shareId,
            link: share.link,
            title: (q['title']?.trim().isNotEmpty ?? false)
                ? q['title']!.trim()
                : folder.name,
          );
          if (!result.accepted) await capabilities.revokeFolderShare(share.shareId);
          return _json(req, {
            'ok': result.published,
            'accepted': result.accepted,
            'cleanupPending': result.cleanupPending,
            'shareId': share.shareId,
          });
        case 'withdraw':
          await dir.withdraw();
          return _json(req, {
            'ok': !dir.status.isPublished,
            'withdrawalPending': dir.status.withdrawalPending,
          });
        case 'resolve':
          final pointer = q['node'] != null
              ? await dir.resolveByNodeId(NodeId.fromHex(q['node']!))
              : await dir.resolveByNickname(q['nick'] ?? '');
          if (pointer == null) {
            return _json(req, {'ok': false, 'error': 'no directory'});
          }
          return _json(req, {
            'ok': true,
            'owner': pointer.owner.hex,
            'title': pointer.title,
            'link': pointer.link,
            'expiresAtMs': pointer.expiresAtUnixMs,
          });
        default:
          return _json(req, {'ok': false, 'error': 'bad action'});
      }
    } catch (e) {
      return _json(req, {'ok': false, 'error': '$e'});
    }
  }

  /// Shared ACL folder (fileCollection document) verify surface.
  /// `?doc=<documentId>&action=list|add|remove|fetch|host_state|reconcile`
  ///   add:    `&id=<personal cloud item id>` — shares it (manifest inline)
  ///   remove: `&entry=<row id>`
  ///   fetch:  `&entry=<row id>` — member downloads bytes via the member path
  Future<void> _cloudSharedFolderHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(cloudDocumentReplicationServiceProvider);
    final cloud = ref.read(cloudServiceProvider);
    final q = req.uri.queryParameters;
    final doc = q['doc'];
    final action = q['action'] ?? 'list';
    if (service == null || (doc == null && action != 'host_state')) {
      return _json(req, {'ok': false, 'error': 'need documents+doc'});
    }
    try {
      switch (action) {
        case 'host_state':
          // Every device of an identity derives the SAME member host seed and
          // alias, so providerSlot is the only field that tells two of them
          // apart on the wire. Report it: a two-device check has nothing else
          // to observe, and a silent collision looks exactly like success.
          int? providerSlot;
          String? providerSlotError;
          try {
            providerSlot =
                await (service.memberProviderSlot?.call() ?? Future.value(0));
          } catch (error) {
            providerSlotError = '$error'; // e.g. past the device limit
          }
          return _json(req, {
            'ok': true,
            'providerSlot': ?providerSlot,
            'providerSlotError': ?providerSlotError,
            'hosts': {
              for (final entry in service.memberHostDiagnostics().entries)
                entry.key: {
                  'epoch': entry.value.epoch,
                  'servable': entry.value.servable,
                  'requestsSeen': entry.value.seen,
                  'requestsAnswered': entry.value.answered,
                  'leaseRemainingMs': entry.value.leaseRemainingMs,
                },
            },
          });
        case 'reconcile':
          await service.reconcileMemberHosting();
          return _json(req, {'ok': true});
        case 'list':
          final files = await service.loadSharedFolder(doc!);
          if (files == null) {
            return _json(req, {'ok': false, 'error': 'folder unavailable'});
          }
          return _json(req, {
            'ok': true,
            'files': [
              for (final entry in files)
                {
                  'entry': entry.id,
                  'name': entry.name,
                  'cid': entry.contentId,
                  'size': entry.size,
                  if (entry.mime != null) 'mime': entry.mime,
                  'path': entry.path,
                  'manifest': entry.manifest != null,
                  'local': await service.isSharedFileLocal(entry.contentId),
                },
            ],
          });
        case 'add':
          final itemId = q['id'];
          if (cloud == null || itemId == null) {
            return _json(req, {'ok': false, 'error': 'need cloud+id'});
          }
          final item = (await cloud.listItems())
              .where((row) => row.id == itemId)
              .firstOrNull;
          final cid = item?.contentId;
          if (item == null || cid == null) {
            return _json(req, {'ok': false, 'error': 'item not found'});
          }
          final manifestJson = await cloud.manifestJsonFor(cid);
          if (manifestJson == null) {
            return _json(req, {'ok': false, 'error': 'manifest missing'});
          }
          final result = await service.addSharedFolderFile(
            doc!,
            name: item.name,
            contentId: cid,
            size: item.size,
            mime: item.mime,
            manifest: manifestJson,
          );
          return _json(req, {'ok': result != null, 'cid': cid});
        case 'remove':
          final entry = q['entry'];
          if (entry == null) {
            return _json(req, {'ok': false, 'error': 'need entry'});
          }
          final result = await service.removeSharedFolderFile(doc!, entry);
          return _json(req, {'ok': result != null});
        case 'fetch':
          final entry = q['entry'];
          if (entry == null) {
            return _json(req, {'ok': false, 'error': 'need entry'});
          }
          final fetched = await service.downloadSharedFolderFile(doc!, entry);
          if (fetched == null) {
            return _json(req, {'ok': false, 'error': 'fetch failed'});
          }
          return _json(req, {
            'ok': true,
            'cid': fetched.contentId,
            'size': fetched.size,
            'local': await service.isSharedFileLocal(fetched.contentId),
          });
        default:
          return _json(req, {'ok': false, 'error': 'bad action'});
      }
    } catch (e) {
      return _json(req, {'ok': false, 'error': '$e'});
    }
  }

  Future<void> _cloudMultiProviderHostHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final transport = ref.read(veilTransportProvider);
    final tag = req.uri.queryParameters['tag'];
    final slot = int.tryParse(req.uri.queryParameters['slot'] ?? '');
    if (transport is! VeilFlutterTransport ||
        tag == null ||
        !RegExp(r'^[A-Za-z0-9_-]{1,48}$').hasMatch(tag) ||
        slot == null ||
        slot < 0 ||
        slot >= 8) {
      return _json(req, {
        'ok': false,
        'error': 'need transport+tag+slot(0..7)',
      });
    }
    await _closeMultiProviderProbe(tag);
    final seed = Uint8List.fromList(
      crypto.sha256.convert(utf8.encode('xveil-mp-seed-v1:$tag')).bytes,
    );
    VeilCapabilityEndpoint? endpoint;
    try {
      endpoint = await transport.hostCapabilityEndpoint(
        identitySeed: seed,
        name: 'xveil-mp-app-v1:$tag',
        endpointId: 52,
        providerSlot: slot,
      );
      final hosted = endpoint;
      final subscription = hosted.messages.listen((wire) async {
        try {
          final decoded = jsonDecode(utf8.decode(wire));
          if (decoded is! Map || decoded['tag'] != tag) return;
          final returnService = Uint8List.fromList(
            base64Url.decode(base64Url.normalize(decoded['return'] as String)),
          );
          final returnApp = Uint8List.fromList(
            base64Url.decode(base64Url.normalize(decoded['app'] as String)),
          );
          final returnEndpoint = decoded['endpoint'] as int;
          final nonce = decoded['nonce'] as String;
          if (returnService.length != 32 ||
              returnApp.length != 32 ||
              returnEndpoint <= 0 ||
              returnEndpoint > 0xffff ||
              nonce.length > 128) {
            return;
          }
          await hosted.sendAnonymous(
            servicePublicKey: returnService,
            targetAppId: returnApp,
            targetEndpointId: returnEndpoint,
            data: Uint8List.fromList(
              utf8.encode(
                jsonEncode({'tag': tag, 'nonce': nonce, 'slot': slot}),
              ),
            ),
          );
        } catch (_) {}
      });
      _multiProviderProbes[tag] = (
        endpoint: hosted,
        subscription: subscription,
        slot: slot,
      );
      return _json(req, {
        'ok': true,
        'tag': tag,
        'slot': slot,
        'service': base64Url.encode(hosted.servicePublicKey),
        'app': base64Url.encode(hosted.appId),
        'endpoint': hosted.endpointId,
        'seedZeroized': seed.every((byte) => byte == 0),
      });
    } catch (error) {
      await endpoint?.close();
      return _json(req, {'ok': false, 'error': '$error'});
    } finally {
      seed.fillRange(0, seed.length, 0);
    }
  }

  Future<void> _cloudMultiProviderRequestHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final transport = ref.read(veilTransportProvider);
    final q = req.uri.queryParameters;
    final tag = q['tag'];
    if (transport is! VeilFlutterTransport || tag == null) {
      return _json(req, {'ok': false, 'error': 'need transport+tag'});
    }
    VeilCapabilityEndpoint? endpoint;
    StreamSubscription<Uint8List>? subscription;
    final response = Completer<Map<String, dynamic>>();
    final random = Random.secure();
    final seed = Uint8List.fromList([
      for (var i = 0; i < 32; i++) random.nextInt(256),
    ]);
    try {
      final service = Uint8List.fromList(
        base64Url.decode(base64Url.normalize(q['service']!)),
      );
      final app = Uint8List.fromList(
        base64Url.decode(base64Url.normalize(q['app']!)),
      );
      final targetEndpoint = int.parse(q['endpoint']!);
      if (service.length != 32 || app.length != 32) {
        throw const FormatException('bad service/app key');
      }
      endpoint = await transport.hostTransientCapabilityEndpoint(
        identitySeed: seed,
        name: 'xveil-mp-return-${DateTime.now().microsecondsSinceEpoch}',
        endpointId: 53,
      );
      final nonce = base64Url.encode(
        Uint8List.fromList([for (var i = 0; i < 16; i++) random.nextInt(256)]),
      );
      subscription = endpoint.messages.listen((wire) {
        if (response.isCompleted) return;
        try {
          final decoded = jsonDecode(utf8.decode(wire));
          if (decoded is Map &&
              decoded['tag'] == tag &&
              decoded['nonce'] == nonce &&
              decoded['slot'] is int) {
            response.complete(Map<String, dynamic>.from(decoded));
          }
        } catch (_) {}
      });
      await endpoint.sendAnonymous(
        servicePublicKey: service,
        targetAppId: app,
        targetEndpointId: targetEndpoint,
        data: Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'tag': tag,
              'nonce': nonce,
              'return': base64Url.encode(endpoint.servicePublicKey),
              'app': base64Url.encode(endpoint.appId),
              'endpoint': endpoint.endpointId,
            }),
          ),
        ),
      );
      final received = await response.future.timeout(
        const Duration(seconds: 30),
      );
      return _json(req, {'ok': true, ...received});
    } catch (error) {
      return _json(req, {'ok': false, 'error': '$error'});
    } finally {
      seed.fillRange(0, seed.length, 0);
      await subscription?.cancel();
      await endpoint?.close();
    }
  }

  Future<void> _cloudMultiProviderCloseHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final tag = req.uri.queryParameters['tag'];
    if (tag == null) return _json(req, {'ok': false, 'error': 'need tag'});
    final existed = _multiProviderProbes.containsKey(tag);
    await _closeMultiProviderProbe(tag);
    return _json(req, {'ok': true, 'closed': existed});
  }

  Future<void> _closeMultiProviderProbe(String tag) async {
    final probe = _multiProviderProbes.remove(tag);
    if (probe == null) return;
    await probe.subscription.cancel();
    await probe.endpoint.close();
  }

  /// The stored 1:1 messages of conversation ?peer= (bodies + direction) —
  /// verifies the multi-device mirror landed a message this device never
  /// received natively.
  Future<void> _convMessagesHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peer = req.uri.queryParameters['peer'];
    if (peer == null) return _json(req, {'ok': false, 'error': 'no peer'});
    final msgs = await ref.read(storageProvider).loadMessages(peer);
    return _json(req, {
      'ok': true,
      'count': msgs.length,
      'messages': [
        for (final m in msgs)
          {
            'id': m.id,
            'dir': m.direction.name,
            'body': m.body,
            if (m.fileContentId != null) 'cid': m.fileContentId,
            if (m.fileId != null) 'fileId': m.fileId,
            if (m.fileName != null) 'fname': m.fileName,
            if (m.fileSize != null) 'fsize': m.fileSize,
            if (m.thumb != null) 'hasThumb': true,
          },
      ],
    });
  }

  /// Pull mirrored attachment ?cid= from MY OTHER DEVICES over the
  /// membership-authorized content path (brick 4b) — the same hook the chat
  /// download button fires via [MessagingService.deviceContentPull].
  Future<void> _mirrorPullHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final cid = req.uri.queryParameters['cid'];
    if (cid == null) return _json(req, {'ok': false, 'error': 'no cid'});
    final pull = ref.read(messagingServiceProvider).deviceContentPull;
    if (pull == null) {
      return _json(req, {'ok': false, 'error': 'no bridge'});
    }
    await pull(cid);
    return _json(req, {'ok': true});
  }

  /// Set contact preferences of ?peer= — only the params present are applied
  /// (?name= ?pin=1|0 ?mute=1|0 ?arc=1|0 ?apd=1|0 ?ret=days) — exercises the
  /// REAL setter path, so a linked device should receive a contactUp event.
  /// Send the CONTACT REQUEST the chat screen sends as its first message.
  ///
  /// `/send_message` cannot start a relationship: `sendText` consent-gates on
  /// an accepted contact and silently returns for a stranger — correct in the
  /// product, invisible on a stand. This drives the same `sendRequest` the UI
  /// drives, so a three-instance stand can form a contact without a camera.
  Future<void> _contactRequestHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final messaging = ref.read(messagingServiceProvider);
    final stack = ref.read(realStackProvider);
    try {
      final params = await _mergedParams(req);
      return _json(
        req,
        await contactRequestHookAnswer(
          params: params,
          addContact: (invite) async {
            if (stack == null) throw StateError('node unavailable');
            await stack.addContact(invite);
          },
          submit: (peer, greeting) {
            if (!mounted ||
                !identical(ref.read(messagingServiceProvider), messaging)) {
              return Future.value(ContactRequestSubmission.refused);
            }
            return messaging.submitContactRequest(peer, greeting);
          },
        ),
      );
    } catch (e) {
      return _json(req, {'ok': false, 'error': '$e'});
    }
  }

  /// Accept a pending contact request — the consent tap, without the screen.
  Future<void> _contactAcceptHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peerHex = req.uri.queryParameters['peer'];
    if (peerHex == null) return _json(req, {'ok': false, 'error': 'no peer'});
    final peer = NodeId.fromHex(peerHex);
    await ref.read(messagingServiceProvider).acceptContact(peer);
    final c = await ref.read(storageProvider).getContact(peer);
    return _json(req, {'ok': true, 'status': c?.status.name});
  }

  Future<void> _contactSetHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final q = req.uri.queryParameters;
    final peerHex = q['peer'];
    if (peerHex == null) return _json(req, {'ok': false, 'error': 'no peer'});
    final peer = NodeId.fromHex(peerHex);
    final messaging = ref.read(messagingServiceProvider);
    if (q.containsKey('name')) {
      await messaging.setContactName(peer, q['name']);
    }
    if (q.containsKey('pin')) {
      await messaging.setContactPinned(peer, q['pin'] == '1');
    }
    if (q.containsKey('mute')) {
      await messaging.setContactMuted(peer, q['mute'] == '1');
    }
    if (q.containsKey('arc')) {
      await messaging.setContactArchived(peer, q['arc'] == '1');
    }
    if (q.containsKey('apd')) {
      await messaging.setContactAllowPeerDelete(peer, q['apd'] == '1');
    }
    if (q.containsKey('ret')) {
      await messaging.setContactRetention(peer, int.tryParse(q['ret'] ?? ''));
    }
    // The per-contact direct-connection opt-in (`allow` / `deny` / `global`).
    // It governs whether a CONVERSATION may run the P2P ladder, and nothing
    // else on the stand can set it — the control lives behind a long-press and
    // a dialog, and driving those blind is how a password once ended up in a
    // search box. Values match ContactP2POverride; anything else is refused
    // rather than quietly treated as the default.
    if (q.containsKey('p2p')) {
      final raw = q['p2p'];
      final match = ContactP2POverride.values.where(
        (v) =>
            v.name == raw ||
            (raw == 'global' && v == ContactP2POverride.followGlobal),
      );
      if (match.isEmpty) {
        return _json(req, {
          'ok': false,
          'error': 'p2p must be one of allow,deny,global',
        }, status: 400);
      }
      await messaging.setContactP2POverride(peer, match.first);
    }
    return _json(req, {'ok': true});
  }

  /// The FULL stored preference fields of contact ?peer= — brick-4 verify
  /// (the /contacts list stays lean).
  /// `/disappearing?peer=<hex>` reads the conversation's disappearing
  /// setting; `&set=<seconds>` (0 = off) changes it through the real setter.
  Future<void> _disappearingHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final q = req.uri.queryParameters;
    final peerHex = q['peer'];
    if (peerHex == null) return _json(req, {'ok': false, 'error': 'no peer'});
    final peer = NodeId.fromHex(peerHex);
    final messaging = ref.read(messagingServiceProvider);
    final set = q['set'];
    if (set != null) {
      final secs = int.tryParse(set);
      if (secs == null || secs < 0) {
        return _json(req, {'ok': false, 'error': 'bad set'});
      }
      await messaging.setContactDisappearing(peer, secs == 0 ? null : secs);
    }
    final d = await messaging.disappearingOf(peer);
    return _json(req, {
      'ok': true,
      'ttlSeconds': d.ttlSeconds,
      'setAtMs': d.setAtMs,
      'setBy': d.setBy,
    });
  }

  /// `/react?peer=<hex>&msg=<id>&emoji=<e>` reacts in a 1:1 chat through the
  /// real sender (empty emoji removes the reaction).
  Future<void> _reactHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final q = req.uri.queryParameters;
    final peerHex = q['peer'], msg = q['msg'];
    if (peerHex == null || msg == null) {
      return _json(req, {'ok': false, 'error': 'peer and msg required'});
    }
    await ref
        .read(messagingServiceProvider)
        .sendReaction(NodeId.fromHex(peerHex), msg, q['emoji'] ?? '');
    return _json(req, {'ok': true});
  }

  /// `/pin?peer=<hex>` reads the chat's pinned message; `&set=<encoded>`
  /// (empty = unpin) changes it through the real setter.
  Future<void> _pinHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final q = req.uri.queryParameters;
    final peerHex = q['peer'];
    if (peerHex == null) return _json(req, {'ok': false, 'error': 'no peer'});
    final set = q['set'];
    if (set != null) {
      await ref
          .read(messagingServiceProvider)
          .setPinnedMessage(NodeId.fromHex(peerHex), set);
    }
    return _json(req, {
      'ok': true,
      'pin': await ref.read(storageProvider).getSetting('pin:$peerHex'),
    });
  }

  /// `/stickers` — every pack: id, name, stickers, and how many have their
  /// image bytes here.
  Future<void> _stickersHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final ctrl = ref.read(stickerControllerProvider.notifier);
    final packs = await ref.read(stickerControllerProvider.future);
    return _json(req, {
      'ok': true,
      'packs': [
        for (final p in packs)
          {
            'id': p.id,
            'name': p.name,
            'items': p.items.length,
            'withBytes': [
              for (final i in p.items)
                if (await ctrl.bytesFor(i) != null) i,
            ].length,
          },
      ],
    });
  }

  /// `/held?peer=<hex>[&act=show|discard]` — messages kept aside while the
  /// peer was blocked: how many, and optionally show or drop them.
  Future<void> _heldHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final q = req.uri.queryParameters;
    final peerHex = q['peer'];
    if (peerHex == null) return _json(req, {'ok': false, 'error': 'no peer'});
    final svc = ref.read(messagingServiceProvider);
    final peer = NodeId.fromHex(peerHex);
    int? shown;
    switch (q['act']) {
      case 'show':
        shown = await svc.releaseHeldWhileBlocked(peer);
      case 'discard':
        await svc.discardHeldWhileBlocked(peer);
    }
    return _json(req, {
      'ok': true,
      'held': await svc.heldWhileBlocked(peer),
      'shown': ?shown,
    });
  }

  /// `/ratchet_sizes` — the exported state size of every conversation the
  /// ratchet holds: what one flush of that conversation writes.
  Future<void> _ratchetSizesHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final native = ref.read(realStackProvider)?.ratchetState;
    if (native == null) return _json(req, {'ok': false, 'error': 'no ratchet'});
    final sizes = <String, int>{};
    for (final key in native.list()) {
      final blob = native.export(key);
      final hex = [
        for (final b in key) b.toRadixString(16).padLeft(2, '0'),
      ].join();
      sizes[hex] = blob?.length ?? -1;
    }
    return _json(req, {
      'ok': true,
      'conversations': sizes.length,
      'total': sizes.values.fold<int>(0, (a, b) => a + (b > 0 ? b : 0)),
      'sizes': sizes,
    });
  }

  /// `/msg_state?peer=<hex>&ids=<id,id,...>` — per message: held here, and
  /// tombstoned here; plus the conversation's gap-fill view per author.
  Future<void> _msgStateHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final q = req.uri.queryParameters;
    final peer = q['peer'];
    if (peer == null) return _json(req, {'ok': false, 'error': 'no peer'});
    final storage = ref.read(storageProvider);
    final ids = (q['ids'] ?? '').split(',').where((s) => s.isNotEmpty);
    final sync = await storage.conversationSync(peer);
    // `author=<hex>&from=<seq>&n=<count>`: that author's events from a seq.
    final author = q['author'];
    final from = int.tryParse(q['from'] ?? '');
    final events = author == null || from == null
        ? const <LogEvent>[]
        : await storage.loadEventsSince(
            peer,
            author,
            from - 1,
            limit: int.tryParse(q['n'] ?? '') ?? 10,
          );
    return _json(req, {
      'events': [
        for (final e in events)
          {
            'seq': e.seq,
            'kind': e.kind.name,
            'id': e.id,
            'target': e.target,
            'body': e.body,
            'ts': e.ts,
          },
      ],
      'ok': true,
      'messages': {
        for (final id in ids)
          id: {
            'held': await storage.loadMessageById(peer, id) != null,
            'deleted': await storage.isMessageDeleted(peer, id),
          },
      },
      'highWater': sync.highWater,
      'holes': {
        for (final e in sync.holes.entries)
          e.key: [
            for (final (lo, hi) in e.value) [lo, hi],
          ],
      },
    });
  }

  /// `/group_header_sizes?group=<hex>` — the encoded size of every field of a
  /// group's stored header, to see what a save rewrites.
  Future<void> _groupHeaderSizesHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final gid = req.uri.queryParameters['group'];
    if (gid == null) return _json(req, {'ok': false, 'error': 'no group'});
    final raw = await ref.read(storageProvider).loadFile('group:$gid');
    if (raw == null) return _json(req, {'ok': false, 'error': 'no header'});
    final d = jsonDecode(utf8.decode(raw)) as Map<String, dynamic>;
    return _json(req, {
      'ok': true,
      'total': raw.length,
      'fields': {
        for (final e in d.entries)
          e.key: {
            'bytes': jsonEncode(e.value).length,
            if (e.value is List) 'items': (e.value as List).length,
            if (e.value is Map) 'items': (e.value as Map).length,
          },
      },
    });
  }

  /// `/reactions?peer=<hex>` — message id -> reactor -> emoji.
  Future<void> _reactionsHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peerHex = req.uri.queryParameters['peer'];
    if (peerHex == null) return _json(req, {'ok': false, 'error': 'no peer'});
    final r = await ref.read(messagingServiceProvider).loadReactions(peerHex);
    return _json(req, {'ok': true, 'reactions': r});
  }

  Future<void> _contactInfoHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peerHex = req.uri.queryParameters['peer'];
    if (peerHex == null) return _json(req, {'ok': false, 'error': 'no peer'});
    final c = await ref
        .read(storageProvider)
        .getContact(NodeId.fromHex(peerHex));
    if (c == null) return _json(req, {'ok': false, 'error': 'unknown'});
    return _json(req, {
      'ok': true,
      'name': c.name,
      'status': c.status.name,
      'pinned': c.pinned,
      'archived': c.archived,
      'muted': c.muted,
      'mutedUntilMs': c.mutedUntil?.millisecondsSinceEpoch,
      'notificationMuteMode': c.notificationMuteMode.name,
      'retentionDays': c.retentionDays,
      'allowPeerDelete': c.allowPeerDelete,
      'p2pOverride': c.p2pOverride.name,
    });
  }

  /// Set an allowlisted app preference ?key=&v= through its REAL controller
  /// (the same path a settings-screen toggle takes), so a linked device should
  /// receive a settingSet event.
  /// Read or set the identity's anonymous (onion) routing.
  ///
  /// The setting decides whether messages go out over the onion rendezvous —
  /// which reaches a peer behind NAT without a direct route — or over the
  /// direct path, which for two NAT'd peers has no route at all and therefore
  /// falls to the store-and-forward mailbox. It is the difference between
  /// live delivery and a poll cycle, and there was no way to flip it from the
  /// stand: the only path was the settings screen. `GET` with no `on=`
  /// reports the current value; the node reboots in place when it changes.
  Future<void> _anonRoutingHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final ctrl = ref.read(appControllerProvider.notifier);
    final want = req.uri.queryParameters['on'];
    if (want == null) {
      return _json(req, {
        'ok': true,
        'anonymous': ctrl.singleIdentityAnonymous,
      });
    }
    final on = want == '1' || want == 'true';
    final label = ctrl.activeIdentity;
    // Single-identity and master mode have separate setters; the single one
    // refuses (returns false) when a roster is present, so try it first and
    // fall through rather than guessing which mode this stand is in.
    var ok = await ctrl.setSingleIdentityAnonymous(on);
    if (!ok && label != null) {
      ok = await ctrl.setIdentityAnonymous(label, on);
    }
    return _json(req, {
      'ok': ok,
      'anonymous': on,
      'identity': label,
      'note': 'the node reboots in place; wait for phase=ready',
    });
  }

  Future<void> _prefSetHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final q = req.uri.queryParameters;
    final v = q['v'] ?? '';
    switch (q['key']) {
      case kSyncShowReactions:
        await ref.read(showReactionsProvider.notifier).set(v == '1');
      case kSyncLocale:
        await ref
            .read(localeProvider.notifier)
            .setLocale(v.isEmpty ? null : ui.Locale(v));
      case kSyncSignaturePolicy:
        SignaturePolicy? policy;
        for (final p in SignaturePolicy.values) {
          if (p.name == v) policy = p;
        }
        if (policy == null) {
          return _json(req, {'ok': false, 'error': 'bad policy'});
        }
        await ref.read(signaturePolicyProvider.notifier).set(policy);
      default:
        return _json(req, {'ok': false, 'error': 'unknown key'});
    }
    return _json(req, {'ok': true});
  }

  /// The PERSISTED values of the synced app preferences (read straight from
  /// prefs, not controller state — survives the lazy controller build).
  Future<void> _prefsHook(HttpRequest req) async {
    final prefs = await ref.read(prefsProvider.future);
    return _json(req, {
      'ok': true,
      kSyncShowReactions: prefs.getBool(kSyncShowReactions),
      kSyncLocale: prefs.getString(kSyncLocale),
      kSyncSignaturePolicy: prefs.getString(kSyncSignaturePolicy),
    });
  }

  /// The persisted call journal, newest first — brick-4 verify.
  Future<void> _callLogHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final entries = await ref.read(callLogStoreProvider).list();
    return _json(req, {
      'ok': true,
      'count': entries.length,
      'entries': [for (final e in entries) e.toJson()],
    });
  }

  /// Append a LOCAL journal row (?peer= ?id= ?out=1|0 ?vid=1|0 ?outcome=
  /// ?dur=sec) through the real store, so the tap mirrors it to linked
  /// devices — a call FSM run is not needed to verify the sync path.
  Future<void> _callLogAddHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final q = req.uri.queryParameters;
    final peerHex = q['peer'];
    if (peerHex == null) return _json(req, {'ok': false, 'error': 'no peer'});
    final outcome =
        CallLogOutcome.fromName(q['outcome']) ?? CallLogOutcome.missed;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final wrote = await ref
        .read(callLogStoreProvider)
        .add(
          CallLogEntry(
            id: q['id'] ?? 'hook-$nowMs',
            peerHex: peerHex,
            outgoing: q['out'] == '1',
            video: q['vid'] == '1',
            outcome: outcome,
            atMs: nowMs,
            durationSec: int.tryParse(q['dur'] ?? '') ?? 0,
          ),
        );
    return _json(req, {'ok': wrote});
  }

  /// Toggle the embedded node's slow-inbound-dispatch trace (?on=1|0). While
  /// on, any single inbound dispatch stalling a session loop ≥25ms surfaces
  /// in the node log as `session.rt_trace.slow_dispatch` naming the frame
  /// family/size — the call-RTT-spike investigation's probe for inbound
  /// PROCESSING head-of-line ahead of REALTIME media.
  Future<void> _rtTraceHook(HttpRequest req) async {
    final on = req.uri.queryParameters['on'] == '1';
    try {
      veil.veilDebugSetRtTrace(on ? 1 : 0);
      return _json(req, {'ok': true, 'on': on});
    } catch (e) {
      return _json(req, {'ok': false, 'error': '$e'});
    }
  }

  /// Options are fixed and the file stays beside the owner-only hook key.
  /// Configure synchronously while the call slot is free, including teardown;
  /// no incoming call can interleave with the environment update on this isolate.
  Future<void> _nativeMediaTraceHook(HttpRequest req) async {
    if (ref.read(callSlotProvider).owner != null) {
      return _json(req, {
        'ok': false,
        'error': 'call slot is busy',
      }, status: 409);
    }
    final on = req.uri.queryParameters['on'] == '1';
    try {
      if (Platform.isWindows) {
        return _json(req, {
          'ok': false,
          'error': 'POSIX diagnostics unavailable',
        });
      }
      final keyFile = _soakKeyFile;
      if (keyFile == null) throw StateError('No private runtime directory');
      final file = File('${File(keyFile).parent.path}/native-media.log');
      if (on) {
        file.createSync();
        if (posixChmod(file.path, 0x180) != 0 ||
            file.statSync().mode & 0x3F != 0) {
          throw StateError('Cannot restrict native trace permissions');
        }
      }
      final ok = configureNativeMediaTrace(on ? file.path : null);
      return _json(req, {'ok': ok, 'on': on, 'path': file.path});
    } catch (e) {
      return _json(req, {'ok': false, 'error': '$e'});
    }
  }

  /// Mark conversation ?peer= read through the REAL messaging path (what an
  /// opened chat screen does) — a linked device should receive a readMark.
  Future<void> _readConvHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peer = req.uri.queryParameters['peer'];
    if (peer == null) return _json(req, {'ok': false, 'error': 'no peer'});
    await ref.read(messagingServiceProvider).markRead(peer);
    return _json(req, {
      'ok': true,
      'marker': await ref.read(storageProvider).readMarker(peer),
    });
  }

  /// Clear a conversation, the way the chat screen's "clear history" does.
  ///
  /// Here so the multi-device campaign can measure what a clear reaches. A
  /// clear is a DECISION, like a block or an erase, and this campaign has
  /// found decisions staying on the device they were made on twice already.
  Future<void> _clearConvHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peer = req.uri.queryParameters['peer'];
    if (peer == null) return _json(req, {'ok': false, 'error': 'no peer'});
    final id = NodeId.fromHex(peer);
    final storage = ref.read(storageProvider);
    final before = await storage.loadMessages(peer);
    // The WATERMARK, because that is the whole of what travels. A clear that
    // empties this device and leaves the peer full is indistinguishable from a
    // clear that never arrived unless the watermark can be read.
    final sync = await storage.conversationSync(peer);
    await ref.read(messagingServiceProvider).clearConversation(id);
    return _json(req, {
      'ok': true,
      'before': before.length,
      'after': (await storage.loadMessages(peer)).length,
      'highWater': sync.highWater,
      'rows': [
        for (final m in before.take(6))
          {
            'id': m.id.length > 8 ? m.id.substring(0, 8) : m.id,
            'dir': m.direction.name,
            'author': m.author == null
                ? null
                : (m.author!.length > 8 ? m.author!.substring(0, 8) : m.author),
            'seq': m.seq,
          },
      ],
    });
  }

  /// Explicitly ship the FULL device-group snapshot to my other devices.
  /// Boot uses the group sync vector and only asks for missing rows.
  Future<void> _deviceSyncNowHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final shipped = await svc.nudgeDeviceSync(reseed: true);
    return _json(req, {'ok': true, 'shipped': shipped});
  }

  /// Fan the sync VECTOR of every group (brick G1) — the boot catch-up,
  /// triggerable on demand for verification.
  Future<void> _groupSyncNowHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    await svc.nudgeGroupSyncAll();
    return _json(req, {'ok': true});
  }

  /// Compact superseded state rows without touching ordinary chat history.
  Future<void> _groupCompactHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final gidHex = req.uri.queryParameters['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final result = await svc.compactStateLogs(NodeId.fromHex(gidHex));
    if (result == null) {
      return _json(req, {'ok': false, 'error': 'unknown group'});
    }
    return _json(req, {
      'ok': true,
      'changed': result.changed,
      'messages': [result.messagesBefore, result.messagesAfter],
      'posts': [result.postsBefore, result.postsAfter],
      'control': [result.controlBefore, result.controlAfter],
      'reactions': [result.reactionsBefore, result.reactionsAfter],
    });
  }

  /// Redeem a bootstrap-peer invite ?uri= (url-encoded `veil:bootstrap?…`) on
  /// the RUNNING node — adds the peer + dials it over IPC, exactly like the
  /// scan/paste flow. Ops tooling: lets a stand swap in a temporary entry
  /// node at runtime (e.g. when the builtin seeds' hoster is down) without
  /// rebuilding or committing environment-specific descriptors.
  Future<void> _addPeerHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final uri = req.uri.queryParameters['uri'];
    if (uri == null || uri.isEmpty) {
      return _json(req, {'ok': false, 'error': 'no uri'});
    }
    final t = ref.read(veilTransportProvider);
    if (t is! VeilFlutterTransport) {
      return _json(req, {'ok': false, 'error': 'no embedded transport'});
    }
    try {
      await t.joinInvite(uri);
      return _json(req, {'ok': true});
    } catch (e) {
      return _json(req, {'ok': false, 'error': '$e'});
    }
  }

  /// Block (?on=1) or unblock (?on=0) contact ?peer= through the REAL
  /// messaging flow — a linked device should mirror the relationship change
  /// (brick 4d contact-list sync).
  Future<void> _contactBlockHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peerHex = req.uri.queryParameters['peer'];
    if (peerHex == null) return _json(req, {'ok': false, 'error': 'no peer'});
    final peer = NodeId.fromHex(peerHex);
    final messaging = ref.read(messagingServiceProvider);
    if (req.uri.queryParameters['on'] == '1') {
      await messaging.blockContact(peer);
    } else {
      await messaging.unblockContact(peer);
    }
    final c = await ref.read(storageProvider).getContact(peer);
    return _json(req, {'ok': true, 'status': c?.status.name});
  }

  /// The stored read watermark of ?conv= (peer hex) or ?group= (gid hex) —
  /// brick-4c verify.
  Future<void> _readStateHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final conv = req.uri.queryParameters['conv'];
    final group = req.uri.queryParameters['group'];
    if (conv != null) {
      return _json(req, {
        'ok': true,
        'marker': await ref.read(storageProvider).readMarker(conv),
      });
    }
    if (group != null) {
      final raw = await ref
          .read(storageProvider)
          .getSetting('group.seen:$group');
      return _json(req, {'ok': true, 'marker': int.tryParse(raw ?? '') ?? 0});
    }
    return _json(req, {'ok': false, 'error': 'need conv or group'});
  }

  /// Toggle the LOCAL notification mute of ?group= (?on=1|0).
  Future<void> _groupMuteHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final gidHex = req.uri.queryParameters['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final on = req.uri.queryParameters['on'];
    final gid = NodeId.fromHex(gidHex);
    // Without ?on= the hook only reads.
    if (on != null) await svc.setGroupMuted(gid, on == '1');
    return _json(req, {'ok': true, 'muted': await svc.isGroupMuted(gid)});
  }

  /// The unread count of ?group= (the badge's number) — brick verify.
  Future<void> _groupUnreadHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final gidHex = req.uri.queryParameters['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final unread = await svc.unreadOf(NodeId.fromHex(gidHex));
    return _json(req, {'ok': true, 'unread': unread});
  }

  /// What the serve gate would see for ?cid=: blob presence, manifest blob
  /// presence + parseability — the serve-side triage for content-path bricks.
  Future<void> _contentServedHook(HttpRequest req) async {
    final cid = req.uri.queryParameters['cid'];
    if (cid == null) return _json(req, {'ok': false, 'error': 'missing cid'});
    final storage = ref.read(storageProvider);
    final hasBlob = await storage.hasFile(cid);
    final mfBytes = await storage.loadFile('mf:$cid');
    Object? mfParsed;
    if (mfBytes != null) {
      try {
        final m = ContentManifest.fromJson(
          jsonDecode(utf8.decode(mfBytes)) as Map<String, dynamic>,
        );
        mfParsed = m == null
            ? 'PARSE-NULL'
            : {'id': m.contentId, 'size': m.size, 'pieces': m.pieceCount};
      } catch (e) {
        mfParsed = 'THROW: $e';
      }
    }
    return _json(req, {
      'ok': true,
      'hasBlob': hasBlob,
      'mfBytes': mfBytes?.length,
      'manifest': mfParsed,
    });
  }

  /// Record a REAL ?ms= video note (camera+mic) and post it to ?group= as a
  /// content-path REF — the composer camera's path. Reports cid/bytes/sha8.
  Future<void> _groupPostVnoteHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final gidHex = req.uri.queryParameters['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final ms = int.tryParse(req.uri.queryParameters['ms'] ?? '') ?? 2000;
    final rec = NativeVnoteRecorder.create();
    if (rec == null) {
      return _json(req, {
        'ok': false,
        'error': 'recorder unavailable',
      }, status: 500);
    }
    if (!await rec.start()) {
      rec.dispose();
      return _json(req, {
        'ok': false,
        'error': 'start failed (permission?)',
      }, status: 500);
    }
    await Future<void>.delayed(Duration(milliseconds: ms));
    final clip = rec.stop();
    rec.dispose();
    if (clip == null || clip.bytes.isEmpty) {
      return _json(req, {'ok': false, 'error': 'empty clip'});
    }
    final cid = await ref
        .read(messagingServiceProvider)
        .registerGroupContent(clip.bytes, name: 'vnote.vn01');
    final posted = await svc.postMessage(
      NodeId.fromHex(gidHex),
      '',
      attachment: MediaObject(
        kind: 'vnote',
        dataB64: 'QQ==',
        w: clip.durationMs > 0 ? clip.durationMs : 1,
        h: 1,
        cid: cid,
      ),
    );
    return _json(req, {
      'ok': posted,
      'cid': cid,
      'durationMs': clip.durationMs,
      'bytes': clip.bytes.length,
      'sha8': _sha8(clip.bytes),
    });
  }

  /// Play the LAST vnote ref of ?group= through the shared player (the
  /// fetched blob's file-store key is its cid) and report the live state.
  Future<void> _groupPlayVnoteHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final gidHex = req.uri.queryParameters['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final msgs = await svc.messagesOf(NodeId.fromHex(gidHex));
    final last = msgs
        .where(
          (m) => m.attachment?.kind == 'vnote' && m.attachment?.cid != null,
        )
        .lastOrNull;
    if (last == null) {
      return _json(req, {'ok': false, 'error': 'no vnote ref'});
    }
    final cid = last.attachment!.cid!;
    if (!await ref.read(storageProvider).hasFile(cid)) {
      return _json(req, {'ok': false, 'error': 'blob not held (fetch first)'});
    }
    await ref.read(vnotePlayControllerProvider.notifier).toggle(last.ref, cid);
    await Future<void>.delayed(const Duration(milliseconds: 900));
    final st = ref.read(vnotePlayControllerProvider);
    return _json(req, {
      'ok': st.isActive(last.ref),
      'ref': last.ref,
      'cid': cid,
      'durationMs': st.durationMs,
      'positionMs': st.positionMs,
      'playing': st.isPlaying(last.ref),
    });
  }

  /// Post a REAL image at ?path= to ?group= in REF form (register the full
  /// bytes for serving, ship only the thumb + cid) — the composer's path.
  Future<void> _groupPostImageRefHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final q = req.uri.queryParameters;
    final gidHex = q['group'], path = q['path'];
    if (gidHex == null || path == null) {
      return _json(req, {'ok': false, 'error': 'need group+path'});
    }
    Uint8List bytes;
    try {
      bytes = await File(path).readAsBytes();
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'unreadable path'});
    }
    final thumb = await makeInlineImageB64(bytes, rawMax: 16000);
    if (thumb == null) {
      return _json(req, {'ok': false, 'error': 'not an image / no thumb rung'});
    }
    final cid = await ref
        .read(messagingServiceProvider)
        .registerGroupContent(bytes, name: path.split('/').last);
    final posted = await svc.postMessage(
      NodeId.fromHex(gidHex),
      '',
      attachment: MediaObject(
        kind: 'image',
        dataB64: thumb.b64,
        w: thumb.w,
        h: thumb.h,
        cid: cid,
      ),
    );
    return _json(req, {
      'ok': posted,
      'cid': cid,
      'bytes': bytes.length,
      'sha8': _sha8(bytes),
      'thumbB64Len': thumb.b64.length,
    });
  }

  /// Drive the member-side fetch of ?cid= from ?holder= for ?group= and poll
  /// the file store up to ~25s — reports whether the full bytes landed and
  /// their sha8 (byte-exactness against the poster's report).
  Future<void> _groupFetchContentHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final q = req.uri.queryParameters;
    final gidHex = q['group'], cid = q['cid'], holder = q['holder'];
    if (gidHex == null || cid == null || holder == null) {
      return _json(req, {'ok': false, 'error': 'need group+cid+holder'});
    }
    final started = await svc.fetchGroupContent(
      NodeId.fromHex(gidHex),
      cid,
      NodeId.fromHex(holder),
    );
    final storage = ref.read(storageProvider);
    for (var i = 0; i < 50; i++) {
      if (await storage.hasFile(cid)) {
        final bytes = await storage.loadFile(cid);
        return _json(req, {
          'ok': true,
          'started': started,
          'bytes': bytes?.length,
          'sha8': bytes == null ? null : _sha8(bytes),
        });
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    return _json(req, {
      'ok': false,
      'started': started,
      'error': 'fetch did not complete',
    });
  }

  /// Add ?peer= as a member of ?group= and fan the snapshot out to all members
  /// — the real 2-device group path (the peer materializes the group).
  Future<void> _groupInviteHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final q = req.uri.queryParameters;
    final gidHex = q['group'], peerHex = q['peer'];
    if (gidHex == null || peerHex == null) {
      return _json(req, {'ok': false, 'error': 'need group+peer'});
    }
    final gid = NodeId.fromHex(gidHex);
    final peer = NodeId.fromHex(peerHex);
    final added = await svc.addControlOp(
      gid,
      ControlOp.addMember,
      target: peer,
      role: GroupRole.member,
    );
    final sent = await svc.broadcast(gid);
    final st = await svc.stateOf(gid);
    return _json(req, {
      'ok': added,
      'members': st?.members.length ?? 0,
      'delivered': sent,
      'epoch': st?.epoch ?? 0,
      'encrypted': st?.epochDescriptor != null,
    });
  }

  /// ?group= [&policy=anyone|admins|ask|never] — read or set whose erase
  /// requests THIS device honours in that group. The same call the group
  /// menu makes; here so a stand can drive it without a window in front.
  Future<void> _groupClearPolicyHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final q = req.uri.queryParameters;
    final gidHex = q['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final gid = NodeId.fromHex(gidHex);
    final wanted = q['policy'];
    if (wanted != null) {
      final policy = ClearRequestPolicy.values
          .where((p) => p.name == wanted)
          .firstOrNull;
      if (policy == null) {
        return _json(req, {'ok': false, 'error': 'unknown policy'});
      }
      await svc.setGroupClearPolicy(gid, policy);
    }
    return _json(req, {
      'ok': true,
      'policy': (await svc.groupClearPolicy(gid)).name,
    });
  }

  /// ?group=&scope=mine|all[&ask=1] — the two erase items of the group menu,
  /// in the SAME order the menu runs them: "mine" erases here and then, only
  /// if asked, requests the others; "all" requests first and erases here
  /// second.
  Future<void> _groupEraseHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final q = req.uri.queryParameters;
    final gidHex = q['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final gid = NodeId.fromHex(gidHex);
    var told = 0;
    var erased = 0;
    switch (q['scope']) {
      case 'mine':
        erased = await svc.eraseGroupRowsLocally(
          gid,
          whose: (author) => author == svc.selfId,
        );
        if (q['ask'] == '1') {
          told = await svc.requestGroupClear(gid, kGroupClearOwn);
        }
      case 'all':
        told = await svc.requestGroupClear(gid, kGroupClearAll);
        erased = await svc.eraseGroupRowsLocally(gid, whose: (_) => true);
      default:
        return _json(req, {'ok': false, 'error': 'scope must be mine|all'});
    }
    return _json(req, {'ok': true, 'erased': erased, 'asked': told});
  }

  /// Pending clear requests, and `?answer=N&accept=0|1` to answer one —
  /// the list under Settings, without the screen.
  Future<void> _clearRequestsHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final messaging = ref.read(messagingServiceProvider);
    final list = await messaging.pendingClearRequests();
    final q = req.uri.queryParameters;
    final index = int.tryParse(q['answer'] ?? '');
    if (index != null) {
      if (index < 0 || index >= list.length) {
        return _json(req, {'ok': false, 'error': 'no such request'});
      }
      await messaging.answerClearRequest(
        list[index],
        accept: q['accept'] == '1',
      );
    }
    final now = await messaging.pendingClearRequests();
    return _json(req, {
      'ok': true,
      'requests': [
        for (final r in now)
          {
            'chat': r.chatHex.substring(0, 8),
            'from': r.requesterHex.substring(0, 8),
            'kind': r.groupKind,
          },
      ],
    });
  }

  /// Snapshot: ?group= → members/epoch/policyVersion + validated msg bodies.
  /// Where the time of a group read goes: each service call `/group_state`
  /// makes, timed on its own, `load` twice to show whether a second read is
  /// cheaper. The same calls the chat screen makes, so a slow one here is a
  /// slow screen. Milliseconds; no content leaves.
  Future<void> _groupTimingHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final gidHex = req.uri.queryParameters['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final gid = NodeId.fromHex(gidHex);
    final ms = <String, int>{};
    Future<T> timed<T>(String name, Future<T> Function() f) async {
      final sw = Stopwatch()..start();
      final out = await f();
      ms[name] = sw.elapsedMilliseconds;
      return out;
    }

    final bundle = await timed('load', () => svc.load(gid));
    await timed('load_again', () => svc.load(gid));
    await timed('stateOf', () => svc.stateOf(gid));
    final msgs = await timed('messagesOf', () => svc.messagesOf(gid));
    await timed('reactionsOf', () => svc.reactionsOf(gid));
    return _json(req, {
      'ok': true,
      'ms': ms,
      'messages': msgs.length,
      'stored_messages': bundle?.messages.length ?? 0,
      'control_entries': bundle?.control.length ?? 0,
    });
  }

  Future<void> _groupStateHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = _groupSvc();
    if (svc == null) return _json(req, {'ok': false, 'error': 'no signer'});
    final gidHex = req.uri.queryParameters['group'];
    if (gidHex == null) return _json(req, {'ok': false, 'error': 'no group'});
    final gid = NodeId.fromHex(gidHex);
    final st = await svc.stateOf(gid);
    if (st == null) return _json(req, {'ok': false, 'error': 'unknown group'});
    final msgs = await svc.messagesOf(gid);
    final reacts = await svc.reactionsOf(gid);
    final bundle = await svc.load(gid);
    return _json(req, {
      'ok': true,
      'name': st.name,
      'members': st.members.length,
      'epoch': st.epoch,
      'policyVersion': st.policyVersion,
      'encrypted': st.epochDescriptor != null,
      'descriptorEpoch': st.epochDescriptor?.epoch,
      'localKeyEpochs': bundle == null
          ? const <int>[]
          : (bundle.localEpochKeys.keys.toList()..sort()),
      'storedEncryptedMessages':
          bundle?.messages.where((message) => message.isEncrypted).length ?? 0,
      'storedClearMessages':
          bundle?.messages.where((message) => !message.isEncrypted).length ?? 0,
      'storedEncryptedReactions':
          bundle?.reactions.where((reaction) => reaction.isEncrypted).length ??
          0,
      'bodies': [for (final m in msgs) m.body],
      'images': [
        for (final m in msgs)
          if (m.attachment != null)
            {'w': m.attachment!.w, 'h': m.attachment!.h},
      ],
      // Inline voice clips: duration + byte length + sha8 of the decoded
      // bytes, so a 2-device run can prove the clip arrived byte-exact.
      'voice': [
        for (final m in msgs)
          if (m.attachment?.kind == 'voice')
            () {
              final b = base64Decode(m.attachment!.dataB64);
              return {
                'ms': m.attachment!.w,
                'bytes': b.length,
                'sha8': _sha8(b),
              };
            }(),
      ],
      'reactions': {
        for (final e in reacts.entries)
          e.key: {for (final r in e.value.entries) r.key: r.value.length},
      },
    });
  }

  /// End-to-end group crypto self-test with the REAL identity: mint a group
  /// with self as owner, sign an addMember control entry, verify it, fold it,
  /// then confirm a TAMPERED entry fails verification and is dropped by the
  /// fold. Proves the native ed25519 sign/verify + policy spine.
  Future<void> _groupSelftestHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final me = ref.read(appControllerProvider).identity?.nodeId;
    final toml = await ref.read(storageProvider).loadNodeConfig();
    if (me == null || toml == null) {
      return _json(req, {'ok': false, 'error': 'no identity'});
    }
    final other = NodeId(Uint8List.fromList(List.filled(32, 0xAB)));
    // Owner adds `other` as a member.
    final unsigned = ControlEntry(
      version: 2,
      author: me,
      seq: 0,
      prevHash: '',
      op: ControlOp.addMember,
      target: other,
      role: GroupRole.member,
      policyVersion: 0,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
      signature: Uint8List(0),
    );
    final signed = signControlEntry(identityToml: toml, unsigned: unsigned);
    final verifyOk = verifyControlEntry(signed);

    // Tamper: change the target AFTER signing → signature must not verify.
    final tampered = ControlEntry(
      version: signed.version,
      author: signed.author,
      seq: signed.seq,
      prevHash: signed.prevHash,
      op: signed.op,
      target: NodeId(Uint8List.fromList(List.filled(32, 0xCD))),
      role: signed.role,
      policyVersion: signed.policyVersion,
      createdAtMs: signed.createdAtMs,
      signature: signed.signature,
      authorPubKey: signed.authorPubKey,
    );
    final tamperRejected = !verifyControlEntry(tampered);

    final fold = foldControlLog(
      owner: me,
      entries: [signed],
      verify: (e) => verifyControlEntry(e),
    );
    final applied = fold.state.isMember(other);

    // A round-trip through JSON must preserve verifiability.
    final rt = ControlEntry.fromJson(signed.toJson());
    final jsonOk = rt != null && verifyControlEntry(rt);

    return _json(req, {
      'ok': verifyOk && tamperRejected && applied && jsonOk,
      'verify': verifyOk,
      'tamperRejected': tamperRejected,
      'applied': applied,
      'jsonRoundTrip': jsonOk,
      'members': fold.state.members.length,
      'pkLen': signed.authorPubKey.length,
    });
  }

  /// Share the default sticker pack to ?peer= (drives packToBlob +
  /// sendStickerPack, the panel'"'"'s share path).
  Future<void> _sharePackHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peer = _peer(req);
    if (peer == null) return;
    final ctrl = ref.read(stickerControllerProvider.notifier);
    final blob = await ctrl.packToBlob('my');
    if (blob == null) {
      return _json(req, {'ok': false, 'error': 'empty/unknown pack'});
    }
    final bundle = decodeStickerPack(blob);
    await ref.read(messagingServiceProvider).sendStickerPack(peer, blob);
    return _json(req, {
      'ok': true,
      'bytes': blob.length,
      'items': bundle?.images.length ?? 0,
    });
  }

  /// Install the most recent received .stkpack into the library (drives
  /// installPack) — verifies the receive+install path without tap geometry.
  Future<void> _installLastPackHook(HttpRequest req) async {
    final storage = ref.read(storageProvider);
    Message? last;
    for (final c in await storage.loadConversations()) {
      for (final m in await storage.loadMessages(c.id)) {
        if (isStickerPackFileName(m.fileName) &&
            (m.fileId ?? m.fileContentId) != null) {
          last = m;
        }
      }
    }
    if (last == null) {
      return _json(req, {'ok': false, 'error': 'no pack message'});
    }
    final bytes = await storage.loadFile(last.fileId ?? last.fileContentId!);
    if (bytes == null) {
      return _json(req, {
        'ok': false,
        'error': 'blob missing (not downloaded)',
      });
    }
    final n = await ref
        .read(stickerControllerProvider.notifier)
        .installPack(bytes);
    final packs = ref.read(stickerControllerProvider).value ?? const [];
    return _json(req, {
      'ok': n > 0,
      'installed': n,
      'packs': packs.length,
      'library': [for (final p in packs) ...p.items].length,
    });
  }

  /// Import the POST body (an image) into the sticker library — drives the
  /// normalize + store + manifest path the panel'"'"'s import uses.
  Future<void> _importStickerHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in req) {
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    if (bytes.isEmpty) {
      return _json(req, {'ok': false, 'error': 'empty body'}, status: 400);
    }
    final n = await ref.read(stickerControllerProvider.notifier).importImages([
      bytes,
    ]);
    final packs = ref.read(stickerControllerProvider).value ?? const [];
    final items = [for (final p in packs) ...p.items];
    return _json(req, {'ok': n > 0, 'added': n, 'library': items.length});
  }

  /// Send the POST body (an image) as a STICKER to ?peer= — drives the
  /// sticker send path (thumb + .stkr content send) exactly like the panel.
  Future<void> _sendStickerHook(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peer = _peer(req);
    if (peer == null) return;
    final builder = BytesBuilder(copy: false);
    await for (final chunk in req) {
      builder.add(chunk);
    }
    final bytes = builder.takeBytes();
    if (bytes.isEmpty) {
      return _json(req, {'ok': false, 'error': 'empty body'}, status: 400);
    }
    await ref.read(messagingServiceProvider).sendSticker(peer, bytes);
    return _json(req, {'ok': true, 'bytes': bytes.length});
  }

  /// Record + SEND a video note to ?peer= — drives the full brick-4 path
  /// (record -> first-frame thumb -> sendVideoNote) exactly like the UI.
  Future<void> _sendVnote(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peer = _peer(req);
    if (peer == null) return;
    final ms = int.tryParse(req.uri.queryParameters['ms'] ?? '') ?? 2500;
    final rec = NativeVnoteRecorder.create();
    if (rec == null) {
      return _json(req, {
        'ok': false,
        'error': 'recorder unavailable',
      }, status: 500);
    }
    await MacMediaPermissions.requestMicrophone().timeout(
      const Duration(seconds: 5),
      onTimeout: () => false,
    );
    await MacMediaPermissions.requestCamera().timeout(
      const Duration(seconds: 5),
      onTimeout: () => false,
    );
    if (!await rec.start()) {
      rec.dispose();
      return _json(req, {'ok': false, 'error': 'start failed'}, status: 500);
    }
    await Future<void>.delayed(Duration(milliseconds: ms));
    final clip = rec.stop();
    rec.dispose();
    if (clip == null) {
      return _json(req, {'ok': false, 'error': 'empty clip'});
    }
    String? thumb;
    final player = VeilVnotePlayer.create(clip.bytes);
    if (player != null) {
      try {
        final f = player.frameAt(0);
        if (f != null) {
          thumb = await makeRgbaThumbB64(f.rgba, f.width, f.height);
        }
      } finally {
        player.dispose();
      }
    }
    await ref
        .read(messagingServiceProvider)
        .sendVideoNote(peer, clip.bytes, clip.durationMs, thumbB64: thumb);
    return _json(req, {
      'ok': true,
      'bytes': clip.bytes.length,
      'durationMs': clip.durationMs,
      'thumbB64Len': thumb?.length ?? 0,
    });
  }

  Future<void> _recordVoice(HttpRequest req) async {
    final ms = int.tryParse(req.uri.queryParameters['ms'] ?? '') ?? 2000;
    final rec = VeilAudioRecorder.create();
    if (rec == null) {
      return _json(req, {
        'ok': false,
        'error': 'recorder unavailable',
      }, status: 500);
    }
    // The mic prompt must be answered before StartRecording sees audio.
    await MacMediaPermissions.requestMicrophone().timeout(
      const Duration(seconds: 5),
      onTimeout: () => false,
    );
    if (!rec.start()) {
      rec.dispose();
      return _json(req, {
        'ok': false,
        'error': 'start failed (permission?)',
      }, status: 500);
    }
    await Future<void>.delayed(Duration(milliseconds: ms));
    final level = rec.level;
    final elapsed = rec.elapsedMs;
    final clip = rec.stop();
    rec.dispose();
    if (clip == null) {
      return _json(req, {
        'ok': false,
        'error': 'empty clip',
        'level': level,
        'elapsedMs': elapsed,
      });
    }
    // Parse the VOICE_OPUS header for verification.
    final b = clip.bytes;
    String magic = '';
    int channels = 0, sampleRate = 0, packetCount = 0;
    if (b.length >= 18 &&
        b[0] == 0x56 &&
        b[1] == 0x4F &&
        b[2] == 0x50 &&
        b[3] == 0x31) {
      magic = 'VOP1';
      channels = b[5];
      sampleRate = b[6] | (b[7] << 8) | (b[8] << 16) | (b[9] << 24);
      packetCount = b[14] | (b[15] << 8) | (b[16] << 16) | (b[17] << 24);
    }
    return _json(req, {
      'ok': true,
      'bytes': b.length,
      'durationMs': clip.durationMs,
      'level': level,
      'magic': magic,
      'channels': channels,
      'sampleRate': sampleRate,
      'packetCount': packetCount,
      'waveform': clip.waveform.map((v) => (v * 100).round()).toList(),
    });
  }

  /// Record `?ms=` (default 2000) then send it as a voice message to `?peer=`.
  /// Smoke-drives brick 4 (sendVoice) end-to-end so the wire crossing + the
  /// receiver's voice bubble can be verified without the composer UI.
  Future<void> _sendVoice(HttpRequest req) async {
    final rawPeer = req.uri.queryParameters['peer']?.trim();
    if (rawPeer == null || rawPeer.isEmpty) {
      return _json(req, {'ok': false, 'error': 'peer required'}, status: 400);
    }
    NodeId peer;
    try {
      peer = NodeId.fromHex(rawPeer);
    } catch (e) {
      return _json(req, {'ok': false, 'error': '$e'}, status: 400);
    }
    final ms = int.tryParse(req.uri.queryParameters['ms'] ?? '') ?? 2000;
    final rec = VeilAudioRecorder.create();
    if (rec == null) {
      return _json(req, {
        'ok': false,
        'error': 'recorder unavailable',
      }, status: 500);
    }
    await MacMediaPermissions.requestMicrophone().timeout(
      const Duration(seconds: 5),
      onTimeout: () => false,
    );
    if (!rec.start()) {
      rec.dispose();
      return _json(req, {'ok': false, 'error': 'start failed'}, status: 500);
    }
    await Future<void>.delayed(Duration(milliseconds: ms));
    final clip = rec.stop();
    rec.dispose();
    if (clip == null) {
      return _json(req, {'ok': false, 'error': 'empty clip'});
    }
    await ref
        .read(messagingServiceProvider)
        .sendVoice(peer, clip.bytes, clip.durationMs, clip.waveform);
    return _json(req, {
      'ok': true,
      'peer': peer.hex,
      'bytes': clip.bytes.length,
      'durationMs': clip.durationMs,
    });
  }

  /// Play the most recent voice message via the play controller (bypasses tap
  /// geometry) — verifies the Dart -> controller -> native player -> playout
  /// path end-to-end. Reports whether it started + duration/position.
  Future<void> _playVoiceHook(HttpRequest req) async {
    final storage = ref.read(storageProvider);
    Message? last;
    for (final c in await storage.loadConversations()) {
      for (final m in await storage.loadMessages(c.id)) {
        if (isVoiceFileName(m.fileName) &&
            (m.fileId ?? m.fileContentId) != null) {
          last = m;
        }
      }
    }
    if (last == null) {
      return _json(req, {'ok': false, 'error': 'no voice message'});
    }
    final fileKey = last.fileId ?? last.fileContentId!;
    await ref
        .read(voicePlayControllerProvider.notifier)
        .toggle(last.id, fileKey);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    final st = ref.read(voicePlayControllerProvider);
    return _json(req, {
      'ok': st.isActive(last.id),
      'messageId': last.id,
      'durationMs': st.durationMs,
      'positionMs': st.positionMs,
      'playing': st.isPlaying(last.id),
      'speed': st.speed,
    });
  }

  /// Seek the active voice clip to ?frac= (0..1) of its duration via the play
  /// controller — verifies the waveform-tap seek path without tap geometry.
  Future<void> _seekVoiceHook(HttpRequest req) async {
    final frac = double.tryParse(req.uri.queryParameters['frac'] ?? '');
    final active = ref.read(voicePlayControllerProvider).playingId;
    if (frac == null || active == null) {
      return _json(req, {'ok': false, 'error': 'no active clip / bad frac'});
    }
    await ref.read(voicePlayControllerProvider.notifier).seekTo(active, frac);
    final st = ref.read(voicePlayControllerProvider);
    return _json(req, {
      'ok': st.isActive(active),
      'durationMs': st.durationMs,
      'positionMs': st.positionMs,
      'playing': st.isPlaying(active),
    });
  }

  /// Cycle the playback speed chip (1x -> 1.5x -> 2x -> 1x) on the active clip.
  Future<void> _voiceSpeedHook(HttpRequest req) async {
    ref.read(voicePlayControllerProvider.notifier).cycleSpeed();
    final st = ref.read(voicePlayControllerProvider);
    return _json(req, {'ok': true, 'speed': st.speed});
  }

  /// Snapshot of the voice play controller state (poll to watch position).
  Future<void> _voiceStateHook(HttpRequest req) async {
    final st = ref.read(voicePlayControllerProvider);
    return _json(req, {
      'ok': true,
      'playingId': st.playingId,
      'durationMs': st.durationMs,
      'positionMs': st.positionMs,
      'paused': st.paused,
      'speed': st.speed,
    });
  }

  /// Transcribe the most recent voice message via the controller (Dart -> FFI
  /// decode16k -> whisper -> cache), verifying the on-device STT path end to
  /// end without tap geometry. Reports whether STT is available + the text.
  Future<void> _transcribeVoiceHook(HttpRequest req) async {
    final avail = await ref.read(transcriptionAvailableProvider.future);
    if (!avail) {
      return _json(req, {
        'ok': false,
        'error': 'stt unavailable',
        'model': WhisperTranscriber.modelPath(),
        'mediaOpen': WhisperTranscriber.debugCanOpen('veil_media'),
        'whisperOpen': WhisperTranscriber.debugCanOpen('veil_whisper'),
      });
    }
    final storage = ref.read(storageProvider);
    Message? last;
    for (final c in await storage.loadConversations()) {
      for (final m in await storage.loadMessages(c.id)) {
        if (isVoiceFileName(m.fileName) &&
            (m.fileId ?? m.fileContentId) != null) {
          last = m;
        }
      }
    }
    if (last == null) {
      return _json(req, {'ok': false, 'error': 'no voice message'});
    }
    final fileKey = last.fileId ?? last.fileContentId!;
    // Direct (cache-bypassing) transcribe with an optional forced language, for
    // diagnosing detection/config issues.
    final lang = req.uri.queryParameters['lang']?.trim();
    if (lang != null && lang.isNotEmpty) {
      final bytes = await ref.read(storageProvider).loadFile(fileKey);
      if (bytes == null) {
        return _json(req, {'ok': false, 'error': 'blob missing'});
      }
      final text = await ref.read(voiceTranscriberProvider)(bytes, lang: lang);
      return _json(req, {
        'ok': text != null,
        'messageId': last.id,
        'lang': lang,
        'text': text,
      });
    }
    final ctrl = ref.read(transcriptionControllerProvider.notifier);
    await ctrl.transcribe(
      last.id,
      fileKey,
      senderLang: decodeVoiceSidecar(last.thumb)?.lang,
    );
    final entry = ctrl.entryFor(last.id);
    return _json(req, {
      'ok': entry.isDone,
      'messageId': last.id,
      'phase': entry.phase.name,
      'text': entry.text,
    });
  }

  Future<void> _unlock(HttpRequest req) async {
    if (req.method != 'POST') {
      return _json(req, {'ok': false, 'error': 'POST required'}, status: 405);
    }
    final body = await utf8.decoder.bind(req).join();
    var password = body.trim();
    if (password.startsWith('{')) {
      final decoded = jsonDecode(password);
      if (decoded is Map<String, dynamic>) {
        password = (decoded['password'] as String?)?.trim() ?? '';
      }
    }
    if (password.isEmpty) {
      return _json(req, {
        'ok': false,
        'error': 'missing password',
      }, status: 400);
    }
    var state = ref.read(appControllerProvider);
    // Unlock OPENS a container; it does not create one. On a fresh install
    // there is nothing to open, and the attempt comes back as
    // `HvException.Io: No such file or directory` — true about a path, and
    // useless about what to do. Creating the space is onboarding, which is a UI
    // flow, so a stand has to drive it rather than ask for it here.
    //
    // Said before trying, not after failing: the failed attempt also moves the
    // app from `onboarding` to `locked`, so the second call answers a wrong
    // password for a container that was never made.
    if (state.phase == AppPhase.onboarding) {
      return _json(req, {
        'ok': false,
        'phase': state.phase.name,
        'error':
            'no container on this install yet — unlock opens one, it does not '
            'create it. Run onboarding first: /ui_tree to see the screen, then '
            '/tap and /enter_text.',
      }, status: 409);
    }
    if (state.phase != AppPhase.ready) {
      await ref.read(appControllerProvider.notifier).unlock(password);
    }
    final timeoutMs =
        int.tryParse(req.uri.queryParameters['timeout_ms']?.trim() ?? '') ??
        120000;
    final elapsed = startContinuousElapsedClock();
    final timeout = Duration(milliseconds: timeoutMs);
    while (mounted && elapsed() < timeout) {
      state = ref.read(appControllerProvider);
      if (state.phase == AppPhase.ready) {
        return _json(req, {
          'ok': true,
          'phase': state.phase.name,
          'identity': _identityJson(state),
        });
      }
      if (state.phase == AppPhase.locked && state.unlockError) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    state = ref.read(appControllerProvider);
    return _json(req, {
      'ok': false,
      'phase': state.phase.name,
      'unlockError': state.unlockError,
      'identity': _identityJson(state),
    }, status: 409);
  }

  Future<void> _warmupOnion(HttpRequest req) async {
    final ready = _requireReady(req);
    if (!ready) return;
    // Constructing MessagingService is enough to bind the anonymous stream hub
    // and start the native pinned-circuit background open. Keep this hook
    // debug-only and side-effect-light: no content offer, no file transfer, no
    // runtime circuit refresh while a transfer is active.
    ref.read(messagingServiceProvider);
    final state = ref.read(appControllerProvider);
    return _json(req, {
      'ok': true,
      'phase': state.phase.name,
      'identity': _identityJson(state),
    });
  }

  /// GET /dev_log[?limit=N][&grep=substr] — newest devLog lines from the
  /// in-RAM ring (oldest first). Stand diagnostics only: developer.log is
  /// invisible to nohup/logcat capture, this is the only remote view of the
  /// Dart-side trace. RAM-only, debug builds only (release ring stays empty).
  Future<void> _devLogTail(HttpRequest req) async {
    final params = req.uri.queryParameters;
    final limit = int.tryParse(params['limit'] ?? '') ?? 500;
    final grep = params['grep'];
    final snap = devLogSnapshot(limit: limit.clamp(1, 4000));
    var lines = snap.lines;
    if (grep != null && grep.isNotEmpty) {
      lines = lines.where((l) => l.contains(grep)).toList(growable: false);
    }
    return _json(req, {
      'ok': true,
      'total': snap.total,
      'dropped': snap.dropped,
      'count': lines.length,
      'lines': lines,
    });
  }

  Future<void> _identity(HttpRequest req) async {
    final state = ref.read(appControllerProvider);
    return _json(req, {
      'ok': state.identity != null,
      'phase': state.phase.name,
      'identity': _identityJson(state),
    }, status: state.identity == null ? 409 : 200);
  }

  Future<void> _contacts(HttpRequest req) async {
    final ready = _requireReady(req);
    if (!ready) return;
    final conversations = await ref.read(storageProvider).loadConversations();
    return _json(req, {
      'ok': true,
      'contacts': [
        for (final c in conversations)
          {
            'nodeId': c.peer.nodeId.hex,
            'short': c.peer.nodeId.short,
            'name': c.peer.name,
            'label': c.peer.label,
            'status': c.peer.status.name,
            'canMessage': c.peer.canMessage,
            'unread': c.unread,
            'lastMessageId': c.lastMessage?.id,
            'lastMessageStatus': c.lastMessage?.status.name,
            'lastMessageFileName': c.lastMessage?.fileName,
            'lastMessageFileSize': c.lastMessage?.fileSize,
            'lastMessageContentId': c.lastMessage?.fileContentId,
            'lastMessageDownloaded': c.lastMessage?.isDownloaded,
          },
      ],
    });
  }

  Future<void> _waitOffer(HttpRequest req) async {
    final ready = _requireReady(req);
    if (!ready) return;
    // The hook is often the first receiver-side code touched by a headless soak.
    // Make sure the messaging service is constructed and subscribed to the
    // transport before we wait for a manifest to materialise as a stored offer.
    ref.read(messagingServiceProvider);
    final cid = _required(req, 'cid');
    if (cid == null) return;
    NodeId? peer;
    final rawPeer = req.uri.queryParameters['peer']?.trim();
    if (rawPeer != null &&
        rawPeer.isNotEmpty &&
        rawPeer.toLowerCase() != 'any') {
      try {
        peer = NodeId.fromHex(rawPeer);
      } catch (e) {
        return _json(req, {'ok': false, 'error': '$e'}, status: 400);
      }
    }
    final timeout = _timeout(req, defaultMs: 120000);
    final elapsed = startContinuousElapsedClock();
    var nextReofferAt = const Duration(seconds: 2);
    var nextStreamProbeAt = const Duration(seconds: 1);
    while (mounted && elapsed() < timeout) {
      final found = await _findContentOffer(cid, peer: peer);
      if (found != null) {
        return _json(req, {
          'ok': true,
          'contentId': cid,
          'peer': found.peer.hex,
          'messageId': found.messageId,
          'downloaded': found.downloaded,
        });
      }
      final now = elapsed();
      if (peer != null && now >= nextStreamProbeAt) {
        if (await ref
            .read(messagingServiceProvider)
            .resolveContentOfferViaStream(peer, cid)) {
          final found = await _findContentOffer(cid, peer: peer);
          if (found != null) {
            return _json(req, {
              'ok': true,
              'contentId': cid,
              'peer': found.peer.hex,
              'messageId': found.messageId,
              'downloaded': found.downloaded,
              'via': 'stream_probe',
            });
          }
        }
        nextStreamProbeAt = now + const Duration(seconds: 10);
      }
      if (now >= nextReofferAt) {
        await _pokeContentReoffer(cid, peer: peer);
        nextReofferAt = now + const Duration(seconds: 5);
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    return _json(req, {
      'ok': false,
      'contentId': cid,
      'peer': peer?.hex,
      'error': 'offer not observed before timeout',
    }, status: 504);
  }

  Future<({NodeId peer, String messageId, bool downloaded})?> _findContentOffer(
    String cid, {
    NodeId? peer,
  }) async {
    final storage = ref.read(storageProvider);
    if (await storage.hasFile(cid)) {
      return (
        peer: peer ?? NodeId(Uint8List(32)),
        messageId: cid,
        downloaded: true,
      );
    }
    final conversations = await storage.loadConversations();
    for (final conv in conversations) {
      if (peer != null && conv.peer.nodeId.hex != peer.hex) continue;
      for (final msg in await storage.loadMessages(conv.id)) {
        if (msg.fileContentId == cid || msg.fileId == cid) {
          return (
            peer: conv.peer.nodeId,
            messageId: msg.id,
            downloaded: msg.isDownloaded,
          );
        }
      }
    }
    return null;
  }

  Future<void> _pokeContentReoffer(String cid, {NodeId? peer}) async {
    final svc = ref.read(messagingServiceProvider);
    if (peer != null) {
      await svc.requestContentReoffer(peer, cid);
      return;
    }
    final conversations = await ref.read(storageProvider).loadConversations();
    for (final conv in conversations) {
      if (!conv.peer.canMessage) continue;
      await svc.requestContentReoffer(conv.peer.nodeId, cid);
    }
  }

  /// Bench relief: wholesale-erase the file-blob namespace so a long soak
  /// series cannot wedge the sender on HvException.IndexFull (per-record
  /// deletes never shrink the log index). Destroys every stored attachment /
  /// manifest / streamed piece of the CURRENT space — soak-bench only.
  Future<void> _purgeFiles(HttpRequest req) async {
    final ready = _requireReady(req);
    if (!ready) return;
    final out = await runPurgeFiles(
      storage: ref.read(storageProvider),
      clearPendingDownloads: ref
          .read(messagingServiceProvider)
          .clearPendingDownloads,
    );
    devLog(
      () =>
          'xVeil[debug-hook]: purge_files erased=${out.erased} '
          'erasedLog=${out.erasedLog} erasedPending=${out.erasedPending} '
          'sweptSettings=${out.sweptSettings} '
          'unsupported=${out.unsupported} failed=${out.failed.keys.toList()} '
          'before=${out.before} after=${out.after}',
    );
    return _json(req, out.toJson(), status: out.status);
  }

  Future<void> _sendFile(HttpRequest req) async {
    final ready = _requireReady(req);
    if (!ready) return;
    final peer = _peer(req);
    final path = _required(req, 'path');
    if (peer == null || path == null) return;
    final sw = Stopwatch()..start();
    devLog(
      () =>
          'xVeil[debug-hook]: send_file start peer=${peer.short} '
          'path=$path',
    );
    final file = File(path);
    if (!await file.exists()) {
      return _json(req, {
        'ok': false,
        'error': 'source not found',
      }, status: 404);
    }
    final size = await file.length();
    devLog(
      () =>
          'xVeil[debug-hook]: send_file source exists size=$size '
          'after ${sw.elapsedMilliseconds}ms',
    );
    final source = await veilSourceOpener(path);
    if (source == null) {
      return _json(req, {
        'ok': false,
        'error': 'source open failed',
      }, status: 409);
    }
    devLog(
      () =>
          'xVeil[debug-hook]: send_file source opened '
          'after ${sw.elapsedMilliseconds}ms',
    );
    final requestedName = req.uri.queryParameters['name']?.trim();
    final name = requestedName != null && requestedName.isNotEmpty
        ? requestedName
        : _basename(path);
    try {
      final cid = await ref
          .read(messagingServiceProvider)
          .sendFileStreaming(
            peer,
            name,
            size,
            source.read,
            close: source.close,
            sourcePath: path,
          );
      devLog(
        () =>
            'xVeil[debug-hook]: send_file finished cid=$cid '
            'after ${sw.elapsedMilliseconds}ms',
      );
      return _json(req, {
        'ok': cid != null,
        'peer': peer.hex,
        'path': path,
        'name': name,
        'size': size,
        'contentId': cid,
      });
    } catch (_) {
      devLog(
        () =>
            'xVeil[debug-hook]: send_file failed after '
            '${sw.elapsedMilliseconds}ms',
      );
      await source.close();
      rethrow;
    }
  }

  /// Cancel one stand-owned transfer before deleting its temporary sink.
  /// A timed-out observer alone leaves the durable download retrying on restart.
  Future<void> _cancelDownload(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final cid = _required(req, 'cid');
    if (cid == null) return;
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(cid)) {
      return _json(req, {
        'ok': false,
        'error': 'invalid content id',
      }, status: 400);
    }
    await ref
        .read(messagingServiceProvider)
        .cancelContentDownload(cid.toLowerCase());
    return _json(req, {'ok': true});
  }

  Future<void> _downloadFile(HttpRequest req) async {
    final ready = _requireReady(req);
    if (!ready) return;
    final peers = await _downloadPeers(req);
    final cid = _required(req, 'cid');
    if (peers == null || cid == null) return;
    final primaryPeer = peers.first;
    final path = req.uri.queryParameters['path']?.trim();
    final expectedSize = _optionalNonnegativeInt(req, 'expect_size');
    if (expectedSize == -1) return;
    final timeout = _timeout(req, defaultMs: 30 * 60 * 1000);
    final svc = ref.read(messagingServiceProvider);
    if (path == null || path.isEmpty) {
      final alreadyHeld = await ref.read(storageProvider).hasFile(cid);
      final wait = alreadyHeld ? null : _waitDownload(svc, cid, timeout);
      try {
        final result = peers.length == 1
            ? await svc.downloadContent(primaryPeer, cid)
            : await svc.downloadContentFromAny(peers, cid);
        if (result == ContentDownloadResult.noOffer) {
          return _json(req, {
            'ok': false,
            'mode': 'encrypted',
            'result': result.name,
            'contentId': cid,
            'sources': [for (final p in peers) p.hex],
            'error': 'no live offer',
          }, status: 409);
        }
        final done = wait == null ? _DownloadWait.done() : await wait.result;
        if (!done.ok) {
          return _json(req, {
            'ok': false,
            'mode': 'encrypted',
            'result': result.name,
            'contentId': cid,
            'sources': [for (final p in peers) p.hex],
            'error': done.error,
            'done': done.done,
            'total': done.total,
          }, status: done.timedOut ? 504 : 409);
        }
        return _json(req, {
          'ok': true,
          'mode': 'encrypted',
          'result': result.name,
          'contentId': cid,
          'sources': [for (final p in peers) p.hex],
          'done': done.done,
          'total': done.total,
        });
      } finally {
        wait?.cancel();
      }
    }

    final out = File(path);
    await out.parent.create(recursive: true);
    final NewPlainDownload download;
    try {
      download = await NewPlainDownload.open(path);
    } on PathExistsException {
      return _json(req, {
        'ok': false,
        'mode': 'plain-file',
        'path': path,
        'error': 'destination already exists',
      }, status: 409);
    }

    final wait = _waitDownload(svc, cid, timeout, savedPath: path);

    try {
      final ContentDownloadResult result;
      try {
        result = peers.length == 1
            ? await svc.downloadContentToFile(
                primaryPeer,
                cid,
                path,
                write: download.write,
                flush: download.flush,
                close: download.close,
                destinationIdentity: download.identity,
                discardOnIntentWriteFailure: download.discard,
              )
            : await svc.downloadContentToFileFromAny(
                peers,
                cid,
                path,
                write: download.write,
                flush: download.flush,
                close: download.close,
                destinationIdentity: download.identity,
                discardOnIntentWriteFailure: download.discard,
              );
      } catch (_) {
        try {
          await download.close();
        } catch (_) {}
        rethrow;
      }
      if (result == ContentDownloadResult.noOffer) {
        return _json(req, {
          'ok': false,
          'mode': 'plain-file',
          'result': result.name,
          'contentId': cid,
          'sources': [for (final p in peers) p.hex],
          'path': path,
          'error': 'no live offer',
        }, status: 409);
      }
      final done = await wait.result;
      if (plainDownloadDestinationIdentity(path, reportFailure: true) !=
          download.identity) {
        return _json(req, {
          'ok': false,
          'mode': 'plain-file',
          'path': path,
          'error': 'destination changed',
        }, status: 409);
      }
      final size = done.ok
          ? await out.length()
          : await _fileLengthIfExists(out);
      if (!done.ok) {
        return _json(req, {
          'ok': false,
          'mode': 'plain-file',
          'result': result.name,
          'contentId': cid,
          'sources': [for (final p in peers) p.hex],
          'path': path,
          'error': done.error,
          'done': done.done,
          'total': done.total,
          'size': size,
        }, status: done.timedOut ? 504 : 409);
      }
      if (expectedSize != null && size != expectedSize) {
        return _json(req, {
          'ok': false,
          'mode': 'plain-file',
          'result': result.name,
          'contentId': cid,
          'sources': [for (final p in peers) p.hex],
          'path': path,
          'error': 'destination size mismatch',
          'expectedSize': expectedSize,
          'size': size,
        }, status: 409);
      }
      return _json(req, {
        'ok': true,
        'mode': 'plain-file',
        'result': result.name,
        'contentId': cid,
        'sources': [for (final p in peers) p.hex],
        'path': path,
        'done': done.done,
        'total': done.total,
        'size': size,
      });
    } finally {
      wait.cancel();
    }
  }

  // -------------------------------------------------------------- UI driver

  String _currentRoute() {
    try {
      return ref
          .read(routerProvider)
          .routerDelegate
          .currentConfiguration
          .uri
          .toString();
    } catch (e) {
      return 'unknown ($e)';
    }
  }

  Future<void> _screenshot(HttpRequest req) =>
      _screenshotGate.run(() => _screenshotExclusive(req));

  Future<void> _screenshotExclusive(HttpRequest req) async {
    final scale =
        double.tryParse(req.uri.queryParameters['scale']?.trim() ?? '') ?? 1.0;
    final requestedScale = scale.clamp(0.1, 4.0);
    final shot = await _driver.screenshot(scale: requestedScale);
    if (shot == null) {
      return _json(req, {
        'ok': false,
        'error': 'screenshot unavailable',
      }, status: 409);
    }
    req.response.statusCode = 200;
    req.response.headers.contentType = ContentType('image', 'png');
    req.response.headers.set(
      'x-xveil-screenshot-scale',
      shot.scale.toStringAsFixed(4),
    );
    req.response.headers.set(
      'x-xveil-screenshot-capped',
      shot.scale < requestedScale ? 'true' : 'false',
    );
    req.response.contentLength = shot.bytes.length;
    req.response.add(shot.bytes);
    await req.response.close();
  }

  Future<void> _uiTree(HttpRequest req) async {
    final tree = await _driver.uiTree();
    final view = WidgetsBinding.instance.platformDispatcher.implicitView;
    final dpr = view?.devicePixelRatio ?? 1.0;
    final size = view == null ? null : view.physicalSize / dpr;
    return _json(req, {
      'ok': tree != null,
      'route': _currentRoute(),
      if (size != null)
        'screen': {'w': size.width, 'h': size.height, 'dpr': dpr},
      'tree': tree,
    }, status: tree == null ? 409 : 200);
  }

  /// Resolves the semantics node addressed by `node=ID` or `label=TEXT[&index=N]`
  /// query params. Writes the error response itself and returns null on failure.
  Future<SemanticsNode?> _resolveNode(HttpRequest req) async {
    final p = req.uri.queryParameters;
    final nodeId = int.tryParse(p['node'] ?? '');
    if (nodeId != null) {
      final node = await _driver.findById(nodeId);
      if (node == null) {
        unawaited(
          _json(req, {
            'ok': false,
            'error': 'node $nodeId not found',
          }, status: 404),
        );
      }
      return node;
    }
    final label = p['label']?.trim();
    if (label == null || label.isEmpty) {
      unawaited(
        _json(req, {
          'ok': false,
          'error': 'missing node/label/x,y',
        }, status: 400),
      );
      return null;
    }
    final matches = await _driver.findByLabel(label);
    if (matches.isEmpty) {
      unawaited(
        _json(req, {
          'ok': false,
          'error': 'label not found: $label',
        }, status: 404),
      );
      return null;
    }
    final index = int.tryParse(p['index'] ?? '') ?? 0;
    if (index < 0 || index >= matches.length) {
      unawaited(
        _json(req, {
          'ok': false,
          'error': 'index $index out of range (found ${matches.length})',
        }, status: 400),
      );
      return null;
    }
    return matches[index].node;
  }

  Future<void> _tap(HttpRequest req) async {
    final p = req.uri.queryParameters;
    final long = (p['long'] ?? '').toLowerCase() == 'true';
    final hold = long
        ? const Duration(milliseconds: 700)
        : const Duration(milliseconds: 80);
    final x = double.tryParse(p['x'] ?? '');
    final y = double.tryParse(p['y'] ?? '');
    if (x != null && y != null) {
      await _driver.releaseSemantics();
      await _driver.tapAt(Offset(x, y), hold: hold);
      return _json(req, {'ok': true, 'method': 'pointer', 'x': x, 'y': y});
    }
    final target = await _resolveNode(req);
    if (target == null) {
      await _driver.releaseSemantics();
      return; // error response already written
    }
    final rect = await _driver.globalRectOf(target);
    await _driver.releaseSemantics();
    if (rect == null || rect.isEmpty) {
      return _json(req, {
        'ok': false,
        'error': 'node has no tappable rect',
      }, status: 409);
    }
    await _driver.tapAt(rect.center, hold: hold);
    return _json(req, {
      'ok': true,
      'method': 'pointer',
      'node': target.id,
      'x': rect.center.dx,
      'y': rect.center.dy,
    });
  }

  Future<void> _scroll(HttpRequest req) async {
    final p = req.uri.queryParameters;
    final dx = double.tryParse(p['dx'] ?? '') ?? 0;
    final dy = double.tryParse(p['dy'] ?? '') ?? 0;
    if (dx == 0 && dy == 0) {
      return _json(req, {'ok': false, 'error': 'missing dx/dy'}, status: 400);
    }
    Offset? start;
    final x = double.tryParse(p['x'] ?? '');
    final y = double.tryParse(p['y'] ?? '');
    if (x != null && y != null) {
      start = Offset(x, y);
    } else if ((p['label'] ?? '').trim().isNotEmpty || p['node'] != null) {
      final target = await _resolveNode(req);
      if (target == null) {
        await _driver.releaseSemantics();
        return;
      }
      final rect = await _driver.globalRectOf(target);
      if (rect != null && !rect.isEmpty) start = rect.center;
      await _driver.releaseSemantics();
    }
    if (start == null) {
      final view = WidgetsBinding.instance.platformDispatcher.implicitView;
      if (view == null) {
        return _json(req, {'ok': false, 'error': 'no view'}, status: 409);
      }
      final size = view.physicalSize / view.devicePixelRatio;
      start = Offset(size.width / 2, size.height / 2);
    }
    final steps = (int.tryParse(p['steps'] ?? '') ?? 16).clamp(1, 200);
    await _driver.drag(start, Offset(dx, dy), steps: steps);
    return _json(req, {
      'ok': true,
      'from': {'x': start.dx, 'y': start.dy},
      'delta': {'dx': dx, 'dy': dy},
    });
  }

  Future<void> _enterText(HttpRequest req) async {
    final params = await _mergedParams(req);
    final text = params['text'];
    if (text == null) {
      return _json(req, {'ok': false, 'error': 'missing text'}, status: 400);
    }
    // Optional target (query params only): tap it first to focus the field.
    final q = req.uri.queryParameters;
    if ((q['node'] ?? '').isNotEmpty || (q['label'] ?? '').trim().isNotEmpty) {
      final target = await _resolveNode(req);
      if (target == null) {
        await _driver.releaseSemantics();
        return;
      }
      final rect = await _driver.globalRectOf(target);
      await _driver.releaseSemantics();
      if (rect != null && !rect.isEmpty) {
        await _driver.tapAt(rect.center);
      }
    }
    if (_driver.enterText(text)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
      // The LENGTH, never the text. This used to echo what was typed, and the
      // fields a stand types into are overwhelmingly passwords: the value came
      // straight back in the response, into whatever captured it — a terminal
      // scrollback, a CI log, a transcript. The query string is already
      // redacted for exactly this reason ([kSecretQueryParams]); answering
      // with the secret undid that one line later.
      //
      // A length is what the caller actually needs — it distinguishes "typed"
      // from "typed nothing" and confirms the field took the whole value —
      // and it is not the secret.
      return _json(req, {'ok': true, 'chars': text.length});
    }
    return _json(req, {
      'ok': false,
      'error': 'no editable text field found',
    }, status: 409);
  }

  Future<void> _navigate(HttpRequest req) async {
    final path = _required(req, 'path');
    if (path == null) return;
    // Chat and space routes are ROOTED like the product does it (home under
    // the pushed screen → the back button exists); a bare go() replaces the
    // stack and smoke screenshots silently diverge from what a user sees.
    // bare=1 opts out for diagnostics that deliberately model an orphaned
    // stack (direct-route deep-link entry).
    final bare = req.uri.queryParameters['bare'] == '1';
    final rooted =
        !bare && (path.startsWith('/chat/') || path.startsWith('/space/'));
    if (rooted) {
      ref.read(routerProvider)
        ..go('/home')
        ..push(path);
    } else {
      ref.read(routerProvider).go(path);
    }
    await Future<void>.delayed(const Duration(milliseconds: 250));
    return _json(req, {'ok': true, 'route': _currentRoute()});
  }

  Future<void> _back(HttpRequest req) async {
    final router = ref.read(routerProvider);
    if (!router.canPop()) {
      return _json(req, {
        'ok': false,
        'error': 'nothing to pop',
        'route': _currentRoute(),
      }, status: 409);
    }
    router.pop();
    await Future<void>.delayed(const Duration(milliseconds: 250));
    return _json(req, {'ok': true, 'route': _currentRoute()});
  }

  Future<void> _messages(HttpRequest req) async {
    final ready = _requireReady(req);
    if (!ready) return;
    final peer = _peer(req);
    if (peer == null) return;
    final limit = (int.tryParse(req.uri.queryParameters['limit'] ?? '') ?? 50)
        .clamp(1, 1000);
    final all = await ref.read(storageProvider).loadMessages(peer.hex);
    final tail = all.length > limit ? all.sublist(all.length - limit) : all;
    return _json(req, {
      'ok': true,
      'peer': peer.hex,
      'total': all.length,
      'messages': [
        for (final m in tail)
          {
            'id': m.id,
            'direction': m.direction.name,
            'body': m.body,
            'timestamp': m.timestamp.toIso8601String(),
            'status': m.status.name,
            'edited': m.edited,
            if (m.fileName != null) 'fileName': m.fileName,
            if (m.fileSize != null) 'fileSize': m.fileSize,
            if (m.fileContentId != null) 'fileContentId': m.fileContentId,
            if (m.isFile) 'downloaded': m.isDownloaded,
            if (m.seq != null) 'seq': m.seq,
          },
      ],
    });
  }

  /// Put `count` payloads of `bytes` each on the LIVE leg, once each, with no
  /// outbox entry behind them.
  ///
  /// The instrument this investigation was missing. An ordinary send that the
  /// live leg drops is re-driven by the outbox and finally carried by the
  /// mailbox, so the conversation gains its message whatever the live leg did
  /// — and "the message arrived" was read as "the live leg works" for hours.
  /// Here nothing catches a loss, so the receiver's INBOUND count over the
  /// same window IS the live leg's delivery rate at that size.
  Future<void> _liveSend(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peerHex = req.uri.queryParameters['peer']?.trim();
    if (peerHex == null || peerHex.isEmpty) {
      return _json(req, {'ok': false, 'error': 'missing peer'}, status: 400);
    }
    final NodeId peer;
    try {
      peer = NodeId.fromHex(peerHex);
    } catch (e) {
      return _json(req, {'ok': false, 'error': '$e'}, status: 400);
    }
    final bytes = int.tryParse(req.uri.queryParameters['bytes'] ?? '') ?? 512;
    final count = int.tryParse(req.uri.queryParameters['n'] ?? '') ?? 1;
    final gapMs = int.tryParse(req.uri.queryParameters['gap'] ?? '') ?? 500;
    final svc = ref.read(messagingServiceProvider);
    var sent = 0;
    final errors = <String>[];
    for (var i = 0; i < count; i++) {
      // Distinct first byte per attempt so the receiver's log can tell which
      // ones landed, not merely how many.
      final payload = Uint8List(bytes);
      for (var j = 0; j < bytes; j++) {
        payload[j] = (i * 7 + j) & 0xff;
      }
      try {
        await svc.debugLiveSendOnce(peer, payload);
        sent += 1;
      } catch (e) {
        errors.add('$i: $e');
      }
      if (i + 1 < count && gapMs > 0) {
        await Future<void>.delayed(Duration(milliseconds: gapMs));
      }
    }
    return _json(req, {
      'ok': true,
      'peer': peer.hex,
      'bytes': bytes,
      'requested': count,
      'sent': sent,
      'errors': errors,
    });
  }

  Future<void> _sendMessage(HttpRequest req) async {
    final ready = _requireReady(req);
    if (!ready) return;
    final params = await _mergedParams(req);
    final peerHex = params['peer']?.trim();
    final text = params['text'];
    if (peerHex == null || peerHex.isEmpty || text == null || text.isEmpty) {
      return _json(req, {
        'ok': false,
        'error': 'missing peer/text',
      }, status: 400);
    }
    final NodeId peer;
    try {
      peer = NodeId.fromHex(peerHex);
    } catch (e) {
      return _json(req, {'ok': false, 'error': '$e'}, status: 400);
    }
    final sent = await ref.read(messagingServiceProvider).sendText(peer, text);
    return _json(req, {
      'ok': sent,
      'peer': peer.hex,
      'text': text,
      if (!sent) 'error': 'not sent — not an accepted contact',
    }, status: sent ? 200 : 409);
  }

  /// POST/GET /nickname_claim?name=X[&max_hashes=N] — mine (bounded) + sign
  /// with the sovereign key + publish. Smoke driver for the nicknames epic:
  /// use LONG names in tests (low per-length floor → ms of mining).
  Future<void> _nicknameClaim(HttpRequest req) async {
    final ready = _requireReady(req);
    if (!ready) return;
    final params = await _mergedParams(req);
    final name = params['name']?.trim();
    if (name == null || name.isEmpty) {
      return _json(req, {'ok': false, 'error': 'missing name'}, status: 400);
    }
    final maxHashes = int.tryParse(params['max_hashes'] ?? '') ?? 50_000_000;
    try {
      final selfHex = await ref.read(messagingServiceProvider).savedSelfHex();
      final self = NodeId.fromHex(selfHex).bytes;
      final norm = veil.normalizeNickname(name);
      final floor = veil.nicknameLengthFloor(norm);
      // Current owner (if any) raises the bar: strictly-greater displaces.
      final current = await veil.resolveNicknameAsync(
        selfNodeId: self,
        name: norm,
        timeoutMs: 10 * 1000,
      );
      final target = current == null
          ? floor
          : (current.weight * 2).clamp(floor, 1 << 62);
      final mined = await veil.mineNicknameChunkAsync(
        name: norm,
        ownerNodeId: self,
        targetWeight: target,
        maxHashes: maxHashes,
      );
      if (!mined.hitTarget) {
        return _json(req, {
          'ok': false,
          'error': 'mining budget exhausted',
          'weight': mined.weight,
          'target': target,
          'hashes': mined.hashesDone,
        }, status: 409);
      }
      final seeds = mined.seeds;
      final weight = await veil.claimNicknameAsync(
        ownerNodeId: self,
        name: norm,
        seeds: seeds,
        timeoutMs: 15 * 1000,
      );
      return _json(req, {
        'ok': true,
        'name': norm,
        'weight': weight,
        'hashes': mined.hashesDone,
        'owner': selfHex,
      });
    } catch (e) {
      return _json(req, {'ok': false, 'error': '$e'}, status: 500);
    }
  }

  /// GET /nickname_resolve?name=X — verified resolve via the embedded node.
  Future<void> _nicknameResolve(HttpRequest req) async {
    final ready = _requireReady(req);
    if (!ready) return;
    final params = await _mergedParams(req);
    final name = params['name']?.trim();
    if (name == null || name.isEmpty) {
      return _json(req, {'ok': false, 'error': 'missing name'}, status: 400);
    }
    try {
      final selfHex = await ref.read(messagingServiceProvider).savedSelfHex();
      final self = NodeId.fromHex(selfHex).bytes;
      final resolved = await veil.resolveNicknameAsync(
        selfNodeId: self,
        name: name,
        timeoutMs: 10 * 1000,
      );
      if (resolved == null) {
        return _json(req, {'ok': true, 'found': false});
      }
      return _json(req, {
        'ok': true,
        'found': true,
        'owner': NodeId(resolved.ownerNodeId).hex,
        'weight': resolved.weight,
        'issuedAt': resolved.issuedAtUnix,
      });
    } catch (e) {
      return _json(req, {'ok': false, 'error': '$e'}, status: 500);
    }
  }

  /// `GET/POST /nickname_recheck?peer=<hex>` — force the 6h re-verify of a
  /// pinned peer↔@name binding NOW (smoke driver for the owner-changed
  /// badge): marks the binding stale, re-reads the provider (which resolves
  /// and compares the current owner to the pinned node id), returns it.
  Future<void> _nicknameRecheck(HttpRequest req) async {
    final ready = _requireReady(req);
    if (!ready) return;
    final params = await _mergedParams(req);
    final peer = params['peer']?.trim().toLowerCase();
    if (peer == null || peer.isEmpty) {
      return _json(req, {'ok': false, 'error': 'missing peer'}, status: 400);
    }
    try {
      final storage = ref.read(storageProvider);
      final had = await markPeerNicknameStale(storage, peer);
      if (!had) {
        return _json(req, {'ok': true, 'found': false});
      }
      ref.invalidate(peerNicknameProvider(peer));
      final binding = await ref.read(peerNicknameProvider(peer).future);
      if (binding == null) {
        return _json(req, {'ok': true, 'found': false});
      }
      return _json(req, {
        'ok': true,
        'found': true,
        'name': binding.name,
        'ownerChanged': binding.ownerChanged,
        'checkedAt': binding.checkedAtUnix,
      });
    } catch (e) {
      return _json(req, {'ok': false, 'error': '$e'}, status: 500);
    }
  }

  Future<void> _hasFile(HttpRequest req) async {
    final ready = _requireReady(req);
    if (!ready) return;
    final cid = _required(req, 'cid');
    if (cid == null) return;
    final storage = ref.read(storageProvider);
    return _json(req, {
      'ok': true,
      'cid': cid,
      'hasFile': await storage.hasFile(cid),
      'namespaces': await storage.namespaceCounts(),
    });
  }

  /// What the app has committed since the last reset, by namespace.
  ///
  /// `?reset=1` zeroes the tally first, so a measurement is "reset, wait,
  /// read" and the numbers belong to that window alone. The container cannot
  /// reuse a freed slot, so anything counted here is on disk until a repack —
  /// which makes idle churn permanent, and worth naming.
  Future<void> _storageWrites(HttpRequest req) async {
    final params = await _mergedParams(req);
    if (params['reset'] == '1' || params['reset'] == 'true') {
      StorageWriteCensus.reset();
      return _json(req, {'ok': true, 'reset': true});
    }
    final snap = StorageWriteCensus.snapshot();
    int? fileBytes;
    try {
      final path = ref.read(deniableBootProvider)?.storePath;
      if (path != null) fileBytes = await File(path).length();
    } catch (_) {
      /* size is a nicety; the tally is the point */
    }
    return _json(req, {'ok': true, ...snap, 'containerBytes': ?fileBytes});
  }

  Future<void> _compact(HttpRequest req) async {
    final ready = _requireReady(req);
    if (!ready) return;
    // The store password comes from the BODY, the way `/unlock` takes it, and
    // a query-string one is REFUSED rather than quietly accepted. `_mergedParams`
    // merges the query in, so without this the password could arrive on the
    // request line — which is logged before this handler runs and served back
    // by `/dev_log`. Redaction covers the value; this covers the habit, and
    // says so out loud so a driver learns the right shape on the first try.
    if (req.uri.queryParameters.containsKey('password')) {
      return _json(req, {
        'ok': false,
        'error': 'send the password in the JSON body, not the query string',
      }, status: 400);
    }
    final params = await _mergedParams(req);
    final password = params['password']?.trim() ?? '';
    if (password.isEmpty) {
      return _json(req, {
        'ok': false,
        'error': 'missing password',
      }, status: 400);
    }
    final ctrl = ref.read(appControllerProvider.notifier);
    if (!ctrl.canCompactStorage) {
      return _json(req, {
        'ok': false,
        'error': 'compaction unavailable for this identity',
      }, status: 409);
    }
    final r = await ctrl.compactStorage(password);
    // Wait for the app to come back to ready (compaction tears down + reopens).
    final elapsed = startContinuousElapsedClock();
    while (mounted && elapsed() < const Duration(seconds: 120)) {
      if (ref.read(appControllerProvider).phase == AppPhase.ready) break;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return _json(req, {
      'ok': true,
      'before': r.before,
      'after': r.after,
      'phase': ref.read(appControllerProvider).phase.name,
    });
  }

  /// Diagnostic: raw settings-namespace keys + a sweep dry-run summary, for
  /// auditing what occupies the B+ index budget on an aged store.
  Future<void> _settingsKeys(HttpRequest req) async {
    final ready = _requireReady(req);
    if (!ready) return;
    final keys = await ref.read(storageProvider).settingsKeys();
    final byClass = <String, int>{};
    for (final k in keys) {
      final parts = k.split(':');
      final klass = parts.length > 1
          ? '${parts[0]}:${parts[1].length > 12 ? '#' : parts[1]}'
          : k;
      byClass[klass] = (byClass[klass] ?? 0) + 1;
    }
    return _json(req, {'ok': true, 'count': keys.length, 'byClass': byClass});
  }

  Future<void> _deleteMessage(HttpRequest req) async {
    final ready = _requireReady(req);
    if (!ready) return;
    final id = _required(req, 'id');
    if (id == null) return;
    final forEveryone =
        (req.uri.queryParameters['for_everyone'] ?? '').toLowerCase() == 'true';
    final svc = ref.read(messagingServiceProvider);
    if (forEveryone) {
      await svc.deleteForEveryone(id);
    } else {
      await svc.deleteMessageLocally(id);
    }
    return _json(req, {'ok': true, 'id': id, 'forEveryone': forEveryone});
  }

  /// Edit one of our sent messages, the way the chat bubble's long-press does.
  ///
  /// Here so the multi-device campaign can measure what an edit reaches. The
  /// `edit:` frame goes to the peer, and the campaign has now found four
  /// decisions in a row that stayed on the device they were made on.
  Future<void> _editMessage(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final id = _required(req, 'id');
    if (id == null) return;
    final text = req.uri.queryParameters['text'];
    if (text == null) return _json(req, {'ok': false, 'error': 'no text'});
    await ref.read(messagingServiceProvider).editOwnMessage(id, text);
    return _json(req, {'ok': true, 'id': id, 'text': text});
  }

  /// Query params merged with a JSON POST body (body wins on key conflict).
  Future<Map<String, String>> _mergedParams(HttpRequest req) async {
    final params = <String, String>{...req.uri.queryParameters};
    if (req.method == 'POST') {
      final body = await utf8.decoder.bind(req).join();
      final trimmed = body.trim();
      if (trimmed.startsWith('{')) {
        final decoded = jsonDecode(trimmed);
        if (decoded is Map<String, dynamic>) {
          decoded.forEach((k, v) {
            if (v != null) params[k] = '$v';
          });
        }
      }
    }
    return params;
  }

  Duration _timeout(HttpRequest req, {required int defaultMs}) {
    final ms =
        int.tryParse(req.uri.queryParameters['timeout_ms']?.trim() ?? '') ??
        defaultMs;
    return Duration(milliseconds: ms.clamp(1000, 24 * 60 * 60 * 1000));
  }

  bool _requireReady(HttpRequest req) {
    final phase = ref.read(appControllerProvider).phase;
    if (phase == AppPhase.ready) return true;
    unawaited(
      _json(req, {
        'ok': false,
        'error': 'app is not ready',
        'phase': phase.name,
      }, status: 409),
    );
    return false;
  }

  Future<List<NodeId>?> _downloadPeers(HttpRequest req) async {
    final explicit = <String>[];
    var includeAnyAccepted = false;

    final peer = req.uri.queryParameters['peer']?.trim();
    if (peer != null && peer.isNotEmpty) {
      if (peer.toLowerCase() == 'any') {
        includeAnyAccepted = true;
      } else {
        explicit.add(peer);
      }
    }
    for (final raw in req.uri.queryParametersAll['peers'] ?? const <String>[]) {
      for (final part in raw.split(',')) {
        final value = part.trim();
        if (value.isEmpty) continue;
        if (value.toLowerCase() == 'any') {
          includeAnyAccepted = true;
        } else {
          explicit.add(value);
        }
      }
    }
    if (!includeAnyAccepted && explicit.isEmpty) {
      unawaited(
        _json(req, {'ok': false, 'error': 'missing peer/peers'}, status: 400),
      );
      return null;
    }

    final out = <String, NodeId>{};
    if (includeAnyAccepted) {
      final conversations = await ref.read(storageProvider).loadConversations();
      for (final conv in conversations) {
        if (conv.peer.canMessage) {
          out[conv.peer.nodeId.hex] = conv.peer.nodeId;
        }
      }
    }
    for (final hex in explicit) {
      try {
        final id = NodeId.fromHex(hex);
        out[id.hex] = id;
      } catch (e) {
        unawaited(_json(req, {'ok': false, 'error': '$e'}, status: 400));
        return null;
      }
    }
    if (out.isEmpty) {
      unawaited(
        _json(req, {
          'ok': false,
          'error': 'no accepted download peers',
        }, status: 409),
      );
      return null;
    }
    return out.values.toList(growable: false);
  }

  int? _optionalNonnegativeInt(HttpRequest req, String key) {
    final raw = req.uri.queryParameters[key]?.trim();
    if (raw == null || raw.isEmpty) return null;
    final value = int.tryParse(raw);
    if (value == null || value < 0) {
      unawaited(
        _json(req, {
          'ok': false,
          'error': '$key must be a non-negative integer',
        }, status: 400),
      );
      return -1;
    }
    return value;
  }

  NodeId? _peer(HttpRequest req) {
    final hex = _required(req, 'peer');
    if (hex == null) return null;
    try {
      return NodeId.fromHex(hex);
    } catch (e) {
      unawaited(_json(req, {'ok': false, 'error': '$e'}, status: 400));
      return null;
    }
  }

  String? _required(HttpRequest req, String key) {
    final value = req.uri.queryParameters[key]?.trim();
    if (value != null && value.isNotEmpty) return value;
    unawaited(_json(req, {'ok': false, 'error': 'missing $key'}, status: 400));
    return null;
  }

  // ---- call control (debug driver for the Phase-1 control plane) ----------

  Future<void> _callPlace(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peer = _peer(req);
    if (peer == null) return;
    final media = req.uri.queryParameters['media']?.trim() ?? 'audio';
    final result = await ref
        .read(callServiceProvider)
        .placeCall(
          peer,
          CallMedia(
            audio: true,
            video: media == 'video',
            screen: media == 'screen',
          ),
        );
    if (result == CallSetupResult.failed) {
      await _json(req, {'ok': false, 'error': 'could not place call'}, status: 503);
      return;
    }
    await _callState(req);
  }

  Future<void> _callAction(
    HttpRequest req,
    Future<void> Function(CallService) action,
  ) async {
    if (!_requireReady(req)) return;
    await action(ref.read(callServiceProvider));
    await _callState(req);
  }

  Future<void> _callState(HttpRequest req) async {
    final c = ref.read(currentCallProvider);
    await _json(req, {
      'ok': true,
      'call': c == null
          ? null
          : {
              'callId': c.callId,
              'peer': c.peer.hex,
              'direction': c.direction.name,
              'status': c.status.name,
              'media': {
                'audio': c.media.audio,
                'video': c.media.video,
                'screen': c.media.screen,
              },
              'localPosture': c.localPosture.name,
              'peerPosture': c.peerPosture?.name,
              'transport': c.transport?.name,
              'transportFallbackReason': ref
                  .read(callServiceProvider)
                  .transportFallbackReason,
              'endReason': c.endReason?.name,
              'micOn': c.micOn,
              'cameraOn': c.cameraOn,
              'screenOn': c.screenOn,
              'peerCapture': c.peerCapture == null
                  ? null
                  : {
                      'audio': c.peerCapture!.audio,
                      'video': c.peerCapture!.video,
                      'screen': c.peerCapture!.screen,
                      'atMs': c.peerCaptureAtMs,
                    },
              'mediaStats': ref.read(callServiceProvider).mediaDiagnostics,
            },
    });
  }

  Future<void> _callDevices(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final svc = ref.read(callServiceProvider);
    final results = await Future.wait([
      svc.listCameras(),
      svc.listMicrophones(),
      svc.listScreens(),
      svc.listSpeakers(),
    ]);
    await _json(req, {
      'ok': true,
      'devices': [
        for (final device in results.expand((devices) => devices))
          {
            'id': device.id,
            'label': device.label,
            'kind': device.kind.name,
            'facing': device.facing,
            'selected': device.selected,
          },
      ],
    });
  }

  Future<void> _callSelectDevice(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final id = _required(req, 'id');
    if (id == null) return;
    final svc = ref.read(callServiceProvider);
    final ok = switch (req.uri.queryParameters['kind']) {
      'camera' => await svc.selectCamera(id),
      'screen' || 'window' => await svc.selectScreen(id),
      'speaker' => await svc.selectSpeaker(id),
      _ => await svc.selectMicrophone(id),
    };
    await _json(req, {'ok': ok});
  }

  // ---- P2P direct-session establishment (real-P2P epic) -------------------

  /// `/p2p_policy?value=<enum-name>` switches the real persisted global P2P
  /// policy through its controller. This is deliberately debug-only: physical
  /// transport A/B needs a deterministic relay fallback without editing the
  /// encrypted store or navigating settings, and the previous value can be
  /// restored through the same product path after the run.
  Future<void> _p2pPolicy(HttpRequest req) async {
    if (!_requireReady(req)) return;
    if (!req.uri.queryParameters.containsKey('value')) {
      ref.read(p2pPolicyProvider);
      final stored = await ref
          .read(storageProvider)
          .getSetting(kP2PGlobalPolicySettingKey);
      return _json(req, {
        'ok': true,
        'value': ref.read(p2pPolicyProvider).name,
        'stored': stored,
      });
    }
    final raw = req.uri.queryParameters['value']?.trim();
    final policy = P2PGlobalPolicy.values.where((value) => value.name == raw);
    if (policy.isEmpty) {
      return _json(req, {
        'ok': false,
        'error':
            'value must be one of ${P2PGlobalPolicy.values.map((v) => v.name).join(',')}',
      }, status: 400);
    }
    final persisted = await ref
        .read(p2pPolicyProvider.notifier)
        .set(policy.single);
    await _json(req, {'ok': persisted, 'value': policy.single.name});
  }

  /// `/p2p_status?peer=<hex>` → live admission status + what the endpoint
  /// service knows. No addresses are echoed beyond a count (debug builds only,
  /// but endpoint URIs still carry LAN topology — the count answers "did the
  /// exchange happen" without leaking it into logs).
  Future<void> _p2pStatus(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peerHex = req.uri.queryParameters['peer'];
    if (peerHex == null) {
      return _json(req, {'ok': false, 'error': 'peer required'}, status: 400);
    }
    final NodeId peer;
    try {
      peer = NodeId.fromHex(peerHex);
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'bad peer'}, status: 400);
    }
    final svc = ref.read(p2pEndpointServiceProvider);
    final transport = ref.read(veilTransportProvider);
    bool? admitted;
    bool? hasCert;
    String? statusError;
    if (transport is VeilFlutterTransport) {
      try {
        final s = await transport.peerPnetStatus(peer.bytes);
        admitted = s.admitted;
        hasCert = s.hasCert;
      } catch (e) {
        statusError = '$e';
      }
    }
    final stack = ref.read(realStackProvider);
    // Stage B diagnostics: the daemon's listener snapshot — the wildcard
    // host flips to the observed external IP once the srflx probe landed.
    List<String>? listenTransports;
    if (transport is VeilFlutterTransport) {
      try {
        listenTransports = await transport.listenTransports();
      } catch (_) {}
    }
    await _json(req, {
      'ok': true,
      'service': svc != null,
      'lanListen': stack?.lanListen,
      'listenPort': stack?.listenPort,
      'admitted': admitted,
      'hasCert': hasCert,
      'statusError': ?statusError,
      'knownPeerEndpoints': svc?.knownEndpoints(peer).length ?? 0,
      if (transport is VeilFlutterTransport)
        'bindings': {
          // Whether this device opened the inbox a SIBLING can address. Its
          // absence is otherwise visible only as latency, and latency is the
          // one thing this must not be judged by — the spread of a single
          // mirror sample was measured at 33-246 s.
          'siblingInbox': transport.debugHasSiblingInbox,
          'chatMatchesIdentity': transport.debugChatBindingMatches,
          'chatEndpoint': transport.debugChatEndpointId,
          'realtimeMatchesIdentity': transport.debugRealtimeBindingMatches,
          'realtimeEndpoint': transport.debugRealtimeEndpointId,
          'realtimeRxCount': transport.debugRealtimeRxCount,
        },
      'listenTransports': ?listenTransports,
    });
  }

  /// `/p2p_exchange?peer=<hex>` → force an endpoint share + dial cycle and
  /// report whether a direct session came up within the budget.
  Future<void> _p2pExchange(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peerHex = req.uri.queryParameters['peer'];
    if (peerHex == null) {
      return _json(req, {'ok': false, 'error': 'peer required'}, status: 400);
    }
    final NodeId peer;
    try {
      peer = NodeId.fromHex(peerHex);
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'bad peer'}, status: 400);
    }
    final svc = ref.read(p2pEndpointServiceProvider);
    if (svc == null) {
      return _json(req, {'ok': false, 'error': 'no p2p service'}, status: 409);
    }
    await svc.maybeShare(peer, force: true);
    final admitted = await svc.ensureReady(
      peer,
      budget: const Duration(seconds: 6),
    );
    await _json(req, {'ok': true, 'admitted': admitted});
  }

  // ---- group-call control plane (no key/body material in debug output) ----

  /// Stand driver for the retention sweep: `?now=<ms>` runs the REAL
  /// production sweep with a deterministic clock so physical deletion can be
  /// verified without waiting out day-scale retention windows.
  Future<void> _spaceRetentionSweep(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(groupServiceProvider);
    if (service == null) {
      return _json(req, {'ok': false, 'error': 'no service'}, status: 409);
    }
    final nowMs = int.tryParse(req.uri.queryParameters['now'] ?? '');
    try {
      final sweep = await service.sweepSpaceRetention(nowMs: nowMs);
      await _json(req, {
        'ok': sweep.complete,
        'scanned': sweep.scanned,
        'messagesDeleted': sweep.messagesDeleted,
        'postsDeleted': sweep.postsDeleted,
        'reactionsDeleted': sweep.reactionsDeleted,
        'cutsRecorded': sweep.cutsRecorded,
        'failed': sweep.failed,
      });
    } catch (error) {
      await _json(req, {'ok': false, 'error': '$error'}, status: 500);
    }
  }

  /// Stand driver: invite a contact to a Space
  /// (`?space=&invitee=<hex>&role=member|admin`). The invitee accepts via
  /// `/space_invite_decide` on their device, then the owner materializes the
  /// signed membership automatically on decision receipt.
  Future<void> _spaceInvite(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(groupServiceProvider);
    final spaceHex = req.uri.queryParameters['space'];
    final inviteeHex = req.uri.queryParameters['invitee'];
    if (service == null || spaceHex == null || inviteeHex == null) {
      return _json(req, {
        'ok': false,
        'error': 'space and invitee required',
      }, status: service == null ? 409 : 400);
    }
    final NodeId spaceId;
    final NodeId invitee;
    try {
      spaceId = NodeId.fromHex(spaceHex);
      invitee = NodeId.fromHex(inviteeHex);
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'bad id'}, status: 400);
    }
    final role = req.uri.queryParameters['role'] == 'admin'
        ? GroupRole.admin
        : GroupRole.member;
    try {
      final ok = await service.inviteToSpace(spaceId, invitee, role: role);
      await _json(req, {'ok': ok}, status: ok ? 200 : 409);
    } catch (error) {
      await _json(req, {'ok': false, 'error': '$error'}, status: 500);
    }
  }

  /// Stand driver: list incoming Space invites (inviteId to feed
  /// `/space_invite_decide`).
  Future<void> _spaceInvites(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(groupServiceProvider);
    if (service == null) {
      return _json(req, {'ok': false, 'error': 'no service'}, status: 409);
    }
    final pending = await service.pendingSpaceInvites();
    await _json(req, {
      'ok': true,
      'invites': [
        for (final entry in pending)
          {
            'inviteId': entry.invite.inviteId,
            'spaceId': entry.invite.spaceId.hex,
            'inviter': entry.invite.inviter.hex,
            'spaceName': entry.invite.spaceName,
            'accepted': entry.accepted,
          },
      ],
    });
  }

  /// Stand driver: accept/decline an incoming Space invite
  /// (`?id=<inviteId>&accept=1`).
  Future<void> _spaceInviteDecide(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(groupServiceProvider);
    final inviteId = req.uri.queryParameters['id'];
    if (service == null || inviteId == null) {
      return _json(req, {
        'ok': false,
        'error': 'id required',
      }, status: service == null ? 409 : 400);
    }
    try {
      final ok = await service.decideSpaceInvite(
        inviteId,
        accept: req.uri.queryParameters['accept'] != '0',
      );
      await _json(req, {'ok': ok}, status: ok ? 200 : 409);
    } catch (error) {
      await _json(req, {'ok': false, 'error': '$error'}, status: 500);
    }
  }

  /// Stand driver: folded Space roster (node ids + roles), so a two-device
  /// membership handshake can be confirmed on both ends.
  Future<void> _spaceMembers(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(groupServiceProvider);
    final spaceHex = req.uri.queryParameters['space'];
    if (service == null || spaceHex == null) {
      return _json(req, {
        'ok': false,
        'error': 'space required',
      }, status: service == null ? 409 : 400);
    }
    final NodeId spaceId;
    try {
      spaceId = NodeId.fromHex(spaceHex);
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'bad id'}, status: 400);
    }
    final state = await service.stateOf(spaceId);
    if (state == null) {
      return _json(req, {'ok': false, 'error': 'no space'}, status: 404);
    }
    await _json(req, {
      'ok': true,
      'epoch': state.epoch,
      'members': [
        for (final member in state.members.values)
          {'id': member.nodeId.hex, 'role': member.role.name},
      ],
    });
  }

  /// Stand driver for Space avatar/cover. `?space=&set=avatar|cover` registers
  /// a tiny synthetic PNG through the real membership-authorized content path
  /// and re-points the signed profile; `?space=&clear=1` clears both slots;
  /// with neither it just reports the current folded ids. This exercises the
  /// same `setSpaceProfileMedia` the UI calls, minus the file picker.
  Future<void> _spaceProfileMedia(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(groupServiceProvider);
    final spaceHex = req.uri.queryParameters['space'];
    if (service == null || spaceHex == null) {
      return _json(req, {
        'ok': false,
        'error': 'space required',
      }, status: service == null ? 409 : 400);
    }
    final NodeId spaceId;
    try {
      spaceId = NodeId.fromHex(spaceHex);
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'bad id'}, status: 400);
    }
    try {
      final state = await service.stateOf(spaceId);
      if (state == null) {
        return _json(req, {'ok': false, 'error': 'no space'}, status: 404);
      }
      var ok = true;
      if (req.uri.queryParameters['clear'] == '1') {
        ok = await service.setSpaceProfileMedia(spaceId);
      } else {
        final slot = req.uri.queryParameters['set'];
        if (slot == 'avatar' || slot == 'cover') {
          // A 1x1 PNG is enough to prove the content path + signed re-point.
          final png = base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR4nGNgYAAAAAMAASsJ'
            'TYQAAAAASUVORK5CYII=',
          );
          final cid = await ref
              .read(messagingServiceProvider)
              .registerGroupContent(png, name: '$slot.png');
          ok = await service.setSpaceProfileMedia(
            spaceId,
            avatarContentId: slot == 'avatar' ? cid : state.avatarContentId,
            coverContentId: slot == 'cover' ? cid : state.coverContentId,
          );
        }
      }
      final after = await service.stateOf(spaceId);
      await _json(req, {
        'ok': ok,
        'avatar': after?.avatarContentId,
        'cover': after?.coverContentId,
      });
    } catch (error) {
      await _json(req, {'ok': false, 'error': '$error'}, status: 500);
    }
  }

  /// Stand driver: create a Space (`?name=&visibility=private|public`) so
  /// protected channels and retention can be exercised live without UI taps.
  Future<void> _spaceCreate(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(groupServiceProvider);
    if (service == null) {
      return _json(req, {'ok': false, 'error': 'no service'}, status: 409);
    }
    final name = req.uri.queryParameters['name']?.trim() ?? '';
    if (name.isEmpty) {
      return _json(req, {'ok': false, 'error': 'name required'}, status: 400);
    }
    final visibility = switch (req.uri.queryParameters['visibility']) {
      'public' => SpaceVisibility.public,
      'secret' => SpaceVisibility.secret,
      _ => SpaceVisibility.private,
    };
    try {
      final spaceId = await service.createSpace(name, visibility: visibility);
      final channels = await service.channelsOf(spaceId);
      await _json(req, {
        'ok': true,
        'spaceId': spaceId.hex,
        'channels': [
          for (final channel in channels)
            {
              'id': channel.channelId.hex,
              'name': channel.name,
              'kind': channel.kind.name,
              'access': channel.access.name,
            },
        ],
      });
    } catch (error) {
      await _json(req, {'ok': false, 'error': '$error'}, status: 500);
    }
  }

  /// Stand driver: nested channel create
  /// (`?space=&name=&kind=text|voice|category&access=space|restricted&members=hex,hex`).
  Future<void> _spaceChannelCreate(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(groupServiceProvider);
    final spaceHex = req.uri.queryParameters['space'];
    final name = req.uri.queryParameters['name']?.trim() ?? '';
    if (service == null || spaceHex == null || name.isEmpty) {
      return _json(req, {
        'ok': false,
        'error': 'space and name required',
      }, status: service == null ? 409 : 400);
    }
    final NodeId spaceId;
    final List<NodeId> members;
    try {
      spaceId = NodeId.fromHex(spaceHex);
      members = [
        for (final hex in (req.uri.queryParameters['members'] ?? '').split(','))
          if (hex.trim().isNotEmpty) NodeId.fromHex(hex.trim()),
      ];
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'bad id'}, status: 400);
    }
    final kind = switch (req.uri.queryParameters['kind']) {
      'voice' => SpaceChannelKind.voice,
      'category' => SpaceChannelKind.category,
      _ => SpaceChannelKind.text,
    };
    final access = switch (req.uri.queryParameters['access']) {
      'restricted' => SpaceChannelAccess.restricted,
      'secret' => SpaceChannelAccess.secret,
      _ => SpaceChannelAccess.space,
    };
    try {
      final channelId = await service.createChannel(
        spaceId,
        name: name,
        kind: kind,
        access: access,
        members: members,
      );
      await _json(req, {
        'ok': channelId != null,
        if (channelId != null) 'channelId': channelId.hex,
      }, status: channelId == null ? 409 : 200);
    } catch (error) {
      await _json(req, {'ok': false, 'error': '$error'}, status: 500);
    }
  }

  /// Stand observer: how many durable frames are still waiting per peer, and
  /// what kinds they are.
  ///
  /// A device that was away comes back to a queue, and everything written
  /// while it was away lands behind that queue — so "my change has not arrived
  /// yet" and "my change is lost" look identical from the outside. The depth
  /// is what tells them apart, and nothing published it.
  Future<void> _outboxDepth(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final storage = ref.read(storageProvider);
    final List<OutboxFrame> pending;
    try {
      pending = await storage.pendingOutboxFrames();
    } catch (error) {
      return _json(req, {'ok': false, 'error': '$error'}, status: 500);
    }
    final byPeer = <String, List<OutboxFrame>>{};
    for (final frame in pending) {
      (byPeer[frame.peerHex] ??= []).add(frame);
    }
    final peers = <Map<String, dynamic>>[];
    byPeer.forEach((peerHex, frames) {
      // Frame ids are `<kind>:<...>`, and which kind is piling up is the whole
      // diagnosis — a queue of one kind is a stuck subsystem, a mix is a peer
      // that was simply away.
      final kinds = <String, int>{};
      var bytes = 0;
      // A group-entry frame id embeds the payload digest:
      //   grp:<group>:<digest>:<dst>          one whole snapshot
      //   grpc:grp:<group>:<digest>:<dst>:<i> one chunk of one snapshot
      // Counting DISTINCT digests separates many deltas from one large entry.
      final transferFrames = <String, int>{};
      final transferOldestQueuedAt = <String, int>{};
      final ages = <int>[];
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final OutboxFrame frame in frames) {
        final parts = frame.frameId.split(':');
        final kind = parts.first;
        kinds[kind] = (kinds[kind] ?? 0) + 1;
        bytes += frame.wire.length;
        String? transfer;
        if (kind == 'grp' && parts.length >= 4) {
          transfer = '${parts[1]}:${parts[2]}';
        } else if (kind == 'grpc' && parts.length >= 6) {
          transfer = '${parts[2]}:${parts[3]}';
        }
        if (transfer != null) {
          transferFrames[transfer] = (transferFrames[transfer] ?? 0) + 1;
          final queuedAt = frame.enqueuedAtMs;
          final oldest = transferOldestQueuedAt[transfer];
          if (queuedAt != null && (oldest == null || queuedAt < oldest)) {
            transferOldestQueuedAt[transfer] = queuedAt;
          }
        }
        try {
          final sentAt = WireEnvelope.decode(frame.wire).sentAtMs;
          if (sentAt != null) ages.add(now - sentAt);
        } catch (_) {
          // A frame we cannot decode still counts toward depth; it just has no
          // age to report.
        }
      }
      ages.sort();
      final largestTransfers = transferFrames.entries.toList()
        ..sort((a, b) {
          final byCount = b.value.compareTo(a.value);
          return byCount != 0 ? byCount : a.key.compareTo(b.key);
        });
      peers.add({
        'peer': peerHex,
        'short': peerHex.length >= 8 ? peerHex.substring(0, 8) : peerHex,
        'pending': frames.length,
        'kinds': kinds,
        'bytes': bytes,
        'snapshots': transferFrames.length,
        // A large pending transfer present BEFORE restart and with the same
        // digest AFTER restart is an outbox re-drive, not a new group serve.
        'largestGroupTransfers': [
          for (final transfer in largestTransfers.take(5))
            {
              'group': transfer.key.split(':')[0],
              'digest': transfer.key
                  .split(':')[1]
                  .substring(0, min(16, transfer.key.split(':')[1].length)),
              'pendingFrames': transfer.value,
              'oldestQueuedAtMs': ?transferOldestQueuedAt[transfer.key],
            },
        ],
        if (ages.isNotEmpty) ...{
          'ageMinNewestMs': ages.first,
          'ageMaxOldestMs': ages.last,
          'ageMedianMs': ages[ages.length ~/ 2],
        },
      });
    });
    peers.sort(
      (left, right) =>
          (right['pending'] as int).compareTo(left['pending'] as int),
    );
    await _json(req, {'ok': true, 'total': pending.length, 'peers': peers});
  }

  /// Stand observer: which key epoch each protected channel is on, and who it
  /// is encrypted to (`?space=`).
  ///
  /// A protected channel's key changes silently by design — no message, no
  /// visible state — so on a device there was nothing to look at, and neither
  /// rotation nor the staleness sweep could be checked anywhere but a test.
  /// Epoch plus recipients is the whole observable: rotation moves the first
  /// and leaves the second alone, a membership edit moves both.
  Future<void> _spaceChannelKeys(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(groupServiceProvider);
    final spaceHex = req.uri.queryParameters['space'];
    if (service == null || spaceHex == null) {
      return _json(req, {
        'ok': false,
        'error': 'space required',
      }, status: service == null ? 409 : 400);
    }
    final NodeId spaceId;
    try {
      spaceId = NodeId.fromHex(spaceHex);
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'bad id'}, status: 400);
    }
    final state = await service.stateOf(spaceId);
    if (state == null) {
      return _json(req, {'ok': false, 'error': 'no such space'}, status: 404);
    }
    final channels = <Map<String, dynamic>>[];
    for (final opaque in state.protectedChannels.values) {
      final members = await service.channelMembersOf(spaceId, opaque.channelId);
      channels.add({
        'channelId': opaque.channelId.hex,
        'epoch': opaque.channelEpoch,
        // Null when this device cannot open the channel; an empty list would
        // read as "nobody", which is a different and false claim.
        'members': members?.map((member) => member.hex).toList(),
      });
    }
    channels.sort(
      (left, right) =>
          (left['channelId'] as String).compareTo(right['channelId'] as String),
    );
    await _json(req, {'ok': true, 'channels': channels});
  }

  /// Stand driver: set a bounded Space retention policy
  /// (`?space=&days=`), so the sweep can be verified against real content.
  Future<void> _spaceRetentionSet(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(groupServiceProvider);
    final spaceHex = req.uri.queryParameters['space'];
    final days = int.tryParse(req.uri.queryParameters['days'] ?? '');
    if (service == null || spaceHex == null || days == null || days < 1) {
      return _json(req, {
        'ok': false,
        'error': 'space and days>=1 required',
      }, status: service == null ? 409 : 400);
    }
    final NodeId spaceId;
    try {
      spaceId = NodeId.fromHex(spaceHex);
    } catch (_) {
      return _json(req, {'ok': false, 'error': 'bad id'}, status: 400);
    }
    try {
      final ok = await service.setSpaceRetentionPolicy(
        spaceId,
        SpaceRetentionPolicy(
          mode: SpaceRetentionMode.deleteAfter,
          retentionMs: days * 24 * 60 * 60 * 1000,
        ),
      );
      await _json(req, {'ok': ok}, status: ok ? 200 : 409);
    } catch (error) {
      await _json(req, {'ok': false, 'error': '$error'}, status: 500);
    }
  }

  Future<void> _groupCallStart(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final service = ref.read(groupCallServiceProvider);
    final groupHex = req.uri.queryParameters['group'];
    if (service == null || groupHex == null) {
      return _json(req, {
        'ok': false,
        'error': 'no service/group',
      }, status: 409);
    }
    final NodeId groupId;
    final NodeId? channelId;
    try {
      groupId = NodeId.fromHex(groupHex);
      final channelHex = req.uri.queryParameters['channel'];
      channelId = channelHex == null ? null : NodeId.fromHex(channelHex);
    } catch (_) {
      return _json(req, {
        'ok': false,
        'error': 'bad group/channel',
      }, status: 400);
    }
    final media = req.uri.queryParameters['media']?.trim() ?? 'audio';
    final ok = await service.startCall(
      groupId,
      CallMedia(
        audio: true,
        video: media == 'video' || media == 'screen',
        screen: media == 'screen',
      ),
      channelId: channelId,
    );
    await _groupCallState(req, actionOk: ok);
  }

  /// Join an ongoing room via the passive-banner path (`joinRoom`) — the
  /// production route for re-entering after a decline, a missed ring, or a
  /// leave in the SAME process (the room is locally `ended` then and the
  /// ringing-only `/group_call_join` cannot re-enter it). Stand driver for
  /// the same-process rejoin scenarios (Android mic-capture tail).
  Future<void> _groupCallJoinRoom(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final groupHex = req.uri.queryParameters['group'];
    if (groupHex == null) {
      return _json(req, {'ok': false, 'error': 'group required'}, status: 400);
    }
    final NodeId groupId;
    final NodeId? channelId;
    try {
      groupId = NodeId.fromHex(groupHex);
      final channelHex = req.uri.queryParameters['channel'];
      channelId = channelHex == null ? null : NodeId.fromHex(channelHex);
    } catch (_) {
      return _json(req, {
        'ok': false,
        'error': 'bad group/channel',
      }, status: 400);
    }
    await _groupCallAction(
      req,
      (service) => service.joinRoom(groupId, channelId: channelId),
    );
  }

  Future<void> _groupCallAction(
    HttpRequest req,
    Future<bool> Function(GroupCallService service) action,
  ) async {
    if (!_requireReady(req)) return;
    final service = ref.read(groupCallServiceProvider);
    if (service == null) {
      return _json(req, {'ok': false, 'error': 'no service'}, status: 409);
    }
    final ok = await action(service);
    await _groupCallState(req, actionOk: ok);
  }

  Future<void> _groupCallState(HttpRequest req, {bool? actionOk}) async {
    final service = ref.read(groupCallServiceProvider);
    final call = service?.current;
    final media = service?.mediaController;
    await _json(req, {
      'ok': actionOk ?? true,
      'call': call == null
          ? null
          : {
              'groupId': call.groupId.hex,
              if (call.channelId != null) 'channelId': call.channelId!.hex,
              'callId': call.callId,
              'initiator': call.initiator.hex,
              'epoch': call.membershipEpoch,
              'status': call.status.name,
              'media': {
                'audio': call.media.audio,
                'video': call.media.video,
                'screen': call.media.screen,
              },
              'participants': [
                for (final participant in call.participants.values)
                  {
                    'nodeId': participant.nodeId.hex,
                    'audio': participant.media.audio,
                    'video': participant.media.video,
                    'screen': participant.media.screen,
                  },
              ],
              'endReason': call.endReason?.name,
              'micOn': call.micOn,
              'cameraOn': call.cameraOn,
              'screenOn': call.screenOn,
              'mediaPlane': media is VeilGroupCallMediaController
                  ? {
                      'nativeAudio': media.audioRunning,
                      'nativeStats': media.debugNativeStats,
                      'nativeStatsAtMs':
                          media.debugNativeStatsAt?.millisecondsSinceEpoch,
                      'nativeVideo': media.videoRunning,
                      'mediaEpoch': media.debugMediaEpoch,
                      'peerChannels': media.connectedPeerCount,
                      'rxPeers': media.receivingPeerCount,
                      'videoPeers': media.renderingPeerCount,
                      'videoRxElapsedMs': {
                        for (final participant in call.participants.values)
                          if (media.lastVideoRxAt(participant.nodeId)
                              case final receivedAt?)
                            participant.nodeId.hex:
                                receivedAt.millisecondsSinceEpoch,
                      },
                      'localVideo': media.localVideoReady,
                    }
                  : null,
            },
    });
  }

  // ---- media datagram probe (Phase 2: lossy RTP/RTCP over the anon circuit) --
  // Drives veil_media_* through the embedded VeilFlutterTransport. The RECEIVER
  // measures delivery via /media_recv_count (no callback needed — the native
  // inbound feed counts every media datagram from a peer). The SENDER opens a
  // channel (warms the circuit) then pumps N RTP-sized datagrams.

  VeilFlutterTransport? _mediaTransport(HttpRequest req) {
    final t = ref.read(veilTransportProvider);
    if (t is VeilFlutterTransport) return t;
    unawaited(
      _json(req, {
        'ok': false,
        'error': 'media unavailable (no embedded transport)',
      }, status: 400),
    );
    return null;
  }

  /// Directional keys for the two-node DATAGRAM DELIVERY probe. Derived from
  /// the two public node ids alone, so both ends of the probe agree without a
  /// call handshake — which also means they authenticate NOTHING and must
  /// never be reused by a real call: this endpoint measures whether datagrams
  /// arrive, not whether they came from anyone in particular. Real calls derive
  /// from E2E-authenticated contributions (deriveCallMediaKeys).
  static ({Uint8List txKey, Uint8List rxKey}) _mediaProbeKeys(
    NodeId local,
    NodeId peer,
  ) {
    final ordered = local.hex.compareTo(peer.hex) < 0
        ? [local, peer]
        : [peer, local];
    Uint8List hash(List<int> material) =>
        Uint8List.fromList(crypto.sha256.convert(material).bytes);
    final master = hash([
      ...utf8.encode('xveil/soak/media-probe/v1'),
      0,
      ...ordered[0].bytes,
      ...ordered[1].bytes,
    ]);
    Uint8List direction(NodeId from, NodeId to) =>
        hash([...master, ...from.bytes, ...to.bytes]);
    return (txKey: direction(local, peer), rxKey: direction(peer, local));
  }

  Future<int> _openProbeChannel(VeilFlutterTransport t, NodeId peer) async {
    final local = await t.nodeId();
    final keys = _mediaProbeKeys(local, peer);
    return t.openMediaChannel(peer.bytes, txKey: keys.txKey, rxKey: keys.rxKey);
  }

  Future<void> _mediaOpen(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peer = _peer(req);
    if (peer == null) return;
    final t = _mediaTransport(req);
    if (t == null) return;
    final chan = await _openProbeChannel(t, peer);
    _mediaChannels[peer.hex] = chan;
    await _json(req, {'ok': true, 'peer': peer.hex, 'chan': chan});
  }

  Future<void> _mediaSend(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peer = _peer(req);
    if (peer == null) return;
    final t = _mediaTransport(req);
    if (t == null) return;
    final n = int.tryParse(req.uri.queryParameters['n'] ?? '') ?? 100;
    final size = int.tryParse(req.uri.queryParameters['size'] ?? '') ?? 200;
    final gapMs = int.tryParse(req.uri.queryParameters['gap_ms'] ?? '') ?? 5;
    var chan = _mediaChannels[peer.hex];
    if (chan == null) {
      chan = await _openProbeChannel(t, peer);
      _mediaChannels[peer.hex] = chan;
    }
    // rc from sendMediaDatagram: 0 queued (accepted into the drain queue),
    // 1 dropped (queue full), -1 invalid. Actual on-wire delivery is measured
    // by the RECEIVER's /media_recv_count — the queue rarely rejects.
    var queued = 0, dropped = 0, invalid = 0;
    final payload = Uint8List(size);
    for (var i = 0; i < n; i++) {
      // 4-byte big-endian sequence header so a future callback probe can spot
      // gaps; the remainder is zero-filled RTP-sized padding.
      payload[0] = (i >> 24) & 0xff;
      payload[1] = (i >> 16) & 0xff;
      payload[2] = (i >> 8) & 0xff;
      payload[3] = i & 0xff;
      final rc = t.sendMediaDatagram(chan, payload);
      if (rc == 0) {
        queued++;
      } else if (rc == 1) {
        dropped++;
      } else {
        invalid++;
      }
      if (gapMs > 0 && i < n - 1) {
        await Future<void>.delayed(Duration(milliseconds: gapMs));
      }
    }
    await _json(req, {
      'ok': true,
      'peer': peer.hex,
      'chan': chan,
      'sent': n,
      'size': size,
      'gap_ms': gapMs,
      'queued': queued,
      'queue_dropped': dropped,
      'invalid': invalid,
    });
  }

  Future<void> _mediaRecvCount(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peer = _peer(req);
    if (peer == null) return;
    final t = _mediaTransport(req);
    if (t == null) return;
    await _json(req, {
      'ok': true,
      'peer': peer.hex,
      'count': t.mediaRecvCount(peer.bytes),
    });
  }

  Future<void> _mediaClose(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final peer = _peer(req);
    if (peer == null) return;
    final t = _mediaTransport(req);
    if (t == null) return;
    final chan = _mediaChannels.remove(peer.hex);
    if (chan != null) t.closeMediaChannel(chan);
    await _json(req, {'ok': true, 'peer': peer.hex, 'closed': chan != null});
  }

  // ---- media engine (Phase 3: libwebrtc over the veil channel) -------------
  // Loads libveil_media.dylib via FFI. This endpoint just resolves the version
  // symbol — proves the dylib is bundled + loaded + the C ABI is callable.
  Future<void> _mediaEngineVersion(HttpRequest req) async {
    try {
      await _json(req, {'ok': true, 'version': VeilMediaEngine.version()});
    } catch (e) {
      await _json(req, {
        'ok': false,
        'error': 'veil_media unavailable: $e',
      }, status: 500);
    }
  }

  // Trigger the platform microphone consent prompt through the app channel.
  Future<void> _mediaRequestMic(HttpRequest req) async {
    final before = await MacMediaPermissions.microphoneStatus();
    final granted = await MacMediaPermissions.requestMicrophone();
    final after = await MacMediaPermissions.microphoneStatus();
    await _json(req, {
      'ok': true,
      'granted': granted,
      'before': before,
      'after': after,
    });
  }

  Future<void> _mediaRequestCamera(HttpRequest req) async {
    final before = await MacMediaPermissions.cameraStatus();
    final granted = await MacMediaPermissions.requestCamera();
    final after = await MacMediaPermissions.cameraStatus();
    await _json(req, {
      'ok': true,
      'granted': granted,
      'before': before,
      'after': after,
    });
  }

  // Construct the full engine (webrtc::Call + ADM + AudioState), enumerate
  // audio devices and optionally drive camera capture. Uses a dummy channel
  // (0); permission prompts are explicit and bounded by the caller.
  // Serve the latest decoded remote video frame as PNG — lets the stand verify
  // the decode+render path (I420 -> RGBA -> displayable) over veil without
  // eyeballing the device.
  Future<void> _mediaLastFrame(HttpRequest req) async {
    final f = pullRemoteVideoFrameForDiagnostics();
    if (f == null) {
      await _json(req, {'ok': false, 'error': 'no frame yet'}, status: 404);
      return;
    }
    try {
      final c = Completer<ui.Image>();
      ui.decodeImageFromPixels(
        f.rgba,
        f.width,
        f.height,
        ui.PixelFormat.rgba8888,
        c.complete,
      );
      final img = await c.future;
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      img.dispose();
      if (png == null) {
        await _json(req, {
          'ok': false,
          'error': 'png encode failed',
        }, status: 500);
        return;
      }
      req.response
        ..statusCode = 200
        ..headers.contentType = ContentType('image', 'png')
        ..add(png.buffer.asUint8List());
      await req.response.close();
    } catch (ex) {
      await _json(req, {'ok': false, 'error': '$ex'}, status: 500);
    }
  }

  Future<void> _mediaEngineSelftest(HttpRequest req) async {
    try {
      final local = Uint8List(32)..[0] = 1;
      final peer = Uint8List(32)..[0] = 2;
      final e = VeilMediaEngine.create(
        veilChan: 0,
        localId: local,
        peerId: peer,
      );
      if (e == null) {
        await _json(req, {
          'ok': false,
          'error': 'engine create returned null',
        }, status: 500);
        return;
      }
      final mics = e.listAudioInputs();
      final spk = e.listAudioOutputs();
      // Exercise the audio pipeline in isolation (no call/circuit): create ->
      // startAudio -> wait so the ADM records + the delayed send-stream stats
      // diag fires (see /tmp/veil_media_diag.log) -> stop -> dispose.
      final started = e.startAudio();
      // ?video=1 also exercises the VP8 video pipeline (create send/recv streams
      // + the built-in test source under VEIL_MEDIA_TEST_VIDEO) so a runtime
      // crash surfaces here without a peer. RTP goes to the dummy channel.
      final wantVideo = req.uri.queryParameters['video'] == '1';
      final wantCamera = req.uri.queryParameters['camera'] == '1';
      bool videoStarted = false;
      if (wantVideo) videoStarted = e.startVideo(send: true, recv: true);
      final cameraGranted =
          !wantCamera ||
          await MacMediaPermissions.requestCamera().timeout(
            const Duration(seconds: 30),
            onTimeout: () => false,
          );
      final cameraStarted = wantCamera && cameraGranted && e.startCamera();
      await Future<void>.delayed(const Duration(seconds: 5));
      final cameraFrame = cameraStarted ? e.getLocalVideoFrame() : null;
      final mediaStats = e.getStats();
      if (cameraStarted) e.stopCamera();
      if (wantVideo) e.stopVideo();
      e.stopAudio();
      e.dispose();
      await _json(req, {
        'ok': true,
        'created': true,
        'audio_started': started,
        'video_started': videoStarted,
        'camera_granted': cameraGranted,
        'camera_started': cameraStarted,
        'camera_frame': cameraFrame != null,
        'camera_width': cameraFrame?.width,
        'camera_height': cameraFrame?.height,
        'stats': mediaStats,
        'mics': mics.length,
        'speakers': spk.length,
        'mic_labels': [for (final m in mics) m.label],
        'speaker_labels': [for (final s in spk) s.label],
      });
    } catch (ex, st) {
      await _json(req, {
        'ok': false,
        'error': '$ex',
        'stack': '$st',
      }, status: 500);
    }
  }

  /// Runtime A/B for the active direct/relay channel. This is deliberately a
  /// debug-hook-only control: production keeps the negotiated peer-version
  /// policy, while a physical stand can compare batching on/off without a new
  /// call, route, camera warm-up, or bitrate history.
  Future<void> _mediaBatching(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final raw = req.uri.queryParameters['on'];
    if (raw != '0' && raw != '1') {
      await _json(req, {
        'ok': false,
        'error': 'on must be 0 or 1',
      }, status: 400);
      return;
    }
    final enabled = raw == '1';
    final rc = setActiveMediaBatchingForDiagnostics(enabled);
    await _json(req, {
      'ok': rc == 0,
      'on': enabled,
      'result': rc,
    }, status: rc == 0 ? 200 : 409);
  }

  /// Pin or clear the active encoder budget without remounting the call. This
  /// isolates radio airtime from camera cadence, route selection and warm-up.
  Future<void> _mediaVideoTarget(HttpRequest req) async {
    if (!_requireReady(req)) return;
    final clear = req.uri.queryParameters['clear'] == '1';
    final bitrate = int.tryParse(req.uri.queryParameters['kbps'] ?? '');
    final fps = int.tryParse(req.uri.queryParameters['fps'] ?? '');
    if (!clear &&
        (bitrate == null ||
            bitrate < 30 ||
            bitrate > 2500 ||
            fps == null ||
            fps < 1 ||
            fps > 60)) {
      await _json(req, {
        'ok': false,
        'error': 'use clear=1 or kbps=30..2500 and fps=1..60',
      }, status: 400);
      return;
    }
    final ok = setActiveVideoTargetForDiagnostics(
      bitrateKbps: clear ? null : bitrate,
      fps: clear ? null : fps,
    );
    await _json(req, {
      'ok': ok == true,
      'pinned': !clear,
      if (!clear) 'kbps': bitrate,
      if (!clear) 'fps': fps,
    }, status: ok == true ? 200 : 409);
  }
}

Future<int> _fileLengthIfExists(File file) async {
  try {
    return await file.exists() ? await file.length() : 0;
  } catch (_) {
    return 0;
  }
}

class _DownloadWait {
  const _DownloadWait({
    required this.ok,
    this.error,
    this.done,
    this.total,
    this.timedOut = false,
  });

  factory _DownloadWait.done({int? done, int? total}) =>
      _DownloadWait(ok: true, done: done, total: total);

  final bool ok;
  final String? error;
  final int? done;
  final int? total;
  final bool timedOut;
}

({Future<_DownloadWait> result, void Function() cancel}) _waitDownload(
  MessagingService svc,
  String cid,
  Duration timeout, {
  String? savedPath,
}) {
  final completer = Completer<_DownloadWait>();
  StreamSubscription<({String contentId, String name, String? savedToPath})>?
  receivedSub;
  StreamSubscription<({String contentId, int done, int total})>? progressSub;
  StreamSubscription<String>? failedSub;
  Timer? timer;
  int? lastDone;
  int? lastTotal;

  void finish(_DownloadWait result) {
    if (completer.isCompleted) return;
    completer.complete(result);
    unawaited(receivedSub?.cancel());
    unawaited(progressSub?.cancel());
    unawaited(failedSub?.cancel());
    timer?.cancel();
  }

  receivedSub = svc.contentReceived.listen((e) {
    if (e.contentId != cid) return;
    if (savedPath != null && e.savedToPath != savedPath) return;
    finish(_DownloadWait.done(done: lastDone, total: lastTotal));
  });
  progressSub = svc.contentProgress.listen((e) {
    if (e.contentId != cid) return;
    lastDone = e.done;
    lastTotal = e.total;
    // For encrypted/in-volume downloads, complete progress means the storage
    // layer has the verified blob. For plaintext-to-file downloads, progress is
    // only a liveness signal: success requires the final contentReceived event
    // carrying the exact savedPath after the sink has been closed.
    if (savedPath == null && e.total > 0 && e.done >= e.total) {
      finish(_DownloadWait.done(done: e.done, total: e.total));
    }
  });
  failedSub = svc.contentDownloadFailed.listen((failedCid) {
    if (failedCid == cid) {
      finish(const _DownloadWait(ok: false, error: 'download failed'));
    }
  });
  timer = Timer(timeout, () {
    finish(
      _DownloadWait(
        ok: false,
        error: 'download timed out after ${timeout.inMilliseconds}ms',
        timedOut: true,
      ),
    );
  });

  return (
    result: completer.future,
    cancel: () => finish(const _DownloadWait(ok: false)),
  );
}

Map<String, Object?>? _identityJson(AppState state) {
  final identity = state.identity;
  if (identity == null) return null;
  return {
    'nodeId': identity.nodeId.hex,
    'short': identity.nodeId.short,
    'displayName': identity.displayName,
    'username': identity.username,
    'activeIdentity': state.activeIdentity,
    'isMaster': state.isMaster,
  };
}

Future<void> _json(
  HttpRequest req,
  Map<String, Object?> body, {
  int status = 200,
}) async {
  req.response.statusCode = status;
  req.response.headers.contentType = ContentType.json;
  req.response.write(jsonEncode(body));
  await req.response.close();
}

String _basename(String path) {
  final normalized = path.replaceAll('\\', '/');
  final parts = normalized.split('/');
  return parts.isEmpty || parts.last.isEmpty ? 'file.bin' : parts.last;
}
