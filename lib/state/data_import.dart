// Reading an archive back, and merging rather than replacing.
//
// The merge is not written here. Every record that describes state two devices
// can both have — a contact, a message, a read mark, a call — is a
// [DeviceSyncEvent], and it is handed to the appliers the device group already
// feeds ([DeviceSyncAppliers]). They carry the rules: newest wins per
// (kind, key), nothing takes effect before its own timestamp, one slot applies
// serially. So importing a file from the other device converges on exactly the
// state the two devices would have reached had they simply seen each other.
//
// That is what makes the three things asked for true at once:
//
//   * nothing is duplicated — a message already here is the same (kind, key)
//     slot, and `applyMirroredMessage` is keyed by message id;
//   * what is missing is added;
//   * what is stale loses, because the newer stamp wins.
//
// What this file DOES decide, because no sync event covers it:
//
//   * the identity. An archive that carries one can only be applied to a space
//     that has none — adopting an identity over a working one would leave a
//     device holding messages it can no longer read.
//   * the profile and the settings the device group does not sync: they FILL
//     GAPS. An archive is a photograph of another moment, and a photograph
//     does not get to overwrite a name this device is using now.
//   * files: fill gaps and repair damaged content when a manifest proves
//     which bytes belong to that file.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../core/error_journal.dart';
import '../data/node/sovereign_identity_material.dart'
    show
        hasSovereignCredentialEnvelope,
        kSovereignBundleSetting,
        readSovereignCredential;
import '../data/storage/file_store.dart'
    show VerifiedFilePieceWrites, kMaxStoredFileBytes;
import '../data/storage/storage.dart';
import '../domain/content_manifest.dart';
import '../domain/data_transfer.dart';
import '../domain/device_sync.dart';
import '../domain/identity.dart';
import 'device_sync_appliers.dart';
import 'transferable_settings.dart';
import 'transferable_files.dart';

/// Why an archive or one of its identity records was refused.
enum ImportRefusal {
  /// It belongs to a different identity. Merging two identities' histories
  /// would attribute one person's messages to another; there is no version of
  /// this that is helpful.
  otherIdentity,

  /// It carries an identity and this space already has one.
  identityWouldBeReplaced,

  /// Nothing is listening — the app's appliers are not wired yet. Reported
  /// rather than silently applying none of the merge.
  noAppliers,
}

/// The import stopped part-way, and this is what had already been applied.
///
/// A streaming import is not atomic and is not meant to be: records are
/// applied as they arrive, which is what lets an archive larger than memory be
/// merged at all. A failed read or write can leave already admitted records
/// behind. Keep their counts with the cause so the caller can report both.
class ImportInterrupted implements Exception {
  const ImportInterrupted(this.partial, this.cause);

  /// What had been admitted or recorded when the import stopped.
  final DataImportReport partial;

  /// The archive or destination failure that interrupted the import.
  final Object cause;

  @override
  String toString() =>
      'ImportInterrupted(after ${partial.syncEvents} entries: $cause)';
}

class ImportRefused implements Exception {
  const ImportRefused(this.reason, {this.archiveNodeId});
  final ImportRefusal reason;
  final String? archiveNodeId;

  @override
  String toString() => 'ImportRefused(${reason.name})';
}

/// What an import did, in the terms the person asked the question in.
class DataImportReport {
  const DataImportReport({
    required this.syncEvents,
    required this.filesAdded,
    required this.filesAlreadyHere,
    required this.settingsFilled,
    required this.settingsKept,
    required this.settingsRefused,
    required this.identityAdopted,
    this.credentialAdopted = false,
    required this.profileFilled,
    required this.unknownRecords,
    required this.unconfirmedAppliers,
    this.failedApplies = 0,
    this.groupsRestored = 0,
    this.groupsRefused = 0,
    this.cloudRowsAdopted = 0,
    this.cloudRowsRefused = 0,
    this.stoppedForIdentityChange = false,
  });

  /// Events handed to the appliers. Not the same as "changes": an event for
  /// something already here changes nothing, which is the point of a merge.
  final int syncEvents;

  /// New and repaired file records.
  final int filesAdded;
  final int filesAlreadyHere;

  /// Whether the sovereign credential came from the archive.
  ///
  /// Separate from [identityAdopted] because they are different keys doing
  /// different jobs: the node config is what a peer authenticates against, the
  /// credential is what the identity is NAMED by. An archive can carry one
  /// without the other, and a restore that takes only the first lands at an
  /// address nobody writes to.
  final bool credentialAdopted;

