part of 'serve_source.dart';

String? _posixDownloadIdentity(PosixFileFacts? facts) =>
    facts != null && facts.isRegularFile
    ? '${facts.deviceId}:${facts.inode}'
    : null;

String? _windowsDownloadHandleIdentity(int handle) => using((arena) {
  final info = arena<win.BY_HANDLE_FILE_INFORMATION>();
  if (win.GetFileInformationByHandle(handle, info) == 0 ||
      info.ref.dwFileAttributes &
              (win.FILE_ATTRIBUTE_DIRECTORY |
                  win.FILE_ATTRIBUTE_REPARSE_POINT) !=
          0) {
    return null;
  }
  final file = info.ref;
  return '${file.dwVolumeSerialNumber}:${file.nFileIndexHigh}:${file.nFileIndexLow}';
});

int _openWindowsDownload(String path, int access, {bool create = false}) =>
    using((arena) {
      return win.CreateFile(
        path.toNativeUtf16(allocator: arena),
        access,
        win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE,
        nullptr,
        create ? win.CREATE_NEW : win.OPEN_EXISTING,
        win.FILE_FLAG_OPEN_REPARSE_POINT,
        0,
      );
    });

String? _windowsDownloadPathIdentity(
  String path, {
  required bool reportFailure,
}) {
  win.GetLastError();
  final handle = _openWindowsDownload(path, win.FILE_READ_ATTRIBUTES);
  if (handle == win.INVALID_HANDLE_VALUE) {
    final error = win.GetLastError();
    if (reportFailure && error != 2) {
      throw FileSystemException(
        'Could not check the download destination',
        path,
        OSError('CreateFile failed', error),
      );
    }
    return null;
  }
  try {
    return _windowsDownloadHandleIdentity(handle);
  } finally {
    win.CloseHandle(handle);
  }
}

typedef _DownloadPositionedIo =
    int Function(Pointer<Uint8> buffer, int remaining, int offset);

enum _DownloadFileCommand { read, write, flush, close }

typedef _DownloadFileRequest = (
  _DownloadFileCommand,
  int,
  int,
  Uint8List?,
  SendPort,
);
typedef _DownloadFileReady = (SendPort, String, FileSystemException?);

/// The worker keeps the original descriptor and serializes every operation,
/// including Windows cursor changes and close after an admitted flush.
final class _DownloadFileWorker {
  _DownloadFileWorker(
    this.path,
    this.identity,
    this.writeFailure,
    this._requests,
    this._isolate,
    this._watch,
  );

  final String path, identity;
  final FileSystemException? writeFailure;
  final SendPort _requests;
  final Isolate _isolate;
  final WorkerDeath _watch;
  Future<void>? _closing;
  Future<void>? _flushing;
  bool _closed = false;
  static final _active = <String>{};

  static Future<_DownloadFileWorker?> open(
    String path, {
    String? expected,
    bool allowReadOnly = false,
  }) async {
    // A resumed attempt cannot write to an object whose previous worker
    // is still draining. Reserve before spawning to cover concurrent resumes.
    if (expected != null && !_active.add(expected)) return null;
    var ready = false;
    try {
      final owner = Isolate.current;
      final (:isolate, :watch, :reply) = await WorkerDeath.spawn(
        _serveDownloadFile,
        (port) => (owner, path, expected, allowReadOnly, port),
        worker: 'download file',
      );
      if (reply is _DownloadFileReady) {
        final (requests, identity, writeFailure) = reply;
        _active.add(identity);
        ready = true;
        return _DownloadFileWorker(
          path,
          identity,
          writeFailure,
          requests,
          isolate,
          watch,
        );
      }
      watch.dispose();
      isolate.kill(priority: Isolate.immediate);
      if (reply != null) throw reply;
      return null;
    } finally {
      if (!ready && expected != null) _active.remove(expected);
    }
  }

  VeilPlainFileSink sink({required bool resume}) =>
      (write: write, close: close, read: resume ? read : null);

  Future<void> write(int offset, Uint8List bytes) async {
    if (bytes.isEmpty) return;
    if (_flushing != null) {
      throw FileSystemException('Download destination is flushing', path);
    }
    await _call(_DownloadFileCommand.write, offset: offset, bytes: bytes);
  }

  Future<Uint8List?> read(int offset, int length) async {
    if (_closed) return null;
    return await _call(
          _DownloadFileCommand.read,
          offset: offset,
          length: length,
        )
        as Uint8List?;
  }

  Future<void> flush() async {
    if (_closed) {
      throw FileSystemException('Download destination is closing', path);
    }
    await (_flushing ??= _call(_DownloadFileCommand.flush).whenComplete(() {
      _flushing = null;
    }));
  }

  Future<void> close() {
    final closing = _closing;
    if (closing != null) return closing;
    if (_closed) return Future.value();
    final close = _call(_DownloadFileCommand.close);
    _closed = true;
    return _closing = close.whenComplete(() {
      _watch.dispose();
      _isolate.kill(priority: Isolate.immediate);
      _active.remove(identity);
      _closing = null;
    });
  }

