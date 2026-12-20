import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win;

import '../vpn/native_path_acl.dart';
import 'managed_fs_contract.dart';
import 'storage_acl_approval.dart';
import 'windows_profile_delete_approval.dart';

const _administratorsSid = 'S-1-5-32-544';
// DELETE | FILE_DELETE_CHILD | WRITE_DAC | WRITE_OWNER | GENERIC_ALL |
// GENERIC_WRITE. Creating unrelated children alone does not replace ours.
const _ancestorRiskMask = 0x500d0040;
const _trustedSystemSids = {
  'S-1-5-18',
  _administratorsSid,
  'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464',
};

bool _isTrustedSid(String sid, String currentSid) =>
    sid == currentSid || _trustedSystemSids.contains(sid);

String _currentSid() {
  final token = calloc<IntPtr>();
  final size = calloc<Uint32>();
  Pointer<Uint8> user = nullptr;
  try {
    if (win.OpenProcessToken(win.GetCurrentProcess(), win.TOKEN_QUERY, token) ==
        0) {
      throw const ManagedFsFailure(ManagedFsFailureKind.unavailable);
    }
    win.GetTokenInformation(token.value, 1, nullptr, 0, size);
    if (size.value < sizeOf<Pointer<Void>>() || size.value > 16384) {
      throw const ManagedFsFailure(ManagedFsFailureKind.unavailable);
    }
    user = calloc<Uint8>(size.value);
    if (win.GetTokenInformation(token.value, 1, user, size.value, size) == 0) {
      throw const ManagedFsFailure(ManagedFsFailureKind.unavailable);
    }
    final sid = user.cast<Pointer<Void>>().value; // TOKEN_USER.User.Sid
    return _sidString(sid);
  } finally {
    if (token.value != 0) win.CloseHandle(token.value);
    calloc.free(token);
    calloc.free(size);
    if (user != nullptr) calloc.free(user);
  }
}

String _sidString(Pointer<Void> sid) => using((arena) {
  final text = arena<Pointer<Utf16>>();
  try {
    final convert = DynamicLibrary.open('advapi32.dll')
        .lookupFunction<
          Int32 Function(Pointer<Void>, Pointer<Pointer<Utf16>>),
          int Function(Pointer<Void>, Pointer<Pointer<Utf16>>)
        >('ConvertSidToStringSidW');
    if (sid == nullptr || convert(sid, text) == 0 || text.value == nullptr) {
      throw const ManagedFsFailure(ManagedFsFailureKind.unavailable);
    }
    return text.value.toDartString();
  } finally {
    if (text.value != nullptr) win.LocalFree(text.value);
  }
});

ManagedFsFailure _windowsPathFailure(String path, int error) =>
    ManagedFsFailure(
      ManagedFsFailureKind.unsafe,
      path: path,
      osError: OSError('Windows path operation failed', error),
      unsafeReason:
          error == win.ERROR_ACCESS_DENIED ||
              error == win.ERROR_PRIVILEGE_NOT_HELD
          ? ManagedFsUnsafeReason.windowsPathAccessDenied
          : ManagedFsUnsafeReason.windowsPathOpenFailed,
    );

Map<String, Object?> _readHandleAcl(int handle, String path) => using((arena) {
  final owner = arena<Pointer<Void>>();
  final acl = arena<Pointer<Void>>();
  final descriptor = arena<Pointer<Void>>();
  final unreadable = ManagedFsFailure(
    ManagedFsFailureKind.unavailable,
    path: path,
  );
  try {
    final error = _getFileSecurity(
      handle,
      1,
      win.DACL_SECURITY_INFORMATION | win.OWNER_SECURITY_INFORMATION,
      owner.cast(),
      nullptr,
      acl.cast(),
      nullptr,
      descriptor,
    );
    if (error != 0) throw _windowsPathFailure(path, error);
    if (acl.value == nullptr) throw unreadable;
    final header = acl.value.cast<Uint16>();
    final aclSize = header[1];
    final count = header[2];
    if (aclSize < 8 || count > 4096) throw unreadable;
    final entry = arena<Pointer<Uint8>>();
    final rules = <Map<String, Object>>[];
    final getAce = DynamicLibrary.open('advapi32.dll')
        .lookupFunction<
          Int32 Function(Pointer<Void>, Uint32, Pointer<Pointer<Uint8>>),
          int Function(Pointer<Void>, int, Pointer<Pointer<Uint8>>)
        >('GetAce');
    for (var index = 0; index < count; index++) {
      if (getAce(acl.value, index, entry) == 0 || entry.value == nullptr) {
        throw unreadable;
      }
      final ace = entry.value;
      final type = ace[0];
      // These ACE types can only deny access or audit it.
      if (const {2, 3, 6, 7, 8, 10, 13, 15, 16}.contains(type)) continue;
      final size = ace.cast<Uint16>()[1];
      final offset = ace.address - acl.value.address;
      if (type > 1 ||
          size < 16 ||
          offset < 8 ||
          offset + size > aclSize ||
          16 + 4 * ace[9] > size) {
        throw unreadable;
      }
      final flags = ace[1];
      rules.add({
        'sid': _sidString((ace + 8).cast()),
        'rights': ace.cast<Uint32>()[1],
        'allow': type == 0,
        'inheritOnly': flags & 8 != 0,
        if (flags & 7 != 0) 'inheritanceFlags': flags & 7,
      });
    }
    return {
      'owner': _sidString(owner.value),
      'rules': rules,
      'dacl': sha256
          .convert(acl.value.cast<Uint8>().asTypedList(aclSize))
          .toString(),
    };
  } finally {
    if (descriptor.value != nullptr) win.LocalFree(descriptor.value);
  }
});

