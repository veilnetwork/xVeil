part of 'serve_source.dart';

enum _ExportFileCommand { write, flush, close }

typedef _ExportFileCall = (_ExportFileCommand, Uint8List?, SendPort);
typedef _ExportFileReady = (SendPort, String, ManagedPathWitness);

/// An exclusively created staging file. Its worker keeps the creation handle
/// for all writes and the final flush, including on slow external volumes.
final class PrivateExportFile {
  PrivateExportFile._(
    this.path,
    this._identity,
    this.witness,
    this._requests,
    this._isolate,
    this._watch,
  );

  final String path, _identity;
  final ManagedPathWitness witness;
  final SendPort _requests;
  final Isolate _isolate;
  final WorkerDeath _watch;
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
      final (requests, identity, witness) = reply;
      return PrivateExportFile._(
        path,
        identity,
        witness,
        requests,
        isolate,
        watch,
      );
    }
    watch.dispose();
    isolate.kill(priority: Isolate.immediate);
    throw reply ?? ManagedFsFailure(ManagedFsFailureKind.io, path: path);
  }

  void verifyIdentity() => _requirePrivateExportIdentity(path, _identity);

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
    if (!_discardPrivateExport(path, _identity) && _mayContainBytes) {
      throw ManagedFsFailure(ManagedFsFailureKind.changed, path: path);
    }
  }

  Future<void> _call(_ExportFileCommand command, [Uint8List? bytes]) async {
    if (_closing != null) throw StateError('Export file is closing');
    final reply = ReceivePort();
    try {
      _requests.send((command, bytes, reply.sendPort));
      final result = await _watch.race(reply.first);
      if (result != null) throw result;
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

bool _discardPrivateExport(String path, String identity) {
  if (plainDownloadDestinationIdentity(path, reportFailure: true) != identity) {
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
    void discardBestEffort() {
      try {
        _discardPrivateExport(path, identity);
      } catch (_) {
        // A cleanup error cannot replace the original refusal.
      }
    }

    final ManagedPathWitness witness;
    try {
      _requirePrivateExportIdentity(path, identity);
      if (Platform.isMacOS) {
        final fd = io.handle;
        final facts = posixDescriptorFacts(fd);
        if (facts != null &&
            readDarwinStorageAcl(path, facts)?.isNotEmpty == true) {
          writePosixStorageAcl(fd, '');
        }
      }
      witness = const ManagedFsPlatform().requirePrivateFile(path);
      _requirePrivateExportIdentity(path, identity);
    } catch (_) {
      try {
        io.close();
      } catch (_) {}
      discardBestEffort();
      rethrow;
    }
    var offset = 0;
    var closed = false;
    void close() {
      if (closed) return;
      closed = true;
      io.close();
    }

    inbox.listen(null, (dynamic message) {
      if (message == null) {
        try {
          close();
        } catch (_) {
        } finally {
          discardBestEffort();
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
            _requirePrivateExportIdentity(path, identity);
            _writeToBoundFile(path, io, offset, bytes!);
            offset += bytes.length;
          case _ExportFileCommand.flush:
            io.flush();
          case _ExportFileCommand.close:
            close();
        }
        reply.send(null);
      } catch (error) {
        reply.send(_privateExportFailure(path, error));
      }
    });
    ready.send((inbox.sendPort, identity, witness));
  } catch (error) {
    ready.send(_privateExportFailure(path, error));
  } finally {
    inbox.closeIfUnserved();
  }
}
