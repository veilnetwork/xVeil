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
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../core/error_journal.dart';
import '../core/secret_wipe.dart';
import '../core/log.dart';
import '../data/storage/on_disk_blob_store.dart';
import '../data/archive_spool_cleanup.dart' show archiveSpoolPrefix;
import '../data/veil_stack.dart' show RuntimeDirLease;
import '../data/node/identity_material_mutation.dart';
import '../data/node/sovereign_identity_material.dart'
    show
        hasSovereignCredentialEnvelope,
        kSovereignBundleSetting,
        readSovereignCredential,
        readSovereignMaterial;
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
    throw const TransferException(
      TransferFailure.corrupt,
      'identity credential',
    );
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
  }) : this._(
         storage,
         appliers,
         selfNodeIdHex,
         localDeviceNodeIdHex,
         groups,
         cloud,
       );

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
  /// Validates the identity records through the end marker, skipping other
  /// payloads without assembling them. Nothing is applied or written.
  ///
  /// Null when the archive carries no identity — which is the ordinary case
  /// for an archive exported without one, and not an error.
  static Future<String?> readIdentity(
    Stream<List<int>> bytes, {
    String? password,
  }) async {
    final reader = await DataTransferReader.open(bytes);
    try {
      return (await readIdentityMaterial(reader, password: password)).config;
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
      return (await readIdentityMaterial(
        reader,
        password: password,
      )).credential;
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
          if (identity != null) {
            throw const TransferException(
              TransferFailure.corrupt,
              'duplicate identity record',
            );
          }
          identity = record;
        case TransferRecordKind.credential:
          if (credential != null) {
            throw const TransferException(
              TransferFailure.corrupt,
              'duplicate credential record',
            );
          }
          credential = record;
        default:
          break;
      }
    }
    if (identity == null) {
      throw const ImportRefused(ImportRefusal.identityWouldBeReplaced);
    }
    return (
      config: _decodeArchivedIdentity(identity.payload),
      credential: credential == null
          ? null
          : _readArchivedCredential(credential),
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

    Future<bool> configMayBeFilled() async {
      if (self.isNotEmpty) return false;
      final origin = await _storage.getSetting(kIdentityOriginSetting);
      if (origin != null && origin.isNotEmpty) return false;
      final saved = await readSovereignMaterial(_storage, strict: true);
      return saved == null || saved.isEmpty;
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
    String? pendingConfig;
    Uint8List? pendingCredential;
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
      records:
      await for (final record in reader.records(
        password: password,
        streamFilePayloadsAbove: kMaxStoredFileBytes,
      )) {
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
            if (await appliers.deliver(event, stillOurs: mayApply)) {
              syncEvents++;
            }

          case TransferRecordKind.identity:
            if (!header.includesIdentity || pendingConfig != null) {
              throw const ImportRefused(ImportRefusal.identityWouldBeReplaced);
            }
            final incoming = _decodeArchivedIdentity(record.payload);
            final held = await _storage.loadNodeConfig();
            if (!mayApply()) break records;
            // An existing configuration, including an unreadable/empty one,
            // is not the gap in a fresh space. Don't change a running device's
            // key just because its configuration has disappeared.
            final matches = held == null
                ? await configMayBeFilled()
                : held.trim() == incoming;
            if (!mayApply()) break records;
            if (!matches) {
              throw const ImportRefused(ImportRefusal.identityWouldBeReplaced);
            }
            pendingConfig = incoming;

          case TransferRecordKind.credential:
            if (!header.includesIdentity || pendingCredential != null) {
              throw const ImportRefused(ImportRefusal.identityWouldBeReplaced);
            }
            final bundle = _readArchivedCredential(record);
            final held = await readSovereignCredential(_storage);
            if (!mayApply()) break records;
            if (held.corrupt ||
                (held.bundle != null && !_sameBytes(held.bundle!, bundle))) {
              throw const ImportRefused(ImportRefusal.identityWouldBeReplaced);
            }
            // The credential and transport config describe the SAME restore.
            // Do not persist either until both records and the end marker have
            // been read. A conflict or truncated tail must not leave half of
            // an identity installed.
            pendingCredential = Uint8List.fromList(bundle);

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
            final streamed = record.streamedPayload;
            if (id is! String || (payload == null && streamed == null)) {
              throw const TransferException(
                TransferFailure.corrupt,
                'file record',
              );
            }
            if (!isTransferableFileId(id)) {
              throw const TransferException(
                TransferFailure.corrupt,
                'reserved file namespace',
              );
            }
            final result = streamed != null
                ? await _restoreStreamedFile(id, streamed, mayApply)
                : await _restoreFile(id, payload!, mayApply);
            switch (result) {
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

      if (mayApply() && header.includesIdentity) {
        final config = pendingConfig;
        final bundle = pendingCredential;
        if (config == null) {
          throw const ImportRefused(ImportRefusal.identityWouldBeReplaced);
        }
        await runIdentityMaterialMutation(_storage, () async {
          if (!mayApply()) return;
          // Recheck both against the destination at commit time, not just
          // when their records appeared (which can be much earlier).
          final heldConfig = await _storage.loadNodeConfig();
          final heldCredential = await readSovereignCredential(_storage);
          final matches = heldConfig == null
              ? await configMayBeFilled()
              : heldConfig.trim() == config;
          if (mayApply()) {
            final mine = heldCredential.bundle;
            if (!matches ||
                (heldConfig == null && mine != null && bundle == null) ||
                heldCredential.corrupt ||
                (mine != null && bundle != null && !_sameBytes(mine, bundle))) {
              throw const ImportRefused(ImportRefusal.identityWouldBeReplaced);
            }
            // Write the credential first. If the config write fails, a pending
            // restore can be retried with its recovery data; it must never look
            // like a standalone identity with a newly installed device key.
            if (bundle != null && mine == null) {
              await _storage.storeFile(
                kSovereignBundleSetting,
                bundle,
                name: 'sovereign-credential',
              );
              credentialAdopted = true;
            }
            if (mayApply()) {
              if (heldConfig == null) {
                await _storage.saveNodeConfig(config);
                nodeConfigWritten = true;
              }
              identityAdopted = true;
            }
          }
        });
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
      final cid = id.substring(kContentManifestFilePrefix.length);
      if (archivedFileManifest(cid, payload) == null) {
        throw const TransferException(
          TransferFailure.corrupt,
          'archived file manifest',
        );
      }
      if (alreadyHere) {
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

    final manifestKey = '$kContentManifestFilePrefix$id';
    final inspectManifest = _contentAddress.hasMatch(id);
    final raw = inspectManifest
        ? await _storage.loadFile(manifestKey, maxBytes: kMaxStoredFileBytes)
        : null;
    if (!mayApply()) return _FileImport.ownerChanged;
    final manifest = archivedFileManifest(id, raw);
    if (inspectManifest && manifest == null) {
      final recorded =
          raw != null ||
          await _storage.fileSize(manifestKey) != null ||
          await _storage.hasFile(manifestKey);
      if (!mayApply()) return _FileImport.ownerChanged;
      if (recorded) {
        throw const TransferException(
          TransferFailure.corrupt,
          'stored file manifest unavailable',
        );
      }
    }
    if (manifest != null && !manifest.verifyWhole(payload)) {
      throw const TransferException(
        TransferFailure.corrupt,
        'archived file does not match its stored manifest',
      );
    }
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

  /// Verify an entire large file before publishing any of its pieces, just
  /// as for a small file. An encrypted, temporary spool holds the verified
  /// pieces instead of retaining the entire payload in RAM. No plaintext,
  /// content identifier or key is written outside the active storage.
  Future<_FileImport> _restoreStreamedFile(
    String id,
    TransferFilePayload payload,
    bool Function() mayApply,
  ) async {
    if (!mayApply()) return _FileImport.ownerChanged;
    if (id.startsWith(kContentManifestFilePrefix)) {
      throw const TransferException(TransferFailure.recordTooLarge, 'manifest');
    }
    final raw = await _storage.loadFile(
      '$kContentManifestFilePrefix$id',
      maxBytes: kMaxStoredFileBytes,
    );
    if (!mayApply()) return _FileImport.ownerChanged;
    final manifest = archivedFileManifest(id, raw);
    if (manifest == null || manifest.size != payload.length) {
      throw const TransferException(
        TransferFailure.corrupt,
        'archived file does not match its stored manifest',
      );
    }
    final lease = await RuntimeDirLease.acquire(
      Directory.systemTemp.path,
      prefix: archiveSpoolPrefix(pid),
    );
    Uint8List? key;
    try {
      lease.startHeartbeat();
      if (!mayApply()) return _FileImport.ownerChanged;
      final random = SecretKeyData.random(length: 32);
      try {
        key = Uint8List.fromList(random.bytes);
      } finally {
        random.destroy();
      }
      final spool = OnDiskBlobStore(Directory(lease.path));
      // Nothing in the destination can change while we are checking the
      // archive's bytes. The spool's key is ephemeral and its name does not
      // reveal the file's content id or display name.
      for (var index = 0; index < manifest.pieceCount; index++) {
        final piece = await payload.readExact(manifest.pieceLength(index));
        if (!mayApply()) return _FileImport.ownerChanged;
        if (!manifest.verifyPiece(index, piece)) {
          throw const TransferException(
            TransferFailure.corrupt,
            'archived file piece does not match its manifest',
          );
        }
        await spool.storePiece('payload', key, index, piece);
        if (!mayApply()) return _FileImport.ownerChanged;
      }

      // Only after ALL the bytes have been authenticated and checked do we
      // allow publication. A failed destination write may be resumed, but
      // an invalid archive cannot install even a prefix.
      return await withSharedContentPin(_storage, id, () async {
        var changed = false;
        for (var index = 0; index < manifest.pieceCount; index++) {
          if (!mayApply()) return _FileImport.ownerChanged;
          final length = manifest.pieceLength(index);
          final piece = await spool.readPiece(
            'payload',
            key!,
            index,
            expectedPlaintextBytes: length,
          );
          if (!mayApply()) return _FileImport.ownerChanged;
          if (piece == null || !manifest.verifyPiece(index, piece)) {
            throw StateError('verified archive staging unavailable');
          }
          final start = index * manifest.pieceSize;
          final previous = await _storage.readFileRange(id, start, length);
          if (!mayApply()) return _FileImport.ownerChanged;
          if (previous != null && _sameBytes(previous, piece)) continue;
          await _storage.storeVerifiedFilePiece(manifest, index, piece);
          changed = true;
          if (!mayApply()) return _FileImport.ownerChanged;
        }
        final size = await _storage.fileSize(id);
        if (!mayApply()) return _FileImport.ownerChanged;
        final complete = await _storage.hasFile(id);
        if (!mayApply()) return _FileImport.ownerChanged;
        if (size != manifest.size || !complete) {
          throw StateError('large archived file is incomplete after saving');
        }
        return changed ? _FileImport.restored : _FileImport.alreadyHere;
      });
    } finally {
      wipeSecretBytes(key);
      try {
        final refusal = await lease.release();
        if (refusal != null) {
          devLog(() => 'xVeil[archive]: encrypted staging cleanup refused');
        }
      } catch (e, stack) {
        errorJournal.record(
          kind: 'archive-staging-cleanup',
          error: e,
          stack: stack,
          atMs: DateTime.now().millisecondsSinceEpoch,
        );
      }
    }
  }
}
