import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import '../core/filesystem_errors.dart';
import '../domain/folder_sync.dart';
import '../domain/range_source.dart';
import 'fs_beneath.dart';
import 'node/veil_library.dart';
import 'native_libs.dart' show loadNativeLib;

enum FolderFsFailureKind {
  unavailable,
  busy,
  rootChanged,
  recovery,
  preparation,
  reading,
  publication,
  cleanup,
}

/// Only a category survives this boundary. Native paths and error strings are
/// neither kept on this object nor copied into the diagnostic error registry.
class FolderFsFailure implements Exception {
  const FolderFsFailure(this.kind, {this.accessDenied = false});
  final FolderFsFailureKind kind;
  final bool accessDenied;

  @override
  String toString() => 'Folder filesystem operation refused (${kind.name})';
}

typedef _OpenNative =
    Pointer<Void> Function(Pointer<Utf8>, Pointer<Pointer<Utf8>>);
typedef _OpenDart =
    Pointer<Void> Function(Pointer<Utf8>, Pointer<Pointer<Utf8>>);
typedef _MatchNative =
    Bool Function(Pointer<Void>, Pointer<Utf8>, Pointer<Pointer<Utf8>>);
typedef _MatchDart =
    bool Function(Pointer<Void>, Pointer<Utf8>, Pointer<Pointer<Utf8>>);
typedef _RecoverNative =
    Int32 Function(Pointer<Void>, Pointer<Utf8>, Pointer<Pointer<Utf8>>);
typedef _RecoverDart =
    int Function(Pointer<Void>, Pointer<Utf8>, Pointer<Pointer<Utf8>>);
typedef _CreateIncomingNative =
    Pointer<Void> Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Pointer<Utf8>>,
    );
typedef _CreateIncomingDart =
    Pointer<Void> Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Pointer<Utf8>>,
    );
typedef _PublishNative =
    Int32 Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      Bool,
      Uint64,
      Int64,
      Pointer<Uint64>,
      Pointer<Int64>,
      Pointer<Pointer<Utf8>>,
    );
typedef _PublishDart =
    int Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Utf8>,
      bool,
      int,
      int,
      Pointer<Uint64>,
      Pointer<Int64>,
      Pointer<Pointer<Utf8>>,
    );
typedef _CloseNative = Void Function(Pointer<Void>);
typedef _OpenSavedNative =
    Pointer<Void> Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Uint64>,
      Pointer<Int64>,
      Pointer<Pointer<Utf8>>,
    );
typedef _OpenSavedDart =
    Pointer<Void> Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Uint64>,
      Pointer<Int64>,
      Pointer<Pointer<Utf8>>,
    );
typedef _UnchangedNative =
    Int32 Function(Pointer<Void>, Pointer<Pointer<Utf8>>);
typedef _UnchangedDart = int Function(Pointer<Void>, Pointer<Pointer<Utf8>>);
typedef _DiscardNative =
    Int32 Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Pointer<Utf8>>,
    );
typedef _DiscardDart =
    int Function(
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Void>,
      Pointer<Utf8>,
      Pointer<Pointer<Utf8>>,
    );
typedef _CloseDart = void Function(Pointer<Void>);
typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);

class _Api {
  _Api(DynamicLibrary library)
    : open = library.lookupFunction<_OpenNative, _OpenDart>(
        'veil_fs_folder_open',
      ),
      matches = library.lookupFunction<_MatchNative, _MatchDart>(
        'veil_fs_folder_matches_root',
      ),
      recover = library.lookupFunction<_RecoverNative, _RecoverDart>(
        'veil_fs_folder_recover',
      ),
      createIncoming = library
          .lookupFunction<_CreateIncomingNative, _CreateIncomingDart>(
            'veil_fs_folder_create_incoming',
          ),
      writer = VeilFileWriter(library),
      reader = VeilFileReader(library),
      openSaved = library.lookupFunction<_OpenSavedNative, _OpenSavedDart>(
        'veil_fs_folder_open_saved',
      ),
      unchanged = library.lookupFunction<_UnchangedNative, _UnchangedDart>(
        'veil_fs_saved_unchanged',
      ),
      discard = library.lookupFunction<_DiscardNative, _DiscardDart>(
        'veil_fs_folder_discard_saved',
      ),
      publish = library.lookupFunction<_PublishNative, _PublishDart>(
        'veil_fs_folder_publish',
      ),
      close = library.lookupFunction<_CloseNative, _CloseDart>(
        'veil_fs_folder_close',
      ),
      free = library.lookupFunction<_FreeNative, _FreeDart>('veil_free_string');

