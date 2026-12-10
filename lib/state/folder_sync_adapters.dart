import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import '../data/folder_scan.dart';
import '../data/folder_file_metadata.dart';
import '../data/folder_publication.dart';
import '../data/veil_stack.dart'
    show
        createPrivateStagingDirectory,
        RuntimeDirectoryRefusal,
        RuntimeDirNotPrivate;
import '../domain/cloud.dart';
import '../domain/content_manifest.dart';
import '../domain/folder_sync.dart';
import 'cloud_service.dart';
import '../domain/range_source.dart';
import 'folder_sync_engine.dart';
import '../data/fs_beneath.dart';

/// The path a mirrored file may occupy under a sync root, or null if it may
/// not occupy one at all.
///
/// Mirror paths are built from CLOUD ITEM NAMES, and a cloud item can be
/// created by any device linked to the account — including one that has been
/// compromised. Nothing upstream constrains a name to a single path component,
/// so `../../.ssh/authorized_keys` arrives here as an ordinary string and used
/// to be concatenated straight into `File('$root/$path')`. The write is
/// temp-then-rename, so it would have landed atomically on whatever it hit.
///
/// Rejected, component by component, rather than sanitised: silently rewriting
/// a hostile name into a nearby legal one still creates a file the user never
/// asked for, and leaves the mirror disagreeing with the cloud about where
/// that item lives.
///
///  * an absolute path, a Windows drive (`C:`) or a UNC prefix — it is not
///    relative to anything, let alone to this root;
///  * `.` and `..` in any position, and an empty component (`a//b`);
///  * a separator INSIDE a component, which is how a name smuggles depth;
///  * anything that, once joined, does not resolve back inside the root;
///  * any EXISTING component that is a symlink.
///
/// The last one used to be claimed by the containment check and was not
/// delivered by it: `.absolute` makes a path absolute, it does not resolve
/// links, so a directory inside the root pointing outward passed as contained.
/// A compromised linked device cannot create that symlink itself — the scanner
/// skips links — but given one, it chose where a write landed.
///
/// A residual TOCTOU remains: a component checked here can become a symlink
/// before the write. Closing that needs descriptor-relative `openat` with
/// `O_NOFOLLOW`, which `dart:io` does not expose; rejecting known links is the
/// part reachable from here, and it is stated rather than implied.
String? mirrorPathWithin(String root, String path) {
  if (path.isEmpty) return null;
  // Windows accepts both separators; normalise before splitting so a
  // backslash cannot hide a component boundary from the checks below.
  final normalised = path.replaceAll('\\', '/');
  if (normalised.startsWith('/')) return null; // absolute
  if (normalised.length >= 2 && normalised[1] == ':') return null; // drive
  final parts = normalised.split('/');
  for (final part in parts) {
    if (part.isEmpty || part == '.' || part == '..') return null;
    // The scanner SKIPS names carrying the scratch suffix, so a remote file
    // named that way would be written and then be invisible to every later
    // pass — present on disk, absent from the mirror's view of itself, and
    // silently re-downloaded forever (audit XV-13).
    if (part.endsWith(kPartialSuffix)) return null;
  }
  final joined = '$root/${parts.join('/')}';
  // Containment on the STRING. `..` is already gone, so this mostly guards
  // against a root that is not a prefix of itself after normalisation.
  // Compared with a trailing separator so `/roots` does not pass as a child of
  // `/root`.
  final rootReal = Directory(root).absolute.path;
  final prefix = rootReal.endsWith('/') ? rootReal : '$rootReal/';
  if (!File(joined).absolute.path.startsWith(prefix)) return null;
  // Containment on the FILESYSTEM: no component that already exists may be a
  // symlink. Checked with `followLinks: false` — the point is to see the link
  // itself, not what it points at. Non-existent components are fine: they will
  // be created as real directories by the writer.
  var probe = rootReal.endsWith('/')
      ? rootReal.substring(0, rootReal.length - 1)
      : rootReal;
  for (final part in parts) {
    probe = '$probe/$part';
    if (FileSystemEntity.typeSync(probe, followLinks: false) ==
        FileSystemEntityType.link) {
      return null;
    }
  }
  return joined;
}

