import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:meta/meta.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

import 'package:xveil/core/cleanup_legs.dart';
import 'package:xveil/core/filesystem_errors.dart';
import 'package:xveil/core/secret_wipe.dart' show wipeSecretBytes;
import 'package:xveil/core/posix_file_facts.dart';
import 'package:xveil/domain/sovereign_secret.dart';

import 'native_libs.dart' show openEnvLib, processLibFor;
import 'node/rendezvous_settings.dart';
// The DECISION only, never `bundled_seeds_prefs.dart`: the preference store is
// package:shared_preferences, which is package:flutter, and this file is on the
// headless daemon's import path — one such import stopped `dart build cli`
// producing the daemon at all while every app build stayed green (709f3b9).
import 'node/bundled_seeds.dart'
    show
        bundledSeedsAllowedFromSpace,
        kBundledSeedsDefault,
        meetingPointsAnswerInSpace,
        meetingPointsForBoot,
        meetingPolicyInSpace;
import 'node/dht_participation.dart';
import 'node/device_delegation_health.dart';
import 'node/mainline_checkpoint.dart';
import 'node/mainline_seeds.dart';
import 'node/remembered_peers.dart';
import 'node/yggdrasil.dart';
import 'node/embedded_yggdrasil.dart';
import 'node/embedded_node.dart';
import 'node/identity_config_fields.dart';
import 'node/mlkem_epoch_checkpoint.dart';
import 'node/node_controller.dart';
import 'node/proxy_routing.dart';
import 'node/publication_time.dart';
import 'node/publication_time_checkpoint.dart';
import 'node/ratchet_ffi.dart'
    show
        FfiRatchetStateHandle,
        RatchetStateHandle,
        dropRejectedRatchetStates,
        importRatchetStates,
        loadStoredRatchetStates,
        recoverReservedSendPositions;
import 'node/sovereign_identity_material.dart';
import 'node/identity_material_mutation.dart';
import 'node/veil_node.dart';
import 'storage/storage.dart';
import 'storage/managed_fs_contract.dart'
    show
        ManagedFsFailure,
        ManagedFsUnsafeReason,
        ManagedPathWitness,
        ManagedStorageAclWarning;
import 'storage/managed_fs_platform.dart'
    show ManagedDirectoryAccess, ManagedFsPlatform, readDarwinStorageAcl;
import 'storage/managed_fs_posix_acl.dart' show writePosixStorageAcl;
import 'storage/managed_fs_windows.dart' as windows;
import 'storage/storage_acl_approval.dart' show hasStorageAclApproval;
import 'storage/hidden_volume_storage.dart';
import 'storage/rollback_anchor.dart';
import '../state/ratchet_persistence.dart';
import '../state/peer_authorization_persistence.dart';
import '../domain/peer_authorization.dart';
import 'transport/bootstrap_invite.dart';
import 'transport/veil_flutter_transport.dart';
import 'transport/veil_transport.dart';
import 'package:xveil/core/log.dart';

/// Which meeting points to boot with, when the caller did not resolve them.
///
/// Three answers, not two. A space that never said anything leaves veil's own
/// default alone — that is the migration, and a later version adding a point
/// gives it to this identity without anybody re-answering. A space that could
/// not be READ is a different thing entirely, and treating it as silence gave
/// the node `all`: a read fault put back the wide setting for somebody who had
/// deliberately narrowed it, including the points that hand a stranger's
/// server the address this device connects from (report20 XV20-M1).
///
/// So an unreadable space gets the LOCAL network and nothing else. Not
/// "nowhere", because a node that looks nowhere finds nobody and the person
/// has a messenger that never connects; not "everywhere", because widening
/// somebody's exposure is not a thing to do on a guess. The local segment
/// announces to machines already on the same wire, which is the one place a
/// device is not telling anybody new where it is.
Future<List<String>?> _meetingPointsForBoot(
  Storage storage, {
  required bool automaticDiscovery,
}) async {
  if (!automaticDiscovery) return const <String>[];
  final answer = await meetingPointsAnswerInSpace(storage);
  if (!answer.readable) {
    devLog(
      () =>
          'xVeil[net]: could not read this identity\'s meeting points — '
          'looking on the local network only. A stored choice is not '
          'overridden by a failed read, and the wide default is not applied '
          'on a guess',
    );
  }
  return meetingPointsForBoot(answer);
}

// These codes are exported in diagnostic builds.
enum RuntimeDirectoryRefusal {
  invalidPath,
  notDirectory,
  unsafeAncestor,
  insufficientPrivacy,
  cannotVerify,
  cannotCreate,
  cannotWrite,
  nameExhausted,
  accessDenied,
}

typedef WindowsRuntimeAttempt = (int candidate, RuntimeDirNotPrivate failure);

class WindowsRuntimeAccessReview {
  WindowsRuntimeAccessReview(this.base, List<ManagedStorageAclWarning> warnings)
    : warnings = List.unmodifiable(warnings);

  final String base;
  final List<ManagedStorageAclWarning> warnings;

  ManagedStorageAclWarning get approval => warnings.first.withPolicy(
    fingerprint: crypto.sha256
        .convert(
          utf8.encode(
            jsonEncode([
              'xveil-windows-runtime-v1',
              p.windows.normalize(base).toLowerCase(),
              (warnings.map((warning) => warning.fingerprint).toList()..sort()),
            ]),
          ),
        )
        .toString(),
    canContinue: true,
  );
}

final _reviewedWindowsRuntimeRoots =
    <String, (WindowsRuntimeAccessReview, ManagedPathWitness)>{};

String _windowsRuntimePathKey(String path) =>
    p.windows.normalize(path).toLowerCase();

List<ManagedStorageAclWarning> acceptedRuntimeAccessWarnings(String? path) =>
    path == null
    ? const []
    : _reviewedWindowsRuntimeRoots[_windowsRuntimePathKey(path)]?.$1.warnings ??
          const [];

bool _underReviewedWindowsRuntimeRoot(String path) {
  final normalized = _windowsRuntimePathKey(path);
  return _reviewedWindowsRuntimeRoots.keys.any(
    (root) => root == normalized || p.windows.isWithin(root, normalized),
  );
}

/// A network permission decision cannot authorize recursive removal through
/// ancestry that another account can replace.
bool runtimeCleanupAllowed(String path) =>
    !Platform.isWindows || !_underReviewedWindowsRuntimeRoot(path);

/// Thrown when the runtime directory cannot be made owner-only.
///
/// Carried as its own type so the boot path can report it as a refusal rather
/// than as a generic I/O failure — the distinction the operator needs is
/// "we declined to start" versus "the disk is broken".
class RuntimeDirNotPrivate implements Exception {
  RuntimeDirNotPrivate(
    this.dir,
    this.reason, {
    this.aclWarning,
    this.retryable = false,
    this.refusal,
    this.windowsAttempts = const [],
    this.accessReview,
  });

  final String dir;
  final String reason;
  final ManagedStorageAclWarning? aclWarning;
  final bool retryable;
  final RuntimeDirectoryRefusal? refusal;
  final List<WindowsRuntimeAttempt> windowsAttempts;
  final WindowsRuntimeAccessReview? accessReview;

  @override
  String toString() =>
      'runtime directory $dir cannot be made owner-only ($reason); refusing to '
      'put the node control socket there';
}

/// What a document-side revocation actually accomplished.
///
/// A bool could not carry this: "already tombstoned" and "could not
/// tombstone" both read as false, and the difference is the whole security
/// question. The first means the key is dead — a retry of a revocation that
/// already landed, which is the ordinary shape of a repair — while the second
/// means the document still vouches for a device the operator believes they
/// just revoked. Reported live 2026-08-18 as one indistinguishable `false`.
enum DocumentRevocation {
  /// A master-signed tombstone was written for this device id by this call.
  tombstoned,

  /// The document already carried the tombstone. The key is dead; there was
  /// simply nothing left to do.
  alreadyTombstoned,

  /// The document was NOT amended: no usable sovereign material, the wrong
  /// credential (a certificate identity cannot be revoked through the phrase
  /// path), a refusal from the native guard, or an I/O failure. The device's
  /// key remains certified — callers must not report a revocation.
  failed;

  /// Whether the device's key is now out of the document, however it got
  /// there.
  bool get keyIsRetired => this != DocumentRevocation.failed;
}

/// What a delegation into the identity document actually accomplished.
///
/// Same reason [DocumentRevocation] exists: a bool collapsed "this key is
/// already in the document" — the ordinary shape of a re-link, and a success
/// — with "the document was not amended", which leaves the group trusting a
/// key no master ever certified. The linking ceremony proceeded on both,
/// producing a half-linked device whose every row fails verification on every
/// peer. Reported 2026-08-18.
enum DeviceDelegation {
  /// The document now names this device key, added by this call.
  delegated,

  /// The document already named it. A re-link, or a retry of a delegation
  /// that landed.
  alreadyPresent,

  /// The document was NOT amended: no usable sovereign material, a credential
  /// that cannot derive this identity's master, the key limit, or an I/O
  /// failure. The ceremony must stop — a group membership added on top of
  /// this is a device the identity does not vouch for.
  failed;

  /// Whether the document names the device key, however it got there.
  bool get documentNamesDevice => this != DeviceDelegation.failed;
}

/// The identity document holds a master-signed tombstone for this device id,
/// so its key can never be vouched for again — relinking requires a freshly
/// minted device key.
///
/// Its own type because the linking ceremony has a GROUP half that knows
/// nothing about tombstones: a swallowed refusal here lets the group admit
/// the id anyway, producing a member frames queue to that no verifier
/// accepts. Callers abort the whole ceremony on this.
class TombstonedDeviceException implements Exception {
  TombstonedDeviceException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Whether a failure to secure the runtime directory must stop the boot.
///
/// On macOS and Linux the path can sit on a filesystem other local users
/// share, so an unprotected directory is a real exposure and we refuse. On
/// Android and iOS the directory is inside the app sandbox — the OS is already
/// the boundary. Windows requires an explicit private DACL: Temp and profile
/// directories may inherit grants to other accounts even under a user profile.
bool runtimeDirMustBePrivate() =>
    Platform.isMacOS || Platform.isLinux || Platform.isWindows;

/// How this platform carries the node's two LOCAL control channels: the admin
/// socket the app drives the node through, and the app IPC socket it talks to
/// it over.
///
/// Platforms or runtime paths that cannot use Unix domain sockets take
/// authenticated loopback TCP instead:
///
///  * **iOS** — application-container paths exceed `sockaddr_un`'s `SUN_LEN` on
///    both physical devices and the Simulator, so the bind fails on a path the
///    app is not free to shorten.
///  * **Windows** — there is no Unix domain socket to bind at all. This was the
///    defect: Windows fell through to the POSIX branch and sent the node a bare
///    `C:\...\admin.sock`, which the FFI wrapped as `unix://C:\...` and pasted
///    into a TOML template, where `\U` opens a unicode escape. The shipped
///    build could not compose a config, let alone start a node, and said so
///    only as a TOML column number. veil's own `veil-cfg` already answers
///    `tcp://127.0.0.1:0` for `not(unix)`; this had been overriding it.
///  * **Long Unix paths** — Android adopted storage adds a volume identifier
///    before the app sandbox. Count the actual socket path in UTF-8 bytes,
///    including room for its NUL, rather than assuming app-private means short.
///
/// TCP and not a named pipe, on Windows, for three independent reasons:
/// `veil_node_start_deferred` rejects a `pipe://` endpoint outright, the Dart
/// readiness probe knows how to watch the TCP sidecars and knows nothing about
/// a pipe, and client-side anchor discovery already covers the TCP shape.
///
/// Pure and platform-named rather than reading [Platform] itself, so every
/// branch is reachable from a test on one host.
LocalEndpointPlan localEndpointPlanFor(
  String operatingSystem, {
  String? runtimeDir,
}) {
  // sockaddr_un.sun_path: Linux/Android 108, Darwin 104, including NUL.
  final maxPathBytes = switch (operatingSystem) {
    'android' || 'linux' => 107,
    _ => 103,
  };
  final pathTooLong =
      runtimeDir != null &&
      (utf8.encode('$runtimeDir/admin.sock').length > maxPathBytes ||
          utf8.encode('$runtimeDir/app.sock').length > maxPathBytes);
  return LocalEndpointPlan(
    loopbackTcp:
        operatingSystem == 'ios' || operatingSystem == 'windows' || pathTooLong,
  );
}

/// The local-endpoint shape [localEndpointPlanFor] picked, resolved against a
/// runtime directory.
///
/// The `*Socket` paths are what the APP watches and connects to; the
/// `*Endpoint` values are what the NODE is told to bind. Under Unix sockets
/// they are the same string. Under loopback TCP they differ: the node binds an
/// ephemeral port and drops `ipc.port`/`ipc.token` sidecars in the runtime
/// directory, and the app finds them through the `.anchor` path, whose parent
/// directory is the part that matters.
class LocalEndpointPlan {
  const LocalEndpointPlan({required this.loopbackTcp});

  /// Carry admin + IPC over authenticated loopback TCP, with `.anchor`
  /// sidecars, instead of Unix domain sockets.
  final bool loopbackTcp;

  String ipcSocket(String runtimeDir) =>
      loopbackTcp ? '$runtimeDir/ipc.anchor' : '$runtimeDir/app.sock';

  String adminSocket(String runtimeDir) =>
      loopbackTcp ? '$runtimeDir/admin.anchor' : '$runtimeDir/admin.sock';

  String ipcEndpoint(String runtimeDir) => loopbackTcp
      ? 'tcp://127.0.0.1:0?runtime_dir=$runtimeDir'
      : ipcSocket(runtimeDir);

