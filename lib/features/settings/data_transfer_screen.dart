// Settings → Transfer data: write everything to a file, or read a file back.
//
// Three things this screen is careful about, because each of them is a way a
// person loses something without being told:
//
//  * SIZE. The question "should the files come too" is unanswerable without
//    the two numbers, so both are on screen before it is asked — and they are
//    counted from the space, not guessed.
//  * WHAT AN OPEN ARCHIVE IS. With the identity inside, the file is the
//    identity: whoever holds it is this person. That sentence is on the button
//    that writes it, not in a manual.
//  * WHOSE ARCHIVE IT IS. An import states the identity, the date and the
//    counts before it touches anything, and refuses an archive from another
//    identity outright.

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../common/safe_page_padding.dart';
import '../../core/log.dart';
import '../../core/ids.dart';
import '../../data/node/device_delegation_health.dart';
import '../../data/node/identity_config_fields.dart';
import '../../data/node/sovereign_identity_material.dart' as material;
import '../../data/transport/bootstrap_invite.dart';
import '../../data/transport/fail_closed_transport.dart';
import '../../data/veil_stack.dart';
import '../../core/document_export.dart';
import '../../state/data_export_destination.dart';
import '../../data/storage/storage.dart';
import '../../domain/data_transfer.dart';
import '../../l10n/app_localizations.dart';
import '../../routing/back_affordance.dart';
import '../common/archive_error_text.dart';
import '../common/shown_cause.dart';
import '../common/document_export_review.dart';
import '../../state/data_export.dart';
import '../../state/device_delegation_health.dart';
import '../../state/data_import.dart';
import '../../state/cloud_capability_service.dart';
import '../../state/cloud_service.dart';
import '../../state/device_settings_sync.dart';
import '../../state/group_service_providers.dart';
import '../../state/device_sync_appliers.dart';
import '../../state/messaging.dart';
import '../../state/app_controller.dart'
    show IdentityLease, appControllerProvider;
import '../../state/identity_guard.dart';
import '../../state/providers.dart';

final exportDocumentPickerProvider = Provider<ExportDocumentPicker>(
  (ref) => openExportDocument,
);

class DataTransferScreen extends ConsumerStatefulWidget {
  const DataTransferScreen({super.key});

  @override
  ConsumerState<DataTransferScreen> createState() => _DataTransferScreenState();
}

class _DataTransferScreenState extends ConsumerState<DataTransferScreen> {
  DataExportPlan? _plan;
  bool _planLoading = true;
  String? _planError;
  int _planGeneration = 0;
  IdentityLease? _estimateLease;
  Storage? _estimateStorage;

  /// Which secret opens the credential this archive will carry — 'phrase',
  /// 'certificate', or null when this identity has no credential at all.
  ///
  /// Asked rather than assumed. An identity restored from a certificate holds
  /// an XVRC, and an XVRC is opened by its CODE: telling such a person to keep
  /// their 24 words ready is telling them to keep the wrong thing.
  String? _credentialKind;
  bool _includeFiles = true;
  bool _includeIdentity = false;
  String? _busy;
  String? _result;
  String? _error;
  DataExportCancellation? _exportCancellation;
  IdentityLease? _exportLease;
  DataTransferReader? _importPreview;
  bool _exporting = false;
  bool _importing = false;

  bool get _transferInProgress => _busy != null || _importing;