/// [FolderSyncCloud] over the real [CloudService].
///
/// Only FILES are mirrored. A note carries a revision DAG that a folder cannot
/// represent — writing one out as a text file and reading it back would
/// collapse its branches into whatever the disk happened to hold, which is the
/// silent conflict resolution the whole design refuses.
class CloudServiceFolderSync
    implements FolderSyncCloud, FolderSyncRepairCloud, FolderSyncContentProofCloud {
  CloudServiceFolderSync(this._cloud);

  final CloudService _cloud;

  @override
  Future<List<RemoteFile>> list(String? folderId) async {
    final paths = _folderPaths(folderId);
    final files = <RemoteFile>[];
    for (final item in await _cloud.listItems()) {
      if (item.deleted || item.kind != CloudItemKind.file) continue;
      final cid = item.contentId;
      if (cid == null) continue;
      final prefix = paths[item.folderId];
      if (prefix == null) continue; // outside this pair's subtree
      final path = prefix.isEmpty ? item.name : '$prefix/${item.name}';
      // A name the local scanner will never return. Listing it would have the
      // plan download something the next pass cannot see, and a file the scan
      // cannot see reads as one the user deleted (report24 XV24-03).
      if (folderMirrorSkipsPath(path)) continue;
      files.add(
        RemoteFile(
          path: path,
          itemId: item.id,
          contentId: cid,
          size: item.size,
          modifiedAtMs: item.modifiedAtMs,
        ),
      );
    }
    return files;
  }

  @override
  Future<RemoteFile> upload({
    required String path,
    required String? folderId,
    required String? existingItemId,
    required int size,
    required Future<Uint8List> Function(int offset, int length) readRange,
    void Function()? checkCurrent,
    void Function()? beforePublish,
  }) async {
    final segments = path.split('/');
    final name = segments.removeLast();
    checkCurrent?.call();
    final parent = await _ensureFolderChain(folderId, segments, checkCurrent);
    checkCurrent?.call();

    // The reader is passed straight through: the cloud has always chunked its
    // own writes, and the adapter used to defeat that by materialising the
    // file just to hand back slices of the copy.
    final item = existingItemId == null
        ? await _cloud.importContent(
            name: name,
            size: size,
            readRange: readRange,
            folderId: parent,
            beforePublish: beforePublish,
          )
        : await _cloud.replaceContent(
            itemId: existingItemId,
            size: size,
            readRange: readRange,
            beforePublish: beforePublish,
          );
    return RemoteFile(
      path: path,
      itemId: item.id,
      contentId: item.contentId!,
      size: item.size,
      modifiedAtMs: item.modifiedAtMs,
    );
  }

  @override
  Future<ContentManifest?> retainedManifest(SyncedFile base) =>
      _cloud.retainedFolderSyncManifest(base.contentId, base.size);

  @override
  Future<bool> needsRepair(RemoteFile expected) =>
      _cloud.needsIncompleteFileRepair(
        itemId: expected.itemId,
        contentId: expected.contentId,
        size: expected.size,
        modifiedAtMs: expected.modifiedAtMs,
      );

  @override
  Future<RemoteFile?> repair({
    required RemoteFile expected,
    required Future<Uint8List> Function(int offset, int length) readRange,
    void Function()? beforePublish,
    void Function()? onProgress,
  }) async {
    final restored = await _cloud.restoreIncompleteFile(
      itemId: expected.itemId,
      contentId: expected.contentId,
      size: expected.size,
      modifiedAtMs: expected.modifiedAtMs,
      readRange: readRange,
      beforePublish: beforePublish,
      onProgress: onProgress,
    );
    return restored == null ? null : expected;
  }

  @override
  Future<RangeSource?> openDownload(String itemId) async {
    final item = (await _cloud.listItems()).where((i) => i.id == itemId);
    if (item.isEmpty) return null;
    final target = item.first;
    // As with an ordinary file export, presence is not integrity. Bind the
    // download to the exact manifest before a folder pass can replace a
    // local version or record its remote content identity in the base.
    final manifest = await _cloud.prepareFileExport(target);
    if (manifest == null) return null;
    // Read up to 2 MiB of complete pieces with one storage metadata lookup.
    // Adaptive pieces larger than that are read alone. The source hands out
    // copies, so neither a caller nor another coalesced export can mutate
    // this source's verified plaintext cache.
    const batchBytes = 2 * 1024 * 1024;
    final piecesPerBatch = max(1, batchBytes ~/ manifest.pieceSize);
    Uint8List? cached;
    var cachedOffset = -1;
    var closed = false;
    void clearCache() {
      cached?.fillRange(0, cached!.length, 0);
      cached = null;
      cachedOffset = -1;
    }

    return RangeSource(
      size: manifest.size,
      read: (offset, length) async {
        if (closed ||
            _cloud.isClosed ||
            offset < 0 ||
            offset > manifest.size ||
            length < 0) {
          clearCache();
          return null;
        }
        if (length == 0 || offset == manifest.size) return Uint8List(0);
        final index = offset ~/ manifest.pieceSize;
        if (cached == null ||
            offset < cachedOffset ||
            offset >= cachedOffset + cached!.length) {
          final start = index * manifest.pieceSize;
          final endIndex = min(manifest.pieceCount, index + piecesPerBatch);
          final end = min(manifest.size, endIndex * manifest.pieceSize);
          final bytes = await _cloud.readContentRange(
            target,
            start,
            end - start,
          );
          if (closed || _cloud.isClosed || bytes == null) return null;
          if (bytes.length != end - start) {
            throw const CloudFileIntegrityFailure();
          }
          // AsyncReadScope can hand the same bytes to several callers. Take
          // ownership before verifying/caching, and never wipe their buffer.
          final owned = Uint8List.fromList(bytes);
          for (var i = index; i < endIndex; i++) {
            final within = (i - index) * manifest.pieceSize;
            if (!manifest.verifyPiece(
              i,
              Uint8List.sublistView(
                owned,
                within,
                within + manifest.pieceLength(i),
              ),
            )) {
              owned.fillRange(0, owned.length, 0);
              throw const CloudFileIntegrityFailure();
            }
          }
          clearCache();
          cached = owned;
          cachedOffset = start;
        }
        final bytes = cached!;
        final within = offset - cachedOffset;
        final take = min(length, bytes.length - within);
        return Uint8List.fromList(
          Uint8List.sublistView(bytes, within, within + take),
        );
      },
      close: () async {
        closed = true;
        clearCache();
      },
    );
  }

  @override
  Future<void> delete(String itemId, {void Function()? beforeMutation}) =>
      _cloud.deleteItem(itemId, beforeMutation: beforeMutation);

  @override
  Future<void> rename(
    String itemId,
    String path, {
    void Function()? beforeMutation,
  }) async {
    final segments = path.split('/');
    final name = segments.removeLast();
    final items = (await _cloud.listItems()).where((i) => i.id == itemId);
    if (items.isEmpty) return;
    final current = items.first;
    final parent = await _ensureFolderChain(
      _rootOf(current),
      segments,
      null,
      beforeMutation,
    );
    if (current.folderId != parent) {
      await _cloud.moveItemToFolder(
        itemId,
        parent,
        beforeMutation: beforeMutation,
      );
    }
    if (current.name != name) {
      await _cloud.renameItem(itemId, name, beforeMutation: beforeMutation);
    }
  }

  /// The pair's root as seen from an item already inside it: walking up from
  /// the item is what keeps a rename inside the pair rather than relocating
  /// the file to the cloud root.
  String? _rootOf(CloudItem item) {
    final folderId = item.folderId;
    if (folderId == null) return null;
    final chain = _cloud.folderPath(folderId);
    return chain.isEmpty ? null : chain.first.id;
  }

  /// folderId -> path relative to [root], for [root] and everything under it.
  Map<String?, String> _folderPaths(String? root) {
    final folders = _cloud.listFolders();
    final byId = {for (final folder in folders) folder.id: folder};
    final paths = <String?, String>{root: ''};
    for (final folder in folders) {
      final segments = <String>[];
      String? cursor = folder.id;
      var reachedRoot = false;
      // Bounded by the folder count: a cycle in the parent chain would
      // otherwise hang the scan, and a cycle is cheap for a remote peer to
      // create.
      for (var hops = 0; hops <= folders.length && cursor != null; hops++) {
        if (cursor == root) {
          reachedRoot = true;
          break;
        }
        final node = byId[cursor];
        if (node == null || node.deleted) break;
        segments.insert(0, node.name);
        cursor = node.parentId;
      }
      if (cursor == null && root == null) reachedRoot = true;
      if (reachedRoot) paths[folder.id] = segments.join('/');
    }
    return paths;
  }

  Future<String?> _ensureFolderChain(
    String? root,
    List<String> segments, [
    void Function()? checkCurrent,
    void Function()? beforeCreate,
  ]) async {
    var parent = root;
    for (final segment in segments) {
      checkCurrent?.call();
      if (segment.isEmpty) continue;
      final existing = _cloud
          .childFolders(parent)
          .where((f) => !f.deleted && f.name == segment);
      parent = existing.isNotEmpty
          ? existing.first.id
          : (await _cloud.createFolder(
              segment,
              parentId: parent,
              beforeMutation: beforeCreate ?? checkCurrent,
            )).id;
    }
    return parent;
  }
}

