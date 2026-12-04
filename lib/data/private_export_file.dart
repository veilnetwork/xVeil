part of 'serve_source.dart';

enum _ExportFileCommand { write, flush, close }

typedef _ExportFileCall = (_ExportFileCommand, Uint8List?, SendPort);
typedef _ExportFileVersion = ({
  int size,
  DateTime modified,
  DateTime changed,
  int mode,
});
typedef _ExportFileReady = (
  SendPort,
  String,
  ManagedPathWitness,
  _ExportFileVersion,
);
typedef _ExportFileReply = (int, _ExportFileVersion, bool, Object?);

/// An exclusively created staging file. Its worker keeps the creation handle
/// for all writes and the final flush, including on slow external volumes.
final class PrivateExportFile {
  PrivateExportFile._(
    this.path,
    this._identity,
    this.witness,
    this._version,
    this._requests,
    this._isolate,
    this._watch,
  );

  final String path, _identity;
  final ManagedPathWitness witness;
  final SendPort _requests;
  final Isolate _isolate;
  final WorkerDeath _watch;
  _ExportFileVersion _version;
  int _lastReply = 0;
  Future<void>? _closing;
  bool _mayContainBytes = false;

  static Future<PrivateExportFile> open(String path) async {
    final owner = Isolate.current;
    final (:isolate, :watch, :reply) = await WorkerDeath.spawn(
      _servePrivateExport,
      (send) => (owner, path, send),
      worker: 'export file',
    );
    if (reply is _ExportFileReady) {
      final (requests, identity, witness, version) = reply;
      return PrivateExportFile._(
        path,
        identity,
        witness,
        version,
        requests,
        isolate,
        watch,
      );
    }
    watch.dispose();
    isolate.kill(priority: Isolate.immediate);
    throw reply ?? ManagedFsFailure(ManagedFsFailureKind.io, path: path);
  }

  void verifyVersion() =>
      _requirePrivateExportVersion(path, _identity, _version);

  /// The final ACL can change the metadata of the staged file.
  void applyAccessPolicy(void Function() apply) {
    verifyVersion();
    void refreshMetadata() {
      final current = _readPrivateExportVersion(path, _identity);
      if (current.size != _version.size ||
          current.modified != _version.modified) {
        throw ManagedFsFailure(ManagedFsFailureKind.changed, path: path);
      }
      _version = current;
    }

    try {
      apply();
    } catch (_) {
      try {
        refreshMetadata();
      } catch (_) {
        // Preserve the original access-policy failure.
      }
      rethrow;
    }
    refreshMetadata();
  }

  Future<void> write(Uint8List bytes) {
    if (bytes.isNotEmpty) _mayContainBytes = true;
    return _call(_ExportFileCommand.write, bytes);
  }

  Future<void> flush() => _call(_ExportFileCommand.flush);

  Future<void> close() =>
      _closing ??= _call(_ExportFileCommand.close).whenComplete(() {
        _watch.dispose();
        _isolate.kill(priority: Isolate.immediate);
      });

  /// Only delete the entry that still names our creation handle.
  void discard() {
    if (!_discardPrivateExport(path, _identity, _version) && _mayContainBytes) {
      throw ManagedFsFailure(ManagedFsFailureKind.changed, path: path);
    }
  }

  Future<void> _call(_ExportFileCommand command, [Uint8List? bytes]) async {
    if (_closing != null) throw StateError('Export file is closing');
    final reply = ReceivePort();
    try {
      _requests.send((command, bytes, reply.sendPort));
      final result = await _watch.race(reply.first);
      if (result is! _ExportFileReply) {
        throw ManagedFsFailure(ManagedFsFailureKind.io, path: path);
      }
      final (sequence, version, mayContainBytes, failure) = result;
      if (sequence > _lastReply) {
        _lastReply = sequence;
        _version = version;
        _mayContainBytes = mayContainBytes;
      }
      if (failure != null) throw failure;
    } finally {
      reply.close();
    }
  }
}

void _requirePrivateExportIdentity(String path, String identity) {
  try {
    if (plainDownloadDestinationIdentity(path, reportFailure: true) ==
        identity) {
      return;
    }
  } on FileSystemException catch (error) {
    if (fileSystemAccessDenied(error)) rethrow;
  }
  throw ManagedFsFailure(ManagedFsFailureKind.changed, path: path);
}

_ExportFileVersion _readPrivateExportVersion(
  String path,
  String identity, {
  int? expectedSize,
}) {
  _requirePrivateExportIdentity(path, identity);
  final stat = FileStat.statSync(path);
  if (stat.type != FileSystemEntityType.file ||
      (expectedSize != null && stat.size != expectedSize)) {
    throw ManagedFsFailure(ManagedFsFailureKind.changed, path: path);
  }
  return (
    size: stat.size,
    modified: stat.modified,
    changed: stat.changed,
    mode: stat.mode,
  );
}

