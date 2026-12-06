// Concrete [RangeSource]s for the two places large blobs actually live: a file
// on disk and the encrypted container.

import 'dart:io';
import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../domain/range_source.dart';
import 'storage/storage.dart';

/// Open a local file for reading in ranges. Null if it cannot be opened.
///
/// The caller must [RangeSource.dispose] it — the handle stays open for the
/// life of the source, which is the point: reopening per hop would turn a
/// seek-heavy player into a syscall storm.
///
/// ONE handle also means one seek cursor, and a range read is `setPosition`
/// then `read` — two awaits with a suspension between them. The media stream
/// server answers Range requests CONCURRENTLY, so a second reader's
/// `setPosition` used to land in that gap: both callers got bytes, one of
/// them from the other's offset, with nothing in the answer to say so. On
/// this platform the pair is refused outright instead, which the old `catch`
/// turned into a null range — a player told the file had stopped being
/// readable while nothing was wrong with it (report9 X-03). Reads are
/// serialized here so the sharing stays an optimisation and not a hazard.
///
/// The size comes from the descriptor, and after it is open: taken by NAME
/// beforehand it describes whatever the name meant then, while the bytes come
/// from whatever it meant a moment later — the shape audit X-02 removed from
/// the send path.
Future<RangeSource?> fileRangeSource(String path) async {
  final RandomAccessFile open;
  try {
    open = await File(path).open(mode: FileMode.read);
  } catch (_) {
    return null; // missing, a directory, or not ours to read
  }
  final int size;
  try {
    size = await open.length();
  } catch (_) {
    try {
      await open.close();
    } catch (_) {}
    return null;
  }

  return rangeSourceFromOpenedFile(open, size);
}

/// The descriptor is owned by this source until its sole cursor operation
/// drains. A caller can retire it immediately without racing close against a
/// pending setPosition/read (RandomAccessFile permits only one async op).
@visibleForTesting
RangeSource rangeSourceFromOpenedFile(RandomAccessFile open, int size) {
  Future<void> gate = Future<void>.value();
  Future<void>? closing;
  bool retired = false;

  Future<Uint8List?> read(int offset, int length) {
    if (retired || offset < 0 || length < 0 || offset > size) {
      return Future.value(null);
    }
    final cap = length < size - offset ? length : size - offset;
    if (cap == 0) return Future.value(Uint8List(0));
    final result = gate.then((_) async {
      if (retired) return null;
      try {
        await open.setPosition(offset);
        if (retired) return null;
        final bytes = await open.read(cap);
        return retired ? null : bytes;
      } catch (_) {
        return null;
      }
    });
    gate = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<void> close() {
    final pending = closing;
    if (pending != null) return pending;
    retired = true;
    // Queued reads will now skip themselves. The accepted operation owns
    // the descriptor until its actual response, not an observation timeout.
    return closing = gate.then((_) => open.close());
  }

  return RangeSource(size: size, read: read, close: close);
}

/// Open a stored blob for reading in ranges. Null if unknown or incomplete.
///
/// Nothing is decrypted beyond the range asked for, and nothing lands on disk —
/// the plaintext exists only in the chunk currently in flight, which is what
/// lets a multi-GB attachment play on a phone without a copy of it in RAM and
/// without breaking the no-plaintext-on-disk canon.
Future<RangeSource?> storageRangeSource(Storage storage, String fileId) async {
  final size = await storage.fileSize(fileId);
  if (size == null || size < 0) return null;
  var retired = false;
  return RangeSource(
    size: size,
    read: (offset, length) async {
      if (retired || offset < 0 || length < 0 || offset > size) return null;
      final cap = length < size - offset ? length : size - offset;
      if (cap == 0) return Uint8List(0);
      final bytes = await storage.readFileRange(fileId, offset, cap);
      return retired ? null : bytes;
    },
    close: () async {
      retired = true;
    },
  );
}
