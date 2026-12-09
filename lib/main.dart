import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart'
    show kProfileMode, kReleaseMode, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:hidden_volume/hidden_volume.dart' as hv;
import 'package:path_provider/path_provider.dart';
import 'package:veil_flutter/veil_flutter.dart' as veil;

import 'core/diagnostic_background.dart';

import 'app.dart';
import 'desktop/desktop_tray.dart';
import 'domain/content_manifest.dart';
import 'data/node/network_flavor.dart';
import 'data/node/bundled_seeds.dart' show resolveBootstrapPeers;
import 'data/node/bundled_seeds_prefs.dart' show bundledSeedsAllowed;
import 'data/node/embedded_node.dart';
import 'data/node/node_controller.dart';
import 'data/transport/fail_closed_transport.dart';
import 'data/storage/storage_acl_approval.dart'
    show persistStorageAclReplacement;
import 'data/storage/app_profile.dart';
import 'data/storage/async_kv_log_store.dart';
import 'data/storage/hidden_volume_storage.dart';
import 'data/storage/hv_native.dart';
import 'data/storage/on_disk_blob_store.dart';
import 'data/storage/profile_preferences.dart';
import 'data/storage/profile_preferences_bootstrap.dart';
import 'data/storage/profile_preferences_file.dart'
    show ProfileChoiceReadFailure;
import 'data/storage/profile_prefs_store.dart'
    show ProfilePreferencesFormatFailure, activeProfilePath, profilePrefsPath;
import 'data/storage/cold_profile_erasure_recovery.dart';
import 'core/filesystem_errors.dart';
import 'core/background_service_lifetime.dart';
import 'core/local_authentication.dart';
import 'core/quick_unlock_vault.dart';
import 'core/storage_features.dart';
import 'data/storage/profile_storage_bootstrap.dart';
import 'data/storage/managed_fs_platform.dart';
import 'data/storage/managed_fs_windows.dart' show programDataRuntimeBase;
import 'data/storage/windows_profile_delete_approval.dart'
    show
        rememberWindowsRuntimeBase,
        rememberedWindowsRuntimeBase,
        windowsLocalRuntimeBase;
import 'core/storage_acl_vault.dart';
import 'state/storage_router_providers.dart';
import 'data/runtime_dir_sweep.dart';
import 'data/archive_spool_cleanup.dart';
import 'data/transport/veil_native.dart';
import 'data/veil_stack.dart';
import 'debug/soak_hook.dart';
import 'features/bootstrap/storage_unavailable_app.dart';
import 'features/bootstrap/profile_erasure_pending_app.dart';
import 'features/bootstrap/startup_failed_app.dart';
import 'state/providers.dart';
import 'state/device_delegation_health.dart';
import 'state/translate_ffi.dart' show kRequiredSymbols, openTranslateLibrary;
import 'state/storage_preferences.dart';
import 'package:xveil/core/error_journal.dart';
import 'package:xveil/core/diagnostic_journal.dart';
import 'package:xveil/core/log.dart';

/// The profile this launch resolved to. Declared beside [AppProfiles.directory]
/// — the data layer resolves model paths from it and must not import the
/// entrypoint — and re-exported here, where every reader already looks for it.
export 'data/storage/app_profile.dart' show activeProfile;

Duration? _disableAutomaticProviderRetry(int retryCount, Object error) => null;

/// Command-line arguments as delivered by the embedder — every desktop
/// platform (macOS needs MainFlutterWindow to hand argv to the Dart project;
/// Linux and Windows do it for free). Empty on mobile, where a launcher icon
/// carries no flags and [AppProfiles.envVar] is the only lever.
List<String> launchArguments = const [];

Future<void> main([List<String> args = const []]) async {
  launchArguments = args;
  // Root-zone safety net. The app does heavy lifecycle churn (unlock,
  // identity-switch, storage-compaction all tear the session down and reopen),
  // and the FFI boundary (hidden_volume / veil_flutter) throws. Without a
  // global handler an uncaught async error has nowhere to go: it logs to the
  // console and the UI silently wedges (or, on a synchronous build error,
  // flashes a red ErrorWidget). These handlers turn every uncaught error into
  // a logged, survived event. They are defense-in-depth ONLY — the call sites
  // still guard + recover; this is the net under them.
  runZonedGuarded(() {
    // Offline and online launches alike may have abandoned encrypted archive
    // staging after a force-stop. This maintenance cannot block the UI.
    unawaited(sweepArchiveSpoolsInBackground());
    return runStartup();
  }, (error, stack) {
    devLog(() => 'xVeil[uncaught:zone]: $error\n$stack');
    errorJournal.record(
      kind: 'zone',
      error: error,
      stack: stack,
      atMs: DateTime.now().millisecondsSinceEpoch,
    );
  });
}