  Future<Object?> _call(
    _DownloadFileCommand command, {
    int offset = 0,
    int length = 0,
    Uint8List? bytes,
  }) async {
    if (_closed) {
      throw FileSystemException('Download destination is closing', path);
    }
    final reply = ReceivePort();
    try {
      _requests.send((command, offset, length, bytes, reply.sendPort));
      final result = await _watch.race(reply.first);
      if (result is! (Object?, Object?)) {
        throw FileSystemException('Download worker did not answer', path);
      }
      final (value, error) = result;
      if (error != null) throw error;
      return value;
    } finally {
      reply.close();
    }
  }
}

Future<void> _serveDownloadFile(
  (Isolate, String, String?, bool, SendPort) config,
) async {
  final (owner, path, expected, allowReadOnly, ready) = config;
  final inbox = StorageWorkerInbox(owner);
  try {
    if (!await inbox.confirmOwner()) {
      throw FileSystemException('Download owner is unavailable', path);
    }
    if (expected != null &&
        plainDownloadDestinationIdentity(path, reportFailure: true) !=
            expected) {
      ready.send(null);
      return;
    }
    final open = Platform.isWindows
        ? _openWindowsDownloadIo
        : _openPosixDownloadIo;
    _DownloadFileIo? io;
    FileSystemException? writeFailure;
    try {
      io = open(path, expected);
    } on FileSystemException catch (error) {
      if (!allowReadOnly || !fileSystemWriteDenied(error)) rethrow;
      writeFailure = error;
      io = open(path, expected, readOnly: true);
    }
    if (io == null) {
      ready.send(null);
      return;
    }
    final file = io;
    var closed = false;
    bool matches() =>
        plainDownloadDestinationIdentity(path, reportFailure: true) ==
        file.identity;
    void verify() {
      if (!matches()) {
        throw FileSystemException('Download destination changed', path);
      }
    }

    inbox.listen(null, (message) {
      if (message == null) {
        try {
          if (!closed) file.close();
        } catch (_) {
        } finally {
          closed = true;
          inbox.close();
        }
        return;
      }
      if (message is! _DownloadFileRequest) return;
      final (command, offset, length, bytes, reply) = message;
      try {
        if (closed) {
          throw FileSystemException('Download destination is closed', path);
        }
        Object? value;
        switch (command) {
          case _DownloadFileCommand.read:
            if (matches()) value = _readDownloadPiece(file, offset, length);
          case _DownloadFileCommand.write:
            verify();
            if (writeFailure != null) throw writeFailure;
            _writeToBoundFile(path, file, offset, bytes!);
          case _DownloadFileCommand.flush:
            verify();
            file.flush();
          case _DownloadFileCommand.close:
            closed = true;
            try {
              if (expected == null) verify();
            } finally {
              file.close();
            }
        }
        reply.send((value, null));
      } catch (error) {
        reply.send((null, error));
      }
    });
    ready.send((inbox.sendPort, file.identity, writeFailure));
  } catch (error) {
    ready.send(error);
  } finally {
    inbox.closeIfUnserved();
  }
}

Uint8List? _readDownloadPiece(_DownloadFileIo file, int offset, int length) {
  if (length == 0) return Uint8List(0);
  return using((arena) {
    final buffer = arena<Uint8>(length);
    var read = 0;
    while (read < length) {
      final count = file.read(buffer + read, length - read, offset + read);
      if (count < 0) return null;
      if (count == 0) break;
      read += count;
    }
    return Uint8List.fromList(buffer.asTypedList(read));
  });
}

void _writeToBoundFile(
  String path,
  _DownloadFileIo io,
  int offset,
  Uint8List bytes, {
  void Function(int count)? onProgress,
}) {
  if (bytes.isEmpty) return;
  using((arena) {
    final buffer = arena<Uint8>(bytes.length);
    buffer.asTypedList(bytes.length).setAll(0, bytes);
    var written = 0;
    while (written < bytes.length) {
      final count = io.write(
        buffer + written,
        bytes.length - written,
        offset + written,
      );
      if (count <= 0) {
        throw FileSystemException('Could not write the file', path, io.error());
      }
      written += count;
      onProgress?.call(count);
    }
  });
}

typedef _DownloadFileIo = ({
  String identity,
  int handle,
  _DownloadPositionedIo read,
  _DownloadPositionedIo write,
  OSError Function() error,
  void Function() flush,
  void Function() close,
});

void _flushWindowsDownload(int handle, String path) {
  if (win.FlushFileBuffers(handle) == 0) {
    throw FileSystemException(
      'Could not flush the file',
      path,
      OSError('FlushFileBuffers failed', win.GetLastError()),
    );
  }
}