  void _announce(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  void _cancelExport() {
    unawaited(
      _exportCancellation?.cancel().catchError((Object error) {
        devLog(() => 'transfer: export cleanup failed (${error.runtimeType})');
      }),
    );
  }

  @override
  void dispose() {
    unawaited(_importPreview?.close(ignoreFailure: true));
    _cancelExport();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    ref.listenManual(appControllerProvider, (_, _) {
      final lease = _exportLease;
      if (lease != null && !ref.holdsIdentity(lease)) _cancelExport();
      final estimate = _estimateLease;
      if (estimate != null && !ref.holdsIdentity(estimate)) {
        _retireEstimate();
      }
    });
    ref.listenManual(storageProvider, (previous, next) {
      if (previous != null && !identical(previous, next)) _cancelExport();
      if (_estimateStorage != null && !identical(_estimateStorage, next)) {
        _retireEstimate();
      }
    });
    unawaited(_loadPlan());
    unawaited(_loadCredentialKind());
  }

  Storage get _storage => ref.read(storageProvider);

  /// The identity this operation belongs to, and everything it needs, taken
  /// ONCE before the first await.
  ///
  /// The screen used to re-read `storageProvider`, the self id and the
  /// appliers after the password dialog and the file picker — both of which a
  /// person can leave open while they switch identity. The header check then
  /// proved something about the identity that STARTED the transfer while the
  /// records went to whichever one was active when each was applied
  /// (report27 X02). `mounted` does not answer this: the widget is still
  /// mounted, which is why the continuation runs at all.
  Future<
    ({IdentityLease lease, Storage storage, String selfHex, String deviceHex})
  >
  _operationOwner() async {
    final lease = ref.leaseIdentity();
    final storage = ref.read(storageProvider);
    final identityHex = ref.read(appControllerProvider).identity?.nodeId.hex;
    if (ref.read(veilTransportProvider) is FailClosedTransport) {
      // An offline placeholder is not an identity. Recover the actual local
      // addresses without asking a node to authorize a network session.
      final config = await storage.loadNodeConfig();
      final fields = config == null ? null : identityConfigFields(config);
      if (fields == null) throw const IdentityMaterialUnavailable();
      final device = BootstrapInvite(
        publicKey: fields.publicKey,
        nonce: fields.nonce,
        algo: fields.algo,
      ).nodeId.hex;
      final sovereign = await RealVeilStack.sovereignReceiveAddress(storage);
      return (
        lease: lease,
        storage: storage,
        selfHex: sovereign == null ? device : NodeId(sovereign).hex,
        deviceHex: device,
      );
    }
    final messaging = ref.read(messagingServiceProvider);
    final deviceHex = await messaging.savedSelfHex();
    return (
      lease: lease,
      storage: storage,
      selfHex: identityHex ?? deviceHex,
      deviceHex: deviceHex,
    );
  }

  /// Whether the identity the operation belongs to is still the active one.
  /// Shows the refusal itself, so every caller reads the same way.
  bool _stillOurs(IdentityLease lease, AppL10n l) {
    if (!mounted) return false;
    if (ref.holdsIdentity(lease)) return true;
    setState(() => _error = l.transferIdentitySwitched);
    _announce(l.transferIdentitySwitched);
    return false;
  }

  Future<void> _loadCredentialKind() async {
    final lease = ref.leaseIdentity();
    final storage = _storage;
    try {
      final local = await material.readSovereignCredential(storage);
      if (!mounted ||
          !ref.holdsIdentity(lease) ||
          !identical(ref.read(storageProvider), storage)) {
        return;
      }
      if (local.corrupt) return;
      final kind = local.bundle == null
          ? await ref.read(groupServiceProvider)?.sovereignCredentialKind()
          : material.sovereignCredentialKindOf(local.bundle);
      if (mounted &&
          ref.holdsIdentity(lease) &&
          identical(ref.read(storageProvider), storage)) {
        setState(() => _credentialKind = kind);
      }
    } catch (_) {
      // Unknown stays unknown: a wrong instruction here is worse than none.
    }
  }

  /// The layers whose rows the archive carries: the cloud index, and the share
  /// registry.
  ///
  /// Read inside the operation, like the appliers and the group service beside
  /// them: both belong to the identity this transfer was asked for, and
  /// `stillOurs` is what stops a switch halfway through (report27 X02).
  List<ArchiveCloud> _cloudLayers() => [
    ?ref.read(cloudServiceProvider),
    ?ref.read(cloudCapabilityServiceProvider),
  ];

  void _retireEstimate() {
    final generation = ++_planGeneration;
    _estimateLease = null;
    _estimateStorage = null;
    // A provider change can arrive during a build. Retire its evidence
    // immediately, then update the view outside that build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || generation != _planGeneration) return;
      setState(() {
        _plan = null;
        _planError = null;
        _planLoading = false;
        _credentialKind = null;
      });
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _loadPlan() async {
    final generation = ++_planGeneration;
    final lease = ref.leaseIdentity();
    final storage = _storage;
    _estimateLease = lease;
    _estimateStorage = storage;
    bool current() =>
        mounted &&
        generation == _planGeneration &&
        ref.holdsIdentity(lease) &&
        identical(ref.read(storageProvider), storage);
    void check() {
      if (!current()) throw const DataExportCancelled();
    }

    try {
      final plan = await (() async {
        final owner = await _operationOwner();
        check();
        return _exporterFor(owner, preview: true).plan(checkCurrent: check);
      })().timeout(const Duration(seconds: 30));
      if (current()) {
        setState(() {
          _plan = plan;
          _planLoading = false;
          _planError = null;
        });
      }
    } catch (e) {
      if (current()) {
        // A timed-out estimate may have an actual read pending. Fence its
        // continuation without pretending that the storage call stopped.
        _planGeneration++;
        setState(() {
          _planLoading = false;
          _planError = shownCause(e, kind: 'transfer');
        });
      }
    }
  }

  T? _readOptionalExportSource<T>(T? Function() read, void Function() failed) {
    try {
      return read();
    } catch (_) {
      failed();
      return null;
    }
  }

  /// Preview and export must consult the same admitted profile's sources.
  /// A preview has a shorter optional-source deadline and is never a gate
  /// for an actual attempt to export the user's data.
  DataExporter _exporterFor(
    ({IdentityLease lease, Storage storage, String selfHex, String deviceHex})
    owner, {
    bool preview = false,
  }) {
    var unavailable = false;
    final groups = _readOptionalExportSource(
      () => ref.read(groupServiceProvider),
      () => unavailable = true,
    );
    final realProfile =
        ref.read(deniableBootProvider) != null ||
        ref.read(veilTransportProvider) is FailClosedTransport;
    final cloudService = _readOptionalExportSource(
      () => ref.read(cloudServiceProvider),
      () {
        if (!realProfile) unavailable = true;
      },
    );
    final capabilityService = _readOptionalExportSource(
      () => ref.read(cloudCapabilityServiceProvider),
      () {
        if (!realProfile) unavailable = true;
      },
    );
    final cloud = <ArchiveCloudReader>[
      if (cloudService != null)
        cloudService
      else if (realProfile)
        LocalArchiveCloudReader(
          () => CloudService.readLocalArchiveEvents(owner.storage),
        ),
      if (capabilityService != null)
        capabilityService
      else if (realProfile)
        LocalArchiveCloudReader(
          () => CloudCapabilityService.readLocalArchiveEvents(owner.storage),
        ),
    ];
    if (realProfile && groups == null) unavailable = true;
    final health = ref.read(deviceDelegationHealthProvider).state;
    final offlineRecovery =
        ref.read(veilTransportProvider) is FailClosedTransport ||
        health == DeviceDelegationState.expired ||
        health == DeviceDelegationState.notYetValid ||
        health == DeviceDelegationState.timeUnavailable ||
        health == DeviceDelegationState.unavailable;
    return DataExporter(
      storage: owner.storage,
      nodeIdHex: owner.selfHex,
      localDeviceNodeIdHex: owner.deviceHex,
      syncedSettingKeys: ref
          .read(deviceSettingsSyncHubProvider)
          .syncedKeys
          .toSet(),
      groups: groups,
      cloud: cloud,
      optionalSectionsUnavailable: unavailable,
      optionalReadTimeout: preview
          ? const Duration(seconds: 5)
          : offlineRecovery
          ? const Duration(seconds: 15)
          : null,
    );
  }

  void _retryPlan() {
    if (_planLoading || _transferInProgress) return;
    setState(() {
      _plan = null;
      _planLoading = true;
      _planError = null;
    });
    unawaited(_loadPlan());
    unawaited(_loadCredentialKind());
  }

  Future<void> _export({required bool sealed}) async {
    if (_transferInProgress) return;
    final l = AppL10n.of(context);
    setState(() {
      if (_planLoading) {
        _planGeneration++;
        _planLoading = false;
      }
      _exporting = true;
      _busy = l.transferWorking;
      _result = null;
      _error = null;
    });
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    IdentityLease? lease;
    final cancellation = DataExportCancellation();
    _exportCancellation = cancellation;
    _exportLease = ref.leaseIdentity();
    try {
      final owner = await _operationOwner();
      lease = owner.lease;
      if (!mounted || !_stillOurs(owner.lease, l)) return;
      // Capture every source before a password dialog or native picker can
      // outlive this identity. The sink checks the lease around awaited I/O.
      final exporter = _exporterFor(owner);
      final pick = ref.read(exportDocumentPickerProvider);
      final includeIdentity = _includeIdentity, includeFiles = _includeFiles;
      String? password;
      if (sealed) {
        password = await _askPassword(title: l.transferExportPasswordTitle);
        if (password == null || password.isEmpty) return;
      }
      if (!mounted || !_stillOurs(owner.lease, l)) return;
      final report = await exportDataArchive(
        exporter: exporter,
        name:
            'xveil-${DateTime.now().toIso8601String().split('T').first}.xveilbk',
        pick: identical(pick, openExportDocument)
            ? (name) => openReviewedExportDocument(
                context,
                name,
                stillCurrent: () => mounted && ref.holdsIdentity(owner.lease),
              )
            : pick,
        stillOurs: () => mounted && ref.holdsIdentity(owner.lease),
        includeIdentity: includeIdentity,
        includeFiles: includeFiles,
        password: password,
        cancellation: cancellation,
        onProgress: (done, total) {
          if (mounted) setState(() => _busy = l.transferProgress(done, total));
        },
      );
      if (!mounted || !_stillOurs(owner.lease, l) || report == null) return;
      final written = l.transferExportDone(
        report.records,
        report.files,
        _mb(report.bytes),
      );
      final skipped = report.skippedFiles.length;
      setState(() {
        _result = [
          written,
          if (skipped != 0) l.transferExportFilesSkipped(skipped),
          if (report.unavailableSections) l.transferExportSectionsSkipped,
        ].join('\n');
      });
      _announce(_result!);
    } catch (e) {
      // Platform document errors may contain account-bearing provider URIs.
      devLog(() => 'transfer: export failed (${e.runtimeType})');
      if (!mounted) return;
      if (lease != null && !_stillOurs(lease, l)) return;
      final cause = shownCause(e, kind: 'transfer');
      setState(
        () => _error = e is DataExportCancelled
            ? l.transferIdentitySwitched
            : e is DocumentExportException
            ? documentExportFailureText(l, e, l.transferExportFailed)
            : cause,
      );
      if (!await showDocumentExportAccessFailure(context, e) && mounted) {
        _announce(_error!);
      }
    } finally {
      _exportCancellation = null;
      _exportLease = null;
      if (mounted) {
        setState(() {
          _busy = null;
          _exporting = false;
        });
      }
    }
  }

  Future<void> _import() async {
    if (_transferInProgress) return;
    final l = AppL10n.of(context);
    setState(() {
      _importing = true;
      _result = null;
      _error = null;
    });
    IdentityLease? lease;
    String? archivePath;
    DataTransferReader? reader;
    try {
      final owner = await _operationOwner();
      lease = owner.lease;
      if (!_stillOurs(owner.lease, l)) return;

      final FilePickerResult? picked;
      try {
        picked = await FilePicker.pickFiles(withReadStream: false);
      } catch (error) {
        if (!_stillOurs(owner.lease, l)) return;
        final reason = shownCause(error, kind: 'transfer-picker');
        setState(() => _error = '${l.transferArchivePickFailed}\n$reason');
        return;
      }
      if (!_stillOurs(owner.lease, l) || picked == null) return;
      final path = picked.files.singleOrNull?.path;
      if (path == null || path.isEmpty) {
        setState(() => _error = l.transferArchivePickFailed);
        return;
      }
      archivePath = path;

      // Keep reading from the handle that provided the preview. The path can
      // point to another file by the time the person confirms the import.
      final source = reader = await DataTransferReader.open(
        File(path).openRead(),
      );
      if (!_stillOurs(owner.lease, l)) return;
      _importPreview = source;
      final header = source.header;
      String? password;
      if (header.isSealed) {
        password = await _askPassword(title: l.transferImportPasswordTitle);
        if (password == null ||
            password.isEmpty ||
            !_stillOurs(owner.lease, l)) {
          return;
        }
      }
      if (!mounted) return;
      final go = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(l.transferImportConfirmTitle),
          content: Text(
            l.transferImportConfirmBody(
              header.nodeIdHex.substring(0, 8),
              DateTime.fromMillisecondsSinceEpoch(
                header.createdMs,
              ).toLocal().toString().split('.').first,
              header.counts['messages'] ?? 0,
              header.counts['files'] ?? 0,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l.actionCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(l.transferImportAction),
            ),
          ],
        ),
      );
      if (go != true || !_stillOurs(owner.lease, l)) return;

      _importPreview = null;
      setState(() => _busy = l.transferWorking);
      final report =
          await DataImporter(
            storage: owner.storage,
            appliers: ref.read(deviceSyncAppliersProvider),
            selfNodeIdHex: owner.selfHex,
            localDeviceNodeIdHex: owner.deviceHex,
            groups: ref.read(groupServiceProvider),
            cloud: _cloudLayers(),
          ).runReader(
            source,
            password: password,
            stillOurs: () => mounted && ref.holdsIdentity(owner.lease),
            onProgress: (records) {
              if (!mounted) return;
              setState(() => _busy = l.transferProgress(records, 0));
            },
          );
      if (!mounted) return;
      setState(() {
        if (report.stoppedForIdentityChange ||
            !ref.holdsIdentity(owner.lease)) {
          _error = _interruptedImportText(
            l,
            l.transferIdentitySwitched,
            report,
          );
          return;
        }
        // A write that THREW is not a merge that finished. The gate survives
        // one deliberately — it must not poison the slot behind it — and the
        // count used to stop there, so this line said "merged" with part of
        // the archive not on disk (report27 X06).
        _result = report.failedApplies > 0
            ? l.transferImportPartial(
                report.syncEvents,
                report.filesAdded,
                report.settingsFilled,
                report.failedApplies,
              )
            : l.transferImportDone(
                report.syncEvents,
                report.filesAdded,
                report.settingsFilled,
              );
      });
    } on ImportInterrupted catch (e) {
      // The import applies records as it reads them. Show the reported progress
      // together with the reason it stopped.
      if (!mounted) return;
      final why =
          e.partial.stoppedForIdentityChange ||
              (lease != null && !ref.holdsIdentity(lease))
          ? l.transferIdentitySwitched
          : _importErrorText(l, e.cause, archivePath);
      setState(() => _error = _interruptedImportText(l, why, e.partial));
    } catch (e) {
      if (!mounted || (lease != null && !_stillOurs(lease, l))) return;
      devLog(() => 'transfer: import failed (${e.runtimeType})');
      setState(() => _error = _importErrorText(l, e, archivePath));
    } finally {
      _importPreview = null;
      await reader?.close(ignoreFailure: true);
      if (mounted) {
        setState(() {
          _busy = null;
          _importing = false;
        });
      }
    }
  }