/// Bring the app up, and put SOMETHING on screen even if that fails.
///
/// The zone handler around this can only LOG an uncaught error; it cannot
/// un-skip the `runApp` the throw jumped over. Every failure in [boot] — a
/// preference store that will not install, a container path that will not
/// resolve, a provider override that throws while it is built — therefore ended
/// as an empty window: the process alive, a log written where nobody looks, and
/// a user with no way to tell whether their data had been touched.
///
/// [boot] and [bootWithRuntimeBase] resume startup once preferences are
/// installed. The latter accepts a different Windows runtime folder. The
/// initial preference load is separate so only that stage can be retried.
@visibleForTesting
Future<void> runStartup({
  Future<void> Function()? boot,
  Future<void> Function(String? runtimeBase)? bootWithRuntimeBase,
  Future<void> Function()? bootOffline,
  String? runtimeBase,
  Future<ProfilePreferencesBootstrap> Function() loadPreferences =
      _loadStartupPreferences,
  void Function(Widget) present = runApp,
  FutureOr<bool> Function(ManagedStorageAclWarning, {required bool remember})
      recordAclApproval =
      recordStorageAclApproval,
  Future<bool> Function(ManagedStorageAclWarning) restoreAclApproval =
      restoreRememberedStorageAcl,
  bool Function(String) rememberRuntimeBase = rememberWindowsRuntimeBase,
}) async {
  assert(boot == null || bootWithRuntimeBase == null);
  persistStorageAclReplacement = rememberStorageAclReplacement;
  var loadingPreferences = false;
  var openOffline = bootOffline;
  var resumeBoot =
      bootWithRuntimeBase ?? (boot == null ? null : (String? _) => boot());
  try {
    if (resumeBoot != null) {
      await resumeBoot(runtimeBase);
      return;
    }
    WidgetsFlutterBinding.ensureInitialized();
    diagnosticBackgroundReader = veil.VeilBackground.diagnosticState;
    loadingPreferences = true;
    final preferences = await loadPreferences();
    loadingPreferences = false;
    Future<void> bootProfile(String? base, {bool offline = false}) =>
        _bootAndRunApp(preferences, present, base, offline: offline);
    openOffline = () => bootProfile(runtimeBase, offline: true);
    resumeBoot = bootProfile;
    await resumeBoot(runtimeBase);
  } catch (e, st) {
    final storageFailure = switch (e) {
      ManagedWorkerFailure(:final filesystemFailure) => filesystemFailure,
      ManagedFsFailure() => e,
      ProfileChoiceReadFailure(:final filesystemFailure) => filesystemFailure,
      _ => null,
    };
    final aclWarnings = switch (e) {
      ManagedWorkerFailure(:final aclWarnings) when aclWarnings.isNotEmpty =>
        aclWarnings,
      _ => storageFailure?.aclWarnings ?? const <ManagedStorageAclWarning>[],
    };
    final runtimeFailure = e is RuntimeDirNotPrivate ? e : null;
    final runtimeReview = runtimeFailure?.accessReview;
    Future<void> retryStartup({String? selectedBase}) => runStartup(
      bootWithRuntimeBase: resumeBoot,
      bootOffline: openOffline,
      runtimeBase: selectedBase ?? runtimeBase,
      loadPreferences: loadPreferences,
      present: present,
      recordAclApproval: recordAclApproval,
      restoreAclApproval: restoreAclApproval,
      rememberRuntimeBase: rememberRuntimeBase,
    );
    final unapproved = <ManagedStorageAclWarning>[];
    for (final warning in {
      for (final warning in aclWarnings) warning.fingerprint: warning,
    }.values) {
      if (!warning.canContinue || !await restoreAclApproval(warning)) {
        unapproved.add(warning);
      }
    }
    if (aclWarnings.isNotEmpty && unapproved.isEmpty) {
      await retryStartup();
      return;
    }
    devLog(() => 'xVeil[startup]: FAILED before runApp: $e\n$st');
    final StartupPreferenceFailure? preferenceFailure = switch (e) {
      ManagedWorkerFailure(
        :final kind,
        :final preferencesOpenReason?,
        :final ancestorRefusal,
      ) =>
        (
          stage: StartupPreferenceFailureStage.open,
          code: preferencesOpenReason.index,
          state: kind.index,
          ancestorRefusal: ancestorRefusal,
        ),
      ManagedWorkerFailure(
        :final kind,
        :final preferencesReadReason?,
        :final ancestorRefusal,
      ) =>
        (
          stage: StartupPreferenceFailureStage.read,
          code: preferencesReadReason.index,
          state: kind.index,
          ancestorRefusal: ancestorRefusal,
        ),
      ProfileChoiceReadFailure(:final diagnosticCode) => (
        stage: StartupPreferenceFailureStage.choice,
        code: diagnosticCode,
        state: null,
        ancestorRefusal: null,
      ),
      ProfilePreferencesFormatFailure(:final reason) => (
        stage: StartupPreferenceFailureStage.format,
        code: reason.index,
        state: null,
        ancestorRefusal: null,
      ),
      _ => null,
    };
    if (preferenceFailure != null) {
      diagnosticJournal.record(
        preferenceFailure.stage.event,
        values: {
          DiagnosticMetric.code: preferenceFailure.code,
          DiagnosticMetric.state: ?preferenceFailure.state,
          DiagnosticMetric.ancestorDepth:
              ?preferenceFailure.ancestorRefusal?.depth,
          DiagnosticMetric.ancestorCause:
              ?preferenceFailure.ancestorRefusal?.cause?.index,
        },
      );
    }
    errorJournal.record(
      kind: 'startup',
      error: e,
      stack: st,
      atMs: DateTime.now().millisecondsSinceEpoch,
      startupPreferenceFailure: preferenceFailure,
    );
    final storageFailureReason = switch (e) {
      _ when storageFailure != null => managedStorageFailureReason(
        storageFailure,
      ),
      ManagedWorkerFailure(:final preferencesWriteReason?) =>
        preferencesWriteReason,
      ManagedWorkerFailure() when loadingPreferences =>
        e.preferencesOpenReason ?? e.preferencesReadReason,
      FileSystemException()
          when loadingPreferences && fileSystemAccessDenied(e) =>
        ManagedPreferencesFailureReason.filesystemAccessDenied,
      FileSystemException()
          when loadingPreferences &&
              e.path != null &&
              Directory(e.path!).existsSync() =>
        ManagedPreferencesFailureReason.fileType,
      ProfileChoiceReadFailure() when loadingPreferences =>
        e.malformed
            ? ManagedPreferencesFailureReason.profileChoiceInvalid
            : ManagedPreferencesFailureReason.profileChoiceUnreadable,
      _ => null,
    };
    final unsafeAncestor =
        storageFailureReason == ManagedPreferencesFailureReason.unsafeAncestor;
    final canRetry =
        storageFailureReason == ManagedPreferencesFailureReason.busy ||
        e is ProfileChoiceReadFailure && e.busy ||
        e is FileSystemException && storageFailureReason != null ||
        storageFailure != null &&
            storageFailure.kind != ManagedFsFailureKind.erasurePending;
    present(
      StartupFailedApp(
        preferencesReason: storageFailureReason,
        storageRefusalPath:
            storageFailure?.path ??
            (e is FileSystemException && loadingPreferences ? e.path : null),
        preferencesFormatFailed:
            loadingPreferences && e is ProfilePreferencesFormatFailure,
        preferencesUnsafeAncestor: unsafeAncestor,
        ancestorRefusal: unsafeAncestor
            ? storageFailure?.ancestorRefusal ??
                  preferenceFailure?.ancestorRefusal
            : null,
        runtimeFailure: runtimeFailure,
        acceptRuntimeAccess: runtimeReview == null
            ? null
            : (remember) async {
                if (remember && !rememberRuntimeBase(runtimeReview.base)) {
                  return false;
                }
                if (!await recordAclApproval(
                  runtimeReview.approval,
                  remember: remember,
                )) {
                  return false;
                }
                await retryStartup(selectedBase: runtimeReview.base);
                return true;
              },
        openOffline: runtimeFailure?.retryable == true && openOffline != null
            ? () => runStartup(
                boot: openOffline,
                loadPreferences: loadPreferences,
                present: present,
                recordAclApproval: recordAclApproval,
                restoreAclApproval: restoreAclApproval,
              )
            : null,
        retryWithRuntimeBase: runtimeFailure?.retryable == true && boot == null
            ? (selectedBase) => retryStartup(selectedBase: selectedBase)
            : null,
        retryPreferences:
            canRetry ||
                unapproved.isNotEmpty ||
                runtimeFailure?.retryable == true
            ? retryStartup
            : null,
        aclWarnings: unapproved,
        acceptAclWarning:
            unapproved.isEmpty ||
                unapproved.any((warning) => !warning.canContinue)
            ? null
            : (remember) async {
                for (final warning in unapproved) {
                  if (!await recordAclApproval(warning, remember: remember)) {
                    return false;
                  }
                }
                await retryStartup();
                return true;
              },
      ),
    );
  }
}