  final _OpenDart open;
  final _MatchDart matches;
  final _RecoverDart recover;
  final _CreateIncomingDart createIncoming;
  final VeilFileWriter writer;
  final VeilFileReader reader;
  final _OpenSavedDart openSaved;
  final _UnchangedDart unchanged;
  final _DiscardDart discard;
  final _PublishDart publish;
  final _CloseDart close;
  final _FreeDart free;

  FolderFsFailure failure(String? error, FolderFsFailureKind kind) =>
      FolderFsFailure(
        error == 'folder publication is busy' ? FolderFsFailureKind.busy : kind,
        accessDenied: Platform.isWindows
            ? error?.endsWith('(os error 5)') == true ||
                  error?.endsWith('(NTSTATUS 0xc0000022)') == true
            : error?.endsWith('(os error 13)') == true ||
                  error?.endsWith('(os error 1)') == true,
      );

  String? takeError(Pointer<Pointer<Utf8>> error) {
    final value = error.value;
    if (value == nullptr) return null;
    try {
      return value.toDartString();
    } finally {
      free(value);
      error.value = nullptr;
    }
  }
}

class SavedFolderFile {
  SavedFolderFile._(this.version, this.source, this.unchanged, this.discard);
  final LocalFile version;
  final RangeSource source;

  /// Full-resolution native mtime/size on the same held object. Not a hash or
  /// an immutable snapshot; deliberately restored timestamps are not detected.
  final bool Function() unchanged;

  /// Removes this selected object only, through an admitted folder. The caller
  /// supplies a fresh protocol incoming capture in the same parent. The source
  /// remains caller-owned and must be disposed after this synchronous operation.
  final bool Function(NativeFolderSession, String, String) discard;
}

/// An admitted, pinned root. Every producer/scan uses this same native
/// admission. A host must keep it open across recovery AND enumeration, and
/// close it in finally, including when its async work throws.
///
/// A supplied library is the explicit test seam used by other fs-beneath
/// bindings. The default path uses verifiedVeilLibrary's ABI gate;
/// missing symbols or an old library never select a pathname-rename fallback.
class NativeFolderSession {
  NativeFolderSession._(
    this.root,
    this._api,
    this._handle, [
    this._workerLibrary,
  ]);
  final int? _workerLibrary;
  final String root;
  final _Api _api;
  Pointer<Void> _handle;

  /// The worker uses the identical verified library image. Ownership of the
  /// native admission remains with this object; every operation is joined
  /// before the caller is allowed to close it.
  static Future<NativeFolderSession> openAsync(
    String root, {
    DynamicLibrary? lib,
  }) async {
    if (lib != null) return open(root, lib: lib);
    final _Api api;
    final int image;
    try {
      final verified = verifiedVeilLibrary();
      api = _Api(verified);
      image = _folderLibraryAddress(verified);
    } catch (_) {
      throw const FolderFsFailure(FolderFsFailureKind.unavailable);
    }
    final address = await _openFolderWorker(root, image);
    return NativeFolderSession._(
      root,
      api,
      Pointer<Void>.fromAddress(address),
      image,
    );
  }

  Future<void> checkRootAsync() async {
    final image = _workerLibrary;
    if (image == null) return checkRoot();
    await _checkFolderWorker(root, _live.address, image);
  }

  Future<void> recoverBeforeScanAsync() async {
    final image = _workerLibrary;
    if (image == null) return recoverBeforeScan();
    await _recoverFolderWorker(root, _live.address, image, null);
  }

  Future<void> recoverBeforePublishAsync(String target) async {
    final image = _workerLibrary;
    if (image == null) return recoverBeforePublish(target);
    await _recoverFolderWorker(root, _live.address, image, target);
  }

  Future<bool> prepareIncomingAsync(
    String incoming,
    String prepared,
    int size,
    int chunkBytes,
  ) async {
    final image = _workerLibrary;
    if (image == null) {
      return _copyIncoming(incoming, prepared, size, chunkBytes);
    }
    return _copyFolderWorker(
      root,
      _live.address,
      image,
      incoming,
      prepared,
      size,
      chunkBytes,
    );
  }