/// [FolderSyncDisk] over the real file system.
/// Bytes moved per hop when mirroring a file to or from disk. Bounds the peak
/// at one chunk rather than one file.
const int kFolderSyncChunkBytes = 256 * 1024;

class LocalFolderSyncDisk implements FolderSyncDisk, FolderSyncRootBoundDisk {
  const LocalFolderSyncDisk({this.library, this.verifyRoot});

  final FutureOr<void> Function()? verifyRoot;

  @override
  FolderSyncDisk bindRoot(FutureOr<void> Function() verifyRoot) =>
      LocalFolderSyncDisk(library: library, verifyRoot: verifyRoot);

  Future<NativeFolderSession> _openScope(String root) async {
    await verifyRoot?.call();
    final scope = await NativeFolderSession.openAsync(root, lib: library);
    try {
      await verifyRoot?.call();
      await scope.checkRootAsync();
      return scope;
    } catch (_) {
      await scope.closeAsync();
      rethrow;
    }
  }

  /// Explicit FS-only fixture seam. Production always uses the verified SDK.
  final DynamicLibrary? library;

  @override
  Future<FolderScan> scan(String root) async {
    await verifyRoot?.call();
    if (!await Directory(root).exists() && verifyRoot == null) {
      return _scanOnWorker(root);
    }
    final scope = await _openScope(root);
    try {
      await scope.recoverBeforeScanAsync();
      final result = await _scanOnWorker(root);
      await scope.checkRootAsync();
      await verifyRoot?.call();
      return result;
    } finally {
      await scope.closeAsync();
    }
  }