/// Everything between process start and the app appearing on screen. Extracted
/// so [runStartup] has one thing to guard and one thing to fall back from.
/// Whether the config-file dev boot may run on this platform (report12 X-L5).
///
/// It ends at `veil-cli`, a BINARY: iOS cannot spawn one at all, and a phone
/// that half-started a subprocess launcher is worse off than one that never
/// tried. Mobile boots the node in-process instead, which is what the app
/// actually ships.
///
/// `no_subprocess_on_mobile_paths_test` already lists `veil_node.dart` as
/// desktop-only and names THIS branch as the reason a phone never reaches it.
/// That was a claim about reachability with nothing enforcing it — two
/// environment variables were the whole condition. This is what makes it true.
@visibleForTesting
bool configFileDevBootAllowed({
  required bool isMacOS,
  required bool isLinux,
  required bool isWindows,
}) => isMacOS || isLinux || isWindows;

Future<ProfilePreferencesBootstrap> _loadStartupPreferences() {
  // FIRST, before anything can read a preference: take the app's
  // preferences out of the platform's system store and into a file in the
  // active profile's own directory (audit XV-16).
  //
  // On iOS the system store is `Library/Preferences/<bundle>.plist`, which
  // iOS copies into iCloud and encrypted device backups; the
  // exclude-from-backup flag the app sets covers Application Support and
  // cannot reach a directory the system owns. What was leaving the device
  // in the clear was the whole posture — active profile, whether the
  // profile switcher had been found, proxy and VPN routing policy with its
  // app list and subnets, notification settings, language — and, in the KEY
  // NAMES, a roster of which profiles exist at all.
  //
  // Ordering is load-bearing: `SharedPreferences` caches its map on first
  // use, so this has to win the race with every other reader.
  //
  // Managed profiles must acquire the native preference owner before startup
  // can proceed. Builds using the legacy backend can fall back to ephemeral
  // preferences if a platform path or the preference file is unavailable.
  return bootstrapProfilePreferences(
    supportDir: () async => (await getApplicationSupportDirectory()).path,
    args: launchArguments,
    onError: (e, st) {
      diagnosticJournal.record(DiagnosticEvent.preferenceStoreFallback);
      errorJournal.record(
        kind: 'preference-store-fallback',
        error: e,
        stack: st,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      devLog(
        () =>
            'xVeil[prefs]: profile preference install failed, running on an '
            'in-memory store for this session: $e\n$st',
      );
    },
  );
}

Future<void> _bootAndRunApp(
  ProfilePreferencesBootstrap preferences,
  void Function(Widget) present,
  String? runtimeBase, {
  bool offline = false,
}) async {
  if (preferences.erasurePending) {
    final source = preferences.legacyPreferences;
    if (source == null) {
      present(const ProfileErasurePendingApp());
      return;
    }
    final actions = BackgroundServiceActions.platform();
    final recovery = ColdProfileErasureRecovery(
      source: source,
      secretStore: const QuickUnlockSecretStore(),
      authentication: LocalScreenAuthentication(),
      retireBackground: actions.retireForErasure,
    );
    present(
      ProfileErasurePendingApp(
        recover: () async {
          try {
            await recovery.resume();
          } catch (error, stack) {
            errorJournal.record(
              kind: 'profile-erasure-recovery',
              error: error,
              stack: stack,
              atMs: DateTime.now().millisecondsSinceEpoch,
            );
            rethrow;
          }
        },
        onRecovered: () {
          Future<void> reopen(String? base, {bool offline = false}) =>
              _runBootstrappedApplication(
                profile: source.profile,
                runtimeBase: base,
                supportDirectory: source.supportDirectory,
                present: present,
                offline: offline,
              );
          return runStartup(
            bootWithRuntimeBase: reopen,
            bootOffline: () => reopen(null, offline: true),
            present: present,
          );
        },
        close: recovery.close,
      ),
    );
    return;
  }
  await _runBootstrappedApplication(
    profile: preferences.profile!,
    runtimeBase: runtimeBase,
    supportDirectory: preferences.supportDirectory,
    present: present,
    offline: offline,
  );
}

Future<void> _runBootstrappedApplication({
  required String profile,
  required String? supportDirectory,
  required String? runtimeBase,
  required void Function(Widget) present,
  required bool offline,
}) async {
  activeProfile = profile;

  // Whether the translation engine is reachable, answered once at startup.
  //
  // The whole probe is INSIDE the closure on purpose: `devLog` only calls it
  // when logging is on, so a release build with diagnostics off pays nothing.
  // A probe placed outside the gate has cost this app real time before.
  //
  // Worth answering at boot rather than at first use because the failure it
  // catches is invisible otherwise: on iOS the archive is linked into the
  // executable, and an executable exports nothing by default -- a whole
  // release configuration shipped with the engine inside the binary and
  // unreachable, and nothing would have said so until somebody tried to
  // translate and got "unavailable".
  devLog(() {
    final library = openTranslateLibrary();
    return library == null
        ? 'xVeil[translate]: engine NOT reachable from this build'
        : 'xVeil[translate]: engine reachable, '
              '${kRequiredSymbols.length} entry points';
  });

  // Initialize window_manager. DesktopTrayHost takes over the close button
  // once its tray menu is ready.
  //
  // Guarded because this runs BEFORE `runApp` (audit X-16). The zone
  // handler below catches the error and logs it, but there is no UI yet to
  // log it to: the user gets a window that never appears, over an optional
  // piece of window chrome. Losing the tray behaviour is a far smaller
  // failure than losing the app, so carry on without it.
  try {
    await initDesktopWindow();
  } catch (e, st) {
    devLog(() => 'xVeil: desktop window setup failed, continuing: $e\n$st');
  }

  // Content hashing on the native digest (~30-50x the pure-Dart rate):
  // with package:crypto a 64 MiB attachment spent ~1.8 s hashing before
  // its offer could go out. Probe once — an older bundled dylib without
  // the symbol keeps the pure-Dart fallback (identical digests either
  // way, so contentIds and dedup are unaffected).
  try {
    veil.VeilCrypto.sha256(Uint8List(0));
    ContentManifest.sha256Override = veil.VeilCrypto.sha256;
    devLog(() => 'xVeil[init]: native sha256 engaged for content hashing');
  } catch (_) {
    devLog(() => 'xVeil[init]: native sha256 unavailable, Dart fallback');
  }

  final cli = Platform.environment['XVEIL_VEIL_CLI'];
  final config = Platform.environment['XVEIL_VEIL_CONFIG'];
  final devConfig =
      configFileDevBootAllowed(
            isMacOS: Platform.isMacOS,
            isLinux: Platform.isLinux,
            isWindows: Platform.isWindows,
          ) &&
          cli != null &&
          cli.isNotEmpty &&
          config != null &&
          config.isNotEmpty
      ? (cli: cli, config: config)
      : null;
  // Claim the runtime before opening another managed owner, so a retry can
  // reuse the admitted preferences or open local data without a node.
  final runtimeDirectory =
      !offline &&
          devConfig == null &&
          ensureVeilClientLoaded() &&
          embeddedNodeAvailable()
      ? await _claimStartupRuntime(supportDirectory, runtimeBase: runtimeBase)
      : null;
  final BootstrapResult boot;
  try {
    boot = await _bootstrapOverrides(
      supportDirectory: supportDirectory,
      devConfig: devConfig,
      runtimeDirectory: runtimeDirectory,
      offline: offline,
    );
  } catch (_) {
    await _discardStartupRuntime(runtimeDirectory);
    rethrow;
  }
  if (boot.managedErasurePending ||
      mustRefuseInsecureStorage(
        shipped: kReleaseMode || kProfileMode,
        secureStorageReady: boot.secureStorageReady,
        managedStorage: managedStorageEnabled,
      )) {
    await _discardStartupRuntime(runtimeDirectory);
  } else {
    // Record profile-wide calendar continuity before any identity is opened.
    // This is additional local evidence only, not an authority for validity.
    final calendar = persistentDelegationCalendarGuard(profilePreferences());
    await calendar.ready;
    boot.overrides.add(delegationCalendarGuardProvider.overrideWithValue(calendar));
  }

  final priorFlutterOnError = FlutterError.onError;
  FlutterError.onError = (details) {
    devLog(
      () =>
          'xVeil[uncaught:flutter]: ${details.exceptionAsString()}\n${details.stack}',
    );
    errorJournal.record(
      kind: 'flutter',
      error: details.exception,
      stack: details.stack,
      atMs: DateTime.now().millisecondsSinceEpoch,
    );
    // Keep the framework default (red ErrorWidget in debug, console in
    // release) so a genuine widget bug is still diagnosable in dev.
    priorFlutterOnError?.call(details);
  };

  // Uncaught async / platform errors (the fire-and-forget teardown legs the
  // audit flagged). Returning true marks them handled so they don't escalate.
  PlatformDispatcher.instance.onError = (error, stack) {
    devLog(() => 'xVeil[uncaught:platform]: $error\n$stack');
    errorJournal.record(
      kind: 'platform',
      error: error,
      stack: stack,
      atMs: DateTime.now().millisecondsSinceEpoch,
    );
    return true;
  };

  // In a SHIPPED build never surface a raw stack-trace red screen to the
  // user (poor UX, and a stack on screen is an information leak in a deniable
  // app). Replace it with a neutral placeholder; the error is still logged
  // above. Debug keeps the red screen so developers see failures.
  if (kReleaseMode) {
    ErrorWidget.builder = (details) => const SizedBox.shrink();
  }

  present(applicationForBootstrap(boot, shipped: kReleaseMode || kProfileMode));
}

Future<void> _discardStartupRuntime(String? path) async {
  if (path == null || !runtimeCleanupAllowed(path)) return;
  try {
    verifyRuntimeDir(path);
    if (runtimeDirIsOurs(path)) {
      await File('$path/$kRuntimeDirMarker').delete();
      await Directory(path).delete();
    }
  } catch (_) {
    // Startup already has its own outcome. This cleanup is best effort.
  }
}

List<ManagedStorageAclWarning> _acceptedStartupAccessWarnings(
  String? supportDirectory,
  String? runtimeDirectory,
) {
  final warnings = <String, ManagedStorageAclWarning>{};
  if (supportDirectory != null && Platform.isWindows) {
    final prefs = profilePrefsPath(supportDirectory, activeProfile);
    final choice = activeProfilePath(supportDirectory);
    final paths = {prefs, '$prefs.lock', choice, '$choice.lock'};
    for (var directory = File(prefs).parent; ; directory = directory.parent) {
      paths.add(directory.path);
      if (directory.parent.path == directory.path) break;
    }
    for (final path in paths) {
      try {
        final facts = const ManagedFsPlatform().inspectAcl(path);
        final warning = facts.aclWarning;
        if (facts.aclApproved && warning != null) {
          warnings[warning.fingerprint] = warning;
        }
      } on ManagedFsFailure {
        // Optional status for existing, currently verified objects only.
      }
    }
  }
  for (final warning in acceptedRuntimeAccessWarnings(runtimeDirectory)) {
    warnings[warning.fingerprint] = warning;
  }
  return List.unmodifiable(warnings.values);
}

Future<String> _claimStartupRuntime(
  String? supportDirectory, {
  String? runtimeBase,
}) async {
  // Mobile sandbox policies can refuse sockets in the system temporary area.
  // Windows loopback control files also need stable directory ancestry.
  final override =
      runtimeBase ??
      Platform.environment['XVEIL_RUNTIME_DIR'] ??
      rememberedWindowsRuntimeBase();
  final base =
      override ??
      (Platform.isWindows
          ? supportDirectory ?? (await getApplicationSupportDirectory()).path
          : Platform.isAndroid || Platform.isIOS
          ? (await getApplicationSupportDirectory()).path
          : Directory.systemTemp.path);
  final windowsDefaults = Platform.isWindows && override == null;
  return claimRuntimeDirUnder(
    base,
    uniqueSuffix: '$pid',
    windowsFallbackBase: windowsDefaults ? windowsLocalRuntimeBase() : null,
    windowsPrivateFallbackBase: windowsDefaults ? programDataRuntimeBase : null,
    windowsOfferAccessReview: true,
    onWindowsRuntimeAttempt: (candidate, failure) => diagnosticJournal.record(
      switch (candidate) {
        0 when override != null => DiagnosticEvent.windowsRuntimeOverride,
        0 => DiagnosticEvent.windowsRuntimeProfile,
        1 => DiagnosticEvent.windowsRuntimeLocalAppData,
        _ => DiagnosticEvent.windowsRuntimeProgramData,
      },
      values: {
        DiagnosticMetric.success: failure == null ? 1 : 0,
        if (failure?.refusal case final reason?)
          DiagnosticMetric.runtimeDirectoryRefusal: reason.index,
      },
    ),
  );
}

/// Select the startup boundary before constructing ordinary application
/// providers. Pending erasure takes precedence over both debug fakes and the
/// generic unavailable-library screen.
@visibleForTesting
Widget applicationForBootstrap(
  BootstrapResult boot, {
  required bool shipped,
  bool managedStorage = managedStorageEnabled,
}) {
  if (boot.managedErasurePending) return const ProfileErasurePendingApp();
  if (mustRefuseInsecureStorage(
    shipped: shipped,
    secureStorageReady: boot.secureStorageReady,
    managedStorage: managedStorage,
  )) {
    // Refuse here rather than anywhere later: this runs before the router,
    // so no unlock screen, no onboarding and no API can be reached by any
    // subsequent navigation. A dead end is the point.
    return const StorageUnavailableApp();
  }

  return ProviderScope(
    overrides: boot.overrides,
    // Riverpod 3 retries failed providers by default. Preserve the
    // established fail-fast behavior here: operational retries already
    // live in the mailbox/node services with their own bounded backoff,
    // while retrying provider construction could duplicate side effects.
    retry: _disableAutomaticProviderRetry,
    child: const DesktopTrayHost(child: DebugSoakHookHost(child: XVeilApp())),
  );
}

/// Whether this build must refuse to start rather than run on the fake store.
///
/// [FakeKvLogStore] is the dev/test wiring: EVERY non-empty password opens the
/// SAME in-memory space, nothing is encrypted and nothing survives the process.
/// Degrading to it is defensible while developing and indefensible in a build
/// handed to someone: the app would show a password prompt, accept whatever was
/// typed, and present an empty space that looks like their secure one. They
/// would write a recovery phrase down for a container that does not exist.
///
/// The old code degraded silently in exactly the build where it mattered. Its
/// FATAL banner goes through [devLog], which is compiled out under
/// `dart.vm.product` unless XVEIL_RELEASE_LOG is set — so a shipped build with
/// a missing or ABI-broken hidden-volume library said nothing at all.
///
/// Pure and separate so the decision is unit-testable without a bootstrap:
/// the same reason [redirectForPhase] and [shouldOpenJoinSheet] are.
bool mustRefuseInsecureStorage({
  required bool shipped,
  required bool secureStorageReady,
  bool managedStorage = false,
}) => (shipped || managedStorage) && !secureStorageReady;

/// What [_bootstrapOverrides] resolved: the provider overrides, and whether the
/// NATIVE container actually backs storage. The flag is not derivable from the
/// override list — an empty list is both "nothing to override" and "the secure
/// path failed", which is precisely the ambiguity that let this ship.
typedef BootstrapResult = ({
  List<Override> overrides,
  bool secureStorageReady,
  bool managedErasurePending,
});

/// Builds provider overrides at launch:
/// - Native hidden-volume storage when available (else the in-memory fake, and
///   see [mustRefuseInsecureStorage] for what a shipped build does then).
/// - The real veil stack ONLY when the opt-in env flags XVEIL_VEIL_CLI +
///   XVEIL_VEIL_CONFIG are set; otherwise the default loopback path is left
///   entirely untouched. A veil-side failure still degrades to the loopback
///   fakes rather than blocking launch — an app that cannot reach the network
///   is honest about it on screen, unlike one that cannot protect a password.
Future<BootstrapResult> _bootstrapOverrides({
  required String? supportDirectory,
  required ({String cli, String config})? devConfig,
  required String? runtimeDirectory,
  required bool offline,
}) async {
  final overrides = <Override>[];
  overrides.add(
    startupAcceptedAccessWarningsProvider.overrideWithValue(
      _acceptedStartupAccessWarnings(supportDirectory, runtimeDirectory),
    ),
  );
  var secureStorageReady = false;
  String? storePath; // the deniable container path, shared with the boot config
  unawaited(_sweepPickedFileCache());

  try {
    if (ensureHiddenVolumeLoaded()) {
      // XVEIL_STORE_PATH lets two instances on one machine use separate
      // containers (dev/demo); otherwise the per-app support dir.
      final override = Platform.environment['XVEIL_STORE_PATH'];
      // Reuse the location already admitted for preferences. A second plugin
      // answer must not bind the container/router to a different profile.
      final dir = supportDirectory == null
          ? await getApplicationSupportDirectory()
          : Directory(supportDirectory);
      // [activeProfile] was resolved in main() together with the preference
      // store that belongs to it. The default profile resolves to the
      // historical container path, so an existing install is untouched and a
      // user who never opens the switcher cannot tell this exists.
      final prefs = await profilePreferences();
      final path = (override != null && override.isNotEmpty)
          ? override
          : AppProfiles.storePath(dir.path, activeProfile);
      if (activeProfile != AppProfiles.defaultName) {
        // Created here rather than lazily by the container opener: a missing
        // parent directory surfaces as an opaque native open failure.
        await Directory(
          AppProfiles.directory(dir.path, activeProfile),
        ).create(recursive: true);
        devLog(() => 'xVeil[profile]: running on "$activeProfile" ($path)');
      }
      final leanPadding =
          prefs.getBool(kStorageLeanPaddingPref) ?? kStorageLeanPaddingDefault;
      final paddingPreset = leanPadding
          ? hv.PaddingPreset.none
          : hv.PaddingPreset.bucket256KiB;
      storePath = path;
      HiddenVolumeStorage makeLegacyStorage() {
        // Open + serve the space on a dedicated worker isolate on EVERY
        // platform. Android ANR traces proved that the old mobile-inline
        // exception could park the Flutter main thread inside SpaceHandle.open
        // for >5s. The worker resolves the packaged Android soname in its own
        // isolate and both openers retain a guarded inline fallback for a
        // genuine worker bootstrap failure.
        //
        // BOTH openers, now. The master `openWithKeys` path was still lifted
        // inline here — so entering an identity, switching identity or editing
        // the roster still opened and scanned the container ON THE UI
        // ISOLATE, which is the same >5s ANR with a different entry point
        // (audit XV-14).
        final storage = HiddenVolumeStorage.async(
          workerSpaceOpener(path, paddingPreset: paddingPreset),
          keysOpener: workerKeysSpaceOpener(path, paddingPreset: paddingPreset),
        );
        // Large-file tier (Phase B): blobs too big for the hidden-volume index
        // are stored ENCRYPTED here (per-blob key + opaque name kept in the
        // volume). Alongside the container so a separate store (dev override)
        // gets its own. Capability only — a large file is stored on disk only
        // when the per-identity policy opts in (the receiver gates download).
        storage.useOnDiskTier(blobRootFor(path));
        return storage;
      }

      // New identities use independently owned encrypted/plaintext stores or
      // explicitly chosen hidden storage. Existing hidden containers still use
      // the original factory; creating the router performs no migration.
      if (managedStorageEnabled) {
        final managedPath = '${File(path).parent.path}/visible-storage';
        if (FileSystemEntity.typeSync(managedPath, followLinks: false) ==
                FileSystemEntityType.notFound &&
            !const ManagedFsPlatform().createPrivateDirectory(managedPath)) {
          throw StateError('managed storage root creation failed');
        }
        final managed = await bootstrapManagedProfile(
          profileDirectory: managedPath,
          legacyFactory: makeLegacyStorage,
          legacyPath: File(path).absolute.path,
        );
        if (managed.erasurePending) {
          return (
            overrides: const <Override>[],
            secureStorageReady: false,
            managedErasurePending: true,
          );
        }
        final owner = managed.owner!;
        overrides.add(
          profileStorageRouterOwnerProvider.overrideWith((ref) {
            ref.onDispose(
              () => unawaited(
                owner.close().catchError((Object error) {
                  devLog(
                    () =>
                        'xVeil[storage]: profile router release not confirmed',
                  );
                }),
              ),
            );
            return owner;
          }),
        );
        overrides.add(
          singleSpaceStorageProvider.overrideWith((ref) {
            ref.watch(storageRouteRevisionProvider);
            return ref.watch(profileStorageRouterProvider)!.storage;
          }),
        );
      } else {
        overrides.add(
          singleSpaceStorageProvider.overrideWith((ref) {
            final storage = makeLegacyStorage();
            ref.onDispose(storage.close);
            return storage;
          }),
        );
      }
      secureStorageReady = true;
    } else {
      // SAFETY: the native hidden-volume library did not load, so the app is
      // about to run on the IN-MEMORY FAKE store — every password opens the same
      // space, with NO encryption and NO deniability. That must never pass
      // silently in a deniable messenger. On desktop this usually means the
      // dylibs weren't bundled into the .app (see scripts/bundle-macos-dylibs.sh).
      devLog(
        () =>
            'xVeil[storage]: ************************************************',
      );
      devLog(
        () =>
            'xVeil[storage]: FATAL: hidden-volume native lib NOT loaded — '
            'falling back to the IN-MEMORY FAKE store. Passwords are MEANINGLESS, '
            'data is NOT encrypted and is lost on exit. DO NOT trust this build.',
      );
      devLog(
        () =>
            'xVeil[storage]: ************************************************',
      );
    }
  } catch (e) {
    // Managed storage must not turn an unsafe path, native admission
    // failure or racing wipe into a successful in-memory onboarding session.
    if (managedStorageEnabled) rethrow;
    // Stay on the in-memory store — but make the degradation visible.
    devLog(
      () =>
          'xVeil[storage]: FATAL: secure storage init threw -> IN-MEMORY '
          'FAKE store (no encryption/deniability): $e',
    );
  }

  if (offline) {
    overrides.add(
      deniableBootProvider.overrideWithValue(
        DeniableBootConfig(runtimeDir: null, storePath: storePath),
      ),
    );
    overrides.add(
      nodeBootStateProvider.overrideWith(
        (ref) => const NodeStatus(phase: NodePhase.offline),
      ),
    );
    overrides.add(
      veilTransportProvider.overrideWith((ref) {
        final transport = FailClosedTransport();
        ref.onDispose(transport.dispose);
        return transport;
      }),
    );
  } else if (devConfig != null) {
    // Config-file dev path: boot from a pre-made config.toml at launch.
    try {
      if (ensureVeilClientLoaded()) {
        final sock = '${File(devConfig.config).parent.path}/app.sock';
        // XVEIL_NODE_MODE=embedded runs the node in-process (no subprocess) —
        // requires a node-embedded dylib. Default spawns veil-cli.
        final embedded = Platform.environment['XVEIL_NODE_MODE'] == 'embedded';
        final stack = await RealVeilStack.start(
          veilCliPath: devConfig.cli,
          configPath: devConfig.config,
          appSocketPath: sock,
          embedded: embedded,
        );
        overrides.add(realStackProvider.overrideWith((ref) => stack));
        devLog(
          () =>
              'xVeil[real:cfgfile]: connected, node=${stack.myInvite.nodeId.short}',
        );
      } else {
        devLog(() => 'xVeil[real]: veil dylib failed to load');
      }
    } catch (e) {
      devLog(() => 'xVeil[real]: start failed -> loopback: $e');
    }
  } else if (runtimeDirectory != null) {
    // Deniable path: the node boots IN-PROCESS post-unlock from the identity
    // stored inside the unlocked container (AppController._ensureRealStack),
    // so nothing identity-bearing is ever written to a config.toml. Each
    // instance needs its own listener port (XVEIL_LISTEN_PORT) + sockets dir.
    final runtimeDir = runtimeDirectory;
    // The soak hook is default-OFF now; say so once, or a stand polling a port
    // that answers nothing reads as a node that failed to bootstrap.
    final hookNote = debugHookDisabledExplanation();
    if (hookNote != null) devLog(() => hookNote);
    // Reap what non-graceful exits leaked (force-stop / OOM-kill / crash skip
    // the graceful teardown that would remove these): one xveil-rt-<pid> dir
    // per launch, each holding the node's veil-deferred working dir with a
    // ~1.5 MB outbox.db — hundreds of launches quietly cost ~100 MB.
    // Sweep the base we actually claimed under, not the platform default — an
    // operator who set XVEIL_RUNTIME_DIR gets their leftovers reaped too, and
    // the default path is unchanged when they did not.
    if (runtimeCleanupAllowed(runtimeDir)) {
      unawaited(sweepStaleRuntimeDirs(File(runtimeDir).parent.path));
    }
    final port =
        int.tryParse(Platform.environment['XVEIL_LISTEN_PORT'] ?? '') ??
        AppProfiles.listenPort(
          activeProfile,
          base: Platform.isIOS ? 9002 : 9000,
        );
    // XVEIL_BOOTSTRAP_PEERS points at a local JSON file (gitignored — a testnet
    // set is environment-specific, never committed) listing the network's
    // bootstrap peers. Absent ⇒ the node relies on its compiled-in BUILTIN_SEEDS.
    // Bootstrap peers serve two roles: DHT entry points AND mailbox-relay
    // candidates (the receiver advertises one in its rendezvous ad so senders
    // can reach it by node_id behind NAT). The env-file path is for desktop
    // testnets; when it's empty — ALWAYS on a packaged mobile build — fall back
    // to the bundled production seeds. Without this the mobile node has NO relay
    // candidate, never registers a rendezvous publisher, and is unreachable by
    // node_id. (These mirror veil's compiled-in builtin_seeds, so DHT bootstrap
    // is unchanged — this only makes them available to Dart as relay options.)
    // MERGE rather than either/or: the env file used to REPLACE the bundled
    // seeds, so naming one alternative entry point silently cost the node
    // every production seed — trading one single point of failure for
    // another. Both sets ride together, env entries first (an operator who
    // names a host meant it to be tried), deduplicated by public key.
    //
    // BUILT from this identity's answer to the shared-seed question, not
    // filtered afterwards: when the seeds are declined they are never merged
    // in, so nothing downstream is ever holding an address it could decide to
    // fall back to. The operator's env file survives either answer — declining
    // the SHARED seeds is not declining a node you named yourself. The other
    // half of the opt-out is `builtin_seed_policy = "never"` in the composed
    // node config (see [EmbeddedNode.withBuiltinSeedPolicy]); without it the
    // node dials its compiled-in seeds regardless of what this list holds.
    final useBundledSeeds = await bundledSeedsAllowed();
    final operatorPeers = _loadBootstrapPeers();
    final bundledSeeds = await _loadBundledSeeds();
    final bootstrapPeers = resolveBootstrapPeers(
      operatorPeers: operatorPeers,
      bundledSeeds: bundledSeeds,
      useBundledSeeds: useBundledSeeds,
    );
    // XVEIL_OBFS4_PSK: base64 deployment-wide obfs4 key for networks that pin
    // one (testnet/production). Without it, dialing obfs4 bootstrap peers fails
    // the handshake. Treated as config, not a secret — but environment-specific.
    // On mobile there is no env var, so fall back to the bundled deployment PSK
    // asset (gitignored; present in production builds, absent in clean clones).
    final obfs4Psk =
        Platform.environment['XVEIL_OBFS4_PSK'] ?? await _loadBundledObfs4Psk();
    // Reflectors are discovered from authenticated live peers. Packaged apps
    // deliberately inject no central endpoint into the per-identity config.
    const udpReflectors = <String>[];
    overrides.add(
      bundledSeedsChoiceProvider.overrideWith((ref) => useBundledSeeds),
    );
    // `overrideWith` rather than `overrideWithValue`: the peer list is REBUILT
    // whenever the answer changes, which is what makes the choice effective on
    // the launch it is made. Everything expensive (claiming the runtime dir,
    // reading the asset) already happened above and is captured — the closure
    // only composes an immutable value, so a rebuild has no side effects. Every
    // consumer `ref.read`s this, so nothing re-renders off the back of it.
    overrides.add(
      deniableBootProvider.overrideWith(
        (ref) => DeniableBootConfig(
          runtimeDir: runtimeDir,
          listenPort: port,
          // Read here for the same reason XVEIL_LISTEN_PORT is: a stand that
          // runs two instances on one machine has to move BOTH addresses, and
          // the metrics one had no lever at all.
          debugMetricsPort: int.tryParse(
            Platform.environment['XVEIL_METRICS_PORT'] ?? '',
          ),
          storePath: storePath,
          bootstrapPeers: resolveBootstrapPeers(
            operatorPeers: operatorPeers,
            bundledSeeds: bundledSeeds,
            useBundledSeeds: ref.watch(bundledSeedsChoiceProvider),
          ),
          // The two halves, kept APART as well as merged. The merged list above
          // is the pre-unlock one — it can only be built from one answer, and
          // this process may host several identities that answered differently.
          // Each boot path rebuilds its identity's own list from these
          // ([DeniableBootConfig.peersFor]).
          operatorPeers: operatorPeers,
          bundledSeeds: bundledSeeds,
          udpReflectors: udpReflectors,
          obfs4Psk: (obfs4Psk != null && obfs4Psk.isNotEmpty) ? obfs4Psk : null,
        ),
      ),
    );
    // Real node expected: show an honest "connecting…" until it's up (or an
    // error if the in-process boot fails) — never the demo node's fake count.
    overrides.add(
      nodeBootStateProvider.overrideWith(
        (ref) => const NodeStatus(phase: NodePhase.starting),
      ),
    );
    devLog(
      () =>
          'xVeil[real:deniable]: armed (runtimeDir=$runtimeDir port=$port '
          'bootstrapPeers=${bootstrapPeers.length} '
          'bundledSeeds=$useBundledSeeds '
          'obfs4Psk=${obfs4Psk != null && obfs4Psk.isNotEmpty} '
          'udpReflectors=${udpReflectors.length})',
    );
  } else if (Platform.isAndroid ||
      Platform.isIOS ||
      kReleaseMode ||
      kProfileMode) {
    // A packaged build ALWAYS ships the in-process node, so reaching here means
    // the native library failed to load / lacks the embedded-node FFI. Surface
    // that honestly instead of silently showing the demo node.
    //
    // `kReleaseMode || kProfileMode` covers DESKTOP too (audit XV-01). The
    // guard used to be mobile-only, so a packaged desktop build whose veil
    // dylib failed to load fell through with a null boot state — which selects
    // `FakeNodeController`, and the transport provider paired it with a
    // loopback that answers your own messages. A dev build still gets the demo
    // node, which is what it is for.
    overrides.add(
      nodeBootStateProvider.overrideWith(
        (ref) => const NodeStatus(
          phase: NodePhase.error,
          message: 'embedded node unavailable (native library failed to load)',
        ),
      ),
    );
    // Runtime admission already established that the embedded path is not
    // available. Do not attempt another FFI lookup while formatting the
    // diagnostic: a failed dlopen left no verified handle, and probing it
    // here used to turn the intended offline boot into a startup exception
    // only in diagnostic builds.
    devLog(() => 'xVeil[real]: embedded node unavailable');
  }

  return (
    overrides: overrides,
    secureStorageReady: secureStorageReady,
    managedErasurePending: false,
  );
}

/// What to complain about when the bundled obfs4 key did not arrive, or null
/// when its absence is the ordinary, expected kind.
///
/// TWO CAUSES WORE THE SAME ANSWER, and that is the defect this exists to end.
/// `null` used to mean both "this is a clean clone and the gitignored asset was
/// never bundled" — which is correct and must stay quiet — and "the asset IS
/// bundled and could not be read", which is a shipped build that can never
/// reach the production network. Without the key the transport refuses every
/// obfs4 bootstrap peer before any handshake, so the app starts, looks healthy,
/// and connects to nothing.
///
/// The one place that said anything went through `devLog`, which a release
/// build compiles out — so on exactly the builds where this matters it was
/// invisible. The complaint is therefore recorded where a shipped build can
/// still show it: the error journal behind "copy error report".
///
/// Pure, so both arms are reachable from a test with no asset bundle.
@visibleForTesting
String? bundledObfs4PskComplaint({
  required bool assetMissing,
  required String? raw,
}) {
  if (assetMissing) return null; // clean clone — expected, say nothing
  if (raw == null) {
    return 'the bundled obfs4 key is present but could not be read; '
        'without it every bootstrap peer is refused before any handshake';
  }
  if (raw.trim().isEmpty) {
    return 'the bundled obfs4 key is present but empty; '
        'without it every bootstrap peer is refused before any handshake';
  }
  return null;
}

/// Load the deployment-wide obfs4 PSK bundled for THIS BUILD'S NETWORK
/// (gitignored — present in shipped builds, absent in clean clones). Returns
/// null when the asset is missing/empty, so the node simply has no PSK (the
/// graceful-degradation path) rather than blocking launch. This is the mobile
/// equivalent of the desktop `XVEIL_OBFS4_PSK` env var.
///
/// Degrading gracefully is right; degrading SILENTLY was not — see
/// [bundledObfs4PskComplaint].
Future<String?> _loadBundledObfs4Psk() async {
  String? raw;
  var assetMissing = false;
  try {
    raw = (await rootBundle.loadString(veilNetwork.obfs4PskAsset)).trim();
  } on FlutterError {
    // The asset is not in the manifest at all: `loadString` answers a missing
    // asset with a FlutterError, and that is the clean-clone case. Anything
    // else — a platform read that failed, a decode that failed — is a bundled
    // asset this build could not get at, and is worth saying out loud.
    assetMissing = true;
  } catch (_) {
    raw = null;
  }
  final complaint = bundledObfs4PskComplaint(
    assetMissing: assetMissing,
    raw: raw,
  );
  if (complaint != null) {
    errorJournal.record(
      kind: 'network',
      error: complaint,
      atMs: DateTime.now().millisecondsSinceEpoch,
    );
    devLog(() => 'xVeil[bootstrap]: $complaint');
  }
  return (raw == null || raw.isEmpty) ? null : raw;
}

/// Load bootstrap peers from the local JSON file named by `XVEIL_BOOTSTRAP_PEERS`
/// (a list of `{transport, public_key, nonce, algo?}`). Best-effort: a missing
/// or malformed file degrades to the empty set (compiled-in seeds), never blocks
/// launch. The file is gitignored — a testnet set must not land in the repo.
List<BootstrapPeerCfg> _loadBootstrapPeers() {
  final path = Platform.environment['XVEIL_BOOTSTRAP_PEERS'];
  if (path == null || path.isEmpty) return const [];
  try {
    final raw = File(path).readAsStringSync();
    final json = jsonDecode(raw);
    if (json is List) return BootstrapPeerCfg.listFromJson(json);
    devLog(() => 'xVeil[bootstrap]: $path is not a JSON array — ignoring');
  } catch (e) {
    devLog(() => 'xVeil[bootstrap]: failed to read $path: $e');
  }
  return const [];
}

/// Load the bundled seed descriptors for THIS BUILD'S NETWORK (public —
/// mirrors veil's builtin_seeds for the same network). The mobile fallback when
/// no
/// environment bootstrap file is set, so the node has concrete mailbox-relay
/// candidates and can publish a rendezvous ad. Absent (clean clone) ⇒ empty.
Future<List<BootstrapPeerCfg>> _loadBundledSeeds() async {
  try {
    final raw = await rootBundle.loadString(veilNetwork.seedsAsset);
    final json = jsonDecode(raw);
    if (json is List) return BootstrapPeerCfg.listFromJson(json);
  } catch (_) {
    // Asset not bundled (clean clone) — degrade to the compiled-in seeds.
  }
  return const [];
}

/// Reap old `file_picker` cache copies. The picker COPIES every attached file
/// into `<cache>/file_picker/<ts>/` and never cleans up — heavy attach use
/// costs gigabytes that the user can only reclaim by clearing app data. A copy
/// is kept for [keep] so a recent attach can still re-serve (durable reoffer
/// reads from this path); an older reoffer honestly answers content-GONE,
/// exactly as when the OS itself evicts the cache dir under storage pressure.
Future<void> _sweepPickedFileCache({
  Duration keep = const Duration(hours: 24),
  int maxBytes = 512 * 1024 * 1024,
}) async {
  if (!(Platform.isAndroid || Platform.isIOS)) return; // desktop picks in place
  try {
    final cache = await getTemporaryDirectory();
    final dir = Directory('${cache.path}/file_picker');
    if (!await dir.exists()) return;
    final entries =
        <({FileSystemEntity entity, DateTime modified, int bytes})>[];
    var removed = 0;
    await for (final e in dir.list(followLinks: false)) {
      try {
        final stat = await e.stat();
        if (DateTime.now().difference(stat.modified) < keep) {
          entries.add((
            entity: e,
            modified: stat.modified,
            bytes: await _treeSizeBytes(e),
          ));
          continue;
        }
        await e.delete(recursive: true);
        removed++;
      } catch (_) {
        // best-effort per entry
      }
    }
    entries.sort((a, b) => b.modified.compareTo(a.modified)); // newest first
    var total = entries.fold<int>(0, (sum, e) => sum + e.bytes);
    for (final e in entries.reversed) {
      if (total <= maxBytes) break;
      try {
        await e.entity.delete(recursive: true);
        total -= e.bytes;
        removed++;
      } catch (_) {
        // best-effort per entry
      }
    }
    if (removed > 0) {
      devLog(() => 'xVeil[sweep]: reaped $removed picked-file cache entries');
    }
  } catch (_) {
    // cache dir unavailable — nothing to sweep
  }
}

Future<int> _treeSizeBytes(FileSystemEntity entity) async {
  try {
    final stat = await entity.stat();
    if (entity is File) return stat.size;
    if (entity is! Directory) return 0;
    var total = 0;
    await for (final child in entity.list(
      recursive: true,
      followLinks: false,
    )) {
      try {
        if (child is File) total += (await child.stat()).size;
      } catch (_) {}
    }
    return total;
  } catch (_) {
    return 0;
  }
}
