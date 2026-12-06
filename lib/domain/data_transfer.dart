// Offline transfer of everything this identity holds: the archive format.
//
// Two shapes of the same archive, chosen by the person exporting:
//
//   * OPEN — the body is written as it stands. Readable with `head`, which is
//     the point: a person moving their own data should be able to see what
//     they are moving.
//   * SEALED — the body is encrypted under a password. The header stays
//     readable either way (a reader must be able to say "this needs a
//     password" without one), and is bound into the encryption as associated
//     data, so editing it — flipping `keys`, forging a fingerprint, lying
//     about the counts — breaks every chunk that follows.
//
// The body is a stream of records, never a document: an archive with a
// hundred thousand messages and a gigabyte of attachments is written and read
// a chunk at a time. Holding the whole of it in memory is what XV-08 was, and
// on a phone it is not a slowdown but a kill.
//
// ## Layout
//
//   XVEILBK1\n                    magic, so a wrong file is refused by its
//                                 first eight bytes rather than by a parser
//                                 error somewhere in the middle
//   {header json}\n               ALWAYS plaintext, ALWAYS one line
//   <body>                        records, sealed in chunks when the header
//                                 says the body is sealed
//
// A record is a header line and an optional payload whose length that line
// declares:
//
//   {"k":"file","id":"…","n":1234}\n
//   <1234 raw bytes>
//
// The last record is `{"k":"end"}`, INSIDE the sealed body. Without it a
// truncated archive would look complete: chunks are independently sealed, so
// cutting the file short removes data without breaking any tag that remains.
// The end marker is what makes "the file stops here" different from "the file
// was cut here".

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'device_sync.dart';
import 'sovereign_secret.dart' show kMaxSovereignCredentialBytes;

/// First line of every archive. The digit is the format generation: a reader
/// that does not know it refuses the file whole rather than guessing.
const String kDataTransferMagic = 'XVEILBK1';
const int _transferHeaderVersion = 1;

/// Plaintext bytes per sealed chunk (1 MiB).
///
/// Big enough that the per-chunk overhead (16-byte tag + 4-byte length) is
/// noise, small enough that a phone holds one chunk, not one archive.
const int kTransferChunkBytes = 1 << 20;

/// Argon2id cost for the password-sealed archive.
///
/// The expensive end of what a phone will tolerate for a once-per-transfer
/// operation: this password protects a file that may sit in somebody's cloud
/// drive for years, where an attacker grinds offline for as long as they like.
///
/// Measured, not guessed (2026-09-08, this project's Mac, the pure-Dart
/// implementation the app actually ships — there is no native provider
/// registered): 8 MiB/t1 = 49 ms, 32 MiB/t2 = 66 ms, 64 MiB/t3 = 175 ms,
/// 128 MiB/t3 = 363 ms. 128 MiB is chosen over 256 because the cost of the
/// step is not the only cost: a mid-range phone has to ALLOCATE it, and an
/// export that dies for want of memory protects nothing at all.
///
/// The implementation was checked against the reference vector (argon2id,
/// v=19, m=65536, t=2, p=1, "password"/"somesalt") before these numbers were
/// trusted — a fast KDF and a wrong KDF look identical from the outside.
const int kTransferKdfMemoryKib = 128 * 1024;
const int kTransferKdfIterations = 3;
const int kTransferKdfParallelism = 4;
const int kTransferKdfSaltBytes = 16;

/// The most an archive may ask a reader to spend on its own KDF.
///
/// The seal's parameters come out of the file, and they are acted on BEFORE a
/// single tag has been checked: a header saying `m = 8 GiB` is a header that
/// allocates 8 GiB on a phone, from a file somebody sent. Bounded generously —
/// four times the cost this build writes, so an archive from a later, more
/// expensive build still opens — and refused past that (report24 CH-W2).
const int kTransferKdfMaxMemoryKib = 4 * kTransferKdfMemoryKib;
const int kTransferKdfMaxIterations = 16;
const int kTransferKdfMaxParallelism = 16;

/// And the same for the chunk size, which decides one allocation per chunk.
const int kTransferMaxChunkBytes = 8 * 1024 * 1024;

/// The longest metadata LINE a reader will accumulate before refusing.
///
/// Every line in this format is JSON with no payload in it — the magic, the
/// header, and one metadata object per record, which names an id and a length
/// and never carries the bytes. So a line is small by construction, and the
/// reader had no bound at all: it pulled until it found a newline or the
/// stream ended, holding everything it had seen. Pointing the importer at a
/// large file that happens to contain no newline — a video, a disk image, a
/// database — accumulated the whole of it in memory before anything could
/// judge it, and the file is chosen BEFORE the password is asked for
/// (report27 X03).
///
/// One mebibyte is three orders of magnitude past any line this writer
/// produces and small enough that refusing costs nothing. A file that needs
/// more than this for one line is not one of ours, which is exactly what the
/// error says.
const int kTransferMaxLineBytes = 1024 * 1024;

/// The largest payload one record may declare.
///
/// The length comes out of the file, so it is an untrusted number that a
/// reader would otherwise allocate on sight. It matches the export ceiling
/// ([kExportFileByteCeiling]) with room to spare rather than being a second
/// policy: anything this side of it is a file we would have written, anything
/// past it is a file describing something we never write.
const int kTransferMaxRecordBytes = 80 * 1024 * 1024;