  @override
  Future<RangeSource?> openRead(String root, String path) async {
    // THROUGH THE ROOT, not through a name checked a moment ago.
    //
    // `mirrorPathWithin` decides by NAME that the path stays inside the
    // mirrored folder, and the open that follows resolves that name again —
    // so a local writer that re-points an intermediate component between the
    // two hands this read a file from outside the root, and the bytes go up
    // to the cloud (report27 X14). The native walk opens each component
    // beneath a held directory handle with no symlink to follow, which is the
    // same guarantee the CREATE side already uses.
    //
    // Shared roots may contain entries changed by other accounts. Reads
    // require the native walk even when the SDK cannot perform it.
    await verifyRoot?.call();
    final beneath = await veilOpenBeneath(root, path, lib: library);
    try {
      await verifyRoot?.call();
    } catch (_) {
      await beneath.source?.close();
      rethrow;
    }
    final source = beneath.source;
    if (source == null) {
      return switch (beneath.refusal) {
        VeilBeneathRefusal.missing => null,
        VeilBeneathRefusal.accessDenied => throw const FolderSyncReadFailure(
          FolderSyncAccessRefusal.accessDenied,
        ),
        _ => throw const FolderSyncReadFailure(
          FolderSyncAccessRefusal.cannotVerify,
        ),
      };
    }
    return RangeSource(
      size: source.size,
      read: source.read,
      close: source.close,
    );
  }

  /// Download outside the folder admission. Only a fully prepared local copy
  /// enters the pinned-root publisher, which preserves the displaced version.
  @override
  Future<bool> writeFrom(String root, String path, RangeSource source) async =>
      await writeChecked(
        root,
        path,
        source,
        expected: await stat(root, path),
      ) !=
      null;

