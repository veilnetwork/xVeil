import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart' as win;

import '../core/posix_file_facts.dart';
import '../core/filesystem_errors.dart';
import 'fs_beneath.dart';
import 'storage/managed_fs_platform.dart';
import 'storage/managed_fs_posix_acl.dart';
import 'storage/managed_fs_windows.dart' as windows;
import 'storage/worker_death.dart';

part 'plain_download_resume_file.dart';
part 'private_export_file.dart';

/// A byte source the SENDER serves a large file from directly (the original file
/// on disk) — read + close closures over a [RandomAccessFile]. Reads are
/// SERIALIZED through an internal gate: the serve loop issues many reads and a
/// single-cursor RandomAccessFile throws "An async operation is currently
/// pending" under concurrent setPosition+read. The structural record matches
/// MessagingService's internal serve-source type, so it plugs straight in.
typedef VeilServeSource = ({
  Future<Uint8List> Function(int offset, int length) read,
  Future<void> Function() close,
});

/// What a serve source's file looked like when it was last checked.
///
/// `(deviceId, inode)` is the OBJECT'S identity; `(size, mtimeMs)` is what it
/// contained. Both halves are needed and neither replaces the other — see
/// [veilSourceStamp].
typedef VeilSourceStamp = ({int deviceId, int inode, int size, int mtimeMs});

/// Identity + size + last-modified of [path], or null when it cannot be read.
///
/// A cache key for "is this still the file we verified". Null is not a failure —
/// an in-memory or otherwise non-filesystem source name simply has nothing to
/// stamp, and a caller must then re-check rather than trust a key that can never
/// change.
///
/// ## Why it is not size and mtime
///
/// It used to be exactly those two, with a comment admitting that both are
/// writable by anyone who can write the file. That is not a caveat, it is the
/// whole attack: `truncate` to the original length and `touch -r` against the
/// original file reproduces the stamp exactly, in two commands, with no timing
/// involved. And the stamp is what decides whether a cached "this content was
/// verified" verdict still applies — so forging it means a swapped file
/// inherits somebody else's verdict and is served without ever being hashed.
///
/// `(st_dev, st_ino)` is not writable. There is no call that says "give this
/// file that inode": an attacker who replaces the file gets whatever the
/// filesystem hands out, and a rename-over-the-name always yields a different
/// one. That comes from [posixLstat], which is already in the tree for exactly
/// this kind of question (audit C-02).
///
/// Both halves are kept, because each covers what the other misses:
///
///  * `lstat` does not follow the last symlink, so when [path] IS a link the
///    identity is the LINK's. Repointing a link means replacing it, which
///    changes that inode — but swapping the file the link points AT does not,
///    and size/mtime are what notice that;
///  * conversely a rewrite in place keeps the inode and moves size or mtime.
///
/// On Windows, and on any POSIX ABI whose `struct stat` layout [posixLstat]
/// does not know, the identity fields are 0 and the stamp degrades to exactly
/// what it was before — no weaker, and no pretence of being stronger.
Future<VeilSourceStamp?> veilSourceStamp(String path) async {
  try {
    final stat = await File(path).stat();
    if (stat.type == FileSystemEntityType.notFound) return null;
    final facts = posixLstat(path);
    return (
      deviceId: facts?.deviceId ?? 0,
      inode: facts?.inode ?? 0,
      size: stat.size,
      mtimeMs: stat.modified.millisecondsSinceEpoch,
    );
  } catch (_) {
    return null;
  }
}

/// Open [path] as a serialized serve source, or null if it can't be opened (the
/// file was moved/deleted, or a mobile cache/SAF path expired) — in which case
/// the offer can't be re-served and the sender must re-send.
Future<VeilServeSource?> veilSourceOpener(String path) async {
  final RandomAccessFile raf;
  try {
    raf = await File(path).open();
  } catch (_) {
    return null;
  }
  Future<void> gate = Future<void>.value();
  Future<Uint8List> read(int offset, int length) {
    final r = gate.then((_) => _readFully(raf, offset, length));
    gate = r.then((_) {}, onError: (_) {});
    return r;
  }

  return (read: read, close: raf.close);
}