  /// Settings this device did not have, taken from the archive.
  final int settingsFilled;

  /// Settings this device had already, and kept.
  final int settingsKept;

  /// Settings the archive carried that are not transferable — credentials,
  /// key material, machine-local state. Counted rather than dropped in
  /// silence: an archive holding these is worth knowing about.
  final int settingsRefused;

  final bool identityAdopted;
  final bool profileFilled;

  /// Groups and Spaces the group layer accepted.
  final int groupsRestored;

  /// Groups the archive carried and this run did not put back — a snapshot the
  /// group layer refused, a payload that would not decode, or an import with no
  /// group layer to hand them to. Counted so the report can say so: a group
  /// silently absent afterwards looks exactly like a group the archive never
  /// had.
  final int groupsRefused;

  /// Cloud rows this device did not already have a newer version of.
  final int cloudRowsAdopted;

  /// Cloud rows the archive carried with no layer here to take them.
  final int cloudRowsRefused;

  /// Records from a newer vocabulary, skipped.
  final int unknownRecords;

  /// Appliers that took events but cannot report when their writes finish.
  /// Non-zero means part of the merge is still landing after this report.
  final int unconfirmedAppliers;

  /// Queued writes that THREW, across the appliers that count them.
  ///
  /// A different fact from [unconfirmedAppliers], which is about appliers that
  /// cannot report at all. This one is a disk or commit error the gate
  /// deliberately survives — it must not poison the slot behind it — and which
  /// used to be swallowed whole, so a screen said the merge was done with part
  /// of it missing (report27 X06).
  final int failedApplies;

  /// The original identity stopped owning this import before it settled.
  final bool stoppedForIdentityChange;
}

enum _FileImport { restored, alreadyHere, ownerChanged }

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

String _decodeArchivedIdentity(Uint8List? bytes) {
  if (bytes == null || bytes.isEmpty) {
    throw const TransferException(TransferFailure.corrupt, 'empty node config');
  }
  final String config;
  try {
    config = utf8.decode(bytes).trim();
  } on FormatException {
    throw const TransferException(TransferFailure.corrupt, 'identity encoding');
  }
  if (config.isEmpty) {
    throw const TransferException(TransferFailure.corrupt, 'empty node config');
  }
  return config;
}

Uint8List _readArchivedCredential(TransferRecord record) {
  final bytes = record.payload;
  if (bytes == null || !hasSovereignCredentialEnvelope(bytes)) {
    throw const TransferException(TransferFailure.corrupt, 'identity credential');
  }
  return bytes;
}

/// Reads an archive into an open space.
class DataImporter {
  DataImporter({
    required Storage storage,
    required DeviceSyncAppliers appliers,
    required String selfNodeIdHex,
    String? localDeviceNodeIdHex,
    ArchiveGroups? groups,
    List<ArchiveCloud> cloud = const [],
  }) : this._(storage, appliers, selfNodeIdHex, localDeviceNodeIdHex, groups, cloud);

  DataImporter._(
    this._storage,
    this._appliers,
    this._selfNodeIdHex,
    this._localDeviceNodeIdHex,
    this._groups,
    this._cloud,
  );

  final Storage _storage;
  final DeviceSyncAppliers _appliers;

  /// The group layer, or `null` where there is none.
  ///
  /// An import that cannot reach it does not drop the groups quietly: their
  /// records are counted as REFUSED, so the report says an archive carried
  /// groups this run could not put back. Silence here would read as "the
  /// archive had none".
  final ArchiveGroups? _groups;

  /// The layers that own device-sync rows an applier does not apply — the cloud
  /// index and the share registry. Empty where there are none, and their rows
  /// are then counted as refused rather than passing for applied.
  final List<ArchiveCloud> _cloud;

  /// The identity this device is running as — empty when it has none yet,
  /// which is the only case in which an archive may bring one.
  final String _selfNodeIdHex;

  /// Trusted current transport id, captured by the caller with the identity.
  /// Older archives used this device's id as owner. This permits its own old
  /// archives, never arbitrary device ids claimed by an archive or document.
  final String? _localDeviceNodeIdHex;