  Future<bool> _copyIncoming(
    String incoming,
    String prepared,
    int size,
    int chunkBytes,
  ) async {
    final sink = createIncoming(incoming);
    RandomAccessFile? input;
    try {
      input = await File(prepared).open();
      for (var offset = 0; offset < size;) {
        final chunk = await input.read((size - offset).clamp(0, chunkBytes));
        if (chunk.isEmpty) return false;
        await sink.writeFrom(chunk);
        offset += chunk.length;
      }
      await sink.flush();
      return true;
    } finally {
      try {
        await input?.close();
      } finally {
        await sink.close();
      }
    }
  }

  Future<void> closeAsync() async {
    final image = _workerLibrary;
    if (image == null) return close();
    if (_handle == nullptr) return;
    final address = _handle.address;
    _handle = nullptr;
    await _closeFolderWorker(root, address, image);
  }

  Future<LocalFile> publishAsync(
    String path,
    String incoming, {
    required LocalFile? expected,
  }) async {
    final image = _workerLibrary;
    if (image == null) return publish(path, incoming, expected: expected);
    return _publishFolderWorker(
      root,
      _live.address,
      image,
      path,
      incoming,
      expected,
    );
  }

  static NativeFolderSession open(String root, {DynamicLibrary? lib}) {
    _validate(root);
    final _Api api;
    try {
      api = _Api(lib ?? verifiedVeilLibrary());
    } catch (_) {
      throw const FolderFsFailure(FolderFsFailureKind.unavailable);
    }
    final path = root.toNativeUtf8();
    final error = calloc<Pointer<Utf8>>();
    try {
      final handle = api.open(path, error);
      final refusal = api.takeError(error);
      if (handle == nullptr) {
        // The installed native ABI returns Rust I/O errors as text. Use only
        // stable numeric suffixes, discarding the message and any path in it.
        throw api.failure(refusal, FolderFsFailureKind.unavailable);
      }
      return NativeFolderSession._(root, api, handle);
    } finally {
      calloc.free(path);
      calloc.free(error);
    }
  }

  static void _validate(String value) {
    if (value.contains('\u0000')) {
      throw const FormatException('Invalid folder path');
    }
    // UTF-8 encoding replaces unpaired UTF-16 surrogates. Refuse that lossy
    // conversion rather than let a remote name select another real filename.
    final units = value.codeUnits;
    for (var i = 0; i < units.length; i++) {
      final unit = units[i];
      if (unit >= 0xd800 && unit <= 0xdbff) {
        if (++i >= units.length || units[i] < 0xdc00 || units[i] > 0xdfff) {
          throw const FormatException('Invalid folder path');
        }
      } else if (unit >= 0xdc00 && unit <= 0xdfff) {
        throw const FormatException('Invalid folder path');
      }
    }
  }

  Pointer<Void> get _live {
    if (_handle == nullptr) throw StateError('Folder admission is closed');
    return _handle;
  }

  void checkRoot() {
    final handle = _live;
    final path = root.toNativeUtf8();
    final error = calloc<Pointer<Utf8>>();
    try {
      final matches = _api.matches(handle, path, error);
      final refusal = _api.takeError(error);
      if (!matches) {
        throw _api.failure(refusal, FolderFsFailureKind.rootChanged);
      }
    } finally {
      calloc.free(path);
      calloc.free(error);
    }
  }

  /// Discover only this protocol's intents, without entering hidden user
  /// directories or following links. Native recovery validates every record
  /// and walks from the pinned root; this discovery grants no write authority.
  /// An unreadable/invalid recovery state refuses the scan in its entirety.
  Future<void> recoverBeforeScan() => _recoverDirectory('', recursive: true);