/// A serve source that also carries the size it was opened with.
typedef VeilOpenedSource = ({
  int size,
  Future<Uint8List> Function(int offset, int length) read,
  Future<void> Function() close,
});

/// Open [path] ONCE for a send: the size and every byte come from the SAME
/// descriptor.
///
/// The send used to look the name up three times — `exists()`, then `length()`,
/// then `open()`. Between the second and the third, the name could be pointed
/// at another file, and the offer went out describing one file's SIZE while
/// hashing and serving another file's BYTES. That inconsistency is what made
/// the manifest look coherent to an honest receiver, which would then accept
/// the substituted bytes (audit X-02).
///
/// One `open` removes it: `length()` on the handle reads the inode this
/// descriptor holds, not whatever the name means by then, and every later read
/// goes through the same handle. A rename or a relink under the path no longer
/// changes what is being sent.
///
/// It does NOT close the remaining window, and there is no way from Dart to
/// close it: between the caller's authorization check and this open the name is
/// still just a name — no `openat`, no `O_NOFOLLOW`. Detection, by comparing
/// [veilSourceStamp] across the read, is what is on offer there.
///
/// Null when the file cannot be opened (moved, deleted, an expired mobile
/// cache/SAF path) — the caller reports that as a missing source.
Future<VeilOpenedSource?> veilOpenSourceForSend(
  String path, {
  void Function(FileSystemException)? onAccessDenied,
}) async {
  final RandomAccessFile raf;
  try {
    raf = await File(path).open();
  } on FileSystemException catch (error) {
    if (fileSystemAccessDenied(error)) onAccessDenied?.call(error);
    return null;
  }
  final int size;
  try {
    size = await raf.length();
  } on FileSystemException catch (error) {
    try {
      await raf.close();
    } catch (_) {}
    if (fileSystemAccessDenied(error)) onAccessDenied?.call(error);
    return null;
  }
  Future<void> gate = Future<void>.value();
  Future<Uint8List> read(int offset, int length) {
    final r = gate.then((_) => _readFully(raf, offset, length));
    gate = r.then((_) {}, onError: (_) {});
    return r;
  }

  return (size: size, read: read, close: raf.close);
}

/// What [veilOpenPinnedSource] hands back: the open source, or the reason it
/// refused, plus the identity the name had when it was opened.
typedef VeilPinnedOpen = ({
  VeilOpenedSource? source,
  String? refusal,
  VeilSourceStamp? stamp,
});