/// Node configs reside in the settings store; a generous independent bound
/// keeps archive preview from assembling a file-sized identity record.
const int kTransferMaxIdentityConfigBytes = 64 * 1024;

int _transferPayloadLimit(TransferRecordKind? kind) => switch (kind) {
  TransferRecordKind.credential => kMaxSovereignCredentialBytes,
  TransferRecordKind.identity => kTransferMaxIdentityConfigBytes,
  _ => kTransferMaxRecordBytes,
};

/// What a record in the body is.
enum TransferRecordKind {
  /// A [DeviceSyncEvent] body, verbatim. Everything that has to MERGE rather
  /// than overwrite travels as one of these, so the offline merge and the
  /// over-the-network merge are the same code deciding the same way.
  sync,

  /// The node identity — this is the part that makes a fresh install become
  /// this device. Present only when the exporter chose to include it.
  identity,

  /// The owner's own profile record.
  profile,

  /// A settings value the device-group sync does NOT carry.
  ///
  /// Its allowlist is narrow by design — a window size or a file path belongs
  /// to one machine. But identity-level state lives in the same namespace (a
  /// claimed nickname, for one), and dropping it would lose it silently. So it
  /// travels, and the importer FILLS A GAP with it rather than overwriting:
  /// an archive does not get to decide that this device's value was wrong.
  setting,

  /// The sovereign credential — the master key this identity is NAMED by.
  ///
  /// Not the same thing as [identity], and the difference is the whole reason
  /// this exists. [identity] is the node config: the transport key a peer
  /// authenticates against. The credential is the hybrid master, and the
  /// address a person's contacts hold is `BLAKE3(ed25519 ‖ falcon512)` out of
  /// it. The Falcon half is drawn at random when the credential is minted and
  /// is reproducible from nothing — not from the phrase, not from the config.
  ///
  /// Without it an archive restores a device that talks on the right wire key
  /// and answers at an address nobody writes to. Measured in the field: "ещё
  /// проблема: восстановилась другая личность (другой node_id)".
  ///
  /// Still encrypted, exactly as it sits in the container: an XVSB opens with
  /// the 24 words, an XVRC with its own code. The archive carries the locked
  /// box, never the key to it.
  credential,

  /// One group or Space, as a snapshot — manifest, signed control log, epoch
  /// keys and history.
  ///
  /// The same snapshot a device seed sends to another device of this identity,
  /// because an archive is the same errand done offline: fill a device that
  /// holds none of this. It carries the epoch keys, which is what separates a
  /// restored conversation from a group that appears and is empty.
  ///
  /// A reader that predates this kind skips the record — the framing is
  /// length-prefixed and the kind is a NAME — and counts it as unknown, so an
  /// archive written here still restores everything else on an older build.
  group,

  /// One stored file's bytes.
  file,

  /// End of the body. See the note at the top of this file.
  end;

  static TransferRecordKind? fromName(String? name) {
    for (final k in TransferRecordKind.values) {
      if (k.name == name) return k;
    }
    return null;
  }
}

/// The groups half of an archive, as the exporter and the importer need it.
///
/// An interface rather than `GroupService` itself, for two reasons. The
/// transfer code is testable without a node behind it; and what an archive may
/// ask of the group layer is written down in ONE place — enumerate, snapshot,
/// restore — instead of being whatever the two call sites happened to reach
/// for.
abstract class ArchiveGroups {
  /// Every group and Space this identity would want back from an archive.
  Future<List<String>> archivableGroupIds();

  /// One group as an archive carries it, or `null` if it cannot be read.
  Future<String?> archiveSnapshot(String groupIdHex);

  /// Put one back. `false` when the snapshot was refused — a wrong identity, a
  /// manifest that does not verify, a body that does not parse.
  Future<bool> restoreSnapshot(String snapshotJson);

  /// Roughly how many bytes [archivableGroupIds] would add to an archive.
  ///
  /// A hint, and named so. It exists because a group's history dominates the
  /// size of an archive that has one, and a preview that left it out would
  /// answer "megabytes" for a file that turns out to be gigabytes — which is
  /// the one question the preview is asked. Cheap by construction: the stored
  /// bundle's own length, not a snapshot built twice.
  Future<int> archivableGroupBytes();
}

/// A layer whose state an archive carries as ordinary device-sync rows.
///
/// The cloud tree is the case this exists for: items, folders and share
/// capabilities are LWW rows, not files, so an archive carries the rows and the
/// far side folds them the way every other path does. They ride the `sync`
/// record kind — the same one conversations and settings use — because there is
/// nothing new about them on the wire; what is new is that somebody has to
/// claim them on the way in.
///
/// Two implementations rather than one, because the state lives in two places:
/// the cloud index, and the share registry with its secrets.
abstract class ArchiveCloudReader {
  /// This layer's own rows, as the archive should carry them.
  Future<List<DeviceSyncEvent>> archivableCloudEvents();
}