  bool _claimedByCloud(DeviceSyncEvent event) {
    for (final layer in _cloud) {
      if (layer.claimsSyncKind(event.kind)) return true;
    }
    // With no layer wired there is nobody to ask, so the KINDS decide. Without
    // this, an import on a device whose cloud service is not up would hand
    // these to the appliers, which apply none of them, and report them as
    // merged.
    return const {
      DeviceSyncKind.cloudEntry,
      DeviceSyncKind.cloudFolder,
      DeviceSyncKind.cloudReplica,
      DeviceSyncKind.cloudCapability,
    }.contains(event.kind);
  }

  /// Read the header alone: whose archive this is, what is in it, and whether
  /// it needs a password. Nothing is applied.
  static Future<TransferHeader> inspect(Stream<List<int>> bytes) async {
    final reader = await DataTransferReader.open(bytes);
    try {
      return reader.header;
    } finally {
      // A preview borrows the file for one line. Without this the picker's
      // read handle stays open for every archive the person looks at.
      await reader.close();
    }
  }

  /// The node identity an archive carries, and nothing else.
  ///
  /// For the one moment the ordinary import cannot serve: a clean install that
  /// has no container yet, and therefore no appliers, no signer and no session
  /// — the state in which an identity-bearing archive is the only thing that
  /// can decide who this device becomes. The caller stores this before the
  /// node boots, exactly as it would a recovery certificate, and merges the
  /// rest of the archive afterwards when there is something to merge into.
  ///
  /// Reads only as far as the identity record, which the writer puts second,
  /// before settings and before any message. Nothing is applied and nothing is
  /// written: this answers a question.
  ///
  /// Null when the archive carries no identity — which is the ordinary case
  /// for an archive exported without one, and not an error.
  static Future<String?> readIdentity(
    Stream<List<int>> bytes, {
    String? password,
  }) async {
    final reader = await DataTransferReader.open(bytes);
    try {
      if (!reader.header.includesIdentity) return null;
      await for (final record in reader.records(
        password: password,
        onlyKinds: const {TransferRecordKind.identity},
      )) {
        return _decodeArchivedIdentity(record.payload);
      }
      // The header said one was coming and none arrived. A file that lied is
      // refused rather than quietly obeyed, the same way the merge refuses it.
      throw const ImportRefused(ImportRefusal.identityWouldBeReplaced);
    } finally {
      await reader.close();
    }
  }

  /// The sovereign credential an archive carries, or null when it carries none.
  ///
  /// Read for the same reason [readIdentity] is: the onboarding ceremony has
  /// to put BOTH into the container before the node boots. The node config
  /// decides what this device speaks on the wire; this decides who it IS, and
  /// a restore that takes only the first produces a working install at an
  /// address the person's contacts do not hold.
  ///
  /// Comes back encrypted, exactly as the archive holds it. Which secret opens
  /// it is decided by its own magic — XVSB by the 24 words, XVRC by its code —
  /// and neither is in the file.
  static Future<Uint8List?> readCredential(
    Stream<List<int>> bytes, {
    String? password,
  }) async {
    final reader = await DataTransferReader.open(bytes);
    try {
      if (!reader.header.includesIdentity) return null;
      await for (final record in reader.records(
        password: password,
        onlyKinds: const {TransferRecordKind.credential},
      )) {
        return _readArchivedCredential(record);
      }
      // Absent is ordinary: every archive written before this record existed,
      // and every archive exported without the identity.
      return null;
    } finally {
      await reader.close();
    }
  }

  /// Extract both parts of the identity from one open archive before setup.
  /// The caller owns [reader]. Older archives can omit the credential.
  static Future<({String? config, Uint8List? credential})> readIdentityMaterial(
    DataTransferReader reader, {
    String? password,
  }) async {
    if (!reader.header.includesIdentity) {
      return (config: null, credential: null);
    }
    TransferRecord? identity;
    TransferRecord? credential;
    await for (final record in reader.records(
      password: password,
      onlyKinds: const {
        TransferRecordKind.identity,
        TransferRecordKind.credential,
      },
    )) {
      switch (record.kind) {
        case TransferRecordKind.identity:
          identity ??= record;
        case TransferRecordKind.credential:
          credential ??= record;
        default:
          break;
      }
      if (identity != null && credential != null) break;
    }
    if (identity == null) {
      throw const ImportRefused(ImportRefusal.identityWouldBeReplaced);
    }
    return (
      config: _decodeArchivedIdentity(identity.payload),
      credential: credential == null ? null : _readArchivedCredential(credential),
    );
  }