  String adminEndpoint(String runtimeDir) => loopbackTcp
      ? 'tcp://127.0.0.1:0?runtime_dir=$runtimeDir'
      : adminSocket(runtimeDir);
}

/// `chmod 700`, through libc. Null when the mode was applied, otherwise WHY it
/// was not.
///
/// There is no subprocess fallback, and that is not a simplification. The
/// fallback was `Process.run('chmod', …)`, which resolves a bare command name
/// through PATH — the substitutable oracle audit C-01 was about — and which on
/// iOS does not run at all: `Starting new processes is not supported on iOS`.
/// A "fallback" that throws on the platform it exists for is worse than none,
/// because it converts "I could not apply the mode" into an exception nobody
/// reads as that.
///
/// Where libc genuinely cannot answer, this says so and lets
/// [restrictRuntimeDir] read the mode back: what the directory IS decides,
/// never what a call claimed about it.
Future<String?> _chmod700(String dir) async {
  final rc = posixChmod(dir, 0x1C0); // 0700
  if (rc == null) return 'chmod(2) is not available on this host';
  return rc == 0 ? null : 'chmod(2) refused $dir';
}

/// Create [path] as a directory that MUST NOT already exist.
///
/// `Directory.create` happily returns an existing directory, so it cannot say
/// "this one is mine, I just made it". `mkdir(2)` can, and it applies the mode
/// in the same call, which also closes the window in which the directory
/// existed at the process umask. Returns false when the path was taken (or the
/// creation failed for any other reason).
bool _createExclusiveDir(String path, {WindowsRuntimeAccessReview? review}) {
  if (Platform.isWindows) {
    // The protected DACL exists from the first instant. Tightening an inherited
    // ACL later would not revoke handles opened during the permissive window.
    if (!windows.createPrivateDirectory(path)) return false;
    _assertWindowsRuntimePath(path, private: true, review: review);
    return true;
  }
  final result = posixMkdirResult(path, 0x1C0); // 0700
  if (result != null) {
    if (result.code == 0) {
      if (Platform.isMacOS || Platform.isIOS) {
        final facts = posixLstat(path);
        if (facts != null &&
            facts.isDirectory &&
            facts.uid == posixEuid() &&
            readDarwinStorageAcl(path, facts)?.isNotEmpty == true) {
          posixSetModeForFile(
            path,
            facts,
            0x1c0,
            directory: true,
            applyAcl: (fd) => writePosixStorageAcl(fd, ''),
          );
        }
      }
      return true;
    }
    if (result.errno == 17) return false; // EEXIST
    throw FileSystemException(
      'could not create directory',
      path,
      OSError('mkdir failed', result.errno ?? OSError.noErrorCode),
    );
  }
  // No libc binding on an unsupported platform: the pre-check is not atomic,
  // but it is still a
  // refusal to adopt somebody else's directory rather than a silent reuse.
  if (FileSystemEntity.typeSync(path, followLinks: false) !=
      FileSystemEntityType.notFound) {
    return false;
  }
  try {
    Directory(path).createSync();
    return true;
  } on FileSystemException {
    return false;
  }
}

/// NTFS requires an empty directory for a reparse point. ProgramData's
/// normal write-attribute and add-entry grants are compatible with the private
/// fallback if an existing entry is protected from removal.
bool _windowsProgramDataHasProtectedEntry(
  String path,
  ManagedPathWitness strict,
  String? verifiedChild,
) {
  try {
    final fallback = windows.programDataRuntimeBase();
    if (fallback == null ||
        !windows.managedWindowsFinalPathMatches(
          path,
          Directory(fallback).parent.path,
        )) {
      return false;
    }
    final base = windows.inspect(path);
    if (!base.safeAncestor ||
        !base.sameObject(strict) ||
        base.accessPolicy != strict.accessPolicy) {
      return false;
    }
    // The system's Microsoft directory can establish this before the first
    // xVeil runtime base exists. On later checks the private base is enough.
    final anchor = windows.inspect(verifiedChild ?? p.join(path, 'Microsoft'));
    final current = windows.inspect(path);
    return anchor.safeAncestor &&
        current.sameObject(base) &&
        current.accessPolicy == base.accessPolicy;
  } on ManagedFsFailure {
    return false;
  }
}

/// Inspect only canonical Windows paths. Every parent must prevent replacement
/// by an untrusted account; read-only shared bases remain valid. The child
/// itself additionally needs current-user ownership and a private DACL.
void _assertWindowsRuntimePath(
  String path, {
  bool private = false,
  List<ManagedStorageAclWarning>? warnings,
  WindowsRuntimeAccessReview? review,
}) {
  final pathKey = _windowsRuntimePathKey(path);
  MapEntry<String, (WindowsRuntimeAccessReview, ManagedPathWitness)>? scope;
  if (warnings == null && review == null) {
    for (final entry in _reviewedWindowsRuntimeRoots.entries) {
      if (entry.key == pathKey || p.windows.isWithin(entry.key, pathKey)) {
        scope = entry;
        review = entry.value.$1;
        break;
      }
    }
  }
  final approved = review?.warnings
      .map((warning) => warning.fingerprint)
      .toSet();
  var current = Directory(path);
  String? verifiedChild;
  try {
    for (var depth = 0; depth < 256; depth++) {
      final facts = windows.inspect(
        current.path,
        includeApprovedAcl: true,
        protectFromReparseChanges: true,
        allowLegacyProfileFingerprint: false,
      );
      final stable =
          facts.safeAncestor ||
          facts.directory &&
              _windowsProgramDataHasProtectedEntry(
                current.path,
                facts,
                verifiedChild,
              );
      final needsPrivate =
          depth == 0 && private ||
          scope?.key == _windowsRuntimePathKey(current.path);
      final matchesRoot =
          scope?.key != _windowsRuntimePathKey(current.path) ||
          facts.sameObject(scope!.value.$2);
      final warning = facts.aclWarning;
      if (!facts.directory ||
          !matchesRoot ||
          needsPrivate && (!facts.ownerOnly || !facts.ownedByCurrentUser)) {
        throw RuntimeDirNotPrivate(
          current.path,
          'unsafe Windows directory permissions',
          aclWarning: facts.directory ? warning : null,
          refusal: !facts.directory
              ? RuntimeDirectoryRefusal.notDirectory
              : RuntimeDirectoryRefusal.insufficientPrivacy,
        );
      }
      if (!stable &&
          (warning == null ||
              approved?.contains(warning.fingerprint) != true)) {
        if (warnings == null || warning == null) {
          throw RuntimeDirNotPrivate(
            current.path,
            'unsafe Windows directory permissions',
            aclWarning: warning,
            refusal: RuntimeDirectoryRefusal.unsafeAncestor,
          );
        }
        warnings.add(warning);
      }
      final parent = current.parent;
      if (parent.path == current.path) return;
      verifiedChild = current.path;
      current = parent;
    }
  } on RuntimeDirNotPrivate {
    rethrow;
  } on ManagedFsFailure catch (error) {
    final denied =
        error.unsafeReason == ManagedFsUnsafeReason.windowsPathAccessDenied;
    throw RuntimeDirNotPrivate(
      current.path,
      denied
          ? 'Windows denied directory access'
          : 'Windows directory verification failed',
      retryable: true,
      refusal: denied
          ? RuntimeDirectoryRefusal.accessDenied
          : RuntimeDirectoryRefusal.cannotVerify,
    );
  } catch (_) {
    throw RuntimeDirNotPrivate(
      current.path,
      'Windows directory verification failed',
      refusal: RuntimeDirectoryRefusal.cannotVerify,
    );
  }
  throw RuntimeDirNotPrivate(
    path,
    'Windows directory ancestry is too deep',
    refusal: RuntimeDirectoryRefusal.cannotVerify,
  );
}

/// Resolve aliases once and use only the verified canonical path thereafter.
/// Validate the nearest existing ancestor BEFORE creating missing parents;
/// recursive Directory.create would follow mutable ancestors before admission.
String _prepareWindowsRuntimeBase(
  String supplied, {
  bool private = false,
  bool requireUnredirected = false,
  void Function(WindowsRuntimeAccessReview)? onReviewAccepted,
}) {
  try {
    // The embedded Windows endpoint carries the directory in a query
    // parameter. Its parser treats '&' as a separator and does not unescape.
    if (supplied.trim().isEmpty ||
        supplied.contains('\x00') ||
        supplied.contains('&')) {
      throw RuntimeDirNotPrivate(
        supplied,
        'invalid Windows runtime base',
        refusal: RuntimeDirectoryRefusal.invalidPath,
      );
    }
    final absolute = p.normalize(p.absolute(supplied));
    if (!RegExp(r'^[A-Za-z]:[\\/]').hasMatch(absolute) ||
        FileSystemEntity.typeSync(absolute, followLinks: false) ==
            FileSystemEntityType.link) {
      throw RuntimeDirNotPrivate(
        supplied,
        'unsupported Windows runtime base',
        refusal: RuntimeDirectoryRefusal.invalidPath,
      );
    }
    var existing = Directory(absolute);
    final missing = <String>[];
    while (!existing.existsSync()) {
      if (missing.length >= 256 || existing.parent.path == existing.path) {
        throw RuntimeDirNotPrivate(
          supplied,
          'no stable Windows runtime parent',
          refusal: RuntimeDirectoryRefusal.invalidPath,
        );
      }
      missing.add(p.basename(existing.path));
      existing = existing.parent;
    }
    var canonical = existing.resolveSymbolicLinksSync();
    if ((private ||
            requireUnredirected ||
            _underReviewedWindowsRuntimeRoot(absolute)) &&
        !windows.managedWindowsFinalPathMatches(existing.path, canonical)) {
      throw RuntimeDirNotPrivate(
        supplied,
        'redirected Windows runtime base',
        refusal: RuntimeDirectoryRefusal.invalidPath,
      );
    }
    final warnings = onReviewAccepted == null
        ? null
        : <ManagedStorageAclWarning>[];
    _assertWindowsRuntimePath(
      canonical,
      private: private && missing.isEmpty,
      warnings: warnings,
    );
    WindowsRuntimeAccessReview? review;
    if (warnings != null && warnings.isNotEmpty) {
      final target = p.joinAll([canonical, ...missing.reversed]);
      review = WindowsRuntimeAccessReview(target, warnings);
      if (!hasStorageAclApproval(review.approval.fingerprint)) {
        throw RuntimeDirNotPrivate(
          target,
          'Windows runtime ancestry requires consent',
          aclWarning: warnings.first,
          retryable: true,
          refusal: RuntimeDirectoryRefusal.unsafeAncestor,
          accessReview: review,
        );
      }
      _assertWindowsRuntimePath(
        canonical,
        private: private && missing.isEmpty,
        review: review,
      );
      onReviewAccepted!(review);
    }
    for (var index = missing.length - 1; index >= 0; index--) {
      canonical = p.join(canonical, missing[index]);
      // A racing trusted caller may create the same base. It still has to
      // satisfy the full directory policy; it is never claimed as our child.
      windows.createPrivateDirectory(canonical);
      _assertWindowsRuntimePath(
        canonical,
        private: private && index == 0,
        review: review,
      );
    }
    return canonical;
  } on RuntimeDirNotPrivate {
    rethrow;
  } on FileSystemException catch (error) {
    throw _runtimeCreationFailure(supplied, error);
  } catch (_) {
    throw RuntimeDirNotPrivate(
      supplied,
      'Windows runtime base could not be verified',
      refusal: RuntimeDirectoryRefusal.cannotVerify,
    );
  }
}

ManagedDirectoryAccess? _admitPosixRuntimeBase(String base) {
  if (!runtimeDirMustBePrivate()) return null;
  final access = ManagedDirectoryAccess.capture(base);
  if (access.warnings.firstOrNull case final warning?) {
    throw RuntimeDirNotPrivate(
      warning.path,
      'runtime parent may be replaced',
      refusal: RuntimeDirectoryRefusal.unsafeAncestor,
      retryable: true,
      aclWarning: warning.withPolicy(canContinue: false),
    );
  }
  return access;
}

String _preparePosixRuntimeBase(String supplied) {
  final directory = Directory(p.normalize(p.absolute(supplied)));
  var existing = directory;
  while (!existing.existsSync()) {
    final type = FileSystemEntity.typeSync(existing.path, followLinks: false);
    if (type != FileSystemEntityType.notFound ||
        existing.parent.path == existing.path) {
      throw RuntimeDirNotPrivate(
        existing.path,
        'runtime base is not a directory',
        retryable: true,
        refusal: RuntimeDirectoryRefusal.invalidPath,
      );
    }
    existing = existing.parent;
  }
  try {
    final parent = _admitPosixRuntimeBase(existing.path);
    parent?.verify();
    directory.createSync(recursive: true);
    return _admitPosixRuntimeBase(directory.path)?.canonicalPath ??
        directory.resolveSymbolicLinksSync();
  } on ManagedFsFailure catch (error) {
    throw RuntimeDirNotPrivate(
      error.path ?? directory.path,
      error.accessDenied
          ? 'OS denied the directory check'
          : 'directory could not be verified',
      refusal: error.accessDenied
          ? RuntimeDirectoryRefusal.accessDenied
          : RuntimeDirectoryRefusal.cannotVerify,
      retryable: true,
      aclWarning: error.aclWarnings.firstOrNull?.withPolicy(canContinue: false),
    );
  }
}

/// The new directory is verified before any temporary secret is written.
Directory createPrivateStagingDirectory(String base, String prefix) {
  try {
    if (Platform.isWindows) {
      base = _prepareWindowsRuntimeBase(base);
    } else {
      base = _preparePosixRuntimeBase(base);
    }
    for (var attempt = 0; attempt < 8; attempt++) {
      final path = '$base/${_randomName(prefix)}';
      if (!_createExclusiveDir(path)) continue;
      verifyRuntimeDir(path);
      return Directory(path);
    }
  } on FileSystemException catch (error) {
    throw _runtimeCreationFailure(base, error);
  }
  throw _runtimeNamesExhausted(base);
}

Future<void> _removeRuntimeStagingDirectory(Directory directory) async {
  if (runtimeCleanupAllowed(directory.path)) {
    await directory.delete(recursive: true);
  }
}

RuntimeDirNotPrivate _runtimeCreationFailure(
  String base,
  FileSystemException error,
) {
  final denied = fileSystemAccessDenied(error);
  return RuntimeDirNotPrivate(
    base,
    denied
        ? 'the operating system denied directory access'
        : 'could not create or write the runtime directory',
    retryable: true,
    refusal: denied
        ? RuntimeDirectoryRefusal.accessDenied
        : RuntimeDirectoryRefusal.cannotWrite,
  );
}

RuntimeDirNotPrivate _runtimeNamesExhausted(String base) =>
    RuntimeDirNotPrivate(
      base,
      'no free runtime directory name',
      retryable: true,
      refusal: RuntimeDirectoryRefusal.nameExhausted,
    );

String _randomName(String prefix) {
  final random = Random.secure();
  final bytes = List<int>.generate(4, (_) => random.nextInt(256));
  return '$prefix-${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
}

String _randomSecret() {
  final random = Random.secure();
  final bytes = List<int>.generate(32, (_) => random.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

String _hex(List<int> bytes) =>
    bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

/// Plain equality, not a constant-time compare: both sides are node ids, which
/// are public — the certificate carries one in the clear and the document
/// publishes the other.
bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// Name of the file that marks a directory as one xVeil created and may delete.
///
/// The runtime base comes from `XVEIL_RUNTIME_DIR` when set, and teardown
/// removes it RECURSIVELY. Nothing checked that the path was ours, so a wrong
/// launcher entry — or an env var set by anything else in the session — turned
/// lock/wipe into a recursive delete of whatever it pointed at (audit X-12).
const kRuntimeDirMarker = '.xveil-runtime';

/// Why a deniable boot did not reach [NodePhase.connected], in words that
/// survive a shipped build.
///
/// The first Windows report of this failure read, in full:
/// `deniable node did not connect: NodePhase.stopped (null)`. That is not a
/// diagnosis, and it could not have been one: `NodeStatus.stopped` is a const
/// whose `message` is null, so a boot that never left its initial state has
/// nothing to say, and everything that WOULD have said something goes through
/// `devLog`, which a release build compiles out. The only record left of how
/// far the boot got is the runtime directory, and the old code threw it away —
/// the cleanup that stops the node deletes the directory — before anyone could
/// look.
///
/// So the directory listing is folded into the message. What is in there is
/// exactly the fork:
///
///  - only the claim marker: the node bound nothing and this app wrote nothing
///    either — the failure is before, or inside, the node's own start;
///  - `obfs4_psk.b64` but no port sidecars: this app got as far as staging its
///    config and the node still bound nothing;
///  - `ipc.port` / `ipc.token`: the node DID bind, and the app failed to reach
///    a node that was running.
///
/// Names only, never contents. `obfs4_psk.b64` is a file whose presence is
/// evidence and whose bytes are the deployment key.
///
/// Pure, so every branch is reachable from a test without a node, a container
/// or a platform.
String describeBootFailure({
  required NodePhase phase,
  required String? message,
  required List<String> runtimeDirEntries,
  bool? hadObfs4Psk,
}) {
  final names = [...runtimeDirEntries]..sort();
  final bound = names.any((n) => n == 'ipc.port' || n == 'admin.port');
  final staged = names.contains('obfs4_psk.b64');

  final String reading;
  if (names.isEmpty) {
    reading =
        'the runtime directory is empty — not even the claim marker, so '
        'this app never finished claiming it';
  } else if (bound) {
    reading =
        'the node DID bind (port sidecars are present) and this app did '
        'not reach it';
  } else if (staged) {
    reading = 'this app staged its config and the node bound nothing';
  } else {
    reading =
        'nothing was written past the claim marker: the node bound '
        'nothing and this app did not get as far as staging its config';
  }

  // `message` is the one part that may legitimately be absent, so it is never
  // interpolated bare — "(null)" is what made the original report useless.
  final said = (message == null || message.isEmpty)
      ? 'the node reported no reason'
      : 'the node said "$message"';

  // Stated rather than inferred from the listing. "No obfs4_psk.b64 in the
  // directory" has two very different causes — the app had no key to write, or
  // it had one and never got that far — and reading the absence the wrong way
  // sends the next investigation at the wrong half of the system. This is known
  // for certain at the moment of failure, so it is said out loud.
  //
  // `_loadBundledObfs4Psk` returns null both for "clean clone, no asset" and
  // for "asset is there and could not be read", which is why a shipped build
  // that quietly has no key looks exactly like a developer build that never
  // had one.
  final key = hadObfs4Psk == null
      ? ''
      : hadObfs4Psk
      ? '; the app did have an obfs4 key'
      : '; the app had NO obfs4 key — without one every bootstrap peer is '
            'refused by the transport before any handshake';

  return '$phase — $said; $reading$key '
      '[runtime dir: ${names.isEmpty ? '<empty>' : names.join(', ')}]';
}

/// A boot failure that means the PROCESS ran out of descriptors, in words a
/// user can act on, or null when the failure is something else.
///
/// Measured, not theorised: one embedded identity costs about 76-99 descriptors
/// and 24 threads. Booting three identities under a 256 ceiling failed on the
/// third with `Too many open files (os error 24)` — sometimes from the
/// transport's connect, sometimes from creating its runtime — and passed
/// unchanged at 512, 1024 and 4096. Two identities online was therefore the
/// device's whole capacity, and nothing in the message said so.
///
/// This is deliberately a recogniser over the failure the transport already
/// reports rather than a pre-emptive guess from a descriptor count: the count
/// that matters is the one at the moment of the refusal, and the refusal is
/// authoritative.
String? describeDescriptorExhaustion(Object failure) {
  final text = failure.toString();
  final exhausted =
      text.contains('Too many open files') ||
      text.contains('os error 24') ||
      text.contains('EMFILE');
  if (!exhausted) return null;
  return 'the system refused another file or socket (its descriptor limit is '
      'reached). Each identity online needs about 80 of them, so this device '
      'cannot hold more identities online at once. Take one identity offline '
      'and try again; if it keeps happening with only one identity, restart '
      'the app — descriptors from an earlier session may still be held.';
}

/// The names in [runtimeDir], for [describeBootFailure].
///
/// Never throws: this runs on the failure path, and a diagnosis that can itself
/// fail is how the original error came to say nothing at all.
List<String> _runtimeDirEntries(String runtimeDir) {
  try {
    return Directory(runtimeDir)
        .listSync(followLinks: false)
        .map((e) => e.path.split(Platform.pathSeparator).last)
        .toList();
  } catch (e) {
    return ['<unreadable: $e>'];
  }
}

/// Claim a runtime directory we CREATED, and return its path.
///
/// ## Why this returns a child rather than marking [base]
///
/// The first version of this wrote the marker straight into whatever
/// `XVEIL_RUNTIME_DIR` named, creating it if absent. That made the marker prove
/// the wrong thing: not "we created this directory" but "we were once pointed
/// at it". Aim the variable at a directory that already holds data and the very
/// next teardown recursively removed it — with the marker we had just written
/// ourselves as the evidence it was ours (audit XV-09).
///
/// So the operator's path is treated as a BASE we may create things under, not
/// as a directory we may own. We make a fresh, uniquely-named child inside it
/// with `create-new` semantics and own only that. Deleting it can never take
/// anything that was in the base beforehand, because the child did not exist
/// beforehand.
///
/// The operator's choice of base is still honoured. Refusing a non-empty or
/// pre-existing path — the audit's suggestion — would break headless and bot
/// deployments and profiles, which legitimately run on an operator-chosen
/// directory; that is the same reason the "overrides only in debug" half of
/// X-12 was declined.
///
/// [uniqueSuffix] exists for tests. Production passes the pid, which is the
/// same disambiguator the default base already uses.
Future<String> claimRuntimeDirUnder(
  String base, {
  required String uniqueSuffix,
  String? windowsFallbackBase,
  String? Function()? windowsPrivateFallbackBase,
  bool windowsRequireUnredirectedBase = false,
  bool windowsOfferAccessReview = false,
  void Function(int candidate, RuntimeDirNotPrivate? failure)?
  onWindowsRuntimeAttempt,
}) async {
  // The BASE may legitimately already exist (it is usually the system temp dir
  // or the app-support dir). It must not be a symlink: `Directory.create`
  // follows one, and a link planted here would relocate everything below.
  if (Platform.isWindows) {
    final attempts = <WindowsRuntimeAttempt>[];
    for (var candidate = 0; candidate < 3; candidate++) {
      String? path;
      late RuntimeDirNotPrivate failure;
      try {
        path = switch (candidate) {
          0 => base,
          1 => windowsFallbackBase,
          _ => windowsPrivateFallbackBase?.call(),
        };
        if (path == null) continue;
        WindowsRuntimeAccessReview? review;
        final verified = _prepareWindowsRuntimeBase(
          path,
          private: candidate == 2,
          requireUnredirected: candidate == 0 && windowsRequireUnredirectedBase,
          onReviewAccepted: windowsOfferAccessReview
              ? (value) => review = value
              : null,
        );
        final child = await _claimRuntimeChild(
          verified,
          uniqueSuffix,
          review: review,
        );
        onWindowsRuntimeAttempt?.call(candidate, null);
        return child;
      } on RuntimeDirNotPrivate catch (error) {
        failure = error;
      } on ManagedFsFailure {
        failure = RuntimeDirNotPrivate(
          path ?? base,
          'Windows directory creation failed',
          refusal: RuntimeDirectoryRefusal.cannotCreate,
        );
      } on FileSystemException catch (error) {
        failure = _runtimeCreationFailure(path ?? base, error);
      }
      attempts.add((candidate, failure));
      onWindowsRuntimeAttempt?.call(candidate, failure);
    }
    final last = attempts.last.$2;
    throw RuntimeDirNotPrivate(
      last.dir,
      last.reason,
      aclWarning: last.aclWarning,
      retryable: true,
      refusal: last.refusal,
      windowsAttempts: List.unmodifiable(attempts),
      accessReview: attempts
          .map((attempt) => attempt.$2.accessReview)
          .nonNulls
          .firstOrNull,
    );
  }
  try {
    final type = FileSystemEntity.typeSync(base, followLinks: false);
    if (type != FileSystemEntityType.directory &&
        type != FileSystemEntityType.notFound) {
      throw RuntimeDirNotPrivate(
        base,
        'runtime base is not a directory',
        retryable: true,
        refusal: RuntimeDirectoryRefusal.invalidPath,
      );
    }
    return await _claimRuntimeChild(
      _preparePosixRuntimeBase(base),
      uniqueSuffix,
    );
  } on FileSystemException catch (error) {
    throw _runtimeCreationFailure(base, error);
  }
}

Future<String> _claimRuntimeChild(
  String base,
  String uniqueSuffix, {
  WindowsRuntimeAccessReview? review,
}) async {
  // Created exclusively. An existing name can belong to another live or
  // stopped process, so try the next name only when the current one is taken.
  for (var attempt = 0; attempt <= 64; attempt++) {
    final suffix = attempt == 0 ? uniqueSuffix : '$uniqueSuffix-$attempt';
    final child = '$base/xveil-rt-$suffix';
    if (_createExclusiveDir(child, review: review)) {
      if (!Platform.isWindows) verifyRuntimeDir(child);
      if (review != null) {
        final root = windows.inspect(child, protectFromReparseChanges: true);
        _reviewedWindowsRuntimeRoots[_windowsRuntimePathKey(child)] = (
          review,
          root,
        );
        verifyRuntimeDir(child);
      }
      await _writeRuntimeDirMarker(child);
      return child;
    }
    if (FileSystemEntity.typeSync(child, followLinks: false) ==
        FileSystemEntityType.notFound) {
      if (Platform.isWindows) {
        throw RuntimeDirNotPrivate(
          base,
          'runtime directory creation failed',
          refusal: RuntimeDirectoryRefusal.cannotCreate,
        );
      }
      throw FileSystemException('runtime directory creation failed', base);
    }
  }
  throw RuntimeDirNotPrivate(
    base,
    'no free runtime directory name',
    retryable: true,
    refusal: RuntimeDirectoryRefusal.nameExhausted,
  );
}

/// Write the ownership marker into a directory we just created.
///
/// [secret] is written by [RuntimeDirLease] and is what makes the marker
/// evidence rather than decoration: it is unguessable and lives inside an
/// owner-only directory, so a directory that answers with it is the very one
/// this lease created — not one that was moved into its place afterwards.
const _runtimeMarkerPreamble =
    'Created by xVeil. Deleting this file makes xVeil leave the directory '
    'alone on teardown instead of removing it.\n';

/// A previously leased directory bears the complete marker, not merely a
/// file at the marker's name. Used by restricted crash cleanup.
bool isRuntimeLeaseMarker(String text) {
  if (!text.startsWith(_runtimeMarkerPreamble)) return false;
  final lease = text.substring(_runtimeMarkerPreamble.length);
  return lease.length == 71 &&
      RegExp(r'^lease [0-9a-f]{64}\n$').hasMatch(lease);
}

Future<void> _writeRuntimeDirMarker(String dir, {String? secret}) async {
  await File('$dir/$kRuntimeDirMarker').writeAsString(
    '$_runtimeMarkerPreamble'
    '${secret == null ? '' : 'lease $secret\n'}',
  );
}

/// Mark an ALREADY-CREATED directory as ours.
///
/// Only for callers that made the directory themselves (the headless runtime
/// builds its own layout). It deliberately does NOT create the directory: a
/// marker written into a directory we did not create is the XV-09 hole.
Future<void> markRuntimeDirOwned(String dir) async {
  if (!Directory(dir).existsSync()) {
    throw RuntimeDirNotPrivate(
      dir,
      'refusing to claim a directory we did not create',
    );
  }
  if (FileSystemEntity.typeSync(dir, followLinks: false) ==
      FileSystemEntityType.link) {
    throw RuntimeDirNotPrivate(dir, 'path is a symlink');
  }
  await _writeRuntimeDirMarker(dir);
}

/// Whether [dir] carries our marker — i.e. may be removed recursively.
///
/// A missing directory answers false: there is nothing to delete, and saying
/// "yes" would make the caller's guard look like it passed.
bool runtimeDirIsOurs(String dir) =>
    File('$dir/$kRuntimeDirMarker').existsSync();

/// Remove a runtime base after its individual leases have released their
/// children. The base marker grants no ownership of any remaining child.
Future<void> removeOwnedRuntimeBaseIfEmpty(String path) async {
  if (!runtimeCleanupAllowed(path)) return;
  final base = Directory(path);
  try {
    if (await FileSystemEntity.type(path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return;
    }
    final entries = await base.list(followLinks: false).take(2).toList();
    if (entries.length != 1) return;
    final marker = entries.single;
    if (marker is! File || p.basename(marker.path) != kRuntimeDirMarker) {
      return;
    }
    await marker.delete();
    // A boot may have started since the listing. A nonrecursive delete
    // protects its new child even if it appeared after the check.
    await base.delete();
  } on FileSystemException {
    // Best effort when the path disappeared or is still in use.
  }
}

/// Ownership of ONE runtime directory this process created, and the only thing
/// that may remove it.
///
/// The runtime dir arrives from configuration — `runtime_dir` in the headless
/// config, `XVEIL_RUNTIME_DIR` in the app. It used to be taken as a finished
/// directory: `chmod 700` was applied to it and teardown ran
/// `delete(recursive: true)` on it with nothing checked. Name `/`, a home
/// directory, or a shared `/run` in that field — a typo, a copied unit file, a
/// variable set by something else in the session — and a daemon, typically
/// running as root, re-permissioned it on the way up and erased its contents on
/// the way down (audit C-02).
///
/// So the configured path is a BASE we may create under, never a directory we
/// may own:
///
///   * a fresh, randomly named child is created with `mkdir(2)` and mode 0700 —
///     exclusive, so an existing name is a refusal rather than an adoption, and
///     the directory is never briefly world-readable at the process umask;
///   * a secret is written into the marker inside it. The directory is
///     owner-only, so nobody else can read the secret to forge it elsewhere;
///   * the device+inode and owner are remembered at creation.
///
/// [release] deletes only after all of that still matches. Anything it cannot
/// confirm — the marker gone or changed, a different inode behind the same
/// name, an owner that is not us, a path that is no longer a directory — leaves
/// the directory alone. A few leftover sockets are a rounding error next to
/// erasing the wrong tree.
class RuntimeDirLease {
  RuntimeDirLease._({
    required this.path,
    required this.base,
    required this._secret,
    required this._identity,
  });

  /// The directory this lease created and owns.
  final String path;

  /// What it was created under. Never removed by this lease.
  final String base;

  final String _secret;
  final PosixFileFacts? _identity;
  bool _released = false;
  Timer? _heartbeat;

  /// Heartbeat retained for compatibility with existing lease tooling.
  /// The current sweeper requires confirmed process exit, not calendar age.
  static const Duration heartbeatEvery = Duration(minutes: 15);

  /// Bases nothing may be leased directly on top of.
  ///
  /// The lease only ever removes its own child, so these are belt-and-braces —
  /// but `/` or `$HOME` in a runtime-dir field is a configuration mistake worth
  /// naming at the moment it is made rather than a location worth using.
  static bool _forbiddenBase(String base) {
    final home =
        Platform.environment['HOME'] ?? Platform.environment['USERPROFILE'];
    final normalized =
        base.length > 1 && (base.endsWith('/') || base.endsWith(r'\'))
        ? base.substring(0, base.length - 1)
        : base;
    if (normalized.isEmpty || normalized == '/' || normalized == r'\') {
      return true;
    }
    if (RegExp(r'^[A-Za-z]:$').hasMatch(normalized)) return true;
    if (home != null && home.isNotEmpty && normalized == home) return true;
    return false;
  }

  /// Take a fresh directory under [base].
  ///
  /// [prefix] only shapes the name; the disambiguator is random, so two
  /// processes — or two identities in one process — never race for the same
  /// one, and a crashed run's leftovers are never adopted.
  static Future<RuntimeDirLease> acquire(
    String base, {
    String prefix = 'rt',
  }) async {
    if (base.trim().isEmpty) {
      throw RuntimeDirNotPrivate(base, 'no runtime directory base was given');
    }
    if (_forbiddenBase(base)) {
      throw RuntimeDirNotPrivate(
        base,
        'a filesystem root or home directory is not a runtime base',
      );
    }
    // The BASE may legitimately already exist (a system temp dir, an app
    // support dir, an operator's /run/xveil). It must not be a symlink:
    // `Directory.create` follows one, and a link planted here would relocate
    // everything below — including what teardown then removes.
    if (FileSystemEntity.typeSync(base, followLinks: false) ==
        FileSystemEntityType.link) {
      throw RuntimeDirNotPrivate(base, 'runtime base is a symlink');
    }
    try {
      if (Platform.isWindows) {
        base = _prepareWindowsRuntimeBase(base);
        if (_forbiddenBase(base)) {
          throw RuntimeDirNotPrivate(
            base,
            'canonical runtime base is a root or home',
          );
        }
      } else {
        base = _preparePosixRuntimeBase(base);
      }

      for (var attempt = 0; attempt < 8; attempt++) {
        final path = '$base/${_randomName(prefix)}';
        if (!_createExclusiveDir(path)) continue;
        verifyRuntimeDir(path);
        final secret = _randomSecret();
        await _writeRuntimeDirMarker(path, secret: secret);
        return RuntimeDirLease._(
          path: path,
          base: base,
          secret: secret,
          identity: posixLstat(path),
        );
      }
    } on FileSystemException catch (error) {
      throw _runtimeCreationFailure(base, error);
    }
    throw _runtimeNamesExhausted(base);
  }

  /// Why this lease may NOT delete its directory, or null when it may.
  ///
  /// Fail-closed by construction: every branch that cannot establish something
  /// returns a reason. Exposed so the refusal is testable without arranging a
  /// deletion.
  String? refusalToRelease() {
    if (_released) return 'already released';
    if (path == base) return 'the lease path is the base itself';
    if (!path.startsWith('$base/') && !path.startsWith('$base\\')) {
      return 'the lease path is no longer under its base';
    }
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.notFound) {
      return 'the directory is already gone';
    }
    if (type != FileSystemEntityType.directory) {
      return 'the path is no longer a directory ($type)';
    }
    if (!runtimeCleanupAllowed(path)) {
      return 'the runtime directory has shared ancestry';
    }
    final identity = _identity;
    if (identity != null) {
      // POSIX: the name may have been re-pointed at something else entirely
      // while we held it. Identity is the (device, inode) pair, not the path.
      final now = posixLstat(path);
      if (now == null) return 'the directory could not be re-read';
      if (!now.isDirectory) return 'the path is no longer a directory';
      if (!now.sameObjectAs(identity)) {
        return 'a different directory now answers to this path';
      }
      if (now.uid != identity.uid) return 'the directory changed owner';
      final euid = posixEuid();
      if (euid != null && now.uid != euid) {
        return 'the directory is not owned by this process';
      }
    }
    final marker = File('$path/$kRuntimeDirMarker');
    if (FileSystemEntity.typeSync(marker.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return 'the ownership marker is missing';
    }
    final String contents;
    try {
      contents = marker.readAsStringSync();
    } on FileSystemException catch (error) {
      return 'the ownership marker could not be read ($error)';
    }
    if (!contents.contains('lease $_secret')) {
      return 'the ownership marker is not the one this lease wrote';
    }
    return null;
  }

  /// Remove the directory this lease created — and nothing else.
  ///
  /// Idempotent, and silent about a directory that has already gone. Returns
  /// the reason it declined, so a caller that cares can log it; production
  /// callers treat teardown as best-effort.
  /// Refresh the marker's mtime now, and keep doing it until release.
  ///
  /// Separate from [acquire] so a caller that only wants the directory (a
  /// test, a one-shot tool) does not leave a timer behind, and so the touch
  /// itself is drivable without waiting a quarter of an hour.
  void startHeartbeat() {
    _heartbeat?.cancel();
    touchLease();
    _heartbeat = Timer.periodic(heartbeatEvery, (_) => touchLease());
  }

  /// One best-effort heartbeat for existing tooling. File timestamps do not
  /// constitute process-exit evidence in the current sweeper.
  @visibleForTesting
  void touchLease() {
    if (_released) return;
    try {
      File('$path/$kRuntimeDirMarker').setLastModifiedSync(DateTime.now());
    } catch (_) {}
  }

  Future<String?> release() async {
    _heartbeat?.cancel();
    _heartbeat = null;
    final refusal = refusalToRelease();
    if (refusal != null) {
      _released = true;
      if (refusal != 'the directory is already gone' &&
          refusal != 'already released') {
        devLog(
          () =>
              'xVeil[deniable]: NOT removing $path — $refusal. Leaving it is '
              'the safe answer; deleting the wrong tree is not.',
        );
      }
      return refusal;
    }
    _released = true;
    try {
      await Directory(path).delete(recursive: true);
      return null;
    } on FileSystemException catch (error) {
      devLog(() => 'xVeil[deniable]: could not remove $path ($error)');
      return '$error';
    }
  }
}

/// Check ownership and the actual ACL before putting node control files in
/// the directory. A POSIX mode alone cannot describe Darwin ACLs.
void verifyRuntimeDir(String dir) {
  if (Platform.isWindows) {
    _assertWindowsRuntimePath(dir, private: true);
    return;
  }
  if (!runtimeDirMustBePrivate()) return;
  try {
    final witness = const ManagedFsPlatform().inspectAcl(dir);
    if (witness.directory && witness.ownedByCurrentUser && witness.ownerOnly) {
      return;
    }
    throw RuntimeDirNotPrivate(
      dir,
      'runtime directory permissions are not private',
      retryable: true,
      refusal: RuntimeDirectoryRefusal.insufficientPrivacy,
      aclWarning: witness.aclWarning,
    );
  } on ManagedFsFailure catch (error) {
    final warning = error.aclWarnings.firstOrNull;
    throw RuntimeDirNotPrivate(
      error.path ?? dir,
      error.accessDenied
          ? 'operating system denied permission to inspect the runtime directory'
          : 'could not verify a private runtime directory',
      retryable: true,
      refusal: error.accessDenied
          ? RuntimeDirectoryRefusal.accessDenied
          : warning == null
          ? RuntimeDirectoryRefusal.cannotVerify
          : RuntimeDirectoryRefusal.insufficientPrivacy,
      aclWarning: warning,
    );
  }
}

/// Apply owner-only mode to a directory the caller created, then verify its
/// mode and ACL. The optional [chmod] callback covers filesystem failures in
/// tests.
Future<void> restrictRuntimeDir(
  String dir, {
  Future<String?> Function(String dir)? chmod,
}) async {
  if (Platform.isWindows) {
    // Refuse an already unsafe directory; do not tighten it after secrets or
    // other users' handles may already exist there.
    _assertWindowsRuntimePath(dir, private: true);
    return;
  }
  String? notApplied;
  try {
    notApplied = await (chmod ?? _chmod700)(dir);
  } catch (e) {
    notApplied = 'chmod could not be run: $e';
  }

  // The mode read back is what decides, never the call's own account of
  // itself. That catches the filesystem which accepts chmod and ignores it —
  // and, in the other direction, it means a host with no `chmod(2)` binding is
  // not failed for that alone: if `mkdir(2)` or the umask already left the
  // directory owner-only, the guarantee holds and the boot goes on.
  String? failure;
  try {
    final mode = Directory(dir).statSync().mode;
    if (mode & 0x3F != 0) {
      final octal = (mode & 0x1FF).toRadixString(8);
      failure = notApplied == null
          ? 'mode is $octal after chmod, not 700'
          : 'mode is $octal and the mode could not be applied ($notApplied)';
    }
  } catch (e) {
    failure = 'could not stat the directory back: $e';
  }

  if (failure == null) {
    verifyRuntimeDir(dir);
    return;
  }
  if (runtimeDirMustBePrivate()) {
    throw RuntimeDirNotPrivate(dir, failure);
  }
  devLog(
    () =>
        'xVeil[deniable]: $dir is not owner-only ($failure) — the OS sandbox '
        'is the boundary on this platform, continuing',
  );
}

/// Register every application-supplied seed on the already-running node.
///
/// The app's deniable boot composes its config with `bootstrapPeers: const []`
/// on purpose — injecting them made `veil_node_apply_config` fail with ENOENT on
/// Android (a per-peer persist path that does not exist in the ephemeral runtime
/// dir). So the bundled seeds and the operator's own entry points are in NO
/// config the node ever reads: veil's compiled-in list is what a keeper's reload
/// splices in, and anything outside that list — a `XVEIL_BOOTSTRAP_PEERS` host,
/// a seed bundled ahead of a submodule bump — would otherwise never be dialled
/// at all. Redeeming each descriptor over IPC is how they reach the running
/// node; already-known builtin seeds are harmless refreshes and one bad seed
/// never blocks the rest.
///
/// Not a workaround for a reload that drops connectors — it does not. The
/// reload apply-config performs re-runs veil's bootstrap task and opens
/// connectors for every `[[bootstrap_peers]]` entry the applied config carries
/// (pinned by `the_applied_config_is_what_puts_a_deferred_node_on_the_network`
/// in veil-node-runtime). This exists because the applied config carries none.
Future<int> registerRuntimeBootstrapPeers(
  List<BootstrapPeerCfg> peers,
  Future<void> Function(String uri) join,
) async {
  var registered = 0;
  for (final peer in peers) {
    final uri =
        '${BootstrapInvite.scheme}pk=${peer.publicKey}'
        '&${BootstrapInvite.transportQueryField(peer.transport)}'
        '&a=${peer.algo}'
        '&nc=${peer.nonce}';
    try {
      await join(uri);
      registered++;
    } catch (e) {
      devLog(
        () =>
            'xVeil[bootstrap]: runtime seed registration failed '
            'transport=${peer.transport.split(':').first} '
            'error=${e.runtimeType}',
      );
    }
  }
  return registered;
}

/// Mine a node identity in a worker isolate. Re-opens the veil dylib INSIDE the
/// isolate (the parent's load is not guaranteed visible across isolates): from
/// `VEIL_FFI_DYLIB` when set (desktop/tests), else [processLibFor] — which on
/// Android `dlopen`s `libveilclient_ffi.so` by name (its symbols are LOCAL to
/// that handle, NOT in the global `DynamicLibrary.process()` table, so a
/// process() lookup of `veil_config_init` fails with "undefined symbol").
/// Top-level so it is a valid `Isolate.run` entry point.
///
/// THROUGH [openEnvLib] (audit X-17). These two isolates read the variable and
/// called `DynamicLibrary.open` on it themselves, testing only that the file
/// existed — the single exception to the rule `native_libs.dart` declares and
/// explains at length, that an operator's override must be ABSOLUTE. A
/// relative one resolves against whatever directory the app was launched from,
/// and `dlopen` runs the library's constructors on the spot. Being in an
/// isolate made it quieter, not safer.
String _mineConfigInIsolate() {
  final lib = openEnvLib('VEIL_FFI_DYLIB') ?? processLibFor('veilclient_ffi');
  return EmbeddedNode.mineConfig(0, lib: lib);
}

/// Same isolate-entry contract as [_mineConfigInIsolate], but the identity is
/// DERIVED from the onboarding master phrase (only the anti-sybil nonce is
/// mined). Construct the worker here so the closure captures only the phrase.
Future<String> _configFromPhraseInWorker(String phrase) => Isolate.run(() {
  final lib = openEnvLib('VEIL_FFI_DYLIB') ?? processLibFor('veilclient_ffi');
  return EmbeddedNode.configFromPhrase(phrase, lib: lib);
});

Future<void> _provisionUsingPublicationTime({
  required Uint8List? credential,
  required String secret,
  required String staging,
  required String instanceLabel,
  required String nodeConfig,
  required String configuration,
}) => Isolate.run(() {
  final lib = openEnvLib('VEIL_FFI_DYLIB') ?? processLibFor('veilclient_ffi');
  EmbeddedNode.provisionIdentityAtPublicationTime(
    credential: credential,
    secret: secret,
    veilDir: staging,
    instanceLabel: instanceLabel,
    nodeConfigToml: nodeConfig,
    configuration: configuration,
    lib: lib,
  );
});

Future<void> _renewUsingPublicationTime({
  required String secret,
  required String staging,
  required String configuration,
  Uint8List? credential,
}) => Isolate.run(() {
  EmbeddedNode.reissueOwnDelegation(
    secret: secret,
    veilDir: staging,
    credential: credential,
    publicationTimeConfig: configuration,
  );
});

Future<bool> _mutateDeviceUsingPublicationTime({
  required String secret,
  required Uint8List? credential,
  required String staging,
  required Uint8List device,
  required String configuration,
  required bool revoke,
}) => Isolate.run(() {
  final lib = openEnvLib('VEIL_FFI_DYLIB') ?? processLibFor('veilclient_ffi');
  if (revoke) {
    return EmbeddedNode.revokeIdentityDevice(
      secret: secret,
      credential: credential,
      veilDir: staging,
      deviceId: device,
      publicationTimeConfig: configuration,
      lib: lib,
    );
  }
  EmbeddedNode.delegateDevice(
    secret: secret,
    credential: credential,
    veilDir: staging,
    devicePubkey: device,
    publicationTimeConfig: configuration,
    lib: lib,
  );
  return true;
});

Future<void> _adoptUsingPublicationTime({
  required String? identityToml,
  required Uint8List? masterKey,
  required bool allowAppend,
  required String staging,
  required Uint8List document,
  required String configuration,
  DynamicLibrary? lib,
}) async {
  if (lib != null) {
    EmbeddedNode.adoptIdentityDocumentAtPublicationTime(
      identityToml: identityToml,
      masterKey: masterKey,
      allowAppend: allowAppend,
      veilDir: staging,
      document: document,
      configuration: configuration,
      lib: lib,
    );
    return;
  }
  await _adoptOnWorker(
    identityToml,
    masterKey,
    allowAppend,
    staging,
    document,
    configuration,
  );
}

Future<void> _adoptOnWorker(
  String? identityToml,
  Uint8List? masterKey,
  bool allowAppend,
  String staging,
  Uint8List document,
  String configuration,
) => Isolate.run(() {
  final lib = openEnvLib('VEIL_FFI_DYLIB') ?? processLibFor('veilclient_ffi');
  try {
    EmbeddedNode.adoptIdentityDocumentAtPublicationTime(
      identityToml: identityToml,
      masterKey: masterKey,
      allowAppend: allowAppend,
      veilDir: staging,
      document: document,
      configuration: configuration,
      lib: lib,
    );
  } finally {
    if (masterKey != null) wipeSecretBytes(masterKey);
  }
});

/// The composed real veil stack the app runs: a started node ([controller]), a
/// connected overlay [transport], this device's shareable [myInvite], and
/// contact redemption ([addContact]).
///
/// Two ways to build it:
/// - [startDeniable] (production): the node identity lives INSIDE the unlocked
///   deniable container; the node boots deferred and gets its config applied in
///   memory, so nothing identity-bearing is written to a `config.toml`. Invite
///   creation + join run over the node's own IPC.
/// - [start] (config-file dev path): boots from a pre-existing `config.toml`
///   and shells out to `veil-cli` for invite/join. Not deprecated — it is what
///   `scripts/run-real-instance.sh`, `run-deniable-instance.sh` and
///   `dev-real-pair.sh` still use, and `doc/REAL-MODE.md` documents.
/// The metrics endpoint's own define, and the soak hook's.
///
/// Read here rather than at the call site so the two defaults sit next to each
/// other and cannot drift apart again.
const bool kXVeilDebugMetricsDefine = bool.fromEnvironment(
  'XVEIL_DEBUG_METRICS',
);
const bool kXVeilDebugHookDefine = bool.fromEnvironment('XVEIL_DEBUG_HOOK');

/// Whether to open the loopback metrics endpoint (audit report10 X-10).
///
/// One define used to control two things with OPPOSITE defaults. The soak hook
/// reads `XVEIL_DEBUG_HOOK` plainly — default FALSE, deliberately, because a
/// full control plane should not be on for everyone who builds in debug. The
/// metrics endpoint read the SAME name with `defaultValue: true`. So an
/// ordinary debug build, with no defines at all, got no hook and an
/// unauthenticated Prometheus endpoint on 39997/39998 that any local process
/// could read activity counters from.
///
/// Now they share a default: off unless asked for. The hook's define still
/// turns metrics on, so a stand recipe that passes only `XVEIL_DEBUG_HOOK=true`
/// keeps working — the leak was the DEFAULT, not the coupling, and silently
/// taking metrics away from the stands that rely on them would trade one
/// surprise for another.
bool debugMetricsWanted({
  required bool debugBuild,
  required bool metricsDefine,
  required bool hookDefine,
}) => debugBuild && (metricsDefine || hookDefine);

/// A link ceremony offered a document this device would not take in.
class SovereignDocumentRefused implements Exception {
  const SovereignDocumentRefused();

  @override
  String toString() =>
      'SovereignDocumentRefused: the identity document was not adopted — it '
      'does not name this device, or is not this family\'s document';
}

/// Take in a ceremony partner's identity document, or end the ceremony.
///
/// Returns whether the ceremony changed the stored material. The running
/// node's acknowledgement is a separate step.
///
/// Throws [SovereignDocumentRefused] when the document was NOT taken in. That
/// case used to be indistinguishable from "nothing changed" — the same `false`
/// — and all three ceremony paths carried on regardless, so a device could
/// finish linking to a family whose document it does not hold: publishing a
/// registry naming itself alone, sealing for nobody. The usual reason for a
/// refusal is that the document does not name this device's key, or is not
/// this family's document at all, which is exactly what a substituted ceremony
/// produces.
///
/// [merge] and [adoptNamed] are the same injection seams
/// [RealVeilStack.adoptSovereignDocument] takes, so this rule is testable
/// without a dylib.
Future<bool> adoptCeremonyDocument(
  Storage storage, {
  required Uint8List document,
  required String stagingBase,
  String? publicationTimeConfig,
  Future<void> Function(
    String identityToml,
    String veilDir,
    Uint8List document,
  )?
  merge,
  Future<void> Function(
    String identityToml,
    String veilDir,
    Uint8List document,
  )?
  adoptNamed,
}) async {
  final outcome = await RealVeilStack.adoptSovereignDocument(
    storage,
    document: document,
    stagingBase: stagingBase,
    publicationTimeConfig: publicationTimeConfig,
    merge: merge,
    adoptNamed: adoptNamed,
  );
  if (outcome == SovereignDocumentAdoption.refused) {
    throw const SovereignDocumentRefused();
  }
  return outcome == SovereignDocumentAdoption.adopted;
}

/// What came of an attempt to take in another device's identity document.
///
/// This used to be a bare `bool`, and of its eight false paths exactly one was
/// benign — "we already hold this document", which ends the exchange instead of
/// trading identical documents forever. The other seven are refusals, and one
/// of them is the security-relevant case: the native adopt threw because the
/// document does not name this device's key, or is not this family's document
/// at all. A link ceremony read all eight the same way and carried on, so a
/// device could finish linking to a family whose document it does not hold —
/// publishing a registry naming itself alone, and sealing for nobody.
enum SovereignDocumentAdoption {
  /// Merged, and the material written.
  adopted,

  /// The merged material already exists in storage.
  alreadyHeld,

  /// No document was offered.
  nothingOffered,

  /// The document was NOT taken in: it does not name this device, this device
  /// has no material to merge under, or the merge left it incomplete. A
  /// ceremony must stop here rather than treat it as "no change needed".
  refused,
}

class RealVeilStack {
  static const _defaultIdentityRefreshTimeout = Duration(seconds: 8);

  RealVeilStack._({
    required this.controller,
    required this.transport,
    required this.myInvite,
    String? veilCliPath,
    String? configPath,
    this._runtimeLease,
    this.listenPort = 0,
    this.lanListen = false,
    this.embeddedYggdrasil,
    this.yggdrasilListener,
    this.yggdrasilContactInvite,
    this.listenScheme = 'tcp',
    this.allowsDirectPublicationTime = false,
    this.publicationRoutes = '',
    this.ratchetState,
    this.peerAuthorization,
    this._mlkemEpochCheckpoint,
    this._publicationTimeCheckpoint,
    this.embeddedNode,
    this.identityDir,
    Uint8List? deviceSigningPublicKey,
    Duration identityRefreshTimeout = _defaultIdentityRefreshTimeout,
    List<BootstrapPeerCfg> registeredSeeds = const [],
    Future<void> Function(String uri)? joinEndpoint,
  }) : _cli = veilCliPath,
       _config = configPath,
       // ignore: prefer_initializing_formals
       _identityRefreshTimeout = identityRefreshTimeout,
       // An initializing formal is what the analyzer asks for and what Dart
       // forbids here: these are NAMED parameters, and a named parameter
       // cannot begin with an underscore, so `this._registeredSeeds` does not
       // compile. The fields stay private because nothing outside this class
       // has business with them.
       // ignore: prefer_initializing_formals
       _registeredSeeds = registeredSeeds,
       // ignore: prefer_initializing_formals
       _deviceSigningPublicKey = deviceSigningPublicKey,
       // ignore: prefer_initializing_formals
       _joinEndpoint = joinEndpoint;

  /// Assemble a stack over parts that already exist.
  ///
  /// For testing stack operations and runtime directory ownership with fakes.
  ///
  /// Production code builds its stacks through [startDeniable] or [start];
  /// nothing else should call this.
  static RealVeilStack overParts({
    required NodeController controller,
    required VeilTransport transport,
    required BootstrapInvite myInvite,
    RuntimeDirLease? runtimeLease,
    EmbeddedNode? embeddedNode,
    List<BootstrapPeerCfg> registeredSeeds = const [],
    Future<void> Function(String uri)? joinEndpoint,
    Duration identityRefreshTimeout = _defaultIdentityRefreshTimeout,
  }) => RealVeilStack._(
    registeredSeeds: registeredSeeds,
    joinEndpoint: joinEndpoint,
    controller: controller,
    transport: transport,
    myInvite: myInvite,
    runtimeLease: runtimeLease,
    embeddedNode: embeddedNode,
    identityDir: embeddedNode == null ? null : runtimeLease?.path,
    identityRefreshTimeout: identityRefreshTimeout,
  );

  final NodeController controller;
  final VeilTransport transport;
  final bool allowsDirectPublicationTime;
  final String publicationRoutes;

  /// The seed set this boot registered, kept for [redialSeeds]. Empty on
  /// paths that never dialed (fakes, config-driven boots).
  final List<BootstrapPeerCfg> _registeredSeeds;

  /// Only a pinned boot peer can establish the return of regular service.
  late final List<(String, BootstrapPeerCfg)> _regularRelays = [
    for (final seed in _registeredSeeds)
      if (_seedId(seed) case final id?) (id, seed),
  ];

  static String? _seedId(BootstrapPeerCfg seed) {
    try {
      final key = base64.decode(seed.publicKey);
      if (key.length != 32) return null;
      return BootstrapInvite(publicKey: key, nonce: Uint8List(0)).nodeId.hex;
    } on FormatException {
      return null;
    }
  }

  final _temporaryIds = <String>{};

  Future<BootstrapPeerCfg?> onlineRegularRelay() async {
    for (final peer in await transport.peers()) {
      if (!peer.isActive || peer.relayCapable != true) continue;
      // Prefer the working address among this identity's configured
      // endpoints. Never import an address from the live peer table.
      final id = peer.nodeId.hex;
      BootstrapPeerCfg? fallback;
      for (final (key, pin) in _regularRelays) {
        if (key != id) continue;
        if (pin.transport == peer.transport) return pin;
        fallback ??= pin;
      }
      if (fallback != null) return fallback;
    }
    return null;
  }

  Future<void> joinVolunteer(BootstrapInvite peer) async {
    final live = transport;
    if (_disposing ||
        live is! VeilFlutterTransport ||
        peer.nodeId == myInvite.nodeId) {
      throw StateError('Volunteer route unavailable');
    }
    _temporaryIds.add(peer.nodeId.hex);
    await live.joinP2PEndpoint(peer.toUri());
  }

  final Future<void> Function(String uri)? _joinEndpoint;

  /// Re-dial the boot's seed set over the SAME join primitive the boot used.
  ///
  /// The lifecycle-resume half of the suspended-node defect: an Android node
  /// that lost its overlay sessions in the background comes back DARK — zero
  /// inbound from anyone, senders' "live leg ok" a fiction — and nothing in
  /// the runtime re-dials on its own. Measured live 2026-08-17: only a full
  /// app restart revived it. Joining an already-live session is a cheap
  /// no-op, so calling this on every resume is safe.
  Future<int> redialSeeds() async {
    final join = _joinEndpoint;
    if (join == null || _registeredSeeds.isEmpty) return 0;
    final n = await registerRuntimeBootstrapPeers(_registeredSeeds, join);
    devLog(
      () =>
          'xVeil[bootstrap]: resume redial — '
          '$n/${_registeredSeeds.length} seed(s) joined',
    );
    return n;
  }

  final BootstrapInvite myInvite;

  /// Address established by the live boot, without another storage read.
  Uint8List? get receiveIdentityAddress =>
      identityDir == null ? null : myInvite.nodeId.bytes;

  /// The running node and the directory it reads its identity from — the two
  /// things [refreshSovereignIdentity] needs and nothing else should touch.
  /// Public only because a private name cannot be a named parameter; treat them
  /// as read-only.
  final EmbeddedNode? embeddedNode;
  final String? identityDir;
  final Uint8List? _deviceSigningPublicKey;

  /// Trust is for this physical signing key and this master identity, never
  /// for another device that happens to open the same profile or archive.
  String? get trustedRenewalBinding {
    final key = _deviceSigningPublicKey;
    if (_disposing || identityDir == null || key == null || key.length != 32) {
      return null;
    }
    return '${myInvite.nodeId.hex}:${crypto.sha256.convert(key)}';
  }

  final Duration _identityRefreshTimeout;
  crypto.Digest? _acknowledgedSovereignDigest;
  Future<void>? _identityRefreshes;
  Future<void>? _identityDirectoryInUse;
  bool _identityRefreshOverdue = false;
  bool _disposing = false;

  /// The port this instance's node listener is bound on, and whether that bind
  /// is LAN-wide (`0.0.0.0`, P2P policy allowed it) or loopback-only. The P2P
  /// endpoint service combines [listenPort] with the device's LAN addresses to
  /// mint the direct-dial URIs it shares with consenting contacts; when
  /// [lanListen] is false it shares nothing (nobody could dial us anyway).
  final int listenPort;
  final bool lanListen;
  final EmbeddedYggdrasil? embeddedYggdrasil;
  final YggdrasilListener? yggdrasilListener;
  final BootstrapInvite? yggdrasilContactInvite;

  /// Scheme of the actual peer listener. P2P endpoint exchange must preserve
  /// it: advertising `tcp://` for a QUIC socket silently falls back to the
  /// ordered stream path and reintroduces video head-of-line stalls.
  final String listenScheme;

  /// The node's ratchet-state door, when it has one.
  ///
  /// Null on the subprocess/dev paths (no IPC handle of our own) and on a dylib
  /// built without `node-embedded`. The stored conversations were already
  /// handed back to veil by the time this stack exists — see [startDeniable];
  /// what remains for the messaging layer is the write after every operation.
  ///
  /// Its own `veil_connect` connection, closed by [dispose]. Borrowing the
  /// transport's would mean reaching into `VeilClient`'s private handle and
  /// then racing its close on the send path.
  final RatchetStateHandle? ratchetState;
  final PeerAuthorizationPersistence? peerAuthorization;
  final MlKemEpochCheckpoint? _mlkemEpochCheckpoint;
  final PublicationTimeCheckpoint? _publicationTimeCheckpoint;

  // The config-file dev path uses veil-cli + a config file for invite/join.
  final String? _cli;
  final String? _config;
  // ...the deniable path uses the node's own IPC instead.
  // Ownership of the ephemeral runtime dir (sockets + public PSK) this boot
  // CREATED. Released on dispose so it leaves NO at-rest artifact — and
  // released only after it proves the directory is still the one it made
  // (see [RuntimeDirLease]).
  final RuntimeDirLease? _runtimeLease;

  /// Step 1 of the deniable boot, extracted so the provenance contract is
  /// unit-testable: load the stored node config, or provision + store one on
  /// first run — derived from [identityPhrase] when given, mined at random
  /// otherwise. Records [kIdentityOriginSetting] ('phrase'/'mined') alongside
  /// a FRESH provision only, so the honest "no phrase" state of a space
  /// provisioned before the marker existed is never overwritten.
  static Future<String> ensureNodeConfig(
    Storage storage, {
    String? identityPhrase,
    // The phrase names an identity that already exists elsewhere. The FIRST
    // device of an identity takes the phrase's own keypair as its node key —
    // that is what makes `node_id` recoverable from the words. Every LATER
    // device must mint one of its own: two devices holding the same node key
    // are one node, they cannot link ("self device"), and both would drive the
    // same ratchets. What ties the new key to the identity is the sovereign
    // document, not the key itself.
    bool restoringIdentity = false,
    DynamicLibrary? lib,
  }) => runIdentityMaterialMutation(storage, () async {
    // Reading a missing config is not always a first run. The origin marker
    // is written only after the config, and a sovereign document is produced
    // only after the device key exists. Either surviving record therefore
    // makes a new device key the wrong answer. Preserve the local data and
    // ask for recovery instead.
    final String? existing;
    try {
      existing = await storage.loadNodeConfig();
      if (existing == null) {
        final origin = await storage.getSetting(kIdentityOriginSetting);
        if ((origin != null && origin.isNotEmpty) ||
            await _readMutableSovereignMaterial(storage) != null) {
          throw const IdentityMaterialUnavailable();
        }
        // An interrupted archive restore can leave its credential before
        // its device configuration. It is not an invitation to mine a new
        // key during an ordinary unlock. Only an explicit recovery with
        // a secret may provision a device for that credential.
        if (identityPhrase == null || identityPhrase.isEmpty) {
          if (await _sovereignCredential(storage) != null) {
            throw const IdentityMaterialUnavailable();
          }
        }
      } else if (existing.trim().isEmpty) {
        throw const IdentityMaterialUnavailable();
      }
    } on Object {
      throw const IdentityMaterialUnavailable();
    }
    if (existing != null) return existing;
    final String identityToml;
    final String origin;
    if (identityPhrase != null && identityPhrase.isNotEmpty) {
      devLog(
        () =>
            'xVeil[deniable]: deriving node identity from phrase '
            '(first run)…',
      );
      // Phrase-derived identity (P2): the keypair is deterministic, only the
      // nonce search burns CPU — still off the UI isolate like the mine.
      final phrase = identityPhrase;
      if (restoringIdentity) {
        // BOTH at once, and only ONE of them is required.
        //
        // The device's own key is what makes this a second DEVICE rather than
        // a second copy of the first, so its failure is the boot's failure.
        //
        // The master config is not. It exists to give the invite the
        // identity's key and nonce — and the invite now takes its key from the
        // DOCUMENT, which is what the network was told, so this is a fallback
        // for the narrow case where provisioning leaves no document at all.
        // It is also unobtainable for a secret that is not words: a recovery
        // CERTIFICATE is opened by a high-entropy code, and
        // `decode_master_seed_from_phrase` refuses one — measured, on a daemon
        // handed a certificate: "master phrase must be 24 words, got 1", which
        // took the whole boot down for a value the boot no longer needs.
        //
        // Still in parallel: two minings cost about what one costs on any
        // machine with a spare core, which is what makes a second device cost
        // what the first one did.
        final deviceKey = lib == null
            ? Isolate.run(_mineConfigInIsolate)
            : Future.value(EmbeddedNode.mineConfig(0, lib: lib));
        // `Future(...)` and not `Future.value(...)`: the latter evaluates the
        // call SYNCHRONOUSLY, so a throw happens while the future is being
        // built and `onError` never sees it — the boot died anyway. Caught by
        // the test below on its first run.
        final masterCfg =
            (lib == null
                    ? _configFromPhraseInWorker(phrase)
                    : Future(
                        () => EmbeddedNode.configFromPhrase(phrase, lib: lib),
                      ))
                .then<String?>((toml) => toml)
                .onError<Object>((e, _) {
                  devLog(
                    () =>
                        'xVeil[identity]: no master config for this secret — '
                        'it is not a 24-word phrase. The invite is named by '
                        'the document instead ($e)',
                  );
                  return null;
                });
        identityToml = await deviceKey;
        final cfg = await masterCfg;
        if (cfg != null) await storage.putSetting(kMasterConfigSetting, cfg);
        origin = 'restored-device';
      } else if (sovereignPhraseWordCount(phrase) != kSovereignPhraseWords) {
        // A SECRET THAT IS NOT WORDS CANNOT DERIVE A CONFIG, and that is now
        // an ordinary first run rather than a broken one.
        //
        // An identity created by the current ceremony has exactly one secret:
        // its recovery code. `decode_master_seed_from_phrase` refuses anything
        // that is not twenty-four words — measured on a daemon handed a
        // certificate, "master phrase must be 24 words, got 1" — and that
        // refusal used to take the whole boot down here, on the one path where
        // no phrase exists by design.
        //
        // Mining is the right answer and not a fallback: with a hybrid master
        // the identity is the CREDENTIAL, and the config key is this device's
        // own. It is what a second device does already.
        devLog(
          () =>
              'xVeil[deniable]: the secret is not a 24-word phrase — mining '
              'this device a node identity of its own (first run)…',
        );
        identityToml = lib == null
            ? await Isolate.run(_mineConfigInIsolate)
            : EmbeddedNode.mineConfig(0, lib: lib);
        origin = 'mined';
      } else {
        identityToml = lib == null
            ? await _configFromPhraseInWorker(phrase)
            : EmbeddedNode.configFromPhrase(phrase, lib: lib);
        origin = 'phrase';
      }
    } else {
      devLog(() => 'xVeil[deniable]: mining node identity (first run)…');
      // Canonical-difficulty PoW is CPU-heavy. Run it on a separate isolate so
      // the UI thread stays responsive (the "setting up" screen animates). The
      // worker isolate re-opens the dylib itself (from VEIL_FFI_DYLIB) rather
      // than relying on the parent's load being visible via process(), which is
      // not guaranteed across isolates. The explicit-lib path (tests) mines
      // inline.
      identityToml = lib == null
          ? await Isolate.run(_mineConfigInIsolate)
          : EmbeddedNode.mineConfig(0, lib: lib);
      origin = 'mined';
    }
    await storage.saveNodeConfig(identityToml);
    await storage.putSetting(kIdentityOriginSetting, origin);
    return identityToml;
  });

  /// Provision this device's sovereign identity ONCE, and hand back the
  /// material to be laid out before every later boot.
  ///
  /// Only the phrase path can do this, and that is the whole point: a mined
  /// identity has no master behind it, so the degenerate document the node
  /// builds for itself is the truthful description of a single device. A
  /// phrase, by contrast, IS a master — several devices can stand under it,
  /// and until this material exists none of them can, because the node keeps
  /// answering that master and device are the same key.
  ///
  /// Returns null when there is nothing to provision (no phrase) — the caller
  /// boots exactly as before, which is what keeps this change additive for
  /// every identity already in the field.
  /// Mint this identity's sovereign credential and store it.
  ///
  /// The Falcon half of the master is born here and is reproducible from
  /// nothing: not from the phrase, not from the network, not from another
  /// device. Everything that restores this identity afterwards restores it
  /// from this blob, which is why the app offers it as a file and why losing
  /// it loses the identity the address names.
  ///
  /// A mint failure must not create a different identity than requested.
  static Future<Uint8List> _mintSovereignCredential(
    Storage storage,
    String phrase, {
    DynamicLibrary? lib,
  }) async {
    try {
      final bundle = EmbeddedNode.createHybridSovereignBundle(phrase, lib: lib);
      await storage.storeFile(
        kSovereignBundleSetting,
        bundle,
        name: 'sovereign-credential',
      );
      devLog(
        () =>
            'xVeil[identity]: sovereign credential minted — this identity is '
            'named by both halves of its master',
      );
      return bundle;
    } catch (e) {
      devLog(() => 'xVeil[identity]: could not mint a credential: $e');
      // Creation promised a hybrid identity. A failed mint must not quietly
      // turn it into a classic identity under another address.
      throw const IdentityMaterialUnavailable();
    }
  }

  /// The identity's encrypted sovereign credential, or null when it has none.
  ///
  /// Its PRESENCE is the decision: an identity with a credential is rooted in
  /// a hybrid master and named by all 929 bytes of it; one without is the
  /// classic Ed25519 identity. Read as bytes and never opened here — this only
  /// asks whether it exists.
  static Future<Uint8List?> _sovereignCredential(Storage storage) async {
    // Through the SHARED reader: this one used to look only in the file store,
    // so a credential left in the legacy settings key by an old build read as
    // "this identity has none" — and that is not a failure, it is a boot that
    // provisions the classic identity at a different address.
    final read = await readSovereignCredential(storage);
    if (read.corrupt) {
      // Unreadable is not "absent": treating a damaged credential as no
      // credential would provision the OTHER identity and quietly change the
      // address. Refusing to guess must reach the caller, not be swallowed
      // by the provisioning fallback.
      throw const IdentityMaterialUnavailable();
    }
    return read.bundle;
  }

  /// A mutation may use the legacy record only when the current file is
  /// absent. Never overwrite an unreadable current document with a stale
  /// copy, or treat a failed read as a new device awaiting adoption.
  static Future<String?> _readMutableSovereignMaterial(Storage storage) async {
    try {
      final raw = await readSovereignMaterial(storage, strict: true);
      return raw == null || raw.isEmpty ? null : raw;
    } catch (_) {
      throw const IdentityMaterialUnavailable();
    }
  }

  /// Repair an existing space without starting a second onboarding journal.
  /// The transport ID may be a placeholder when boot failed. Only a local
  /// credential or document can establish which master belongs to this space.
  static Future<void> repairSovereignIdentity(
    Storage storage, {
    required String stagingBase,
    required Uint8List certificate,
    required String code,
    required void Function() check,
    DynamicLibrary? lib,
  }) => runIdentityMaterialMutation(storage, () async {
    const refused = SovereignRestoreRefused('Certificate repair refused');
    check();
    if (!isRecoveryCertificate(certificate) ||
        certificate.length < 38 ||
        certificate.length > kMaxSovereignCredentialBytes ||
        code.isEmpty ||
        code.contains('\u0000')) {
      throw refused;
    }
    final promised = certificate.sublist(6, 38);
    final held = await _sovereignCredential(storage);
    final anchored = held != null && isRecoveryCertificate(held);
    if (anchored &&
        (held.length < 38 || !_sameBytes(held.sublist(6, 38), promised))) {
      throw refused;
    }
    final config = await storage.loadNodeConfig();
    if (config == null || config.isEmpty) throw refused;
    final raw = await _readMutableSovereignMaterial(storage);
    final previous = raw == null ? null : decodeSovereignIdentity(raw);
    final files = <String, Uint8List>{};
    try {
      final doc = previous?[kIdentityDocumentFile];
      if (doc != null) {
        final owner = EmbeddedNode.identityDocumentNodeId(doc, lib: lib);
        if (!_sameBytes(owner, promised)) throw refused;
      } else if (!anchored) {
        throw refused;
      }
      check();
      final dir = createPrivateStagingDirectory(stagingBase, 'xveil-idprov');
      try {
        // The native provisioner authenticates the code and certificate and
        // binds the recovered identity to the existing transport key.
        EmbeddedNode.provisionIdentityFromCertificate(
          certificate,
          code,
          veilDir: dir.path,
          instanceLabel: 'xveil',
          nodeConfigToml: config,
          lib: lib,
        );
        files.addAll(await collectSovereignIdentity(dir.path));
        if (missingSovereignIdentityFiles(files).isNotEmpty ||
            !_sameBytes(
              EmbeddedNode.identityDocumentNodeId(
                files[kIdentityDocumentFile]!,
                lib: lib,
              ),
              promised,
            )) {
          throw refused;
        }
      } finally {
        await _removeRuntimeStagingDirectory(dir);
      }
      // Never discard an intact delegation (including its linked devices).
      if (previous != null &&
          missingSovereignIdentityFiles(previous).isEmpty) {
        return;
      }
      final bytes = Uint8List.fromList(utf8.encode(encodeSovereignIdentity(files)));
      try {
        check();
        // One atomic manifest replacement. The previous material remains
        // authoritative until commit. Keep the original encrypted credential,
        // which may be wrapped with a different trusted-device secret.
        try {
          await storage.storeFile(
            kSovereignIdentitySetting,
            bytes,
            name: 'sovereign-identity',
          );
        } catch (_) {
          // A lost commit reply is distinguishable by exact readback.
          final actual = await storage.loadFile(kSovereignIdentitySetting);
          if (actual == null || !_sameBytes(actual, bytes)) rethrow;
        }
      } finally {
        wipeSecretBytes(bytes);
      }
    } finally {
      for (final bytes in [...?previous?.values, ...files.values]) {
        wipeSecretBytes(bytes);
      }
    }
  });

  static Future<Map<String, Uint8List>?> ensureSovereignIdentity(
    Storage storage, {
    required String stagingBase,
    String? identityPhrase,
    DynamicLibrary? lib,
    String instanceLabel = 'xveil',
    String? publicationTimeConfig,
    // Which identity the phrase names, and it is not derivable from the phrase.
    //
    // The Ed25519 half of a hybrid master comes from these same words, so one
    // phrase names TWO identities — `BLAKE3(ed)` and `BLAKE3(ed ‖ falcon)` —
    // and only the credential distinguishes them. The rule: a stored
    // credential means the hybrid one; none means the classic one. Creating is
    // always hybrid, because there is nothing to be compatible with yet.
    bool restoringIdentity = false,
    // The native call, as an argument, so that "this never provisions twice"
    // is checkable by counting rather than by hoping a dylib fails to load.
    // The invariant is worth that: a second provisioning mints a second device
    // key and orphans the document already published for this identity.
    Future<void> Function(String phrase, String veilDir)? provision,
  }) => runIdentityMaterialMutation(storage, () async {
    final String? stored;
    try {
      stored = await readSovereignMaterial(storage, strict: true);
    } catch (_) {
      throw const IdentityMaterialUnavailable();
    }
    if (stored != null && stored.isNotEmpty) {
      final decoded = decodeSovereignIdentity(stored);
      // A stored entry that will not decode is NOT a reason to provision a
      // second time: minting a fresh device key would orphan the document
      // already published under this identity. Nor may we quietly boot a
      // different identity at the transport key's address. Keep local data
      // intact and expose the recovery cause to the network status.
      if (decoded == null ||
          missingSovereignIdentityFiles(decoded).isNotEmpty) {
        devLog(
          () =>
              'xVeil[identity]: stored sovereign material is unusable '
              '(${decoded == null ? 'undecodable' : missingSovereignIdentityFiles(decoded).join(', ')}) '
              '— refusing to start under a different address',
        );
        throw const IdentityMaterialUnavailable();
      }
      return decoded;
    }
    if (identityPhrase == null || identityPhrase.isEmpty) {
      // AN IDENTITY THAT HAS A CERTIFICATE IS NOT A LEGACY IDENTITY.
      //
      // No material and no secret to make it with reads, one line down, as
      // "boot without a sovereign identity" — the node then comes up on its
      // TRANSPORT key, at an address nobody the person knows holds. For an
      // identity that never had a certificate that is right: it is what it
      // always was. For one whose container holds a recovery certificate it is
      // a different identity wearing the same profile, and the restore that
      // was supposed to bring the first one back reported nothing (report27
      // X19: the refusal was caught as an ordinary boot failure, and the
      // one-shot secret was already spent).
      //
      // Absent, not unreadable: a read that THREW is a transient this must not
      // turn into a refusal to start.
      final credential = await _sovereignCredential(storage);
      if (credential != null) {
        throw SovereignRestoreRefused(
          'this identity holds a recovery certificate but no sovereign '
          'material: booting would take a different address. Restore from the '
          'certificate again with its code.',
        );
      }
      return null;
    }

    // Provisioning writes MASTER-DERIVED material to disk, so it happens in a
    // directory this call creates and removes, under the app's own runtime
    // base rather than a shared temp — and the bytes reach the container
    // before the directory goes away.
    // `createTemp` is mkdtemp: the directory arrives 0700, owned by this
    // process. The ordinary call left it at whatever the umask says, and this
    // is the directory the native provisioner writes
    // `device_identity_sk.bin` into.
    final stagingDir = createPrivateStagingDirectory(
      stagingBase,
      'xveil-idprov',
    );
    final staging = stagingDir.path;
    // The address the certificate NAMES, kept so the address that comes out
    // can be checked against it. Null on every path where nothing was
    // promised — a first mint, a phrase restore, an injected provisioner.
    Uint8List? promisedNodeId;
    try {
      if (provision != null) {
        await provision(identityPhrase, staging);
      } else {
        // THE KEY THIS DEVICE ALREADY RUNS ON. Provisioning otherwise mints a
        // second one and names it in the document, so the node signs with its
        // own key while the document vouches for another — and every signature
        // the device makes fails its own author binding, without a word.
        //
        // Read here rather than passed in because the ordering is already
        // right: the node config is written before any of this runs, on both
        // the phrase and the restore paths. Null on a first run that has none
        // yet, where the key comes from the phrase and there is nothing to
        // reconcile.
        final nodeToml = await storage.loadNodeConfig();
        var credential = await _sovereignCredential(storage);
        if (credential == null && !restoringIdentity && nodeToml != null) {
          // CREATING, so there is nothing to be compatible with and the
          // identity is hybrid. The credential has to exist before the
          // identity is provisioned, because it IS the master: its Falcon half
          // is minted here and exists nowhere else afterwards, so an identity
          // provisioned before it would be named by a key this one does not
          // hold.
          //
          // Made here rather than lazily, on the first operation that needs a
          // signature, which is how it used to come into being. Lazily is too
          // late once the credential decides the identity: the node would have
          // already published the classic address, and the credential would
          // then name a second identity nobody uses.
          credential = await _mintSovereignCredential(
            storage,
            identityPhrase,
            lib: lib,
          );
        }
        if ((credential != null || publicationTimeConfig != null) &&
            nodeToml == null) {
          // The credential names an identity different from the transport
          // key. Without that device config we cannot provision it correctly.
          throw const IdentityMaterialUnavailable();
        }
        final certificate =
            credential != null && isRecoveryCertificate(credential);
        if (certificate && credential.length >= 38) {
          // XVRC authenticates its promised node ID as part of the header.
          promisedNodeId = Uint8List.fromList(credential.sublist(6, 38));
        }
        if (publicationTimeConfig != null && nodeToml != null) {
          if (lib == null) {
            await _provisionUsingPublicationTime(
              credential: credential,
              secret: identityPhrase,
              staging: staging,
              instanceLabel: instanceLabel,
              nodeConfig: nodeToml,
              configuration: publicationTimeConfig,
            );
          } else {
            EmbeddedNode.provisionIdentityAtPublicationTime(
              credential: credential,
              secret: identityPhrase,
              veilDir: staging,
              instanceLabel: instanceLabel,
              nodeConfigToml: nodeToml,
              configuration: publicationTimeConfig,
              lib: lib,
            );
          }
        } else if (credential != null && nodeToml != null) {
          // WHICH SECRET OPENS IT is decided by the credential's own magic, not
          // by what the caller thinks it has. An XVSB is wrapped under the
          // phrase; an XVRC is re-wrapped under a high-entropy code of its own,
          // exactly so the exported file is not openable by the words. Handing
          // the phrase to an XVRC does not provision a different identity — it
          // fails, and the boot then fell through to no sovereign document at
          // all, with the certificate sitting in the container. Measured
          // against the real library on 2026-09-12.
          if (certificate) {
            try {
              EmbeddedNode.provisionIdentityFromCertificate(
                credential,
                identityPhrase,
                veilDir: staging,
                instanceLabel: instanceLabel,
                nodeConfigToml: nodeToml,
                lib: lib,
              );
            } on Object catch (e) {
              // NOT the "a device that cannot provision still has a working
              // node" case. That reasoning holds for an identity nobody was
              // trying to reproduce; here the certificate NAMED one, the node
              // config was already mined a few lines up, and continuing gives
              // a working app at an address nobody holds — silently. The
              // wrong code and the truncated file both land here.
              throw SovereignRestoreRefused(
                'the certificate did not open with the secret given — this '
                'boot would have produced a different identity: $e',
              );
            }
          } else {
            // The identity is named by BOTH halves, and the credential is the
            // only place the Falcon half exists.
            EmbeddedNode.provisionHybridSovereignIdentity(
              credential,
              identityPhrase,
              veilDir: staging,
              instanceLabel: instanceLabel,
              nodeConfigToml: nodeToml,
              lib: lib,
            );
          }
        } else {
          if (restoringIdentity) {
            // Say it rather than let it be discovered later. Restoring a
            // hybrid identity without its certificate does not fail — it
            // succeeds into a DIFFERENT identity, with a different address,
            // and everything works except that nobody can reach you at the
            // one your contacts hold.
            devLog(
              () =>
                  'xVeil[identity]: restoring WITHOUT a recovery certificate '
                  '— this produces the classic Ed25519 identity. If this '
                  'identity was created with a certificate, its address is a '
                  'different one and the certificate is what restores it.',
            );
          }
          EmbeddedNode.provisionSovereignIdentity(
            identityPhrase,
            veilDir: staging,
            instanceLabel: instanceLabel,
            nodeConfigToml: nodeToml,
            lib: lib,
          );
        }
      }
      final files = await collectSovereignIdentity(staging);
      final missing = missingSovereignIdentityFiles(files);
      if (missing.isNotEmpty) {
        devLog(
          () =>
              'xVeil[identity]: provisioning left no ${missing.join(', ')} '
              '— provisioning refused',
        );
        throw const IdentityMaterialUnavailable();
      }
      // THE ADDRESS THAT CAME OUT IS THE ADDRESS THAT WAS PROMISED, or this
      // was not a restore.
      //
      // Everything upstream is a reason to BELIEVE that holds — the native
      // open refuses a certificate whose material does not hash to the header
      // node id, the code is checked before the ceremony commits — and none
      // of them is the thing itself. What the person was promised is an
      // address their contacts already hold; the only way to know they got it
      // is to read it off the document that was just written and compare.
      //
      // Cheap, and it closes the whole family at once: a provisioner that
      // mints its own key, a document built against the device key instead of
      // the master, a future change that reorders the two. Each of those
      // produces a working install at an address nobody can reach, which is
      // indistinguishable from success from the inside.
      final promised = promisedNodeId;
      if (promised != null) {
        final got = EmbeddedNode.identityDocumentNodeId(
          files[kIdentityDocumentFile]!,
          lib: lib,
        );
        if (!_sameBytes(promised, got)) {
          throw SovereignRestoreRefused(
            'the certificate names ${_hex(promised)} and provisioning produced '
            '${_hex(got)} — restoring to a lookalike is what makes keeping a '
            'certificate pointless',
          );
        }
        devLog(
          () =>
              'xVeil[identity]: restored the address the certificate names '
              '(${_hex(promised).substring(0, 16)}…)',
        );
      }
      await writeSovereignMaterial(storage, encodeSovereignIdentity(files));
      // The master, kept apart from the node config. Admitting a further device
      // needs it long after the phrase is gone, and the config only carries it
      // while the config IS the master — which stops being true the moment a
      // device gets a transport key of its own.
      if (provision == null) {
        try {
          final master = EmbeddedNode.masterKeyFromPhrase(
            identityPhrase,
            lib: lib,
          );
          await storage.putSetting(kMasterKeySetting, base64.encode(master));
          wipeSecretBytes(master);
        } on Object catch (e) {
          devLog(() => 'xVeil[identity]: could not keep the master key: $e');
        }
      }
      devLog(
        () =>
            'xVeil[identity]: sovereign identity provisioned '
            '(${files.length} files, this device has its own key)',
      );
      return files;
    } on SovereignRestoreRefused {
      // Loud, on purpose. Onboarding rolls the container back and says setup
      // failed, which is recoverable; a silent new identity is not.
      rethrow;
    } on IdentityMaterialUnavailable {
      rethrow;
    } on Object catch (e) {
      // The user supplied a recovery/creation secret. A working transport
      // under another address is not successful identity provisioning.
      devLog(
        () => 'xVeil[identity]: could not provision sovereign identity: $e',
      );
      throw const IdentityMaterialUnavailable();
    } finally {
      try {
        await _removeRuntimeStagingDirectory(stagingDir);
      } on FileSystemException {
        // Nothing was created, or it is already gone.
      }
    }
  });

  /// The address this identity RECEIVES under, or null when this device has no
  /// sovereign document.
  ///
  /// Not the same question as "what is my node id". The node speaks on the wire
  /// under its `[identity]` config key, and that is what a peer authenticates
  /// against. But a sender seals mail to an IDENTITY — node_id → document →
  /// registry → one envelope per device — and an identity with several devices
  /// has ONE address for all of them.
  ///
  /// The two are the same 32 bytes for every identity in the field, because a
  /// phrase-provisioned config key IS the master the document names. They part
  /// company once a device is given a transport key of its own, and from that
  /// moment a device that keeps publishing its rendezvous ad and polling its
  /// mailbox under the transport id is waiting where nobody sends — while
  /// looking reachable from every angle.
  ///
  /// Null is the honest answer for a mined identity: there is no master, the
  /// node's degenerate document names only itself, and the config id is the
  /// whole story.
  static Future<Uint8List?> sovereignReceiveAddress(
    Storage storage, {
    DynamicLibrary? lib,
    Uint8List Function(Uint8List document)? readNodeId,
  }) async {
    try {
      final raw = await readSovereignMaterial(storage, strict: true);
      if (raw == null || raw.isEmpty) return null;
      final doc = decodeSovereignIdentity(raw)?[kIdentityDocumentFile];
      if (doc == null || doc.isEmpty) {
        throw const IdentityMaterialUnavailable();
      }
      final address = readNodeId != null
          ? readNodeId(doc)
          : EmbeddedNode.identityDocumentNodeId(doc, lib: lib);
      if (address.length != 32) throw const IdentityMaterialUnavailable();
      return address;
    } on Object catch (e) {
      devLog(() => 'xVeil[identity]: could not read the receive address: $e');
      throw const IdentityMaterialUnavailable();
    }
  }

  /// This device's stored identity document, or null when it has none.
  ///
  /// One reader, because the ceremony moves this document in BOTH directions —
  /// out with the device-link invite and back with the link token — and two
  /// copies of "where the document lives" is one copy too many.
  static Future<Uint8List?> storedSovereignDocument(
    Storage storage, {
    bool strict = false,
  }) async {
    final raw = await readSovereignMaterial(storage, strict: strict);
    if (raw == null) return null;
    final doc = decodeSovereignIdentity(raw)?[kIdentityDocumentFile];
    return (doc == null || doc.isEmpty) ? null : doc;
  }

  /// Commit a local journal row only while its node-confirmed document is
  /// still stored. The material queue keeps an amendment from starting
  /// between the comparison and the journal write.
  static Future<T?> withCurrentSovereignDocument<T>(
    Storage storage,
    Uint8List expected,
    Future<T> Function() commit,
  ) => runIdentityMaterialMutation<T?>(storage, () async {
    final stored = await storedSovereignDocument(storage, strict: true);
    if (stored == null || !_sameBytes(stored, expected)) return null;
    return commit();
  });

  /// Diagnostic for THIS live stack. Unlike the old timestamp-only accessor,
  /// a failed read or missing device entry in a sovereign document is not
  /// collapsed into the ordinary standalone-identity case.
  DeviceDelegationHealth ownDeviceDelegationHealth({
    DynamicLibrary? lib,
    int? nowUnix,
    bool requiresVerifiedTime = false,
    VerifiedDelegationTime? verifiedTime,
  }) {
    Uint8List? snapshot;
    Uint8List readLocalDocument() {
      if (snapshot case final bytes?) return bytes;
      final path = p.join(identityDir!, kIdentityDocumentFile);
      if (FileSystemEntity.typeSync(path, followLinks: false) !=
              FileSystemEntityType.file ||
          File(path).lengthSync() > 16 * 1024) {
        throw OwnDeviceRevocationDocumentUnavailable();
      }
      final file = File(path).openSync();
      try {
        const ceiling = 16 * 1024;
        final document = file.readSync(ceiling + 1);
        if (document.length > ceiling) {
          throw OwnDeviceRevocationDocumentUnavailable();
        }
        return snapshot = document;
      } finally {
        file.closeSync();
      }
    }

    return checkDeviceDelegation(
      hasSovereignMaterial: !_disposing && identityDir != null,
      readValidUntil: () {
        readLocalDocument();
        return EmbeddedNode.delegationValidUntil(identityDir!, lib: lib);
      },
      readVerifiedWindow: _deviceSigningPublicKey == null
          ? null
          : () => EmbeddedNode.localDelegationCalendarWindow(
                document: readLocalDocument(),
                nodeId: myInvite.nodeId.bytes,
                publicKey: _deviceSigningPublicKey,
                lib: lib,
              ),
      nowUnix: nowUnix ??
          (_disposing || identityDir == null || _deviceSigningPublicKey == null
              ? DateTime.now().millisecondsSinceEpoch ~/ 1000
              : EmbeddedNode.localCertificateUnix(lib: lib)),
      requiresVerifiedTime: requiresVerifiedTime,
      verifiedTime: verifiedTime,
      verifyCurrentDocument: _deviceSigningPublicKey == null
          ? null
          : () => EmbeddedNode.identityDocumentAuthorizes(
                document: readLocalDocument(),
                nodeId: myInvite.nodeId.bytes,
                publicKey: _deviceSigningPublicKey,
                lib: lib,
              ),
    );
  }

  /// Hand a document merged AFTER the boot to the running node.
  ///
  /// The node reads `identity_document.bin` when a config is applied, and
  /// publishes its instance registry from what it read. Merging a sibling's
  /// document into storage therefore changes nothing anyone can see: the node
  /// goes on publishing a registry naming one instance, sealing for "my other
  /// devices" keeps finding none, and the snapshot that would carry the merge
  /// onward is deposited for nobody. Measured on the stand, this was the whole
  /// of the remaining gap -- the merge said `merged=true` and the registry
  /// still said `instances=1`.
  ///
  /// So the material is laid back into the directory the node reads and the
  /// node is told to read it again.
  ///
  /// Told, not made to. This used to re-apply the same config, because a config
  /// apply happens to re-read the document on its way past — and it gets there
  /// by stopping and restarting every service the node runs, which takes every
  /// IPC connection the app holds down with it. On the stand the link succeeded
  /// and then every single mailbox deposit failed with `connection closed`, for
  /// the rest of the session. `reloadIdentity` is the same re-read with none of
  /// the rest of it.
  Future<bool> refreshSovereignIdentity(Storage storage) async =>
      await refreshSovereignDocument(storage) != null;

  /// The document the running node acknowledged, including an unchanged one
  /// already accepted by a previous refresh.
  Future<Uint8List?> refreshSovereignDocument(Storage storage) {
    if (_disposing) return Future.value(null);
    if (_identityRefreshOverdue) {
      return Future.error(
        TimeoutException('previous identity refresh is still finishing'),
      );
    }
    // Read storage inside the queue so a late write cannot supersede a newer
    // document. The queue retains the actual work even after the caller
    // times out, so only one refresh can use the directory at a time.
    var expired = false;
    var running = false;
    final refresh = (_identityRefreshes ?? Future<void>.value()).then(
      (_) async {
        if (expired) return null;
        running = true;
        try {
          return await _refreshSovereignIdentity(storage, () => expired);
        } finally {
          running = false;
          _identityRefreshOverdue = false;
        }
      },
    );
    _identityRefreshes = refresh.then<void>((_) {}, onError: (_, _) {});
    return refresh.timeout(
      _identityRefreshTimeout,
      onTimeout: () {
        expired = true;
        if (running) _identityRefreshOverdue = true;
        throw TimeoutException(
          'node did not confirm the identity document',
          _identityRefreshTimeout,
        );
      },
    );
  }

  Future<Uint8List?> _refreshSovereignIdentity(
    Storage storage,
    bool Function() expired,
  ) async {
    final node = embeddedNode;
    final dir = identityDir;
    if (_disposing || node == null || dir == null) return null;
    final raw = await readSovereignMaterial(storage, strict: true);
    if (_disposing || expired() || raw == null) return null;
    final files = decodeSovereignIdentity(raw);
    if (files == null || missingSovereignIdentityFiles(files).isNotEmpty) {
      return null;
    }
    // A caller can resume after an identity switch. Match this device's
    // per-identity instance id before writing any material to the directory.
    if (!sovereignMaterialBelongsHere(dir, files)) {
      devLog(
        () =>
            'xVeil[identity]: refusing to re-read — the material belongs to '
            'another identity than the node running in this directory',
      );
      return null;
    }
    final document = files[kIdentityDocumentFile]!;
    final encoded = utf8.encode(raw);
    final digest = crypto.sha256.convert(encoded);
    wipeSecretBytes(encoded);
    if (digest == _acknowledgedSovereignDigest) return document;

    final settled = Completer<void>();
    _identityDirectoryInUse = settled.future;
    // A failed request may have installed the new document before losing its
    // response. From the first write onward only a fresh ACK proves the state.
    _acknowledgedSovereignDigest = null;
    try {
      await materialiseSovereignIdentity(dir, files, createDirectory: false);
      if (_disposing || expired()) return null;
      await node.reloadIdentity();
      if (_disposing) return null;
      _acknowledgedSovereignDigest = digest;
      devLog(() => 'xVeil[identity]: document re-read by the running node');
      return document;
    } finally {
      _identityDirectoryInUse = null;
      settled.complete();
    }
  }

  /// Delegate [devicePubkey] into THIS identity's document, master-signed.
  ///
  /// The missing half of linking. [GroupService.linkDevice] admits the new
  /// device into the GROUP — membership, epochs, history — and nothing ever
  /// amended the DOCUMENT: the registry kept advertising yesterday's
  /// instances (measured: reg_version frozen for a day across three links
  /// and two revocations), mailbox envelopes for the identity missed the
  /// new device, and every row it later signed with its subkey failed
  /// verification on any THIRD device — a linked phone deterministically
  /// missing exactly the second device's rows. The native machinery for
  /// this existed end to end (`veil_delegate_device_from_phrase`); nothing
  /// called it.
  ///
  /// Same copy-first staging discipline as [adoptSovereignDocument]: a
  /// delegation that fails half way must not leave this device holding a
  /// document it cannot sign with. `AlreadyPresent` from a re-link surfaces
  /// as "nothing changed" — false, quietly. A TOMBSTONED device is the one
  /// refusal that must not be quiet: it throws [TombstonedDeviceException],
  /// because the ceremony around this call has a group half that would
  /// happily admit the id, and "false" here reads as "no change needed".
  static Future<DeviceDelegation> delegateDeviceIntoDocument(
    Storage storage, {
    required String secret,
    required Uint8List devicePubkey,
    required String stagingBase,
    String? publicationTimeConfig,
    DynamicLibrary? lib,
  }) => runIdentityMaterialMutation(storage, () async {
    if (secret.isEmpty || devicePubkey.length != 32) {
      return DeviceDelegation.failed;
    }
    // WHICH master signs the new subkey's certificate, read here rather than
    // asked of the caller: every call site had the secret and none had the
    // credential, so all of them delegated with the Ed25519 master a phrase
    // gives — which a HYBRID identity's document does not name. Its refusal
    // (`UnsupportedMasterAlgo`) was correct and total: a hybrid identity, the
    // kind this app now creates by default, could not admit a second device at
    // all. Found by standing up two daemons on 2026-09-12.
    final credential = await _sovereignCredential(storage);
    final storedRaw = await _readMutableSovereignMaterial(storage);
    if (storedRaw == null) return DeviceDelegation.failed;
    final stored = decodeSovereignIdentity(storedRaw);
    if (stored == null || missingSovereignIdentityFiles(stored).isNotEmpty) {
      devLog(
        () =>
            'xVeil[identity]: cannot delegate a device — this device has no '
            'usable sovereign material',
      );
      return DeviceDelegation.failed;
    }
    // `createTemp` is mkdtemp: the directory arrives 0700, owned by this
    // process. Built by hand until now, and created with the ordinary call,
    // so its permissions were whatever the umask said — while what gets
    // written inside is `device_identity_sk.bin`, this device's signing key.
    // The renewal path had already been given the safer call; the other four
    // had not, which is the shape of a fix applied at one site instead of to
    // the operation.
    final stagingDir = createPrivateStagingDirectory(
      stagingBase,
      'xveil-iddelegate',
    );
    final staging = stagingDir.path;
    try {
      await materialiseSovereignIdentity(staging, stored);
      if (publicationTimeConfig != null && lib == null) {
        await _mutateDeviceUsingPublicationTime(
          secret: secret,
          credential: credential,
          staging: staging,
          device: devicePubkey,
          configuration: publicationTimeConfig,
          revoke: false,
        );
      } else {
        EmbeddedNode.delegateDevice(
          secret: secret,
          credential: credential,
          veilDir: staging,
          devicePubkey: devicePubkey,
          publicationTimeConfig: publicationTimeConfig,
          lib: lib,
        );
      }
      final amended = await collectSovereignIdentity(staging);
      if (missingSovereignIdentityFiles(amended).isNotEmpty) {
        return DeviceDelegation.failed;
      }
      final encoded = encodeSovereignIdentity(amended);
      if (encoded == storedRaw) return DeviceDelegation.failed;
      await writeSovereignMaterial(storage, encoded);
      devLog(
        () =>
            'xVeil[identity]: delegated a device subkey into the document — '
            'the registry and every verifier now learn the new device',
      );
      return DeviceDelegation.delegated;
    } on Object catch (e) {
      // The tombstone refusal must ABORT the caller's ceremony, not blend
      // into "nothing changed": measured live — the linking flow swallowed
      // it, admitted the id into the device group anyway (control seq 11),
      // and the "linked" device became a half-ghost frames queue to while no
      // verifier anywhere accepts its rows. The message substring is the
      // native DelegateDeviceError::Revoked text — the FFI's only channel.
      if ('$e'.contains('is REVOKED in this document')) {
        throw TombstonedDeviceException('$e');
      }
      // AlreadyPresent is a SUCCESS — the document already names this key,
      // which is what a re-link looks like — and it used to be reported with
      // the same `false` as a wrong phrase or missing material, so the
      // ceremony could not tell "nothing to do" from "the identity does not
      // vouch for this device". The native text is the FFI's only channel;
      // it is matched here rather than at the call sites so the distinction
      // exists once.
      if ('$e'.contains('already present as identity_keys[')) {
        return DeviceDelegation.alreadyPresent;
      }
      devLog(() => 'xVeil[identity]: could not delegate the device: $e');
      return DeviceDelegation.failed;
    } finally {
      try {
        await _removeRuntimeStagingDirectory(stagingDir);
      } on FileSystemException {
        // Never created, or already gone.
      }
    }
  });

  /// Move THIS device's delegation window forward in the stored document.
  ///
  /// Same copy-first staging as [delegateDeviceIntoDocument], and for the same
  /// reason: a renewal that fails half way must not leave this device holding
  /// a document it cannot sign with.
  ///
  /// Not a re-enrolment. The device keeps its key, its `device_id` and its
  /// address; the window and the master's certificate over it are all that
  /// move. Local renewal works offline. A configured publication time source
  /// is queried from a worker before signing.
  ///
  /// [credential] picks the master the same way the boot picks the identity:
  /// present means the hybrid one, opened with [secret]; null means the
  /// Ed25519 master [secret] gives as a phrase.
  ///
  /// Returns false when nothing changed — including the ordinary case of a
  /// window that is already fresh, which is what an opportunistic caller will
  /// hit most of the time and should not report as a failure.
  static Future<bool> renewOwnDelegation(
    Storage storage, {
    required String secret,
    required String stagingBase,
    Uint8List? credential,
    String? publicationTimeConfig,
    DynamicLibrary? lib,
    bool Function()? stillCurrent,
  }) => runIdentityMaterialMutation(storage, () async {
    if (secret.isEmpty || stillCurrent?.call() == false) return false;
    final storedRaw = await _readMutableSovereignMaterial(storage);
    if (stillCurrent?.call() == false) return false;
    if (storedRaw == null) return false;
    final stored = decodeSovereignIdentity(storedRaw);
    if (stored == null || missingSovereignIdentityFiles(stored).isNotEmpty) {
      devLog(
        () =>
            'xVeil[identity]: cannot renew — this device has no usable '
            'sovereign material',
      );
      return false;
    }
    // `createTemp` is mkdtemp: the directory arrives 0700, owned by this
    // process. The neighbouring device operations build their staging path by
    // hand and create it with the ordinary call, so its permissions are
    // whatever the umask says — and what gets written there is
    // `device_identity_sk.bin`, this device's signing key. Not a difference
    // worth repeating in a new path.
    final stagingDir = createPrivateStagingDirectory(
      stagingBase,
      'xveil-idrenew',
    );
    final staging = stagingDir.path;
    try {
      await materialiseSovereignIdentity(staging, stored);
      if (stillCurrent?.call() == false) return false;
      if (publicationTimeConfig != null && lib == null) {
        await _renewUsingPublicationTime(
          secret: secret,
          staging: staging,
          configuration: publicationTimeConfig,
          credential: credential,
        );
      } else {
        EmbeddedNode.reissueOwnDelegation(
          secret: secret,
          veilDir: staging,
          credential: credential,
          publicationTimeConfig: publicationTimeConfig,
          lib: lib,
        );
      }
      if (stillCurrent?.call() == false) return false;
      final amended = await collectSovereignIdentity(staging);
      if (missingSovereignIdentityFiles(amended).isNotEmpty) return false;
      final encoded = encodeSovereignIdentity(amended);
      // Byte-identical means the renewal produced nothing, and storing it
      // would be a write that claims a change it did not make.
      if (encoded == storedRaw || stillCurrent?.call() == false) return false;
      await writeSovereignMaterial(storage, encoded);
      devLog(
        () =>
            'xVeil[identity]: this device\'s delegation was renewed — the '
            'document now vouches for it again',
      );
      return true;
    } on Object catch (e) {
      // "Already fresh" arrives here as a throw, because the native side
      // refuses a window that would not move forward. It is the ordinary
      // outcome of an opportunistic renewal, not a fault, and it is told apart
      // from a real failure so a caller can stay quiet about it.
      if ('$e'.contains('must move the window forward')) {
        devLog(
          () => 'xVeil[identity]: delegation already fresh — nothing to renew',
        );
        return false;
      }
      devLog(() => 'xVeil[identity]: could not renew the delegation: $e');
      return false;
    } finally {
      try {
        await _removeRuntimeStagingDirectory(stagingDir);
      } on FileSystemException {
        // Already gone.
      }
    }
  });

  /// Retire a revoked device's key from the stored identity document — the
  /// cryptographic half of revocation, run right after the group-membership
  /// half succeeds.
  ///
  /// Same copy-first staging discipline as [delegateDeviceIntoDocument]: a
  /// revocation that fails half way must not leave this device holding a
  /// document it cannot sign with. Returns true when the stored document
  /// changed (callers then refresh the node and announce, exactly like a
  /// delegation).
  static Future<DocumentRevocation> revokeDeviceFromDocument(
    Storage storage, {
    required String secret,
    required Uint8List deviceId,
    required String stagingBase,
    String? publicationTimeConfig,
    DynamicLibrary? lib,
  }) => runIdentityMaterialMutation(storage, () async {
    if (secret.isEmpty || deviceId.length != 32) {
      return DocumentRevocation.failed;
    }
    // Same reason as [delegateDeviceIntoDocument], and it matters more here:
    // revoking a stolen device is the operation an identity can least afford
    // to refuse, and on a hybrid identity it did.
    final credential = await _sovereignCredential(storage);
    final storedRaw = await _readMutableSovereignMaterial(storage);
    if (storedRaw == null) return DocumentRevocation.failed;
    final stored = decodeSovereignIdentity(storedRaw);
    if (stored == null || missingSovereignIdentityFiles(stored).isNotEmpty) {
      devLog(
        () =>
            'xVeil[identity]: cannot revoke a device key — this device has no '
            'usable sovereign material',
      );
      return DocumentRevocation.failed;
    }
    // `createTemp` is mkdtemp: the directory arrives 0700, owned by this
    // process. Built by hand until now, and created with the ordinary call,
    // so its permissions were whatever the umask said — while what gets
    // written inside is `device_identity_sk.bin`, this device's signing key.
    // The renewal path had already been given the safer call; the other four
    // had not, which is the shape of a fix applied at one site instead of to
    // the operation.
    final stagingDir = createPrivateStagingDirectory(
      stagingBase,
      'xveil-idrevoke',
    );
    final staging = stagingDir.path;
    try {
      await materialiseSovereignIdentity(staging, stored);
      final changed = publicationTimeConfig != null && lib == null
          ? await _mutateDeviceUsingPublicationTime(
              secret: secret,
              credential: credential,
              staging: staging,
              device: deviceId,
              configuration: publicationTimeConfig,
              revoke: true,
            )
          : EmbeddedNode.revokeIdentityDevice(
              secret: secret,
              credential: credential,
              veilDir: staging,
              deviceId: deviceId,
              publicationTimeConfig: publicationTimeConfig,
              lib: lib,
            );
      if (!changed) {
        // The native side answers false for exactly one reason: this device
        // id is already in the tombstone list. The key is dead, so this is a
        // success — a revocation retried after it landed, which is what a
        // repair looks like.
        return DocumentRevocation.alreadyTombstoned;
      }
      final amended = await collectSovereignIdentity(staging);
      if (missingSovereignIdentityFiles(amended).isNotEmpty) {
        return DocumentRevocation.failed;
      }
      final encoded = encodeSovereignIdentity(amended);
      if (encoded == storedRaw) return DocumentRevocation.failed;
      await writeSovereignMaterial(storage, encoded);
      devLog(
        () =>
            'xVeil[identity]: revoked a device key from the document — a '
            'master-signed tombstone now outlives every stale sibling copy',
      );
      return DocumentRevocation.tombstoned;
    } on Object catch (e) {
      // A wrong phrase and a self-revocation are both refused natively
      // before anything is written. A CERTIFICATE identity lands here too:
      // this path derives the master from a phrase, and a recovery code is
      // not one — which is why the caller must never read a failure as a
      // revocation.
      devLog(() => 'xVeil[identity]: could not revoke the device key: $e');
      return DocumentRevocation.failed;
    } finally {
      try {
        await _removeRuntimeStagingDirectory(stagingDir);
      } on FileSystemException {
        // Never created, or already gone.
      }
    }
  });

  /// Adopt an identity document received from ANOTHER device of this identity,
  /// adding this device to it.
  ///
  /// The half of multi-device that cannot be done alone. Two devices set up
  /// from one master phrase each hold a document naming only themselves, and
  /// both carry the same `node_id` — it is BLAKE3 of the master key they both
  /// derived. Both publish under that id, the later publisher displaces the
  /// earlier, and the displaced device stays online believing it is reachable.
  /// One document has to end up naming both keys, and only a device that has
  /// seen the other's document can produce it.
  ///
  /// The master authority comes from the stored node config, not from the
  /// phrase: the phrase is consumed at setup and never kept, and this runs when
  /// devices are linked, which may be days later.
  ///
  /// The answer names WHICH of four things happened, and a caller has to tell
  /// them apart (report17 XV17-L5). This used to be a bool and the prose still
  /// promised true/false long after the type changed — which is how four
  /// native tests came to match on a bool that no longer existed:
  ///
  ///   * [SovereignDocumentAdoption.adopted] — merged, and the material written.
  ///   * [SovereignDocumentAdoption.alreadyHeld] — the merge did not change
  ///     storage. A prior attempt may still need to update the running node.
  ///   * [SovereignDocumentAdoption.nothingOffered] — no document was given.
  ///   * [SovereignDocumentAdoption.refused] — NOT taken in: the document does
  ///     not name this device, this device has no material to merge under (the
  ///     mined-identity and legacy cases, where there is no master to delegate
  ///     with), or the merge left the result incomplete. A ceremony must stop
  ///     here rather than read it as "no change needed".
  static Future<SovereignDocumentAdoption> adoptSovereignDocument(
    Storage storage, {
    required Uint8List document,
    required String stagingBase,
    String? publicationTimeConfig,
    DynamicLibrary? lib,
    // The native call as an argument, so the merge policy is testable without
    // a dylib — same reason [ensureSovereignIdentity] takes its provisioner.
    Future<void> Function(
      String identityToml,
      String veilDir,
      Uint8List document,
    )?
    merge,
    // The no-master native call, same injection seam as [merge].
    Future<void> Function(
      String identityToml,
      String veilDir,
      Uint8List document,
    )?
    adoptNamed,
  }) => runIdentityMaterialMutation(storage, () async {
    if (document.isEmpty) return SovereignDocumentAdoption.nothingOffered;
    final storedRaw = await _readMutableSovereignMaterial(storage);
    if (storedRaw == null) {
      // No sovereign material at all — the mined-identity case: no master, no
      // phrase, nothing to delegate under. What CAN save this device is a
      // document that already NAMES its key, because the master's authority
      // arrives inside it (every subkey is master-signed). The config here
      // holds the device's own key — exactly what the named adopt authorises
      // with. Before this branch existed the return above was silent, and a
      // freshly linked device stayed on documentBytes:0 forever.
      final identityToml = await storage.loadNodeConfig();
      if (identityToml == null) {
        devLog(
          () =>
              'xVeil[identity]: cannot adopt a document — no sovereign '
              'material and no node config to authorise a named adopt with',
        );
        return SovereignDocumentAdoption.refused;
      }
      // `createTemp` is mkdtemp: the directory arrives 0700, owned by this
      // process. Built by hand until now, and created with the ordinary call,
      // so its permissions were whatever the umask said — while what gets
      // written inside is `device_identity_sk.bin`, this device's signing key.
      // The renewal path had already been given the safer call; the other four
      // had not, which is the shape of a fix applied at one site instead of to
      // the operation.
      final stagingDir = createPrivateStagingDirectory(
        stagingBase,
        'xveil-idadopt',
      );
      final staging = stagingDir.path;
      try {
        if (adoptNamed != null) {
          await adoptNamed(identityToml, staging, document);
        } else if (publicationTimeConfig != null) {
          await _adoptUsingPublicationTime(
            identityToml: identityToml,
            masterKey: null,
            allowAppend: false,
            staging: staging,
            document: document,
            configuration: publicationTimeConfig,
            lib: lib,
          );
        } else {
          EmbeddedNode.adoptIdentityDocumentNamed(
            identityToml,
            veilDir: staging,
            document: document,
            lib: lib,
          );
        }
        final adopted = await collectSovereignIdentity(staging);
        final missing = missingSovereignIdentityFiles(adopted);
        if (missing.isNotEmpty) {
          devLog(
            () =>
                'xVeil[identity]: named adopt left the material incomplete '
                '(${missing.join(', ')})',
          );
          return SovereignDocumentAdoption.refused;
        }
        await writeSovereignMaterial(storage, encodeSovereignIdentity(adopted));
        devLog(
          () =>
              'xVeil[identity]: adopted the family document that names this '
              'device — sovereign material created from nothing',
        );
        return SovereignDocumentAdoption.adopted;
      } on PublicationTimeUnavailable {
        rethrow;
      } on Object catch (e) {
        // The usual reason: the document does not name this device's key —
        // either the ceremony partner has not delegated us yet, or the
        // document is not this family's at all.
        devLog(() => 'xVeil[identity]: could not adopt that document: $e');
        return SovereignDocumentAdoption.refused;
      } finally {
        try {
          await _removeRuntimeStagingDirectory(stagingDir);
        } on FileSystemException {
          // Never created, or already gone.
        }
      }
    }
    final stored = decodeSovereignIdentity(storedRaw);
    if (stored == null || missingSovereignIdentityFiles(stored).isNotEmpty) {
      devLog(
        () =>
            'xVeil[identity]: cannot adopt a document — this device has no '
            'usable sovereign material',
      );
      return SovereignDocumentAdoption.refused;
    }
    // The master authority, preferring the key kept for exactly this over the
    // node config. The config answers only while it IS the master; the stored
    // key answers either way.
    //
    // NO CREDENTIAL PATH HERE, and that is a measured conclusion rather than
    // an omission. A hybrid master cannot authorise this — neither 32 raw
    // Ed25519 bytes nor a node config is one — so a credential-taking adopt
    // was written and wired, and a break-check showed the test passing with it
    // disabled: the NAMED adopt already unions the two key sets, and every key
    // in either document arrived carrying its own master-signed certificate.
    // The master is only ever needed to certify a key that has none, and a
    // provisioned device never has none. Two devices restored from one
    // certificate therefore converge with no master at all.
    final masterRaw = await storage.getSetting(kMasterKeySetting);
    final identityToml = await storage.loadNodeConfig();
    if (masterRaw == null && identityToml == null) {
      return SovereignDocumentAdoption.refused;
    }

    // `createTemp` is mkdtemp: the directory arrives 0700, owned by this
    // process. Built by hand until now, and created with the ordinary call,
    // so its permissions were whatever the umask said — while what gets
    // written inside is `device_identity_sk.bin`, this device's signing key.
    // The renewal path had already been given the safer call; the other four
    // had not, which is the shape of a fix applied at one site instead of to
    // the operation.
    final stagingDir = createPrivateStagingDirectory(
      stagingBase,
      'xveil-idmerge',
    );
    final staging = stagingDir.path;
    try {
      // The merge happens on a COPY. A delegation that fails half way — a
      // document from another identity, a truncated transfer — must not leave
      // this device holding a document it cannot sign with, which would take it
      // off the network entirely.
      await materialiseSovereignIdentity(staging, stored);
      if (merge != null) {
        await merge(identityToml ?? '', staging, document);
      } else if (publicationTimeConfig != null) {
        final master = masterRaw == null ? null : base64.decode(masterRaw);
        try {
          await _adoptUsingPublicationTime(
            identityToml: identityToml,
            masterKey: master,
            allowAppend: true,
            staging: staging,
            document: document,
            configuration: publicationTimeConfig,
            lib: lib,
          );
        } finally {
          if (master != null) wipeSecretBytes(master);
        }
      } else {
        // ONE native call for both directions: append this device when the
        // incoming document does not name it, adopt when it does, and record
        // this device's own subkey index either way — the document's own
        // sig_key_idx names whichever device signed it.
        if (masterRaw != null) {
          final master = base64.decode(masterRaw);
          try {
            EmbeddedNode.adoptIdentityDocumentWithMaster(
              master,
              veilDir: staging,
              document: document,
              lib: lib,
            );
          } on StateError {
            // OUR master derives a DIFFERENT identity than the incoming
            // document — the exact shape of a device with its own identity
            // being linked INTO a family. The master cannot authorise that
            // join, but the document already names this device's key (the
            // ceremony partner delegated it), so the named adopt can: this
            // is the identity switch linking exists to perform. Without the
            // fallback a previously standalone device could never join.
            final toml = identityToml;
            if (toml == null) rethrow;
            EmbeddedNode.adoptIdentityDocumentNamed(
              toml,
              veilDir: staging,
              document: document,
              lib: lib,
            );
          } finally {
            wipeSecretBytes(master);
          }
        } else {
          final toml = identityToml!;
          try {
            EmbeddedNode.adoptIdentityDocument(
              toml,
              veilDir: staging,
              document: document,
              lib: lib,
            );
          } on StateError {
            // The config is a DEVICE key, not the master — true for every
            // linked device past the first. It cannot delegate anything, but
            // it can still take (and union with) a document whose authority
            // is internal: every subkey in it is master-signed. Without this
            // a linked device refuses every later document update.
            EmbeddedNode.adoptIdentityDocumentNamed(
              toml,
              veilDir: staging,
              document: document,
              lib: lib,
            );
          }
        }
      }
      final merged = await collectSovereignIdentity(staging);
      if (missingSovereignIdentityFiles(merged).isNotEmpty) {
        return SovereignDocumentAdoption.refused;
      }
      final encoded = encodeSovereignIdentity(merged);
      // Avoid rewriting an unchanged document, including a retry after the
      // storage commit completed.
      if (encoded == storedRaw) return SovereignDocumentAdoption.alreadyHeld;
      await writeSovereignMaterial(storage, encoded);
      devLog(
        () =>
            'xVeil[identity]: adopted a document from another device of this '
            'identity and added this one to it',
      );
      return SovereignDocumentAdoption.adopted;
    } on PublicationTimeUnavailable {
      rethrow;
    } on Object catch (e) {
      // A document from a DIFFERENT identity is refused natively, and that is
      // the common case here: it means the sender is not who the ceremony took
      // them for. Nothing has changed, so the device carries on as it was.
      devLog(() => 'xVeil[identity]: could not adopt that document: $e');
      return SovereignDocumentAdoption.refused;
    } finally {
      try {
        await _removeRuntimeStagingDirectory(stagingDir);
      } on FileSystemException {
        // Never created, or already gone.
      }
    }
  });

  /// Production boot: identity comes from the unlocked [storage] (mined +
  /// stored on first run), the node boots in-process via deferred-init and has
  /// its real config applied in memory — no `config.toml` on disk.
  ///
  /// [runtimeDirBase] is a BASE, not a directory to take over: this boot
  /// creates its own randomly-named child under it and owns only that. The
  /// configured value used to be treated as a finished directory that was
  /// `chmod`-ed on the way up and recursively deleted on the way down, so a
  /// `runtime_dir` of `/`, a home directory or a shared `/run` was
  /// re-permissioned and then emptied by a daemon that usually runs as root
  /// (audit C-02). [listenPort] is this instance's listener (give two
  /// instances on one host distinct ports).
  static Future<RealVeilStack> startDeniable({
    required Storage storage,
    required String runtimeDirBase,
    @visibleForTesting String? yggdrasilWorkerForTest,
    @visibleForTesting Future<int> Function(int)? meshInboundPortForTest,

    /// Where this space's rollback anchor is kept, OUTSIDE its container.
    ///
    /// Null means "do not anchor", and that is the whole of the decoy policy:
    /// hidden-volume's guide says to anchor the acknowledged space and never
    /// a decoy, because an anchor for a hidden space announces the space. The
    /// multi-identity path passes nothing here, so nothing outside a decoy's
    /// container ever records that it was opened (report8 M8-14).
    RollbackAnchorStore? rollbackAnchor,
    DynamicLibrary? lib,
    int listenPort = 9000,
    // P2P direct-session epic: bind the node's listener on all interfaces so
    // LAN contacts can dial the exchanged `tcp://<lan-ip>:<listenPort>`
    // endpoint. Gated by the caller on the P2P policy (never for an anonymous
    // posture, never when policy=denied) — a loopback-only node stays
    // undialable, which is the deniable default.
    bool lanListen = false,
    bool anonymous = false,
    bool lazyMining = false,
    List<BootstrapPeerCfg> bootstrapPeers = const [],
    // Optional post-connect set: activates app-bundled alternatives without
    // injecting them into the deferred reload config. Null reuses the config
    // set, which is the natural behaviour for headless callers.
    List<BootstrapPeerCfg>? runtimeBootstrapPeers,
    List<String> udpReflectors = const [],
    // Only explicit standalone deployments can opt into a shared verifier.
    // Normal app and daemon boots use Veil's per-holder leases.
    String operatorPublicationTime = '',
    String? obfs4Psk,
    ProxyRouting proxy = ProxyRouting.disabled,
    // Test/headless multi-node runs may host several embedded nodes in one
    // process. Give each one a distinct loopback-only metrics port; ordinary
    // app boots keep the established platform default.
    int? debugMetricsPort,
    // A RESTORE: the phrase names an identity that already exists, so this
    // device mints its own node key rather than taking the phrase's. See
    // [ensureNodeConfig].
    bool restoringIdentity = false,
    // First-run only (onboarding-phrase epic P2): when set and no node config
    // is stored yet, the identity is DERIVED from this master phrase instead
    // of mined at random — node_id becomes deterministic in the phrase, so
    // disaster recovery restores the same identity. Consumed once; the phrase
    // itself is never persisted (the derived [Identity] TOML goes into the
    // deniable container like the mined one always has).
    String? identityPhrase,
    // Whether this identity may reach the network through the SHARED seed
    // nodes. Null resolves it from THIS identity's own space — the [storage]
    // this boot already holds open — which is what makes the opt-out impossible
    // for a caller to forget. Callers that resolved it themselves (both app
    // boot paths, which need the same answer to build the peer list) pass it in
    // rather than reading twice; the daemon passes what its config file said,
    // or null when the file did not say; tests pass it explicitly.
    //
    // Resolved from the SPACE and not from a preference: the preference store is
    // one file per app profile, so a decoy master — another space in the same
    // container — used to inherit the real identity's answer from it, and two
    // identities online at once could not disagree at all.
    //
    // It is NOT enough to hand over an empty peer list — see
    // [EmbeddedNode.withBuiltinSeedPolicy] for the compiled-in seeds the node
    // would otherwise dial entirely on its own.
    bool? useBundledSeeds,
    List<String>? meetingPoints,
    String? meetingPolicy,
  }) async {
    // The SPACE alone, with no preference behind it. This runs inside the
    // headless daemon too, which has no app profile and therefore no preference
    // to read or migrate from; the one-time migration off the profile
    // preference belongs to the app and happens above, in `planIdentitySeeds`,
    // which is why both app boot paths pass the answer in.
    final seedsAllowed =
        useBundledSeeds ??
        await bundledSeedsAllowedFromSpace(
          storage,
          ifUnanswered: kBundledSeedsDefault,
        );
    // Read here rather than passed in: unlike the seeds answer this one has no
    // profile-preference history to migrate from, so the space is the only
    // source and the daemon resolves it exactly as the app does.
    final serveDht = await dhtParticipationEffective(storage);
    // AND THE MEETING POINTS, on the same rule and for the same reason. Only
    // `useBundledSeeds` was resolved here, so a daemon booting an identity
    // whose owner had turned meeting points off — or pinned a subset, or asked
    // for `always` — passed null for both and the composer left veil's own
    // `all`/`fallback` in place. An explicit privacy choice made in the app
    // was silently widened by opening the same store without a GUI
    // (report21 X21-H1). A caller that already resolved them passes them in;
    // null asks the identity's own space, which is what makes the opt-out
    // impossible for a caller to forget.
    final storedPoints =
        meetingPoints ??
        await _meetingPointsForBoot(storage, automaticDiscovery: seedsAllowed);
    final policy = meetingPolicy ?? await meetingPolicyInSpace(storage);
    final rendezvous = await rendezvousSettingsInSpace(storage);
    final points = rendezvousMeetingPoints(storedPoints, rendezvous);
    // Time each phase so the log pinpoints where a slow boot/switch goes (the
    // boot is mining-free when the identity already exists, so a slow switch is
    // the node bind/connect, not PoW). Zero-cost diagnostic; reads at a glance.
    final sw = Stopwatch()..start();
    int lap() {
      final ms = sw.elapsedMilliseconds;
      sw.reset();
      return ms;
    }

    // 1. Load this identity's node config, or derive/mine + store it on
    // first run.
    final identityToml = await ensureNodeConfig(
      storage,
      identityPhrase: identityPhrase,
      restoringIdentity: restoringIdentity,
      lib: lib,
    );
    devLog(
      () =>
          'xVeil[deniable]: identity ready (${identityToml.length} B) '
          '[+${lap()}ms config]',
    );

    // Storage time belongs to a single authenticated replica grant. Never
    // resolve build-time witness pins here, even when discovery is enabled.
    final routes = publicationRoutesForBoot(
      anonymous: anonymous,
      operatorRoutes: operatorPublicationTime,
    );
    // The sovereign material rides alongside the config: provisioned once from
    // the phrase, stored in the container, laid out into the runtime directory
    // below. Null means "no master behind this identity" (a mined one) or "not
    // provisioned" (everything already in the field) — both boot as before.
    final sovereign = await ensureSovereignIdentity(
      storage,
      stagingBase: runtimeDirBase,
      identityPhrase: identityPhrase,
      lib: lib,
      restoringIdentity: restoringIdentity,
      publicationTimeConfig: routes.isNotEmpty ? routes : null,
    );

    // 2. Ephemeral, identity-free runtime endpoints, in a directory this boot
    // CREATES under the configured base and owns outright (audit C-02).
    // 2b. Read the stored ratchet sessions NOW, while the only thing that can
    // fail is a container read. They have to be back inside veil before the
    // node can be handed a frame, and the import itself is a synchronous FFI
    // call in the middle of the boot — so the async half is done first, here.
    final storedRatchet = await loadStoredRatchetStates(storage);
    final storedPeerAuthorization = await storage.loadPeerAuthorization();

    listenPort = await firstFreeListenPort(listenPort, lanListen: lanListen);
    final lease = await RuntimeDirLease.acquire(runtimeDirBase);
    // From here on this process says, on a timer, that the directory is still
    // in use. A sibling launch that cannot ask the OS whether our pid is alive
    // reads that instead of guessing from whatever I/O happened to touch the
    // tree — and an idle instance does none (report12 X-M11).
    lease.startHeartbeat();
    EmbeddedNodeController? bootController;
    MlKemEpochCheckpoint? bootEpochCheckpoint;
    EmbeddedYggdrasil? mesh;
    try {
      final worker = const bool.fromEnvironment('dart.vm.product')
          ? await EmbeddedYggdrasil.bundledWorker()
          : yggdrasilWorkerForTest ?? await EmbeddedYggdrasil.bundledWorker();
      final scope = rememberedPeerScope(rendezvous);
      final hints = <(String, int)>[];
      if (scope != null &&
          EmbeddedYggdrasil.automatic &&
          worker != null &&
          !anonymous &&
          (points == null || points.contains('dht_bit_torrent'))) {
        try {
          for (final s in await MainlineSeeds.read(storage, scope)) {
            final parts = s.split(':');
            if (parts.length == 2) hints.add((parts[0], int.parse(parts[1])));
          }
        } catch (_) {
          /* Optional bootstrap hints. */
        }
      }
      mesh = await EmbeddedYggdrasil.start(
        mainlineSeeds: hints,
        profile: storage,
        anonymous: anonymous,
        lanListen: lanListen,
        executable: worker,
        allowMainline: points == null || points.contains('dht_bit_torrent'),
        inboundPortForTest: meshInboundPortForTest,
      );
      return await _startDeniableIn(
        workerPresent: worker != null,
        mesh: mesh,
        rollbackAnchor: rollbackAnchor,
        lease,
        identityToml: identityToml,
        publicationRoutes: routes,
        sovereign: sovereign,
        storage: storage,
        storedRatchet: storedRatchet,
        storedPeerAuthorization: storedPeerAuthorization,
        lap: lap,
        lib: lib,
        listenPort: listenPort,
        ownController: (controller) => bootController = controller,
        ownEpochCheckpoint: (checkpoint) => bootEpochCheckpoint = checkpoint,
        lanListen: lanListen,
        anonymous: anonymous,
        lazyMining: lazyMining,
        bootstrapPeers: bootstrapPeers,
        runtimeBootstrapPeers: runtimeBootstrapPeers,
        udpReflectors: udpReflectors,
        obfs4Psk: obfs4Psk,
        proxy: proxy,
        debugMetricsPort: debugMetricsPort,
        useBundledSeeds: seedsAllowed,
        meetingPoints: points,
        meetingPolicy: policy,
        rendezvous: rendezvous,
        serveDht: serveDht,
      );
    } catch (error, stack) {
      await runCleanupLegs('veil-stack-boot', [
        ('embedded Yggdrasil', () async => mesh?.close()),
        ('mailbox epoch checkpoint', () async => bootEpochCheckpoint?.close()),
      ]);
      final controller = bootController;
      if (controller?.lastStopWasAbandoned == true) {
        devLog(
          () => 'xVeil[node]: failed boot still owns its runtime directory',
        );
        Error.throwWithStackTrace(
          StateError('$error. Native node shutdown could not be confirmed.'),
          stack,
        );
      }

      Future<void> releaseLease() async {
        await runCleanupLegs('veil-stack-boot', [
          ('runtime dir', () async => lease.release()),
        ]);
      }

      final configuring = controller?.pendingConfiguration;
      if (configuring == null) {
        await releaseLease();
      } else {
        // The worker still knows the admin endpoint. Keep its exact lease
        // until the original request settles, without delaying the failure.
        unawaited(configuring.then((_) => releaseLease()));
      }
      rethrow;
    }
  }

  /// The rest of [startDeniable], once the runtime directory is OURS.
  ///
  /// Split out so one `try` can own the release of that directory: a boot that
  /// throws half way used to leave the sockets dir behind with nothing left to
  /// come back for it.
  static Future<RealVeilStack> _startDeniableIn(
    RuntimeDirLease lease, {

    /// See [startDeniable]. Null means this space is not anchored.
    required RollbackAnchorStore? rollbackAnchor,
    required String identityToml,
    required String publicationRoutes,
    required Map<String, Uint8List>? sovereign,
    required Storage storage,
    required List<RatchetStateEntry> storedRatchet,
    required List<PeerAuthorizationEntry> storedPeerAuthorization,
    required int Function() lap,
    required DynamicLibrary? lib,
    required int listenPort,
    required bool workerPresent,
    required EmbeddedYggdrasil? mesh,
    required void Function(EmbeddedNodeController) ownController,
    required void Function(MlKemEpochCheckpoint) ownEpochCheckpoint,
    required bool lanListen,
    required bool anonymous,
    required bool lazyMining,
    required List<BootstrapPeerCfg> bootstrapPeers,
    required List<BootstrapPeerCfg>? runtimeBootstrapPeers,
    required List<String> udpReflectors,
    required String? obfs4Psk,
    required ProxyRouting proxy,
    required int? debugMetricsPort,
    required bool useBundledSeeds,
    List<String>? meetingPoints,
    String? meetingPolicy,
    RendezvousSettings? rendezvous,
    required bool serveDht,
  }) async {
    final runtimeDir = lease.path;
    final endpoints = localEndpointPlanFor(
      Platform.operatingSystem,
      runtimeDir: runtimeDir,
    );
    final ipcSock = endpoints.ipcSocket(runtimeDir);
    final ipcEndpoint = endpoints.ipcEndpoint(runtimeDir);
    final adminEndpoint = endpoints.adminEndpoint(runtimeDir);
    // Direct peer sessions use QUIC even on a LAN. Besides authenticating and
    // encrypting the listener transport, this makes QUIC DATAGRAM available
    // to real-time media; TCP remains supported when dialing older peers.
    const listenScheme = 'quic';
    final listen = lanListen
        ? '$listenScheme://0.0.0.0:$listenPort'
        : '$listenScheme://127.0.0.1:$listenPort';

    // Filled by the starter below. Kept so a document merged AFTER the boot
    // can be handed to the running node — see [refreshSovereignIdentity].
    EmbeddedNode? embeddedNode;
    MlKemEpochCheckpoint? mlkemEpochCheckpoint;
    final publicationTimeCheckpoint =
        sovereign != null && !anonymous && publicationRoutes.isNotEmpty
        ? await PublicationTimeCheckpoint.restore(runtimeDir, storage)
        : null;

    // This device's sovereign identity, laid out BEFORE the node starts: the
    // runtime reads `identity_document.bin` from its `veil_dir` exactly once,
    // at construction, and silently builds a degenerate document when the file
    // is not there yet. Late is the same as absent.
    if (sovereign != null) {
      await materialiseSovereignIdentity(runtimeDir, sovereign);
      final deviceKey = sovereign[kDeviceIdentitySkFile];
      if (deviceKey != null) {
        mlkemEpochCheckpoint = await MlKemEpochCheckpoint.open(
          runtimeDir,
          storage,
          deviceKey,
          confirmed: publicationTimeCheckpoint != null,
          holderScoped: publicationTimeCheckpoint == null,
        );
        ownEpochCheckpoint(mlkemEpochCheckpoint);
      }
      devLog(
        () =>
            'xVeil[deniable]: sovereign identity laid out '
            '(${sovereign.length} files) — node_id is the master, this device '
            'has its own key',
      );
    }

    // Deployment-wide obfs4 PSK (networks that pin a shared anti-probe key):
    // drop it in the runtime dir and reference it from the config. Identity-free
    // and ephemeral, so it lives alongside the sockets (never in the container).
    String? obfs4PskFile;
    if (obfs4Psk != null && obfs4Psk.isNotEmpty) {
      obfs4PskFile = '$runtimeDir/obfs4_psk.b64';
      await File(obfs4PskFile).writeAsString(obfs4Psk);
    }

    // 3. Compose a full, bootable config (identity + runtime) in memory.
    // INVARIANT: `anonymous` here MUST match the value passed to startDeferred
    // below. veil pins [anonymity] from the STUB boot config; the applied config
    // is a reload that does not re-apply it but DOES warn `config.anonymity.
    // reload_ignored` if its [anonymity] differs from the boot state. Keeping the
    // applied config's anonymity consistent with the stub's avoids that warning.
    final nodeLogFile = debugNodeLogPath();
    var fullConfig = EmbeddedNode.composeConfig(
      identityToml: identityToml,
      listenTransport: listen,
      ipcSocket: ipcEndpoint,
      adminSocket: adminEndpoint,
      lib: lib,
      anonymous: anonymous,
      lazyMining: lazyMining,
      bootstrapPeers: bootstrapPeers,
      udpReflectors: udpReflectors,
      obfs4PskFile: obfs4PskFile,
      proxy: proxy,
      useBundledSeeds: useBundledSeeds,
      meetingPoints: meetingPoints,
      // Dropped here even on the path that carried it this far: the all-online
      // boot passed both to the stack and only the points reached the config,
      // so `always` silently stayed `fallback`.
      meetingPolicy: meetingPolicy,
      // Only when there IS material: naming a directory that holds no document
      // changes nothing for the node, but it would move the ML-KEM key and the
      // persisted name claims of every existing identity out of the place veil
      // has always kept them.
      identityDir: sovereign == null ? null : runtimeDir,
      serveDht: serveDht,
      // Debug builds only, and null in every other: the node's own log, beside
      // the app's, so a person hitting a crash has both halves in one folder
      // and needs no instruction beyond "next to the exe".
      logFile: nodeLogFile,
    );
    if (rendezvous != null) {
      fullConfig = rendezvous.applyToToml(fullConfig);
    }
    if (!anonymous) {
      fullConfig = withPublicationTime(fullConfig, publicationRoutes);
    }
    final yggdrasilListener =
        mesh?.listener ??
        await YggdrasilListener.discover(
          anonymous: anonymous,
          lanListen: lanListen,
          port: listenPort,
          setting: () => EmbeddedYggdrasil.systemPermission(
            storage,
            workerPresent: workerPresent,
          ),
          profile: storage,
        );
    if (yggdrasilListener != null) fullConfig += yggdrasilListener.config;
    // THE ADDRESSES THIS DEVICE REACHED BEFORE.
    //
    // Read from the container, which is the only place that survives a
    // restart: the runtime keeps its peer table in memory and the config it
    // boots from is composed fresh, so without this every launch started from
    // nothing and paid the whole discovery round again — worst of all for a
    // client that came up while the seeds it knows were between announce
    // windows.
    //
    // Places to look, not vouched-for peers: they carry no key and the node
    // dials them exactly as it dials a rendezvous find.
    final rememberedScope = rememberedPeerScope(rendezvous);
    final mainlineEnabled =
        meetingPoints == null || meetingPoints.contains('dht_bit_torrent');
    final mainline = mainlineEnabled
        ? await MainlineCheckpoint.open(storage, rememberedScope)
        : null;
    try {
      final remembered = rememberedScope == null
          ? const <RememberedPeer>[]
          : await readRememberedPeers(storage, scope: rememberedScope);
      if (remembered.isNotEmpty) {
        fullConfig = EmbeddedNode.withRememberedPeers(fullConfig, [
          for (final peer in remembered) peer.transport,
        ]);
        devLog(
          () =>
              'xVeil[deniable]: ${remembered.length} remembered peer(s) go '
              'into this boot',
        );
      }
    } catch (e) {
      devLog(() => 'xVeil[deniable]: could not read remembered peers: $e');
    }

    // Debug stands only: loopback Prometheus metrics for the embedded node,
    // the per-node twin of a relay's [metrics] endpoint. Never binds a
    // non-loopback interface.
    if (debugMetricsWanted(
      debugBuild: kXVeilDebugBuild,
      metricsDefine: kXVeilDebugMetricsDefine,
      hookDefine: kXVeilDebugHookDefine,
    )) {
      fullConfig = EmbeddedNode.withDebugMetrics(
        fullConfig,
        debugMetricsPort ??
            ((Platform.isAndroid || Platform.isIOS) ? 39998 : 39997),
      );
    }
    if (proxy.isActive) {
      // Proxy services spawn from the APPLIED config (spawn_all_services runs on
      // apply-config reload too), so unlike [anonymity] this needs no stub
      // boot-arming — the composed config above carries the [proxy.*] sections.
      devLog(
        () =>
            'xVeil[deniable]: traffic routing — socks5=${proxy.socks5Active} '
            'exit=${proxy.exitEnabled}',
      );
    }
    if (bootstrapPeers.isNotEmpty) {
      devLog(
        () =>
            'xVeil[deniable]: dialing ${bootstrapPeers.length} '
            'bootstrap peer(s) from config',
      );
    }
    if (anonymous) {
      // Anonymity must be armed at BOOT (passed to startDeferred below), not via
      // applyConfig: veil pins `[anonymity]` at node start and a reload does not
      // re-apply it. The onion descriptor is sealed against the LIVE identity, so
      // arming the stub anonymous + applying the real identity makes the node
      // onion-reachable under its real identity (the throwaway stub identity is
      // never published — publish is periodic, not at boot). See
      // veil build_stub_config_with_ephemeral_identity / veil_node_start_deferred.
      devLog(
        () =>
            'xVeil[deniable]: anonymous routing — arming onion at boot '
            '(resolves to the real identity after apply-config)',
      );
    }
    devLog(
      () =>
          'xVeil[deniable]: composed config [+${lap()}ms], '
          'booting deferred @ $adminEndpoint',
    );

    // 4. Boot deferred (anonymity armed in the stub when requested), then apply
    // the real config IN MEMORY (no file) to promote the real identity.
    //
    // The first thing the node does is ignore this config. `startDeferred`
    // boots from a stub built on the native side
    // (`veil-cfg/src/store.rs::build_stub_config_with_ephemeral_identity`),
    // which is `Config::default()` plus a fixed throwaway identity — so it
    // carries no `[[bootstrap_peers]]` and no `obfs4_psk_file`, and there is no
    // way to hand it any: `veil_node_start_deferred(sock, len, anonymous, err)`
    // takes no config.
    //
    // That used to mean the boot dialled the network on its own. The stub met
    // veil's `builtin_seed_policy = "auto"` condition — neither `peers` nor
    // `[[bootstrap_peers]]` set — so every start logged
    // `dialing 4 entry point(s): 0 configured + 4 builtin seed(s)` and opened
    // connectors to the compiled-in production seeds, seconds before this
    // config had been applied and therefore before anything had consulted the
    // shared-seed setting at all. An identity that DECLINED them still touched
    // those hosts once per start, on the app and on the daemon alike, and
    // `useBundledSeeds` — which only ever reached [composeConfig] below — could
    // not have stopped it.
    //
    // The stub now sets `builtin_seed_policy = "never"`: a deferred boot
    // reaches nothing, and the network arrives with the config that was asked
    // about. Nothing is lost for an identity that KEPT the seeds — apply-config
    // is a full reload, so veil re-runs its bootstrap task against the config
    // below and splices the same seeds in there, over connectors that outlive
    // the boot. Pinned on the veil side by `deferred_stub_boot_dials_no_builtin
    // _seed` and `the_applied_config_is_what_puts_a_deferred_node_on_the_
    // network`, and from here by the deferred-stub gate in
    // `test/bundled_seeds_match_builtin_test.dart` — this app cannot observe
    // the stub at runtime, so a submodule bump is the way it would come back.
    final controller = EmbeddedNodeController(
      appSocketPath: ipcSock,
      starter: () {
        final timer = Stopwatch()..start();
        final node = embeddedNode = EmbeddedNode.startDeferred(
          adminEndpoint,
          anonymous: anonymous,
          logFile: nodeLogFile,
          lib: lib,
        );
        devLog(
          () => 'xVeil[deniable]: startDeferred +${timer.elapsedMilliseconds}ms',
        );
        return node;
      },
      configure: (node) async {
        // The controller already owns the handle. Native may wait for the
        // admin socket, so keep that wait off the app isolate.
        final timer = Stopwatch()..start();
        final contacts = mainline?.initial;
        if (contacts != null) node.restoreMainlineContacts(contacts);
        final configured = !anonymous &&
                mainlineEnabled &&
                rememberedScope != null &&
                node.supportsMainlineContacts
            ? await MainlineSeeds.compose(fullConfig, storage, rememberedScope)
            : fullConfig;
        await node.applyConfigAsync(configured);
        devLog(
          () => 'xVeil[deniable]: applyConfig +${timer.elapsedMilliseconds}ms',
        );
      },
    );
    ownController(controller);
    await controller.start();
    // This lap is the suspect for a slow switch: startDeferred + applyConfig
    // (admin bind/connect) + the readiness poll. A large value here with a
    // mining-free identity points at a port-bind stall, not PoW.
    devLog(
      () =>
          'xVeil[deniable]: controller phase=${controller.current.phase}'
          ' msg=${controller.current.message} [+${lap()}ms boot+connect]',
    );
    if (controller.current.phase != NodePhase.connected) {
      // STOP IT (audit XV-04). Failing the readiness check used to throw and
      // leave the node RUNNING: it kept the admin socket, the IPC socket and
      // the listen port, with no reference left to shut it down. The next boot
      // then found the port taken and failed for a reason that had nothing to
      // do with why the first one had not connected.
      //
      // Through a leg so a throw out of `stop()` cannot swallow the diagnosis
      // below — the phase and message are the only record of WHY the node did
      // not come up (audit XV-12).
      //
      // The evidence is read BEFORE that cleanup, and this order is the whole
      // point: stopping the node takes the runtime directory with it, and the
      // runtime directory is the only thing that distinguishes "the node never
      // bound anything" from "the node bound and this app never reached it".
      // Collected after the cleanup, it would always describe an empty
      // directory.
      final why = describeBootFailure(
        phase: controller.current.phase,
        message: controller.current.message,
        runtimeDirEntries: _runtimeDirEntries(runtimeDir),
        hadObfs4Psk: obfs4Psk != null && obfs4Psk.isNotEmpty,
      );
      await runCleanupLegs('veil-stack-boot', [
        ('controller', controller.stop),
      ]);
      throw StateError('deniable node did not connect: $why');
    }

    // 4b. Hand the stored ratchet sessions back to veil, before ANY of this
    // app's traffic starts.
    //
    // This is the earliest point it can happen, and the reason is a type: the
    // ratchet FFI takes a `VeilHandle` — an IPC client connection — and the
    // node handle from `startDeferred` is a different one the handle table
    // refuses. `veil_connect` cannot run until the node's IPC socket answers,
    // which is exactly what the readiness poll above just waited for. So the
    // import lands here, ahead of the transport, ahead of seed registration and
    // ahead of the invite.
    //
    // What that leaves open is honest to state: the node has been on the
    // network for the length of the readiness poll, and a frame arriving in
    // that window is for a conversation not yet restored. It cannot be opened,
    // and unlike a lost packet the sender has already advanced its chain, so
    // nothing re-sends it in a readable form. Closing that window needs the
    // import to happen inside veil's own boot, not from out here.
    final RatchetStateHandle? ratchetState;
    try {
      ratchetState = FfiRatchetStateHandle.connect(ipcSock, lib: lib);
    } catch (e) {
      await runCleanupLegs('veil-stack-boot', [
        ('controller', controller.stop),
      ]);
      rethrow;
    }
    PeerAuthorizationPersistence? peerAuthorization;
    try {
      final rejected = importRatchetStates(ratchetState, storedRatchet);
      // Whatever veil would not take can never open a frame again, so the
      // records go rather than being re-read on every launch forever.
      await dropRejectedRatchetStates(storage, rejected);
      // Before ANY of this app's traffic starts, and right after the states
      // are back: step every conversation past the send indices its last
      // reservation allowed (report12 X-H5). A state whose write never landed
      // is behind what was already published from it, and without this the
      // next send re-derives a key and nonce that a frame on the wire already
      // used. Keys burned here were never emitted, so the peer sees a gap its
      // skipped-key window absorbs.
      if (ratchetState != null) {
        // Before that step, ask whether this container is the one we left.
        //
        // The reservations live INSIDE it, next to the ratchet state they
        // guard, so an older copy put in place restores both and the step
        // below would fast-forward to a position this device has already
        // spent — re-deriving a key and nonce that are on the wire. The
        // anchor is the only thing outside the container that remembers
        // (report8 M8-14).
        // Attach FIRST, so the anchor keeps moving after this check: every
        // later reservation advances it through the storage handle, and an
        // anchor that only ever names the boot commit protects nothing past
        // the boot (report22 XV-RA1).
        if (rollbackAnchor != null && storage is HiddenVolumeStorage) {
          storage.attachRollbackAnchor(rollbackAnchor);
        }
        final verdict = await checkContainerAgainstAnchor(
          storage: storage is RollbackAnchorReader
              ? storage as RollbackAnchorReader
              : null,
          anchor: rollbackAnchor,
          reserveAhead: RatchetPersistence.reserveAhead,
        );
        await recoverReservedSendPositions(
          ratchetState,
          storage,
          extraBurn: verdict.lostSendPositions,
        );
        if (verdict.isSuspicious) {
          devLog(
            () =>
                'xVeil[storage]: container ${verdict.verdict.name} — '
                'burning ${verdict.lostSendPositions} send position(s) that '
                'the missing commits may already have spent; the anchor is '
                'KEPT, so the next launch still sees this',
          );
        }
        if (verdict.anchorNotRecorded) {
          devLog(
            () =>
                'xVeil[storage]: the rollback anchor could not be written — '
                'a restore may go unnoticed until it can be',
          );
        }
      }
      // Age out conversations nobody ever answered, now that the store is
      // whole. veil sweeps by itself only when the store hits its ceiling, so
      // a device that was flooded once would otherwise carry the wreckage in
      // memory until something else needed the room — and would import it back
      // at every launch besides. Here is the one moment per run when the store
      // is known-complete and no traffic has touched it yet.
      //
      // Memory is reclaimed on this line; the stored bytes go with the next
      // flush, which is what the marks veil leaves behind are for. Only
      // conversations this device has never sent on are eligible — aging out
      // one that has carried traffic would wedge both ends for good, since the
      // peer cannot restart its copy from anything on the wire.
      final aged = ratchetState?.expire() ?? 0;
      if (aged > 0) {
        devLog(
          () => 'xVeil[ratchet]: aged out $aged unanswered conversation(s)',
        );
      }
      if (ratchetState is PeerAuthorizationStateHandle) {
        peerAuthorization = PeerAuthorizationPersistence(
          native: ratchetState as PeerAuthorizationStateHandle,
          storage: storage,
        );
        peerAuthorization.restore(storedPeerAuthorization);
        await peerAuthorization.flush();
        // Seed registration can already resolve peer documents. Keep host
        // checkpoints running during the rest of boot too, so those native
        // tasks can obtain their durability ACK before their resolve timeout.
        peerAuthorization.start();
      } else if (storedPeerAuthorization.isNotEmpty) {
        throw StateError('Native peer authorization restore is unavailable');
      }
    } catch (_) {
      await runCleanupLegs('veil-stack-boot', [
        (
          'peer authorization checkpoint',
          () async => peerAuthorization?.close(),
        ),
        ('ratchet handle', () async => ratchetState?.close()),
        ('controller', controller.stop),
      ]);
      rethrow;
    }

    // 5. Connect the transport, then ask the running node for its own invite.
    final VeilFlutterTransport transport;
    try {
      transport = await VeilFlutterTransport.connect(ipcSock);
    } catch (e) {
      await runCleanupLegs('veil-stack-boot', [
        (
          'peer authorization checkpoint',
          () async => peerAuthorization?.close(),
        ),
        ('ratchet handle', () async => ratchetState?.close()),
        ('controller', controller.stop),
      ]);
      rethrow;
    }
    // Everything past here owns TWO resources — the node and the transport —
    // and every step can throw (audit XV-04). Unwound in reverse order on the
    // way out, so a failure here cannot leave a live node behind the way the
    // readiness check used to.
    try {
      mesh?.watchNetwork(transport.networkAttachments);
      transport.embeddedMeshDial = mesh?.forDial;
      transport.embeddedMeshTransport = mesh?.describeTransport;
      return await _finishDeniableBoot(
        mesh: mesh,
        storage: storage,
        rememberedScope: rememberedScope,
        mainline: mainline,
        controller: controller,
        transport: transport,
        runtimeBootstrapPeers: runtimeBootstrapPeers,
        bootstrapPeers: bootstrapPeers,
        runtimeLease: lease,
        listenPort: listenPort,
        lanListen: lanListen,
        yggdrasilListener: yggdrasilListener,
        listenScheme: listenScheme,
        anonymous: anonymous,
        ratchetState: ratchetState,
        peerAuthorization: peerAuthorization,
        mlkemEpochCheckpoint: mlkemEpochCheckpoint,
        publicationTimeCheckpoint: publicationTimeCheckpoint,
        publicationRoutes: publicationRoutes,
        masterConfig: await storage.getSetting(kMasterConfigSetting),
        sovereignDocument: sovereign?[kIdentityDocumentFile],
        lib: lib,
        embeddedNode: embeddedNode,
        identityDir: sovereign == null ? null : runtimeDir,
      );
    } catch (_) {
      // INDEPENDENT legs. Chained, a throw from `transport.dispose()` skipped
      // `controller.stop()` and left the node running with its admin socket,
      // its IPC socket and its listen port held, and no handle left to stop it
      // — the very thing the readiness check above was fixed for, reappearing
      // one step later (audit XV-12). Cleanup errors are swallowed in favour
      // of whatever failed the boot; that is the error the caller needs.
      await runCleanupLegs('veil-stack-boot', [
        ('transport', transport.dispose),
        (
          'peer authorization checkpoint',
          () async => peerAuthorization?.close(),
        ),
        ('ratchet handle', () async => ratchetState?.close()),
        ('controller', controller.stop),
      ]);
      rethrow;
    }
  }

  /// The tail of [startDeniable]: register seeds, mint the invite, assemble the
  /// stack. Split out so ONE `try` can own the unwind for all of it.
  static Future<RealVeilStack> _finishDeniableBoot({
    // Only so the finished stack can start writing down what it is in session
    // with: the container is the one place that survives a restart.
    required Storage storage,
    required String? rememberedScope,
    required MainlineCheckpoint? mainline,
    required NodeController controller,
    required VeilFlutterTransport transport,
    required List<BootstrapPeerCfg>? runtimeBootstrapPeers,
    required List<BootstrapPeerCfg> bootstrapPeers,
    required RuntimeDirLease runtimeLease,
    required int listenPort,
    required bool lanListen,
    required EmbeddedYggdrasil? mesh,
    required YggdrasilListener? yggdrasilListener,
    required String listenScheme,
    required bool anonymous,
    required RatchetStateHandle? ratchetState,
    required PeerAuthorizationPersistence? peerAuthorization,
    required MlKemEpochCheckpoint? mlkemEpochCheckpoint,
    required PublicationTimeCheckpoint? publicationTimeCheckpoint,
    required String publicationRoutes,
    // Where the master's key and nonce live on a device that boots on a key of
    // its own. Null on every identity that boots on the phrase's own key.
    required String? masterConfig,

    /// This identity's signed document, when it has one.
    ///
    /// The invite's key comes from HERE in preference to anything else: the
    /// document is what the network was told, and the address a contact
    /// derives is `BLAKE3(key in the invite)`.
    required Uint8List? sovereignDocument,

    /// The explicit library handle, when the caller has one (tests). Null lets
    /// the binding resolve it the way every other call in this file does.
    DynamicLibrary? lib,
    // The two things a post-boot document merge needs to reach the running
    // node — see [refreshSovereignIdentity]. Null on the paths that have no
    // in-process node or no sovereign material.
    required EmbeddedNode? embeddedNode,
    required String? identityDir,
  }) async {
    if (ratchetState is FfiRatchetStateHandle) {
      ratchetState.bindPeerAuthorizationEvents(
        transport.peerAuthorizationChanges,
      );
    }
    final seedsToRegister = runtimeBootstrapPeers ?? bootstrapPeers;
    final registeredSeeds = await registerRuntimeBootstrapPeers(
      seedsToRegister,
      transport.joinP2PEndpoint,
    );
    if (seedsToRegister.isNotEmpty) {
      devLog(
        () =>
            'xVeil[bootstrap]: runtime seeds registered '
            '$registeredSeeds/${seedsToRegister.length}',
      );
    }
    // IDENTITY-ONLY invite: the deniable node binds its listener on loopback
    // (or the 0.0.0.0 wildcard when [lanListen]), so the invite's advertise
    // address is never a URI a remote contact could meaningfully dial. Strip
    // it — peers reach this node by node_id over the rendezvous network, not
    // by dialing an address. Real direct-dial endpoints (LAN ip:port) travel
    // separately over the E2E contact channel with mutual P2P consent — see
    // P2PEndpointService — never inside the shareable invite.
    final veilInvite = BootstrapInvite.parse(await transport.createInvite());
    mesh?.bindDevice(veilInvite.nodeId);
    // A device running on a key of its OWN must not hand that key out. The
    // address a contact writes down is the hash of the key in the invite, and
    // this device collects mail under the IDENTITY's address — so its own key
    // would have contacts addressing somewhere nobody listens. The master's key
    // and nonce were mined and kept at restore for exactly this.
    //
    // Absent for every identity that boots on the phrase's own key, which is
    // every one in the field: there the node's invite already names the
    // identity, and this falls through to it unchanged.
    // THE DOCUMENT FIRST, because it is the only source that agrees with the
    // address this identity actually collects mail at.
    //
    // A contact derives the address as BLAKE3 of the key in the invite. For a
    // CLASSIC identity every source agrees: the master IS the 32-byte Ed25519
    // key, so the node config, the master config and the document all give the
    // same bytes. For a HYBRID identity the master is 929 bytes and none of the
    // config sources can express it — the master config holds the Ed25519 half
    // and a CREATED identity has no master config at all, so the invite fell
    // through to this DEVICE's own key. Measured on one identity: contacts sent
    // to e794a118…, the mailbox was registered at d7a78850… Nothing listens at
    // the first, and nothing said so.
    ({int algo, Uint8List publicKey})? documentMaster;
    Uint8List? documentAddress;
    if (sovereignDocument != null) {
      try {
        documentMaster = EmbeddedNode.identityDocumentMaster(
          sovereignDocument,
          lib: lib,
        );
        documentAddress = EmbeddedNode.identityDocumentNodeId(
          sovereignDocument,
          lib: lib,
        );
      } on Object catch (e) {
        devLog(() => 'xVeil[identity]: unreadable document address: $e');
        throw const IdentityMaterialUnavailable();
      }
    }
    // A separate master configuration without the document does not prove
    // that peers can reach this device under the master's address.
    final masterFields = masterConfig == null
        ? null
        : identityConfigFields(masterConfig);
    if (documentMaster == null &&
        masterConfig != null &&
        (masterFields == null ||
            !_sameBytes(masterFields.publicKey, veilInvite.publicKey))) {
      throw const IdentityMaterialUnavailable();
    }
    final invite = BootstrapInvite(
      publicKey:
          documentMaster?.publicKey ??
          masterFields?.publicKey ??
          veilInvite.publicKey,
      // NO NONCE for a document-named invite, and that is honest rather than
      // lazy: the nonce is the anti-sybil proof-of-work over the key beside it,
      // and there is no such proof over a master — the document carries none.
      // Pairing a master key with a node's nonce would put two things in one
      // string that do not belong together, which is the shape that produced
      // this defect in the first place. Nothing redeems a nonce on an
      // identity-only invite: `addContact` returns before veil ever sees it.
      nonce: documentMaster != null
          ? Uint8List(0)
          : (masterFields?.nonce ?? veilInvite.nonce),
      algo: documentMaster != null
          ? sovereignMasterAlgoName(documentMaster.algo)
          : (masterFields?.algo ?? veilInvite.algo),
      transport: null,
    );
    if (documentAddress != null &&
        !_sameBytes(documentAddress, invite.nodeId.bytes)) {
      throw const IdentityMaterialUnavailable();
    }
    // All consumers (including headless and all-online sessions) get the same
    // answer before the stack escapes boot. Null is a confirmed standalone
    // identity, not a failed read. Expired documents still name the identity.
    transport.identityAddress = documentAddress;
    devLog(() => 'xVeil[deniable]: connected + identity-only invite ready');

    if (!anonymous && publicationRoutes.isNotEmpty) {
      await embeddedNode?.startPublicationVerificationClock();
    }

    final built = RealVeilStack._(
      controller: controller,
      transport: transport,
      myInvite: invite,
      runtimeLease: runtimeLease,
      listenPort: listenPort,
      lanListen: lanListen,
      yggdrasilListener: yggdrasilListener,
      embeddedYggdrasil: mesh,
      yggdrasilContactInvite: yggdrasilListener?.invitationFor(invite, veilInvite),
      listenScheme: listenScheme,
      allowsDirectPublicationTime: !anonymous && publicationRoutes.isNotEmpty,
      publicationRoutes: publicationRoutes,
      ratchetState: ratchetState,
      peerAuthorization: peerAuthorization,
      mlkemEpochCheckpoint: mlkemEpochCheckpoint,
      publicationTimeCheckpoint: publicationTimeCheckpoint,
      embeddedNode: embeddedNode,
      identityDir: identityDir,
      deviceSigningPublicKey: veilInvite.publicKey,
      registeredSeeds: seedsToRegister,
      joinEndpoint: transport.joinP2PEndpoint,
    );
    await yggdrasilListener?.rememberPort(storage);
    await publicationTimeCheckpoint?.start();
    if (mainline != null &&
        embeddedNode != null &&
        embeddedNode.supportsMainlineContacts) {
      built._mainline = mainline;
      mainline.start(embeddedNode.mainlineContacts);
    }
    // FROM HERE the node has a session table worth writing down. Started on
    // the deniable path only: it is the one with a container to write into.
    if (rememberedScope != null) {
      built.startRememberingPeers(storage, scope: rememberedScope);
    }
    return built;
  }

  /// Dev boot from an existing `config.toml`. [embedded] runs the node
  /// in-process; otherwise it spawns `veil-cli node run`. Still used by the
  /// dev scripts — see the class doc.
  /// Test seam: the controller this boot drives. Production leaves it null and
  /// gets the embedded or subprocess one below.
  ///
  /// Here because the unwind is the thing worth testing and it cannot be
  /// reached otherwise: what has to be proved is that a node which STARTED and
  /// then failed to come up is stopped again, and only a controller that can
  /// be told to fail that way can prove it.
  @visibleForTesting
  static NodeController Function()? debugControllerFactory;

  static Future<RealVeilStack> start({
    required String veilCliPath,
    required String configPath,
    required String appSocketPath,
    bool embedded = false,
  }) async {
    final NodeController controller =
        debugControllerFactory?.call() ??
        (embedded
            ? EmbeddedNodeController(
                configPath: configPath,
                appSocketPath: appSocketPath,
              )
            : veilSubprocessController(
                veilCliPath: veilCliPath,
                configPath: configPath,
                appSocketPath: appSocketPath,
              ));
    Future<void> unwind(List<(String, Future<void> Function())> legs) =>
        runCleanupLegs('veil-stack-dev-boot', legs).then((_) {});

    try {
      await controller.start();
    } catch (_) {
      await unwind([('controller', controller.stop)]);
      rethrow;
    }
    final status = controller.current;
    if (status.phase != NodePhase.connected) {
      await unwind([('controller', controller.stop)]);
      throw StateError(
        'node did not reach connected: ${status.message ?? status.phase}',
      );
    }

    final VeilTransport transport;
    try {
      transport = await VeilFlutterTransport.connect(appSocketPath);
    } catch (_) {
      await unwind([('controller', controller.stop)]);
      rethrow;
    }

    final BootstrapInvite invite;
    try {
      invite = await veilBootstrapInvite(
        veilCliPath: veilCliPath,
        configPath: configPath,
      );
    } catch (_) {
      await unwind([
        ('transport', transport.dispose),
        ('controller', controller.stop),
      ]);
      rethrow;
    }
    if (transport is VeilFlutterTransport && transport.debugChatBindingMatches) {
      transport.identityAddress = null;
    }
    return RealVeilStack._(
      controller: controller,
      transport: transport,
      myInvite: invite,
      veilCliPath: veilCliPath,
      configPath: configPath,
    );
  }

  /// Redeem a dialable peer invite on the live node. Config-file boots also
  /// remember the peer for the next start.
  Future<void> addContact(BootstrapInvite peer) async {
    if (peer.transport == null) return;
    final live = transport;
    if (live is! VeilFlutterTransport) {
      throw StateError('this stack has no Veil IPC transport');
    }
    final uri = peer.toUri();
    final cli = _cli;
    if (cli != null) {
      if (peer.nodeId == myInvite.nodeId) return;
      // The CLI writes TOML; only the IPC request updates the running node.
      await veilBootstrapJoin(
        veilCliPath: cli,
        configPath: _config!,
        inviteUri: uri,
      );
    }
    await live.joinInvite(uri);
  }

  /// Tear the stack down: three INDEPENDENT legs, in reverse build order.
  ///
  /// This was a straight `await` chain, and the last link is what makes that a
  /// privacy failure rather than untidiness. A throw from `transport.dispose()`
  /// — an IPC socket that will not close, an FFI stop on a handle already freed
  /// — skipped both the node stop and the runtime-dir removal, and the runtime
  /// dir holds the sockets and the public obfs4 PSK: the plaintext trace that
  /// identities RAN on this machine. Deniability is not something to lose to
  /// somebody else's exception (audit XV-12).
  ///
  /// Sequential on purpose — order matters during teardown — but a failing leg
  /// no longer cancels the ones after it. The first error is still rethrown, so
  /// an unclean teardown is not silent; it is just no longer paid for with the
  /// rest of the teardown.
  /// Writes down what this node is in session with, so the next launch has
  /// somewhere to start.
  ///
  /// Every few minutes rather than at teardown: a process that is killed, or a
  /// phone that swaps the app out, never reaches its teardown — and those are
  /// exactly the restarts that used to cost a full discovery round. Cheap: one
  /// FFI call returning at most 256 entries, and a settings write only when
  /// something changed.
  Timer? _rememberPeers;
  MainlineCheckpoint? _mainline;
  String _lastRemembered = '';
  int _rememberGeneration = 0;
  Future<void>? _rememberRead;
  Future<void>? _rememberWrite;

  void startRememberingPeers(
    Storage storage, {
    required String scope,
    Duration every = const Duration(minutes: 3),
  }) {
    _rememberPeers?.cancel();
    _lastRemembered = '';
    final generation = ++_rememberGeneration;
    bool current() => !_disposing && generation == _rememberGeneration;
    Future<void> snapshot() async {
      try {
        final live = await transport.peers();
        if (!current()) return;
        final addresses = <String>[
          for (final peer in live)
            // OUTBOUND ONLY, and that is not a preference.
            //
            // An inbound session's `transport` is the address the connection
            // ARRIVED ON — this node's own obfs4 listener — not a way to reach
            // the peer that made it. Remembering those filled the durable list
            // with our own bind URI, so the next launch spent its first dials
            // on itself and the peers it actually had were crowded out
            // (report27 X21). A peer that called us is reachable only if it
            // also announces somewhere, and then discovery finds it there.
            if (peer.isActive &&
                !_temporaryIds.contains(peer.nodeId.hex) &&
                peer.direction == PeerDirection.outbound &&
                peer.transport.trim().isNotEmpty)
              peer.transport.trim(),
        ];
        if (addresses.isEmpty) return;
        final key = (addresses.toList()..sort()).join('|');
        if (key == _lastRemembered) return;
        final outcome = await rememberPeers(
          storage,
          addresses,
          scope: scope,
          current: current,
          onWrite: (actual) {
            late final Future<void> settled;
            settled = actual.then<void>((_) {}, onError: (Object _, StackTrace _) {})
                .whenComplete(() {
              if (identical(_rememberWrite, settled)) _rememberWrite = null;
            });
            _rememberWrite = settled;
          },
        );
        if (!current()) return;
        // AFTER the write, not before it. `rememberPeers` swallows a failed
        // write on purpose — a session is not worth failing over a settings
        // record — but marking the set as remembered before it landed meant a
        // transient I/O error cost the whole session's persistence: the set
        // never changed again, so it was never retried (report27 X22).
        if (outcome.stored) _lastRemembered = key;
        devLog(
          () =>
              'xVeil[peers]: remembered ${addresses.length} live, '
              '${outcome.kept.length} kept for the next launch'
              '${outcome.stored ? '' : ' (NOT written — will retry)'}',
        );
      } catch (e) {
        devLog(() => 'xVeil[peers]: could not remember this session: $e');
      }
    }

    void request() {
      if (!current() || _rememberRead != null) return;
      late final Future<void> work;
      work = snapshot().whenComplete(() {
        if (identical(_rememberRead, work)) _rememberRead = null;
      });
      _rememberRead = work;
      unawaited(work);
    }
    request();
    _rememberPeers = Timer.periodic(every, (_) => request());
  }

  Future<void> dispose() async {
    _disposing = true;
    _rememberPeers?.cancel();
    _rememberPeers = null;
    final failure = await runCleanupLegs('veil-stack', [
      ('embedded Yggdrasil', () async => embeddedYggdrasil?.close()),
      ('Mainline checkpoint', () async => await _mainline?.close()),
      ('remembered peer write', () async => await _rememberWrite),
      ('transport', transport.dispose),
      ('peer authorization checkpoint', () async => peerAuthorization?.close()),
      // Before the node stops: this is an IPC connection TO it, and a handle
      // left open is one more reason the node's shutdown waits.
      ('ratchet handle', () async => ratchetState?.close()),
      ('controller', controller.stop),
      ('mailbox epoch checkpoint', () async => _mlkemEpochCheckpoint?.close()),
      (
        'publication time checkpoint',
        () async => _publicationTimeCheckpoint?.close(),
      ),
      // Stop can unblock a running admin request. Keep the directory leased
      // until the last refresh has also settled.
      ('identity refresh', () async => await _identityDirectoryInUse),
      // Through the LEASE, which deletes only the directory this boot created
      // and only while it can still prove that is what it is looking at. The
      // bare `delete(recursive: true)` this replaced would have removed
      // whatever the configured path happened to name (audit C-02).
      ('runtime dir', () async {
        final owner = controller;
        if (owner is EmbeddedNodeController && owner.lastStopWasAbandoned) {
          // A detached node may still use the directory. Leave the lease
          // in place for process-exit cleanup.
          return;
        }
        await _runtimeLease?.release();
      }),
    ]);
    if (failure != null) {
      Error.throwWithStackTrace(failure.error, failure.stack);
    }
  }
}

/// A listener port nobody on this machine holds, starting from [preferred].
///
/// A profile's port is spread over base+1..99 and an all-online session takes
/// its profile's port + 1 + i, so two running profiles can land on one port:
/// measured on the stand, the second node's apply-config failed with
/// EADDRINUSE and it came up with no listener at all. Probed on UDP, which is
/// what the QUIC listener binds, without address reuse so the probe cannot
/// share a port with a holder that allows it. The probe socket is closed at once;
/// a port lost to a race in between fails exactly as it did before. Steps by
/// 100 to stay clear of the profile range.
@visibleForTesting
Future<int> firstFreeListenPort(
  int preferred, {
  required bool lanListen,
  int attempts = 16,
  int step = 100,
}) async {
  if (preferred <= 0) return preferred;
  final host = lanListen
      ? InternetAddress.anyIPv4
      : InternetAddress.loopbackIPv4;
  for (var i = 0; i < attempts; i++) {
    final port = preferred + i * step;
    if (port > 65535) break;
    try {
      final probe = await RawDatagramSocket.bind(
        host,
        port,
        reuseAddress: false,
      );
      probe.close();
      if (port != preferred) {
        devLog(
          () => 'xVeil[stack]: listen port $preferred is taken — using $port',
        );
      }
      return port;
    } on SocketException {
      continue;
    }
  }
  return preferred;
}