/// Read-only source from an unlocked local store, even without a live node.
class LocalArchiveCloudReader implements ArchiveCloudReader {
  const LocalArchiveCloudReader(this._read);
  final Future<List<DeviceSyncEvent>> Function() _read;

  @override
  Future<List<DeviceSyncEvent>> archivableCloudEvents() => _read();
}

abstract class ArchiveCloud implements ArchiveCloudReader {
  /// Whether rows of [kind] belong to this layer. The importer asks before
  /// handing an event over, so the knowledge of which kinds are whose stays
  /// with the layer that owns them.
  bool claimsSyncKind(DeviceSyncKind kind);

  /// Take rows out of an archive, and say how many were new here.
  ///
  /// A batch rather than one at a time: the merge is a fold over the whole set
  /// against what this device holds, which is how the same rows arriving from a
  /// sibling are merged.
  Future<int> adoptArchivedCloudEvents(List<DeviceSyncEvent> events);
}

/// One record: what it is, what it says, and (optionally) its bytes.
class TransferRecord {
  const TransferRecord({
    required this.kind,
    this.meta = const {},
    this.payload,
  }) : streamedPayload = null;

  TransferRecord._streamed({
    required this.kind,
    required this.meta,
    required TransferFilePayload reader,
  }) : payload = null,
       streamedPayload = reader;

  final TransferRecordKind kind;
  final Map<String, dynamic> meta;
  final Uint8List? payload;

  /// Only on opt-in streamed file records. Consume before the record stream
  /// advances. All existing buffered consumers keep their original contract.
  final TransferFilePayload? streamedPayload;

  int get payloadLength => streamedPayload?.length ?? payload?.length ?? 0;
}

/// A single-use window of exactly one file record. The archive reader owns
/// its lifetime: consumers may read sequential pieces, but may not advance
/// past the record with bytes remaining or use it after the stream closes.
class TransferFilePayload {
  TransferFilePayload._(this._body, this.length) : _remaining = length;

  final _ByteFeed _body;
  final int length;
  int _remaining;
  bool _active = true;
  bool _reading = false;

  int get remaining => _remaining;

  Future<Uint8List> readExact(int count) async {
    if (!_active || _reading || count <= 0 || count > _remaining) {
      throw StateError('invalid streamed archive file read');
    }
    _reading = true;
    try {
      final bytes = await _body.take(count);
      if (bytes == null) {
        throw const TransferException(TransferFailure.truncated, 'payload');
      }
      if (!_active) throw StateError('archive file reader closed');
      _remaining -= count;
      return bytes;
    } finally {
      _reading = false;
    }
  }

  void _invalidate() => _active = false;
}

/// How the body is protected, and with what parameters.
///
/// Kept as data rather than as constants so an archive written by an older
/// build still says how to open it. Constants would make yesterday's archive
/// unreadable the day the cost is raised.
class TransferSeal {
  const TransferSeal({
    required this.salt,
    required this.memoryKib,
    required this.iterations,
    required this.parallelism,
    required this.chunkBytes,
  });

  final Uint8List salt;
  final int memoryKib;
  final int iterations;
  final int parallelism;
  final int chunkBytes;

  Map<String, dynamic> toJson() => {
    'alg': 'chacha20-poly1305',
    'kdf': 'argon2id',
    'salt': base64.encode(salt),
    'm': memoryKib,
    't': iterations,
    'p': parallelism,
    'chunk': chunkBytes,
  };

  static TransferSeal? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final salt = raw['salt'];
    final m = raw['m'], t = raw['t'], p = raw['p'], chunk = raw['chunk'];
    if (raw['alg'] != 'chacha20-poly1305' || raw['kdf'] != 'argon2id') {
      return null;
    }
    if (salt is! String ||
        m is! int ||
        t is! int ||
        p is! int ||
        chunk is! int) {
      return null;
    }
    if (m <= 0 || t <= 0 || p <= 0 || chunk <= 0) return null;
    // Refused rather than clamped: a clamped cost would derive a DIFFERENT key
    // and report a wrong password for an archive that is merely too expensive,
    // which is the least useful thing to tell somebody.
    if (m > kTransferKdfMaxMemoryKib ||
        t > kTransferKdfMaxIterations ||
        p > kTransferKdfMaxParallelism ||
        chunk > kTransferMaxChunkBytes) {
      return null;
    }
    // Each Argon2id lane needs at least eight blocks.
    if (m < 8 * p) return null;
    final Uint8List saltBytes;
    try {
      saltBytes = base64.decode(salt);
    } on FormatException {
      return null;
    }
    if (saltBytes.isEmpty) return null;
    return TransferSeal(
      salt: saltBytes,
      memoryKib: m,
      iterations: t,
      parallelism: p,
      chunkBytes: chunk,
    );
  }
}

/// The readable head of an archive: who it belongs to, what is inside, and
/// whether a password is needed.
///
/// Everything here is readable WITHOUT the password on purpose — an importer
/// has to be able to say "this belongs to a different identity" or "this needs
/// a password" before asking for one. Nothing secret goes in here; the
/// fingerprint is a public node id.
class TransferHeader {
  // DateTime accepts up to 100 million days on either side of the Unix epoch.
  static const _maxCreatedMs = 8640000000000000;