/// A dedicated runtime base outside the profile tree. The name separates
/// accounts, and callers must verify the owner and ACL before writing to it.
String? programDataRuntimeBase() {
  final folder = windowsKnownFolderPath(win.FOLDERID_ProgramData);
  if (folder == null) return null;
  final user = sha256.convert(utf8.encode(_currentSid()));
  return '$folder\\xveil-runtime-$user';
}

/// Pure policy over the existing handle-bound native ACL probe. Ignoring deny
/// rules can only refuse more often. Unknown/malformed grants fail closed.
({
  bool ownerOnly,
  bool safeAncestor,
  bool ownedByCurrentUser,
  bool otherUsersHaveReadOnlyAccess,
})?
managedWindowsAclPolicy(
  Object? value,
  String currentSid, {
  bool protectFromReparseChanges = false,
}) {
  if (!RegExp(r'^S-1-[0-9]+(?:-[0-9]+)+$').hasMatch(currentSid) ||
      value is! Map ||
      value.containsKey('error')) {
    return null;
  }
  final owner = value['owner'];
  final rules = value['rules'];
  if (owner is! String ||
      owner.isEmpty ||
      rules is! List ||
      rules.length > 4096) {
    return null;
  }
  var private = true;
  var stable = _isTrustedSid(owner, currentSid);
  var otherUsersHaveReadOnlyAccess = true;
  // Sync roots and their ancestors must retain their object type. Windows
  // may allow changing a reparse point with either of these write rights.
  final reparseRights = protectFromReparseChanges
      ? win.FILE_WRITE_DATA | win.FILE_WRITE_ATTRIBUTES
      : 0;
  for (final rule in rules) {
    if (rule is! Map ||
        rule['allow'] is! bool ||
        rule['inheritOnly'] is! bool) {
      return null;
    }
    if (rule['allow'] == false || rule['inheritOnly'] == true) continue;
    final sid = rule['sid'];
    final rights = rule['rights'];
    if (sid is! String || sid.isEmpty || rights is! int || rights < 0) {
      return null;
    }
    if (_isTrustedSid(sid, currentSid)) continue;
    if (rights != 0) private = false;
    // A leaf must also exclude content/attribute writes. The ancestor mask
    // below intentionally allows rights that can add children to directories.
    const readAndExecute =
        win.FILE_GENERIC_READ |
        win.FILE_GENERIC_EXECUTE |
        win.GENERIC_READ |
        win.GENERIC_EXECUTE;
    if (rights & ~readAndExecute != 0) otherUsersHaveReadOnlyAccess = false;
    if (rights & (_ancestorRiskMask | reparseRights) != 0) stable = false;
  }
  return (
    ownerOnly: private,
    safeAncestor: stable,
    ownedByCurrentUser: owner == currentSid,
    otherUsersHaveReadOnlyAccess: otherUsersHaveReadOnlyAccess,
  );
}