/// Open [path] for a send and refuse if the NAME changed identity across the
/// open (audit X-01).
///
/// ## What was wrong with stamping after the open
///
/// Every send site took its first stamp AFTER opening and compared it only
/// once the send had finished. Both halves of that are the wrong way round:
///
///  * a swap that happened between the caller's authorization check and the
///    open is already reflected in that first stamp, so the comparison is of
///    the attacker's file against itself and can never fire;
///  * by the time the second stamp is taken the offer has been published, so
///    even a positive answer arrives after the peer has the content.
///
/// Bracketing the OPEN instead reverses both. If the name resolves to the same
/// `(deviceId, inode)` immediately before and immediately after the open, then
/// — barring a swap that also swapped back inside that window — the descriptor
/// this returns is the object the caller authorized, and the refusal happens
/// before anything is offered.
///
/// ## What it still does not prove
///
/// The window is narrowed, not closed. An adversary who can win the race
/// twice (A → B → A) across two adjacent `lstat` calls still gets the
/// substituted descriptor with matching stamps, and nothing in `dart:io` can
/// bind a name to an inode — no `openat`, no `O_NOFOLLOW`, no `fstat` on an
/// open handle. Closing it needs descriptor-relative access from native code,
/// which is the same remainder audit X-02 left behind.
///
/// On Windows and on any POSIX ABI [veilSourceStamp] cannot read identity
/// fields for, the stamp degrades to size + mtime and so does this check: it
/// then catches an ordinary rewrite and not a careful swap. That is weaker,
/// not absent, and it is the same degradation the stamp already documents.
///
/// [opener] exists for tests, which need to act between the two stamps.
Future<VeilPinnedOpen> veilOpenPinnedSource(
  String path, {
  Future<VeilOpenedSource?> Function(String path)? opener,
  List<String> beneathRoots = const <String>[],
}) async {
  // THE STRONG PATH FIRST, when the caller can name the root it authorized
  // against. `veilOpenBeneath` walks from a descriptor on that root, refusing
  // a symlink instead of following it — which is the thing the stamping below
  // can only detect, and only when the swap does not swap back. A caller with
  // no root (a local pick, a cache path) or a host without the native walk
  // gets the stamped open, unchanged.
  //
  // The fallback is for a host that CANNOT do the walk, not for a path it
  // refused — see the note at the return below. Every platform this app ships
  // to can do it now, Windows included; what is left for the fallback is a
  // build whose library predates the symbols.
  if (beneathRoots.isNotEmpty && opener == null) {
    final strong = await _openBeneathAnyRoot(path, beneathRoots);
    if (strong.supported) {
      // ITS VERDICT IS FINAL, both ways. The first version fell back to the
      // stamped open whenever the walk said no — which serves the very file
      // the walk refused, and handed a caller a symlink out of the granted
      // root. A weaker check is a fallback for a host that CANNOT do the
      // strong one, never a second opinion on a refusal.
      if (strong.source == null) {
        return (
          source: null,
          refusal: switch (strong.refusal) {
            VeilBeneathRefusal.accessDenied =>
              'the OS denied reading the source',
            VeilBeneathRefusal.missing => 'source not found',
            _ =>
              'the path is not reachable inside the granted folder '
                  'without following a link',
          },
          stamp: null,
        );
      }
      return (
        source: strong.source,
        refusal: null,
        stamp: await veilSourceStamp(path),
      );
    }
  }
  final before = await veilSourceStamp(path);
  var accessDenied = false;
  final source = opener == null
      ? await veilOpenSourceForSend(
          path,
          onAccessDenied: (_) => accessDenied = true,
        )
      : await opener(path);
  if (source == null) {
    return (
      source: null,
      refusal: accessDenied
          ? 'the OS denied reading the source'
          : 'source not found',
      stamp: null,
    );
  }
  final after = await veilSourceStamp(path);
  // Null on either side means there was nothing to compare — a source name
  // that is not a filesystem path, or a stat that failed. Refusing on that
  // would break every non-file source; the caller is told by getting a null
  // stamp back that it holds no evidence.
  if (before != null && after != null && before != after) {
    try {
      await source.close();
    } catch (_) {}
    return (
      source: null,
      refusal:
          'the file at this path was replaced while it was being opened; '
          'nothing was sent',
      stamp: null,
    );
  }
  return (source: source, refusal: null, stamp: before);
}

/// A fresh download owns just the file it created. Keep the selected name
/// for resume and verify the object before cleaning up a failed download.
final class NewPlainDownload {
  NewPlainDownload._(this._worker);
  final _DownloadFileWorker _worker;

  String get path => _worker.path;
  String get identity => _worker.identity;

  static Future<NewPlainDownload> open(String path) async {
    if (path.contains('\u0000')) {
      throw FileSystemException('Invalid download destination', path);
    }
    final worker = await _DownloadFileWorker.open(path);
    if (worker == null) {
      throw FileSystemException('Could not verify the new download', path);
    }
    return NewPlainDownload._(worker);
  }

  Future<void> write(int offset, Uint8List bytes) =>
      _worker.write(offset, bytes);
  Future<void> flush() => _worker.flush();
  Future<void> close() => _worker.close();
  void discard() => discardPlainDownloadDestination(path, identity);
}

String? plainDownloadDestinationIdentity(
  String path, {
  bool reportFailure = false,
}) {
  if (path.contains('\u0000')) return null;
  if (Platform.isWindows) {
    return _windowsDownloadPathIdentity(path, reportFailure: reportFailure);
  }
  int? error;
  final facts = posixLstat(path, onError: (code) => error = code);
  if (reportFailure &&
      facts == null &&
      (error != 2 || !File(path).parent.existsSync())) {
    throw FileSystemException(
      'Could not check the download destination',
      path,
      OSError('lstat failed', error ?? OSError.noErrorCode),
    );
  }
  return _posixDownloadIdentity(facts);
}