  const TransferHeader({
    required this.createdMs,
    required this.nodeIdHex,
    required this.includesIdentity,
    required this.includesFiles,
    this.label,
    this.counts = const {},
    this.fileBytes = 0,
    this.seal,
  });

  final int createdMs;

  /// The identity this archive came from, as its public node id. An import
  /// into a different identity is refused on this, before anything is read.
  final String nodeIdHex;

  final String? label;
  final bool includesIdentity;
  final bool includesFiles;

  /// Per-kind record counts, for the preview shown before an import runs.
  final Map<String, int> counts;

  /// Total bytes of file payloads, so the preview can say how big this is.
  final int fileBytes;

  /// Null when the body is open.
  final TransferSeal? seal;

  bool get isSealed => seal != null;

  Map<String, dynamic> toJson() => {
    'v': _transferHeaderVersion,
    'created': createdMs,
    'node': nodeIdHex,
    if (label != null) 'label': label,
    'keys': includesIdentity,
    'files': includesFiles,
    'counts': counts,
    'fileBytes': fileBytes,
    if (seal != null) 'seal': seal!.toJson(),
  };

  static TransferHeader? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final version = raw['v'];
    if (version is! int || version != _transferHeaderVersion) return null;
    final created = raw['created'], node = raw['node'];
    if (created is! int ||
        created < -_maxCreatedMs ||
        created > _maxCreatedMs ||
        node is! String) {
      return null;
    }
    // A node id, not "some non-empty string". The reader is the only place
    // that can insist on this, and everything downstream assumes it: the
    // import compares it against this device's id, and the screen shows its
    // first eight characters — which a shorter one turned into a crash.
    if (!_looksLikeNodeId(node)) return null;
    final counts = <String, int>{};
    final rawCounts = raw['counts'];
    if (rawCounts is Map) {
      rawCounts.forEach((k, v) {
        if (k is String && v is int) counts[k] = v;
      });
    }
    final sealRaw = raw['seal'];
    final seal = sealRaw == null ? null : TransferSeal.fromJson(sealRaw);
    // A `seal` that is present but unreadable must not degrade into "open":
    // that would hand the caller a body it cannot parse and call it plaintext.
    if (raw.containsKey('seal') && seal == null) return null;
    final fileBytes = raw['fileBytes'];
    return TransferHeader(
      createdMs: created,
      nodeIdHex: node,
      label: raw['label'] is String ? raw['label'] as String : null,
      includesIdentity: raw['keys'] == true,
      includesFiles: raw['files'] == true,
      counts: counts,
      fileBytes: fileBytes is int ? fileBytes : 0,
      seal: seal,
    );
  }
}

/// A 64-character lowercase hex node id, and nothing else.
bool _looksLikeNodeId(String value) {
  if (value.length != 64) return false;
  for (final unit in value.codeUnits) {
    final isDigit = unit >= 0x30 && unit <= 0x39;
    final isLowerHex = unit >= 0x61 && unit <= 0x66;
    if (!isDigit && !isLowerHex) return false;
  }
  return true;
}

/// Why an archive could not be read.
///
/// Separate causes rather than one message, because the caller acts on them
/// differently: a wrong password is worth asking again, a wrong file is not,
/// and a truncated archive means "you have half a file", which the person
/// needs to hear in those words.
enum TransferFailure {
  notAnArchive,
  unsupportedVersion,
  badPassword,
  truncated,
  corrupt,

  /// Metadata or a payload exceeds the archive format's size limit.
  recordTooLarge,
}

class TransferException implements Exception {
  const TransferException(this.failure, [this.detail]);
  final TransferFailure failure;
  final String? detail;

  @override
  String toString() =>
      'TransferException(${failure.name}${detail == null ? '' : ': $detail'})';
}

Uint8List _encodeTransferMetadata(Map<String, dynamic> metadata) {
  final bytes = utf8.encode(jsonEncode(metadata));
  if (bytes.length > kTransferMaxLineBytes) {
    throw const TransferException(TransferFailure.recordTooLarge, 'metadata');
  }
  return bytes;
}

final Chacha20 _aead = Chacha20.poly1305Aead();

/// Derive the body key from a password, with the parameters the archive
/// itself declares.
Future<SecretKey> deriveTransferKey(String password, TransferSeal seal) async {
  final kdf = Argon2id(
    memory: seal.memoryKib,
    iterations: seal.iterations,
    parallelism: seal.parallelism,
    hashLength: 32,
  );
  return kdf.deriveKey(
    secretKey: SecretKey(utf8.encode(password)),
    nonce: seal.salt,
  );
}

/// 12-byte nonce from the chunk index.
///
/// Unique per chunk under a key derived from a fresh random salt, so no reuse.
/// It also pins ORDER: a chunk moved to another position decrypts under the
/// wrong nonce and fails its tag rather than being silently accepted.
Uint8List _chunkNonce(int index) {
  final n = Uint8List(12);
  var x = index;
  for (var i = 0; i < 8 && x != 0; i++) {
    n[i] = x & 0xff;
    x >>= 8;
  }
  return n;
}