  String _importErrorText(AppL10n l, Object error, String? path) =>
      switch (error) {
        TransferReadFailure(:final error) => archiveReadFailureText(
          l,
          error,
          path: path,
        ),
        TransferException(:final failure) => archiveFailureText(l, failure),
        ImportRefused(:final reason) => _importRefusalText(l, reason),
        _ => shownCause(error, kind: 'transfer'),
      };

  String _interruptedImportText(
    AppL10n l,
    String reason,
    DataImportReport report,
  ) {
    final summary = l.transferImportInterrupted(
      reason,
      report.syncEvents,
      report.filesAdded,
      report.settingsFilled,
    );
    return report.profileFilled
        ? '$summary\n${l.transferImportProfileSaved}'
        : summary;
  }

  String _importRefusalText(AppL10n l, ImportRefusal reason) =>
      switch (reason) {
        ImportRefusal.otherIdentity => l.transferRefusedOtherIdentity,
        ImportRefusal.identityWouldBeReplaced => l.transferRefusedHasIdentity,
        ImportRefusal.noAppliers => l.transferRefusedNotReady,
      };

  Future<String?> _askPassword({required String title}) => showDialog<String>(
    context: context,
    builder: (context) => _PasswordDialog(title: title),
  );

  static String _mb(int bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final theme = Theme.of(context);
    final plan = _plan;

    return Scaffold(
      appBar: AppBar(
        leading: const RootedBackButton(),
        title: Text(l.transferTitle),
      ),
      body: ListView(
        padding: safePagePadding(context, const EdgeInsets.all(16)),
        children: [
          Text(l.transferIntro, style: theme.textTheme.bodyMedium),
          const SizedBox(height: 24),

          Text(l.transferExportTitle, style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          if (_planLoading) const LinearProgressIndicator(),
          if (plan != null) ...[
            Text(
              l.transferContents(
                plan.contacts,
                plan.messages,
                plan.callLogEntries,
              ),
              style: theme.textTheme.bodySmall,
            ),
            // What the older build did NOT carry, said in the same breath as
            // what it did: the screen offered "everything this identity has"
            // and listed three things, so a person had no way to know that
            // groups and the cloud tree were not among them (report27 X08).
            Text(
              l.transferContentsGroups(plan.groups, plan.cloudRows),
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            Text(
              l.transferContentsGroupsNote,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (plan.unavailableSections) ...[
              Text(
                l.transferEstimateIncomplete,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
              TextButton.icon(
                onPressed: _transferInProgress ? null : _retryPlan,
                icon: const Icon(Icons.refresh),
                label: Text(l.transferRetryEstimate),
              ),
            ],
          ] else if (!_planLoading) ...[
            if (_planError != null)
              Text(
                _planError!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            TextButton.icon(
              onPressed: _transferInProgress ? null : _retryPlan,
              icon: const Icon(Icons.refresh),
              label: Text(l.transferRetryEstimate),
            ),
          ],
          const SizedBox(height: 8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _includeFiles,
            onChanged: _transferInProgress
                ? null
                : (v) => setState(() => _includeFiles = v),
            title: Text(l.transferIncludeFiles),
            // The two sizes, side by side: this is the question being asked.
            subtitle: Text(
              plan == null
                  ? l.transferEstimateUnknown
                  : l.transferSizes(
                      _mb(plan.estimatedBytesWithoutFiles),
                      _mb(plan.estimatedBytesWithFiles),
                      plan.files,
                    ),
            ),
          ),
          if (plan != null && plan.oversizeFiles > 0)
            Text(
              l.transferOversizeFiles(plan.oversizeFiles),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _includeIdentity,
            onChanged: _transferInProgress
                ? null
                : (v) => setState(() => _includeIdentity = v),
            title: Text(l.transferIncludeIdentity),
            subtitle: Text(l.transferIncludeIdentityHint),
          ),
          // WHICH SECRET THE FUTURE RESTORE WILL ASK FOR, said while the
          // person can still go and find it.
          //
          // The archive carries the identity key LOCKED, and the key to that
          // lock is not in the file and is not the archive password. Someone
          // who exports with the identity and never kept their code has a
          // backup that restores their conversations and somebody else's
          // address — and learns it on the day they need it. Reported from
          // the field: "при экспорте даже не пишет, что нужно код
          // восстановления сохранить".
          if (_includeIdentity && _credentialKind != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                _credentialKind == 'certificate-file'
                    ? l.recoveryArchiveFileOnly
                    : _credentialKind == 'certificate-password'
                    ? l.recoveryPasswordSaved
                    : _credentialKind == 'certificate'
                    ? l.transferIdentityNeedsCode
                    : l.transferIdentityNeedsPhrase,
                // BOLD AND IN THE ERROR COLOUR, asked for in as many words:
                // "а вообще не видна". It was `bodySmall` in the primary
                // colour, which on this screen is the same teal as every
                // ordinary label — so the one sentence that decides whether
                // a backup is worth anything read as a caption. This is not
                // a caption: someone who exports without their code has a
                // file that restores somebody else's address.
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          if (_includeIdentity)
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: theme.colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(
                l.transferIdentityWarning,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onErrorContainer,
                ),
              ),
            ),
          const SizedBox(height: 12),
          if (_exporting && _busy != null) ...[
            const LinearProgressIndicator(),
            const SizedBox(height: 8),
            Text(_busy!),
            const SizedBox(height: 8),
          ],
          Wrap(
            spacing: 12,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _transferInProgress
                    ? null
                    : () => _export(sealed: false),
                icon: const Icon(Icons.lock_open_outlined),
                label: Text(l.transferExportOpen),
              ),
              FilledButton.icon(
                onPressed: _transferInProgress
                    ? null
                    : () => _export(sealed: true),
                icon: const Icon(Icons.lock_outline),
                label: Text(l.transferExportSealed),
              ),
            ],
          ),

          const Divider(height: 40),
          Text(l.transferImportTitle, style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          Text(l.transferImportBody, style: theme.textTheme.bodySmall),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _transferInProgress ? null : _import,
            icon: const Icon(Icons.file_open_outlined),
            label: Text(l.transferImportPick),
          ),

          if (_busy != null && !_exporting) ...[
            const SizedBox(height: 24),
            const LinearProgressIndicator(),
            const SizedBox(height: 8),
            Text(_busy!, style: theme.textTheme.bodySmall),
          ],
          if (_result != null) ...[
            const SizedBox(height: 24),
            Text(
              _result!,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.primary,
              ),
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 24),
            Text(
              _error!,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The password prompt, owning its own controller.
///
/// A `TextEditingController` created by the caller and disposed when
/// `showDialog` resolves is disposed too early: the route keeps its subtree
/// mounted through the exit transition, and the field it left behind reads a
/// dead controller. The widget that renders it is the one that can dispose it
/// at the right moment.
class _PasswordDialog extends StatefulWidget {
  const _PasswordDialog({required this.title});

  final String title;

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        obscureText: true,
        autofocus: true,
        decoration: InputDecoration(labelText: l.transferPasswordLabel),
        onSubmitted: (v) => Navigator.of(context).pop(v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: Text(l.actionContinue),
        ),
      ],
    );
  }
}