void discardPlainDownloadDestination(String path, String? identity) {
  final file = File(path);
  if (identity == null ||
      identity != plainDownloadDestinationIdentity(file.path)) {
    return;
  }
  try {
    file.deleteSync();
  } on FileSystemException {
    // A removed or no longer writable name must not trigger further cleanup.
  }
}

/// A plaintext WRITE sink over a destination file — offset writes + close,
/// plus an optional [read] for RESUME verification (read a piece back and
/// hash-check it so a restart skips already-written pieces). [read] is null on
/// a fresh open because the file was just created.
typedef VeilPlainFileSink = ({
  Future<void> Function(int offset, Uint8List bytes) write,
  Future<void> Function() close,
  Future<Uint8List?> Function(int offset, int length)? read,
});

typedef VeilPlainFileResume = ({
  VeilPlainFileSink sink,
  Future<void> Function()? flush,
  FileSystemException? writeFailure,
});

/// Reopen the original object for recovery. A read-only handle can verify a
/// completed download even if the operating system now denies writing.
Future<VeilPlainFileResume?> veilPlainFileResumeOpener(
  String path, {
  required String? expectedIdentity,
}) async {
  if (expectedIdentity == null) return null;
  final worker = await _DownloadFileWorker.open(
    path,
    expected: expectedIdentity,
    allowReadOnly: true,
  );
  if (worker == null) return null;
  final failure = worker.writeFailure;
  return (
    sink: worker.sink(resume: true),
    flush: failure == null ? worker.flush : null,
    writeFailure: failure,
  );
}

/// Open a new sink, or reopen only the saved destination object for resume.
Future<VeilPlainFileSink?> veilPlainFileSinkOpener(
  String path, {
  bool resume = false,
  String? expectedIdentity,
}) async {
  if (resume) {
    if (expectedIdentity == null) return null;
    final worker = await _DownloadFileWorker.open(
      path,
      expected: expectedIdentity,
    );
    return worker?.sink(resume: true);
  }
  try {
    await File(path).parent.create(recursive: true);
    return (await NewPlainDownload.open(path))._worker.sink(resume: false);
  } on FileSystemException {
    return null;
  }
}

Future<String?> inspectPlainDownloadDestination(
  String path, {
  bool reportFailure = false,
}) => Isolate.run(
  () => plainDownloadDestinationIdentity(path, reportFailure: reportFailure),
  debugName: 'Download destination check',
);

/// Read EXACTLY [length] bytes at [offset], looping until satisfied or EOF
/// ([RandomAccessFile.read] may return fewer than asked on some platforms).
Future<Uint8List> _readFully(
  RandomAccessFile raf,
  int offset,
  int length,
) async {
  await raf.setPosition(offset);
  final out = BytesBuilder(copy: false);
  var remaining = length;
  while (remaining > 0) {
    final chunk = await raf.read(remaining);
    if (chunk.isEmpty) break; // EOF (source shorter than declared)
    out.add(chunk);
    remaining -= chunk.length;
  }
  return out.toBytes();
}

/// Try the descriptor walk under whichever granted root contains [path].
///
/// The path handed here is already resolved by the authorization check, so the
/// containment test is a component comparison rather than another resolution —
/// resolving again would be one more lookup of a name, which is the thing
/// being got rid of.
Future<VeilBeneathOpen> _openBeneathAnyRoot(
  String path,
  List<String> roots,
) async {
  var supported = false;
  for (final root in roots) {
    final String base;
    try {
      base = await Directory(root).resolveSymbolicLinks();
    } catch (_) {
      continue;
    }
    final prefix = base.endsWith(Platform.pathSeparator)
        ? base
        : '$base${Platform.pathSeparator}';
    if (!path.startsWith(prefix)) continue;
    final relative = path.substring(prefix.length);
    if (relative.isEmpty) continue;
    final open = await veilOpenBeneath(base, relative);
    // A host that can do the walk has answered about this path, under the one
    // root that contains it. Trying the next root would be asking a different
    // question until one says yes.
    if (open.supported) return open;
    supported = false;
  }
  // No root contained the path, or none could be resolved. Reported as "not
  // supported" so the caller keeps its own check rather than refusing a send
  // it never asked this about — the containment decision is the API edge's.
  return (source: null, supported: supported, refusal: null);
}