/// Writes an archive to [sink].
///
/// [sink] is a function rather than an `IOSink` so the tests can collect bytes
/// in memory and the app can hand it a file, without either of them knowing
/// about the other.
class DataTransferWriter {
  DataTransferWriter._(this._sink, this._headerBytes, this._key, this._seal);

  final Future<void> Function(List<int> bytes) _sink;
  final Uint8List _headerBytes;
  final SecretKey? _key;
  final TransferSeal? _seal;

  final BytesBuilder _pending = BytesBuilder(copy: false);
  int _chunkIndex = 0;
  bool _closed = false;

  /// Start an archive: writes the magic and the header, and derives the body
  /// key when [password] is given.
  /// [cost] overrides the KDF parameters. It exists for the tests, which would
  /// otherwise pay the real cost for every archive they write; the archive
  /// carries whatever was used, so a cheap one still opens.
  static Future<DataTransferWriter> open({
    required Future<void> Function(List<int> bytes) sink,
    required TransferHeader header,
    String? password,
    TransferSeal? cost,
    Uint8List? saltForTest,
  }) async {
    TransferSeal? seal;
    SecretKey? key;
    if (password != null) {
      final salt =
          saltForTest ?? cost?.salt ?? _randomBytes(kTransferKdfSaltBytes);
      seal = TransferSeal(
        salt: salt,
        memoryKib: cost?.memoryKib ?? kTransferKdfMemoryKib,
        iterations: cost?.iterations ?? kTransferKdfIterations,
        parallelism: cost?.parallelism ?? kTransferKdfParallelism,
        chunkBytes: cost?.chunkBytes ?? kTransferChunkBytes,
      );
      key = await deriveTransferKey(password, seal);
    }
    final sealed = TransferHeader(
      createdMs: header.createdMs,
      nodeIdHex: header.nodeIdHex,
      label: header.label,
      includesIdentity: header.includesIdentity,
      includesFiles: header.includesFiles,
      counts: header.counts,
      fileBytes: header.fileBytes,
      seal: seal,
    );
    final headerBytes = _encodeTransferMetadata(sealed.toJson());
    await sink(utf8.encode('$kDataTransferMagic\n'));
    await sink(headerBytes);
    await sink(const [0x0a]);
    return DataTransferWriter._(sink, headerBytes, key, seal);
  }

  /// Append one record.
  Future<void> add(TransferRecord record) async {
    if (record.streamedPayload != null) {
      throw StateError('streamed records require addStreamed');
    }
    if (_closed) {
      throw StateError('the archive is closed');
    }
    // PRESENT MEANS "HAS A PAYLOAD", including an empty one.
    //
    // Omitting `n` for a zero-length payload made an empty file
    // indistinguishable from a record that carries nothing at all: the reader
    // answered null, the importer skipped it, and a file the export had
    // already counted was simply not restored (report27 X04). An archive from
    // an older build still omits the key and still reads as it did.
    await _writeRecordHeader(record.kind, record.meta, record.payload?.length);
    final payload = record.payload;
    if (payload != null && payload.isNotEmpty) await _body(payload);
  }

  /// Append a record whose payload is STREAMED, never held.
  ///
  /// [length] is declared in the record header before a byte of the payload is
  /// written, which is what lets the reader skip a record it does not
  /// understand — so it has to be right. A stream that delivers a different
  /// number of bytes than it promised leaves an archive whose records no
  /// longer line up, and that is worth failing the export over rather than
  /// writing a file that reads as damaged later.
  Future<void> addStreamed({
    required TransferRecordKind kind,
    required int length,
    required Stream<List<int>> payload,
    Map<String, dynamic> meta = const {},
  }) async {
    if (_closed) {
      throw StateError('the archive is closed');
    }
    // Always, for the reason in [add]: a streamed record HAS a payload, and a
    // zero-byte one is a file that exists and is empty.
    await _writeRecordHeader(kind, meta, length);
    var written = 0;
    await for (final chunk in payload) {
      written += chunk.length;
      if (written > length) {
        throw StateError(
          'record payload is longer than the $length bytes it declared',
        );
      }
      await _body(chunk);
    }
    if (written != length) {
      throw StateError(
        'record payload declared $length bytes and delivered $written',
      );
    }
  }

  Future<void> _writeRecordHeader(
    TransferRecordKind kind,
    Map<String, dynamic> metadata,
    int? length,
  ) async {
    if (length != null && length < 0) {
      throw const TransferException(TransferFailure.corrupt, 'payload length');
    }
    if (length != null && length > _transferPayloadLimit(kind)) {
      throw const TransferException(TransferFailure.recordTooLarge);
    }
    final head = <String, dynamic>{
      'k': kind.name,
      for (final entry in metadata.entries)
        if (entry.key != 'k' && entry.key != 'n') entry.key: entry.value,
      'n': ?length,
    };
    await _body(_encodeTransferMetadata(head));
    await _body(const [0x0a]);
  }

  /// Write the end marker and flush what is left.
  Future<void> close() async {
    if (_closed) return;
    await add(const TransferRecord(kind: TransferRecordKind.end));
    _closed = true;
    await _flush(force: true);
  }