/// Separator/case normalization is required even for app-generated paths:
/// Dart accepts '/', while GetFinalPathNameByHandle returns '\\'.
bool managedWindowsFinalPathMatches(
  String requested,
  String actual, {
  bool allowNetworkShare = false,
}) {
  String normalize(String value) {
    value = stripExtendedLengthPrefix(value).replaceAll('/', r'\');
    while (value.length > 3 && value.endsWith(r'\')) {
      value = value.substring(0, value.length - 1);
    }
    return value.toLowerCase();
  }

  final path = normalize(requested);
  final local = RegExp(r'^[A-Za-z]:[\\/]').hasMatch(requested);
  final network =
      allowNetworkShare &&
      RegExp(r'^\\\\[^?\\.][^\\]*\\[^\\]+(?:\\|$)').hasMatch(path);
  return (local || network) && path == normalize(actual);
}

/// Bind consent to the observed object and its complete ACL. Keep the older
/// fingerprint for the identical Windows app-support DELETE warning.
({
  String fingerprint,
  Map<String, int> grants,
  Map<String, int> inheritedGrants,
  List<ManagedInheritedAclGrant> inheritedScopes,
})?
managedWindowsAclGrant({
  required Map<String, Object?> facts,
  required String path,
  required String identity,
  required String currentSid,
  String? legacySupportPath,
  bool includeInheritedContentAcl = false,
}) {
  final policy = managedWindowsAclPolicy(facts, currentSid);
  if (policy == null) return null;
  final owner = facts['owner'] as String;
  final rules = facts['rules'] as List;
  final accounts = <String, int>{};
  final inheritedAccounts = <String, int>{};
  final scopes = <(String, int), int>{};
  for (final rule in rules.cast<Map>()) {
    final inheritOnly = rule['inheritOnly'] == true;
    final inheritance = rule['inheritanceFlags'];
    if (rule['allow'] != true) continue;
    if (rule['sid'] is! String || rule['rights'] is! int) return null;
    final sid = rule['sid'] as String;
    final rights = rule['rights'] as int;
    if (_isTrustedSid(sid, currentSid) || rights == 0) continue;
    if (!inheritOnly) {
      accounts.update(
        sid,
        (existing) => existing | rights,
        ifAbsent: () => rights,
      );
    }
    if (includeInheritedContentAcl &&
        (inheritance is int ? inheritance & 3 != 0 : inheritOnly)) {
      inheritedAccounts.update(
        sid,
        (existing) => existing | rights,
        ifAbsent: () => rights,
      );
      if (inheritance is int) {
        scopes.update(
          (sid, inheritance),
          (value) => value | rights,
          ifAbsent: () => rights,
        );
      }
    }
  }
  if (policy.safeAncestor &&
      policy.ownedByCurrentUser &&
      policy.ownerOnly &&
      inheritedAccounts.isEmpty) {
    return null;
  }
  final legacy =
      legacySupportPath != null &&
      managedWindowsFinalPathMatches(legacySupportPath, path) &&
      (owner == currentSid || owner == _administratorsSid) &&
      accounts.values.any((rights) => rights & win.DELETE != 0) &&
      accounts.values.every(
        (rights) => rights & (_ancestorRiskMask ^ win.DELETE) == 0,
      );
  final fingerprint = sha256
      .convert(
        utf8.encode(
          jsonEncode([
            legacy
                ? 'xveil-windows-profile-delete-v1'
                : 'xveil-windows-storage-acl-v2',
            currentSid,
            path,
            identity,
            owner,
            if (!legacy) facts['dacl'],
            legacy
                ? [
                    for (final rule in rules.cast<Map>())
                      Map.of(rule)..remove('inheritanceFlags'),
                  ]
                : rules,
          ]),
        ),
      )
      .toString();
  return (
    fingerprint: fingerprint,
    grants: accounts,
    inheritedGrants: inheritedAccounts,
    inheritedScopes: [
      for (final MapEntry(key: (sid, flags), value: rights) in scopes.entries)
        (
          account: sid,
          rights: _displayRights(rights),
          files: flags & 1 != 0,
          directories: flags & 2 != 0,
          directChildrenOnly: flags & 4 != 0,
        ),
    ],
  );
}

Set<ManagedAclRight> _displayRights(int mask) {
  final rights = {
    if (mask & (win.FILE_READ_DATA | win.GENERIC_READ) != 0)
      ManagedAclRight.read,
    if (mask & 0x40000116 != 0) ManagedAclRight.write,
    if (mask & 0x20000020 != 0) ManagedAclRight.execute,
    if (mask & win.DELETE != 0) ManagedAclRight.delete,
    if (mask & 0x40 != 0) ManagedAclRight.deleteChildren,
    if (mask & 0x40000 != 0) ManagedAclRight.changePermissions,
    if (mask & 0x80000 != 0) ManagedAclRight.changeOwner,
    if (mask & 0x10000000 != 0) ManagedAclRight.fullControl,
  };
  return rights.isEmpty ? {ManagedAclRight.other} : rights;
}

ManagedPathWitness inspect(
  String path, {
  bool includeApprovedAcl = false,
  bool allowNetworkShare = false,
  bool protectFromReparseChanges = false,
  bool includeInheritedContentAcl = false,
  bool allowLegacyProfileFingerprint = true,
}) {
  final name = path.toNativeUtf16();
  final info = calloc<win.BY_HANDLE_FILE_INFORMATION>();
  var handle = win.INVALID_HANDLE_VALUE;
  try {
    win.GetLastError();
    handle = win.CreateFile(
      name,
      win.FILE_READ_ATTRIBUTES | win.READ_CONTROL,
      win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE,
      nullptr,
      win.OPEN_EXISTING,
      win.FILE_FLAG_BACKUP_SEMANTICS | win.FILE_FLAG_OPEN_REPARSE_POINT,
      0,
    );
    if (handle == win.INVALID_HANDLE_VALUE) {
      throw _windowsPathFailure(path, win.GetLastError());
    }
    if (win.GetFileInformationByHandle(handle, info) == 0) {
      throw const ManagedFsFailure(
        ManagedFsFailureKind.unsafe,
        unsafeReason: ManagedFsUnsafeReason.windowsPathInfoFailed,
      );
    }
    if (info.ref.dwFileAttributes & win.FILE_ATTRIBUTE_REPARSE_POINT != 0) {
      throw const ManagedFsFailure(
        ManagedFsFailureKind.unsafe,
        unsafeReason: ManagedFsUnsafeReason.windowsReparsePoint,
      );
    }
    final finalPath = using((arena) {
      const capacity = 32768;
      final buffer = arena<Uint16>(capacity).cast<Utf16>();
      final count = win.GetFinalPathNameByHandle(handle, buffer, capacity, 0);
      if (count == 0) throw _windowsPathFailure(path, win.GetLastError());
      if (count >= capacity) {
        throw ManagedFsFailure(ManagedFsFailureKind.unavailable, path: path);
      }
      return buffer.toDartString(length: count);
    });
    final facts = _readHandleAcl(handle, path);
    final currentSid = _currentSid();
    final policy = managedWindowsAclPolicy(
      facts,
      currentSid,
      protectFromReparseChanges: protectFromReparseChanges,
    );
    if (policy == null ||
        !managedWindowsFinalPathMatches(
          path,
          finalPath,
          allowNetworkShare: allowNetworkShare,
        )) {
      throw const ManagedFsFailure(ManagedFsFailureKind.unavailable);
    }
    final owner = facts['owner'] as String;
    final f = info.ref;
    final identity = _fileIdentity(f, owner);
    final directory = f.dwFileAttributes & win.FILE_ATTRIBUTE_DIRECTORY != 0;
    final grant = managedWindowsAclGrant(
      facts: facts,
      path: finalPath,
      legacySupportPath:
          allowLegacyProfileFingerprint && directory && !policy.safeAncestor
          ? windowsProfileSupportPath
          : null,
      identity: identity,
      currentSid: currentSid,
      includeInheritedContentAcl: directory && includeInheritedContentAcl,
    );
    final inherited = grant?.inheritedGrants ?? const <String, int>{};
    final approved = grant != null && hasStorageAclApproval(grant.fingerprint);
    return ManagedPathWitness(
      identity: identity,
      directory: directory,
      permissionFingerprint: sha256
          .convert(utf8.encode(jsonEncode([owner, facts['dacl']])))
          .toString(),
      ownerOnly: policy.ownerOnly && inherited.isEmpty,
      ownedByCurrentUser: policy.ownedByCurrentUser,
      ownedByWindowsAdministrators: owner == _administratorsSid,
      safeAncestor: policy.safeAncestor,
      unsafeAncestorCause: policy.safeAncestor
          ? null
          : _isTrustedSid(owner, currentSid)
          ? ManagedAncestorRefusalCause.unsafePermissions
          : ManagedAncestorRefusalCause.untrustedOwner,
      aclApproved: approved,
      aclWarning: grant == null || (approved && !includeApprovedAcl)
          ? null
          : ManagedStorageAclWarning(
              path: stripExtendedLengthPrefix(finalPath),
              directory: directory,
              grantsArePotential: true,
              fingerprint: grant.fingerprint,
              owner: owner == currentSid ? null : windowsAclAccountLabel(owner),
              inheritedScopes: grant.inheritedScopes.map(
                (scope) => (
                  account: windowsAclAccountLabel(scope.account),
                  rights: scope.rights,
                  files: scope.files,
                  directories: scope.directories,
                  directChildrenOnly: scope.directChildrenOnly,
                ),
              ),
              inheritedGrants: inherited.entries.map(
                (entry) => (
                  account: windowsAclAccountLabel(entry.key),
                  rights: _displayRights(entry.value),
                ),
              ),
              grants: grant.grants.entries.map(
                (entry) => (
                  account: windowsAclAccountLabel(entry.key),
                  rights: _displayRights(entry.value),
                ),
              ),
            ),
      otherUsersHaveReadOnlyAccess:
          policy.otherUsersHaveReadOnlyAccess &&
          inherited.values.every(
            (mask) =>
                mask &
                    ~(win.FILE_GENERIC_READ |
                        win.FILE_GENERIC_EXECUTE |
                        win.GENERIC_READ |
                        win.GENERIC_EXECUTE) ==
                0,
          ),
    );
  } finally {
    if (handle != win.INVALID_HANDLE_VALUE) win.CloseHandle(handle);
    calloc.free(info);
    calloc.free(name);
  }
}

String _fileIdentity(win.BY_HANDLE_FILE_INFORMATION file, String owner) =>
    '${file.dwVolumeSerialNumber}:${file.nFileIndexHigh}:'
    '${file.nFileIndexLow}:$owner';

/// Flush an existing, already-admitted source parent. Unlike ordinary managed
/// publication, recovery has no live MOVEFILE_WRITE_THROUGH result to retain.
/// Bind the directory handle to the caller's witness and refuse unsupported
/// filesystems/access instead of treating a visible source name as durable.
void syncSourceDirectory(String path, ManagedPathWitness expected) {
  final name = path.toNativeUtf16();
  final info = calloc<win.BY_HANDLE_FILE_INFORMATION>();
  var handle = win.INVALID_HANDLE_VALUE;
  try {
    handle = win.CreateFile(
      name,
      win.GENERIC_WRITE,
      win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE,
      nullptr,
      win.OPEN_EXISTING,
      win.FILE_FLAG_BACKUP_SEMANTICS | win.FILE_FLAG_OPEN_REPARSE_POINT,
      0,
    );
    if (handle == win.INVALID_HANDLE_VALUE ||
        win.GetFileInformationByHandle(handle, info) == 0) {
      throw const ManagedFsFailure(ManagedFsFailureKind.io);
    }
    final f = info.ref;
    final identity =
        '${f.dwVolumeSerialNumber}:${f.nFileIndexHigh}:${f.nFileIndexLow}:';
    if (!expected.directory ||
        !expected.identity.startsWith(identity) ||
        f.dwFileAttributes & win.FILE_ATTRIBUTE_DIRECTORY == 0 ||
        f.dwFileAttributes & win.FILE_ATTRIBUTE_REPARSE_POINT != 0) {
      throw const ManagedFsFailure(ManagedFsFailureKind.unsafe);
    }
    if (win.FlushFileBuffers(handle) == 0) {
      throw const ManagedFsFailure(ManagedFsFailureKind.io);
    }
  } on ManagedFsFailure {
    rethrow;
  } catch (_) {
    throw const ManagedFsFailure(ManagedFsFailureKind.unavailable);
  } finally {
    if (handle != win.INVALID_HANDLE_VALUE) win.CloseHandle(handle);
    calloc.free(info);
    calloc.free(name);
  }
}

bool createPrivateDirectory(String path) {
  final sid = _currentSid();
  final sddl = 'O:${sid}D:P(A;OICI;FA;;;$sid)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)'
      .toNativeUtf16();
  final descriptor = calloc<Pointer<Void>>();
  final attributes = calloc<win.SECURITY_ATTRIBUTES>();
  final name = path.toNativeUtf16();
  try {
    final convert = DynamicLibrary.open('advapi32.dll')
        .lookupFunction<
          Int32 Function(
            Pointer<Utf16>,
            Uint32,
            Pointer<Pointer<Void>>,
            Pointer<Uint32>,
          ),
          int Function(
            Pointer<Utf16>,
            int,
            Pointer<Pointer<Void>>,
            Pointer<Uint32>,
          )
        >('ConvertStringSecurityDescriptorToSecurityDescriptorW');
    if (convert(sddl, 1, descriptor, nullptr) == 0) {
      throw const ManagedFsFailure(ManagedFsFailureKind.unavailable);
    }
    attributes.ref
      ..nLength = sizeOf<win.SECURITY_ATTRIBUTES>()
      ..lpSecurityDescriptor = descriptor.value
      ..bInheritHandle = 0;
    // win32 resolves its GetLastError symbol lazily. Do that before the call
    // whose error matters: the first lookup can overwrite ERROR_ALREADY_EXISTS
    // and turn an occupied name into a spurious I/O failure in a fresh isolate.
    win.GetLastError();
    if (win.CreateDirectory(name, attributes) != 0) return true;
    final error = win.GetLastError();
    if (error == win.ERROR_ALREADY_EXISTS || error == win.ERROR_FILE_EXISTS) {
      return false;
    }
    if (error == win.ERROR_ACCESS_DENIED) {
      throw FileSystemException(
        'Directory creation denied',
        path,
        OSError('Access denied', error),
      );
    }
    throw const ManagedFsFailure(ManagedFsFailureKind.io);
  } finally {
    if (descriptor.value != nullptr) win.LocalFree(descriptor.value);
    calloc.free(descriptor);
    calloc.free(attributes);
    calloc.free(sddl);
    calloc.free(name);
  }
}

/// Reserve an empty regular file with a protected DACL from its first instant.
/// Existing entries are refused. The caller owns the parent and must keep its
/// grant through publication; this is not a path admission capability.
/// [onReserved] receives the file identity from the creation handle.
bool createPrivateFile(String path, {void Function(String)? onReserved}) {
  final sid = _currentSid();
  final handle = _reservePrivateFileHandle(
    path,
    sid,
    readAttributes: onReserved != null,
  );
  if (handle == null) return false;
  try {
    if (onReserved != null) {
      using((arena) {
        final info = arena<win.BY_HANDLE_FILE_INFORMATION>();
        if (win.GetFileInformationByHandle(handle, info) == 0) {
          throw ManagedFsFailure(ManagedFsFailureKind.io, path: path);
        }
        onReserved(_fileIdentity(info.ref, sid));
      });
    }
    return true;
  } finally {
    win.CloseHandle(handle);
  }
}

/// Exclusive creation with a private DACL. The caller owns the returned handle.
int openNewPrivateFileForWriting(String path) =>
    _reservePrivateFileHandle(path, _currentSid(), readAttributes: true) ??
    (throw ManagedFsFailure(ManagedFsFailureKind.changed, path: path));

int? _reservePrivateFileHandle(
  String path,
  String sid, {
  required bool readAttributes,
}) {
  final attributes = calloc<win.SECURITY_ATTRIBUTES>();
  final name = path.toNativeUtf16();
  try {
    return _withPrivateFileDescriptor(sid, (descriptor) {
      attributes.ref
        ..nLength = sizeOf<win.SECURITY_ATTRIBUTES>()
        ..lpSecurityDescriptor = descriptor
        ..bInheritHandle = 0;
      win.GetLastError();
      final handle = win.CreateFile(
        name,
        win.GENERIC_WRITE | (readAttributes ? win.FILE_READ_ATTRIBUTES : 0),
        win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE,
        attributes,
        win.CREATE_NEW,
        win.FILE_ATTRIBUTE_NORMAL | win.FILE_FLAG_OPEN_REPARSE_POINT,
        0,
      );
      if (handle != win.INVALID_HANDLE_VALUE) return handle;
      final error = win.GetLastError();
      if (error == win.ERROR_ALREADY_EXISTS ||
          error == win.ERROR_FILE_EXISTS ||
          FileSystemEntity.typeSync(path, followLinks: false) !=
              FileSystemEntityType.notFound) {
        return null;
      }
      if (error == win.ERROR_ACCESS_DENIED) {
        throw FileSystemException(
          'Cannot create file',
          path,
          OSError('Access denied', error),
        );
      }
      throw const ManagedFsFailure(ManagedFsFailureKind.io);
    });
  } finally {
    calloc.free(attributes);
    calloc.free(name);
  }
}

/// Read and restore the discretionary ACL of the verified preference file.
/// A newly staged replacement is opened without following a reparse point.
String readPreferenceDacl(String path, ManagedPathWitness expected) =>
    _withPreferenceFileHandle(path, expected, 0, _readPreferenceDescriptor);

final _getFileSecurity = DynamicLibrary.open('advapi32.dll')
    .lookupFunction<
      Uint32 Function(
        IntPtr,
        Int32,
        Uint32,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Pointer<Void>>,
      ),
      int Function(
        int,
        int,
        int,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Void>,
        Pointer<Pointer<Void>>,
      )
    >('GetSecurityInfo');

String _readPreferenceDescriptor(int handle, Arena arena) {
  final advapi = DynamicLibrary.open('advapi32.dll');
  final descriptor = arena<Pointer<Void>>();
  final text = arena<Pointer<Utf16>>();
  const securityInfo =
      win.DACL_SECURITY_INFORMATION | win.OWNER_SECURITY_INFORMATION;
  final stringify = advapi
      .lookupFunction<
        Int32 Function(
          Pointer<Void>,
          Uint32,
          Uint32,
          Pointer<Pointer<Utf16>>,
          Pointer<Uint32>,
        ),
        int Function(
          Pointer<Void>,
          int,
          int,
          Pointer<Pointer<Utf16>>,
          Pointer<Uint32>,
        )
      >('ConvertSecurityDescriptorToStringSecurityDescriptorW');
  try {
    if (_getFileSecurity(
              handle,
              1,
              securityInfo,
              nullptr,
              nullptr,
              nullptr,
              nullptr,
              descriptor,
            ) !=
            0 ||
        descriptor.value == nullptr ||
        stringify(descriptor.value, 1, securityInfo, text, nullptr) == 0 ||
        text.value == nullptr) {
      throw const ManagedFsFailure(ManagedFsFailureKind.unavailable);
    }
    return text.value.toDartString();
  } finally {
    if (text.value != nullptr) win.LocalFree(text.value);
    if (descriptor.value != nullptr) win.LocalFree(descriptor.value);
  }
}

void writePreferenceDacl(String path, ManagedPathWitness expected, String acl) {
  final daclFlags = RegExp(r'D:([A-Z]*)(?:\(|$)').firstMatch(acl)?.group(1);
  if (daclFlags == null) {
    throw const ManagedFsFailure(ManagedFsFailureKind.unavailable);
  }
  _withPreferenceFileHandle(path, expected, win.WRITE_DAC, (handle, _) {
    _withFileDescriptor(
      acl,
      (descriptor) => _setFileSecurity(
        handle,
        descriptor,
        setOwner: false,
        daclProtection: daclFlags.contains('P') ? 0x80000000 : 0x20000000,
      ),
    );
  });
}

/// Restore ACLs while staging is empty. Read the result again on the same
/// handle used for writing, in case Windows added inherited entries.
void writePreferencePayload(
  String path,
  ManagedPathWitness expected,
  String acl,
  String contents,
) {
  _withPreferenceFileHandle(path, expected, win.GENERIC_WRITE, (handle, arena) {
    if (_readPreferenceDescriptor(handle, arena) != acl) {
      throw const ManagedFsFailure(ManagedFsFailureKind.changed);
    }
    final bytes = utf8.encode(contents);
    if (bytes.isNotEmpty) {
      final buffer = arena<Uint8>(bytes.length);
      buffer.asTypedList(bytes.length).setAll(0, bytes);
      final written = arena<Uint32>();
      if (win.WriteFile(handle, buffer, bytes.length, written, nullptr) == 0 ||
          written.value != bytes.length) {
        throw const ManagedFsFailure(ManagedFsFailureKind.io);
      }
    }
    if (win.FlushFileBuffers(handle) == 0) {
      throw const ManagedFsFailure(ManagedFsFailureKind.io);
    }
  });
}

T _withPreferenceFileHandle<T>(
  String path,
  ManagedPathWitness expected,
  int access,
  T Function(int, Arena) action,
) => using((arena) {
  final handle = win.CreateFile(
    path.toNativeUtf16(allocator: arena),
    win.FILE_READ_ATTRIBUTES | win.READ_CONTROL | access,
    access == 0
        ? win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE
        : win.FILE_SHARE_READ,
    nullptr,
    win.OPEN_EXISTING,
    win.FILE_FLAG_OPEN_REPARSE_POINT,
    0,
  );
  if (handle == win.INVALID_HANDLE_VALUE) {
    throw const ManagedFsFailure(ManagedFsFailureKind.io);
  }
  try {
    final info = arena<win.BY_HANDLE_FILE_INFORMATION>();
    if (win.GetFileInformationByHandle(handle, info) == 0 ||
        info.ref.dwFileAttributes &
                (win.FILE_ATTRIBUTE_DIRECTORY |
                    win.FILE_ATTRIBUTE_REPARSE_POINT) !=
            0 ||
        (access != 0 && info.ref.nNumberOfLinks != 1) ||
        _fileIdentity(info.ref, _currentSid()) != expected.identity) {
      throw const ManagedFsFailure(ManagedFsFailureKind.changed);
    }
    return action(handle, arena);
  } finally {
    win.CloseHandle(handle);
  }
});

T _withPrivateFileDescriptor<T>(String sid, T Function(Pointer<Void>) action) =>
    _withFileDescriptor(
      'O:${sid}D:P(A;;FA;;;$sid)(A;;FA;;;SY)(A;;FA;;;BA)',
      action,
    );

T _withFileDescriptor<T>(String policy, T Function(Pointer<Void>) action) {
  final sddl = policy.toNativeUtf16();
  final descriptor = calloc<Pointer<Void>>();
  try {
    final convert = DynamicLibrary.open('advapi32.dll')
        .lookupFunction<
          Int32 Function(
            Pointer<Utf16>,
            Uint32,
            Pointer<Pointer<Void>>,
            Pointer<Uint32>,
          ),
          int Function(
            Pointer<Utf16>,
            int,
            Pointer<Pointer<Void>>,
            Pointer<Uint32>,
          )
        >('ConvertStringSecurityDescriptorToSecurityDescriptorW');
    if (convert(sddl, 1, descriptor, nullptr) == 0 ||
        descriptor.value == nullptr) {
      throw const ManagedFsFailure(ManagedFsFailureKind.unavailable);
    }
    return action(descriptor.value);
  } finally {
    if (descriptor.value != nullptr) win.LocalFree(descriptor.value);
    calloc.free(descriptor);
    calloc.free(sddl);
  }
}

/// Normalize a single witnessed file within an admitted profile. An elevated
/// Windows token can create an Administrators-owned file even in a private
/// directory owned by the user. Claim only that group owner, and only when
/// accounts outside the existing trust boundary have no write access.
/// All changes are metadata on the open handle; the file bytes stay intact.
ManagedPathWitness normalizePrivateFileAccess(
  String path,
  ManagedPathWitness expected,
) {
  bool canRepair(ManagedPathWitness witness) =>
      !witness.directory &&
      (witness.ownedByCurrentUser || witness.ownedByWindowsAdministrators) &&
      witness.ownerOnly;

  if (!canRepair(expected)) {
    throw const ManagedFsFailure(ManagedFsFailureKind.unsafe);
  }
  if (expected.ownedByCurrentUser && expected.ownerOnly) return expected;
  final sid = _currentSid();
  final name = path.toNativeUtf16();
  final info = calloc<win.BY_HANDLE_FILE_INFORMATION>();
  var handle = win.INVALID_HANDLE_VALUE;
  try {
    handle = win.CreateFile(
      name,
      win.FILE_READ_ATTRIBUTES |
          win.READ_CONTROL |
          win.WRITE_DAC |
          (expected.ownedByWindowsAdministrators ? win.WRITE_OWNER : 0),
      win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE,
      nullptr,
      win.OPEN_EXISTING,
      win.FILE_FLAG_OPEN_REPARSE_POINT,
      0,
    );
    if (handle == win.INVALID_HANDLE_VALUE ||
        win.GetFileInformationByHandle(handle, info) == 0) {
      throw const ManagedFsFailure(ManagedFsFailureKind.io);
    }
    final file = info.ref;
    if (file.dwFileAttributes &
                (win.FILE_ATTRIBUTE_DIRECTORY |
                    win.FILE_ATTRIBUTE_REPARSE_POINT) !=
            0 ||
        file.nNumberOfLinks != 1 ||
        expected.identity !=
            _fileIdentity(
              file,
              expected.ownedByWindowsAdministrators ? _administratorsSid : sid,
            )) {
      throw const ManagedFsFailure(ManagedFsFailureKind.changed);
    }
    final current = inspect(path);
    final privateIdentity = _fileIdentity(file, sid);
    if (current.identity == privateIdentity &&
        current.ownedByCurrentUser &&
        current.ownerOnly) {
      return current;
    }
    if (!expected.sameObject(current) || !canRepair(current)) {
      throw const ManagedFsFailure(ManagedFsFailureKind.changed);
    }
    _withPrivateFileDescriptor(
      sid,
      (descriptor) => _setFileSecurity(
        handle,
        descriptor,
        setOwner: current.ownedByWindowsAdministrators,
      ),
    );
    final repaired = inspect(path);
    if (repaired.identity != privateIdentity ||
        !repaired.ownedByCurrentUser ||
        !repaired.ownerOnly) {
      throw const ManagedFsFailure(ManagedFsFailureKind.changed);
    }
    return repaired;
  } finally {
    if (handle != win.INVALID_HANDLE_VALUE) win.CloseHandle(handle);
    calloc.free(info);
    calloc.free(name);
  }
}

void _setFileSecurity(
  int handle,
  Pointer<Void> descriptor, {
  required bool setOwner,
  int daclProtection = 0x80000000,
}) {
  final acl = calloc<Pointer<Void>>();
  final owner = calloc<Pointer<Void>>();
  final present = calloc<Int32>();
  final defaulted = calloc<Int32>();
  try {
    final advapi = DynamicLibrary.open('advapi32.dll');
    final getDacl = advapi
        .lookupFunction<
          Int32 Function(
            Pointer<Void>,
            Pointer<Int32>,
            Pointer<Pointer<Void>>,
            Pointer<Int32>,
          ),
          int Function(
            Pointer<Void>,
            Pointer<Int32>,
            Pointer<Pointer<Void>>,
            Pointer<Int32>,
          )
        >('GetSecurityDescriptorDacl');
    if (getDacl(descriptor, present, acl, defaulted) == 0 ||
        present.value == 0 ||
        acl.value == nullptr) {
      throw const ManagedFsFailure(ManagedFsFailureKind.unavailable);
    }
    if (setOwner) {
      final getOwner = advapi
          .lookupFunction<
            Int32 Function(
              Pointer<Void>,
              Pointer<Pointer<Void>>,
              Pointer<Int32>,
            ),
            int Function(Pointer<Void>, Pointer<Pointer<Void>>, Pointer<Int32>)
          >('GetSecurityDescriptorOwner');
      if (getOwner(descriptor, owner, defaulted) == 0 ||
          owner.value == nullptr) {
        throw const ManagedFsFailure(ManagedFsFailureKind.unavailable);
      }
    }
    final setSecurity = advapi
        .lookupFunction<
          Uint32 Function(
            IntPtr,
            Int32,
            Uint32,
            Pointer<Void>,
            Pointer<Void>,
            Pointer<Void>,
            Pointer<Void>,
          ),
          int Function(
            int,
            int,
            int,
            Pointer<Void>,
            Pointer<Void>,
            Pointer<Void>,
            Pointer<Void>,
          )
        >('SetSecurityInfo');
    const fileObject = 1;
    if (setSecurity(
          handle,
          fileObject,
          win.DACL_SECURITY_INFORMATION |
              daclProtection |
              (setOwner ? win.OWNER_SECURITY_INFORMATION : 0),
          owner.value,
          nullptr,
          acl.value,
          nullptr,
        ) !=
        0) {
      throw const ManagedFsFailure(ManagedFsFailureKind.io);
    }
  } finally {
    calloc.free(defaulted);
    calloc.free(present);
    calloc.free(owner);
    calloc.free(acl);
  }
}

bool publishNoReplace(String source, String destination) {
  final from = source.toNativeUtf16();
  final to = destination.toNativeUtf16();
  try {
    if (win.MoveFileEx(from, to, win.MOVEFILE_WRITE_THROUGH) != 0) return true;
    final error = win.GetLastError();
    if (error == win.ERROR_ALREADY_EXISTS || error == win.ERROR_FILE_EXISTS) {
      return false;
    }
    // Moving a file over an existing directory can report access denied.
    // An ordinary file at the path cannot explain other OS failures.
    if (error == win.ERROR_ACCESS_DENIED &&
        FileSystemEntity.typeSync(destination, followLinks: false) ==
            FileSystemEntityType.directory) {
      return false;
    }
    final reason = OSError(
      win.WindowsException(error).convertWindowsErrorToString(error),
      error,
    );
    if (error == win.ERROR_ACCESS_DENIED) {
      throw FileSystemException('Cannot publish file', destination, reason);
    }
    throw ManagedFsFailure(
      ManagedFsFailureKind.io,
      path: destination,
      osError: reason,
    );
  } finally {
    calloc.free(from);
    calloc.free(to);
  }
}