_DownloadFileIo? _openWindowsDownloadIo(
  String path,
  String? expected, {
  bool privateFile = false,
  bool readOnly = false,
}) {
  final create = expected == null;
  win.GetLastError();
  final handle = privateFile
      ? windows.openNewPrivateFileForWriting(path)
      : _openWindowsDownload(
          path,
          win.GENERIC_READ | (readOnly ? 0 : win.GENERIC_WRITE),
          create: create,
        );
  if (handle == win.INVALID_HANDLE_VALUE) {
    final error = win.GetLastError();
    if (create &&
        (error == win.ERROR_FILE_EXISTS || error == win.ERROR_ALREADY_EXISTS)) {
      throw PathExistsException(path, OSError('CreateFile failed', error));
    }
    if (create ||
        error == win.ERROR_ACCESS_DENIED ||
        error == win.ERROR_WRITE_PROTECT) {
      throw FileSystemException(
        'Could not open the download destination for ${readOnly ? 'reading' : 'writing'}',
        path,
        OSError('CreateFile failed', error),
      );
    }
    return null;
  }
  final identity = _windowsDownloadHandleIdentity(handle);
  if (identity == null || (!create && identity != expected)) {
    win.CloseHandle(handle);
    return null;
  }
  var error = 0;
  int at(Pointer<Uint8> buffer, int length, int offset, {required bool write}) {
    return using((arena) {
      final count = arena<Uint32>();
      if (win.SetFilePointerEx(handle, offset, nullptr, win.FILE_BEGIN) == 0 ||
          (write
                  ? win.WriteFile(handle, buffer, length, count, nullptr)
                  : win.ReadFile(handle, buffer, length, count, nullptr)) ==
              0) {
        error = win.GetLastError();
        return -1;
      }
      return count.value;
    });
  }

  return (
    identity: identity,
    handle: handle,
    read: (buffer, length, offset) => at(buffer, length, offset, write: false),
    write: (buffer, length, offset) => at(buffer, length, offset, write: true),
    error: () => OSError('Windows file I/O failed', error),
    flush: () => _flushWindowsDownload(handle, path),
    close: () {
      if (win.CloseHandle(handle) == 0) {
        throw FileSystemException(
          'Could not close the download',
          path,
          OSError('CloseHandle failed', win.GetLastError()),
        );
      }
    },
  );
}

_DownloadFileIo? _openPosixDownloadIo(
  String path,
  String? expected, {
  bool privateFile = false,
  bool readOnly = false,
}) {
  if (!posixFactsAvailable) return null;
  final libc = DynamicLibrary.process();
  final largeOffsets = sizeOf<IntPtr>() == 4;
  final openSymbol = largeOffsets ? 'open64' : 'open';
  final open = libc
      .lookupFunction<
        Int32 Function(Pointer<Utf8>, Int32),
        int Function(Pointer<Utf8>, int)
      >(openSymbol);
  final close = libc.lookupFunction<Int32 Function(Int32), int Function(int)>(
    'close',
  );
  final pread = libc
      .lookupFunction<
        IntPtr Function(Int32, Pointer<Uint8>, UintPtr, Int64),
        int Function(int, Pointer<Uint8>, int, int)
      >(largeOffsets ? 'pread64' : 'pread');
  final pwrite = libc
      .lookupFunction<
        IntPtr Function(Int32, Pointer<Uint8>, UintPtr, Int64),
        int Function(int, Pointer<Uint8>, int, int)
      >(largeOffsets ? 'pwrite64' : 'pwrite');
  final apple = Platform.isMacOS || Platform.isIOS;
  // O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, plus O_RDWR when writable.
  final flags = (apple ? 0x1000104 : 0xa0800) | (readOnly ? 0 : 2);
  final create = expected == null;
  final errno = posixErrnoSlot();
  final fd = using((arena) {
    final name = path.toNativeUtf8(allocator: arena);
    // O_CREAT | O_EXCL. Downloads keep the mode of Dart File.create.
    final fd = create
        ? libc.lookupFunction<
            Int32 Function(Pointer<Utf8>, Int32, VarArgs<(Uint32,)>),
            int Function(Pointer<Utf8>, int, int)
          >(openSymbol)(
            name,
            flags | (apple ? 0xa00 : 0xc0),
            privateFile ? 0x180 : 0x1b6,
          )
        : open(name, flags);
    if (fd < 0) {
      final error = errno?.value;
      if (create && error == 17) {
        throw PathExistsException(path, OSError('open failed', error!));
      }
      if (create || error == 1 || error == 13 || error == 30) {
        throw FileSystemException(
          'Could not open the download destination for ${readOnly ? 'reading' : 'writing'}',
          path,
          OSError('open failed', error ?? OSError.noErrorCode),
        );
      }
    }
    return fd;
  });
  if (fd < 0) return null;
  final identity = _posixDownloadIdentity(posixDescriptorFacts(fd));
  if (identity == null || (!create && identity != expected)) {
    close(fd);
    return null;
  }
  return (
    identity: identity,
    handle: fd,
    read: (buffer, length, offset) => pread(fd, buffer, length, offset),
    write: (buffer, length, offset) => pwrite(fd, buffer, length, offset),
    error: () => OSError('POSIX file I/O failed', posixErrnoSlot()?.value ?? 0),
    flush: () => posixFlushFile(fd, path),
    close: () {
      final errno = posixErrnoSlot();
      if (close(fd) != 0) {
        throw FileSystemException(
          'Could not close the download',
          path,
          OSError('close failed', errno?.value ?? OSError.noErrorCode),
        );
      }
    },
  );
}