  Future<void> _body(List<int> bytes) async {
    if (_key == null) {
      await _sink(bytes);
      return;
    }
    // Bound staging even when a caller already holds a large record. Every
    // completed chunk is encrypted and handed to the sink before reading on.
    final chunkBytes = _seal!.chunkBytes;
    var offset = 0;
    while (offset < bytes.length) {
      final room = chunkBytes - _pending.length;
      final end = offset + room < bytes.length ? offset + room : bytes.length;
      _pending.add(bytes.sublist(offset, end));
      offset = end;
      await _flush();
    }
  }

  Future<void> _flush({bool force = false}) async {
    final key = _key;
    final seal = _seal;
    if (key == null || seal == null) return;
    while (_pending.length >= seal.chunkBytes ||
        (force && _pending.length > 0)) {
      final all = _pending.takeBytes();
      final take = all.length < seal.chunkBytes ? all.length : seal.chunkBytes;
      final chunk = Uint8List.sublistView(all, 0, take);
      if (take < all.length) {
        _pending.add(Uint8List.sublistView(all, take));
      }
      final box = await _aead.encrypt(
        chunk,
        secretKey: key,
        nonce: _chunkNonce(_chunkIndex),
        aad: _headerBytes,
      );
      _chunkIndex++;
      final sealedLen = box.cipherText.length + box.mac.bytes.length;
      final frame = Uint8List(4)
        ..buffer.asByteData().setUint32(0, sealedLen, Endian.little);
      await _sink(frame);
      await _sink(box.cipherText);
      await _sink(box.mac.bytes);
    }
  }
}

/// Reads an archive from a byte stream.
///
/// Two steps on purpose: [readHeader] first, so the caller can look at the
/// archive — whose it is, what is in it, whether it is sealed — and decide
/// whether to ask for a password at all; then [records], which needs the
/// password only if the header said so.
class DataTransferReader {
  DataTransferReader._(this._feed, this.header, this._headerBytes);

  final _ByteFeed _feed;
  final TransferHeader header;
  final Uint8List _headerBytes;

  static Future<DataTransferReader> open(Stream<List<int>> bytes) async {
    // OWNERSHIP STARTS HERE. `_ByteFeed` builds a `StreamIterator`, which
    // subscribes — so from this line on there is a live subscription, and for
    // a file that is an open handle. Every refusal below used to leave with it
    // still held: a wrong magic, a newer generation, a truncated or
    // unparseable header. A caller that never got a reader has nothing to
    // close (report27 X09).
    final feed = _ByteFeed(bytes);
    try {
      return await _openOn(feed);
    } catch (_) {
      await feed.cancel(ignoreFailure: true);
      rethrow;
    }
  }

  static Future<DataTransferReader> _openOn(_ByteFeed feed) async {
    final magic = await feed.line(overflow: TransferFailure.notAnArchive);
    if (magic == null) {
      throw const TransferException(TransferFailure.notAnArchive, 'empty file');
    }
    if (magic != kDataTransferMagic) {
      // A file from a LATER generation says so by its magic; anything else is
      // simply not one of ours, and the two deserve different words.
      if (magic.startsWith('XVEILBK')) {
        throw const TransferException(TransferFailure.unsupportedVersion);
      }
      throw const TransferException(TransferFailure.notAnArchive);
    }
    final headerLine = await feed.line();
    if (headerLine == null) {
      throw const TransferException(TransferFailure.truncated, 'no header');
    }
    final Object? raw;
    try {
      raw = jsonDecode(headerLine);
    } on FormatException {
      throw const TransferException(TransferFailure.corrupt, 'header');
    }
    final version = raw is Map ? raw['v'] : null;
    if (version is int && version != _transferHeaderVersion) {
      throw const TransferException(TransferFailure.unsupportedVersion);
    }
    final header = TransferHeader.fromJson(raw);
    if (header == null) {
      throw const TransferException(TransferFailure.corrupt, 'header');
    }
    return DataTransferReader._(
      feed,
      header,
      Uint8List.fromList(utf8.encode(headerLine)),
    );
  }

  /// Release the underlying stream.
  ///
  /// Reading to the end does not do this on its own: a `StreamIterator` that
  /// ran out still holds its subscription, and a preview that read only the
  /// header never asked for another byte. For a file that is an open handle
  /// with nobody left to close it.
  ///
  /// Use [ignoreFailure] when an earlier failure already explains the result.
  Future<void> close({bool ignoreFailure = false}) =>
      _feed.cancel(ignoreFailure: ignoreFailure);