  @override
  Future<LocalFile?> writeChecked(
    String root,
    String path,
    RangeSource source, {
    required LocalFile? expected,
  }) async {
    if (await _mirrorPathOnWorker(root, path) == null) return null;
    await _requireVersion(root, path, expected);
    // Private staging keeps slow/failed network reads out of the root-wide
    // admission. No user target or parent directory is touched during download.
    final Directory staging;
    try {
      staging = createPrivateStagingDirectory(
        Directory.systemTemp.path,
        'xveil-folder-stage',
      );
    } on RuntimeDirNotPrivate catch (error) {
      throw FolderFsFailure(
        FolderFsFailureKind.preparation,
        accessDenied: error.refusal == RuntimeDirectoryRefusal.accessDenied,
      );
    }
    try {
      final prepared = File('${staging.path}/payload');
      final output = await prepared.open(mode: FileMode.writeOnly);
      var written = 0;
      try {
        await for (final chunk in rangeChunks(
          source,
          0,
          source.size,
          chunkBytes: kFolderSyncChunkBytes,
        )) {
          await output.writeFrom(chunk);
          written += chunk.length;
        }
        await output.flush();
      } on RangeSourceUnreadable {
        return null;
      } finally {
        await output.close();
      }
      if (written != source.size) return null;
      final scope = await _openScope(root);
      try {
        await scope.recoverBeforePublishAsync(path);
        await _requireVersion(root, path, expected);
        final random = Random.secure();
        final tag = List.generate(
          16,
          (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join();
        final parts = path.replaceAll(r'\', '/').split('/');
        final incoming = [
          ...parts.take(parts.length - 1),
          '.xveil-$tag.incoming',
        ].join('/');
        if (!await scope.prepareIncomingAsync(
          incoming,
          prepared.path,
          source.size,
          kFolderSyncChunkBytes,
        )) {
          return null;
        }
        await scope.checkRootAsync();
        await _requireVersion(root, path, expected);
        // Native compares the actual displaced object and installs with
        // destination exclusion. A last-window writer is never erased by a
        // pathname rename. The returned stamp belongs to the incoming file.
        return await scope.publishAsync(path, incoming, expected: expected);
      } finally {
        await scope.closeAsync();
      }
    } finally {
      await staging.delete(recursive: true);
    }
  }

  Future<void> _requireVersion(
    String root,
    String path,
    LocalFile? expected,
  ) async {
    if (!sameFolderSyncVersion(expected, await stat(root, path))) {
      throw const FolderSyncLocalChanged();
    }
  }

  @override
  Future<void> remove(
    String root,
    String path, {
    void Function()? beforeMutation,
  }) async {
    await verifyRoot?.call();
    beforeMutation?.call();
    await _removeOnWorker(root, path);
  }

  @override
  Future<LocalFile?> stat(String root, String path) async {
    await verifyRoot?.call();
    // SAME RESOLVER as write and remove (audit XV-12). This built the path by
    // concatenation, so a name the writer would refuse still had its metadata
    // read — `..` segments and absolute paths included. One resolver for every
    // operation, or the refusal is only as good as the least careful caller.
    // IOOverrides belongs to the calling isolate. Preserve an explicit
    // override; ordinary filesystem access is dispatched to a worker.
    if (IOOverrides.current != null) return _statFile(root, path);
    return _statOnWorker(root, path);
  }
}

Future<FolderScan> _scanOnWorker(String root) =>
    Isolate.run(() => scanFolder(Directory(root)));
Future<String?> _mirrorPathOnWorker(String root, String path) =>
    Isolate.run(() => mirrorPathWithin(root, path));
Future<LocalFile?> _statOnWorker(String root, String path) =>
    Isolate.run(() => _statFile(root, path));
LocalFile? _statFile(String root, String path) {
  final resolved = mirrorPathWithin(root, path);
  if (resolved == null) return null;
  return readFolderFileMetadata(File(resolved), path);
}

Future<void> _removeOnWorker(String root, String path) => Isolate.run(() {
  final resolved = mirrorPathWithin(root, path);
  if (resolved == null) return;
  final file = File(resolved);
  if (file.existsSync()) file.deleteSync();
  // Prune the directories the file left behind, but never the pair's root:
  // a mirror that removes the folder the user pointed at looks like the
  // feature uninstalled itself.
  var dir = file.parent;
  while (dir.path.length > root.length && dir.existsSync()) {
    if (dir.listSync().isNotEmpty) break;
    dir.deleteSync();
    dir = dir.parent;
  }
});