  /// Only this target's parent can affect its replacement. Do not re-walk the
  /// whole tree for every downloaded file: full recovery belongs to the scan.
  Future<void> recoverBeforePublish(String target) {
    _validate(target);
    final parts = target.replaceAll(r'\', '/').split('/');
    if (parts.any((part) => part.isEmpty || part == '.' || part == '..')) {
      throw const FormatException('Invalid folder path');
    }
    final parent = parts.take(parts.length - 1).join('/');
    return _recoverDirectory(
      parent.isEmpty ? '' : '$parent/',
      recursive: false,
      allowMissing: true,
    );
  }

  Future<void> _recoverDirectory(
    String prefix, {
    required bool recursive,
    bool allowMissing = false,
  }) async {
    checkRoot();
    final intent = RegExp(r'^\.xveil-[0-9a-f]{32}\.intent$');
    Future<void> walk(Directory directory, String prefix) async {
      final entries = directory.listSync(followLinks: false);
      for (final entry in entries) {
        final name = entry.uri.pathSegments.where((s) => s.isNotEmpty).last;
        final relative = '$prefix$name';
        if (intent.hasMatch(name)) {
          // A link bearing an intent name must be refused, not skipped as
          // evidence of an empty directory. The native walk refuses it.
          recover(relative);
        } else if (recursive &&
            entry is Directory &&
            !folderMirrorSkipsName(name)) {
          // A POSIX directory can literally contain a backslash; it is not
          // the separator accepted by the cross-platform relative-path ABI.
          if (name.contains(r'\')) {
            throw const FolderFsFailure(FolderFsFailureKind.recovery);
          }
          await walk(entry, '$relative/');
        }
      }
    }

    try {
      final directory = Directory(prefix.isEmpty ? root : '$root/$prefix');
      if (allowMissing &&
          FileSystemEntity.typeSync(directory.path, followLinks: false) ==
              FileSystemEntityType.notFound) {
        checkRoot();
        return;
      }
      await walk(directory, prefix);
      checkRoot();
    } on FolderFsFailure {
      rethrow;
    } on FileSystemException catch (error) {
      throw FolderFsFailure(
        FolderFsFailureKind.recovery,
        accessDenied: fileSystemAccessDenied(error),
      );
    }
  }

  bool recover(String relativeIntent) {
    _validate(relativeIntent);
    final handle = _live;
    final path = relativeIntent.toNativeUtf8();
    final error = calloc<Pointer<Utf8>>();
    try {
      final result = _api.recover(handle, path, error);
      final refusal = _api.takeError(error);
      if (result < 0) {
        throw _api.failure(refusal, FolderFsFailureKind.recovery);
      }
      return result == 1;
    } finally {
      calloc.free(path);
      calloc.free(error);
    }
  }

  SavedFolderFile? openSaved(String relative) {
    _validate(relative);
    final handle = _live;
    final path = relative.toNativeUtf8();
    final size = calloc<Uint64>();
    final modified = calloc<Int64>();
    final error = calloc<Pointer<Utf8>>();
    try {
      final file = _api.openSaved(handle, path, size, modified, error);
      final hadError = error.value != nullptr;
      final refusal = _api.takeError(error);
      if (file == nullptr) {
        if (!hadError) return null;
        throw _api.failure(refusal, FolderFsFailureKind.reading);
      }
      final reader = _api.reader.own(file, size.value);
      var closed = false;
      return SavedFolderFile._(
        LocalFile(
          path: relative,
          size: size.value,
          modifiedAtMs: modified.value,
        ),
        RangeSource(
          size: reader.size,
          read: reader.read,
          close: () async {
            if (closed) return;
            closed = true;
            await reader.close();
          },
        ),
        () {
          if (closed) throw StateError('Saved source is closed');
          final err = calloc<Pointer<Utf8>>();
          try {
            final result = _api.unchanged(file, err);
            final refusal = _api.takeError(err);
            if (result < 0) {
              throw _api.failure(refusal, FolderFsFailureKind.reading);
            }
            return result == 1;
          } finally {
            calloc.free(err);
          }
        },
        (scope, relative, quarantine) {
          if (closed) throw StateError('Saved source is closed');
          _validate(relative);
          _validate(quarantine);
          scope.checkRoot();
          final path = relative.toNativeUtf8();
          final spare = quarantine.toNativeUtf8();
          final err = calloc<Pointer<Utf8>>();
          try {
            final result = _api.discard(scope._live, path, file, spare, err);
            final refusal = _api.takeError(err);
            if (result < 0) {
              throw _api.failure(refusal, FolderFsFailureKind.cleanup);
            }
            scope.checkRoot();
            return result == 1;
          } finally {
            calloc.free(path);
            calloc.free(spare);
            calloc.free(err);
          }
        },
      );
    } finally {
      calloc.free(path);
      calloc.free(size);
      calloc.free(modified);
      calloc.free(error);
    }
  }

  VeilCreatedSink createIncoming(String incoming) {
    _validate(incoming);
    final handle = _live;
    final path = incoming.toNativeUtf8();
    final error = calloc<Pointer<Utf8>>();
    try {
      final file = _api.createIncoming(handle, path, error);
      final refusal = _api.takeError(error);
      if (file == nullptr) {
        throw _api.failure(refusal, FolderFsFailureKind.preparation);
      }
      return _api.writer.own(file);
    } finally {
      calloc.free(path);
      calloc.free(error);
    }
  }

  LocalFile publish(
    String path,
    String incoming, {
    required LocalFile? expected,
  }) {
    _validate(path);
    _validate(incoming);
    if (expected != null && expected.size < 0) {
      throw const FormatException('Invalid file size');
    }
    final handle = _live;
    final destination = path.toNativeUtf8();
    final prepared = incoming.toNativeUtf8();
    final size = calloc<Uint64>();
    final modified = calloc<Int64>();
    final error = calloc<Pointer<Utf8>>();
    try {
      final result = _api.publish(
        handle,
        destination,
        prepared,
        expected != null,
        expected?.size ?? 0,
        expected?.modifiedAtMs ?? 0,
        size,
        modified,
        error,
      );
      final refusal = _api.takeError(error);
      if (result == 0) throw const FolderSyncLocalChanged();
      if (result != 1) {
        throw _api.failure(refusal, FolderFsFailureKind.publication);
      }
      return LocalFile(
        path: path,
        size: size.value,
        modifiedAtMs: modified.value,
      );
    } finally {
      calloc.free(destination);
      calloc.free(prepared);
      calloc.free(size);
      calloc.free(modified);
      calloc.free(error);
    }
  }

  void close() {
    if (_handle == nullptr) return;
    final handle = _handle;
    _handle = nullptr;
    _api.close(handle);
  }
}

int _folderLibraryAddress(DynamicLibrary library) =>
    library.lookup<NativeFunction<_OpenNative>>('veil_fs_folder_open').address;

DynamicLibrary _folderWorkerLibrary(int image) {
  // Worker isolates have their own preload cache. Reuse the ordinary loader
  // when the already-loaded image is not exposed by DynamicLibrary.process.
  DynamicLibrary library;
  try {
    library = verifiedVeilLibrary();
  } catch (_) {
    if (!loadNativeLib('veilclient_ffi', envVar: 'VEIL_FFI_DYLIB')) {
      throw const FolderFsFailure(FolderFsFailureKind.unavailable);
    }
    library = verifiedVeilLibrary();
  }
  if (_folderLibraryAddress(library) != image) {
    throw const FolderFsFailure(FolderFsFailureKind.unavailable);
  }
  return library;
}

NativeFolderSession _borrowFolder(String root, int address, int image) =>
    NativeFolderSession._(
      root,
      _Api(_folderWorkerLibrary(image)),
      Pointer<Void>.fromAddress(address),
    );

Future<int> _openFolderWorker(String root, int image) => Isolate.run(() {
  final scope = NativeFolderSession.open(
    root,
    lib: _folderWorkerLibrary(image),
  );
  final address = scope._live.address;
  scope._handle = nullptr;
  return address;
});

Future<void> _checkFolderWorker(String root, int address, int image) =>
    Isolate.run(() {
      _borrowFolder(root, address, image).checkRoot();
    });

Future<void> _recoverFolderWorker(
  String root,
  int address,
  int image,
  String? target,
) => Isolate.run(() async {
  final folder = _borrowFolder(root, address, image);
  if (target == null) {
    await folder.recoverBeforeScan();
  } else {
    await folder.recoverBeforePublish(target);
  }
});

Future<LocalFile> _publishFolderWorker(
  String root,
  int address,
  int image,
  String path,
  String incoming,
  LocalFile? expected,
) => Isolate.run(
  () => _borrowFolder(
    root,
    address,
    image,
  ).publish(path, incoming, expected: expected),
);

Future<bool> _copyFolderWorker(
  String root,
  int address,
  int image,
  String incoming,
  String prepared,
  int size,
  int chunkBytes,
) => Isolate.run(
  () => _borrowFolder(
    root,
    address,
    image,
  )._copyIncoming(incoming, prepared, size, chunkBytes),
);
Future<void> _closeFolderWorker(String root, int address, int image) =>
    Isolate.run(() {
      _borrowFolder(root, address, image).close();
    });