  /// Merge [bytes] into the open space.
  ///
  /// Refuses an archive for another identity before applying anything.
  /// An identity record that conflicts with the destination stops the merge
  /// and reports any work admitted before that record.
  /// [stillOurs], when given, is checked before admitting work: false stops
  /// the import where it stands.
  ///
  /// An import is long and the appliers are an app-wide registry that an
  /// identity switch re-populates — so a switch halfway through used to send
  /// the REST of somebody's archive into the identity they had just moved to
  /// (report27 X02). Stopping is the honest outcome: what was applied belongs
  /// to the identity that agreed to it, and the report says how far it got.
  Future<DataImportReport> run({
    required Stream<List<int>> bytes,
    String? password,
    void Function(int records)? onProgress,
    bool Function()? stillOurs,
  }) async {
    final appliers = _appliers.snapshot();
    final reader = await DataTransferReader.open(bytes);
    try {
      return await _runOn(
        reader,
        appliers,
        password: password,
        onProgress: onProgress,
        stillOurs: stillOurs,
      );
    } finally {
      // FROM THE MOMENT THE READER EXISTS. Every refusal below — a different
      // identity, no appliers, and whatever the record loop throws — used to
      // leave with the subscription still held (report27 X09). The record
      // stream reports a failed close at its end. This also covers preflight
      // refusals, whose cause must survive cleanup.
      await reader.close(ignoreFailure: true);
    }
  }

  /// Merge the archive whose header the caller already showed to the user.
  /// The caller owns [reader] and closes it even when the merge is refused.
  Future<DataImportReport> runReader(
    DataTransferReader reader, {
    String? password,
    void Function(int records)? onProgress,
    bool Function()? stillOurs,
  }) => _runOn(
    reader,
    _appliers.snapshot(),
    password: password,
    onProgress: onProgress,
    stillOurs: stillOurs,
  );