  /// The records, in the order they were written.
  ///
  /// [onlyKinds] selects which records to return. Other payloads are read
  /// without assembling them. Sealed chunks are still authenticated.
  /// With [streamFilePayloadsAbove], selected file records above that size
  /// expose a bounded reader instead of allocating the entire payload.
  ///
  /// Throws [TransferException] with [TransferFailure.badPassword] when the
  /// first chunk cannot be authenticated with the password and header.
  Stream<TransferRecord> records({
    String? password,
    Set<TransferRecordKind>? onlyKinds,
    int? streamFilePayloadsAbove,
  }) async* {
    final seal = header.seal;
    _ByteFeed body = _feed;
    if (seal != null) {
      if (password == null) {
        // Same reason as `open`: the subscription is live and this caller is
        // not coming back for it (report27 X09).
        await close(ignoreFailure: true);
        throw const TransferException(TransferFailure.badPassword, 'sealed');
      }
      final SecretKey key;
      try {
        key = await deriveTransferKey(password, seal);
      } catch (_) {
        await close(ignoreFailure: true);
        rethrow;
      }
      body = _ByteFeed(_unsealed(_feed, key, seal));
    }
    var sawEnd = false;
    try {
      while (true) {
        final line = await body.line();
        if (line == null) break;
        if (line.isEmpty) continue;
        Object? decoded;
        try {
          decoded = jsonDecode(line);
        } catch (_) {
          throw const TransferException(
            TransferFailure.corrupt,
            'record header',
          );
        }
        if (decoded is! Map) {
          throw const TransferException(
            TransferFailure.corrupt,
            'record header',
          );
        }
        final name = decoded['k'];
        final n = decoded['n'];
        if (name is! String ||
            name.isEmpty ||
            (decoded.containsKey('n') && (n is! int || n < 0))) {
          throw const TransferException(
            TransferFailure.corrupt,
            'record header',
          );
        }
        final kind = TransferRecordKind.fromName(name);
        if (n is int && n > _transferPayloadLimit(kind)) {
          throw const TransferException(TransferFailure.recordTooLarge);
        }
        if (kind == null ||
            kind == TransferRecordKind.end ||
            (onlyKinds != null && !onlyKinds.contains(kind))) {
          if (n is int && !await body.skip(n)) {
            throw const TransferException(TransferFailure.truncated, 'payload');
          }
          if (kind == TransferRecordKind.end) {
            sawEnd = true;
            break;
          }
          continue;
        }
        final meta = <String, dynamic>{};
        decoded.forEach((k, v) {
          if (k is String && k != 'k' && k != 'n') meta[k] = v;
        });
        if (kind == TransferRecordKind.file &&
            n is int &&
            streamFilePayloadsAbove != null &&
            n > streamFilePayloadsAbove) {
          final reader = TransferFilePayload._(body, n);
          try {
            yield TransferRecord._streamed(
              kind: kind,
              meta: meta,
              reader: reader,
            );
            if (reader.remaining != 0) {
              throw StateError('streamed archive file was not consumed');
            }
          } finally {
            reader._invalidate();
          }
          continue;
        }
        // `n` present at all says this record has a payload; zero is an
        // empty payload, not a missing one.
        final payload = n is int ? await body.take(n) : null;
        if (n is int && payload == null) {
          throw const TransferException(TransferFailure.truncated, 'payload');
        }
        yield TransferRecord(kind: kind, meta: meta, payload: payload);
      }
      if (!sawEnd) {
        throw const TransferException(
          TransferFailure.truncated,
          'no end marker',
        );
      }
    } finally {
      // Reaching the end marker makes a failed close part of the read result.
      // Earlier exits already have a reason, including a consumer deliberately
      // stopping the stream. Cleanup must not replace that reason.
      try {
        if (!identical(body, _feed)) {
          await body.cancel(ignoreFailure: !sawEnd);
        }
      } catch (_) {
        await close(ignoreFailure: true);
        rethrow;
      }
      await close(ignoreFailure: !sawEnd);
    }
  }

  Stream<List<int>> _unsealed(
    _ByteFeed feed,
    SecretKey key,
    TransferSeal seal,
  ) async* {
    var index = 0;
    while (true) {
      final frame = await feed.take(4);
      if (frame == null) return;
      final sealedLen = ByteData.sublistView(frame).getUint32(0, Endian.little);
      // BOUNDED FROM ABOVE AS WELL. This is a uint32 out of the file — up to
      // four gibibytes — and only the floor was checked, so `take` below
      // accumulated whatever it declared before the AEAD could say a word
      // about it (report27 X03).
      //
      // The ceiling is not a new policy: the header declares `chunkBytes`,
      // already validated against `kTransferMaxChunkBytes` when it was parsed,
      // and the writer seals at most that much plaintext. Plus the 16-byte
      // tag, that is the largest frame this format can contain.
      if (sealedLen < 16 || sealedLen > seal.chunkBytes + 16) {
        throw const TransferException(TransferFailure.corrupt, 'chunk length');
      }
      final sealed = await feed.take(sealedLen);
      if (sealed == null) {
        throw const TransferException(TransferFailure.truncated, 'chunk');
      }
      final cipher = Uint8List.sublistView(sealed, 0, sealedLen - 16);
      final mac = Mac(Uint8List.sublistView(sealed, sealedLen - 16));
      try {
        final plain = await _aead.decrypt(
          SecretBox(cipher, nonce: _chunkNonce(index), mac: mac),
          secretKey: key,
          aad: _headerBytes,
        );
        yield plain;
      } on SecretBoxAuthenticationError {
        // The first chunk failing is overwhelmingly "wrong password"; a later
        // one cannot be, since the key already opened everything before it —
        // that is damage, and saying "wrong password" there would send the
        // person to type a password that was right all along.
        throw TransferException(
          index == 0 ? TransferFailure.badPassword : TransferFailure.corrupt,
          index == 0 ? null : 'chunk $index',
        );
      }
      index++;
    }
  }
}