void _requirePrivateExportVersion(
  String path,
  String identity,
  _ExportFileVersion version,
) {
  if (_readPrivateExportVersion(path, identity) != version) {
    throw ManagedFsFailure(ManagedFsFailureKind.changed, path: path);
  }
}

bool _discardPrivateExport(
  String path,
  String identity,
  _ExportFileVersion? version,
) {
  try {
    final current = _readPrivateExportVersion(path, identity);
    if (version == null ? current.size != 0 : current != version) return false;
  } on ManagedFsFailure catch (failure) {
    if (failure.kind != ManagedFsFailureKind.changed) rethrow;
    return false;
  }
  File(path).deleteSync();
  return true;
}

Object _privateExportFailure(String path, Object error) =>
    error is FileSystemException || error is ManagedFsFailure
    ? error
    : ManagedFsFailure(ManagedFsFailureKind.io, path: path);

Future<void> _servePrivateExport((Isolate, String, SendPort) config) async {
  final (owner, path, ready) = config;
  final inbox = StorageWorkerInbox(owner);
  try {
    if (!await inbox.confirmOwner()) {
      throw ManagedFsFailure(ManagedFsFailureKind.io, path: path);
    }
    final io = Platform.isWindows
        ? _openWindowsDownloadIo(path, null, privateFile: true)
        : _openPosixDownloadIo(path, null, privateFile: true);
    if (io == null) {
      throw ManagedFsFailure(ManagedFsFailureKind.unavailable, path: path);
    }
    final identity = io.identity;
    _ExportFileVersion? initialVersion;
    void discardBestEffort(_ExportFileVersion? expected) {
      try {
        _discardPrivateExport(path, identity, expected);
      } catch (_) {
        // A cleanup error cannot replace the original refusal.
      }
    }

    final ManagedPathWitness witness;
    try {
      initialVersion = _readPrivateExportVersion(
        path,
        identity,
        expectedSize: 0,
      );
      if (Platform.isMacOS) {
        final fd = io.handle;
        final facts = posixDescriptorFacts(fd);
        if (facts != null &&
            readDarwinStorageAcl(path, facts)?.isNotEmpty == true) {
          writePosixStorageAcl(fd, '');
        }
      }
      witness = const ManagedFsPlatform().requirePrivateFile(path);
      initialVersion = _readPrivateExportVersion(
        path,
        identity,
        expectedSize: 0,
      );
    } catch (_) {
      try {
        io.close();
      } catch (_) {}
      discardBestEffort(initialVersion);
      rethrow;
    }
    _ExportFileVersion version = initialVersion;
    var offset = 0;
    var closed = false;
    var sequence = 0;
    var mayContainBytes = false;
    void verifyVersion() =>
        _requirePrivateExportVersion(path, identity, version);
    void refreshVersion() {
      version = _readPrivateExportVersion(path, identity, expectedSize: offset);
    }

    void close() {
      if (closed) return;
      closed = true;
      try {
        verifyVersion();
      } finally {
        io.close();
      }
      // Windows can advance the last-write timestamp when the handle closes.
      if (Platform.isWindows) {
        refreshVersion();
      } else {
        verifyVersion();
      }
    }

    inbox.listen(null, (dynamic message) {
      if (message == null) {
        try {
          close();
        } catch (_) {
        } finally {
          discardBestEffort(version);
          inbox.close();
        }
        return;
      }
      if (message is! _ExportFileCall) return;
      final (command, bytes, reply) = message;
      try {
        if (closed && command != _ExportFileCommand.close) {
          throw ManagedFsFailure(ManagedFsFailureKind.io, path: path);
        }
        switch (command) {
          case _ExportFileCommand.write:
            verifyVersion();
            if (bytes!.isNotEmpty) mayContainBytes = true;
            try {
              _writeToBoundFile(
                path,
                io,
                offset,
                bytes,
                onProgress: (count) => offset += count,
              );
            } catch (_) {
              try {
                refreshVersion();
              } catch (_) {
                // Preserve the original write failure.
              }
              rethrow;
            }
            refreshVersion();
          case _ExportFileCommand.flush:
            verifyVersion();
            io.flush();
            if (Platform.isWindows) {
              refreshVersion();
            } else {
              verifyVersion();
            }
          case _ExportFileCommand.close:
            close();
        }
        reply.send((++sequence, version, mayContainBytes, null));
      } catch (error) {
        reply.send((
          ++sequence,
          version,
          mayContainBytes,
          _privateExportFailure(path, error),
        ));
      }
    });
    ready.send((inbox.sendPort, identity, witness, version));
  } catch (error) {
    ready.send(_privateExportFailure(path, error));
  } finally {
    inbox.closeIfUnserved();
  }
}