  Future<DataImportReport> _runOn(
    DataTransferReader reader,
    DeviceSyncAppliers appliers, {
    String? password,
    void Function(int records)? onProgress,
    bool Function()? stillOurs,
  }) async {
    final header = reader.header;

    final self = _selfNodeIdHex.trim();
    if (self.isNotEmpty &&
        header.nodeIdHex != self &&
        header.nodeIdHex != _localDeviceNodeIdHex) {
      throw ImportRefused(
        ImportRefusal.otherIdentity,
        archiveNodeId: header.nodeIdHex,
      );
    }
    // The pre-flight no longer refuses on the mere PRESENCE of an identity
    // here. What it protected against — taking another device's node key — is
    // a comparison the record itself can make, byte against byte, and making
    // it here on the header's word refused the one arrangement that restores
    // an identity from an archive: adopt the key first, merge the rest after,
    // from the same file. The clone is still refused, at the record, where the
    // bytes are.
    if (appliers.count == 0) {
      throw const ImportRefused(ImportRefusal.noAppliers);
    }

    var stoppedForIdentityChange = false;
    bool mayApply() {
      if (!stoppedForIdentityChange && stillOurs?.call() == false) {
        stoppedForIdentityChange = true;
      }
      return !stoppedForIdentityChange;
    }

    var syncEvents = 0;
    var groupsRestored = 0;
    var groupsRefused = 0;
    var cloudRowsAdopted = 0;
    var cloudRowsRefused = 0;
    // Buffered rather than applied one at a time: the cloud merge is a fold
    // over the whole set against what this device holds, which is how the same
    // rows are merged when they arrive from a sibling. Flushed at the end of
    // the record loop AND on the way out of a truncated one, so an archive that
    // stops part-way still lands what it managed to read.
    final cloudBuffer = <DeviceSyncEvent>[];
    Future<void> flushCloud() async {
      if (cloudBuffer.isEmpty) return;
      final rows = List<DeviceSyncEvent>.of(cloudBuffer);
      cloudBuffer.clear();
      final taken = <DeviceSyncEvent>{};
      for (final layer in _cloud) {
        if (!mayApply()) return;
        final mine = [
          for (final e in rows)
            if (layer.claimsSyncKind(e.kind)) e,
        ];
        if (mine.isEmpty) continue;
        taken.addAll(mine);
        cloudRowsAdopted += await layer.adoptArchivedCloudEvents(mine);
      }
      // A cloud row no WIRED layer claims — the archive has capabilities and
      // only the index is up, say. Counted, because it is a row the archive
      // carried and this device did not take, which is the same thing a missing
      // layer means and must not read as a merge.
      cloudRowsRefused += rows.length - taken.length;
    }
    var filesAdded = 0;
    var filesHere = 0;
    var settingsFilled = 0;
    var settingsKept = 0;
    var settingsRefused = 0;
    var identityAdopted = false;
    var nodeConfigWritten = false;
    var credentialAdopted = false;
    var profileFilled = false;
    var unknown = 0;
    var seen = 0;

    // The report as it stands at any moment, so a failure can carry it.
    DataImportReport soFar() => DataImportReport(
      syncEvents: syncEvents,
      filesAdded: filesAdded,
      filesAlreadyHere: filesHere,
      settingsFilled: settingsFilled,
      settingsKept: settingsKept,
      settingsRefused: settingsRefused,
      identityAdopted: identityAdopted,
      credentialAdopted: credentialAdopted,
      profileFilled: profileFilled,
      unknownRecords: unknown,
      unconfirmedAppliers: appliers.unconfirmed,
      failedApplies: appliers.failedApplies,
      groupsRestored: groupsRestored,
      groupsRefused: groupsRefused,
      cloudRowsAdopted: cloudRowsAdopted,
      cloudRowsRefused: cloudRowsRefused,
      stoppedForIdentityChange: stoppedForIdentityChange,
    );

    (Object, StackTrace)? interruption;
    void recordInterruption(Object error, StackTrace stack) {
      if (interruption == null) {
        interruption = (error, stack);
        return;
      }
      errorJournal.record(
        kind: 'import-settlement',
        error: error,
        stack: stack,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
    }

    try {
      records: await for (final record in reader.records(password: password)) {
      if (!mayApply()) break;
      seen++;
      onProgress?.call(seen);
      if (!mayApply()) break;
      switch (record.kind) {
        case TransferRecordKind.sync:
          final body = record.meta['b'];
          if (body is! String) {
            unknown++;
            break;
          }
          final event = DeviceSyncEvent.fromBody(body);
          if (event == null) {
            // From a vocabulary this build does not have. The appliers would
            // skip it anyway; counting it keeps the report honest about an
            // archive written by a newer app.
            unknown++;
            break;
          }
          // A row the cloud layers own goes to them, not to the appliers —
          // no applier applies one, so delivering it would be a silent drop
          // dressed up as a merge. With no such layer wired, it is counted
          // refused for the same reason a group is (report27 X08).
          if (_claimedByCloud(event)) {
            if (_cloud.isEmpty) {
              cloudRowsRefused++;
            } else {
              cloudBuffer.add(event);
            }
            break;
          }
          if (await appliers.deliver(event, stillOurs: mayApply)) syncEvents++;

        case TransferRecordKind.identity:
          // The HEADER is a preview, never an authority. It said whether an
          // identity was coming; this record is the identity actually arriving,
          // and an archive whose header says `keys:false` can still carry one —
          // the two are written by whoever made the file.
          //
          // So every condition is checked here, against storage rather than
          // against the header's word: this device must hold no identity of its
          // own, the header must have declared one (an undeclared identity is a
          // file that lied, and is refused rather than quietly obeyed), and only
          // ONE may land — a second record in the same archive is somebody
          // trying again after the first was accepted.
          if (identityAdopted) {
            throw const ImportRefused(ImportRefusal.identityWouldBeReplaced);
          }
          if (!header.includesIdentity) {
            throw const ImportRefused(ImportRefusal.identityWouldBeReplaced);
          }
          final incoming = _decodeArchivedIdentity(record.payload);
          final held = (await _storage.loadNodeConfig() ?? '').trim();
          if (!mayApply()) break records;
          // WHAT IS BEING REPLACED, not merely whether something is there.
          //
          // The refusal exists to stop one device taking ANOTHER device's node
          // key: two devices of one identity are one node, and the second one
          // to sign proves nothing. That is a comparison, and it used to be a
          // presence check — so an archive that carries the very key this
          // device already runs on was refused as if it were a clone, and the
          // only route the app offers for restoring an identity from an
          // archive (adopt it first, merge the rest after) could never take
          // its second step.
          //
          // Byte-equal is the whole of the licence. Anything else, including a
          // config that merely names the same identity, is the clone this
          // refuses.
          if (held.isNotEmpty && held != incoming) {
            throw const ImportRefused(ImportRefusal.identityWouldBeReplaced);
          }
          if (held.isEmpty) {
            await _storage.saveNodeConfig(incoming);
            nodeConfigWritten = true;
          }
          identityAdopted = true;

        case TransferRecordKind.credential:
          // THE SAME RULE AS THE NODE KEY, for the same reason.
          //
          // This is the hybrid master the identity is named by, so adopting it
          // over a different one would rename this device to an address its
          // contacts do not hold — the mirror of the clone the identity record
          // refuses. Byte-equal is the whole of the licence: the archive this
          // device itself wrote is welcome, another identity's is not.
          //
          // Filled only into a gap. A device that already holds a credential
          // keeps it, and one that holds none takes this — which is the
          // arrangement that makes an archive restore an identity rather than
          // a lookalike.
          if (!header.includesIdentity) {
            throw const ImportRefused(ImportRefusal.identityWouldBeReplaced);
          }
          final bundle = _readArchivedCredential(record);
          final heldCredential = await readSovereignCredential(_storage);
          if (!mayApply()) break records;
          final mine = heldCredential.bundle;
          if (mine != null && mine.isNotEmpty) {
            if (!_sameBytes(mine, bundle)) {
              throw const ImportRefused(ImportRefusal.identityWouldBeReplaced);
            }
            break;
          }
          if (heldCredential.corrupt) {
            // Unreadable is not absent. Writing over it would decide, on a
            // guess, which of two identities this device is.
            throw const ImportRefused(ImportRefusal.identityWouldBeReplaced);
          }
          await _storage.storeFile(
            kSovereignBundleSetting,
            Uint8List.fromList(bundle),
            name: 'sovereign-credential',
          );
          credentialAdopted = true;

        case TransferRecordKind.profile:
          final importedName = record.meta['displayName'];
          final importedUser = record.meta['username'];
          if ((importedName != null && importedName is! String) ||
              (importedUser != null && importedUser is! String)) {
            break;
          }
          final existing = await _storage.loadProfile();
          if (!mayApply()) break records;
          final hasName = (existing?.displayName ?? '').isNotEmpty;
          final hasUser = (existing?.username ?? '').isNotEmpty;
          if (hasName && hasUser) break;
          await _storage.saveProfile(
            UserProfile(
              displayName: hasName
                  ? existing!.displayName
                  : importedName as String?,
              username: hasUser
                  ? existing!.username
                  : importedUser as String?,
            ),
          );
          profileFilled = true;

        case TransferRecordKind.setting:
          final key = record.meta['key'];
          final value = record.meta['v'];
          if (key is! String || value is! String) break;
          // The exporter writes only transferable keys — but the archive is a
          // file, and a file says whatever its author wrote. Checked again on
          // arrival, because "the other side already filtered it" is not a
          // property of an untrusted input.
          if (!isTransferableSetting(key)) {
            settingsRefused++;
            break;
          }
          final here = await _storage.getSetting(key);
          if (!mayApply()) break records;
          if (here != null && here.isNotEmpty) {
            settingsKept++;
            break;
          }
          await _storage.putSetting(key, value);
          settingsFilled++;

        case TransferRecordKind.group:
          final payload = record.payload;
          final groups = _groups;
          if (payload == null || groups == null) {
            groupsRefused++;
            break;
          }
          final String snapshot;
          try {
            snapshot = utf8.decode(payload, allowMalformed: false);
          } on FormatException {
            groupsRefused++;
            break;
          }
          // The snapshot comes in by the SAME door a sibling device's does,
          // so the manifest, the signatures and the merge are judged by the
          // group layer's own rules rather than by a second set written here.
          // A refusal is counted, never thrown: one group that will not verify
          // is not a reason to abandon the conversations after it.
          if (await groups.restoreSnapshot(snapshot)) {
            groupsRestored++;
          } else {
            groupsRefused++;
          }

        case TransferRecordKind.file:
          final id = record.meta['id'];
          final payload = record.payload;
          if (id is! String || payload == null) break;
          if (!isTransferableFileId(id)) {
            throw const TransferException(
              TransferFailure.corrupt, 'reserved file namespace',
            );
          }
          switch (await _restoreFile(id, payload, mayApply)) {
            case _FileImport.restored:
              filesAdded++;
            case _FileImport.alreadyHere:
              filesHere++;
            case _FileImport.ownerChanged:
              break records;
          }

        case TransferRecordKind.end:
          break;
      }
      if (!mayApply()) break;
    }

    } on ImportRefused catch (error, stack) {
      if (syncEvents == 0 &&
          filesAdded == 0 &&
          settingsFilled == 0 &&
          groupsRestored == 0 &&
          !nodeConfigWritten &&
          !credentialAdopted &&
          !profileFilled) {
        rethrow;
      }
      recordInterruption(error, stack);
    } catch (error, stack) {
      recordInterruption(error, stack);
    }

    // A read or format error still leaves readable cloud rows to apply.
    // A destination failure or a conflicting identity stops new writes.
    final recordFailure = interruption?.$1;
    if (mayApply() &&
        (recordFailure == null ||
            recordFailure is TransferException ||
            recordFailure is TransferReadFailure)) {
      try {
        await flushCloud();
      } catch (error, stack) {
        recordInterruption(error, stack);
      }
    }

    // The appliers queue their writes behind per-slot chains; delivery only
    // means "decided". Settle admitted work before counting writes on either
    // outcome, including when a separate cloud write failed.
    try {
      await appliers.settleAll();
    } catch (error, stack) {
      recordInterruption(error, stack);
    }

    mayApply();
    final report = soFar();
    if (interruption case (final error, final stack)) {
      Error.throwWithStackTrace(ImportInterrupted(report, error), stack);
    }
    return report;
  }

  static final _contentAddress = RegExp(r'^[0-9a-f]{64}$');

  Future<_FileImport> _restoreFile(
    String id,
    Uint8List payload,
    bool Function() mayApply,
  ) async {
    final alreadyHere = await _storage.hasFile(id);
    if (!mayApply()) return _FileImport.ownerChanged;
    if (id.startsWith(kContentManifestFilePrefix)) {
      if (payload.length > kMaxStoredFileBytes) {
        throw const TransferException(
          TransferFailure.recordTooLarge,
          'manifest',
        );
      }
      if (alreadyHere) {
        final cid = id.substring(kContentManifestFilePrefix.length);
        if (archivedFileManifest(cid, payload) == null) {
          return _FileImport.alreadyHere;
        }
        final previous = await _storage.loadFile(
          id,
          maxBytes: kMaxStoredFileBytes,
        );
        if (!mayApply()) return _FileImport.ownerChanged;
        if (archivedFileManifest(cid, previous) != null) {
          return _FileImport.alreadyHere;
        }
      }
      await _storage.storeFile(id, payload);
      return _FileImport.restored;
    }

    final large = payload.length > kMaxStoredFileBytes;
    final raw = large || _contentAddress.hasMatch(id)
        ? await _storage.loadFile(
            '$kContentManifestFilePrefix$id',
            maxBytes: kMaxStoredFileBytes,
          )
        : null;
    if (!mayApply()) return _FileImport.ownerChanged;
    final manifest = archivedFileManifest(id, raw);
    if ((manifest != null && !manifest.verifyWhole(payload)) ||
        (large && manifest == null)) {
      throw const TransferException(
        TransferFailure.corrupt,
        'archived file does not match its stored manifest',
      );
    }
    if (!large) {
      if (alreadyHere) {
        if (manifest == null) return _FileImport.alreadyHere;
        final previous = await _storage.loadFile(id, maxBytes: payload.length);
        if (!mayApply()) return _FileImport.ownerChanged;
        if (previous != null && _sameBytes(previous, payload)) {
          return _FileImport.alreadyHere;
        }
      }
      await _storage.storeFile(id, payload, name: manifest?.name);
      return _FileImport.restored;
    }

    final verified = manifest!;
    var changed = false;
    for (var index = 0; index < verified.pieceCount; index++) {
      final start = index * verified.pieceSize;
      final length = verified.pieceLength(index);
      final piece = Uint8List.sublistView(payload, start, start + length);
      final previous = await _storage.readFileRange(id, start, length);
      if (!mayApply()) return _FileImport.ownerChanged;
      if (previous != null && _sameBytes(previous, piece)) continue;
      await _storage.storeVerifiedFilePiece(verified, index, piece);
      changed = true;
      if (!mayApply()) return _FileImport.ownerChanged;
    }
    if (await _storage.fileSize(id) != verified.size ||
        !await _storage.hasFile(id)) {
      throw StateError('large archived file is incomplete after saving');
    }
    return changed ? _FileImport.restored : _FileImport.alreadyHere;
  }
}