final class TransferReadFailure implements Exception {
  const TransferReadFailure(this.error);
  final FileSystemException error;

  @override
  String toString() => 'Could not read archive';
}

/// Incremental reader over a byte stream: give me a line, give me N bytes.
///
/// A QUEUE of arriving chunks with a cursor, not one growing buffer. The first
/// version concatenated everything held so far with each new chunk, so reading
/// N bytes in c-sized pieces copied about N²/2c bytes — measured at 136 MB of
/// copying for a 4 MiB record arriving in 64 KiB chunks. Nothing about that is
/// visible in a small test; it turns into a phone that stalls on a real
/// attachment.
class _ByteFeed {
  _ByteFeed(Stream<List<int>> source) : _it = StreamIterator(source);

  final StreamIterator<List<int>> _it;

  /// Arrived, unconsumed chunks. Bytes are copied ONCE, into whatever the
  /// caller asked for.
  final Queue<Uint8List> _chunks = Queue<Uint8List>();

  /// How far into `_chunks.first` the reader has already gone.
  int _offset = 0;

  /// Total unconsumed bytes across the queue.
  int _available = 0;

  bool _done = false;
  bool _cancelled = false;

  Future<bool> _pull() async {
    if (_done) return false;
    try {
      if (!await _it.moveNext()) {
        _done = true;
        return false;
      }
    } on FileSystemException catch (error) {
      _done = true;
      throw TransferReadFailure(error);
    }
    final chunk = _it.current;
    if (chunk.isEmpty) return true;
    _chunks.add(chunk is Uint8List ? chunk : Uint8List.fromList(chunk));
    _available += chunk.length;
    return true;
  }

  /// Release the source.
  ///
  /// Deliberately idempotent and safe to call after the stream ended: a reader
  /// that is done, one that was abandoned after the header, and one that threw
  /// all reach here, and only the first of those has already finished with the
  /// iterator.
  Future<void> cancel({bool ignoreFailure = false}) async {
    if (_cancelled) return;
    _cancelled = true;
    _done = true;
    _chunks.clear();
    _available = 0;
    _offset = 0;
    try {
      await _it.cancel();
    } catch (error, stack) {
      if (ignoreFailure) return;
      if (error is FileSystemException) {
        Error.throwWithStackTrace(TransferReadFailure(error), stack);
      }
      rethrow;
    }
  }

  /// Index of [byte] in the queued bytes, or -1.
  int _indexOf(int byte) {
    var seen = 0;
    var from = _offset;
    for (final chunk in _chunks) {
      final at = chunk.indexOf(byte, from);
      if (at >= 0) return seen + (at - from);
      seen += chunk.length - from;
      from = 0;
    }
    return -1;
  }

  /// Remove and return the next [n] queued bytes. Caller has checked they are
  /// there.
  Uint8List _consume(int n) {
    final out = Uint8List(n);
    _advance(n, into: out);
    return out;
  }

  /// Advance over [n] queued bytes, optionally copying them into [into].
  void _advance(int n, {Uint8List? into}) {
    var consumed = 0;
    while (consumed < n) {
      final chunk = _chunks.first;
      final from = _offset;
      final take = (n - consumed).clamp(0, chunk.length - from);
      into?.setRange(consumed, consumed + take, chunk, from);
      consumed += take;
      _offset += take;
      if (_offset >= chunk.length) {
        _chunks.removeFirst();
        _offset = 0;
      }
    }
    _available -= n;
  }

  /// Up to the next `\n`, decoded as UTF-8; null at end of stream.
  Future<String?> line({
    TransferFailure overflow = TransferFailure.recordTooLarge,
  }) async {
    var newline = _indexOf(0x0a);
    while (newline < 0 && _available <= kTransferMaxLineBytes) {
      final before = _available;
      if (!await _pull()) {
        if (_available == 0) return null;
        break;
      }
      // Bytes already queued were searched before the pull. Scan only the
      // new chunk, including when a source emits many small fragments.
      if (_available > before) {
        final at = _chunks.last.indexOf(0x0a);
        if (at >= 0) newline = before + at;
      }
    }
    final length = newline < 0 ? _available : newline;
    if (length > kTransferMaxLineBytes) {
      throw TransferException(overflow, 'metadata line');
    }
    final bytes = _consume(length);
    if (newline >= 0) _advance(1);
    try {
      return utf8.decode(bytes);
    } on FormatException {
      throw const TransferException(
        TransferFailure.corrupt,
        'metadata encoding',
      );
    }
  }

  /// Exactly [n] bytes; null when the stream ends first.
  Future<Uint8List?> take(int n) async {
    while (_available < n) {
      if (!await _pull()) return null;
    }
    return _consume(n);
  }

  /// Discard each available chunk before pulling the next one.
  Future<bool> skip(int n) async {
    while (n > 0) {
      if (_available == 0 && !await _pull()) return false;
      final count = n.clamp(0, _available);
      _advance(count);
      n -= count;
    }
    return true;
  }
}

Uint8List _randomBytes(int n) {
  final rnd = SecretKeyData.random(length: n);
  return Uint8List.fromList(rnd.bytes);
}
