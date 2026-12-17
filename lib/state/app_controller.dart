import '../core/storage_acl_vault.dart'
    show rememberStorageAclReplacement, restoreRememberedStorageAcl;
import '../data/storage/profile_preferences_file.dart'
    show FileReplacementAccess;
import '../data/storage/storage_acl_approval.dart' show StorageAclReplacement;
import '../data/storage/managed_fs_contract.dart';

import 'startup_unlock.dart';
import 'trusted_device_renewal.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import '../core/error_journal.dart';
import '../core/boot_session_clock.dart';
import '../core/ids.dart';
import '../core/diagnostic_journal.dart';
import '../core/secret_wipe.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hidden_volume/hidden_volume.dart' as hv;
import 'package:uuid/uuid.dart';

import '../data/node/sovereign_identity_material.dart'
    show
        isRecoveryCertificate,
        kRecoveryCertificateSavedSetting,
        kSovereignBundleSetting,
        SovereignRestoreRefused,
        readSovereignCredential;
import '../data/native_libs.dart';

import '../data/node/bundled_seeds.dart'
    show IdentitySeedPlan, kBundledSeedsSettingKey;
import '../data/node/bundled_seeds_prefs.dart' show planIdentitySeeds;
import '../data/node/embedded_node.dart';
import '../data/node/device_delegation_health.dart';
import '../data/node/node_controller.dart';
import '../data/node/proxy_routing.dart';
import '../data/storage/kv_log_store.dart' show SlotUtilization;
import '../data/storage/container_rewrite_files.dart';
import '../data/storage/on_disk_blob_store.dart';
import '../data/storage/prefs_rollback_anchor.dart';
import '../data/storage/storage.dart';
import '../data/storage/managed_profile_wipe.dart';
import '../data/storage/profile_preferences.dart';
import '../data/storage/profile_storage_router_owner.dart';
import '../data/storage/compaction_roster_remap.dart';
import '../data/storage/async_kv_log_store.dart'
    show
        ManagedLegacyCompactionResult,
        ManagedLegacyCompactionFailure,
        ManagedWorkerFailure,
        ManagedWorkerFailureKind;
import '../core/local_authentication.dart';
import 'locale_controller.dart';
import 'theme_controller.dart';
import '../data/storage/roster_identity_erase.dart';
import '../data/veil_stack.dart';
import '../data/vpn/vpn_backend.dart' show VpnBackendPhase;
import '../data/whisper_model_store.dart' show WhisperModelStore;
import '../domain/storage_compaction_policy.dart';
import '../domain/compaction_profile_authorization.dart';
import '../data/storage/managed_identity_catalog.dart';
import '../domain/identity.dart';
import '../domain/p2p_policy.dart';
import '../domain/p2p_policy.dart' as p2p;
import '../domain/roster.dart';
import '../domain/storage_locator.dart';
import '../domain/storage_protection.dart';
import '../domain/storage_usage.dart';
import '../domain/storage_setup.dart';
import '../domain/storage_initialization.dart';
import '../domain/identity_setup_intent.dart';
import '../data/storage/owned_storage_reclamation.dart';
import '../data/storage/identity_setup_journal.dart';
import '../data/storage/master_setup_journal.dart';
import '../data/storage/managed_identity_storage.dart';
import '../data/storage/profile_storage_router.dart';
import '../domain/master_setup_intent.dart';
import '../domain/pending_identity_erase.dart';
import '../domain/identity_erase_review.dart';
import 'background_node_controller.dart';
import 'keep_all_online_controller.dart';
import 'proxy_routing_controller.dart';
import 'identity_scoped_prefs.dart';
import 'notifications.dart';
import 'vnote_play_controller.dart';
import 'vnote_record_controller.dart';
import 'voice_play_controller.dart';
import 'owned_playback.dart';
import 'voice_record_controller.dart';
import '../core/capture_resource_lifetime.dart';
import 'call_slot.dart';
import 'providers.dart';
import 'multi_identity_session.dart';
import 'storage_router_providers.dart';
import 'screen_lock_controller.dart';
import 'storage_preferences.dart';
import 'vpn_controller.dart';
import 'translation_model_controller.dart';
import 'whisper_model_controller.dart';
import 'profile_model_work.dart';
import 'package:xveil/core/log.dart';

typedef IdentityCertificateInput = ({Uint8List bytes, String secret, bool fromFile});

/// Top-level lifecycle of the app, used by the router to gate screens.
enum AppPhase {
  /// Reading prefs / deciding where to send the user.
  bootstrapping,

  /// No identity set up yet — run the first-launch wizard.
  onboarding,

  /// An identity exists; the space is locked and needs a password.
  locked,

  /// The unlocked space is a MASTER managing several identities — let the user
  /// pick which one to act as (master mode). Single-identity spaces skip this.
  pickingIdentity,

  /// Space unlocked; the in-process node is being provisioned/booted (mining the
  /// identity on first run can take a few seconds) — show a "setting up" screen.
  preparingNode,

  /// The space opened, but the identity record inside it is DAMAGED (audit
  /// XV-13). Not the same as a space with no identity: something is stored and
  /// it will not parse. Dead end on purpose — the only ways out are locking or
  /// the destructive actions on the lock screen, and nothing on the path here
  /// writes to the space, so whatever is left of the record stays intact for a
  /// later recovery tool.
  identityDamaged,

  /// Authenticated master, unfinished deletion. No child may boot or accept
  /// ordinary writes here. Retry uses cached authority; lock destroys it.
  identityEraseRecovery,

  /// Authenticated incomplete setup. Ordinary views and writes are forbidden.
  identitySetupRecovery,

  /// Explicit whole-profile deletion. Ordinary storage admission stays sealed
  /// across failures; only retry or a fresh lifetime after release may proceed.
  profileErasureRecovery,

  /// Space unlocked, node starting/connected — show the messenger.
  ready,
}

/// Why the [AppPhase.preparingNode] screen is showing — drives its message so a
/// long wait reads honestly (opening the encrypted container vs the one-time
/// identity proof-of-work vs a generic node boot) instead of always "preparing".
enum PreparingReason { node, unlocking, firstRunMining }

enum UnlockFailure { wrongPassword, storageBusy, storageUnavailable }

enum IdentitySelectionFailure { unreadableProfile, damagedProfile }

UnlockFailure _storageUnlockFailure(Object error) => switch (error) {
  hv.HvException(kind: 'Busy') ||
  ManagedWorkerFailure(
    kind: ManagedWorkerFailureKind.busy,
  ) => UnlockFailure.storageBusy,
  _ => UnlockFailure.storageUnavailable,
};

ManagedFsFailure? appStorageFailure(Object error) => switch (error) {
  ManagedWorkerFailure(:final filesystemFailure) ||
  ManagedProfileWipeFailure(:final filesystemFailure) => filesystemFailure,
  ManagedFsFailure() => error,
  _ => null,
};

class AppState {
  const AppState(
    this.phase, {
    this.identity,
    this.unlockFailure,
    this.identitySelectionFailure,
    this.storageAccessFailure,
    this.identities = const [],
    this.activeIdentity,
    this.preparingReason = PreparingReason.node,
    this.erasureBusy = false,
    this.openSetupChoices = false,
  });

  final AppPhase phase;
  final bool openSetupChoices;
  final bool erasureBusy;
  final Identity? identity;
  final UnlockFailure? unlockFailure;
  final IdentitySelectionFailure? identitySelectionFailure;
  final ManagedFsFailure? storageAccessFailure;
  bool get unlockError => unlockFailure != null;

  /// Why the preparing screen is up (opening container / first-run mining /
  /// generic). Transient; reset to [PreparingReason.node] on the next state.
  final PreparingReason preparingReason;

  /// The labels of the identities the unlocked master manages — populated
  /// throughout a master session (the picker's options, and the switcher's).
  /// Empty in single-identity mode.
  final List<String> identities;

  /// In a master session, the label of the currently active identity; null in
  /// single-identity mode.
  final String? activeIdentity;

  /// True when the unlocked space is a master managing several identities.
  bool get isMaster => identities.isNotEmpty;

  /// Failure feedback belongs to the attempt that reported it.
  AppState copyWith({
    AppPhase? phase,
    Identity? identity,
    List<String>? identities,
    String? activeIdentity,
    IdentitySelectionFailure? identitySelectionFailure,
    PreparingReason? preparingReason,
    bool? erasureBusy,
  }) => AppState(
    phase ?? this.phase,
    identity: identity ?? this.identity,
    identities: identities ?? this.identities,
    activeIdentity: activeIdentity ?? this.activeIdentity,
    identitySelectionFailure: identitySelectionFailure,
    preparingReason: preparingReason ?? PreparingReason.node,
    erasureBusy: erasureBusy ?? this.erasureBusy,
  );
}

/// Whether this install has been through first-launch setup — a fact about ONE
/// profile, not the installation. It used to be global, so a brand-new profile
/// started at the lock screen with no container to unlock and could never be
/// opened at all. Separation now comes from the per-profile preference file
/// rather than from the key name (audit XV-16); see [identityScopedPrefKey].
/// The password typed during setup opened a container that is already in use.
///
/// Not an error in the ordinary sense — it is the app declining to overwrite an
/// identity. Typed rather than a StateError so the screen can say which door to
/// use instead of "setup failed".
class ContainerAlreadyHasAnIdentity implements Exception {
  const ContainerAlreadyHasAnIdentity();
  @override
  String toString() =>
      'ContainerAlreadyHasAnIdentity: this password opens a container that '
      'already holds an identity; open it instead of setting up over it';
}

String _onboardedKey() => identityScopedPrefKey('onboarded');
const _kStorageModeKey = 'storage_mode';

/// A claim on the identity that was active when an operation began.
///
/// A screen that captures a service and then awaits something the platform
/// owns — a file picker, a save dialog, a text editor sheet — resumes in a
/// world that may have moved on: in all-online mode the user can switch
/// identity while that dialog is up, every node stays running, and the old
/// service keeps working. The operation then writes into the store of an
/// identity the user has left, and the interface of the one they are looking
/// at reports success (report21 X21-H2/M1/M2).
///
/// Take one before the first await and check it after every await that hands
/// control away, and before any read, write, send or navigation:
///
/// ```dart
/// final lease = ref.read(appControllerProvider.notifier).leaseIdentity();
/// final picked = await pickAFile();            // the user may switch here
/// if (!ref.read(appControllerProvider.notifier).holdsIdentity(lease)) return;
/// ```
///
/// The label alone is not enough: a switch away and back (A → B → A) leaves
/// the label equal while every service behind it has been rebuilt. The epoch
/// is what separates those.
@immutable
class IdentityLease {
  const IdentityLease(this.label, this.epoch, this.lifecycle);

  /// The identity that was active, or null before any is.
  ///
  /// NOT an identifier of a space. With a single identity it is null before a
  /// lock and null again after unlocking a DIFFERENT space with a different
  /// password — same label, same epoch, another container entirely. That is
  /// why [lifecycle] is part of the claim (report24 CH-H1).
  final String? label;

  /// Which activation of it — see `AppController._identityEpoch`.
  final int epoch;

  /// Which session — see `AppController._lifecycle`.
  ///
  /// A lock bumps it at the top of the teardown, before the first await, so a
  /// lease taken before a lock cannot survive it. Without this a callback held
  /// across a native file picker — the picker is the window, no attacker
  /// needed — wrote the file into whichever space had been unlocked since.
  final int lifecycle;

  @override
  bool operator ==(Object other) =>
      other is IdentityLease &&
      other.label == label &&
      other.epoch == epoch &&
      other.lifecycle == lifecycle;

  @override
  int get hashCode => Object.hash(label, epoch, lifecycle);

  @override
  String toString() =>
      'IdentityLease($label, epoch $epoch, lifecycle $lifecycle)';
}

/// A compaction was asked to run while identities it can SEE would be dropped.
///
/// Thrown rather than silently keeping fewer spaces, because the alternative
/// is a deletion wearing the name of maintenance: `compact_known` keeps only
/// the spaces whose own passwords it is given, and a master's roster tells the
/// app exactly which ones are missing.
class CompactionWouldDropIdentities implements Exception {
  const CompactionWouldDropIdentities(this.labels);

  /// The identities the container holds that no supplied password opens.
  final List<String> labels;

  @override
  String toString() =>
      'compaction would drop identities with no password supplied: '
      '${labels.join(", ")}';
}

/// Preparing masters' child references failed; publication was refused and
/// the source is retained. Safe for anonymous diagnostics: no labels or keys.
class CompactionRosterRepairIncomplete implements Exception {
  const CompactionRosterRepairIncomplete();
  @override
  String toString() => 'CompactionRosterRepairIncomplete';
}

/// The rewrite completed, but the app could not restore the access session.
class CompactionReopenIncomplete implements Exception {
  const CompactionReopenIncomplete();
}

class _IdentityEditEnded implements Exception {}

/// Owns asynchronous container work until it is quiescent, even after lock.
/// Returned key buffers are registered before the cancellation check so a
/// late native response cannot abandon them intact in the heap.
class _IdentityEdit {
  _IdentityEdit(this.current);
  final bool Function() current;
  final keys = <Uint8List>[];
  final storages = <Storage>{};
  bool interrupted = false;
  // A native await may already have adopted a master or another child. UI
  // leases need an explicit witness that the facade belongs to the active view.
  bool viewReadable = false;
  bool cancellationCleaned = false;
  bool keepAllOnline = false;
  void check() {
    if (!current()) throw _IdentityEditEnded();
  }

  Storage own(Storage storage) {
    check();
    storages.add(storage);
    return storage;
  }

  Uint8List? copyKeys(Uint8List? source) {
    if (source == null) return null;
    final copy = Uint8List.fromList(source);
    keys.add(copy);
    return copy;
  }

  List<RosterEntry>? copyRoster(List<RosterEntry>? source) => source == null
      ? null
      : [
          for (final entry in source)
            entry.copyWith(spaceKeys: copyKeys(entry.spaceKeys)!),
        ];

  Future<T> step<T>(Future<T> Function() run) async {
    check();
    final result = await run();
    if (result is Uint8List) keys.add(result);
    if (result is List<RosterEntry>) {
      keys.addAll(result.map((e) => e.spaceKeys));
    }
    check();
    return result;
  }
}

class _SetupRecovery {
  _SetupRecovery(
    this.root,
    this.keys, {
    required this.canInitialize,
    this.canReplay = false,
    this.canReplayMaster = false,
    this.childProtection,
    this.appendingMaster = false,
  });
  final IdentityStorageLocator root;
  final Uint8List keys;
  bool canInitialize;
  final bool canReplay;
  final bool canReplayMaster;
  StorageProtection? childProtection;
  final bool appendingMaster;
  void destroy() => wipeSecretBytes(keys);
}

/// Local OS-boot evidence for the non-destructive compaction offer cadence.
final compactionOfferBootClockProvider = FutureProvider<BootSessionClock?>(
  (ref) => discoverBootSessionClock(),
);

class AppController extends Notifier<AppState> {
  /// Roster of the master unlocked this session — cached for the whole master
  /// session so identity switching needs no re-prompt. Holds child SpaceKeys;
  /// cleared on lock/start-over. Null in single-identity mode.
  List<RosterEntry>? _pendingRoster;

  /// The MASTER space's own SpaceKeys, cached at unlock so roster edits (e.g.
  /// toggling an identity's anonymity) can reopen the master by keys without
  /// re-prompting for the master password. Cleared on lock/start-over.
  Uint8List? _masterKeys;
  _SetupRecovery? _setupRecovery;
  StorageProtection? get setupRecoveryProtection => _setupRecovery == null
      ? null
      : switch (_setupRecovery!.root) {
          LegacyStorageLocator() => StorageProtection.hidden,
          ManagedStorageLocator(:final protection) => protection,
        };
  bool get canResumeIdentitySetup => _setupRecovery?.canInitialize ?? false;
  bool get canReplayIdentitySetup => _setupRecovery?.canReplay ?? false;
  bool get canReplayMasterSetup => _setupRecovery?.canReplayMaster ?? false;
  bool get setupRecoveryIsMasterAppend =>
      _setupRecovery?.appendingMaster ?? false;
  StorageProtection? get setupRecoveryChildProtection =>
      _setupRecovery?.childProtection;
  @visibleForTesting
  Uint8List? get debugSetupRecoveryKeys => _setupRecovery?.keys;
  void _forgetSetupRecovery() {
    _setupRecovery?.destroy();
    _setupRecovery = null;
  }

  bool beginIdentitySetupRecovery() {
    if (state.phase != AppPhase.identitySetupRecovery ||
        !canResumeIdentitySetup ||
        _unlockInFlight ||
        _onboardingInFlight != null ||
        _endingSessions != 0) {
      return false;
    }
    state = const AppState(AppPhase.onboarding);
    return true;
  }

  PendingIdentityErase? _eraseRecoveryIntent;
  bool _eraseRecoveryWasHosted = false;
  String? _eraseRecoveryReturnLabel;

  /// Label of the identity currently active in a master session (null in
  /// single-identity mode).
  ///
  /// Written through a setter so [_identityEpoch] cannot be forgotten: there
  /// are ten places that change this, and a lease outliving any one of them is
  /// the whole defect.
  String? get _activeLabel => _activeLabelValue;
  set _activeLabel(String? next) {
    if (next == _activeLabelValue) return;
    _cancelStorageUsageReads();
    _activeLabelValue = next;
    _identityEpoch++;
  }

  String? _activeLabelValue;

  /// One-active listen-port offset, alternated on every real-stack teardown:
  /// rebinding the port a just-stopped node held stalls the next boot for up
  /// to ~90s (its teardown lingers in the kernel) — the dominant cost of a
  /// slow identity switch in one-active mode (audit #3).
  int _oneActivePortOffset = 0;

  /// A SINGLE (non-master) identity's anonymity preference, persisted per-space
  /// under the `anonymous` setting and loaded at session entry. Defaults to
  /// FALSE: a plain identity routes directly (no onion overhead) unless the user
  /// turns anonymity on. In master mode the per-identity roster flag governs
  /// instead (see [_activeAnonymous]).
  bool _singleAnonymous = false;

  /// Storage key for [_singleAnonymous].
  static const _kAnonymousSetting = 'anonymous';

  /// A SINGLE (non-master) identity's lazy-mining preference, persisted per-space
  /// under the `lazy_mining` setting and loaded at session entry. Defaults to
  /// FALSE: lazy mining is a CPU-heavy background PoW grind that raises the
  /// identity's anti-sybil difficulty but is NOT needed to use the node and
  /// competes with the latency-critical runtime (it starved IPC → app hangs).
  /// Opt-in only. Like anonymity, it is fixed at node boot, so toggling reboots.
  bool _singleLazyMining = false;

  /// Storage key for [_singleLazyMining].
  static const _kLazyMiningSetting = 'lazy_mining';

  ScreenLockVerifier? _accessVerifier;

  void _rememberAccessPassword(String password) {
    final next = ScreenLockVerifier.forPassword(password);
    final previous = _accessVerifier;
    _accessVerifier = next;
    ref.read(screenLockProvider.notifier).rememberVerifier(next);
    previous?.destroy();
  }

  void _restoreAccessVerifier() {
    final verifier = _accessVerifier;
    if (verifier != null) {
      ref.read(screenLockProvider.notifier).rememberVerifier(verifier);
    }
  }

  void _forgetAccessVerifier() {
    final previous = _accessVerifier;
    _accessVerifier = null;
    previous?.destroy();
  }

  @override
  AppState build() {
    ref.onDispose(_forgetAccessVerifier);
    ref.onDispose(_forgetSetupRecovery);
    _bootstrap();
    return const AppState(AppPhase.bootstrapping);
  }

  // Only a fresh profile enters onboarding at bootstrap. Returning to setup
  // or switching identities in this session must not re-arm the offer.
  bool _firstModelOfferPending = false;

  bool takeFirstModelOffer() {
    if (!_firstModelOfferPending || state.phase != AppPhase.ready) return false;
    _firstModelOfferPending = false;
    return true;
  }

  Future<void> _bootstrap() async {
    final generation = _lifecycle;
    final prefs = await ref.read(prefsProvider.future);
    // Reading preferences is an async gap, and the controller can be disposed
    // inside it — a window closed during launch, an identity switch that
    // rebuilds the provider. Assigning state afterwards throws out of a future
    // nobody awaits, which surfaces as an unhandled error rather than as
    // anything a person could act on.
    if (!ref.mounted || _supersededSince(generation)) return;
    final onboarded =
        (prefs.getBool(_onboardedKey()) ?? false) ||
        (ref
                .read(profileStorageRouterProvider)
                ?.catalog
                .identities
                .isNotEmpty ??
            false);
    diagnosticJournal.record(
      DiagnosticEvent.startup,
      values: {DiagnosticMetric.enabled: onboarded ? 1 : 0},
    );
    _firstModelOfferPending = !onboarded;
    state = AppState(onboarded ? AppPhase.locked : AppPhase.onboarding);
  }

  void _publishStorageRoute() {
    ref.read(storageRouteRevisionProvider.notifier).state++;
    ref.invalidate(singleSpaceStorageProvider);
  }

  /// Publish the actual router state even if lock supersedes its caller just
  /// after a transition completed. Otherwise providers can retain the retired
  /// facade while the router already owns its successor.
  Future<void> _updateStorageRoute(Future<void> Function() transition) async {
    try {
      await transition();
    } finally {
      if (ref.mounted) _publishStorageRoute();
    }
  }

  Future<Storage> _storageForIdentityEdit(
    IdentityStorageLocator locator,
    _IdentityEdit edit, {
    bool freshFacade = false,
  }) async {
    edit.check();
    final router = ref.read(profileStorageRouterProvider);
    if (router == null) {
      if (locator is! LegacyStorageLocator) throw const InvalidStorageLocator();
      return edit.own(ref.read(storageProvider));
    }
    if (ref.read(sessionProvider) != null) {
      throw StateError(
        'hosted identities must settle before storage selection',
      );
    }
    edit.viewReadable = false;
    edit.own(router.storage);
    // A failed selection can retire its old facade before the locator changes.
    // Recovery must select a fresh owner at that same authenticated address.
    if (router.location != locator || freshFacade) {
      await _updateStorageRoute(() => router.select(locator, access: false));
    }
    // Register before the cancellation check: the transition is accepted work
    // even if its continuation has lost authority to open or publish a view.
    edit.storages.add(router.storage);
    edit.check();
    return router.storage;
  }

  Future<Storage> _masterStorageForEdit(_IdentityEdit edit) =>
      _storageForIdentityEdit(
        ref.read(profileStorageRouterProvider)?.access ??
            const LegacyStorageLocator(),
        edit,
      );

  Future<void> _eraseRosterTarget(
    Storage master,
    Uint8List masterKeys,
    RosterEntry target,
    void Function() check, {
    IdentityEraseReview? review,
  }) async {
    check();
    final router = ref.read(profileStorageRouterProvider);
    if (router == null) throw StateError('storage router unavailable');
    final locator = target.storageLocator;
    if (locator is ManagedStorageLocator) {
      final vault = quickUnlockVaultForLocator(ref, locator);
      await router.eraseManaged(
        locator,
        target.spaceKeys,
        review: review,
        beforeErase: () async {
          check();
          await vault.forget();
          check();
        },
      );
      check();
      return;
    }
    if (review != null) {
      throw StateError('managed review cannot erase a hidden space');
    }
    // Hidden spaces share one native container, so release the parent while
    // erasing its authenticated child. Reopen the SAME immutable parent port.
    await master.close();
    check();
    await router.eraseLegacy(target.spaceKeys, check: check);
    check();
    if (!await master.openWithKeys(masterKeys)) {
      throw StateError('master credential refused after child erase');
    }
    check();
  }

  Future<bool> selectStorageIdentity(IdentityStorageLocator locator) async {
    final router = ref.read(profileStorageRouterProvider);
    if (router == null ||
        _selectionBlocked ||
        _identityEditInFlight != null ||
        !(state.phase == AppPhase.locked ||
            state.phase == AppPhase.onboarding)) {
      return false;
    }
    _endLifecycle();
    final gen = _lifecycle;
    _unlockInFlight = true;
    try {
      await _drainRetiringSessions();
      await _updateStorageRoute(() => router.select(locator));
      if (!ref.mounted || _supersededSince(gen)) return false;
      ref.read(screenLockProvider.notifier).forgetSession();
      _forgetAccessVerifier();
      state = state.copyWith();
      return true;
    } catch (error, stack) {
      if (appStorageFailure(error) case final failure?
          when ref.mounted && !_supersededSince(gen)) {
        state = AppState(
          state.phase,
          unlockFailure: UnlockFailure.storageUnavailable,
          storageAccessFailure: failure,
        );
      }
      errorJournal.record(
        kind: 'storage-selection',
        error: error,
        stack: stack,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      return false;
    } finally {
      _unlockInFlight = false;
    }
  }

  /// Finish first-launch setup: persist the new identity into a freshly
  /// created space and start the session.
  /// Held ONLY between completeOnboarding and the first node boot, then
  /// dropped (P2): the master phrase the user just wrote down, from which the
  /// node identity is derived. Interrupted creation also keeps an authenticated
  /// copy inside that identity's setup journal until boot succeeds; it never
  /// enters preferences or the public catalog.
  String? _pendingIdentityPhrase;

  /// Read the pending phrase AND clear it, in one step.
  ///
  /// There is deliberately no way to read it without spending it. The bug this
  /// closes was a read whose matching clear sat after an `await` that could
  /// throw: on a failed node boot the phrase stayed in the controller, and the
  /// next unlock — of a different legacy or decoy identity with no node config
  /// of its own — consumed it and derived the SAME node identity, binding two
  /// storage spaces that must not know about each other to one identity on the
  /// wire. Separating read from clear is what made that possible, so they are
  /// not separable any more.
  @visibleForTesting
  String? takePendingIdentityPhrase() {
    final phrase = _pendingIdentityPhrase;
    _pendingIdentityPhrase = null;
    return phrase;
  }

  /// Whether the pending phrase is a RESTORE. Travels beside the phrase and is
  /// taken with it: the boot needs both together, and a flag that outlived its
  /// phrase would mint a device key for an identity nobody is restoring.
  bool _pendingRestoringIdentity = false;

  bool takePendingRestoringIdentity() {
    final restoring = _pendingRestoringIdentity;
    _pendingRestoringIdentity = false;
    return restoring;
  }

  /// Finish first-launch setup.
  ///
  /// Takes what the person actually chose, not a fabricated identity. It used
  /// to take an [Identity] whose node id the caller had just minted at RANDOM,
  /// which is where audit XV-06 starts: that id went into the space, the node
  /// then derived or mined its own, and nothing ever reconciled them. There is
  /// nothing to reconcile now — the node id is never authored here.
  Future<void> completeOnboarding({
    required String password,
    required StorageMode mode,
    StorageProtection? protection,
    String? displayName,
    // The REAL master phrase shown on the recovery step (null on the
    // loopback/test path where the native generator is unavailable).
    String? identityPhrase,
    // The phrase names an identity that ALREADY EXISTS. The first device of an
    // identity takes the phrase's own keypair as its node key; every later one
    // must mint its own, or two devices restored from one phrase are literally
    // one node — which is what made linking answer "self device".
    bool restoringIdentity = false,
    // The user picked "link to a device you already use": this device only has
    // to reach the network so an existing one can approve it, and the session
    // this opens should land on the device-link screen instead of chats.
    bool joinExisting = false,

    /// Optional device-local recovery access, explicitly chosen by the user.
    /// It is enrolled only after the restored identity is admitted.
    bool trustDevice = false,

    /// The ceremony already offered the recovery certificate, with the phrase
    /// on screen and nothing to retype. When it did, the end-of-onboarding
    /// push has nothing to add — asking a second time inside a minute is
    /// nagging, and the standing reminder on the devices screen is what keeps
    /// the matter open for someone who declined.
    bool recoveryCertificateOffered = false,

    /// ...and whether a copy actually reached a file. Read back after writing,
    /// so this means "a copy exists" rather than "a write returned".
    bool recoveryCertificateSaved = false,

    /// The sovereign credential the ceremony minted, to be stored as THIS
    /// install's.
    ///
    /// Not an optimisation. A phrase fixes only the ed25519 half of the hybrid
    /// master — `create_hybrid512` draws the Falcon half at random — so two
    /// credentials made from one phrase name two different identities
    /// (measured: 20fbea6e… and ba5974ee…). The certificate the ceremony just
    /// offered certifies THIS credential; letting `openLocalSovereign` mint
    /// its own later would rename the identity behind a file the person
    /// believes restores them, and nothing would say so until the day it was
    /// needed.
    Uint8List? sovereignCredential,

    /// The node identity a transfer archive carried, to be adopted as this
    /// install's.
    ///
    /// Written before the session for the same reason the credential is: the
    /// node provisions from what the container holds, so an identity that
    /// arrives after the boot is one the boot was decided without. The rest of
    /// that archive — the conversations, the files — cannot come with it: the
    /// appliers that merge them are registered by the group service, which
    /// needs a signer, which needs this identity.
    String? nodeConfigToml,
  }) async {
    if (_endingSessions != 0 ||
        _identityViewInFlight != null ||
        _identityEditInFlight != null ||
        _onboardingInFlight != null ||
        _unlockInFlight ||
        _wipeInFlight != null ||
        _compactionInFlight != null ||
        _compactionCollectionInFlight != null ||
        _compactionProbeInFlight != null) {
      throw StateError(
        'container maintenance or sign-in is already in progress',
      );
    }
    Storage storage = ref.read(storageProvider);
    final recovery = _setupRecovery;
    final recoveryKeys = recovery == null
        ? null
        : Uint8List.fromList(recovery.keys);
    if (recovery != null &&
        (!recovery.canInitialize ||
            state.phase != AppPhase.onboarding ||
            (ref.read(profileStorageRouterProvider)?.location ??
                    const LegacyStorageLocator()) !=
                recovery.root ||
            protection != null && protection != setupRecoveryProtection)) {
      if (recoveryKeys != null) wipeSecretBytes(recoveryKeys);
      throw StateError('setup recovery target changed');
    }
    // The ceremony owns its buffer and may retire it while storage awaits.
    // Snapshot before the first await; retire only our own copy below.
    final credential = sovereignCredential == null
        ? null
        : Uint8List.fromList(sovereignCredential);
    final gen = _lifecycle;
    void requireCurrent() {
      if (!ref.mounted || _supersededSince(gen)) {
        throw StateError('onboarding session ended');
      }
    }

    final finished = Completer<void>();
    _onboardingInFlight = finished.future;
    IdentitySetupIntent? intent;
    bool? opened;
    var onboardingStage = 0;
    try {
      diagnosticJournal.record(DiagnosticEvent.onboardingBegin);
      _pendingIdentityPhrase = identityPhrase;
      _pendingRestoringIdentity = restoringIdentity;
      // Set BEFORE the session opens: _enterSession flips the phase to ready, and
      // the router consumes the flag on that transition. Setting it afterwards
      // would race the redirect and drop the user on chats.
      ref.read(pendingDeviceLinkProvider.notifier).state = joinExisting;
      // Same timing, same reason: set before the session opens, because the
      // router consumes it on the flip to ready. A CREATED identity has a
      // credential nobody has saved yet; a restored or linked one does not need
      // the step — it either already has its certificate or is joining a device
      // group that holds one.
      ref.read(pendingRecoveryCertificateProvider.notifier).state =
          identityPhrase != null &&
          identityPhrase.isNotEmpty &&
          !restoringIdentity &&
          !joinExisting &&
          !recoveryCertificateOffered;
      // Show the "setting up" screen up front and let it paint a frame BEFORE the
      // CPU-heavy work begins — creating the container (Argon2id KDF) and
      // provisioning the node identity both block briefly, and without this the
      // onboarding window looks frozen on "Done". Only in deniable mode (the
      // loopback/test path is instant, so it would just flash).
      if (ref.read(deniableBootProvider) != null) {
        state = state.copyWith(
          phase: AppPhase.preparingNode,
          preparingReason: PreparingReason.firstRunMining,
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      requireCurrent();
      await _drainRetiringSessions();
      requireCurrent();
      if (recovery == null &&
          ref.read(deniableBootProvider)?.storePath != null) {
        // Rotate before an opener can add a space. Use the same random value
        // scheme for every setup attempt, regardless of what storage exists.
        final prefs = await ref.read(prefsProvider.future);
        requireCurrent();
        if (!await prefs.setString(
          _autoCompactSetupRevision,
          const Uuid().v4(),
        )) {
          throw StateError('could not retire old automatic compaction consent');
        }
        requireCurrent();
      }
      if (protection != null && recovery == null) {
        final router = ref.read(profileStorageRouterProvider);
        if (router == null) {
          throw StateError('managed storage routing unavailable');
        }
        await _updateStorageRoute(() => router.create(protection));
        requireCurrent();
        storage = ref.read(storageProvider);
      }
      // `open` ANSWERS whether it unlocked anything (audit X-15). The result was
      // dropped and the profile write ran anyway, against a storage that was not
      // open — so a failure here surfaced later, somewhere else, as a confusing
      // error against half-written onboarding state. Roll the phase back and say
      // what happened while the cause is still on the stack.
      opened = await storage.open(
        password: password,
        createIfMissing: recovery == null,
      );
      requireCurrent();
      diagnosticJournal.record(
        DiagnosticEvent.containerOpen,
        values: {DiagnosticMetric.success: opened ? 1 : 0},
      );
      if (!opened) {
        throw StateError(
          'storage.open refused the onboarding password; nothing was written',
        );
      }
      // Source-owned diagnostic stages: 1 existing-identity guard, 2 profile,
      // 3 onboarding marker, 4 storage-mode preference, 5 credential/settings,
      // 6 session boot. No profile name, password or exception message.
      onboardingStage = 1;
      // From here the container is OPEN, and every remaining step can fail. The
      // rollback used to cover only the step above — the one that had not opened
      // anything yet — so a profile write, a preference write or a node boot that
      // threw left the container OPEN, its exclusive flock held, the screen lock
      // primed with the password, and the phase parked on "setting up" with no
      // way forward and no way back (audit report8).
      // The container just answered to this password — the same one moment
      // [unlock] uses, and the only one onboarding gets. Without this the very
      // first session had nothing to check a typed password against, so the
      // screen lock could not engage at all until the app was restarted
      // (IF-01): `_lock` refuses to put up a prompt nobody can answer.
      // THIS CONTAINER IS ALREADY SOMEBODY'S.
      //
      // `open` was called with createIfMissing, so a password that matches a
      // container already here OPENS it instead of making one — and everything
      // below then writes a new identity over the old one. The profile is
      // overwritten, and then `storeFile` replaces the sovereign credential,
      // which is the identity itself: the phrase fixes only the Ed25519 half,
      // the Falcon half exists NOWHERE else, and a fresh one renames the
      // identity to an address none of that person's contacts hold. There is
      // no undo and nothing on screen would have said anything.
      //
      // Reachable by an ordinary mistake, and made likelier by the very
      // situation this release fixes: someone who pressed "start over" and
      // could not find their way back would reasonably try "create a new
      // identity" with the password they know. So this refuses and names the
      // door that does what they meant.
      final heldProfile = await storage.loadProfile();
      requireCurrent();
      final heldRoster = await storage.loadRoster();
      if (heldRoster != null) _releaseKeys(heldRoster.map((e) => e.spaceKeys));
      requireCurrent();
      final heldConfig = await storage.loadNodeConfig();
      requireCurrent();
      final credentialPresent = await () async {
        final held = await readSovereignCredential(storage);
        try {
          return held.corrupt || (held.bundle?.isNotEmpty ?? false);
        } finally {
          final bytes = held.bundle;
          if (bytes != null) wipeSecretBytes(bytes);
        }
      }();
      requireCurrent();
      final pendingMaster = await storage.getSetting(
        kPendingMasterSetupSetting,
      );
      requireCurrent();
      final erasing = await storage.getSetting(kPendingIdentityErase);
      requireCurrent();
      if (heldProfile != null ||
          heldRoster != null ||
          heldConfig != null ||
          credentialPresent ||
          (pendingMaster != null &&
              pendingMaster.isNotEmpty &&
              pendingMaster != '0') ||
          (erasing != null && erasing.isNotEmpty)) {
        throw const ContainerAlreadyHasAnIdentity();
      }
      if (recovery != null) {
        final actualKeys = await storage.exportSpaceKeys();
        try {
          requireCurrent();
          if (!listEquals(actualKeys, recoveryKeys)) {
            throw const ContainerAlreadyHasAnIdentity();
          }
        } finally {
          wipeSecretBytes(actualKeys);
        }
      }
      if (storage is StorageInitializationSource &&
          !await (storage as StorageInitializationSource)
              .initializationIsBlank()) {
        throw const ContainerAlreadyHasAnIdentity();
      }
      requireCurrent();
      final keys = await storage.exportSpaceKeys();
      try {
        requireCurrent();
        intent = IdentitySetupIntent.create(
          root:
              ref.read(profileStorageRouterProvider)?.location ??
              const LegacyStorageLocator(),
          keys: keys,
          mode: mode,
          persistLegacyMode: recovery == null && protection == null,
          displayName: displayName,
          phrase: identityPhrase,
          restoring: restoringIdentity,
          joinExisting: joinExisting,
          certificateOffered: recoveryCertificateOffered,
          certificateSaved: recoveryCertificateSaved,
          nodeConfig: nodeConfigToml,
          credential: credential,
        );
      } finally {
        wipeSecretBytes(keys);
      }
      await IdentitySetupJournal.save(storage, intent, requireCurrent);
      requireCurrent();
      await _applyIdentitySetup(
        storage,
        intent,
        password,
        requireCurrent,
        rememberActual: recovery != null,
        stage: (value) => onboardingStage = value,
      );
      requireCurrent();
      if (trustDevice && !joinExisting && identityPhrase?.isNotEmpty == true) {
        final identity = state.identity?.nodeId;
        final stack = ref.read(realStackProvider);
        final binding = stack?.trustedRenewalBinding;
        bool current() {
          try {
            requireCurrent();
            return ref.mounted &&
                state.phase == AppPhase.ready &&
                state.identity?.nodeId == identity &&
                identical(ref.read(storageProvider), storage) &&
                identical(ref.read(realStackProvider), stack);
          } catch (_) {
            return false;
          }
        }

        var enabled = false;
        try {
          if (identity != null &&
              binding != null &&
              current() &&
              verifiesTrustedRenewalSecret(
                secret: identityPhrase!,
                identity: identity,
                credential: credential,
              )) {
            enabled = await ref
                .read(trustedDeviceRenewalStoreProvider)
                .enable(storage, binding, identityPhrase, current: current);
          }
        } catch (_) {
          // An unavailable OS vault must not roll back a restored identity.
        }
        if (!enabled && identity != null && current()) {
          ref.read(trustedDeviceEnrollmentIssueProvider.notifier).state =
              identity;
        }
      }
      requireCurrent();
      diagnosticJournal.record(DiagnosticEvent.onboardingSession);
    } catch (e, st) {
      diagnosticJournal.record(
        DiagnosticEvent.onboardingFailed,
        values: {DiagnosticMetric.state: onboardingStage},
      );
      devLog(() => 'xVeil[onboarding]: FAILED, rolling back: $e\n$st');
      errorJournal.record(
        kind: 'onboarding',
        error: e,
        stack: st,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      var parked = false;
      if (intent != null && ref.mounted && !_supersededSince(gen)) {
        try {
          final marker = await storage.getSetting(kPendingIdentitySetupSetting);
          if (marker == '1' || marker == '2') {
            requireCurrent();
            await _loadProfileOrHalt(storage);
            parked =
                ref.mounted && state.phase == AppPhase.identitySetupRecovery;
            if (parked) {
              // A published intent is a returning-user recovery path, even
              // when the profile/preference step never completed.
              final prefs = await ref.read(prefsProvider.future);
              if (!await prefs.setBool(_onboardedKey(), true)) {
                throw StateError(
                  'preference store refused setup recovery marker',
                );
              }
            }
          }
        } catch (error, stack) {
          errorJournal.record(
            kind: 'identity-setup-recovery',
            error: const IdentitySetupFailure(
              IdentitySetupFailureKind.unavailable,
            ),
            stack: stack,
            atMs: DateTime.now().millisecondsSinceEpoch,
          );
        }
      }
      if (!parked) {
        await _abandonOnboarding(
          storage: storage,
          lifecycle: gen,
          closeStorage: opened != false,
          preservePreferences:
              recovery != null ||
              intent != null ||
              e is ContainerAlreadyHasAnIdentity,
        );
      }
      rethrow;
    } finally {
      intent?.destroy();
      if (recoveryKeys != null) wipeSecretBytes(recoveryKeys);
      if (credential != null) wipeSecretBytes(credential);
      _onboardingInFlight = null;
      finished.complete();
    }
  }

  /// Shared idempotent publication for initial creation and exact journal replay.
  Future<void> _applyIdentitySetup(
    Storage storage,
    IdentitySetupIntent intent,
    String password,
    void Function() check, {
    required bool rememberActual,
    void Function(int)? stage,
    bool payloadComplete = false,
  }) async {
    check();
    _rememberAccessPassword(password);
    _pendingIdentityPhrase = intent.phrase;
    _pendingRestoringIdentity = intent.restoring;
    ref.read(pendingDeviceLinkProvider.notifier).state = intent.joinExisting;
    ref.read(pendingRecoveryCertificateProvider.notifier).state =
        intent.phrase != null &&
        intent.phrase!.isNotEmpty &&
        !intent.restoring &&
        !intent.joinExisting &&
        !intent.certificateOffered;
    final profile = UserProfile(displayName: intent.displayName);
    if (!payloadComplete) {
      stage?.call(2);
      await storage.saveProfile(profile);
      check();
    }
    final prefs = await ref.read(prefsProvider.future);
    check();
    stage?.call(3);
    if (!await prefs.setBool(_onboardedKey(), true)) {
      throw StateError('preference store refused the onboarding marker');
    }
    check();
    stage?.call(4);
    if (intent.persistLegacyMode &&
        !await prefs.setString(_kStorageModeKey, intent.mode.name)) {
      throw StateError('preference store refused the storage mode');
    }
    check();
    if (!payloadComplete) {
      stage?.call(5);
      if (intent.certificateSaved) {
        await storage.putSetting(kRecoveryCertificateSavedSetting, '1');
        check();
      }
      if (intent.nodeConfig != null) {
        await storage.saveNodeConfig(intent.nodeConfig!);
        check();
      }
      final credential = intent.copyCredential();
      try {
        if (credential != null) {
          await storage.storeFile(
            kSovereignBundleSetting,
            credential,
            name: 'sovereign-credential',
          );
          check();
        }
      } finally {
        if (credential != null) wipeSecretBytes(credential);
      }
      stage?.call(6);
      final router = ref.read(profileStorageRouterProvider);
      if (rememberActual) {
        await router?.rememberCurrentAccess();
      } else {
        await router?.rememberAccess();
      }
      check();
      await storage.putSetting(kPendingIdentitySetupSetting, '2');
      check();
    }
    // Stage 2 is recoverable without rewriting already published credentials.
    _forgetSetupRecovery();
    await _enterSession(profile);
    check();
    if (ref.read(deniableBootProvider) != null &&
        ref.read(realStackProvider) == null) {
      check();
      // Preserve the existing offline-ready behavior, but keep the exact
      // bootstrap intent until a real node successfully starts.
      return;
    }
    check();
    await storage.putSetting(kPendingIdentitySetupSetting, '0');
    check();
    try {
      await IdentitySetupJournal.cleanup(storage, check);
    } catch (_) {
      check();
      errorJournal.record(
        kind: 'identity-setup-cleanup',
        error: const IdentitySetupFailure(IdentitySetupFailureKind.unavailable),
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
    }
    check();
  }

  /// A journal never grants authority by itself: reauthenticate the original
  /// location, compare keys and current durable values, then replay its bytes.
  Future<bool> replayIdentitySetup(String password) async {
    final context = _setupRecovery;
    if (context == null ||
        !context.canReplay ||
        state.phase != AppPhase.identitySetupRecovery ||
        _endingSessions != 0 ||
        _unlockInFlight ||
        _onboardingInFlight != null ||
        _identityEditInFlight != null ||
        _identityViewInFlight != null ||
        _wipeInFlight != null ||
        _compactionInFlight != null) {
      return false;
    }
    final storage = ref.read(storageProvider);
    final keys = Uint8List.fromList(context.keys);
    final gen = _lifecycle;
    void check() {
      if (!ref.mounted ||
          _supersededSince(gen) ||
          !identical(_setupRecovery, context)) {
        throw StateError('setup replay session ended');
      }
    }

    final finished = Completer<void>();
    _onboardingInFlight = finished.future;
    IdentitySetupIntent? intent;
    try {
      check();
      if ((ref.read(profileStorageRouterProvider)?.location ??
              const LegacyStorageLocator()) !=
          context.root) {
        throw const IdentitySetupFailure(IdentitySetupFailureKind.conflict);
      }
      if (!await storage.open(password: password)) {
        check();
        return false;
      }
      check();
      final actual = await storage.exportSpaceKeys();
      try {
        check();
        if (!listEquals(actual, keys)) {
          throw const IdentitySetupFailure(IdentitySetupFailureKind.conflict);
        }
      } finally {
        wipeSecretBytes(actual);
      }
      final marker = await storage.getSetting(kPendingIdentitySetupSetting);
      if (marker != '1' && marker != '2') {
        throw const IdentitySetupFailure(IdentitySetupFailureKind.conflict);
      }
      check();
      intent = await IdentitySetupJournal.read(storage, check);
      check();
      if (intent == null) {
        throw const IdentitySetupFailure(IdentitySetupFailureKind.unavailable);
      }
      await IdentitySetupJournal.validate(
        storage,
        intent,
        context.root,
        keys,
        check,
        payloadComplete: marker == '2',
      );
      check();
      // The shared applier retires the recovery context immediately before boot.
      void applicationCheck() {
        if (!ref.mounted || _supersededSince(gen)) {
          throw StateError('setup replay session ended');
        }
      }

      await _applyIdentitySetup(
        storage,
        intent,
        password,
        applicationCheck,
        rememberActual: true,
        payloadComplete: marker == '2',
      );
      applicationCheck();
      return true;
    } catch (error, stack) {
      errorJournal.record(
        kind: 'identity-setup-replay',
        error: error is IdentitySetupFailure
            ? error
            : const IdentitySetupFailure(IdentitySetupFailureKind.unavailable),
        stack: stack,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      await _abandonOnboarding(
        storage: storage,
        lifecycle: gen,
        closeStorage: true,
        preservePreferences: true,
      );
      return false;
    } finally {
      intent?.destroy();
      wipeSecretBytes(keys);
      try {
        // Wrong password may have returned without opening; close idempotently.
        if (ref.mounted &&
            !_supersededSince(gen) &&
            state.phase != AppPhase.ready) {
          await storage.close();
        }
      } finally {
        _onboardingInFlight = null;
        finished.complete();
      }
    }
  }

  /// Resume only the authenticated parent's accepted plan. Unknown child keys
  /// require its own explicit credential; no password or reverse parent link
  /// is persisted. The same edit lifetime owns every reopened facade.
  Future<bool> replayMasterSetup(
    String masterPassword, {
    String childPassword = '',
  }) async {
    final context = _setupRecovery;
    final router = ref.read(profileStorageRouterProvider);
    if (context == null ||
        !context.canReplayMaster ||
        router == null ||
        state.phase != AppPhase.identitySetupRecovery ||
        _endingSessions != 0 ||
        _unlockInFlight ||
        _identitySelections != 0 ||
        _onboardingInFlight != null ||
        _identityEditInFlight != null ||
        _identityViewInFlight != null ||
        _reopenInFlight != null ||
        _wipeInFlight != null ||
        _compactionInFlight != null ||
        _compactionCollectionInFlight != null ||
        _compactionProbeInFlight != null) {
      return false;
    }
    final gen = _lifecycle;
    final edit = _IdentityEdit(() => ref.mounted && !_supersededSince(gen));
    final keys = edit.copyKeys(context.keys)!;
    final finished = Completer<void>();
    _identityEditInFlight = finished.future;
    _identityEditOwner = edit;
    edit.interrupted = true;
    final release = _suspendIdentityServiceAdmission();
    MasterSetupIntent? intent;
    var success = false;
    try {
      edit.check();
      if (router.location != context.root) {
        throw const MasterSetupFailure(MasterSetupFailureKind.conflict);
      }
      var parent = edit.own(router.storage);
      if (!await edit.step(() => parent.open(password: masterPassword))) {
        return false;
      }
      final actual = await edit.step(parent.exportSpaceKeys);
      if (!listEquals(actual, keys)) {
        throw const MasterSetupFailure(MasterSetupFailureKind.conflict);
      }
      intent = await MasterSetupJournal.read(parent, edit.check);
      edit.check();
      if (intent == null) {
        throw const MasterSetupFailure(MasterSetupFailureKind.unavailable);
      }
      await edit.step(
        () => MasterSetupJournal.validate(
          storage: parent,
          intent: intent!,
          root: context.root,
          keys: keys,
          check: edit.check,
        ),
      );
      Uint8List childKeys;
      if (!intent.childKnown) {
        final protection = switch (intent.childLocator) {
          LegacyStorageLocator() => StorageProtection.hidden,
          ManagedStorageLocator(:final protection) => protection,
        };
        if (protection != StorageProtection.unencrypted &&
            childPassword.isEmpty) {
          return false;
        }
        if (protection != StorageProtection.unencrypted &&
            setupRecoveryProtection != StorageProtection.unencrypted &&
            childPassword == masterPassword) {
          return false;
        }
        await edit.step(parent.close);
        final Storage child;
        if (intent.childLocator case ManagedStorageLocator()) {
          child = edit.own(
            ManagedIdentityStorage.forPlannedRecovery(
              profileDirectory: router.profileDirectory,
              entry: ManagedIdentityEntry.fromLocator(
                intent.childLocator as ManagedStorageLocator,
              ),
            ).storage,
          );
        } else {
          child = await _storageForIdentityEdit(intent.childLocator, edit);
        }
        if (!await edit.step(
          () => child.open(
            password: protection == StorageProtection.unencrypted
                ? ''
                : childPassword,
            createIfMissing: protection == StorageProtection.hidden,
          ),
        )) {
          throw const MasterSetupFailure(MasterSetupFailureKind.conflict);
        }
        if (child is! StorageInitializationSource ||
            !await edit.step(
              () => (child as StorageInitializationSource)
                  .initializationIsBlank(),
            )) {
          throw const MasterSetupFailure(MasterSetupFailureKind.conflict);
        }
        childKeys = await edit.step(child.exportSpaceKeys);
        // Reject source/master aliases before attaching any candidate key.
        final candidate = intent.withChildKeys(childKeys);
        candidate.destroy();
        await edit.step(child.close);
        await edit.step(router.refresh);
        parent = await _storageForIdentityEdit(context.root, edit);
        if (!await edit.step(() => parent.openWithKeys(keys))) {
          throw const MasterSetupFailure(MasterSetupFailureKind.unavailable);
        }
        final recorded = await MasterSetupJournal.attachChild(
          storage: parent,
          intent: intent,
          childKeys: childKeys,
          root: context.root,
          keys: keys,
          check: edit.check,
        );
        intent.destroy();
        intent = recorded;
        edit.check();
        context.childProtection = null;
      } else {
        final rows = intent.copyRoster();
        edit.keys.addAll(rows.map((row) => row.spaceKeys));
        childKeys = rows.last.spaceKeys;
      }
      await edit.step(parent.close);
      await edit.step(router.refresh);
      final child = await _storageForIdentityEdit(intent.childLocator, edit);
      if (!await edit.step(() => child.openWithKeys(childKeys))) {
        throw const MasterSetupFailure(MasterSetupFailureKind.unavailable);
      }
      final proof = await edit.step(
        () => MasterSetupJournal.initializeChild(
          storage: child,
          intent: intent!,
          child: intent.childLocator,
          childKeys: childKeys,
          check: edit.check,
        ),
      );
      await edit.step(child.close);
      parent = await _storageForIdentityEdit(context.root, edit);
      if (!await edit.step(() => parent.openWithKeys(keys))) {
        throw const MasterSetupFailure(MasterSetupFailureKind.unavailable);
      }
      await edit.step(
        () => MasterSetupJournal.publishAndFinish(
          storage: parent,
          intent: intent!,
          childProof: proof,
          root: context.root,
          keys: keys,
          check: edit.check,
        ),
      );
      if (context.root is LegacyStorageLocator &&
          router.access == context.root) {
        await edit.step(_forgetStartupUnlock);
      }
      await _updateStorageRoute(router.rememberCurrentAccess);
      edit.check();
      _rememberAccessPassword(masterPassword);
      final rows = intent.copyRoster();
      edit.keys.addAll(rows.map((row) => row.spaceKeys));
      _setMasterKeys(keys);
      _setPendingRoster(rows);
      await edit.step(parent.close);
      await edit.step(() => revokeAutoCompactAcross(rows));
      _forgetSetupRecovery();
      await _reEnterAfterRosterEdit(rows, intent.childLabel, false, edit: edit);
      edit.check();
      success =
          state.phase == AppPhase.ready && _activeLabel == intent.childLabel;
      return success;
    } on _IdentityEditEnded {
      return false;
    } catch (error, stack) {
      errorJournal.record(
        kind: 'master-setup-replay',
        error: error is MasterSetupFailure
            ? error
            : const MasterSetupFailure(MasterSetupFailureKind.unavailable),
        stack: stack,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      if (edit.current()) {
        // Restore the original root for another explicit retry. A lost final
        // reply may have already completed it: ordinary unlock then classifies
        // its authoritative roster, without replaying the old secret intent.
        try {
          // Re-entry may already have published a stack before failing. Retire
          // it while its storage is still open, before returning to locked or
          // presenting another recovery attempt.
          await edit.step(_teardownSession);
          await edit.step(_teardownRealStack);
          for (final store in edit.storages) {
            await store.close();
          }
          await edit.step(router.refresh);
          final parent = await _storageForIdentityEdit(
            context.root,
            edit,
            freshFacade: true,
          );
          if (await edit.step(() => parent.openWithKeys(keys))) {
            final marker = await edit.step(
              () => parent.getSetting(kPendingMasterSetupSetting),
            );
            await edit.step(parent.close);
            if (marker == '0') {
              _clearMasterSession();
              state = const AppState(AppPhase.locked);
            } else {
              state = const AppState(AppPhase.identitySetupRecovery);
            }
          } else {
            _clearMasterSession();
            state = const AppState(
              AppPhase.locked,
              unlockFailure: UnlockFailure.storageUnavailable,
            );
          }
        } catch (_) {
          if (edit.current()) {
            _clearMasterSession();
            state = const AppState(
              AppPhase.locked,
              unlockFailure: UnlockFailure.storageUnavailable,
            );
          }
        }
      }
      return false;
    } finally {
      intent?.destroy();
      try {
        if (!success) {
          for (final store in edit.storages) {
            try {
              await store.close();
            } catch (_) {}
          }
        }
        await _settleIdentityWork(edit);
      } finally {
        _identityEditOwner = null;
        _identityEditInFlight = null;
        release();
        finished.complete();
      }
    }
  }

  /// Undo a first-launch setup that did not finish.
  ///
  /// The container FILE is deliberately left alone — it may already hold other
  /// deniable spaces, and this app cannot prove otherwise; the same reasoning
  /// as [startOver]. What goes is everything this attempt put in memory or in
  /// preferences: the open handle and its exclusive lock, the screen lock's
  /// password recogniser, the master phrase, the device-link intent, and the
  /// two preference keys that would otherwise send the next launch to a lock
  /// screen for an identity that was never finished.
  Future<void> _abandonOnboarding({
    required Storage storage,
    required int lifecycle,
    bool closeStorage = false,
    bool preservePreferences = false,
  }) async {
    bool current() => ref.mounted && !_supersededSince(lifecycle);
    // No subsequent sign-in can enter until this operation's finally. These
    // intents belong to the failed attempt, even if lock/startOver ended it.
    takePendingIdentityPhrase();
    _pendingRestoringIdentity = false;
    if (ref.mounted) {
      ref.read(pendingDeviceLinkProvider.notifier).state = false;
      ref.read(pendingRecoveryCertificateProvider.notifier).state = false;
    }
    if (closeStorage) {
      try {
        // Includes an opener that adopted a handle before preparation failed.
        // Always release our own handle, even after the lifecycle ended.
        await storage.close();
      } catch (e) {
        devLog(() => 'xVeil[onboarding]: rollback close failed: $e');
      }
      if (!current()) return;
      ref.read(screenLockProvider.notifier).forgetSession();
      _forgetAccessVerifier();
      try {
        if (!preservePreferences) {
          final prefs = await ref.read(prefsProvider.future);
          if (!current()) return;
          await prefs.remove(_onboardedKey());
          if (!current()) return;
          await prefs.remove(_kStorageModeKey);
        }
      } catch (e) {
        devLog(() => 'xVeil[onboarding]: rollback prefs failed: $e');
      }
    }
    if (!current()) return;
    if (preservePreferences && _setupRecovery != null) {
      _setupRecovery!.canInitialize = false;
    }
    state = state.copyWith(
      phase: !preservePreferences
          ? AppPhase.onboarding
          : _setupRecovery != null
          ? AppPhase.identitySetupRecovery
          : AppPhase.locked,
      preparingReason: null,
    );
  }

  /// Guards [unlock] against overlapping runs (UI double-submit racing the
  /// debug hook's /unlock): two concurrent opens of the same container make the
  /// second fail `Busy` and the interleaved state writes can end on `locked`
  /// while the container is actually open — a stuck "wrong password" until
  /// restart. One unlock at a time; latecomers are dropped (the in-flight run
  /// ends in ready/locked either way).
  bool _unlockInFlight = false;
  Completer<void>? _unlockSettled;
  // Wipe waits for the complete reopening. StartOver only needs its accepted
  // marker write to settle before clearing prefs, not an unrelated node boot.
  Future<void>? _reopenInFlight;
  Future<void>? _reopenMarkerInFlight;
  // Unlike a cancelled Future, this ownership survives an accepted native
  // create until its handle and any rollback have actually settled.
  Future<void>? _onboardingInFlight;
  Future<void>? _identityEditInFlight;
  _IdentityEdit? _identityEditOwner;
  Future<void>? _identityViewInFlight;
  _IdentityEdit? _identityViewOwner;
  bool _identityViewKeepAllOnline = false;
  int _endingSessionCount = 0;
  int get _endingSessions => _endingSessionCount;
  set _endingSessions(int value) {
    _endingSessionCount = value;
    if (ref.mounted) ref.read(sessionEndDepthProvider.notifier).state = value;
  }

  int _identitySelections = 0;
  int _identitySelectionRequest = 0;

  VoidCallback _suspendIdentityServiceAdmission() {
    // Capture the provider controller, not this notifier's ref: accepted native
    // cleanup may outlive a replaced AppController. Its own contribution must
    // still retire without unsealing a queued replacement owner's operation.
    final boundary = ref.read(identityStorageWorkDepthProvider.notifier);
    boundary.state++;
    var released = false;
    return () {
      if (released) return;
      released = true;
      if (boundary.mounted) boundary.state--;
    };
  }

  Future<bool> _withIdentityEdit(
    Future<bool> Function(_IdentityEdit) run, {
    bool supportsManagedMaster = false,
    bool allowEraseRecovery = false,
  }) async {
    if (_setupRecovery != null ||
        (state.phase == AppPhase.identityEraseRecovery &&
            !allowEraseRecovery)) {
      return false;
    }
    // Remaining destructive/creation paths still need mode-aware wiring.
    // Refuse before any teardown or write during QA staging.
    if (!supportsManagedMaster &&
        _masterKeys != null &&
        (ref
                .read(profileStorageRouterProvider)
                ?.catalog
                .identities
                .isNotEmpty ??
            false)) {
      return false;
    }
    if (_endingSessions != 0 ||
        _identityViewInFlight != null ||
        _identityEditInFlight != null ||
        _identitySelections != 0 ||
        _onboardingInFlight != null ||
        _unlockInFlight ||
        _reopenInFlight != null ||
        _wipeInFlight != null ||
        _compactionInFlight != null ||
        _compactionCollectionInFlight != null ||
        _compactionProbeInFlight != null) {
      return false;
    }
    final lifecycle = _lifecycle;
    final finished = Completer<void>();
    _identityEditInFlight = finished.future;
    final edit = _IdentityEdit(
      () => ref.mounted && !_supersededSince(lifecycle),
    );
    _identityEditOwner = edit;
    final releaseServiceAdmission = _suspendIdentityServiceAdmission();
    try {
      await edit.step(_drainRetiringSessions);
      edit.keepAllOnline = ref.read(sessionProvider) != null;
      edit.own(ref.read(storageProvider));
      return await run(edit);
    } on _IdentityEditEnded {
      return false;
    } catch (error) {
      devLog(() => 'xVeil[identity]: edit failed: $error');
      if (edit.current() && edit.interrupted) {
        try {
          await _recoverToActive(edit: edit);
        } on _IdentityEditEnded {
          // The recovery lost its authority while awaiting storage too.
        } catch (_) {
          for (final storage in edit.storages) {
            try {
              await storage.close();
            } catch (_) {}
          }
          if (edit.current()) {
            _endLifecycle();
            _clearMasterSession();
            state = const AppState(
              AppPhase.locked,
              unlockFailure: UnlockFailure.storageUnavailable,
            );
          }
        }
      }
      return false;
    } finally {
      try {
        await _settleIdentityWork(edit);
        if (_needsIdentityRetirement(edit)) await _settleIdentityWork(edit);
      } finally {
        _identityEditInFlight = null;
        _identityEditOwner = null;
        releaseServiceAdmission();
        finished.complete();
      }
    }
  }

  bool _needsIdentityRetirement(_IdentityEdit work) =>
      !work.cancellationCleaned &&
      !work.current() &&
      (work.interrupted || !ref.mounted);

  Future<void> _settleIdentityWork(_IdentityEdit edit) async {
    if (_needsIdentityRetirement(edit)) {
      // New sign-in/edit is excluded, and queued switches join this barrier.
      // These handles cannot belong to a replacement session.
      if (ref.mounted) {
        try {
          await _teardownSession();
        } catch (_) {}
        try {
          await _teardownRealStack();
        } catch (_) {}
      }
      for (final storage in edit.storages) {
        try {
          await storage.close();
        } catch (_) {
          errorJournal.record(
            kind: 'identity-edit-close',
            error: StateError('identity edit handle did not close'),
            atMs: DateTime.now().millisecondsSinceEpoch,
          );
        }
      }
      _activeLabel = null;
      edit.cancellationCleaned = true;
    }
    if (ref.mounted) {
      _releaseKeys(edit.keys);
    } else {
      _clearMasterSession();
      for (final key in edit.keys) {
        wipeSecretBytes(key);
      }
    }
  }

  /// LIFECYCLE GENERATION — what makes "is the session I am building still the
  /// one the user wants?" a question with an answer (audit H-06).
  ///
  /// Every boot in this file creates a live resource — a node, a hosted session
  /// owning every identity's node and the container's shared lock — and
  /// publishes it into a provider AFTER an await. [lock] runs in that window as
  /// a matter of course: it is reachable from the tray and from the API, and the
  /// window is the WHOLE node boot, first-run mining included. A lock that
  /// landed inside it read the providers, found them empty (nothing was
  /// published yet), tore down nothing and returned — and then the boot it never
  /// saw finished and published a LIVE node and an OPEN container into a session
  /// the user had already ended, with the lock screen up in front of it. The
  /// phase even walked back to `ready`. That is a deniability failure, not an
  /// inconvenience: the machine stays on the network after a visible "locked".
  ///
  /// The guard that existed covered only two unlocks overlapping
  /// ([_unlockInFlight]); nothing here knew about lock at all.
  ///
  /// Every transition that ENDS a session ([lock], [startOver],
  /// [wipeContainers]) bumps this BEFORE it tears anything down. Everything that
  /// builds a live resource takes a snapshot before its awaits and, if the
  /// snapshot has gone stale by the time it holds the result, ROLLS BACK what it
  /// built instead of publishing it. There is no await between the check and the
  /// publish, so a lock either sees the published resource and tears it down, or
  /// is seen by the check — never neither.
  int _lifecycle = 0;

  /// Ends the current lifecycle: nothing built under the previous generation may
  /// be published any more. Called at the TOP of every teardown-to-locked path,
  /// before the first await, so an in-flight boot cannot slip past it.
  void _endLifecycle() {
    _lifecycle++;
    _cancelStorageUsageReads();
    _compactionCollectionLease = null;
    if (ref.mounted) ref.read(profileStorageRouterProvider)?.cancelSelections();
  }

  /// True when a session-ending transition happened since [gen] was taken.
  bool _supersededSince(int gen) => gen != _lifecycle;

  /// Which ACTIVE IDENTITY this is, counted.
  ///
  /// [_lifecycle] answers "did the session end", and an identity switch is not
  /// that: in all-online every node stays up and only the view is re-pointed.
  /// So nothing that snapshotted the lifecycle noticed a switch, and a screen
  /// that captured a service before one — a file picker still open, a note
  /// editor, an export or recovery sheet — went on calling it afterwards. The
  /// write landed in the store of the identity the user had already left while
  /// the interface of the one they were now looking at reported success
  /// (report21 X21-H2/M1/M2).
  ///
  /// Bumped by the `_activeLabel` setter, so every one of the ten places that
  /// change the active identity moves it and none of them has to remember to.
  /// A lease taken before a switch is invalidated by the switch itself; taking
  /// one after is always safe.
  int _identityEpoch = 0;

  /// Which ACTIVATION of the all-online view this is.
  ///
  /// [_lifecycle] answers "did the session end" and [_identityEpoch] "did the
  /// active identity change" — and neither catches two switches racing each
  /// other. Both re-point the providers, then each finishes its own profile
  /// read and publishes the state it captured: the LATER switch pointed
  /// storage and messaging at C, and the earlier one's publish then named B on
  /// screen. Not a passing frame — the final state, until something else moves
  /// (report24 CH-H2).
  ///
  /// Taken before the first await and re-checked after every one: only the
  /// newest activation may publish anything.
  int _activation = 0;

  /// A claim on the identity that is active right now.
  ///
  /// Take one BEFORE the first await; ask [holdsIdentity] after every await
  /// that hands control back to the platform — a picker, a dialog, a native
  /// save sheet — and before any read, write, send or navigation.
  IdentityLease leaseIdentity() =>
      IdentityLease(_activeLabel, _identityEpoch, _lifecycle);

  /// Whether `lease` still names the identity the app is showing — AND the
  /// session it was taken in.
  ///
  /// The label is not enough and never was: a single identity carries a null
  /// label across a lock, so a lease taken in one space matched a completely
  /// different space unlocked afterwards.
  bool holdsIdentity(IdentityLease lease) =>
      ref.mounted &&
      _setupRecovery == null &&
      state.phase != AppPhase.identityEraseRecovery &&
      _endingSessions == 0 &&
      _wipeInFlight == null &&
      _identityOwnerReadable(_identityEditOwner) &&
      _identityOwnerReadable(_identityViewOwner) &&
      (_identityViewInFlight == null || _identityViewOwner != null) &&
      lease.lifecycle == _lifecycle &&
      lease.epoch == _identityEpoch &&
      lease.label == _activeLabel;

  bool _identityOwnerReadable(_IdentityEdit? owner) =>
      owner == null ||
      (owner.current() && (!owner.interrupted || owner.viewReadable));

  /// Test seam for the one dependency of [_ensureRealStack] a unit test cannot
  /// provide: the static [RealVeilStack.startDeniable], which boots a real
  /// in-process node. Substituting it is what makes the lock-during-boot window
  /// drivable at all — against the real boot the race is decided by a
  /// multi-second mine nothing in a test can hold open.
  ///
  /// Null in production, where the real boot runs with the composed config.
  ///
  /// Takes the [IdentitySeedPlan] the boot resolved for the identity being
  /// started — the answer read out of ITS space and the peer list built from it.
  /// Handed over rather than hidden behind the seam so a test can assert what a
  /// given identity's node would actually have been composed with; the seam used
  /// to swallow it, which is how a shared list reached every node unnoticed.
  @visibleForTesting
  Future<RealVeilStack> Function(IdentitySeedPlan plan)?
  debugDeniableStackStarter;

  /// Returning user: try to unlock the space with [password].
  // Only an explicit password submission may search other roots. A vault
  // credential is bound to the exact access route that granted consent.
  Future<void> unlockFromLogin(String password) {
    if (ref.read(profileStorageRouterProvider) == null) {
      // Only a catalogued plaintext identity can open without credentials.
      if (password.isEmpty) return Future.value();
      return unlock(password);
    }
    if (state.phase != AppPhase.locked) return Future.value();
    return _runUnlock(password, routeByPassword: true);
  }

  Future<void> unlock(String password) => _runUnlock(password);

  Future<void> _runUnlock(
    String password, {
    bool routeByPassword = false,
  }) async {
    if (_setupRecovery != null ||
        state.phase == AppPhase.identityEraseRecovery) {
      return;
    }
    if (_endingSessions != 0 ||
        _identityViewInFlight != null ||
        _identityEditInFlight != null ||
        _onboardingInFlight != null ||
        _manualCompactionBlocksUnlock ||
        _compactionCollectionInFlight != null ||
        _compactionProbeInFlight != null) {
      devLog(
        () => 'xVeil[unlock]: ignored — container maintenance is in progress',
      );
      return;
    }
    if (_wipeInFlight != null) {
      devLog(() => 'xVeil[unlock]: ignored — container wipe is in progress');
      return;
    }
    if (_unlockInFlight) {
      devLog(() => 'xVeil[unlock]: ignored — an unlock is already in flight');
      return;
    }
    final settled = _unlockSettled = Completer<void>();
    _unlockInFlight = true;
    try {
      final gen = _lifecycle;
      final restored = <String>{};
      while (true) {
        await _unlockInner(password, routeByPassword: routeByPassword);
        if (!ref.mounted || _supersededSince(gen)) break;
        final warnings = state.storageAccessFailure?.aclWarnings;
        if (warnings == null ||
            warnings.isEmpty ||
            warnings.any(
              (warning) =>
                  !warning.canContinue ||
                  restored.contains(warning.fingerprint),
            )) {
          break;
        }
        var retry = true;
        for (final warning in warnings) {
          restored.add(warning.fingerprint);
          if (!await restoreRememberedStorageAcl(warning)) retry = false;
        }
        if (!retry || !ref.mounted || _supersededSince(gen)) break;
      }
    } finally {
      _unlockInFlight = false;
      if (identical(_unlockSettled, settled)) _unlockSettled = null;
      settled.complete();
    }
  }

  Future<void> _unlockInner(
    String password, {
    Future<bool> Function()? onOpened,
    bool routeByPassword = false,
  }) async {
    final timing = Stopwatch()..start();
    // Taken before the first await: everything this unlock publishes is only
    // valid while the lifecycle it started in is still current.
    final gen = _lifecycle;
    int ms() => timing.elapsedMilliseconds;
    devLog(() => 'xVeil[unlock]: begin (phase=${state.phase.name})');
    // Show the loading screen BEFORE the heavy work: opening the real container
    // runs Argon2 (and, in keep-all-online, boots every node) on this isolate,
    // which freezes the UI. Switch to the preparing screen and yield a frame so
    // the "opening your container" message paints before the freeze — otherwise
    // the unlock button just hangs with no feedback. Only on the real deniable
    // path (the loopback/test opener is instant, so it would just flash).
    if (ref.read(deniableBootProvider) != null) {
      state = state.copyWith(
        phase: AppPhase.preparingNode,
        preparingReason: PreparingReason.unlocking,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }

    if (!ref.mounted || _supersededSince(gen)) return;
    Storage storage = ref.read(storageProvider);
    bool ok;
    try {
      await _drainRetiringSessions();
      if (!ref.mounted || _supersededSince(gen)) return;
      final router = ref.read(profileStorageRouterProvider);
      if (routeByPassword && router != null) {
        final protection = password.isEmpty
            ? StorageProtection.unencrypted
            : StorageProtection.encrypted;
        final candidates = <IdentityStorageLocator>[
          for (final entry in router.catalog.identities)
            if (entry.protection == protection) entry.locator,
          if (password.isNotEmpty) const LegacyStorageLocator(),
        ];
        if (!router.selectionRequired && candidates.remove(router.access)) {
          candidates.insert(0, router.access);
        }
        ok = false;
        for (final location in candidates) {
          // Keep the remembered route intact until a candidate actually opens.
          if (router.location != location || router.accessViewNeedsSelection) {
            await _updateStorageRoute(
              () => router.select(location, access: false),
            );
            if (!ref.mounted || _supersededSince(gen)) return;
            storage = ref.read(storageProvider);
          }
          ok = await storage.open(password: password);
          if (!ref.mounted || _supersededSince(gen)) break;
          if (ok) {
            if (router.selectionRequired || router.access != location) {
              await _updateStorageRoute(router.rememberCurrentAccess);
            }
            break;
          }
        }
      } else {
        if (router != null) {
          router.requireAccessSelection();
          if (router.accessViewNeedsSelection) {
            await _updateStorageRoute(
              () => router.select(router.access, access: false),
            );
            if (!ref.mounted || _supersededSince(gen)) return;
            storage = ref.read(storageProvider);
          }
        }
        ok = await storage.open(password: password);
      }
      if (!ref.mounted || _supersededSince(gen)) {
        // The opener may finish after lock() has already closed the previous
        // handle. Do not let this old unlock acquire a fresh compaction lease
        // (or leave its newly opened handle behind the lock screen).
        await storage.close();
        return;
      }
      devLog(() => 'xVeil[unlock]: container open -> $ok (+${ms()}ms)');
    } catch (e, stack) {
      final failure = _storageUnlockFailure(e);
      devLog(() => 'xVeil[unlock]: container open THREW (+${ms()}ms): $e');
      errorJournal.record(
        kind: failure == UnlockFailure.storageBusy ? 'unlock-busy' : 'unlock',
        error: e,
        stack: stack,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      // Preparation can fail after adopting a worker handle. Release it even
      // when lock/startOver has already ended the originating attempt.
      try {
        await storage.close();
      } catch (_) {}
      if (!ref.mounted || _supersededSince(gen)) return;
      state = AppState(
        AppPhase.locked,
        unlockFailure: failure,
        storageAccessFailure: appStorageFailure(e),
      );
      return;
    }
    if (!ok) {
      state = const AppState(
        AppPhase.locked,
        unlockFailure: UnlockFailure.wrongPassword,
      );
      return;
    }
    // Master vs identity is decided AFTER unlock by inspecting contents (never
    // from disk — deniability). A roster ⇒ master: read it, then release the
    // exclusive lock (only one space open at a time) and let the user pick.
    //
    // Wrap the whole post-open classification so a throwing FFI op
    // (exportSpaceKeys, _enterSession's node-config read) can't leave the
    // unlock spinner frozen with the container half-open — bounce back to the
    // lock screen so the user retries cleanly.
    final unlockRosterKeys = <Uint8List>[];
    var recoveringDeletion = false;
    try {
      // Reopening from onboarding records its launch marker only after the
      // password actually opens a space, and before any session is published.
      if (onOpened != null && !await onOpened()) {
        await storage.close();
        if (ref.mounted && !_supersededSince(gen)) {
          state = const AppState(
            AppPhase.locked,
            unlockFailure: UnlockFailure.storageUnavailable,
          );
        }
        return;
      }
      if (!ref.mounted || _supersededSince(gen)) {
        await storage.close();
        return;
      }
      // Only a recogniser is kept, never the password or anything on disk.
      _rememberAccessPassword(password);
      final pendingMaster = await storage.getSetting(
        kPendingMasterSetupSetting,
      );
      if (!ref.mounted || _supersededSince(gen)) {
        await storage.close();
        return;
      }
      if (masterSetupIsPending(pendingMaster)) {
        // Roster publication can precede clearing this marker. Classifying
        // first would expose its children before master setup has completed.
        await _parkSetupRecovery(storage, false, gen);
        return;
      }
      var roster = await storage.loadRoster();
      if (roster != null) {
        unlockRosterKeys.addAll(roster.map((e) => e.spaceKeys));
      }
      if (!ref.mounted || _supersededSince(gen)) {
        _releaseKeys([
          for (final entry in roster ?? const <RosterEntry>[]) entry.spaceKeys,
        ]);
        await storage.close();
        return;
      }
      final eraseMarker = await storage.getSetting(kPendingIdentityErase);
      if (!ref.mounted || _supersededSince(gen)) {
        await storage.close();
        return;
      }
      final pendingSetup = await storage.getSetting(
        kPendingIdentitySetupSetting,
      );
      if (identitySetupIsPending(pendingSetup)) {
        if (!ref.mounted || _supersededSince(gen)) {
          await storage.close();
          return;
        }
        await _loadProfileOrHalt(storage);
        return;
      }
      if (!ref.mounted || _supersededSince(gen)) {
        await storage.close();
        return;
      }
      if (eraseMarker != null &&
          eraseMarker.isNotEmpty &&
          (roster == null ||
              roster.isEmpty ||
              ref.read(profileStorageRouterProvider) == null)) {
        throw const IdentityEraseFailure(IdentityEraseFailureKind.invalid);
      }
      devLog(
        () =>
            'xVeil[unlock]: classified as '
            '${roster == null || roster.isEmpty ? 'single identity' : 'master (${roster.length} identities)'} '
            '(+${ms()}ms)',
      );
      if (roster != null && roster.isNotEmpty) {
        // Hold the authenticated parent's keys across pending erase recovery.
        final masterKeys = await storage.exportSpaceKeys();
        if (!ref.mounted || _supersededSince(gen)) {
          _releaseKeys([masterKeys]);
          await storage.close();
          return;
        }
        _setMasterKeys(masterKeys);
        final router = ref.read(profileStorageRouterProvider);
        if (router != null) {
          recoveringDeletion = eraseMarker != null && eraseMarker.isNotEmpty;
          if (recoveringDeletion) _setPendingRoster(roster);
          void check() {
            if (!ref.mounted || _supersededSince(gen)) {
              throw _IdentityEditEnded();
            }
          }

          roster = await RosterIdentityErase.resume(
            master: storage,
            root: router.access,
            masterKeys: masterKeys,
            roster: roster,
            check: check,
            erase: (target) =>
                _eraseRosterTarget(storage, masterKeys, target, check),
            retainRoster: (rows) =>
                unlockRosterKeys.addAll(rows.map((e) => e.spaceKeys)),
          );
          check();
        }
        await ref.read(profileStorageRouterProvider)?.rememberAccess();
        if (!ref.mounted || _supersededSince(gen)) {
          await storage.close();
          return;
        }
        _setPendingRoster(roster);
        await storage.close(); // release the single-space lock first
        if (!ref.mounted || _supersededSince(gen)) return;
        // Once per install: this container is a master, so no identity in it
        // may still carry the "I am the only one here" attestation that
        // auto-compaction runs on.
        await _sweepAutoCompactUnderMaster(roster);
        if (!ref.mounted || _supersededSince(gen)) return;
        // "All identities online" (the NORM since 2026-07-11): host every
        // space + run every node at once (needs the real container path).
        // Else the one-active picker. AWAIT the persisted value — the lazily
        // created provider's sync state can still be the default while the
        // prefs load is in flight, which must not override an explicit
        // one-active opt-out.
        final boot = ref.read(deniableBootProvider);
        final allOnline = await ref
            .read(keepAllOnlineProvider.notifier)
            .resolved();
        if (!ref.mounted || _supersededSince(gen)) return;
        if (allOnline && boot?.canHostAllIdentities == true) {
          try {
            await _enterAllOnline(roster, boot!);
            return;
          } catch (e, st) {
            // All-online boot failed — never strand the user on a stuck
            // unlock. Tear down any half-built session and fall back to the
            // one-active picker (known-good). Surface WHY so we can fix it.
            devLog(() => 'xVeil[all-online]: boot FAILED -> picker: $e\n$st');
            await _teardownSession();
          }
        }
        if (!ref.mounted || _supersededSince(gen)) {
          // Locked while we were classifying. The picker is a SESSION screen —
          // putting it up now would walk the phase back off the lock screen.
          devLog(() => 'xVeil[unlock]: locked mid-unlock — not showing picker');
          return;
        }
        state = state.copyWith(
          phase: AppPhase.pickingIdentity,
          identities: [for (final e in roster) e.label],
        );
        return;
      }
      // Single identity space — unchanged path.
      final profile = await _loadProfileOrHalt(storage);
      if (!ref.mounted || _supersededSince(gen)) {
        await storage.close();
        return;
      }
      if (profile == null) return; // damaged or incomplete — parked
      if (pendingSetup == '0' &&
          await storage.hasFile(kIdentitySetupJournalFile)) {
        Uint8List? keys;
        void check() {
          if (!ref.mounted || _supersededSince(gen)) {
            throw StateError('setup cleanup session ended');
          }
        }

        try {
          keys = await storage.exportSpaceKeys();
          check();
          await IdentitySetupJournal.cleanupCompleted(
            storage,
            ref.read(profileStorageRouterProvider)?.location ??
                const LegacyStorageLocator(),
            keys,
            check,
          );
        } catch (_) {
          check();
          errorJournal.record(
            kind: 'identity-setup-cleanup',
            error: const IdentitySetupFailure(
              IdentitySetupFailureKind.unavailable,
            ),
            atMs: DateTime.now().millisecondsSinceEpoch,
          );
        } finally {
          if (keys != null) wipeSecretBytes(keys);
        }
      }
      if (!ref.mounted || _supersededSince(gen)) return;
      // Collection recovery uses only its access password. Skip the
      // unlock-time repack to preserve every space in the shared container.
      final recheckAfterCompaction =
          _compactionReopenSelection?.lifecycle != gen &&
          await _maybeAutoCompactBeforeSession(password);
      if (!ref.mounted || _supersededSince(gen)) return;
      if (recheckAfterCompaction &&
          (!storage.isOpen || !await _isStandaloneCompactionSpace(storage))) {
        // Another opener could have changed how this password is classified
        // while the original view was closed. Retry via ordinary unlock.
        throw const CompactionReopenIncomplete();
      }
      if (!ref.mounted || _supersededSince(gen)) return;
      await ref.read(profileStorageRouterProvider)?.rememberAccess();
      if (!ref.mounted || _supersededSince(gen)) {
        await storage.close();
        return;
      }
      await _enterSession(profile);
      devLog(
        () => 'xVeil[unlock]: done, phase=${state.phase.name} (+${ms()}ms)',
      );
    } on _IdentityEditEnded {
      try {
        await storage.close();
      } catch (_) {
        errorJournal.record(
          kind: 'identity-erase-close',
          error: StateError('interrupted identity recovery close failed'),
          atMs: DateTime.now().millisecondsSinceEpoch,
        );
      }
    } catch (e, st) {
      final failure = _storageUnlockFailure(e);
      devLog(
        () =>
            'xVeil[unlock]: post-open classification failed -> lock '
            '(+${ms()}ms): $e\n$st',
      );
      errorJournal.record(
        kind: failure == UnlockFailure.storageBusy ? 'unlock-busy' : 'unlock',
        error: e,
        stack: st,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      try {
        await storage.close();
      } catch (_) {}
      if (ref.mounted && !_supersededSince(gen)) {
        if (recoveringDeletion &&
            _masterKeys != null &&
            _pendingRoster != null) {
          _parkEraseRecovery(failure: appStorageFailure(e));
          return;
        }
        _clearMasterSession();
        ref.read(screenLockProvider.notifier).forgetSession();
        _forgetAccessVerifier();
        state = AppState(
          AppPhase.locked,
          unlockFailure: failure,
          storageAccessFailure: appStorageFailure(e),
        );
      }
    } finally {
      // There is no replacement session in a disposed controller. Release any
      // roster adopted before disposal even when its key export arrived later.
      if (!ref.mounted) _clearMasterSession();
      _releaseKeys(unlockRosterKeys);
    }
  }

  final _storageUsageReads = <StorageUsageCancellation>{};

  void _cancelStorageUsageReads() {
    for (final signal in _storageUsageReads.toList()) {
      signal.cancel();
    }
  }

  /// Logical file lengths for the active visible identity, or the shared
  /// legacy container size. Never estimates physically reclaimable blocks.
  Future<int?> containerSizeBytes({
    void Function(ManagedFsFailure)? onAccessFailure,
    StorageUsageCancellation? cancellation,
  }) async {
    if (cancellation?.isCancelled == true) return null;
    if (usesManagedStorage) {
      final storage = ref.read(storageProvider);
      if (storage is! StorageUsageSource) return null;
      final signal = StorageUsageCancellation();
      final unsubscribe = cancellation?.listen(signal.cancel);
      _storageUsageReads.add(signal);
      try {
        final usage = storage is CancellableStorageUsageSource
            ? await (storage as CancellableStorageUsageSource)
                  .storageUsageCancellable(signal)
            : await (storage as StorageUsageSource).storageUsage();
        if (signal.isCancelled ||
            !ref.mounted ||
            !identical(storage, ref.read(storageProvider))) {
          return null;
        }
        return usage?.totalBytes;
      } catch (error) {
        if (appStorageFailure(error) case final failure?
            when !signal.isCancelled &&
                ref.mounted &&
                identical(storage, ref.read(storageProvider))) {
          onAccessFailure?.call(failure);
        }
        return null;
      } finally {
        unsubscribe?.call();
        _storageUsageReads.remove(signal);
      }
    }
    final path = ref.read(deniableBootProvider)?.storePath;
    if (path == null) return null;
    try {
      return await File(path).length();
    } catch (_) {
      return null;
    }
  }

  /// The credential used to reopen the session belongs to its access root,
  /// which can differ from the active hidden child being compacted.
  IdentityStorageLocator get compactionAccessLocator =>
      ref.read(profileStorageRouterProvider)?.access ??
      const LegacyStorageLocator();

  /// Enumerable owners only; this is not an inventory of hidden spaces.
  List<ManagedStorageLocator> get compactionVisibleIdentities => [
    for (final entry
        in ref.read(profileStorageRouterProvider)?.catalog.identities ??
            const <ManagedIdentityEntry>[])
      entry.locator,
  ];

  /// Whether storage compaction is available: only for a SINGLE identity.
  /// `compact_known` keeps ONLY the space whose password is supplied and DROPS
  /// every other (decoy) space, so it must never run on a master/multi-identity
  /// container with just one password. `_masterKeys` is set only when a roster
  /// was found, so its absence means a lone space. A visible-owner catalog
  /// additionally requires the coordinated collection/publication route.
  bool get canCompactStorage =>
      _setupRecovery == null &&
      !usesManagedStorage &&
      _masterKeys == null &&
      compactionVisibleIdentities.isEmpty &&
      ref.read(deniableBootProvider)?.storePath != null;

  bool get usesManagedStorage {
    // Hosted views bypass the single-active router: classify the active child,
    // never the closed master facade used to unlock its roster.
    if (ref.read(sessionProvider) != null && _activeLabel != null) {
      for (final entry in _pendingRoster ?? const <RosterEntry>[]) {
        if (entry.label == _activeLabel) {
          return entry.storageLocator is ManagedStorageLocator;
        }
      }
    }
    return ref.read(profileStorageRouterProvider)?.location
        is ManagedStorageLocator;
  }

  /// Independent identities keep their outer keys during reclamation. The
  /// worker serializes native repacking with I/O; other hosted identities and
  /// their sessions can stay online. Legacy shared-container compaction is a
  /// different operation and is never a fallback for this capability.
  bool get canReclaimOwnedStorage {
    if (_setupRecovery != null ||
        _identitySelections != 0 ||
        state.phase != AppPhase.ready ||
        !usesManagedStorage) {
      return false;
    }
    final storage = ref.read(storageProvider);
    return storage is OwnedStorageReclamation &&
        (storage as OwnedStorageReclamation).supportsOwnedReclamation;
  }

  Future<void> reclaimOwnedStorage() {
    if (!canReclaimOwnedStorage) {
      return Future.error(
        StateError('independent storage maintenance unavailable'),
      );
    }
    final storage = ref.read(storageProvider);
    final lease = leaseIdentity();
    void check() {
      if (!ref.mounted ||
          !holdsIdentity(lease) ||
          !identical(storage, ref.read(storageProvider))) {
        throw StateError('storage maintenance session ended');
      }
    }

    return _withCompaction(
      () async {
        check();
        await (storage as OwnedStorageReclamation).reclaimOwnedStorage(
          force: true,
        );
        check();
      },
      blocksUnlock: true,
      ownedStorage: true,
    );
  }

  /// Compact the deniable container in place to reclaim dead padding (the
  /// log-structured store never shrinks on its own; only a repack does). The
  /// node + open store hold a `LOCK_EX`, so we tear the session down, compact
  /// off-isolate, then re-open via [unlock] while the originating session is
  /// still authorized, including on failure. An intervening lock/wipe/switch
  /// must not trigger a new unlock. Returns the on-disk sizes before/after.
  Future<({int before, int after})> compactStorage(String password) async {
    if (!canCompactStorage) {
      throw StateError('compaction is single-identity only');
    }
    return _compactKeeping(
      passwords: [Uint8List.fromList(utf8.encode(password))],
      reopenWith: password,
    );
  }

  /// Compact a container that holds SEVERAL identities, keeping every one on
  /// the roster.
  ///
  /// `compact_known` keeps exactly the spaces whose passwords it is given and
  /// drops the rest, which is why [compactStorage] refuses to run with one
  /// password on a multi-identity container: it would be a deletion wearing the
  /// name of maintenance. Give it every password and the same call becomes
  /// safe — so the restriction was never about compaction, only about how many
  /// passwords the screen had collected.
  ///
  /// The roster deduplicates: an identity reachable through two masters is
  /// listed once, and one master password that opens several subordinates is
  /// passed once. [reopenWith] is the password this device unlocks with
  /// afterwards, which is the one the person is already using.
  Future<({int before, int after})> compactStorageKeeping({
    required CompactionRoster roster,
    required String reopenWith,
  }) async {
    return _compactStorageKeeping(roster: roster, reopenWith: reopenWith);
  }

  Future<({int before, int after})> compactStorageKeepingWithProfile({
    required CompactionRoster roster,
    required String reopenWith,
    required CompactionProfileAuthorization profileAuthorization,
  }) {
    if (usesManagedStorage ||
        ref.read(profileStorageRouterOwnerProvider) == null ||
        compactionVisibleIdentities.isEmpty ||
        !profileAuthorization.isComplete ||
        !profileAuthorization.matchesInventory(compactionVisibleIdentities)) {
      throw StateError('complete current profile authority is required');
    }
    return _compactStorageKeeping(
      roster: roster,
      reopenWith: reopenWith,
      profileAuthorization: profileAuthorization,
    );
  }

  Future<({int before, int after})> _compactStorageKeeping({
    required CompactionRoster roster,
    required String reopenWith,
    CompactionProfileAuthorization? profileAuthorization,
  }) async {
    if (roster.length == 0) {
      throw StateError(
        'compaction with an empty roster would delete every '
        'identity in the container',
      );
    }
    // The guard lives HERE, not only in the dialog that collects: a caller that
    // gathered some passwords and stopped is asking for a deletion, whatever
    // its screen believed. The names come from a master's own roster, so this
    // is not a guess about what might be in the container — it is a list of
    // identities the app can see and the passwords cannot open.
    final missing = roster.uncovered;
    if (missing.isNotEmpty) {
      throw CompactionWouldDropIdentities(missing);
    }
    final passwords = roster.passwords();
    final credentials = roster.credentials();
    if (credentials.length != passwords.length ||
        credentials.any(
          (entry) =>
              entry.oldSpaceKeys.length != 64 ||
              entry.oldSpaceKeys.any((value) => value < 0 || value > 255),
        ) ||
        passwords.any(
          (bytes) => bytes.any((value) => value < 0 || value > 255),
        )) {
      throw StateError(
        'compaction requires a verified key map for every password',
      );
    }
    if ((profileAuthorization == null ||
            compactionAccessLocator is LegacyStorageLocator) &&
        !passwords.any((bytes) => listEquals(bytes, utf8.encode(reopenWith)))) {
      throw StateError('compaction must retain the reopen password');
    }
    return _compactKeeping(
      passwords: [for (final bytes in passwords) Uint8List.fromList(bytes)],
      reopenWith: reopenWith,
      // What each password opened before the repack — the only way back from
      // a roster that names its children by keys the repack has just changed.
      credentials: credentials,
      profileAuthorization: profileAuthorization,
    );
  }

  Future<void> _selectLegacyCompactionView(void Function() check) async {
    check();
    final router = ref.read(profileStorageRouterProvider);
    if (router != null && router.location is! LegacyStorageLocator) {
      // Hosted child views bypass the router. Once their session is confirmed
      // closed, select the shared source explicitly while keeping its master
      // access root for credential recovery and the later unlock.
      await _updateStorageRoute(
        () => router.select(const LegacyStorageLocator(), access: false),
      );
    }
    check();
  }

  /// Put the app into the state where passwords can be checked: session down,
  /// node stopped, container closed. Answers whether the container really let
  /// go of its lock.
  ///
  /// The screen that collects passwords cannot do this itself and must not try
  /// to work around it: a live session holds `LOCK_EX`, so every probe would
  /// answer "wrong password". One teardown, many probes, one compaction.
  ///
  /// Whoever calls this OWNS reopening. Cancel, an error, a closed dialog — all
  /// of them have to reach [cancelCompactionCollection], or the app sits torn
  /// down with no session and no explanation. An accepted preparation that
  /// cannot finish returns false. Rejection before admission throws.
  Future<bool> beginCompactionCollection() async {
    if (usesManagedStorage) {
      throw StateError('independent storage requires owned maintenance');
    }
    if (compactionVisibleIdentities.isNotEmpty &&
        ref.read(profileStorageRouterOwnerProvider) == null) {
      throw StateError('mixed compaction requires a profile owner');
    }
    // Hosted activation may still publish a new view while phase is ready.
    // It has no single-active view job, but retains this selection admission.
    final collecting = _compactionCollectionLease;
    if ((collecting != null && holdsIdentity(collecting)) ||
        _endingSessions != 0 ||
        _identitySelections != 0 ||
        _identityViewInFlight != null ||
        _identityEditInFlight != null ||
        _onboardingInFlight != null ||
        _wipeInFlight != null ||
        _compactionInFlight != null ||
        _compactionCollectionInFlight != null ||
        _compactionProbeInFlight != null ||
        _unlockInFlight) {
      throw StateError('container maintenance is already in progress');
    }
    final lease = leaseIdentity();
    _compactionCollectionLease = lease;
    bool current() => ref.mounted && holdsIdentity(lease);
    final finished = Completer<void>();
    // Teardown is itself maintenance, before the first password is checked.
    // A lock can invalidate it while an old node's disposal is still pending.
    _compactionCollectionInFlight = finished.future;
    try {
      state = state.copyWith(
        phase: AppPhase.preparingNode,
        preparingReason: PreparingReason.unlocking,
      );
      final sessionsReleased = await _boundedTeardown(
        'session teardown',
        _teardownSession,
      );
      if (!current()) return false;
      final nodesReleased = await _boundedTeardown(
        'node teardown',
        _teardownRealStack,
      );
      if (!current()) return false;
      if (!sessionsReleased ||
          !nodesReleased ||
          _retiringSessions.isNotEmpty ||
          _retiringStacks.isNotEmpty) {
        return false;
      }
      await _selectLegacyCompactionView(() {
        if (!current()) throw StateError('compaction collection ended');
      });
      final released = await _boundedTeardown(
        'store close',
        () => ref.read(storageProvider).close(),
      );
      return current() && released;
    } catch (_, stack) {
      if (current()) {
        errorJournal.record(
          kind: 'storage-compaction-entry',
          error: StateError('could not prepare compaction collection'),
          stack: stack,
          atMs: DateTime.now().millisecondsSinceEpoch,
        );
      }
      return false;
    } finally {
      _compactionCollectionInFlight = null;
      finished.complete();
    }
  }

  /// Undo [beginCompactionCollection] without compacting.
  ///
  /// The one path this exists for is the person changing their mind, which is
  /// the most likely outcome of a dialog that asks for several passwords. It
  /// must leave them exactly where they were.
  Future<void> cancelCompactionCollection(String reopenWith) async {
    final collecting = _compactionCollectionLease;
    final lease = collecting ?? leaseIdentity();
    // A dismissed route can leave its password check awaiting the worker. Its
    // finally owns closing that handle; reopening sooner would let it close
    // the recovered session instead.
    await _compactionCollectionInFlight;
    await _compactionProbeInFlight;
    if (!ref.mounted ||
        !identical(_compactionCollectionLease, collecting) ||
        !holdsIdentity(lease) ||
        state.phase != AppPhase.preparingNode) {
      return;
    }
    final owner = ref.read(profileStorageRouterOwnerProvider);
    if (owner != null && !owner.isAvailable) return;
    try {
      await _reopenAfterCompaction(reopenWith, lease);
    } finally {
      if (identical(_compactionCollectionLease, collecting)) {
        _compactionCollectionLease = null;
      }
    }
  }

  // Only this maintenance recovery may restore a hosted selection. Nothing is
  // persisted, and a lock invalidates the lifecycle before a new boot can use it.
  IdentityLease? _compactionReopenSelection;

  Future<void> _reopenAfterCompaction(
    String password,
    IdentityLease lease,
  ) async {
    if (!ref.mounted || !holdsIdentity(lease)) return;
    _compactionReopenSelection = lease;
    try {
      await unlock(password);
    } finally {
      if (identical(_compactionReopenSelection, lease)) {
        _compactionReopenSelection = null;
      }
    }
  }

  /// Restore an abandoned collection only while its original authorization is
  /// still current. A lock, wipe or identity switch must never become an
  /// automatic password-based unlock when a route disappears afterwards.
  Future<void> recoverCompactionCollection({
    required IdentityLease lease,
    required String reopenWith,
  }) async {
    await _compactionCollectionInFlight;
    await _compactionProbeInFlight;
    if (!ref.mounted ||
        !holdsIdentity(lease) ||
        state.phase != AppPhase.preparingNode) {
      return;
    }
    await cancelCompactionCollection(reopenWith);
  }

  Future<List<RosterEntry>?> _readRosterForCompaction(Storage storage) {
    if (storage is! RosterMaintenanceReader) {
      throw StateError('strict roster inspection unavailable');
    }
    return (storage as RosterMaintenanceReader).loadRosterForMaintenance();
  }

  /// What a password opens in this container — for the screen that collects
  /// them before a compaction.
  ///
  /// MUST be called with the store CLOSED. A live session holds the container
  /// under `LOCK_EX`, so this cannot verify a password while the app is running
  /// normally; the offer tears the session down once and probes inside that
  /// window. A live store or overlapping maintenance is refused before any
  /// open/close, rather than replacing its handle or reporting a wrong password.
  ///
  /// Returns what the container ACTUALLY knows. A node id is deliberately not
  /// among it: a space does not carry one (see [CompactionRoster]). What is
  /// here is what a person can recognise their identity by — the name it shows,
  /// and, for a master, the labels of everything that would come with it.
  Future<
    ({
      bool opened,
      bool isMaster,
      String? displayName,
      String? username,
      List<String> subordinates,
      Uint8List? spaceKeys,
      List<({String label, List<int> keys})> children,
    })
  >
  probeCompactionIdentity(String password) async {
    if (usesManagedStorage) {
      throw StateError('independent storage requires owned maintenance');
    }
    const closed = (
      opened: false,
      isMaster: false,
      displayName: null,
      username: null,
      subordinates: <String>[],
      spaceKeys: null,
      children: <({String label, List<int> keys})>[],
    );
    final storage = ref.read(storageProvider);
    if (_endingSessions != 0 ||
        _identityViewInFlight != null ||
        _identityEditInFlight != null ||
        _onboardingInFlight != null ||
        _compactionProbeInFlight != null ||
        _compactionCollectionInFlight != null ||
        _compactionInFlight != null ||
        _wipeInFlight != null ||
        _unlockInFlight ||
        storage.isOpen) {
      throw StateError('container must be idle and closed before a probe');
    }
    final lease = leaseIdentity();
    bool current() => ref.mounted && holdsIdentity(lease);
    final finished = Completer<void>();
    // Own the facade before the opener's first await, through its final close.
    // Invalidating the lease does not cancel an accepted native worker open.
    _compactionProbeInFlight = finished.future;
    final result = await () async {
      try {
        if (!await storage.open(password: password) || !current()) {
          return closed;
        }
        try {
          // A roster-bearing space is a master: unlocking it brings everything it
          // lists, which is the whole reason one password can cover several
          // identities.
          final roster = await _readRosterForCompaction(storage);
          if (!current()) return closed;
          final profile = await storage.loadProfile();
          if (!current()) return closed;
          final spaceKeys = await storage.exportSpaceKeys();
          if (!current()) return closed;
          return (
            opened: true,
            isMaster: roster != null,
            displayName: profile?.displayName,
            username: profile?.username,
            subordinates: <String>[
              for (final e in roster ?? const <RosterEntry>[])
                if (e.storageLocator is LegacyStorageLocator) e.label,
            ],
            // What this password opened. Compaction keeps SPACES, and the keys are
            // what say which space this was — so a master's list of children can be
            // ticked off against the passwords actually typed.
            spaceKeys: spaceKeys,
            // Only children in this shared container require their passwords.
            // Independently owned children are not copied or rekeyed here.
            children: [
              for (final e in roster ?? const <RosterEntry>[])
                if (e.storageLocator is LegacyStorageLocator)
                  (label: e.label, keys: e.spaceKeys),
            ],
          );
        } catch (_) {
          // A damaged record is not an identity we may claim to have found. Audit
          // XV-13: reading this as "not a master" once let a bind proceed on a
          // space nobody could read.
          return closed;
        }
      } finally {
        try {
          // Includes an opener that adopted a native handle and then failed
          // during preparation. Even a rejected late result must release it.
          await storage.close();
        } finally {
          _compactionProbeInFlight = null;
          finished.complete();
        }
      }
    }();
    // Closing is asynchronous too: lock/wipe can revoke even a fully read
    // result before the owned handle is finally released.
    return current() ? result : closed;
  }

  /// Probe exactly one selected enumerable owner without switching the active
  /// view, guessing other passwords, or creating missing files. Plaintext
  /// admission requires the separate affirmative action supplied by the UI.
  Future<
    ({
      Uint8List keys,
      String? name,
      List<({String label, List<int> keys})> children,
    })?
  >
  probeCompactionVisibleIdentity(
    ManagedStorageLocator identity, {
    String password = '',
    bool plaintextApproved = false,
  }) async {
    if (usesManagedStorage ||
        !compactionVisibleIdentities.contains(identity) ||
        (identity.protection == StorageProtection.unencrypted &&
            !plaintextApproved) ||
        (identity.protection == StorageProtection.encrypted &&
            password.isEmpty)) {
      throw StateError('explicit compaction owner admission is required');
    }
    final source = ref.read(storageProvider);
    if (_endingSessions != 0 ||
        _identitySelections != 0 ||
        _identityViewInFlight != null ||
        _identityEditInFlight != null ||
        _onboardingInFlight != null ||
        _compactionProbeInFlight != null ||
        _compactionCollectionInFlight != null ||
        _compactionInFlight != null ||
        _wipeInFlight != null ||
        _unlockInFlight ||
        source.isOpen) {
      throw StateError('container must be idle and closed before a probe');
    }
    final router = ref.read(profileStorageRouterProvider)!;
    final lease = leaseIdentity();
    bool current() => ref.mounted && holdsIdentity(lease);
    final finished = Completer<void>();
    _compactionProbeInFlight = finished.future;
    Storage? storage;
    Uint8List? keys;
    List<RosterEntry>? roster;
    var handedOff = false, closed = false;
    try {
      storage = ref.read(compactionVisibleStorageProvider)(
        router.profileDirectory,
        ManagedIdentityEntry.fromLocator(identity),
      );
      if (!await storage.open(password: password) || !current()) return null;
      roster = await _readRosterForCompaction(storage);
      if (!current()) return null;
      final profile = await storage.loadProfile();
      if (!current()) return null;
      keys = await storage.exportSpaceKeys();
      if (!current() || keys.length != 64) return null;
      // Close is part of admission. A late lock or a refused close cannot
      // return authority that another operation could use after its owner ends.
      await storage.close();
      closed = true;
      if (!current()) return null;
      final result = (
        keys: keys,
        name: profile?.username ?? profile?.displayName,
        children: [
          for (final child in roster ?? const <RosterEntry>[])
            if (child.storageLocator is LegacyStorageLocator)
              (label: child.label, keys: Uint8List.fromList(child.spaceKeys)),
        ],
      );
      handedOff = true;
      return result;
    } finally {
      try {
        if (!closed) await storage?.close();
      } finally {
        if (!handedOff && keys != null) wipeSecretBytes(keys);
        _releaseKeys(
          (roster ?? const <RosterEntry>[]).map((entry) => entry.spaceKeys),
        );
        _compactionProbeInFlight = null;
        finished.complete();
      }
    }
  }

  /// Put the space keys of a compacted container back into the rosters that
  /// name them.
  ///
  /// A repack writes its destination with a FRESH SALT — hidden-volume says so
  /// in `Container::repack`'s own documentation, and it is a defensive
  /// property worth keeping: forensics on a backup of the source finds no help
  /// in the result. What it also means is that the same password derives
  /// different space keys on the other side, so every stored reference to a
  /// space BY KEYS is stale the moment the rename lands. A master's roster is
  /// exactly such a reference: after a compaction that kept every identity,
  /// the master would open and none of its children would (report27 X27) —
  /// they stay reachable by their own passwords, but the master that names
  /// them stops working.
  ///
  /// During manual compaction [storageOverride] is an independent facade over
  /// the unpublished replacement. Every password is still in hand and the
  /// source remains unchanged under its native lock. [credentials] pairs each
  /// password with the keys it derived BEFORE repacking, identifying the roster
  /// label it belongs to. The default facade also supports explicit repair of
  /// a previously completed rewrite.
  ///
  /// Returns nonempty failure markers when repair is incomplete, never key
  /// prefixes. Every supplied hidden space carrying a roster is repaired,
  /// including decoy masters. Independently owned child references stay intact.
  /// References held outside this replacement require the full-profile worker
  /// used by compactStorageKeepingWithProfile; this helper cannot repair them.
  Future<List<String>> remapRostersAfterCompaction(
    List<({List<int> password, List<int> oldSpaceKeys})> credentials, {
    Storage? storageOverride,
  }) async {
    if (credentials.isEmpty) return const [];
    // Explicit overrides belong to an unpublished legacy replacement, even
    // if the currently selected root is independently owned. Without one,
    // credentials may never be tried against that independent root.
    if (storageOverride == null && usesManagedStorage) {
      throw StateError('independent storage requires owned maintenance');
    }
    final lease = leaseIdentity();
    void requireCurrentSession() {
      if (!ref.mounted || !holdsIdentity(lease)) {
        throw StateError('compaction session ended');
      }
    }

    final Storage storage =
        storageOverride ?? ref.read<Storage>(storageProvider);
    return remapCompactionRosters(
      storage,
      credentials,
      check: requireCurrentSession,
    );
  }

  Future<({int before, int after})> _compactKeeping({
    required List<Uint8List> passwords,
    required String reopenWith,
    List<({List<int> password, List<int> oldSpaceKeys})> credentials = const [],
    CompactionProfileAuthorization? profileAuthorization,
  }) async {
    // The collection/dialog owns its buffers and may discard them while native
    // preparation awaits. Retain one immutable-by-ownership snapshot through
    // staged repair, publication and recovery, including rejected admission.
    final copied = <({Uint8List password, Uint8List oldSpaceKeys})>[];
    CompactionProfileSnapshot? visible;
    try {
      visible = profileAuthorization?.snapshot();
      for (final entry in credentials) {
        copied.add((
          password: Uint8List.fromList(entry.password),
          oldSpaceKeys: Uint8List.fromList(entry.oldSpaceKeys),
        ));
      }
      return await _withCompaction(
        () => _compactKeepingOwned(
          passwords: passwords,
          reopenWith: reopenWith,
          credentials: copied,
          visible: visible,
        ),
        blocksUnlock: true,
        mixedProfile: visible != null,
      );
    } finally {
      for (final key in visible?.authorizations.values ?? const <Uint8List>[]) {
        wipeSecretBytes(key);
      }
      for (final bytes in passwords) {
        wipeSecretBytes(bytes);
      }
      for (final entry in copied) {
        wipeSecretBytes(entry.password);
        wipeSecretBytes(entry.oldSpaceKeys);
      }
    }
  }

  Future<void>? _compactionInFlight;
  // The dialog still owns recovery after its asynchronous preparation ends.
  IdentityLease? _compactionCollectionLease;
  Future<void>? _compactionCollectionInFlight;
  Future<void>? _compactionProbeInFlight;
  Future<List<String>>? _wipeInFlight;
  // Manual maintenance opens several spaces through the same facade. A new
  // unlock must not replace that handle; automatic compaction already runs
  // inside the ordinary _unlockInFlight guard.
  bool _manualCompactionBlocksUnlock = false;

  Future<T> _withCompaction<T>(
    Future<T> Function() run, {
    bool blocksUnlock = false,
    bool ownedStorage = false,
    bool mixedProfile = false,
  }) async {
    if (_setupRecovery != null) {
      throw StateError('identity setup is incomplete');
    }
    if (ownedStorage) {
      if (!canReclaimOwnedStorage) {
        throw StateError('independent storage maintenance unavailable');
      }
    } else if (usesManagedStorage ||
        (!mixedProfile &&
            (ref
                    .read(profileStorageRouterProvider)
                    ?.catalog
                    .identities
                    .isNotEmpty ??
                false))) {
      throw StateError('managed storage requires mode-aware maintenance');
    }
    // Hosted activation may still publish a new view while phase is ready.
    // It has no single-active view job, but retains this selection admission.
    if (_endingSessions != 0 ||
        _identitySelections != 0 ||
        _identityViewInFlight != null ||
        _identityEditInFlight != null ||
        _onboardingInFlight != null ||
        _wipeInFlight != null ||
        _compactionInFlight != null ||
        _compactionCollectionInFlight != null ||
        _compactionProbeInFlight != null) {
      throw StateError('container maintenance is already in progress');
    }
    if (blocksUnlock && _unlockInFlight) {
      throw StateError('container unlock is already in progress');
    }
    final finished = Completer<void>();
    final collecting = _compactionCollectionLease;
    _compactionInFlight = finished.future;
    _manualCompactionBlocksUnlock = blocksUnlock;
    try {
      return await run();
    } finally {
      if (identical(_compactionCollectionLease, collecting)) {
        _compactionCollectionLease = null;
      }
      _manualCompactionBlocksUnlock = false;
      _compactionInFlight = null;
      // This barrier describes quiescence, including a failed rewrite. Its
      // owner reports the error; a wipe must still proceed to deletion.
      finished.complete();
    }
  }

  /// Wait for accepted creation, identity edits and compaction before wipe.
  /// Forgetting a native Future does not cancel it: an opener can create the
  /// file, and a compactor can rename its replacement over the path afterwards.
  Future<void> waitForCompaction() async {
    // A boot can own native work before it has any published stack/session.
    // Join its complete unlock/rollback, not only the container opening.
    await _unlockSettled?.future;
    await _reopenInFlight;
    await _onboardingInFlight;
    await _identityEditInFlight;
    await _identityViewInFlight;
    await _compactionCollectionInFlight;
    await _compactionProbeInFlight;
    await _compactionInFlight;
  }

  Future<void> _compactLegacyWithAccess(
    String path,
    List<Uint8List> passwords, {
    required Future<void> Function(String) repairMetadata,
  }) async {
    final destination = File(path);
    final access = FileReplacementAccess.capture(destination);
    FileReplacementAccess? prepared;
    StorageAclReplacement? replacement;
    var published = false;
    try {
      await ref.read(preparedContainerCompactorProvider)(
        path,
        passwords,
        dylibPath: _hvDylibPath(),
        repairMetadata: (stagedPath) async {
          await repairMetadata(stagedPath);
          if (stagedPath != path) {
            prepared = access.prepareReplacement(destination, File(stagedPath));
            access.checkDestination(destination);
          }
        },
      );
      published = true;
    } finally {
      final ready = prepared;
      if (ready != null) {
        try {
          if (!access.checkPublished(
                destination,
                ready,
                (receipt) => replacement = receipt,
              ) &&
              published) {
            throw ManagedFsFailure(ManagedFsFailureKind.changed, path: path);
          }
        } catch (_) {
          if (published) rethrow;
        }
        if (replacement case final receipt?) {
          await rememberStorageAclReplacement(receipt);
        }
      }
    }
  }

  Future<({int before, int after})> _compactKeepingOwned({
    required List<Uint8List> passwords,
    required String reopenWith,
    required List<({List<int> password, List<int> oldSpaceKeys})> credentials,
    CompactionProfileSnapshot? visible,
  }) async {
    final mixedOwner = visible == null
        ? null
        : ref.read(profileStorageRouterOwnerProvider);
    if (visible != null && mixedOwner == null) {
      throw StateError('mixed compaction requires a profile owner');
    }
    final access = mixedOwner == null ? null : compactionAccessLocator;
    final lease = leaseIdentity();
    void requireCurrentSession() {
      if (!ref.mounted || !holdsIdentity(lease)) {
        throw StateError('compaction session ended');
      }
    }

    // This is the single-password path, not the already-probed collection.
    // Cached classification is insufficient when a roster was unreadable.
    if (credentials.isEmpty) {
      final storage = ref.read(storageProvider);
      if (!storage.isOpen) {
        throw StateError('compaction requires an open identity');
      }
      final roster = await _readRosterForCompaction(storage);
      try {
        requireCurrentSession();
        if (roster?.isNotEmpty == true) {
          throw StateError('compaction requires every known identity password');
        }
      } finally {
        _releaseKeys(
          (roster ?? const <RosterEntry>[]).map((entry) => entry.spaceKeys),
        );
      }
    }

    final path = ref.read(deniableBootProvider)!.storePath!;
    final before = await File(path).length();
    requireCurrentSession();
    Object? publicationFailure;
    ManagedLegacyCompactionResult? mixedResult;
    try {
      state = state.copyWith(
        phase: AppPhase.preparingNode,
        preparingReason: PreparingReason.unlocking,
      );
      final sessionsReleased = await _boundedTeardown(
        'session teardown',
        _teardownSession,
      );
      requireCurrentSession();
      final nodesReleased = await _boundedTeardown(
        'node teardown',
        _teardownRealStack,
      );
      requireCurrentSession();
      final sourceQuiet =
          sessionsReleased &&
          nodesReleased &&
          _retiringSessions.isEmpty &&
          _retiringStacks.isEmpty;
      if (sourceQuiet) await _selectLegacyCompactionView(requireCurrentSession);
      // Release the source lock before attempting publication.
      final released = await _boundedTeardown(
        'store close',
        () => ref.read(storageProvider).close(),
      );
      requireCurrentSession();
      if (!sourceQuiet) {
        throw StateError('identity sessions have not confirmed source release');
      }
      // `compact_known` opens the container under LOCK_EX and BLOCKS for it.
      // Starting it while our own handle is still open means waiting on a lock
      // only we could release — no progress, no CPU, no temp file, and a screen
      // that says "opening the store" until the app is killed. That is exactly
      // what a device reported. Refuse instead, and say why.
      if (!released) {
        throw StateError(
          'the container did not close in ${_teardownBudget.inSeconds}s, so '
          'compaction would wait forever on a lock we still hold',
        );
      }
      // The master password authorizes reopening the session, not keeping a
      // hidden space. Verify it against exactly that existing encrypted root
      // before preparing/rekeying the hidden source. Plaintext needs no secret;
      // its separate explicit consent is already in the visible authority.
      if (mixedOwner != null &&
          access is ManagedStorageLocator &&
          access.protection == StorageProtection.encrypted) {
        final root = ref.read(compactionVisibleStorageProvider)(
          mixedOwner.router.profileDirectory,
          ManagedIdentityEntry.fromLocator(access),
        );
        Uint8List? actual;
        try {
          if (!await root.open(password: reopenWith)) {
            throw StateError('compaction access credential refused');
          }
          requireCurrentSession();
          actual = await root.exportSpaceKeys();
          requireCurrentSession();
          if (!listEquals(actual, visible!.authorizations[access.id])) {
            throw StateError('compaction access credential refused');
          }
        } finally {
          try {
            await root.close();
          } finally {
            if (actual != null) wipeSecretBytes(actual);
          }
        }
        requireCurrentSession();
      }
      if (mixedOwner != null) {
        mixedResult = await mixedOwner.compactLegacy(
          legacyPath: path,
          authorizations: visible!.authorizations,
          credentials: credentials,
          plaintextApproved: visible.plaintextApproved,
          beforePublication: () async => requireCurrentSession(),
        );
      } else {
        await _compactLegacyWithAccess(
          path,
          passwords,
          repairMetadata: (stagedPath) async {
            requireCurrentSession();
            final staged = ref.read(compactionStagedStorageProvider)(
              stagedPath,
            );
            try {
              var stale = await remapRostersAfterCompaction(
                credentials,
                storageOverride: staged,
              );
              requireCurrentSession();
              if (stale.isNotEmpty) {
                // Retry metadata only. The replacement has not been published
                // and must never be copied/rekeyed again to recover this read.
                stale = await remapRostersAfterCompaction(
                  credentials,
                  storageOverride: staged,
                );
                requireCurrentSession();
              }
              if (stale.isNotEmpty) {
                throw const CompactionRosterRepairIncomplete();
              }
            } finally {
              // A close failure must refuse publication too. The native
              // publisher independently rejects any surviving staged handle.
              await staged.close();
            }
            // Returning grants publication. Lock/wipe/switch before this
            // point aborts the replacement, leaving original bytes intact.
            requireCurrentSession();
          },
        );
      }
      requireCurrentSession();
    } catch (error) {
      publicationFailure = error;
      if (mixedResult != null && error is! ManagedLegacyCompactionFailure) {
        throw ManagedLegacyCompactionFailure(
          ManagedWorkerFailureKind.backend,
          mayHaveApplied: true,
          recovery: mixedResult.recovery,
        );
      }
      rethrow;
    } finally {
      // A lock/wipe/switch can end the session while teardown or the native
      // rewrite is pending. Never turn that explicit boundary into a fresh
      // password-based unlock after the operation eventually returns.
      // The native rewrite and remap have settled. Release only the unlock
      // gate before the authorized recovery; the maintenance barrier still
      // covers that recovery, so wipe cannot pass an in-flight reopen.
      _manualCompactionBlocksUnlock = false;
      if (ref.mounted &&
          holdsIdentity(lease) &&
          (mixedOwner == null || mixedOwner.isAvailable)) {
        try {
          await _reopenAfterCompaction(reopenWith, lease);
          // unlock reports refusal through the lock screen, even when its
          // Future completes normally. An explicit lock belongs to a newer
          // lifecycle and does not turn a completed rewrite into a failure.
          if (ref.mounted &&
              !_supersededSince(lease.lifecycle) &&
              state.phase == AppPhase.locked &&
              state.unlockError) {
            if (publicationFailure == null) {
              // The published rewrite already verified this credential.
              state = state.copyWith();
            }
            throw const CompactionReopenIncomplete();
          }
        } catch (_, stack) {
          // Preserve any earlier publication failure or native warning.
          errorJournal.record(
            kind: 'storage-compaction-reopen',
            error: const CompactionReopenIncomplete(),
            stack: stack,
            atMs: DateTime.now().millisecondsSinceEpoch,
          );
          if (publicationFailure == null) {
            if (mixedOwner == null) {
              Error.throwWithStackTrace(
                const CompactionReopenIncomplete(),
                stack,
              );
            }
            throw ManagedLegacyCompactionFailure(
              ManagedWorkerFailureKind.backend,
              mayHaveApplied: true,
              recovery: mixedResult?.recovery,
            );
          }
        }
      }
    }
    final after = await File(path).length();
    // Remember the post-compaction size: the auto-compact trigger compares the
    // current size against it (bloat = mostly-dead padding grows the file a
    // multiple past the last-known-live size). Reopening and reading the size
    // both yield to lock and a subsequent unlock of a different space.
    if (ref.mounted && holdsIdentity(lease)) {
      try {
        await ref
            .read(storageProvider)
            .putSetting(_lastCompactSizeKey, '$after');
      } catch (_) {}
    }
    return (before: before, after: after);
  }

  /// How long any single teardown step gets before compaction stops waiting on
  /// it. Generous: these are real shutdowns, not formalities.
  static const Duration _teardownBudget = Duration(seconds: 15);

  /// Run a teardown step under a deadline; report whether it FINISHED.
  ///
  /// Every step here waits on something that can stop answering — messaging
  /// teardown quiesces its lanes and flushes the ratchet over IPC, the node
  /// stop crosses FFI, the store close waits on its worker. None of them had a
  /// bound, so one wedged step held the whole chain, and the caller with it.
  /// The result is reported rather than swallowed because for the store close
  /// it decides whether compaction may start at all.
  Future<bool> _boundedTeardown(
    String what,
    Future<void> Function() step,
  ) async {
    try {
      await step().timeout(_teardownBudget);
      return true;
    } on TimeoutException {
      devLog(
        () =>
            'xVeil[compact]: $what did not finish in '
            '${_teardownBudget.inSeconds}s — abandoned',
      );
      return false;
    } catch (e) {
      devLog(() => 'xVeil[compact]: $what failed: $e');
      return false;
    }
  }

  /// What the storage-maintenance UI needs in order to tell the user whether
  /// compacting is worth doing — the container's size, how much of it is dead
  /// padding, and whether that is enough to be worth mentioning unprompted.
  ///
  /// Null when there is nothing honest to say: no real container, compaction
  /// unavailable (multi-identity — see [canCompactStorage]), or a backing that
  /// cannot report slot occupancy. The UI must then show the size alone, NOT a
  /// reclaimable figure of zero.
  Future<StorageReclaim?> storageReclaim() async {
    // Same gate as the compact button: on a multi-identity container the ratio
    // both understates (sibling spaces' chunks are not "owned" by this one)
    // and describes something the user cannot act on anyway.
    if (!canCompactStorage) return null;
    final size = await containerSizeBytes();
    if (size == null) return null;
    final SlotUtilization? utilization;
    try {
      utilization = await ref.read(storageProvider).containerUtilization();
    } catch (_) {
      return null;
    }
    if (utilization == null) return null;
    return estimateStorageReclaim(
      sizeBytes: size,
      utilization: utilization,
      autoCompactEnabled: await autoCompactEnabled(),
    );
  }

  /// The container's kept hardening warning, or null when there is none.
  ///
  /// Reading it is also what KEEPS it: the container forgets at close, so the
  /// first read of a fresh record is what writes the durable copy. See
  /// `Storage.retainHardeningWarning`.
  Future<String?> containerHardeningWarning() async {
    try {
      return await ref.read(storageProvider).retainHardeningWarning();
    } catch (_) {
      // A readout, not a gate: a store that will not answer must not take the
      // settings screen down with it.
      return null;
    }
  }

  /// "I have shown this to the person" — clears both copies, or neither.
  ///
  /// Returns null on success and the failure text otherwise. It used to
  /// swallow everything, which turned a refused acknowledgement into a silent
  /// one: the caller believed the warning was dismissed and hid it, while the
  /// container still held the record nobody had accepted.
  Future<String?> acknowledgeHardeningWarning() async {
    try {
      await ref.read(storageProvider).acknowledgeHardeningWarning();
      return null;
    } catch (e) {
      return '$e';
    }
  }

  /// Turn a size + slot occupancy into the maintenance readout, and decide
  /// whether it deserves an unprompted nudge.
  ///
  /// Pure and static so the decision is testable on its own and there is ONE
  /// place that makes it — the screen renders [StorageReclaim.worthCompacting],
  /// it does not re-derive the rule from thresholds of its own.
  ///
  /// The thresholds are the ones auto-compaction ALREADY uses, deliberately:
  ///  * [_autoCompactMinBytes] — below it the padding is noise either way;
  ///  * [_autoCompactGrowthFactor] — auto-compaction fires once the file has
  ///    grown to N× its post-compaction (i.e. live) size, and a file that is
  ///    N× its live data is `1 - 1/N` dead. Measuring the dead share directly
  ///    is strictly better than comparing against a remembered size, and it
  ///    needs no bookkeeping to survive.
  ///
  /// [autoCompactEnabled] SUPPRESSES the nudge: with the opt-in on, the next
  /// unlock compacts by itself and there is nothing to ask the user for. The
  /// nudge exists for the default configuration — auto-compaction off, one
  /// identity, nobody watching the file grow.
  static StorageReclaim estimateStorageReclaim({
    required int sizeBytes,
    required SlotUtilization utilization,
    required bool autoCompactEnabled,
  }) {
    final dead = utilization.deadFraction;
    final reclaimable = (sizeBytes * dead).floor();
    final deadEnough = dead >= 1.0 - (1.0 / _autoCompactGrowthFactor);
    return StorageReclaim(
      sizeBytes: sizeBytes,
      reclaimableBytes: reclaimable < 0 ? 0 : reclaimable,
      deadFraction: dead,
      worthCompacting:
          !autoCompactEnabled &&
          sizeBytes >= _autoCompactMinBytes &&
          deadEnough,
    );
  }

  static const String _autoCompactKey = 'storage.autocompact.v1';
  static const String _autoCompactSetupRevision = 'storage.autoCompactSetup.v1';
  static const String _lastCompactSizeKey = 'storage.lastcompactsize.v1';

  /// Auto-compaction floor: below this on-disk size the padding overhead is
  /// noise — never worth an unlock-time repack.
  static const int _autoCompactMinBytes = 16 << 20;

  /// Trigger factor: compact when the container has grown this many times past
  /// the size it had right after the previous compaction (dead padding
  /// dominates long before 3× in practice — live data per commit is ≤ a few KB
  /// while every commit pads to a full 256 KiB bucket).
  static const int _autoCompactGrowthFactor = 3;

  bool _autoCompactRunning = false;

  /// Whether unlock-time auto-compaction is enabled (opt-in, default OFF).
  ///
  /// OFF by default DELIBERATELY: `compact_known` keeps only the spaces whose
  /// passwords are supplied, and a sibling deniable space added by password
  /// (no roster — [canCompactStorage] cannot see it BY DESIGN) would be
  /// silently destroyed. Enabling this is the user's attestation that no other
  /// hidden identity lives in this container — same contract as the manual
  /// compact button, made durable. Require a fresh confirmation for settings
  /// from versions that did not bind consent to the current setup.
  Future<bool> autoCompactEnabled() async {
    try {
      final revision = await _automaticCompactionRevision(
        ref.read(storageProvider),
        ProfilePreferencesLifetime.current(),
      );
      return revision != null;
    } catch (_) {
      return false;
    }
  }

  Future<String?> _automaticCompactionRevision(
    Storage storage,
    ProfilePreferencesLifetime preferences,
  ) async {
    final consent = await storage.getSetting(_autoCompactKey);
    if (consent == null || !consent.startsWith('v2:')) return null;
    final revision = await preferences.readPersistedString(
      _autoCompactSetupRevision,
    );
    return revision != null && consent == 'v2:$revision' ? revision : null;
  }

  Future<void> setAutoCompactEnabled(bool enabled) async {
    final storage = ref.read(storageProvider);
    if (!enabled) {
      await storage.putSetting(_autoCompactKey, '0');
      return;
    }
    final lease = leaseIdentity();
    final prefs = await ref.read(prefsProvider.future);
    if (!ref.mounted || !holdsIdentity(lease)) return;
    var revision = prefs.getString(_autoCompactSetupRevision);
    if (revision == null) {
      revision = const Uuid().v4();
      if (!await prefs.setString(_autoCompactSetupRevision, revision)) {
        throw StateError('could not save automatic compaction consent');
      }
    }
    if (!ref.mounted ||
        !holdsIdentity(lease) ||
        !identical(storage, ref.read(storageProvider)) ||
        prefs.getString(_autoCompactSetupRevision) != revision) {
      return;
    }
    await storage.putSetting(_autoCompactKey, 'v2:$revision');
  }

  /// One-time pref: the identities already in this container have had their
  /// stale attestation cleared. Kept OUTSIDE the container on purpose — the
  /// alternative is an extra keys-open on every master unlock to read a flag
  /// that answers the same thing forever.
  static const String _autoCompactSweptPref = 'storage.autocompact.swept.v1';

  /// Take the auto-compaction attestation back from every identity under a
  /// master, once.
  ///
  /// The setting means "this container holds only me" — true when the person
  /// gave it, and false the moment a second space appeared. They have no way to
  /// notice: adding an identity says nothing about a storage switch they set
  /// months ago. And it is not idle: unlocking a CHILD with its own password
  /// gives a lone-space session, where auto-compaction would fire and keep only
  /// that child — destroying the master and every sibling.
  ///
  /// New identities are revoked as they are added; this is for the containers
  /// that already exist.
  Future<void> _sweepAutoCompactUnderMaster(List<RosterEntry> roster) async {
    final gen = _lifecycle;
    try {
      // Keyed by the container, not by the install: a second container is a
      // second set of identities, and one sweep must not answer for both.
      final key =
          '$_autoCompactSweptPref:'
          '${ref.read(deniableBootProvider)?.storePath ?? ''}';
      final prefs = await ref.read(prefsProvider.future);
      if (!ref.mounted || _supersededSince(gen)) return;
      if (prefs.getBool(key) ?? false) return;
      final unsettled = await revokeAutoCompactAcross(roster);
      if (!ref.mounted || _supersededSince(gen)) return;
      if (unsettled.isNotEmpty) {
        // NOT marked. A migration that skipped a space is not a migration that
        // ran: marking it here would make the next unlock skip the retry, and
        // the space that was missed is exactly the one that can still compact
        // its siblings away. Left unmarked, the next master unlock tries again
        // — which costs a few keys-opens once the transient reason is gone.
        devLog(
          () =>
              'xVeil[storage]: auto-compact sweep incomplete, will retry — '
              '${unsettled.join(", ")}',
        );
        return;
      }
      await prefs.setBool(key, true);
    } catch (e) {
      devLog(() => 'xVeil[storage]: auto-compact sweep skipped: $e');
    }
  }

  /// Clear the auto-compaction attestation in each of [spaces].
  ///
  /// Opened by KEYS, so no password derivation is paid and nothing has to be
  /// asked. The value written is the DEFAULT — a space saying "auto-compaction
  /// off" says nothing a fresh container does not, which is what keeps this out
  /// of the deniability story. Written only when it is not already off, so a
  /// container that has nothing to revoke is not rewritten for it.
  ///
  /// One space that will not open must not fail the identity operation around
  /// it — but it must not pass for a revoked one either. The labels it could
  /// NOT settle come back, so a caller that records a migration as finished
  /// can tell whether it actually finished. The container must be CLOSED on
  /// entry; it is closed on the way out.
  Future<List<String>> revokeAutoCompactAcross(
    Iterable<RosterEntry> spaces,
  ) async {
    final gen = _lifecycle;
    bool current() => ref.mounted && !_supersededSince(gen);
    final legacy = [
      for (final entry in spaces)
        if (entry.storageLocator is LegacyStorageLocator) entry,
    ];
    if (legacy.isEmpty) return [];
    final router = ref.read(profileStorageRouterProvider);
    if (router != null && router.location is! LegacyStorageLocator) {
      await _updateStorageRoute(
        () => router.select(const LegacyStorageLocator(), access: false),
      );
      if (!current()) return [for (final entry in legacy) entry.label];
    }
    final storage = ref.read(storageProvider);
    final unsettled = <String>[];
    for (final entry in legacy) {
      // Only legacy spaces share this container and its keep-known-spaces
      // attestation. Managed identities own separate files; do not try their
      // keys in the hidden container or change their independent policy.
      if (entry.storageLocator is ManagedStorageLocator) continue;
      if (!current()) {
        unsettled.add(entry.label);
        continue;
      }
      try {
        final opened = await storage.openWithKeys(entry.spaceKeys);
        if (!opened || !current()) {
          // Neither an unopened space nor a cancelled open is a confirmed
          // revocation. An accepted late opener is still closed in finally.
          unsettled.add(entry.label);
          continue;
        }
        final enabled = await storage.getSetting(_autoCompactKey);
        if (!current()) {
          unsettled.add(entry.label);
          continue;
        }
        if (enabled == '1' || enabled?.startsWith('v2:') == true) {
          await storage.putSetting(_autoCompactKey, '0');
          if (!current()) {
            unsettled.add(entry.label);
            continue;
          }
          devLog(
            () =>
                'xVeil[storage]: auto-compact revoked in "${entry.label}" — '
                'this container holds more than one identity',
          );
        }
      } catch (e) {
        unsettled.add(entry.label);
        devLog(() => 'xVeil[storage]: auto-compact revoke failed: $e');
      } finally {
        try {
          await storage.close();
        } catch (_) {}
      }
    }
    return unsettled;
  }

  // ── The compaction OFFER: when to interrupt, and how much is worth it ──────
  //
  // Distinct from auto-compaction above. Auto-compaction acts without asking
  // and therefore may only run where nothing can be lost; the offer asks, so it
  // can be the default. Its two knobs and its "don't ask again yet" mark live
  // in the container beside everything else the identity owns.

  static const String _offerPolicyKey = 'storage.compact.offer.policy.v1';
  static const String _offerEnabledKey = 'storage.compact.offer.enabled.v1';
  static const String _offerPeriodDaysKey = 'storage.compact.offer.days.v1';
  static const String _offerThresholdKey = 'storage.compact.offer.bytes.v1';
  static const String _offerLastShownKey = 'storage.compact.offer.shown.v1';

  /// The person's two knobs, with the defaults they asked for: every 3 days,
  /// and only when a gigabyte or more would come back.
  Future<CompactionOfferSettings> compactionOfferSettings() async {
    try {
      final storage = ref.read(storageProvider);
      final policy = await storage.getSetting(_offerPolicyKey);
      if (policy != null) {
        final fields = jsonDecode(policy);
        if (fields case {
          'enabled': final bool enabled,
          'days': final int days,
          'bytes': final int bytes,
        } when days > 0 && bytes > 0) {
          return CompactionOfferSettings(
            enabled: enabled,
            period: Duration(days: days),
            thresholdBytes: bytes,
          );
        }
      }
      // Read settings saved by earlier versions until the first policy save.
      final enabled = await storage.getSetting(_offerEnabledKey);
      final days = int.tryParse(
        await storage.getSetting(_offerPeriodDaysKey) ?? '',
      );
      final bytes = int.tryParse(
        await storage.getSetting(_offerThresholdKey) ?? '',
      );
      return CompactionOfferSettings(
        // Absent means default-on: the offer exists for the person who never
        // opens these settings at all.
        enabled: enabled != '0',
        period: days != null && days > 0
            ? Duration(days: days)
            : CompactionOfferSettings.defaultPeriod,
        thresholdBytes: bytes != null && bytes > 0
            ? bytes
            : CompactionOfferSettings.defaultThresholdBytes,
      );
    } catch (_) {
      // Store not open yet — the defaults are the honest answer, not silence.
      return const CompactionOfferSettings();
    }
  }

  Future<void> setCompactionOfferSettings(
    CompactionOfferSettings settings,
  ) async {
    final storage = ref.read(storageProvider);
    // A single accepted write pins the whole policy to the open space.
    await storage.putSetting(
      _offerPolicyKey,
      jsonEncode({
        'enabled': settings.enabled,
        'days': settings.period.inDays < 1 ? 1 : settings.period.inDays,
        'bytes': settings.thresholdBytes > 0
            ? settings.thresholdBytes
            : CompactionOfferSettings.defaultThresholdBytes,
      }),
    );
  }

  Future<BootSessionClock?> _compactionOfferBootClock() async {
    try {
      return await ref.read(compactionOfferBootClockProvider.future);
    } catch (_) {
      return null;
    }
  }

  /// Remember that the offer was SHOWN — not that compaction ran.
  ///
  /// Declining is an answer. Timing the next offer from the moment of asking is
  /// what makes the period mean "don't pester me", which is what it is for.
  Future<void> noteCompactionOffered({DateTime? at}) async {
    final lease = leaseIdentity();
    final wall = (at ?? DateTime.now()).millisecondsSinceEpoch;
    try {
      final storage = ref.read(storageProvider);
      final boot = await _compactionOfferBootClock();
      if (!holdsIdentity(lease) ||
          !identical(storage, ref.read(storageProvider))) {
        return;
      }
      final stamp = BootElapsedStamp.observe(boot, wall);
      // One atomic setting write; a second write after the await could land
      // in a different identity or leave mismatched clock evidence.
      await storage.putSetting(
        _offerLastShownKey,
        stamp == null
            ? '$wall'
            : jsonEncode({'wall': wall, 'elapsed': stamp.toJson()}),
      );
    } catch (_) {
      /* an unrecorded offer asks again sooner; it never asks less */
    }
  }

  /// Whether to offer compaction now, and the figures the offer may quote.
  ///
  /// Unlike [storageReclaim], this does NOT go silent on a container holding
  /// several identities. Silence was right for the old readout — it could only
  /// overstate there, and the button it belonged to was unavailable anyway —
  /// but the offer exists precisely to gather every identity's password, so
  /// refusing to speak until there is only one would refuse the case it is for.
  ///
  /// The honesty lives in the estimate instead: it carries how many identities
  /// it counted against how many the container is known to hold, and answers
  /// `isExact` only when they match. A screen may quote a number when it has
  /// one and say "at least" when it does not.
  ///
  /// Live bytes come from the slot RATIO rather than a chunk count, so nothing
  /// here has to know the container's chunk size — a constant that lives in
  /// Rust and would drift the day it changed.
  Future<({CompactionOfferVerdict verdict, CompactionEstimate estimate})?>
  compactionOffer({DateTime? now}) async {
    // This offer is for the legacy shared hidden container. Independently
    // owned storage has its own reclamation route and policy. Its reported
    // size includes external blobs, while the utilization below would refer
    // only to the content store. Moreover a full blob inventory holds the
    // storage worker for its entire walk; never trigger it on unlock for an
    // estimate which cannot be used or displayed on this storage type.
    if (usesManagedStorage) return null;
    final lease = leaseIdentity();
    final storage = ref.read(storageProvider);
    bool current() =>
        holdsIdentity(lease) && identical(storage, ref.read(storageProvider));
    final size = await containerSizeBytes();
    if (size == null || !current()) return null;
    final SlotUtilization? utilization;
    try {
      utilization = await storage.containerUtilization();
    } catch (_) {
      return null;
    }
    if (utilization == null || !current()) return null;
    final estimate = CompactionEstimate(
      fileBytes: size,
      liveBytes: (size * utilization.liveFraction).round(),
      identitiesCounted: 1,
      // A lone space is one identity and we have just counted it. Under a
      // master the roster says how many there are; without it the count is
      // unknown, which `isExact` reports as "not exact" rather than guessing.
      identitiesKnown: _masterKeys == null ? 1 : (_pendingRoster?.length ?? 0),
    );
    final settings = await compactionOfferSettings();
    if (!current()) return null;
    final observation = await _lastCompactionOfferObservation(storage);
    if (!current()) return null;
    final boot = await _compactionOfferBootClock();
    if (!current()) return null;
    return (
      verdict: compactionOfferVerdict(
        estimate: estimate,
        settings: settings,
        now: now ?? DateTime.now(),
        lastOfferedAt: observation?.wall,
        lastOfferedAge: observation?.elapsed?.age(
          boot,
          observation.wall.millisecondsSinceEpoch,
        ),
      ),
      estimate: estimate,
    );
  }

  Future<({DateTime wall, BootElapsedStamp? elapsed})?>
  _lastCompactionOfferObservation(Storage storage) async {
    try {
      final raw = await storage.getSetting(_offerLastShownKey);
      if (raw == null) return null;
      // Legacy versions stored only the display/calendar timestamp.
      final legacyMs = int.tryParse(raw);
      if (legacyMs != null) {
        return (
          wall: DateTime.fromMillisecondsSinceEpoch(legacyMs),
          elapsed: null,
        );
      }
      final json = jsonDecode(raw);
      if (json is! Map || json['wall'] is! int) return null;
      return (
        wall: DateTime.fromMillisecondsSinceEpoch(json['wall'] as int),
        elapsed: BootElapsedStamp.parse(json['elapsed']),
      );
    } catch (_) {
      return null;
    }
  }

  Future<DateTime?> lastCompactionOfferAt() async {
    try {
      return (await _lastCompactionOfferObservation(
        ref.read(storageProvider),
      ))?.wall;
    } catch (_) {
      return null;
    }
  }

  Future<bool> leanStoragePaddingEnabled() async {
    try {
      final prefs = await ref.read(prefsProvider.future);
      return prefs.getBool(kStorageLeanPaddingPref) ??
          kStorageLeanPaddingDefault;
    } catch (_) {
      return kStorageLeanPaddingDefault;
    }
  }

  Future<void> setLeanStoragePaddingEnabled(bool enabled) async {
    final prefs = await ref.read(prefsProvider.future);
    await prefs.setBool(kStorageLeanPaddingPref, enabled);
  }

  Future<bool> _isStandaloneCompactionSpace(Storage storage) async {
    final roster = await _readRosterForCompaction(storage);
    if (roster != null && roster.isNotEmpty) {
      _releaseKeys(roster.map((entry) => entry.spaceKeys));
      return false;
    }
    return !masterSetupIsPending(
          await storage.getSetting(kPendingMasterSetupSetting),
        ) &&
        !identitySetupIsPending(
          await storage.getSetting(kPendingIdentitySetupSetting),
        ) &&
        (await storage.getSetting(kPendingIdentityErase))?.isNotEmpty != true;
  }

  /// Automatic compaction runs before booting the node.
  /// This matters for badly bloated containers: boot reads node/messaging state
  /// and can spend minutes in [AppPhase.preparingNode], so a post-ready compact
  /// never gets a chance to fire. Only runs for single-identity spaces with the
  /// existing opt-in setting enabled. Returns whether the caller still needs
  /// to validate the view after a failed rewrite or reopen.
  Future<bool> _maybeAutoCompactBeforeSession(String password) async {
    if (_autoCompactRunning ||
        _compactionInFlight != null ||
        _wipeInFlight != null ||
        !canCompactStorage) {
      return false;
    }
    final lease = leaseIdentity();
    bool current() => ref.mounted && holdsIdentity(lease);
    final storage = ref.read(storageProvider);
    final path = ref.read(deniableBootProvider)?.storePath;
    if (path == null) return false;
    var reopenedViewNeedsValidation = false;
    try {
      final preferences = ProfilePreferencesLifetime.current();
      final revision = await _automaticCompactionRevision(storage, preferences);
      if (revision == null || !current()) return false;
      final size = await File(path).length();
      if (!current() || size < _autoCompactMinBytes) return false;
      final lastRaw = await storage.getSetting(_lastCompactSizeKey);
      if (!current()) return false;
      final last = int.tryParse(lastRaw ?? '') ?? 0;
      if (last > 0 && size < last * _autoCompactGrowthFactor) return false;
      await _withCompaction(() async {
        _autoCompactRunning = true;
        try {
          if (!await _isStandaloneCompactionSpace(storage) || !current()) {
            return;
          }
          devLog(
            () =>
                'xVeil[storage]: pre-session auto-compact triggered '
                '(size=$size, lastCompacted=$last)',
          );
          reopenedViewNeedsValidation = true;
          await storage.close(); // release LOCK_EX before compact_known.
          if (!current()) return;
          final secret = Uint8List.fromList(utf8.encode(password));
          try {
            await _compactLegacyWithAccess(
              path,
              [secret],
              repairMetadata: (stagedPath) async {
                if (!current()) {
                  throw StateError('automatic compaction session ended');
                }
                // Preparation holds the source lock. The staged file reflects
                // any consent or roster change made before it acquired that
                // lock, even when the external setup revision did not change.
                final staged = ref.read(compactionStagedStorageProvider)(
                  stagedPath,
                );
                try {
                  if (!await staged.open(password: password) ||
                      await staged.getSetting(_autoCompactKey) !=
                          'v2:$revision' ||
                      !await _isStandaloneCompactionSpace(staged)) {
                    throw StateError('automatic compaction consent expired');
                  }
                } finally {
                  await staged.close();
                }
                final stillAccepted =
                    await preferences.readPersistedString(
                      _autoCompactSetupRevision,
                    ) ==
                    revision;
                if (!current() || !stillAccepted) {
                  throw StateError('automatic compaction consent expired');
                }
              },
            );
          } finally {
            wipeSecretBytes(secret);
          }
          if (!current()) return;
          final reopened = await storage.open(password: password);
          if (!current()) {
            await storage.close();
            return;
          }
          if (!reopened) {
            throw StateError('container did not reopen after compaction');
          }
          if (!await _isStandaloneCompactionSpace(storage) || !current()) {
            return;
          }
          reopenedViewNeedsValidation = false;
          final after = await File(path).length();
          if (!current()) return;
          await storage.putSetting(_lastCompactSizeKey, '$after');
          devLog(
            () =>
                'xVeil[storage]: pre-session auto-compact done $size -> $after',
          );
        } catch (e) {
          devLog(() => 'xVeil[storage]: pre-session auto-compact failed: $e');
          if (current() && !storage.isOpen) {
            try {
              await storage.open(password: password);
              if (!current()) await storage.close();
            } catch (_) {}
          }
        } finally {
          _autoCompactRunning = false;
        }
      });
    } catch (e) {
      devLog(() => 'xVeil[storage]: pre-session auto-compact failed: $e');
    }
    return reopenedViewNeedsValidation;
  }

  /// Path the compaction worker isolate dlopens the hidden-volume native lib
  /// from (a fresh isolate doesn't inherit the main isolate's loaded image). By
  /// soname on Android; the first existing bundle candidate on desktop.
  String? _hvDylibPath() {
    if (Platform.isAndroid) return nativeLibFileName('hidden_volume_ffi');
    for (final p in nativeLibCandidates('hidden_volume_ffi')) {
      if (File(p).existsSync()) return p;
    }
    return null;
  }

  /// All-online mode: open the container as one multi-space, boot every
  /// identity's node + messaging pipeline at once, and show the first identity.
  /// Switching later just re-points the view — no node goes offline.
  Future<void> _enterAllOnline(
    List<RosterEntry> roster,
    DeniableBootConfig boot,
  ) async {
    // Taken before the first await — see [_lifecycle].
    final gen = _lifecycle;
    // Still part of the unlock from the user's view (opening + booting all).
    state = state.copyWith(
      phase: AppPhase.preparingNode,
      preparingReason: PreparingReason.unlocking,
    );
    final leanPadding = await leanStoragePaddingEnabled();
    if (!ref.mounted || _supersededSince(gen)) return;
    await _drainRetiringSessions();
    if (!ref.mounted || _supersededSince(gen)) return;
    final session = ref.read(sessionBuilderProvider)(
      storePath: boot.storePath!,
      runtimeDir: boot.runtimeDir!,
      listenPort: boot.listenPort,
      // A BUILDER, not the finished list. Each identity in the session resolves
      // its own answer from its own space and gets its own list built from it;
      // handing one list down was what made two identities in one container
      // unable to disagree.
      peersFor: boot.peersFor,
      // Boot every always-online node with the SAME network/routing config the
      // single-identity path uses — otherwise these nodes start with no obfs4
      // PSK (cannot join the production network) and no
      // traffic routing.
      obfs4Psk: boot.obfs4Psk,
      udpReflectors: boot.udpReflectors,
      // Never propagate the previous single identity’s opt-in to a roster.
      lazyMining: false,
      proxy: ref.read(effectiveProxyRoutingProvider),
      paddingPreset: leanPadding
          ? hv.PaddingPreset.none
          : hv.PaddingPreset.bucket256KiB,
    );
    // The session OWNS every node it boots and the container's shared lock, and
    // nothing else can reach it until it is published. So everything between
    // "constructed" and "published" has to hand it back on failure (audit
    // XV-06): a throw in `bootAll` or in the foreground-service call used to
    // leave booted nodes running and the lock held, with the only reference to
    // them going out of scope — unreachable for cleanup, and the next unlock
    // then failed on the lock it could no longer release.
    _retiringSessions.add(session); // Own an unpublished boot before its await.
    try {
      await session.bootAll(roster);
      await ref
          .read(backgroundNodeProvider.notifier)
          .applyIfNodeUp(nodeUp: true);
    } catch (_) {
      // Best-effort: a teardown failure must not mask the original error, and
      // the original is what the caller needs to see.
      try {
        await _disposeTrackedSession(session);
      } catch (_) {}
      rethrow;
    }
    // ...and only once it is still WANTED. A lock during `bootAll` — the window
    // is every identity's node coming up — read an empty [sessionProvider],
    // found nothing to dispose and returned; publishing here would then hand a
    // locked app a session with every node running and the container's shared
    // lock held, unreachable for cleanup until the process dies (audit H-06).
    if (_supersededSince(gen)) {
      devLog(
        () =>
            'xVeil[all-online]: locked while booting — disposing the session '
            'instead of publishing it',
      );
      try {
        await _disposeTrackedSession(session);
      } catch (e) {
        devLog(() => 'xVeil[all-online]: rollback disposeAll failed: $e');
      }
      return;
    }
    // Published only once it is whole. From here `disposeAll` is reachable
    // through the provider, so lock/teardown can find it.
    ref.read(sessionProvider.notifier).state = session;
    _retiringSessions.remove(session); // The published provider now owns it.
    final restore = _compactionReopenSelection;
    final selected =
        restore != null &&
            restore.lifecycle == gen &&
            roster.any((entry) => entry.label == restore.label)
        ? restore.label!
        : roster.first.label;
    await _activateOnline(selected, [for (final e in roster) e.label]);
  }

  /// Point the providers (active storage/messaging via [activeIdentityProvider],
  /// transport/invite via [realStackProvider]) at a hosted identity and surface
  /// it. Used on entry and on every all-online switch — no teardown.
  /// Stop the microphone, the camera and whatever is playing out loud.
  ///
  /// These four controllers are GLOBAL providers: a lock does not dispose them
  /// and a switch does not rebuild them. So a voice note went on playing over
  /// the lock screen, a clip whose bytes were still loading began playing
  /// under the NEXT identity, and a recorder held the microphone — or the
  /// camera — across both (report17 XV17-M5).
  ///
  /// Synchronous, and called before anything is awaited, for the same reason
  /// the lifecycle generation is ended first: what must not happen is a
  /// capture that starts after the person has locked.
  void _stopMediaCapture() {
    unawaited(
      CaptureResourceLifetime.current().stopForPrivacy().catchError(
        (Object _) => devLog(() => 'attachment privacy cleanup incomplete'),
      ),
    );
    ref.read(playbackCoordinatorProvider).stopForPrivacy();
    ref.read(voicePlayControllerProvider.notifier).stopForPrivacy();
    ref.read(vnotePlayControllerProvider.notifier).stopForPrivacy();
    ref.read(voiceRecordControllerProvider.notifier).stopForPrivacy();
    ref.read(vnoteRecordControllerProvider.notifier).stopForPrivacy();
  }

  /// Retire the current notification routes and ask the OS to clear the alerts.
  Future<bool> _dropPostedNotifications() async {
    // Revoke local routes before waiting. A superseded switch can get its OS
    // reply after another identity has already registered new notifications.
    ref.read(opaqueNotificationPayloadsProvider).clear();
    ref.read(notificationOwnersProvider).clear();
    try {
      // The service still owns any late native clear and orders new posts
      // behind it. The OS response must not block a lock or identity switch.
      await ref.read(notificationServiceProvider).cancelAllConfirmed();
      return true;
    } catch (error, stack) {
      errorJournal.record(
        kind: 'notification-clear-incomplete',
        error: error is TimeoutException
            ? TimeoutException(
                'Notification cleanup did not finish',
                error.duration,
              )
            : StateError('Notification cleanup failed'),
        stack: stack,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      return false;
    }
  }

  Future<void> _activateOnline(
    String label,
    List<String> identities, {
    bool keepCurrentOnProfileFailure = false,
  }) async {
    final gen = _lifecycle;
    final activation = ++_activation;
    final session = ref.read(sessionProvider);
    if (session == null) return;
    bool isCurrent() =>
        ref.mounted &&
        !_supersededSince(gen) &&
        activation == _activation &&
        identical(ref.read(sessionProvider), session);

    _stopMediaCapture();
    // Read through the target's hosted handle while the old screen and its
    // services still point at the same identity.
    final storage = session.storageFor(label);
    final stack = session.stackFor(label);
    final UserProfile? loaded;
    try {
      loaded = await storage?.loadProfile();
    } catch (error, stackTrace) {
      if (!isCurrent()) return;
      if (keepCurrentOnProfileFailure) {
        final damaged = error is CorruptIdentityRecord;
        final message = damaged
            ? 'Identity profile is damaged'
            : 'Identity profile read failed';
        final code = error is FileSystemException
            ? error.osError?.errorCode
            : null;
        errorJournal.record(
          kind: 'identity-selection',
          error: code == null
              ? StateError(message)
              : FileSystemException(
                  message,
                  null,
                  OSError('read failed', code),
                ),
          stack: stackTrace,
          atMs: DateTime.now().millisecondsSinceEpoch,
        );
        state = state.copyWith(
          identitySelectionFailure: damaged
              ? IdentitySelectionFailure.damagedProfile
              : IdentitySelectionFailure.unreadableProfile,
        );
        return;
      }
      if (error is! CorruptIdentityRecord) rethrow;
      await _haltOnDamagedIdentity(error, stackTrace);
      return;
    }
    if (!isCurrent()) return;
    final profile = loaded ?? _profileOfSpaceWithNoRecord();
    final nodeId =
        stack?.myInvite.nodeId ??
        await ref.read(fallbackVeilTransportProvider).nodeId();
    if (!isCurrent()) return;
    await _dropPostedNotifications();
    if (!isCurrent()) return;

    // A call may have acquired the shared media slot during profile I/O.
    // Keep its owning scope alive until teardown finishes.
    if (_activeLabel != null && ref.read(callSlotProvider).owner != null) {
      return;
    }

    // Publish the prepared view without yielding between its service routes
    // and the identity displayed on screen.
    _activeLabel = label;
    ref.read(activeIdentityProvider.notifier).state = label;
    final bootFailure = session.bootFailureFor(label);
    // A refusal from the descriptor ceiling is the one boot failure whose
    // remedy belongs to the user rather than to the node, so it is said in
    // those terms instead of as an opaque errno from inside the transport.
    final exhausted = bootFailure == null
        ? null
        : describeDescriptorExhaustion(bootFailure);
    ref.read(nodeBootStateProvider.notifier).state = bootFailure == null
        ? null
        : NodeStatus(
            phase: NodePhase.error,
            message: exhausted == null
                ? 'node failed to start: $bootFailure'
                : 'node failed to start: $exhausted',
            identityMaterialUnavailable:
                bootFailure is IdentityMaterialUnavailable ||
                bootFailure is SovereignRestoreRefused,
          );
    ref.read(nodeRuntimeFailureProvider.notifier).state =
        bootFailure is RuntimeDirNotPrivate ? bootFailure : null;
    ref.read(realStackProvider.notifier).state = stack;
    final seedsAnswer = session.usesBundledSeeds(label);
    if (seedsAnswer != null &&
        ref.read(bundledSeedsChoiceProvider) != seedsAnswer) {
      ref.read(bundledSeedsChoiceProvider.notifier).state = seedsAnswer;
    }
    // Internal session setup can take a lease before its caller returns.
    for (final owner in [_identityEditOwner, _identityViewOwner]) {
      if (owner != null && owner.current()) owner.viewReadable = true;
    }
    _restoreAccessVerifier();
    state = AppState(
      AppPhase.ready,
      identity: Identity(
        nodeId: nodeId,
        displayName: profile.displayName,
        username: profile.username,
      ),
      identities: identities,
      activeIdentity: label,
    );
  }

  /// Master mode: open the chosen identity (by its stored keys) and enter its
  /// session. The active identity is the single open space; switching later is
  /// close-this-then-open-next (the exclusive lock allows only one at a time).
  Future<void> pickIdentity(String label) => _selectIdentity(label);

  bool get _selectionBlocked =>
      _setupRecovery != null ||
      state.phase == AppPhase.identityEraseRecovery ||
      _endingSessions != 0 ||
      _wipeInFlight != null ||
      _onboardingInFlight != null ||
      _unlockInFlight ||
      _compactionInFlight != null ||
      _compactionCollectionInFlight != null ||
      _compactionProbeInFlight != null;

  Future<void> _selectIdentity(String label) async {
    if (!ref.mounted || _selectionBlocked) return;
    final session = ref.read(sessionProvider);
    if (session != null && ref.read(callSlotProvider).owner != null) return;
    if (session?.storageFor(label) == null &&
        !(_pendingRoster?.any((entry) => entry.label == label) ?? false)) {
      return;
    }
    if (label != _activeLabel) _cancelStorageUsageReads();
    final request = ++_identitySelectionRequest;
    final previous = _identityViewInFlight;
    final mutation = _identityEditInFlight;
    final keepAllOnline =
        session != null ||
        (_identityEditOwner?.keepAllOnline ?? false) ||
        (_identityViewOwner?.keepAllOnline ?? false) ||
        (previous != null && _identityViewKeepAllOnline);
    final concurrentActivation = _identitySelections != 0;
    _identitySelections++;
    // Hosted spaces already own their handles. The existing activation epoch
    // decides which view wins; no container-open queue is needed for this path.
    if (previous == null && mutation == null && session != null) {
      try {
        if (label != _activeLabel || concurrentActivation) {
          await _activateOnline(
            label,
            state.identities,
            keepCurrentOnProfileFailure: state.phase == AppPhase.ready,
          );
        }
      } finally {
        _identitySelections--;
      }
      return;
    }
    if (_identityEditOwner != null || _identityViewOwner != null) {
      _identityEditOwner?.interrupted = true;
      _identityViewOwner?.interrupted = true;
      _endLifecycle();
    }
    final lifecycle = _lifecycle;
    final finished = Completer<void>();
    final pending = finished.future;
    _identityViewInFlight = pending;
    _identityViewKeepAllOnline = keepAllOnline;
    final work = _IdentityEdit(
      () =>
          ref.mounted &&
          !_supersededSince(lifecycle) &&
          request == _identitySelectionRequest,
    );
    work.keepAllOnline = keepAllOnline;
    final releaseServiceAdmission = _suspendIdentityServiceAdmission();
    try {
      // A cancelled Future cannot release an accepted native opener. Join the
      // old owner's complete cleanup before touching its shared storage facade.
      await previous;
      await mutation;
      work.check();
      await work.step(_drainRetiringSessions);
      _identityViewOwner = work;
      work.interrupted = true;
      final boot = ref.read(deniableBootProvider);
      if (keepAllOnline &&
          ref.read(sessionProvider) == null &&
          _pendingRoster != null &&
          boot?.canHostAllIdentities == true) {
        final roster = work.copyRoster(_pendingRoster)!;
        _setPendingRoster(roster); // Session and controller retain these keys.
        await work.step(() => _enterAllOnline(roster, boot!));
        await work.step(() => _switchIdentityOwned(label, edit: work));
      } else if (_activeLabel != null || ref.read(realStackProvider) != null) {
        await _switchIdentityOwned(label, edit: work);
      } else {
        await _pickIdentityOwned(label, edit: work);
      }
    } on _IdentityEditEnded {
      // Lock/wipe or a newer valid choice owns the next visible state.
    } catch (error) {
      if (work.current()) {
        errorJournal.record(
          kind: 'identity-selection',
          error: StateError('identity selection failed'),
          atMs: DateTime.now().millisecondsSinceEpoch,
        );
        devLog(() => 'xVeil[identity]: selection failed: $error');
        _endLifecycle();
        _clearMasterSession();
        state = AppState(
          AppPhase.locked,
          unlockFailure: _storageUnlockFailure(error),
          storageAccessFailure: appStorageFailure(error),
        );
      }
    } finally {
      try {
        await _settleIdentityWork(work);
        if (_needsIdentityRetirement(work)) await _settleIdentityWork(work);
      } finally {
        _identitySelections--;
        if (identical(_identityViewOwner, work)) _identityViewOwner = null;
        if (identical(_identityViewInFlight, pending)) {
          _identityViewInFlight = null;
          _identityViewKeepAllOnline = false;
        }
        releaseServiceAdmission();
        finished.complete();
      }
    }
  }

  Future<void> _pickIdentityOwned(
    String label, {
    required _IdentityEdit edit,
  }) async {
    edit.check();
    edit.viewReadable = false;
    RosterEntry? entry;
    for (final e in _pendingRoster ?? const <RosterEntry>[]) {
      if (e.label == label) {
        entry = e;
        break;
      }
    }
    if (entry == null) return;
    final storage = await _storageForIdentityEdit(entry.storageLocator, edit);
    final selectedKeys = edit.copyKeys(entry.spaceKeys)!;
    if (!await edit.step(() => storage.openWithKeys(selectedKeys))) {
      // The child keys no longer open a space — bounce back to locked.
      errorJournal.record(
        kind: 'identity',
        error: 'stored keys no longer open this space',
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      _endLifecycle();
      _clearMasterSession();
      state = const AppState(
        AppPhase.locked,
        unlockFailure: UnlockFailure.storageUnavailable,
      );
      return;
    }
    _activeLabel = label;
    edit.viewReadable = true;
    final profile = await edit.step(() => _loadProfileOrHalt(storage));
    if (profile == null) return; // damaged record — parked, nothing written
    await edit.step(() => _enterSession(profile));
  }

  /// Switch to another identity in the same master session: stop the current
  /// node, close the active space (the exclusive lock allows only one open at a
  /// time), open the chosen child by its cached keys, and boot its node. No
  /// password — the roster is already in memory from unlock. No-op outside a
  /// master session or when already active.
  Future<void> switchIdentity(String label) => _selectIdentity(label);

  Future<void> _switchIdentityOwned(
    String label, {
    required _IdentityEdit edit,
  }) async {
    edit.check();
    final session = ref.read(sessionProvider);
    if (session != null) {
      if (label == _activeLabel || session.storageFor(label) == null) return;
      await edit.step(() => _activateOnline(label, state.identities));
      return;
    }
    if (_pendingRoster == null || label == _activeLabel) return;
    RosterEntry? entry;
    for (final row in _pendingRoster!) {
      if (row.label == label) {
        entry = row;
        break;
      }
    }
    if (entry == null) return;
    edit.viewReadable = false;
    _cancelStorageUsageReads();
    final selectedKeys = edit.copyKeys(entry.spaceKeys)!;
    _stopMediaCapture();
    await edit.step(_dropPostedNotifications);
    final watch = Stopwatch()..start();
    await edit.step(_teardownRealStack);
    final teardownMs = watch.elapsedMilliseconds;
    final previous = edit.own(ref.read(storageProvider));
    await edit.step(previous.close);
    final storage = await _storageForIdentityEdit(entry.storageLocator, edit);
    final closeMs = watch.elapsedMilliseconds - teardownMs;
    state = state.copyWith(phase: AppPhase.preparingNode);
    if (!await edit.step(() => storage.openWithKeys(selectedKeys))) {
      errorJournal.record(
        kind: 'identity',
        error: 'stored keys no longer open this space',
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      _endLifecycle();
      _clearMasterSession();
      state = const AppState(
        AppPhase.locked,
        unlockFailure: UnlockFailure.storageUnavailable,
      );
      return;
    }
    final openedAtMs = watch.elapsedMilliseconds;
    _activeLabel = label;
    edit.viewReadable = true;
    final profile = await edit.step(() => _loadProfileOrHalt(storage));
    if (profile == null) return;
    await edit.step(() => _enterSession(profile));
    devLog(
      () =>
          'xVeil[identity]: switch done in ${watch.elapsedMilliseconds}ms '
          '(teardown ${teardownMs}ms, close ${closeMs}ms, '
          'open ${openedAtMs - teardownMs - closeMs}ms, session ${watch.elapsedMilliseconds - openedAtMs}ms)',
    );
  }

  /// The identity currently active in a master session, or null in single mode.
  String? get activeIdentity => _activeLabel;

  /// Whether the active identity is configured for anonymous (onion) routing.
  /// False in single-identity mode (no roster) and for non-anonymous children.
  bool _activeAnonymous() {
    // A SINGLE identity follows its persisted [_singleAnonymous] preference
    // (default OFF: direct routing, no onion overhead). Turning it on boots the
    // node over the onion rendezvous (receive_anonymous + onion_service) so it
    // can RECEIVE an onion introduce and is reachable by node_id without
    // revealing its location — paired with anonymous sends for live,
    // NAT-traversing delivery instead of the 30s mailbox poll. In MASTER mode
    // each identity's own roster `anonymous` flag governs instead.
    final label = _activeLabel;
    if (label == null || _pendingRoster == null) return _singleAnonymous;
    for (final e in _pendingRoster!) {
      if (e.label == label) return e.anonymous;
    }
    return _singleAnonymous;
  }

  /// Whether the CURRENTLY ACTIVE identity routes anonymously (onion) — for the
  /// home-screen indicator. Reflects the debug force-flag too. Read at rebuild
  /// after watching [AppState.activeIdentity] (which changes on identity switch).
  bool get activeIsAnonymous => _activeAnonymous();

  /// Whether [label]'s identity is currently set to route anonymously (onion).
  bool isIdentityAnonymous(String label) {
    for (final e in _pendingRoster ?? const <RosterEntry>[]) {
      if (e.label == label) return e.anonymous;
    }
    return false;
  }

  /// Whether the current SINGLE (non-master) identity routes anonymously — for
  /// the single-mode settings toggle. Meaningless in master mode (use the
  /// per-identity [isIdentityAnonymous] there).
  bool get singleIdentityAnonymous => _singleAnonymous;

  /// Tell the UI these flags moved. They live on the notifier rather than in
  /// [AppState] — and the toggle reboots the node WITHOUT changing the watched
  /// fields (phase returns to `ready`, the active label is the same), so a
  /// screen that only watches [AppState] keeps drawing the pre-toggle value.
  /// Call after EVERY change to the roster's `anonymous` or [_singleAnonymous].
  void _bumpAnonymityRevision() {
    ref.read(anonymityRevisionProvider.notifier).state++;
  }

  /// Toggle anonymity for a SINGLE (non-master) identity: persist the preference
  /// into the open space and reboot the node under it (anonymity is fixed at
  /// boot). No-op in master mode (that path is [setIdentityAnonymous]) or when
  /// the space isn't open. Returns false on those guards.
  Future<bool> setSingleIdentityAnonymous(bool anonymous) => _withIdentityEdit(
    (edit) => _setSingleIdentityAnonymousOwned(edit, anonymous),
  );

  Future<bool> _setSingleIdentityAnonymousOwned(
    _IdentityEdit edit,
    bool anonymous,
  ) async {
    if (_pendingRoster != null) return false; // master mode has its own path
    final storage = edit.own(ref.read(storageProvider));
    if (!storage.isOpen) return false;
    if (_singleAnonymous == anonymous) return true;

    await edit.step(
      () =>
          storage.putSetting(_kAnonymousSetting, anonymous ? 'true' : 'false'),
    );
    _singleAnonymous = anonymous;
    _bumpAnonymityRevision();

    // Reboot the node so the new routing takes effect. The space stays open
    // (teardown only stops the node); _enterSession re-reads the setting and
    // boots with the new anonymity, then refreshes the home state + node id.
    edit.interrupted = true;
    await edit.step(() => _teardownRealStack());
    edit.viewReadable = true; // This reboot keeps the active space open.
    final profile = await edit.step(() => _loadProfileOrHalt(storage));
    if (profile == null) return false; // damaged record — parked
    await edit.step(() => _enterSession(profile));
    return true;
  }

  /// Persist traffic-routing changes and reboot the currently hosted node(s),
  /// so a quick proxy toggle takes effect now rather than at the next app run.
  /// All-online mode rebuilds the whole hosted session because every identity
  /// shares this device-level routing policy; one-active mode only restarts the
  /// active node and keeps the already-open deniable space intact.
  Future<bool> applyProxyRouting(ProxyRouting routing) async {
    await ref.read(proxyRoutingProvider.notifier).set(routing);
    return reapplyProxyRouting();
  }

  /// Reboot the hosted node(s) with the current effective routing config
  /// without changing the user's persisted manual-SOCKS preference. The VPN
  /// controller uses this when it acquires/releases its internal SOCKS
  /// transport.
  Future<bool> reapplyProxyRouting() => rebootHostedNodes();

  /// Reboot the hosted node(s) so a setting that is armed AT NODE BOOT takes
  /// effect NOW rather than at the next app start.
  ///
  /// The one mechanism, and deliberately so: anonymity
  /// ([setSingleIdentityAnonymous]), lazy mining ([setSingleLazyMining]) and
  /// traffic routing ([reapplyProxyRouting]) are all boot-time facts, and each
  /// used to spell out the same three steps — stop the node, re-read the
  /// profile, enter the session again — which is three places for the
  /// all-online branch to be forgotten in. Callers persist their setting FIRST;
  /// the boot that follows re-reads the store, so what is written is what the
  /// new node is composed from.
  ///
  /// Both session shapes:
  ///
  ///   * ALL-ONLINE rebuilds the whole session, because a hosted identity's
  ///     node cannot be restarted alone; every identity re-reads its own space
  ///     on the way back up ([planIdentitySeeds]), so a per-identity setting
  ///     still lands on the identity that owns it;
  ///   * ONE-ACTIVE restarts just the active node and keeps the already-open
  ///     deniable space intact — no password, no re-unlock.
  ///
  /// `true` when there is a live node again (or there was never one to reboot:
  /// no embedded boot configured, or no session yet — nothing was promised and
  /// nothing was broken). `false` says the node did NOT come back, which is the
  /// caller's cue to say so rather than report a change that did not land.
  ///
  /// Every live session this identity holds goes down with the node. That is
  /// why this is not wired to a plain settings switch — see [SharedSeedsSwitch]
  /// — and why the callers that do use it either have nothing live to lose or
  /// are changing the very thing the connections run over.
  Future<bool> rebootHostedNodes() async {
    if (!ref.mounted) return false;
    if (state.phase != AppPhase.ready ||
        ref.read(deniableBootProvider) == null) {
      return true;
    }
    if (_identitySelections != 0 ||
        _selectionBlocked ||
        _identityEditInFlight != null ||
        _identityViewInFlight != null) {
      return false;
    }
    final lifecycle = _lifecycle;
    final work = _IdentityEdit(
      () => ref.mounted && !_supersededSince(lifecycle),
    );
    work.interrupted = true;
    work.keepAllOnline = ref.read(sessionProvider) != null;
    final finished = Completer<void>();
    final pending = finished.future;
    _identityViewInFlight = pending;
    _identityViewKeepAllOnline = work.keepAllOnline;
    _identityViewOwner = work;
    _identitySelections++;
    final releaseServiceAdmission = _suspendIdentityServiceAdmission();
    try {
      return await _rebootHostedNodesOwned(work);
    } on _IdentityEditEnded {
      return false;
    } finally {
      try {
        await _settleIdentityWork(work);
        if (_needsIdentityRetirement(work)) await _settleIdentityWork(work);
      } finally {
        _identitySelections--;
        if (identical(_identityViewOwner, work)) _identityViewOwner = null;
        if (identical(_identityViewInFlight, pending)) {
          _identityViewInFlight = null;
          _identityViewKeepAllOnline = false;
        }
        releaseServiceAdmission();
        finished.complete();
      }
    }
  }

  Future<bool> _rebootHostedNodesOwned(_IdentityEdit edit) async {
    edit.check();
    if (state.phase != AppPhase.ready ||
        ref.read(deniableBootProvider) == null) {
      return true;
    }

    final roster = edit.copyRoster(_pendingRoster);
    final active = _activeLabel;
    final hadSession = ref.read(sessionProvider) != null;
    try {
      if (hadSession && roster != null) {
        state = state.copyWith(
          phase: AppPhase.preparingNode,
          preparingReason: PreparingReason.node,
        );
        await edit.step(_teardownSession);
        _setPendingRoster(roster);
        await edit.step(
          () => _reEnterAfterRosterEdit(roster, active, true, edit: edit),
        );
        return state.phase == AppPhase.ready &&
            ref.read(realStackProvider) != null;
      }

      await edit.step(_teardownRealStack);
      final storage = edit.own(ref.read(storageProvider));
      if (!storage.isOpen) return false;
      edit.viewReadable = true; // The one-active reboot does not switch spaces.
      final profile = await edit.step(() => _loadProfileOrHalt(storage));
      if (profile == null) return false; // damaged record — parked
      await edit.step(() => _enterSession(profile));
      // _enterSession deliberately tolerates a failed node boot and can still
      // enter the UI. A device-link caller must not signal readiness in that
      // state: the source would send its one snapshot to a missing node.
      return state.phase == AppPhase.ready &&
          ref.read(realStackProvider) != null;
    } catch (e, st) {
      devLog(() => 'xVeil[reboot]: hosted node reboot failed: $e\n$st');
      return false;
    }
  }

  /// Whether the ACTIVE single identity is opted into lazy mining (UI reads this
  /// for the settings toggle). Always false in master mode (no roster field).
  bool get activeLazyMining => _pendingRoster == null && _singleLazyMining;

  /// Toggle lazy mining for a SINGLE (non-master) identity: persist the
  /// preference into the open space and reboot the node under it (lazy mining is
  /// fixed at boot, like anonymity). No-op in master mode or when the space isn't
  /// open. Returns false on those guards. Default OFF — enabling it raises the
  /// identity's anti-sybil difficulty at the cost of a CPU-heavy background grind.
  Future<bool> setSingleLazyMining(bool enabled) =>
      _withIdentityEdit((edit) => _setSingleLazyMiningOwned(edit, enabled));

  Future<bool> _setSingleLazyMiningOwned(
    _IdentityEdit edit,
    bool enabled,
  ) async {
    if (_pendingRoster != null) return false; // master mode unsupported for now
    final storage = edit.own(ref.read(storageProvider));
    if (!storage.isOpen) return false;
    if (_singleLazyMining == enabled) return true;

    await edit.step(
      () => storage.putSetting(_kLazyMiningSetting, enabled ? 'true' : 'false'),
    );
    _singleLazyMining = enabled;
    ref.read(miningRevisionProvider.notifier).state++;

    // Reboot so the [Identity].lazy_mining change takes effect (_enterSession
    // re-reads the setting and composes the boot config with it).
    edit.interrupted = true;
    await edit.step(() => _teardownRealStack());
    edit.viewReadable = true; // This reboot keeps the active space open.
    final profile = await edit.step(() => _loadProfileOrHalt(storage));
    if (profile == null) return false; // damaged record — parked
    await edit.step(() => _enterSession(profile));
    return true;
  }

  /// Toggle whether [label]'s identity routes anonymously (onion). Master-mode
  /// only. Persists the change into the master roster (reopened by its cached
  /// keys — no password re-prompt) and updates the in-memory roster. Anonymity
  /// is armed at NODE BOOT, so the change takes effect the next time that
  /// identity's node starts: if it is the ACTIVE identity, we reboot it now
  /// (one-active) or re-point it (all-online) so it applies immediately; an
  /// inactive identity picks it up on its next boot. Returns false outside a
  /// master session or if the master could not be reopened.
  Future<bool> setIdentityAnonymous(String label, bool anonymous) =>
      _withIdentityEdit(
        (edit) => _setIdentityAnonymousOwned(edit, label, anonymous),
        supportsManagedMaster: true,
      );

  Future<bool> _setIdentityAnonymousOwned(
    _IdentityEdit edit,
    String label,
    bool anonymous,
  ) async {
    final roster = edit.copyRoster(_pendingRoster);
    final masterKeys = edit.copyKeys(_masterKeys);
    if (roster == null || masterKeys == null) return false;
    if (!roster.any((e) => e.label == label)) return false;
    // No-op if already in the requested state.
    if (isIdentityAnonymous(label) == anonymous) return true;

    final prevActive = _activeLabel;
    final hadSession = ref.read(sessionProvider) != null;

    // Release any live session/node so we can open the master directly.
    edit.interrupted = true;
    await edit.step(() => _teardownSession());
    await edit.step(() => _teardownRealStack());
    await edit.step(() => edit.own(ref.read(storageProvider)).close());

    try {
      final storage = await _masterStorageForEdit(edit);
      if (!await edit.step(() => storage.openWithKeys(masterKeys))) {
        await edit.step(() => _recoverToActive(edit: edit));
        return false;
      }
      // Edit the master's ON-DISK roster (source of truth), then mirror it.
      final onDisk = await edit.step(() => storage.loadRoster()) ?? roster;
      if (!onDisk.any((entry) => entry.label == label)) {
        await edit.step(storage.close);
        await edit.step(() => _recoverToActive(edit: edit));
        return false;
      }
      final updated = [
        for (final e in onDisk)
          if (e.label == label) e.copyWith(anonymous: anonymous) else e,
      ];
      await edit.step(() => storage.saveRoster(updated));
      await edit.step(() => storage.close());
      _setPendingRoster(updated);
      _bumpAnonymityRevision();

      // Re-enter so the change takes effect (a node's anonymity is fixed at
      // its boot, so editing the roster requires the node to re-boot under it).
      await edit.step(
        () => _reEnterAfterRosterEdit(
          updated,
          prevActive,
          hadSession,
          edit: edit,
        ),
      );
      return true;
    } catch (e) {
      // A throwing FFI op (loadRoster on a corrupt blob, saveRoster HvException)
      // after teardown must not strand the app session-less: recover to the
      // active identity (picker) or the lock screen.
      devLog(
        () => 'xVeil[identity]: setIdentityAnonymous failed -> recover: $e',
      );
      await edit.step(() => _recoverToActive(edit: edit));
      return false;
    }
  }

  /// Re-enter a master session after editing its roster (anonymity toggle,
  /// bind, unbind, delete). [updated] is the new roster; [target] is the label
  /// to return to — if it is null or no longer in [updated] (e.g. the active
  /// identity was just removed), fall back to the picker (one-active) or the
  /// first identity (all-online). Shared so every roster-edit re-enters
  /// identically. Caller must already have torn the session/stack down + saved.
  Future<void> _reEnterAfterRosterEdit(
    List<RosterEntry> updated,
    String? target,
    bool hadSession, {
    required _IdentityEdit edit,
  }) async {
    edit.check();
    edit.viewReadable = false;
    final valid = target != null && updated.any((e) => e.label == target);
    if (hadSession) {
      // All-online: rebuild the whole session (every node re-boots), then
      // restore the view to [target] if it still exists (else the first).
      final boot = ref.read(deniableBootProvider);
      if (boot?.canHostAllIdentities == true) {
        try {
          await edit.step(() => _enterAllOnline(updated, boot!));
          if (valid) {
            await edit.step(() => _switchIdentityOwned(target, edit: edit));
          }
          return;
        } catch (e, st) {
          devLog(
            () =>
                'xVeil[roster]: all-online re-enter FAILED -> picker: $e\n$st',
          );
          await edit.step(_teardownSession);
        }
      }
      _activeLabel = null;
      state = state.copyWith(
        phase: AppPhase.pickingIdentity,
        identities: [for (final e in updated) e.label],
      );
      return;
    }
    // One-active: re-open [target] (rebooting its node), or show the picker when
    // it is gone so the user re-selects.
    if (valid) {
      _activeLabel = null;
      await edit.step(() => _pickIdentityOwned(target, edit: edit));
    } else {
      _activeLabel = null;
      state = state.copyWith(
        phase: AppPhase.pickingIdentity,
        identities: [for (final e in updated) e.label],
      );
    }
  }

  /// Unbind [label] from THIS master — remove it from the master's roster only.
  /// The identity's space is UNTOUCHED: it still opens by its own password and
  /// from any other master that lists it. Master-mode only; refuses to unbind
  /// the last identity (an empty-roster master is indistinguishable from a plain
  /// identity space at unlock). Returns false on those guards or a reopen fail.
  Future<bool> unbindIdentity(String label) => _withIdentityEdit(
    (edit) => _unbindIdentityOwned(edit, label),
    supportsManagedMaster: true,
  );

  Future<bool> _unbindIdentityOwned(_IdentityEdit edit, String label) async {
    final roster = edit.copyRoster(_pendingRoster);
    final masterKeys = edit.copyKeys(_masterKeys);
    if (roster == null || masterKeys == null) return false;
    if (!roster.any((e) => e.label == label)) return false;
    if (roster.length <= 1) return false; // keep >= 1 identity in a master

    final prevActive = _activeLabel;
    final hadSession = ref.read(sessionProvider) != null;

    edit.interrupted = true;
    await edit.step(() => _teardownSession());
    await edit.step(() => _teardownRealStack());
    await edit.step(() => edit.own(ref.read(storageProvider)).close());

    try {
      final storage = await _masterStorageForEdit(edit);
      if (!await edit.step(() => storage.openWithKeys(masterKeys))) {
        await edit.step(() => _recoverToActive(edit: edit));
        return false;
      }
      final onDisk = await edit.step(() => storage.loadRoster()) ?? roster;
      if (onDisk.length <= 1 || !onDisk.any((entry) => entry.label == label)) {
        await edit.step(storage.close);
        await edit.step(() => _recoverToActive(edit: edit));
        return false;
      }
      final updated = [
        for (final e in onDisk)
          if (e.label != label) e,
      ];
      await edit.step(() => storage.saveRoster(updated));
      await edit.step(() => storage.close());
      _setPendingRoster(updated);

      // If we just unbound the ACTIVE identity it is gone from [updated], so
      // the helper falls back to the picker; otherwise restores the view.
      await edit.step(
        () => _reEnterAfterRosterEdit(
          updated,
          prevActive,
          hadSession,
          edit: edit,
        ),
      );
      return true;
    } catch (e) {
      devLog(() => 'xVeil[identity]: unbindIdentity failed -> recover: $e');
      await edit.step(() => _recoverToActive(edit: edit));
      return false;
    }
  }

  /// PERMANENTLY delete [label]'s owned data and remove its master-roster link.
  /// Managed files are unlinked under their lease; legacy spaces use
  /// [Storage.eraseSpace]. This does not promise physical/backup erasure.
  /// Irreversible — distinct from [unbindIdentity],
  /// which only removes the roster link and leaves the space openable. Refuses
  /// the last identity (use the lock-screen wipe to remove everything). NOTE: if
  /// the same identity is bound in OTHER masters, those rosters keep a now-stale
  /// entry (the space they point at is erased). Returns false on the guards.
  Future<bool> deleteIdentity(String label) => _withIdentityEdit(
    (edit) => _deleteIdentityOwned(edit, label),
    supportsManagedMaster: true,
  );

  Future<bool> _deleteIdentityOwned(_IdentityEdit edit, String label) async {
    if (ref.read(profileStorageRouterProvider) != null) {
      return _deleteRoutedIdentityOwned(edit, label);
    }
    final roster = edit.copyRoster(_pendingRoster);
    final masterKeys = edit.copyKeys(_masterKeys);
    if (roster == null || masterKeys == null) return false;
    RosterEntry? entry;
    for (final e in roster) {
      if (e.label == label) {
        entry = e;
        break;
      }
    }
    if (entry == null) return false;
    if (roster.length <= 1) return false; // keep >= 1; use wipe for everything

    _stopMediaCapture();

    final prevActive = _activeLabel;
    final hadSession = ref.read(sessionProvider) != null;

    edit.interrupted = true;
    await edit.step(() => _teardownSession());
    await edit.step(() => _teardownRealStack());
    await edit.step(() => edit.own(ref.read(storageProvider)).close());

    try {
      final storage = edit.own(ref.read(storageProvider));
      // Erase the identity's space (forensic) — open by its stored keys, wipe
      // every namespace, scrub. If the keys are stale we still drop the roster
      // entry below so the master view is consistent.
      if (await edit.step(() => storage.openWithKeys(entry!.spaceKeys))) {
        await edit.step(() => storage.eraseSpace());
        await edit.step(() => storage.close());
      }

      if (!await edit.step(() => storage.openWithKeys(masterKeys))) {
        await edit.step(() => _recoverToActive(edit: edit));
        return false;
      }
      final onDisk = await edit.step(() => storage.loadRoster()) ?? roster;
      final updated = [
        for (final e in onDisk)
          if (e.label != label) e,
      ];
      await edit.step(() => storage.saveRoster(updated));
      await edit.step(() => storage.close());
      _setPendingRoster(updated);

      await edit.step(
        () => _reEnterAfterRosterEdit(
          updated,
          prevActive,
          hadSession,
          edit: edit,
        ),
      );
      return true;
    } catch (e) {
      // A mid-erase / mid-save FFI throw must still re-enter a usable session
      // instead of stranding the user behind the manage-screen busy overlay.
      devLog(() => 'xVeil[identity]: deleteIdentity failed -> recover: $e');
      await edit.step(() => _recoverToActive(edit: edit));
      return false;
    }
  }

  Future<bool> _deleteRoutedIdentityOwned(
    _IdentityEdit edit,
    String label,
  ) async {
    final masterKeys = edit.copyKeys(_masterKeys);
    final cached = edit.copyRoster(_pendingRoster);
    if (masterKeys == null ||
        cached == null ||
        cached.length < 2 ||
        !cached.any((entry) => entry.label == label)) {
      return false;
    }
    final previous = _activeLabel;
    final hosted = ref.read(sessionProvider) != null;
    _stopMediaCapture();
    edit.interrupted = true;
    await edit.step(_teardownSession);
    await edit.step(_teardownRealStack);
    await edit.step(() => edit.own(ref.read(storageProvider)).close());
    final master = await _masterStorageForEdit(edit);
    var authenticated = false;
    try {
      if (!await edit.step(() => master.openWithKeys(masterKeys))) {
        throw StateError('master credential refused');
      }
      authenticated = true;
      final roster = await edit.step(master.loadRoster);
      if (roster == null) throw StateError('master roster absent');
      RosterEntry? target;
      for (final entry in roster) {
        if (entry.label == label) target = entry;
      }
      if (target == null) throw StateError('roster target absent');
      final router = ref.read(profileStorageRouterProvider)!;
      final intent = PendingIdentityErase.authorized(
        root: router.access,
        masterKeys: masterKeys,
        target: target,
      );
      _eraseRecoveryIntent?.destroy();
      _eraseRecoveryIntent = intent;
      _setPendingRoster(roster);
      final updated = await edit.step(
        () => RosterIdentityErase.start(
          master: master,
          root: router.access,
          masterKeys: masterKeys,
          roster: roster,
          target: target!,
          check: edit.check,
          erase: (entry) =>
              _eraseRosterTarget(master, masterKeys, entry, edit.check),
          retainRoster: (rows) =>
              edit.keys.addAll(rows.map((e) => e.spaceKeys)),
        ),
      );
      await edit.step(master.close);
      _forgetEraseRecovery();
      _setPendingRoster(updated);
      await edit.step(
        () => _reEnterAfterRosterEdit(updated, previous, hosted, edit: edit),
      );
      return true;
    } on _IdentityEditEnded {
      rethrow;
    } catch (error, stack) {
      // Do not boot the cached old roster after a possibly completed erase.
      // The authenticated pending intent is resumed by the next master unlock.
      devLog(() => 'xVeil[identity]: routed deletion incomplete: $error');
      errorJournal.record(
        kind: 'identity-erase',
        error: StateError('identity deletion incomplete'),
        stack: stack,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      try {
        await master.close();
      } catch (_) {}
      edit.check();
      if (authenticated) {
        _parkEraseRecovery(
          target: previous,
          hosted: hosted,
          failure: appStorageFailure(error),
        );
        return false;
      }
      _endLifecycle();
      _clearMasterSession();
      state = const AppState(
        AppPhase.locked,
        unlockFailure: UnlockFailure.storageUnavailable,
      );
      return false;
    }
  }

  void _forgetEraseRecovery() {
    _eraseRecoveryIntent?.destroy();
    _eraseRecoveryIntent = null;
    _eraseRecoveryWasHosted = false;
    _eraseRecoveryReturnLabel = null;
  }

  void _parkEraseRecovery({
    String? target,
    bool hosted = false,
    ManagedFsFailure? failure,
  }) {
    _endLifecycle();
    _stopMediaCapture();
    _activeLabel = null;
    _eraseRecoveryReturnLabel = target;
    _eraseRecoveryWasHosted = hosted;
    _restoreAccessVerifier();
    state = AppState(
      AppPhase.identityEraseRecovery,
      storageAccessFailure: failure,
    );
  }

  /// Reopens the authenticated parent only to locate the journaled target.
  /// No target paths/keys leave the storage worker; review grants no deletion
  /// until retry persists/validates the original intent again.
  Future<IdentityEraseReview?> reviewIdentityErasure() async {
    if (state.phase != AppPhase.identityEraseRecovery ||
        _masterKeys == null ||
        _pendingRoster == null ||
        ref.read(profileStorageRouterProvider) == null) {
      return null;
    }
    IdentityEraseReview? result;
    final accepted = await _withIdentityEdit(
      (edit) async {
        final masterKeys = edit.copyKeys(_masterKeys)!;
        final router = ref.read(profileStorageRouterProvider)!;
        Storage? parent;
        edit.interrupted = true;
        try {
          parent = await _masterStorageForEdit(edit);
          final master = parent;
          await edit.step(master.close);
          if (!await edit.step(() => master.openWithKeys(masterKeys))) {
            throw StateError('master credential refused during erase review');
          }
          final roster = await edit.step(master.loadRoster);
          if (roster == null || roster.isEmpty) {
            throw const IdentityEraseFailure(IdentityEraseFailureKind.invalid);
          }
          final raw = await edit.step(
            () => master.getSetting(kPendingIdentityErase),
          );
          final pending = raw != null && raw.isNotEmpty
              ? PendingIdentityErase.decode(raw)
              : null;
          RosterEntry target;
          try {
            final intent = pending ?? _eraseRecoveryIntent;
            if (intent == null) {
              throw const IdentityEraseFailure(
                IdentityEraseFailureKind.invalid,
              );
            }
            intent.validate(router.access, masterKeys);
            target = intent.copyTarget();
            edit.keys.add(target.spaceKeys);
            if (pending == null && !roster.any(intent.matches)) {
              throw const IdentityEraseFailure(
                IdentityEraseFailureKind.conflict,
              );
            }
          } finally {
            pending?.destroy();
          }
          final locator = target.storageLocator;
          if (locator is! ManagedStorageLocator) {
            throw StateError('hidden erasure has no enumerable review');
          }
          final reviewed = await edit.step(
            () => router.reviewManagedErasure(locator, target.spaceKeys),
          );
          await edit.step(master.close);
          result = reviewed;
          return true;
        } on _IdentityEditEnded {
          rethrow;
        } catch (error, stack) {
          errorJournal.record(
            kind: 'identity-erase',
            error: StateError('identity deletion review unavailable'),
            stack: stack,
            atMs: DateTime.now().millisecondsSinceEpoch,
          );
          try {
            await parent?.close();
          } catch (_) {}
          edit.check();
          if (appStorageFailure(error) case final failure?) {
            state = AppState(
              AppPhase.identityEraseRecovery,
              storageAccessFailure: failure,
            );
          }
          return false;
        }
      },
      supportsManagedMaster: true,
      allowEraseRecovery: true,
    );
    return accepted ? result : null;
  }

  Future<bool> retryIdentityErasure({IdentityEraseReview? review}) {
    if (state.phase != AppPhase.identityEraseRecovery ||
        _masterKeys == null ||
        _pendingRoster == null ||
        ref.read(profileStorageRouterProvider) == null) {
      return Future.value(false);
    }
    return _withIdentityEdit(
      (edit) async {
        final masterKeys = edit.copyKeys(_masterKeys)!;
        final router = ref.read(profileStorageRouterProvider)!;
        final intended = _eraseRecoveryIntent;
        intended?.validate(router.access, masterKeys);
        final target = intended?.copyTarget();
        if (target != null) edit.keys.add(target.spaceKeys);
        final returnLabel = _eraseRecoveryReturnLabel;
        final wasHosted = _eraseRecoveryWasHosted;
        edit.interrupted = true;
        Storage? retiringParent;
        try {
          final master = await _masterStorageForEdit(edit);
          retiringParent = master;
          // Join a prior uncertain close before opening the same parent again.
          await edit.step(master.close);
          if (!await edit.step(() => master.openWithKeys(masterKeys))) {
            throw StateError('master credential refused during erase recovery');
          }
          final roster = await edit.step(master.loadRoster);
          if (roster == null || roster.isEmpty) {
            throw const IdentityEraseFailure(IdentityEraseFailureKind.invalid);
          }
          final marker = await edit.step(
            () => master.getSetting(kPendingIdentityErase),
          );
          List<RosterEntry> updated;
          if (marker != null && marker.isNotEmpty) {
            updated = await edit.step(
              () => RosterIdentityErase.resume(
                master: master,
                root: router.access,
                masterKeys: masterKeys,
                roster: roster,
                check: edit.check,
                erase: (entry) => _eraseRosterTarget(
                  master,
                  masterKeys,
                  entry,
                  edit.check,
                  review: review,
                ),
                retainRoster: (rows) =>
                    edit.keys.addAll(rows.map((e) => e.spaceKeys)),
              ),
            );
          } else if (target != null &&
              roster.any((row) => intended!.matches(row))) {
            updated = await edit.step(
              () => RosterIdentityErase.start(
                master: master,
                root: router.access,
                masterKeys: masterKeys,
                roster: roster,
                target: target,
                check: edit.check,
                erase: (entry) => _eraseRosterTarget(
                  master,
                  masterKeys,
                  entry,
                  edit.check,
                  review: review,
                ),
                retainRoster: (rows) =>
                    edit.keys.addAll(rows.map((e) => e.spaceKeys)),
              ),
            );
          } else {
            // The roster/intent may already have committed before a lost reply.
            updated = roster;
          }
          await edit.step(master.close);
          _setPendingRoster(updated);
          final allOnline =
              wasHosted ||
              await edit.step(
                () => ref.read(keepAllOnlineProvider.notifier).resolved(),
              );
          final canHost =
              allOnline &&
              ref.read(deniableBootProvider)?.canHostAllIdentities == true;
          _forgetEraseRecovery();
          state = AppState(
            AppPhase.pickingIdentity,
            identities: [for (final row in updated) row.label],
          );
          await edit.step(
            () => _reEnterAfterRosterEdit(
              updated,
              returnLabel,
              canHost,
              edit: edit,
            ),
          );
          return true;
        } on _IdentityEditEnded {
          rethrow;
        } catch (error, stack) {
          errorJournal.record(
            kind: 'identity-erase',
            error: StateError('identity deletion retry incomplete'),
            stack: stack,
            atMs: DateTime.now().millisecondsSinceEpoch,
          );
          try {
            await retiringParent?.close();
          } catch (_) {}
          edit.check();
          _parkEraseRecovery(
            target: returnLabel,
            hosted: wasHosted,
            failure: appStorageFailure(error),
          );
          return false;
        }
      },
      supportsManagedMaster: true,
      allowEraseRecovery: true,
    );
  }

  Future<RosterEntry?> _readBindableIdentity(
    _IdentityEdit edit,
    Storage storage,
    String label,
    IdentityStorageLocator locator,
  ) async {
    if (await edit.step(storage.loadProfile) == null ||
        await edit.step(storage.loadRoster) != null ||
        identitySetupIsPending(
          await edit.step(
            () => storage.getSetting(kPendingIdentitySetupSetting),
          ),
        ) ||
        masterSetupIsPending(
          await edit.step(() => storage.getSetting(kPendingMasterSetupSetting)),
        ) ||
        (await edit.step(
              () => storage.getSetting(kPendingIdentityErase),
            ))?.isNotEmpty ==
            true) {
      return null;
    }
    final anonymous = await edit.step(
      () => storage.getSetting(_kAnonymousSetting),
    );
    if (anonymous != null && anonymous != 'true' && anonymous != 'false') {
      return null;
    }
    return RosterEntry(
      label: label,
      storageLocator: locator,
      anonymous: anonymous == 'true',
      spaceKeys: await edit.step(storage.exportSpaceKeys),
    );
  }

  /// Verify a local space without ever creating it or rewriting its profile.
  Future<RosterEntry?> _existingChild(
    _IdentityEdit edit,
    IdentityStorageLocator locator,
    String password,
    String label,
  ) async {
    final store = await _storageForIdentityEdit(locator, edit);
    if (!await edit.step(() => store.open(password: password))) return null;
    final row = await _readBindableIdentity(edit, store, label, locator);
    await edit.step(store.close);
    return row;
  }

  Future<bool> _rejectBinding(
    _IdentityEdit edit,
    IdentityStorageLocator source,
    Uint8List? keys,
  ) async {
    if (keys != null && _pendingRoster == null) {
      final original = await _storageForIdentityEdit(source, edit);
      if (await edit.step(() => original.openWithKeys(keys))) {
        final profile = await edit.step(original.loadProfile);
        if (profile != null) {
          edit.viewReadable = true;
          await edit.step(() => _enterSession(profile));
          return false;
        }
      }
    }
    await _recoverToActive(edit: edit);
    return false;
  }

  /// Provision before publishing membership. All-online sessions start several
  /// nodes at once, so a process-wide "next boot" secret could go to a sibling.
  Future<void> _restoreChild(
    _IdentityEdit edit,
    Storage storage,
    IdentityStorageLocator locator,
    Uint8List keys,
    String label,
    IdentityCertificateInput cert,
    bool anonymous,
    bool? discovery,
  ) async {
    final boot = ref.read(deniableBootProvider);
    if (boot?.runtimeDir == null ||
        storage is! StorageInitializationSource ||
        !await edit.step(
          () =>
              (storage as StorageInitializationSource).initializationIsBlank(),
        )) {
      throw const IdentitySetupFailure(IdentitySetupFailureKind.conflict);
    }
    final intent = IdentitySetupIntent.create(
      root: locator,
      keys: keys,
      mode: StorageMode.hiddenSpace,
      persistLegacyMode: false,
      displayName: label,
      phrase: cert.secret,
      restoring: true,
      certificateOffered: true,
      certificateSaved: cert.fromFile,
      credential: cert.bytes,
    );
    try {
      await edit.step(
        () => IdentitySetupJournal.save(storage, intent, edit.check),
      );
      await edit.step(
        () => storage.saveProfile(UserProfile(displayName: label)),
      );
      await edit.step(
        () => storage.storeFile(
          kSovereignBundleSetting,
          cert.bytes,
          name: 'sovereign-credential',
        ),
      );
      if (cert.fromFile) {
        await edit.step(
          () => storage.putSetting(kRecoveryCertificateSavedSetting, '1'),
        );
      }
      await edit.step(
        () => storage.putSetting(_kAnonymousSetting, anonymous.toString()),
      );
      if (discovery != null) {
        await edit.step(
          () =>
              storage.putSetting(kBundledSeedsSettingKey, discovery.toString()),
        );
      }
      await edit.step(
        () => storage.putSetting(kPendingIdentitySetupSetting, '2'),
      );
      await edit.step(
        () => IdentitySetupJournal.validate(
          storage,
          intent,
          locator,
          keys,
          edit.check,
          payloadComplete: true,
        ),
      );
      await edit.step(
        () => RealVeilStack.ensureNodeConfig(
          storage,
          identityPhrase: cert.secret,
          restoringIdentity: true,
        ),
      );
      final material = await edit.step(
        () => RealVeilStack.ensureSovereignIdentity(
          storage,
          stagingBase: boot!.runtimeDir!,
          identityPhrase: cert.secret,
          restoringIdentity: true,
        ),
      );
      if (material == null) {
        throw const IdentitySetupFailure(IdentitySetupFailureKind.unavailable);
      }
      for (final bytes in material.values) {
        wipeSecretBytes(bytes);
      }
      await edit.step(
        () => storage.putSetting(kPendingIdentitySetupSetting, '0'),
      );
      await edit.step(() => IdentitySetupJournal.cleanup(storage, edit.check));
    } finally {
      intent.destroy();
    }
  }

  /// Restore THIS identity from its recovery certificate, in place.
  ///
  /// The state this answers was measured on a real container: the identity held
  /// a recovery certificate and no sovereign material, so every boot threw
  /// `SovereignRestoreRefused` — correctly, because booting without it would
  /// take an address nobody the person knows holds. The node stayed down, and
  /// with no sessions the delegation check read `unavailable`, which the home
  /// screen shows as "could not verify the device certificate".
  ///
  /// Both places that said what to do about it named an action the app did not
  /// offer: the certificate input existed only in onboarding and in add-
  /// identity, so an identity already in this container had no way back. The
  /// person was told to restore and given nothing to restore with.
  ///
  /// This is that way back. It reuses the sequence add-identity already proves
  /// — journal, credential, config, material, clear the marker — and then
  /// reboots the hosted nodes, so the identity comes up at the address the
  /// certificate names without the person recreating anything.
  Future<bool> restoreCurrentIdentityFromCertificate({
    required Uint8List certificate,
    required String code,
    bool fromFile = false,
  }) => _withIdentityEdit(
    (edit) => _restoreCurrentIdentityFromCertificateOwned(
      edit,
      certificate: certificate,
      code: code,
      fromFile: fromFile,
    ),
    supportsManagedMaster: true,
  );

  Future<bool> _restoreCurrentIdentityFromCertificateOwned(
    _IdentityEdit edit,
    {
    required Uint8List certificate,
    required String code,
    required bool fromFile,
  }) async {
    final boot = ref.read(deniableBootProvider);
    final staging = boot?.runtimeDir;
    if (staging == null || state.phase != AppPhase.ready) return false;
    if (!isRecoveryCertificate(certificate)) {
      throw const IdentitySetupFailure(IdentitySetupFailureKind.invalid);
    }
    final storage = ref.read(storageProvider);
    final locator =
        ref.read(profileStorageRouterProvider)?.location ??
        const LegacyStorageLocator();
    final keys = await edit.step(() => storage.exportSpaceKeys());
    final profile = await edit.step(() => storage.loadProfile());
    final intent = IdentitySetupIntent.create(
      root: locator,
      keys: keys,
      mode: StorageMode.hiddenSpace,
      persistLegacyMode: false,
      displayName: profile?.displayName,
      phrase: code,
      restoring: true,
      certificateOffered: true,
      certificateSaved: fromFile,
      credential: certificate,
    );
    try {
      await edit.step(
        () => IdentitySetupJournal.save(storage, intent, edit.check),
      );
      await edit.step(
        () => storage.storeFile(
          kSovereignBundleSetting,
          certificate,
          name: 'sovereign-credential',
        ),
      );
      await edit.step(
        () => storage.putSetting(kPendingIdentitySetupSetting, '2'),
      );
      await edit.step(
        () => IdentitySetupJournal.validate(
          storage,
          intent,
          locator,
          keys,
          edit.check,
          payloadComplete: true,
        ),
      );
      await edit.step(
        () => RealVeilStack.ensureNodeConfig(
          storage,
          identityPhrase: code,
          restoringIdentity: true,
        ),
      );
      final material = await edit.step(
        () => RealVeilStack.ensureSovereignIdentity(
          storage,
          stagingBase: staging,
          identityPhrase: code,
          restoringIdentity: true,
        ),
      );
      if (material == null) {
        throw const IdentitySetupFailure(IdentitySetupFailureKind.unavailable);
      }
      for (final bytes in material.values) {
        wipeSecretBytes(bytes);
      }
      await edit.step(
        () => storage.putSetting(kPendingIdentitySetupSetting, '0'),
      );
      await edit.step(() => IdentitySetupJournal.cleanup(storage, edit.check));
    } finally {
      intent.destroy();
    }
    // The material is in the container now; the node that refused to boot has
    // to be asked again, or the screen keeps showing the failure it just fixed.
    return rebootHostedNodes();
  }

  /// Bind an EXISTING identity (proven by [identityPassword]) into this master
  /// under [label]. Opens the identity by its own password to read its keys,
  /// then appends them to the master's roster — so the SAME identity space can
  /// now be reached from this master too. Returns false if: not in a master
  /// session; the password opens nothing or opens a MASTER (only a plain
  /// identity can be bound); [label] is already used here; or that identity is
  /// already bound (by its keys). The bound space is shared, not copied.
  Future<bool> bindExistingIdentity({
    required String identityPassword,
    required String label,
    IdentityStorageLocator identityStorageLocator =
        const LegacyStorageLocator(),
  }) => _withIdentityEdit(
    (edit) => _bindExistingIdentityOwned(
      edit,
      identityPassword: identityPassword,
      label: label,
      identityStorageLocator: identityStorageLocator,
    ),
    supportsManagedMaster: true,
  );

  Future<bool> _bindExistingIdentityOwned(
    _IdentityEdit edit, {
    required String identityPassword,
    required String label,
    required IdentityStorageLocator identityStorageLocator,
  }) async {
    final roster = edit.copyRoster(_pendingRoster);
    final masterKeys = edit.copyKeys(_masterKeys);
    if (roster == null || masterKeys == null) return false;
    if (roster.any((e) => e.label == label)) return false;

    final prevActive = _activeLabel;
    final hadSession = ref.read(sessionProvider) != null;

    edit.interrupted = true;
    await edit.step(() => _teardownSession());
    await edit.step(() => _teardownRealStack());
    await edit.step(() => edit.own(ref.read(storageProvider)).close());

    try {
      var storage = await _storageForIdentityEdit(identityStorageLocator, edit);
      // Open the identity by its OWN password (must already exist — no create).
      if (!await edit.step(() => storage.open(password: identityPassword))) {
        await edit.step(() => _recoverToActive(edit: edit));
        return false;
      }
      final candidate = await _readBindableIdentity(
        edit,
        storage,
        label,
        identityStorageLocator,
      );
      final keys = candidate?.spaceKeys;
      await edit.step(() => storage.close());
      if (keys == null) {
        await edit.step(() => _recoverToActive(edit: edit));
        return false;
      }

      // Append to the master's ON-DISK roster, re-checking label + keys there.
      storage = await _masterStorageForEdit(edit);
      if (!await edit.step(() => storage.openWithKeys(masterKeys))) {
        await edit.step(() => _recoverToActive(edit: edit));
        return false;
      }
      final onDisk = await edit.step(() => storage.loadRoster()) ?? roster;
      if (onDisk.any(
        (e) => e.label == label || listEquals(e.spaceKeys, keys),
      )) {
        await edit.step(() => storage.close());
        await edit.step(() => _recoverToActive(edit: edit));
        return false;
      }
      final updated = [...onDisk, candidate!];
      await edit.step(() => storage.saveRoster(updated));
      await edit.step(() => storage.close());
      // The identity just bound now shares its container with this master and
      // its siblings, so it may no longer claim to be alone here. THIS is the
      // path that adds a space to a container somebody else's attestation was
      // given for — an earlier version of this revocation landed in
      // `setIdentityAnonymous`, which adds nothing (report27 X26).
      await edit.step(() => revokeAutoCompactAcross(updated));
      _setPendingRoster(updated);

      await edit.step(
        () => _reEnterAfterRosterEdit(
          updated,
          prevActive,
          hadSession,
          edit: edit,
        ),
      );
      return true;
    } catch (e) {
      devLog(
        () => 'xVeil[identity]: bindExistingIdentity failed -> recover: $e',
      );
      await edit.step(() => _recoverToActive(edit: edit));
      return false;
    }
  }

  /// Add a new identity. On the FIRST add this converts the current single
  /// identity into a master managed by [masterPassword] (the existing identity
  /// becomes a child labelled [existingLabel]); thereafter it APPENDS to the
  /// EXISTING master — adding to it, never creating a second master. [label]/
  /// [password] name the new identity. On success switches to the new identity
  /// and returns true; returns false on failure — notably if [masterPassword]
  /// collides with an identity's own password (which would corrupt that space),
  /// or if [label] already names an identity in the master, so the UI can ask
  /// for a different value.
  ///
  /// The roster to persist is read from the MASTER'S OWN ON-DISK STATE and the
  /// new child appended — it is never rebuilt from in-memory session state. An
  /// earlier version trusted the in-memory `_pendingRoster`; when that was stale
  /// or null (after an all-online session, or a relaunch), `saveRoster`
  /// OVERWROTE the master and silently dropped the other identities — a
  /// lockout/data-loss bug. See test/native/repro_existing_master_add_test.dart.
  ///
  /// Serialized under the exclusive lock: tear down any live session (it holds
  /// the container lock) → snapshot the active identity's keys → open/create the
  /// master + read its on-disk roster → create the child → append → save roster
  /// → open the new identity.
  Future<bool> addIdentity({
    required String masterPassword,
    required String label,
    required String password,
    String existingLabel = 'Identity 1',
    bool anonymous = false,
    bool? autoDiscovery,
    StorageProtection? protection,
    StorageProtection? masterProtection,
    IdentityStorageLocator? existingLocator,
    IdentityCertificateInput? certificate,
  }) => _withIdentityEdit((edit) {
    if (certificate != null &&
        (existingLocator != null ||
            certificate.secret.isEmpty ||
            !isRecoveryCertificate(certificate.bytes) ||
            certificate.bytes.length < 38 ||
            listEquals(
              state.identity?.nodeId.bytes,
              certificate.bytes.sublist(6, 38),
            ) ||
            ref.read(deniableBootProvider)?.runtimeDir == null)) {
      return Future.value(false);
    }
    if (ref.read(profileStorageRouterProvider) != null) {
      return _addRoutedIdentityOwned(
        edit,
        masterPassword: masterPassword,
        existingLocator: existingLocator,
        certificate: certificate,
        label: label,
        password: password,
        existingLabel: existingLabel,
        anonymous: anonymous,
        autoDiscovery: autoDiscovery,
        protection: protection ?? StorageProtection.defaultForNewIdentity,
        masterProtection:
            masterProtection ?? StorageProtection.defaultForNewIdentity,
      );
    }
    if (protection != null || masterProtection != null) {
      return Future.value(false);
    }
    return _addIdentityOwned(
      edit,
      masterPassword: masterPassword,
      existingLocator: existingLocator,
      certificate: certificate,
      label: label,
      password: password,
      existingLabel: existingLabel,
      anonymous: anonymous,
      autoDiscovery: autoDiscovery,
    );
  }, supportsManagedMaster: true);

  // First conversion has no previous multi-identity session. Resolve the
  // persisted choice just as on master unlock, including explicit opt-out.
  Future<bool> _hostAfterAddition(_IdentityEdit edit) async {
    if (ref.read(deniableBootProvider)?.canHostAllIdentities != true) {
      return false;
    }
    return edit.step(() => ref.read(keepAllOnlineProvider.notifier).resolved());
  }

  Future<bool> _addRoutedIdentityOwned(
    _IdentityEdit edit, {
    required IdentityStorageLocator? existingLocator,
    required IdentityCertificateInput? certificate,
    required bool? autoDiscovery,
    required String masterPassword,
    required String label,
    required String password,
    required String existingLabel,
    required bool anonymous,
    required StorageProtection protection,
    required StorageProtection masterProtection,
  }) async {
    final router = ref.read(profileStorageRouterProvider)!;
    final converting = _masterKeys == null;
    final expectedMasterKeys = edit.copyKeys(_masterKeys);
    if (label.trim().isEmpty ||
        (converting &&
            (existingLabel.trim().isEmpty || existingLabel == label)) ||
        (protection != StorageProtection.unencrypted && password.isEmpty)) {
      return false;
    }
    final masterMode = converting
        ? masterProtection
        : switch (router.access) {
            LegacyStorageLocator() => StorageProtection.hidden,
            ManagedStorageLocator(:final protection) => protection,
          };
    if (masterMode != StorageProtection.unencrypted && masterPassword.isEmpty) {
      return false;
    }
    if (protection != StorageProtection.unencrypted &&
        masterMode != StorageProtection.unencrypted &&
        password == masterPassword) {
      return false;
    }
    final active = edit.own(ref.read(storageProvider));
    final previousAccess = router.access;
    final sourceLocator = router.location;
    final currentKeys = converting && active.isOpen
        ? await edit.step(active.exportSpaceKeys)
        : null;
    if (converting && currentKeys == null) return false;
    edit.interrupted = true;
    await edit.step(_teardownSession);
    await edit.step(_teardownRealStack);
    await edit.step(active.close);

    Future<Storage> create(StorageProtection mode) async {
      await _updateStorageRoute(() => router.create(mode, access: false));
      edit.storages.add(router.storage);
      edit.check();
      return router.storage;
    }

    Future<bool> hasCredential(Storage storage) async {
      final credential = await readSovereignCredential(storage);
      try {
        return credential.corrupt || (credential.bundle?.isNotEmpty ?? false);
      } finally {
        final bundle = credential.bundle;
        if (bundle != null) wipeSecretBytes(bundle);
      }
    }

    Future<bool> refuse() async {
      await _recoverToActive(edit: edit);
      return false;
    }

    MasterSetupIntent? creationIntent;
    IdentityStorageLocator? pendingRoot;
    Uint8List? pendingKeys;
    try {
      final bound = existingLocator == null
          ? null
          : await _existingChild(edit, existingLocator, password, label);
      if (existingLocator != null &&
          (bound == null || listEquals(currentKeys, bound.spaceKeys))) {
        return await _rejectBinding(edit, sourceLocator, currentKeys);
      }
      final master = converting
          ? await create(masterMode)
          : await _masterStorageForEdit(edit);
      final masterLocator = router.location;
      if (!await edit.step(
        () => master.open(
          password: masterMode == StorageProtection.unencrypted
              ? ''
              : masterPassword,
          createIfMissing: converting,
        ),
      )) {
        return await refuse();
      }
      if (masterSetupIsPending(
            await edit.step(
              () => master.getSetting(kPendingMasterSetupSetting),
            ),
          ) ||
          identitySetupIsPending(
            await edit.step(
              () => master.getSetting(kPendingIdentitySetupSetting),
            ),
          )) {
        await edit.step(master.close);
        return await refuse();
      }
      final existing = await edit.step(master.loadRoster);
      final hasProfile = await edit.step(master.loadProfile) != null;
      if ((converting && (existing != null || hasProfile)) ||
          (!converting && (existing == null || existing.isEmpty))) {
        await edit.step(master.close);
        return await refuse();
      }
      if (converting) {
        final config = await edit.step(master.loadNodeConfig);
        final credentialPresent = await edit.step(() => hasCredential(master));
        if (config != null || credentialPresent) {
          await edit.step(master.close);
          return await refuse();
        }
      }
      final masterKeys = await edit.step(master.exportSpaceKeys);
      if (!converting && !listEquals(masterKeys, expectedMasterKeys)) {
        // A legacy locator names a container, not one hidden space. A valid
        // password for a different master must not redirect this edit there.
        await edit.step(master.close);
        return await refuse();
      }
      pendingRoot = masterLocator;
      pendingKeys = masterKeys;
      final base =
          existing ??
          [
            RosterEntry(
              label: existingLabel,
              spaceKeys: currentKeys!,
              anonymous: _singleAnonymous,
              storageLocator: sourceLocator,
            ),
          ];
      if (base.any((entry) => entry.label == label)) {
        await edit.step(master.close);
        return await refuse();
      }
      final Storage owner;
      final List<RosterEntry> updated;
      if (bound != null || certificate != null) {
        RosterEntry row;
        if (bound != null) {
          owner = master;
          row = bound;
        } else {
          await edit.step(master.close);
          final child = await create(protection);
          final locator = router.location;
          if (!await edit.step(
            () => child.open(password: password, createIfMissing: true),
          )) {
            return await refuse();
          }
          final keys = await edit.step(child.exportSpaceKeys);
          if (identitySpaceCollides(
            masterKeys: masterKeys,
            roster: base,
            candidateKeys: keys,
          )) {
            await edit.step(child.close);
            return await refuse();
          }
          await _restoreChild(
            edit,
            child,
            locator,
            keys,
            label,
            certificate!,
            anonymous,
            autoDiscovery,
          );
          row = RosterEntry(
            label: label,
            spaceKeys: keys,
            storageLocator: locator,
            anonymous: anonymous,
          );
          await edit.step(child.close);
          await edit.step(router.refresh);
          owner = await _storageForIdentityEdit(masterLocator, edit);
          if (!await edit.step(() => owner.openWithKeys(masterKeys))) {
            return await refuse();
          }
        }
        if (identitySpaceCollides(
          masterKeys: masterKeys,
          roster: base,
          candidateKeys: row.spaceKeys,
        )) {
          await edit.step(owner.close);
          return await refuse();
        }
        updated = [...base, row];
        await edit.step(() => owner.saveRoster(updated));
      } else {
        // Persist the exact planned slot before child creation. The public
        // catalog alone cannot reconstruct the original hidden source or label.
        final plannedChild = ProfileStorageRouter.newLocation(protection);
        creationIntent = MasterSetupIntent.create(
          root: masterLocator,
          keys: masterKeys,
          base: base,
          childLocator: plannedChild,
          childLabel: label,
          childAnonymous: anonymous,
          childAutoDiscovery: autoDiscovery,
          append: !converting,
        );
        await edit.step(
          () => MasterSetupJournal.prepare(
            storage: master,
            intent: creationIntent!,
            root: masterLocator,
            keys: masterKeys,
            check: edit.check,
          ),
        );
        await edit.step(master.close);
        await _updateStorageRoute(
          () => router.select(plannedChild, create: true, access: false),
        );
        edit.storages.add(router.storage);
        edit.check();
        var child = router.storage;
        final childLocator = router.location;
        if (!await edit.step(
          () => child.open(
            password: protection == StorageProtection.unencrypted
                ? ''
                : password,
            createIfMissing: true,
          ),
        )) {
          throw const MasterSetupFailure(MasterSetupFailureKind.unavailable);
        }
        final childKeys = await edit.step(child.exportSpaceKeys);
        final hasChildProfile = await edit.step(child.loadProfile) != null;
        final hasChildRoster = await edit.step(child.loadRoster) != null;
        final childConfig = await edit.step(child.loadNodeConfig);
        final childCredentialPresent = await edit.step(
          () => hasCredential(child),
        );
        if (identitySpaceCollides(
              masterKeys: masterKeys,
              roster: base,
              candidateKeys: childKeys,
            ) ||
            hasChildProfile ||
            hasChildRoster ||
            childConfig != null ||
            childCredentialPresent ||
            masterSetupIsPending(
              await edit.step(
                () => child.getSetting(kPendingMasterSetupSetting),
              ),
            ) ||
            identitySetupIsPending(
              await edit.step(
                () => child.getSetting(kPendingIdentitySetupSetting),
              ),
            ) ||
            child is! StorageInitializationSource ||
            !await edit.step(
              () => (child as StorageInitializationSource)
                  .initializationIsBlank(),
            )) {
          await edit.step(child.close);
          final rejectedOwner = await _storageForIdentityEdit(
            masterLocator,
            edit,
          );
          if (!await edit.step(() => rejectedOwner.openWithKeys(masterKeys))) {
            throw const MasterSetupFailure(MasterSetupFailureKind.unavailable);
          }
          await edit.step(
            () => MasterSetupJournal.abortPrepared(
              storage: rejectedOwner,
              intent: creationIntent!,
              root: masterLocator,
              keys: masterKeys,
              check: edit.check,
            ),
          );
          await edit.step(rejectedOwner.close);
          return await refuse();
        }
        final MasterSetupChildProof childProof;
        {
          // The child has no personalized payload until its actual keys have
          // been recorded in the parent. Hidden spaces share one file owner, so
          // close and reopen the exact stores rather than holding both at once.
          await edit.step(child.close);
          await edit.step(router.refresh);
          final journalOwner = await _storageForIdentityEdit(
            masterLocator,
            edit,
          );
          if (!await edit.step(() => journalOwner.openWithKeys(masterKeys))) {
            throw const MasterSetupFailure(MasterSetupFailureKind.unavailable);
          }
          final recorded = await MasterSetupJournal.attachChild(
            storage: journalOwner,
            intent: creationIntent,
            childKeys: childKeys,
            root: masterLocator,
            keys: masterKeys,
            check: edit.check,
          );
          creationIntent.destroy();
          creationIntent = recorded;
          edit.check();
          await edit.step(journalOwner.close);
          child = await _storageForIdentityEdit(childLocator, edit);
          if (!await edit.step(() => child.openWithKeys(childKeys))) {
            throw const MasterSetupFailure(MasterSetupFailureKind.unavailable);
          }
          childProof = await edit.step(
            () => MasterSetupJournal.initializeChild(
              storage: child,
              intent: creationIntent!,
              child: childLocator,
              childKeys: childKeys,
              check: edit.check,
            ),
          );
        }
        await edit.step(child.close);
        await edit.step(router.refresh);
        owner = await _storageForIdentityEdit(masterLocator, edit);
        if (!await edit.step(() => owner.openWithKeys(masterKeys))) {
          throw const MasterSetupFailure(MasterSetupFailureKind.unavailable);
        }
        updated = creationIntent.copyRoster();
        edit.keys.addAll(updated.map((row) => row.spaceKeys));
        await edit.step(
          () => MasterSetupJournal.publishAndFinish(
            storage: owner,
            intent: creationIntent!,
            childProof: childProof,
            root: masterLocator,
            keys: masterKeys,
            check: edit.check,
          ),
        );
      }
      if (converting) {
        if (masterLocator is LegacyStorageLocator &&
            previousAccess == masterLocator) {
          // The legacy namespace cannot identify individual hidden spaces.
          // Its old saved password opens the former child, not the new master.
          await edit.step(_forgetStartupUnlock);
        }
        await _updateStorageRoute(router.rememberCurrentAccess);
        edit.check();
        _rememberAccessPassword(
          masterMode == StorageProtection.unencrypted ? '' : masterPassword,
        );
      } else if (router.access != previousAccess) {
        throw StateError('master access changed while adding an identity');
      }
      _setMasterKeys(masterKeys);
      _setPendingRoster(updated);
      await edit.step(owner.close);
      await edit.step(() => revokeAutoCompactAcross(updated));
      await _reEnterAfterRosterEdit(
        updated,
        label,
        await _hostAfterAddition(edit),
        edit: edit,
      );
      return state.phase == AppPhase.ready &&
          _activeLabel == label &&
          ref.read(storageProvider).isOpen;
    } on _IdentityEditEnded {
      rethrow;
    } catch (error) {
      devLog(() => 'xVeil[identity]: routed add failed (${error.runtimeType})');
      if (edit.current() &&
          creationIntent != null &&
          pendingRoot != null &&
          pendingKeys != null) {
        try {
          await edit.step(_teardownSession);
          await edit.step(_teardownRealStack);
          for (final store in edit.storages) {
            await edit.step(store.close);
          }
          await edit.step(router.refresh);
          final parent = await _storageForIdentityEdit(
            pendingRoot,
            edit,
            freshFacade: true,
          );
          if (await edit.step(() => parent.openWithKeys(pendingKeys!))) {
            final marker = await edit.step(
              () => parent.getSetting(kPendingMasterSetupSetting),
            );
            if (marker == '1') {
              // A lost native reply may have advanced the intent. Classify its
              // actual durable state instead of reopening an old active child.
              await _parkSetupRecovery(parent, false, _lifecycle);
              return false;
            }
            await edit.step(parent.close);
            if (marker == '0' && creationIntent.childKnown) {
              // Completion may be durable despite a lost reply. Never reopen
              // the prior cached membership and hide the accepted new child.
              // Ordinary authenticated unlock rereads the authoritative roster.
              _endLifecycle();
              _clearMasterSession();
              state = const AppState(AppPhase.locked);
              return false;
            }
          }
        } on _IdentityEditEnded {
          rethrow;
        } catch (_) {
          edit.check();
        }
      }
      return await refuse();
    } finally {
      creationIntent?.destroy();
      try {
        await router.refresh();
      } catch (_) {
        // Metadata read failure is not permission to replace the catalog.
      }
      if (ref.mounted) _publishStorageRoute();
    }
  }

  Future<bool> _addIdentityOwned(
    _IdentityEdit edit, {
    required IdentityStorageLocator? existingLocator,
    required IdentityCertificateInput? certificate,
    required bool? autoDiscovery,
    required String masterPassword,
    required String label,
    required String password,
    String existingLabel = 'Identity 1',
    bool anonymous = false,
  }) async {
    // Snapshot the active identity's keys BEFORE any teardown — needed only for
    // the first conversion, where the active single identity becomes the first
    // child of the brand-new master.
    final active = edit.own(ref.read(storageProvider));
    final currentKeys = active.isOpen
        ? await edit.step(() => active.exportSpaceKeys())
        : null;

    // Release EVERYTHING that holds the container: an all-online session keeps
    // the exclusive lock via its multi-space backing, and the active node keeps
    // a handle. Without this the direct open() below would hit a locked file (or
    // the session's no-op opener) and fail. After teardown, storageProvider
    // resolves to the single-space opener that can open the container directly.
    edit.interrupted = true;
    await edit.step(() => _teardownSession());
    await edit.step(() => _teardownRealStack());
    await edit.step(() => active.close());
    try {
      final storage = edit.own(ref.read(storageProvider));

      final bound = existingLocator == null
          ? null
          : await _existingChild(edit, existingLocator, password, label);
      if (existingLocator != null &&
          (bound == null || listEquals(currentKeys, bound.spaceKeys))) {
        return await _rejectBinding(
          edit,
          const LegacyStorageLocator(),
          currentKeys,
        );
      }
      // Open/create the master and decide append-vs-convert from its ON-DISK
      // state — never from in-memory session state.
      if (!await edit.step(
        () => storage.open(password: masterPassword, createIfMissing: true),
      )) {
        await edit.step(() => _recoverToActive(edit: edit));
        return false;
      }
      final existingRoster = await edit.step(() => storage.loadRoster());
      if (identitySetupIsPending(
            await edit.step(
              () => storage.getSetting(kPendingIdentitySetupSetting),
            ),
          ) ||
          masterSetupIsPending(
            await edit.step(
              () => storage.getSetting(kPendingMasterSetupSetting),
            ),
          )) {
        throw StateError('master setup is incomplete');
      }
      // "Does this space already hold an identity?" — the guard that stops a
      // roster being written over a real identity space. A DAMAGED record throws
      // into the catch below and aborts the whole conversion (audit XV-13);
      // before, it answered `false`, the clash check at [masterHasIdentity]
      // below never fired, and `saveRoster` went straight over the damaged
      // identity — turning "unreadable" into "gone".
      final masterHasIdentity =
          await edit.step(() => storage.loadProfile()) != null;
      // Capture the master's own derived keys while it is open — the collision
      // check below needs them, and re-opening just to read them would be a
      // second password derivation for nothing.
      final masterKeys = await edit.step(() => storage.exportSpaceKeys());
      await edit.step(() => storage.close());

      if ((existingLocator != null || certificate != null) &&
          (_masterKeys == null
              ? existingRoster != null
              : existingRoster == null ||
                    !listEquals(_masterKeys, masterKeys))) {
        return await _rejectBinding(
          edit,
          const LegacyStorageLocator(),
          currentKeys,
        );
      }

      // Clash: the master password opened a real IDENTITY space (has an identity,
      // no roster). Writing a roster into it would clobber that identity — abort
      // with no side effects so the UI can ask for a different master password.
      if (masterHasIdentity && existingRoster == null) {
        await edit.step(() => _recoverToActive(edit: edit));
        return false;
      }

      // First conversion (no existing master roster) needs the current identity's
      // keys to wrap it as the first child. Without them (the active space wasn't
      // open when we started) we'd write a roster of ONLY the new identity and
      // ORPHAN the existing one — abort instead of losing it.
      if (existingRoster == null && currentKeys == null) {
        await edit.step(() => _recoverToActive(edit: edit));
        return false;
      }

      // Base roster: an EXISTING master → its OWN on-disk roster (append to it); a
      // fresh master → wrap the current single identity as the first child.
      final base = <RosterEntry>[
        if (existingRoster != null)
          ...existingRoster
        else if (currentKeys != null)
          // Preserve the single identity's CURRENT anonymity when wrapping it as
          // the first child, so converting to a master never silently flips its
          // routing (the bug where the "anonymous routing" banner appeared/vanished
          // on convert). Mirrors the per-space [_singleAnonymous] preference.
          RosterEntry(
            label: existingLabel,
            spaceKeys: currentKeys,
            anonymous: _singleAnonymous,
          ),
      ];

      // Refuse a duplicate label — two roster entries with the same label would
      // break switching (it resolves an identity by label).
      if (base.any((e) => e.label == label)) {
        await edit.step(() => _recoverToActive(edit: edit));
        return false;
      }

      final Uint8List candidateKeys;
      if (bound != null) {
        candidateKeys = bound.spaceKeys;
        if (identitySpaceCollides(
          masterKeys: masterKeys,
          roster: base,
          candidateKeys: candidateKeys,
        )) {
          await edit.step(() => _recoverToActive(edit: edit));
          return false;
        }
      } else {
        // Create + name the new identity space (its node config is mined lazily on
        // first boot, like onboarding).
        if (!await edit.step(
          () => storage.open(password: password, createIfMissing: true),
        )) {
          await edit.step(() => _recoverToActive(edit: edit));
          return false;
        }

        // Derive the candidate's storage keys BEFORE the first write.
        //
        // `createIfMissing` does not create anything when the password already
        // has a space — it OPENS that space. The old order wrote an Identity
        // into whatever it opened and only then exported the keys, so re-using an
        // existing child's password overwrote that child (leaving two roster
        // entries pointing at one space), and re-using the MASTER's password
        // overwrote the master with child data — after which deleting that
        // "child" deleted the master's storage.
        //
        // Deniability boundary: this compares ONLY against the master we just
        // unlocked and the entries in its own roster — things this session
        // already legitimately sees. It must never grow to "is this password used
        // anywhere in the container", which would be a password oracle against
        // hidden identities. A collision returns the same plain `false` a
        // duplicate label already returned, so the caller learns nothing new
        // either. The comment this replaces said the design "can't deniably
        // dedupe passwords" — it can, within the roster it is editing.
        candidateKeys = await edit.step(() => storage.exportSpaceKeys());
        final candidateProfile = await edit.step(storage.loadProfile);
        final candidateRoster = await edit.step(storage.loadRoster);
        final pendingIdentity = await edit.step(
          () => storage.getSetting(kPendingIdentitySetupSetting),
        );
        final pendingMaster = await edit.step(
          () => storage.getSetting(kPendingMasterSetupSetting),
        );
        if (identitySpaceCollides(
              masterKeys: masterKeys,
              roster: base,
              candidateKeys: candidateKeys,
            ) ||
            candidateProfile != null ||
            candidateRoster != null ||
            identitySetupIsPending(pendingIdentity) ||
            masterSetupIsPending(pendingMaster)) {
          await edit.step(() => storage.close());
          await edit.step(() => _recoverToActive(edit: edit));
          return false;
        }

        if (certificate != null) {
          await _restoreChild(
            edit,
            storage,
            const LegacyStorageLocator(),
            candidateKeys,
            label,
            certificate,
            anonymous,
            autoDiscovery,
          );
        } else {
          if (autoDiscovery != null) {
            await edit.step(
              () => storage.putSetting(
                kBundledSeedsSettingKey,
                autoDiscovery.toString(),
              ),
            );
          }
          await edit.step(
            () => storage.saveProfile(UserProfile(displayName: label)),
          );
        }
        await edit.step(() => storage.close());
      }
      final roster = <RosterEntry>[
        ...base,
        bound ??
            RosterEntry(
              label: label,
              spaceKeys: candidateKeys,
              anonymous: anonymous,
            ),
      ];
      // Persist the appended roster into the (now-existing) master.
      if (!await edit.step(() => storage.open(password: masterPassword))) {
        await edit.step(() => _recoverToActive(edit: edit));
        return false;
      }
      await edit.step(() => storage.saveRoster(roster));
      // Cache the master's keys so a later roster edit (e.g. toggling anonymity)
      // works without re-unlocking — same as the unlock path does.
      _setMasterKeys(await edit.step(() => storage.exportSpaceKeys()));
      await edit.step(() => storage.close());

      // This container now holds more than one identity, so nothing in it may
      // keep an attestation that says otherwise — including the identity that
      // has just become a child of this master.
      await edit.step(() => revokeAutoCompactAcross(roster));

      _setPendingRoster(roster);
      _activeLabel = null;
      await _reEnterAfterRosterEdit(
        roster,
        label,
        await _hostAfterAddition(edit),
        edit: edit,
      );
      return state.phase == AppPhase.ready &&
          _activeLabel == label &&
          ref.read(storageProvider).isOpen;
    } catch (e) {
      devLog(() => 'xVeil[identity]: addIdentity failed -> recover: $e');
      await edit.step(() => _recoverToActive(edit: edit));
      return false;
    }
  }

  /// Create a hidden duress master containing only explicitly selected rows.
  /// Enumerable storage remains enumerable; a plaintext parent still exposes
  /// every linked key. No hidden pointer is added to the public catalog.
  Future<bool> createDecoyMaster({
    required String duressPassword,
    required List<String> includeLabels,
  }) {
    // Caller-owned lists must not widen authorization during the first await.
    final selected = List<String>.unmodifiable(includeLabels);
    return _withIdentityEdit(
      (edit) => _createDecoyMasterOwned(
        edit,
        duressPassword: duressPassword,
        includeLabels: selected,
      ),
      supportsManagedMaster: true,
    );
  }

  Future<bool> _createDecoyMasterOwned(
    _IdentityEdit edit, {
    required String duressPassword,
    required List<String> includeLabels,
  }) async {
    var roster = edit.copyRoster(_pendingRoster);
    final masterKeys = edit.copyKeys(_masterKeys);
    final included = includeLabels.toSet();
    if (roster == null ||
        masterKeys == null ||
        duressPassword.isEmpty ||
        included.isEmpty ||
        !included.every((label) => roster!.any((e) => e.label == label)) ||
        (_accessVerifier?.matches(duressPassword) ?? false)) {
      return false;
    }
    final previous = _activeLabel;
    final hosted = ref.read(sessionProvider) != null;
    final router = ref.read(profileStorageRouterProvider);
    var verified = false, written = false, settled = true;
    Storage? current;
    _stopMediaCapture();
    edit.interrupted = true;
    try {
      await edit.step(_teardownSession);
      await edit.step(_teardownRealStack);
      await edit.step(() => edit.own(ref.read(storageProvider)).close());
      current = await _masterStorageForEdit(edit);
      final parent = current;
      if (!await edit.step(() => parent.openWithKeys(masterKeys))) {
        throw StateError('duress parent credential refused');
      }
      final actual = await edit.step(parent.loadRoster);
      final erasing = await edit.step(
        () => parent.getSetting(kPendingIdentityErase),
      );
      final pending = await edit.step(
        () => parent.getSetting(kPendingMasterSetupSetting),
      );
      final pendingIdentity = await edit.step(
        () => parent.getSetting(kPendingIdentitySetupSetting),
      );
      // Never publish a duress copy from a stale/replaced cached roster or
      // over a parent with unfinished maintenance. A fresh sign-in can recover.
      if (actual == null ||
          actual.length != roster.length ||
          (erasing != null && erasing.isNotEmpty) ||
          (pending != null && pending.isNotEmpty && pending != '0') ||
          identitySetupIsPending(pendingIdentity) ||
          !List.generate(
            roster.length,
            (i) =>
                actual[i].label == roster![i].label &&
                actual[i].storageLocator == roster[i].storageLocator &&
                actual[i].anonymous == roster[i].anonymous &&
                listEquals(actual[i].spaceKeys, roster[i].spaceKeys),
          ).every((same) => same)) {
        throw StateError('duress parent changed or unfinished');
      }
      roster = actual;
      _setPendingRoster(actual);
      await edit.step(parent.close);
      verified = true;

      Future<bool> publish() async {
        // Check ONLY encrypted stores this authenticated parent already knows.
        // Never scan the public catalog or probe unrelated hidden passwords.
        final visible = <ManagedStorageLocator>{
          if (router?.access case ManagedStorageLocator(
            :final protection,
          ) when protection == StorageProtection.encrypted)
            router!.access as ManagedStorageLocator,
          for (final row in roster!)
            if (row.storageLocator case ManagedStorageLocator(
              :final protection,
            ) when protection == StorageProtection.encrypted)
              row.storageLocator as ManagedStorageLocator,
        };
        for (final locator in visible) {
          final candidate = await _storageForIdentityEdit(locator, edit);
          current = candidate;
          final collision = await edit.step(
            () => candidate.open(password: duressPassword),
          );
          await edit.step(candidate.close);
          if (collision) return false;
        }
        final hidden = await _storageForIdentityEdit(
          const LegacyStorageLocator(),
          edit,
        );
        current = hidden;
        // Every hidden space in the known roster shares this container. Disable
        // its one-space auto-compaction BEFORE publishing another hidden root.
        final unsettled = await edit.step(
          () => revokeAutoCompactAcross([
            ...roster!,
            if (router == null || router.access is LegacyStorageLocator)
              RosterEntry(label: '', spaceKeys: masterKeys),
          ]),
        );
        if (unsettled.isNotEmpty) return false;
        if (!await edit.step(
          () => hidden.open(password: duressPassword, createIfMissing: true),
        )) {
          return false;
        }
        final candidateKeys = await edit.step(hidden.exportSpaceKeys);
        final profile = await edit.step(hidden.loadProfile);
        final existing = await edit.step(hidden.loadRoster);
        final config = await edit.step(hidden.loadNodeConfig);
        final hasCredential = await edit.step(() async {
          final credential = await readSovereignCredential(hidden);
          try {
            return credential.corrupt ||
                (credential.bundle?.isNotEmpty ?? false);
          } finally {
            // Retire even a late read BEFORE edit.step checks cancellation.
            final bundle = credential.bundle;
            if (bundle != null) wipeSecretBytes(bundle);
          }
        });
        final setup = await edit.step(
          () => hidden.getSetting(kPendingMasterSetupSetting),
        );
        final erase = await edit.step(
          () => hidden.getSetting(kPendingIdentityErase),
        );
        final pendingIdentity = await edit.step(
          () => hidden.getSetting(kPendingIdentitySetupSetting),
        );
        if (identitySpaceCollides(
              masterKeys: masterKeys,
              roster: roster,
              candidateKeys: candidateKeys,
            ) ||
            profile != null ||
            existing != null ||
            config != null ||
            hasCredential ||
            (setup != null && setup.isNotEmpty && setup != '0') ||
            (erase != null && erase.isNotEmpty) ||
            identitySetupIsPending(pendingIdentity)) {
          return false;
        }
        final decoy = [
          for (final row in roster)
            if (included.contains(row.label)) row,
        ];
        if (decoy.length != included.length) return false;
        // A first durable marker prevents a failed roster write from becoming
        // an ordinary blank identity. The native create-before-marker window
        // remains part of interrupted-creation qualification, not solved here.
        await edit.step(
          () => hidden.putSetting(kPendingMasterSetupSetting, '1'),
        );
        await edit.step(() => hidden.putSetting(_autoCompactKey, '0'));
        await edit.step(() => hidden.saveRoster(decoy));
        await edit.step(
          () => hidden.putSetting(kPendingMasterSetupSetting, '0'),
        );
        await edit.step(hidden.close);
        return true;
      }

      written = await publish();
    } on _IdentityEditEnded {
      rethrow;
    } catch (error, stack) {
      errorJournal.record(
        kind: 'identity-edit',
        error: StateError('duress setup incomplete'),
        stack: stack,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      written = false;
    } finally {
      try {
        await current?.close();
      } catch (_) {
        settled = false;
      }
    }
    edit.check();
    if (!verified || !settled) {
      _endLifecycle();
      _clearMasterSession();
      state = const AppState(
        AppPhase.locked,
        unlockFailure: UnlockFailure.storageUnavailable,
      );
      return false;
    }
    await edit.step(
      () => _reEnterAfterRosterEdit(roster!, previous, hosted, edit: edit),
    );
    final restored = previous == null
        ? state.phase == AppPhase.pickingIdentity ||
              (hosted && ref.read(sessionProvider) != null)
        : state.phase == AppPhase.ready &&
              _activeLabel == previous &&
              (!hosted || ref.read(sessionProvider) != null);
    return written && restored;
  }

  /// Restore the hosting policy and active view after a failed roster edit,
  /// without leaving the other hosted identities offline.
  Future<void> _recoverToActive({required _IdentityEdit edit}) async {
    edit.check();
    edit.viewReadable = false;
    final label = _activeLabel;
    final roster = edit.copyRoster(_pendingRoster);
    if (roster != null &&
        edit.keepAllOnline &&
        ref.read(deniableBootProvider)?.storePath != null) {
      // A rejected edit must restore the hosting policy it interrupted, not
      // silently stop every identity except the visible one. Settle any
      // partially opened facade before the shared session reacquires it.
      await edit.step(_teardownSession);
      await edit.step(_teardownRealStack);
      await edit.step(() => edit.own(ref.read(storageProvider)).close());
      await _reEnterAfterRosterEdit(roster, label, true, edit: edit);
    } else if (roster != null && label != null) {
      _activeLabel = null;
      await _pickIdentityOwned(label, edit: edit);
    } else {
      // Single-identity mode: bounce to the lock screen to re-unlock cleanly.
      await edit.step(() => edit.own(ref.read(storageProvider)).close());
      _endLifecycle();
      _clearMasterSession();
      state = const AppState(
        AppPhase.locked,
        unlockFailure: UnlockFailure.storageUnavailable,
      );
    }
  }

  Future<void> _enterSession(UserProfile profile) async {
    // Taken before the first await — see [_lifecycle]. Every caller of this
    // (unlock, pick, switch, anonymity/lazy-mining reboot, proxy re-apply) can
    // be locked out from under, and all of them end here at `ready`.
    final gen = _lifecycle;
    // The container has answered by the time anything reaches here, which makes
    // this the only place the screen lock can learn what this space chose. Its
    // own build ran from the app's first frame — before the unlock screen — and
    // read a shut container; on the single-identity path nothing would ever
    // rebuild it, so the saved timeout stayed `off` for the whole run (IF-01).
    // Best-effort by construction: the read is swallowed on failure.
    await ref.read(screenLockProvider.notifier).reloadTimeout();
    if (!ref.mounted || _supersededSince(gen)) return;
    _restoreAccessVerifier();
    // Single-identity mode: load this space's persisted anonymity preference
    // BEFORE booting the node, since anonymity is fixed at boot. Master mode
    // reads the roster flag instead, so skip (the roster is authoritative).
    if (_pendingRoster == null) {
      final storage = ref.read(storageProvider);
      final v = await storage.getSetting(_kAnonymousSetting);
      _singleAnonymous = v == 'true';
      // Lazy mining is also fixed at boot; default OFF (opt-in).
      _singleLazyMining =
          (await storage.getSetting(_kLazyMiningSetting)) == 'true';
    }
    // Deniable path: now that the space is open, boot the in-process node from
    // the in-space identity (mining it on first run). Best-effort — never block
    // entering the session if the node fails. Show a "setting up" screen while
    // it provisions (the mining runs off the UI isolate; see startDeniable).
    if (ref.read(deniableBootProvider) != null &&
        ref.read(realStackProvider) == null) {
      // First run for THIS identity = no stored node config yet → startDeniable
      // will mine the identity (the slow, one-time 24-bit PoW). Flag it so the
      // screen says "creating identity" rather than the generic "preparing".
      final firstRun = await ref.read(storageProvider).loadNodeConfig() == null;
      devLog(
        () =>
            'xVeil[unlock]: preparingNode '
            '(${firstRun ? 'first-run mining' : 'node boot'})',
      );
      state = state.copyWith(
        phase: AppPhase.preparingNode,
        preparingReason: firstRun
            ? PreparingReason.firstRunMining
            : PreparingReason.node,
      );
    }
    await _ensureRealStack();
    if (_supersededSince(gen)) {
      // The node boot is the longest await the app has (first-run mining), and
      // a lock inside it has already torn down / refused whatever came up.
      // Reaching `ready` from here would leave the messenger on screen with no
      // session behind it (audit H-06).
      devLog(() => 'xVeil[session]: locked while coming up — not entering');
      return;
    }
    final stack = ref.read(realStackProvider);
    if (stack == null) {
      // Loopback / legacy: kick the placeholder controller without blocking.
      ref.read(nodeControllerProvider).start();
    }
    // ONE source for the node id, always the transport's (audit XV-06): the
    // running node's when a real stack came up, and the stand-in transport's
    // otherwise — loopback's 0xA0 in dev, fail-closed's 0xFF in a shipped build
    // with no node. Both of those are visibly not real ids, which is the point:
    // a session with no node should look like one, not wear a leftover id read
    // out of storage.
    final nodeId = stack != null
        ? stack.myInvite.nodeId
        : await ref.read(veilTransportProvider).nodeId();
    // Carry the master roster + active identity through the session so the UI
    // can offer a switcher (empty/null in single-identity mode).
    state = AppState(
      AppPhase.ready,
      identity: Identity(
        nodeId: nodeId,
        displayName: profile.displayName,
        username: profile.username,
      ),
      identities: [for (final e in _pendingRoster ?? const []) e.label],
      activeIdentity: _activeLabel,
    );
  }

  /// P2P direct-session epic: whether the node's listener may bind on all
  /// interfaces (LAN-dialable) instead of loopback. Never for an anonymous
  /// posture (P2P is hard-forbidden there — an open LAN port is a linkable
  /// beacon), and never when the stored global P2P policy is `denied`. Storage
  /// is open at `_ensureRealStack` time, so the policy setting is readable.
  Future<bool> _p2pLanListenAllowed() async {
    if (_activeAnonymous()) return false;
    String? raw;
    try {
      raw = await ref
          .read(storageProvider)
          .getSetting(kP2PGlobalPolicySettingKey);
    } catch (_) {
      return lanListenAllowed(storedPolicy: null, readFailed: true);
    }
    return lanListenAllowed(storedPolicy: raw, readFailed: false);
  }

  /// Whether the node's listener may bind beyond loopback, given what the
  /// stored global P2P policy says.
  ///
  /// Separates the two ways the setting can be missing, which the old code
  /// collapsed:
  ///
  ///  * ABSENT (`storedPolicy == null`, `readFailed == false`) — never set, so
  ///    the default applies. Denying here would break every fresh install.
  ///  * UNREADABLE (`readFailed == true`) — a transient storage error. The old
  ///    `catch` fell back to the same default, which is permissive, so a failed
  ///    read bound a LAN listener for a user who had explicitly denied P2P.
  ///    The setting exists precisely to stop that; an open LAN port is not
  ///    something to grant on a guess.
  /// Kept as a name the tests already use; the answer lives with the rest of
  /// the policy so both boot paths give the same one.
  @visibleForTesting
  static bool lanListenAllowed({
    required String? storedPolicy,
    required bool readFailed,
  }) =>
      p2p.lanListenAllowed(storedPolicy: storedPolicy, readFailed: readFailed);

  /// Build the in-process deniable stack post-unlock (storage is open) when the
  /// embedded boot is configured and not already running.
  Future<void> _ensureRealStack() async {
    if (ref.read(realStackProvider) != null) return;
    ref.read(nodeRuntimeFailureProvider.notifier).state = null;
    final boot = ref.read(deniableBootProvider);
    if (boot == null) return;
    // One shot, taken BEFORE the await rather than cleared after it.
    //
    // Clearing on success only meant a failed boot left the phrase sitting in
    // the controller, where the next unlock — of a DIFFERENT legacy or decoy
    // identity with no node config of its own — would consume it and derive
    // the SAME node identity. That binds two storage spaces which are supposed
    // not to know about each other to one identity on the wire, which is the
    // one thing deniable separation cannot survive. It also kept the secret in
    // the Dart heap across a lock.
    var identityPhrase = takePendingIdentityPhrase();
    var restoringIdentity = takePendingRestoringIdentity();
    final runtime = boot.runtimeDir;
    if (runtime == null) return;
    // Taken before the boot — the longest await in the app (see [_lifecycle]).
    final gen = _lifecycle;
    // THIS identity's answer, out of the space this boot is about to run on —
    // and the peer list built from it. Resolved once, here, so the addresses the
    // app hands the node over IPC and the `builtin_seed_policy` the node is
    // composed with can never come from two different answers. It used to be a
    // profile preference resolved inside `startDeniable`, i.e. one answer for
    // every identity in the process, decoy masters included.
    final storage = ref.read(storageProvider);
    if (await storage.getSetting(kPendingIdentitySetupSetting) == '2' &&
        identityPhrase == null) {
      IdentitySetupIntent? pending;
      Uint8List? keys;
      void check() {
        if (!ref.mounted || _supersededSince(gen)) {
          throw StateError('setup boot session ended');
        }
      }

      try {
        check();
        keys = await storage.exportSpaceKeys();
        check();
        pending = await IdentitySetupJournal.read(storage, check);
        if (pending == null) {
          throw const IdentitySetupFailure(
            IdentitySetupFailureKind.unavailable,
          );
        }
        await IdentitySetupJournal.validate(
          storage,
          pending,
          ref.read(profileStorageRouterProvider)?.location ??
              const LegacyStorageLocator(),
          keys,
          check,
          payloadComplete: true,
        );
        identityPhrase = pending.phrase;
        restoringIdentity = pending.restoring;
      } finally {
        pending?.destroy();
        if (keys != null) wipeSecretBytes(keys);
      }
    }
    if (!ref.mounted || _supersededSince(gen)) return;
    final seeds = await planIdentitySeeds(
      storage: storage,
      peersFor: boot.peersFor,
    );
    if (ref.read(bundledSeedsChoiceProvider) != seeds.useBundledSeeds) {
      // The screens read the live value; leaving it on the previous identity's
      // answer is the same lie in a different place.
      ref.read(bundledSeedsChoiceProvider.notifier).state =
          seeds.useBundledSeeds;
    }
    Future<RealVeilStack> startStack() async {
      final starter = debugDeniableStackStarter;
      if (starter != null) return starter(seeds);
      return RealVeilStack.startDeniable(
        storage: storage,
        // The acknowledged space is anchored; the multi-identity path passes
        // nothing, so a decoy's container never leaves a trace outside itself
        // (report8 M8-14).
        rollbackAnchor: PrefsRollbackAnchorStore(
          await ref.read(prefsProvider.future),
        ),
        runtimeDirBase: runtime,
        // Offset alternates after every teardown (see _teardownRealStack) so
        // a switch/relock never rebinds the just-freed port.
        listenPort: boot.listenPort + _oneActivePortOffset,
        // No offset: unlike the listener this is not rebound after a teardown,
        // and a stand sets it explicitly to keep two instances apart.
        debugMetricsPort: boot.debugMetricsPort,
        lanListen: await _p2pLanListenAllowed(),
        anonymous: _activeAnonymous(),
        lazyMining: activeLazyMining,
        // Deliberately DON'T inject `[[bootstrap_peers]]` into the node config:
        // the node dials the same nodes from its compiled-in BUILTIN_SEEDS (the
        // proven-connecting path), and injecting explicit peers made
        // veil_node_apply_config fail with ENOENT on Android (a per-peer persist
        // path that doesn't exist in the ephemeral runtime dir). Register the
        // app-supplied set through IPC after the node is connected instead;
        // this starts connectors for bundle-only seeds without the reload bug.
        bootstrapPeers: const [],
        runtimeBootstrapPeers: seeds.bootstrapPeers,
        udpReflectors: boot.udpReflectors,
        obfs4Psk: boot.obfs4Psk,
        proxy: ref.read(effectiveProxyRoutingProvider),
        identityPhrase: identityPhrase,
        restoringIdentity: restoringIdentity,
        useBundledSeeds: seeds.useBundledSeeds,
        // The ordinary boot read these and then dropped them, so the network
        // screen offered a privacy control this path did not carry out: every
        // one-active identity ran on veil's own defaults no matter what the
        // person ticked. `planIdentitySeeds` answers for THIS identity; the
        // answer has to travel with the rest of its plan.
        meetingPoints: seeds.meetingPoints,
        meetingPolicy: seeds.meetingPolicy,
      );
    }

    try {
      final stack = await startStack();
      if (_supersededSince(gen)) {
        // A lock landed while the node was coming up. It looked in
        // [realStackProvider], found nothing — because nothing was published
        // yet — and finished, reporting the app locked. Publishing here would
        // put a LIVE node and the open container behind the lock screen, and
        // [_enterSession] would walk the phase back to `ready` (audit H-06).
        // Roll the node back instead; NOTHING is published under a generation
        // that has ended.
        devLog(
          () =>
              'xVeil[deniable]: node came up after a lock — tearing it down '
              'instead of publishing it',
        );
        try {
          _retiringStacks.putIfAbsent(
            stack,
            () => _disposeStackConfirmed(stack),
          );
          await _drainRetiringStacks();
        } catch (e) {
          // The original disposal remains owned even though this superseded
          // boot must not publish. A later unlock cannot overtake its cleanup.
          devLog(() => 'xVeil[deniable]: rollback dispose failed: $e');
        }
        // Same reason as [_teardownRealStack]: the port this boot bound is now
        // in lingering teardown and the next one must not rebind it.
        _oneActivePortOffset = _oneActivePortOffset == 0 ? 64 : 0;
        return;
      }
      ref.read(realStackProvider.notifier).state = stack;
      // Real node is up — clear any pending boot status so the UI follows the
      // real controller's live state, not a stale "connecting…".
      ref.read(nodeBootStateProvider.notifier).state = null;
      // Keep the node alive when backgrounded if the user opted in (Android FGS).
      await ref
          .read(backgroundNodeProvider.notifier)
          .applyIfNodeUp(nodeUp: true);
      devLog(
        () => 'xVeil[deniable]: node up, invite=${stack.myInvite.nodeId.short}',
      );
      // Successful retries also retire a bootstrap left pending while the
      // offline UI stayed usable. No identity payload is rewritten here.
      await _finishSetupAfterBoot(storage, gen);
    } catch (e, st) {
      // A node-boot failure must not trap the user — but it must NOT be hidden
      // behind a fake "connected" either: surface it honestly (the network
      // screen shows this state + a non-blocking notice) and in the log.
      errorJournal.record(
        kind: 'node-start',
        error: e,
        stack: st,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      if (!ref.mounted || _supersededSince(gen)) return;
      if (e is RuntimeDirNotPrivate) {
        ref.read(nodeRuntimeFailureProvider.notifier).state = e;
      }
      ref.read(nodeBootStateProvider.notifier).state = NodeStatus(
        phase: NodePhase.error,
        message: 'node failed to start: $e',
        identityMaterialUnavailable:
            e is IdentityMaterialUnavailable || e is SovereignRestoreRefused,
      );
      devLog(() => 'xVeil[deniable]: boot FAILED: $e\n$st');
    }
  }

  Future<void> _finishSetupAfterBoot(Storage storage, int gen) async {
    void check() {
      if (!ref.mounted || _supersededSince(gen)) {
        throw StateError('setup boot session ended');
      }
    }

    try {
      check();
      if (await storage.getSetting(kPendingIdentitySetupSetting) != '2') return;
      check();
      await storage.putSetting(kPendingIdentitySetupSetting, '0');
      check();
      await IdentitySetupJournal.cleanup(storage, check);
    } catch (_) {
      if (!ref.mounted || _supersededSince(gen)) return;
      errorJournal.record(
        kind: 'identity-setup-cleanup',
        error: const IdentitySetupFailure(IdentitySetupFailureKind.unavailable),
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
    }
  }

  /// Bring down the OS-level VPN tunnel.
  ///
  /// The tunnel lives in the operating system, not in this process, so it
  /// survives a lock and a wipe on its own. Leaving it up after either is the
  /// opposite of what the user asked for: traffic keeps flowing through the
  /// configured exit, and on a locked device the tunnel itself is a visible
  /// statement that this machine is running xVeil (audit XV-15).
  ///
  /// Best-effort and always before the node teardown — a tunnel pointed at a
  /// node that has just gone away is worse than one shut down cleanly.
  ///
  /// [VpnController.stopForTeardown], not the UI's `stop`: this call READS the
  /// VPN provider, so in a session where nothing else touched it the lock builds
  /// the controller itself — and `stop` would then return on that fresh default
  /// state without asking the backend anything, while the restore the build just
  /// scheduled went on to adopt the very tunnel we came to kill (audit XV-H2).
  ///
  /// Returns true only when the OS said the tunnel is DOWN. A false has already
  /// been journalled, so a caller is free to ignore it; the point of returning
  /// it is that a caller which can tell the person something — the wipe's
  /// survivor list is the obvious one — no longer has to ask a second time.
  ///
  /// JOURNALLED, not logged. Both failure paths here used to be [devLog] alone,
  /// and `devLog` is compiled out of a release build (see `core/log.dart`): in
  /// a shipped app an OS tunnel that survived a lock or a wipe left NO trace
  /// anywhere. The node half of the same teardown records `node-stop-abandoned`
  /// for exactly this situation, and of the two halves this is the one that
  /// keeps routing the person's traffic while the app says it is locked. The
  /// journal is in RAM and never exports the message, so recording it costs
  /// nothing a deniable app cares about.
  /// Legs of the CURRENT teardown that did not confirm they finished. Each
  /// teardown entry point clears it first; [lastTeardown] is what it became.
  final List<String> _incomplete = [];
  // An unpublished boot or unconfirmed close still owns native resources.
  // Keep it reachable after providers are cleared, until actual release.
  final Set<MultiIdentitySession> _retiringSessions = {};
  // Clearing the UI provider does not release a stack. Preserve its original
  // dispose future across a bounded wait, failure and subsequent lock/unlock.
  // Do not replay a failed disposer that may have consumed native handles.
  final Map<RealVeilStack, Future<bool>> _retiringStacks = {};

  /// The verdict of the last [lock], [startOver] or [wipeContainers].
  ///
  /// Read by the API's lock handler, which otherwise answers `locked: true`
  /// for a boundary that is not closed (report17 XV17-M14).
  TeardownOutcome get lastTeardown => _lastTeardown;
  TeardownOutcome _lastTeardown = TeardownOutcome.clean;

  /// Stop the tunnel and RECORD it when it would not stop.
  Future<void> _stopVpnTunnelRecorded() async {
    if (!await _stopVpnTunnel()) _incomplete.add('vpn');
  }

  Future<bool> _stopVpnTunnel() async {
    // What went wrong, phrased for the journal. Null means the OS confirmed it.
    String? incomplete;
    try {
      final phase = await ref
          .read(vpnControllerProvider.notifier)
          .stopForTeardown()
          // Bounded: the tunnel lives behind a platform channel, and a wipe
          // that hangs because the VPN plugin is unresponsive is worse than
          // one that leaves the tunnel up — the user asked for their data
          // gone, and that part does not depend on the OS answering.
          .timeout(const Duration(seconds: 3));
      // A backend can report `error` without throwing, and that used to pass
      // unnoticed: the tunnel stays up and nothing in the log says so.
      //
      // `unsupported` is NOT that case, and treating it as one was its own
      // defect. It means the boundary found no packet engine to talk to —
      // there is no tunnel on this platform, which is the strongest form of
      // "nothing is running" a stop can return. Counting it as a survivor put
      // "the tunnel or the node may be running" on the wipe screen of every
      // build that ships without the tunnel extension, including every ad-hoc
      // macOS one (reported from the field, 2026-09-14). Frightening someone
      // about a tunnel their machine cannot run is not caution; it is a false
      // alarm on the one screen that must be believed.
      if (phase != VpnBackendPhase.stopped &&
          phase != VpnBackendPhase.unsupported) {
        incomplete = 'the backend answered ${phase.name}';
      }
    } catch (e) {
      // The timeout above lands here too, and it is the case that matters
      // most: a VPN plugin that never answers is precisely the arrangement in
      // which the tunnel is still up. Both are the same outcome to the person.
      incomplete = 'the stop did not return: $e';
    }
    if (incomplete == null) return true;
    devLog(
      () => 'xVeil[vpn]: tunnel did not stop during lock/wipe — $incomplete',
    );
    // The consequence FIRST, the cause after it: the journal truncates a long
    // message from the end, and what a reader must not lose is what this means
    // for the person rather than which exception said so.
    errorJournal.record(
      kind: 'vpn-stop-incomplete',
      error: StateError(
        'traffic may still be routed through the configured exit while the app '
        'presents itself as locked: $incomplete',
      ),
      atMs: DateTime.now().millisecondsSinceEpoch,
    );
    return false;
  }

  Future<void> lock() async {
    if (_managedWipeSealed) {
      throw const ManagedProfileWipeFailure();
    }
    _endingSessions++;
    try {
      await _lockOwned();
    } finally {
      _endingSessions--;
    }
  }

  /// UI callbacks rely on the lock screen to show an incomplete teardown.
  Future<void> lockFromUi() async {
    try {
      await lock();
    } catch (error) {
      devLog(
        () => 'xVeil[lock]: UI lock did not complete (${error.runtimeType})',
      );
    }
  }

  Future<void> _lockOwned() async {
    // FIRST, before any await and before anything is torn down: end the
    // lifecycle. What this teardown cannot see — a node or a hosted session
    // still mid-boot, published only after the await it is sitting in — now
    // refuses to publish itself and rolls back on its own (audit H-06).
    _endLifecycle();
    // Synchronously, in the same stretch as the lifecycle end: a microphone
    // still capturing behind a lock screen is the plainest form of the thing
    // this screen exists to prevent.
    _stopMediaCapture();
    // Timestamped phases: a lock that takes seconds points at whichever step
    // stalled (a busy storage worker on close is the prime suspect for the
    // "won't unlock until restart" report — see WorkerKvLogStore.close).
    final timing = Stopwatch()..start();
    int ms() => timing.elapsedMilliseconds;
    devLog(() => 'xVeil[lock]: begin');
    // Answer deliberately NOT folded into `firstError` below. A surviving
    // tunnel is REPORTED — `_stopVpnTunnel` journals what it means for the
    // person, and the screen says so — but it does not fail the lock: parking
    // someone on an unlocked-looking screen because the OS would not answer is
    // its own failure, and in a deniable app the wrong screen is a disclosure.
    // The decision is pinned by `a backend that reports it did not stop is
    // journalled`; audit report12 X-H2 asks for the opposite and is answered
    // here rather than followed.
    _incomplete.clear();
    await _stopVpnTunnelRecorded();
    // A phrase that never reached a node boot (the user finished onboarding
    // and locked before the stack came up) must not outlive the session that
    // produced it — the next unlock may be a different identity entirely.
    takePendingIdentityPhrase();
    if (!await _dropPostedNotifications()) {
      _incomplete.add('notifications');
    }
    // The session is over, so the screen lock has nothing left to cover — and
    // must not carry this session's password recogniser into the next one,
    // which may well be a different identity entirely.
    ref.read(screenLockProvider.notifier).forgetSession();
    _forgetAccessVerifier();
    // EVERY LEG RUNS (audit XV-08). These were a plain `await` chain, so the
    // first failure skipped all of it: a session that would not stop left the
    // node running, the runtime dir populated, the container OPEN and the
    // master keys in memory — while the UI moved to `locked`. A lock that
    // reports success with the container still open is the one failure this
    // screen exists to prevent.
    //
    // Independent legs, errors collected. The first error is rethrown after
    // everything has been attempted, so the caller still learns something went
    // wrong — it just no longer decides how much cleanup happened.
    Object? firstError;
    StackTrace? firstStack;
    Future<void> leg(String name, Future<void> Function() run) async {
      try {
        await run();
      } catch (e, st) {
        devLog(() => 'xVeil[lock]: $name FAILED: $e');
        _incomplete.add('leg:$name');
        firstError ??= e;
        firstStack ??= st;
      }
    }

    // all-online: stop every node + release the lock
    await leg('teardownSession', _teardownSession);
    await leg('teardownRealStack', _teardownRealStack);
    devLog(() => 'xVeil[lock]: node/session torn down (+${ms()}ms)');
    await leg('stopBackgroundService', _stopBackgroundService);
    await leg('cleanRuntimeBase', _cleanRuntimeBase);
    await leg('closeStorage', () => ref.read(storageProvider).close());
    devLog(() => 'xVeil[lock]: storage closed (+${ms()}ms)');
    // Sensitive references go regardless of what failed above: keys held after
    // a partial lock are the worst outcome of all, and dropping them costs
    // nothing even when the container is somehow still open.
    _clearMasterSession();
    _lastTeardown = TeardownOutcome(List.unmodifiable(_incomplete));
    state = const AppState(AppPhase.locked);
    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStack ?? StackTrace.current);
    }
  }

  /// Drop the cached SpaceKeys — after overwriting them (audit XV-22).
  ///
  /// These are the real thing: each one opens a space without a password. They
  /// used to be dropped by reference alone, which hands the bytes to the
  /// collector intact and leaves them readable in the heap until something
  /// happens to reuse that memory. On a LOCK — which is a person saying "I am
  /// done, protect this" — that is the wrong default.
  ///
  /// This is best-effort and the honest bound is in lib/core/secret_wipe.dart:
  /// a moving collector may already have copied these buffers, and this cannot
  /// reach the copies. It removes the copy we hold, which is the one we can.
  ///
  /// Safe here because every caller has already torn the session down, so
  /// nothing is still reading through these buffers.
  void _clearMasterSession() {
    _forgetSetupRecovery();
    _forgetEraseRecovery();
    _forgetAccessVerifier();
    _setPendingRoster(null); // drop cached child keys
    _setMasterKeys(null); // drop cached master keys
    _activeLabel = null;
  }

  /// Every key buffer this controller currently holds.
  ///
  /// Consulted AFTER a swap, so a buffer the new value adopted from the old
  /// one shows up as live and is left alone.
  Iterable<Uint8List> get _liveKeyBuffers sync* {
    final master = _masterKeys;
    if (master != null) yield master;
    for (final entry in _pendingRoster ?? const <RosterEntry>[]) {
      yield entry.spaceKeys;
    }
  }

  /// Zero the key buffers in [candidates] that nothing still holds.
  ///
  /// Compared by IDENTITY, never by content (audit report10 X-04). A roster
  /// edit builds new [RosterEntry] objects around the SAME `spaceKeys` buffers,
  /// so entry-level comparison would miss the aliasing entirely — and content
  /// equality is worse than useless here: the old and new buffers hold the same
  /// key bytes, so an equality check would find every buffer "still live" and
  /// wipe nothing, while looking exactly like a working fix.
  void _releaseKeys(Iterable<Uint8List?> candidates) {
    final live = _liveKeyBuffers.toList();
    for (final candidate in candidates) {
      if (candidate == null) continue;
      if (live.any((held) => identical(held, candidate))) continue;
      wipeSecretBytes(candidate);
    }
  }

  /// Replace the cached roster, wiping whatever the old one held alone.
  ///
  /// The single owner of that field. It used to be a plain assignment in six
  /// places, and `loadRoster` hands back FRESH buffers every call — so every
  /// anonymity toggle, bind, unbind, delete and addIdentity abandoned a whole
  /// set of child space keys intact in the heap. Only the buffers still
  /// referenced at lock time were ever zeroed, which meant a session with a few
  /// roster edits left several full sets readable after the container closed.
  ///
  /// Assign first, release second: the live set is read after the swap, so an
  /// adopted buffer is skipped without the caller having to say which.
  void _setPendingRoster(List<RosterEntry>? next) {
    final previous = _pendingRoster;
    _pendingRoster = next;
    if (previous == null) return;
    _releaseKeys([for (final entry in previous) entry.spaceKeys]);
  }

  /// Replace the cached master keys, wiping the old buffer unless it was
  /// adopted. Same rule as [_setPendingRoster].
  void _setMasterKeys(Uint8List? next) {
    final previous = _masterKeys;
    _masterKeys = next;
    if (previous == null) return;
    _releaseKeys([previous]);
  }

  /// The cached master SpaceKeys, for tests that check they are ZEROED — not
  /// merely dropped — by [lock] and the wipe paths. Hands back the live buffer
  /// on purpose: a copy would prove nothing about the original.
  @visibleForTesting
  Uint8List? get debugMasterKeys => _masterKeys;

  /// The cached child SpaceKeys, same purpose as [debugMasterKeys].
  @visibleForTesting
  List<RosterEntry>? get debugRoster => _pendingRoster;

  /// Tear down an all-online session (all nodes + messaging + the shared lock)
  /// and clear its providers. No-op when there is no session.
  Future<void> _teardownSession() =>
      _withProviderServicesDrained(_teardownSessionResources);

  Future<void> _withProviderServicesDrained(
    Future<void> Function() teardown,
  ) async {
    Object? firstError;
    StackTrace? firstStack;
    try {
      await ref.read(sessionServiceOwnerProvider).drain();
    } catch (error, stack) {
      firstError = error;
      firstStack = stack;
    }
    // A failed service must not skip stopping the node/releasing the session.
    try {
      await teardown();
    } catch (error, stack) {
      firstError ??= error;
      firstStack ??= stack;
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack!);
    }
  }

  Future<void> _teardownSessionResources() async {
    final session = ref.read(sessionProvider);
    if (session == null && _retiringSessions.isEmpty) return;
    ref.read(sessionProvider.notifier).state = null;
    ref.read(activeIdentityProvider.notifier).state = null;
    if (session != null) {
      // The selected identity's local boot error must not follow a locked
      // session (or a replacement session) into another identity's screen.
      ref.read(nodeRuntimeFailureProvider.notifier).state = null;
      ref.read(nodeBootStateProvider.notifier).state = NodeStatus.stopped;
      _retiringSessions.add(session);
    }
    for (final session in _retiringSessions.toList()) {
      await _disposeTrackedSession(session);
      // "Locked" is a claim about the network, not only about the screen. A
      // teardown step that ran out of its budget was abandoned so the container
      // lock could still be released — the right trade — but the node it was
      // stopping keeps its sockets and its network identity, and its handle is
      // gone from the session, so nothing can ask it to stop again. That has to
      // be recorded rather than left to a debug log nobody reads.
      if (!session.containerLockReleased) {
        // The container is still locked by this process. Whoever is about to say
        // "locked" or "wiped" has to carry that: it is the fact behind every
        // later "correct password but won't unlock".
        _incomplete.add('container-lock-unknown');
      }
      final abandoned = session.abandonedTeardowns;
      if (abandoned.isNotEmpty) {
        _incomplete.add('session');
        devLog(
          () =>
              'xVeil[lock]: ${abandoned.length} teardown step(s) abandoned; a '
              'node may still hold its sockets: ${abandoned.join(", ")}',
        );
        errorJournal.record(
          kind: 'teardown-abandoned',
          error: StateError(
            'teardown abandoned after its budget: ${abandoned.join(", ")} — the '
            'session is gone from the app while a node may still be running',
          ),
          atMs: DateTime.now().millisecondsSinceEpoch,
        );
      }
    }
  }

  Future<void> _disposeTrackedSession(MultiIdentitySession session) async {
    _retiringSessions.add(session);
    var completed = false;
    try {
      await session.disposeAll();
      completed = true;
    } finally {
      if (completed &&
          session.containerLockReleased &&
          session.abandonedTeardowns.isEmpty) {
        _retiringSessions.remove(session);
      }
    }
  }

  Future<void> _drainRetiringSessions() async {
    await _drainRetiringStacks();
    for (final session in _retiringSessions.toList()) {
      await _disposeTrackedSession(session);
      if (_retiringSessions.contains(session)) {
        throw StateError('previous identity teardown was not confirmed');
      }
    }
  }

  Future<void> _teardownRealStack() =>
      _withProviderServicesDrained(_teardownRealStackResources);

  Future<void> _teardownRealStackResources() async {
    // The owner has joined current and already-retired fallback providers while
    // their native ratchet handles and storage were still open.
    final stack = ref.read(realStackProvider);
    if (stack != null) {
      // Both of these happen BEFORE the dispose, and the order is the fix.
      //
      // `dispose` can be abandoned — `_boundedTeardown` gives it fifteen
      // seconds — and everything after the await used to be skipped when it
      // was. That left the provider holding a dying stack, and
      // `_ensureRealStack` returns early on a non-null provider: the app then
      // ran with no node while believing it had one. Worse, when the abandoned
      // dispose finally returned it cleared the provider — by then possibly a
      // NEW session's stack (report9 X-16).
      //
      // Clearing first also means the port offset must flip first, or a reboot
      // during a hung dispose picks the port the dying node still holds and
      // stalls ~90s on the bind. The port this node held is in lingering
      // teardown; alternate between two ports well clear of the all-online
      // range. The listen address is composed fresh per boot and exchanged
      // in-band, so nothing persisted goes stale.
      ref.read(realStackProvider.notifier).state = null;
      _oneActivePortOffset = _oneActivePortOffset == 0 ? 64 : 0;
      _retiringStacks.putIfAbsent(stack, () => _disposeStackConfirmed(stack));
    }
    await _drainRetiringStacks();
  }

  Future<bool> _disposeStackConfirmed(RealVeilStack stack) async {
    var confirmed = true;
    try {
      await stack.dispose();
    } finally {
      final controller = stack.controller;
      confirmed =
          controller is! EmbeddedNodeController ||
          !controller.lastStopWasAbandoned;
      if (!confirmed) {
        errorJournal.record(
          kind: 'node-stop-abandoned',
          error: StateError(
            'the node stop ran out of its budget and the thread was detached '
            '— the app is presenting itself as locked while a node may still '
            'be running',
          ),
          atMs: DateTime.now().millisecondsSinceEpoch,
        );
      }
    }
    // This result belongs to the original stop. Never replace it with a later
    // mutable "last stop" observation from a reused controller.
    return confirmed;
  }

  Future<void> _drainRetiringStacks() async {
    Object? firstError;
    StackTrace? firstStack;
    for (final entry in _retiringStacks.entries.toList()) {
      try {
        final stopped = await entry.value.timeout(
          _teardownBudget,
          onTimeout: () {
            if (!_incomplete.contains('node')) _incomplete.add('node');
            // Keep the original disposal in the map. A later check must
            // join that work before accepting retirement as complete.
            final error = TimeoutException(
              'node teardown is still finishing',
              _teardownBudget,
            );
            errorJournal.record(
              kind: 'node-stop-pending',
              error: error,
              atMs: DateTime.now().millisecondsSinceEpoch,
            );
            throw error;
          },
        );
        if (!stopped) {
          // This native stop consumed the handle while detaching its thread.
          // Neither an empty provider nor another check proves it stopped.
          _incomplete.add('node');
          throw StateError('native node stop was not confirmed');
        }
        _retiringStacks.remove(entry.key);
      } catch (error, stack) {
        final controller = entry.key.controller;
        if (controller is EmbeddedNodeController &&
            controller.lastStopWasAbandoned &&
            !_incomplete.contains('node')) {
          _incomplete.add('node');
        }
        firstError ??= error;
        firstStack ??= stack;
      }
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError, firstStack ?? StackTrace.current);
    }
  }

  /// Stop the background foreground service on teardown — nothing should keep
  /// the process (or its notification) alive once locked.
  ///
  /// This used to say "no node is running once locked". That is what the
  /// teardown intends and not what it guarantees: a dispose that runs out of
  /// its budget is abandoned so the container lock can still be released, and
  /// the node it was stopping keeps running. [_teardownSession] records when
  /// that happens.
  Future<void> _stopBackgroundService() async {
    await ref
        .read(backgroundNodeProvider.notifier)
        .applyIfNodeUp(nodeUp: false);
  }

  Future<void> _cleanRuntimeBase() async {
    final base = ref.read(deniableBootProvider)?.runtimeDir;
    if (base != null) await removeOwnedRuntimeBaseIfEmpty(base);
  }

  Future<void> _forgetStartupUnlock({bool verifyAbsence = false}) async {
    final locator = ref.read(storageAccessLocatorProvider);
    final vault = ref.read(quickUnlockVaultProvider);
    final managedSiblings = [
      for (final entry
          in ref.read(profileStorageRouterProvider)?.catalog.identities ?? [])
        entry.locator,
    ].whereType<ManagedStorageLocator>().toList(growable: false);
    final prefs = await ref.read(prefsProvider.future);
    // The preference controls whether to OFFER quick entry. It cannot prove
    // OS-vault absence after preference loss or an interrupted enrollment.
    if (verifyAbsence || startupUnlockConsented(prefs, locator)) {
      await vault.forget().timeout(const Duration(seconds: 15));
      if (!await clearStartupUnlockConsent(
        prefs,
        locator,
        managedSiblings: managedSiblings,
      )) {
        throw StateError('Saved sign-in removal not recorded');
      }
    }
    ref.invalidate(startupUnlockOptionsProvider);
  }

  // Browsing setup must not revoke the current quick-unlock credential.
  void showSetupChoices() {
    if (state.phase != AppPhase.locked || _selectionBlocked) return;
    state = const AppState(AppPhase.onboarding, openSetupChoices: true);
  }

  void cancelSetupChoices() {
    if (state.phase == AppPhase.onboarding &&
        state.openSetupChoices &&
        !_selectionBlocked) {
      state = const AppState(AppPhase.locked);
    }
  }

  /// Escape hatch from the lock screen: forget the onboarded flag and return to
  /// onboarding (e.g. forgotten password, or a moved/missing container). The
  /// existing container file is left untouched on disk — deniability means we
  /// can't and shouldn't prove it exists; the user simply sets up anew.
  Future<void> startOver() async {
    if (_managedWipeSealed) {
      throw const ManagedProfileWipeFailure();
    }
    _endingSessions++;
    try {
      await _startOverOwned();
    } finally {
      _endingSessions--;
    }
  }

  Future<void> _startOverOwned() async {
    _endLifecycle(); // same window as [lock] — see [_lifecycle]
    _stopMediaCapture();
    _incomplete.clear();
    try {
      await _forgetStartupUnlock();
    } catch (_) {
      await lock();
      rethrow;
    }
    await _stopVpnTunnelRecorded();
    await _teardownSession();
    await _teardownRealStack();
    await _stopBackgroundService();
    await _cleanRuntimeBase();
    await ref.read(storageProvider).close();
    _clearMasterSession();
    // A marker write accepted before startOver may still land after its
    // lifecycle ended. Let it settle before removing that launch marker.
    await _reopenMarkerInFlight;
    final prefs = await ref.read(prefsProvider.future);
    await prefs.remove(_onboardedKey());
    await prefs.remove(_kStorageModeKey);
    // The NETWORK POSTURE goes too (audit XV-15). A wipe that leaves the proxy
    // exit, the VPN app list, CIDR and DNS, the preview mode and the
    // always-online choice behind is not the wipe the confirmation promised:
    // someone who wiped because they had to would still have all of it on
    // disk, in plaintext, readable without opening anything.
    for (final key in kIdentityPosturePrefKeys) {
      await prefs.remove(identityScopedPrefKey(key));
    }
    _lastTeardown = TeardownOutcome(List.unmodifiable(_incomplete));
    state = const AppState(AppPhase.onboarding);
  }

  /// The way back in, for a device that already has a container.
  ///
  /// [startOver] is a ONE-WAY DOOR without this, and it does not say so. It
  /// promises "your existing data is not deleted, but you will need its
  /// password to reach it again" and then removes the only screen that takes
  /// that password: the onboarded flag is gone, so the next boot lands on
  /// onboarding, and onboarding offers create, restore, link and archive —
  /// four ways to make a NEW identity and none to open the one that is here.
  /// Reported from the field, by someone who pressed it to look: "начать всё
  /// заново → дошел до 24 слов → вернулся и теперь не могу открыть контейнер".
  ///
  /// Nothing was lost. The container file was never touched, and this is the
  /// screen it was always waiting for.
  ///
  /// Deniability is not weakened. A person who types a password here learns
  /// exactly what they learn on the lock screen — whether that password opens
  /// something — and an install with nothing on it answers no, at the same
  /// cost. What would have leaked is the opposite: an entry that appeared only
  /// when a container existed.
  ///
  /// Returns true only for an admitted, authenticated reopening with its launch
  /// marker saved. A busy or wrong-password attempt writes no marker.
  Future<bool> reopenExistingContainer(String password) async {
    if (_endingSessions != 0 ||
        _identityViewInFlight != null ||
        _identityEditInFlight != null ||
        _unlockInFlight ||
        _onboardingInFlight != null ||
        _manualCompactionBlocksUnlock ||
        _compactionInFlight != null ||
        _wipeInFlight != null ||
        _compactionCollectionInFlight != null ||
        _compactionProbeInFlight != null) {
      return false;
    }
    final gen = _lifecycle;
    final finished = Completer<void>();
    // Claim the same admission as ordinary unlock before the first await.
    // Calling public unlock from here would silently discard our own attempt.
    _unlockInFlight = true;
    _reopenInFlight = finished.future;
    try {
      var marked = false;
      await _unlockInner(
        password,
        onOpened: () async {
          marked = await _markReopenedContainer(gen);
          return marked;
        },
      );
      if (!ref.mounted || _supersededSince(gen)) return false;
      if (state.phase == AppPhase.locked && state.unlockError) {
        state = const AppState(AppPhase.onboarding);
        return false;
      }
      return marked &&
          (state.phase == AppPhase.ready ||
              state.phase == AppPhase.pickingIdentity ||
              state.phase == AppPhase.identityDamaged);
    } finally {
      _unlockInFlight = false;
      _reopenInFlight = null;
      finished.complete();
    }
  }

  Future<bool> _markReopenedContainer(int lifecycle) async {
    final finished = Completer<void>();
    _reopenMarkerInFlight = finished.future;
    try {
      final prefs = await ref.read(prefsProvider.future);
      if (!ref.mounted || _supersededSince(lifecycle)) return false;
      final key = _onboardedKey();
      final previous = prefs.getBool(key);
      try {
        if (!await prefs.setBool(key, true)) {
          throw StateError('preference store refused the reopening marker');
        }
      } catch (error, stack) {
        // SharedPreferences also changes its RAM cache before persistence.
        // Restore the exact previous value, not an unconditional deletion.
        final restored = previous == null
            ? await prefs.remove(key)
            : await prefs.setBool(key, previous);
        if (!restored) {
          throw StateError('reopening marker rollback was not recorded');
        }
        Error.throwWithStackTrace(error, stack);
      }
      return ref.mounted && !_supersededSince(lifecycle);
    } finally {
      _reopenMarkerInFlight = null;
      finished.complete();
    }
  }

  /// IRREVERSIBLE WIPE: delete the on-disk container, destroying EVERY identity
  /// it holds — including any hidden/decoy master — then return to onboarding.
  ///
  /// Unlike [startOver], which only forgets that this device set up a container
  /// (the encrypted file is left intact, so the same password still opens it
  /// later), this scrubs the file itself. There is NO recovery: by design the
  /// spaces are unrecoverable without the container. The UI must gate this
  /// behind an explicit, clearly-worded confirmation.
  /// Destroy everything, and say what survived (audit report11 XV-H3).
  ///
  /// Every step here is best-effort by design — a wipe that aborts halfway
  /// because one directory was locked would leave MORE behind than one that
  /// carries on. What was wrong was not the tolerance, it was the silence: the
  /// phase flipped to onboarding unconditionally, the function returned
  /// nothing, and a person whose container was still on disk was shown the
  /// same screen as one whose container was gone.
  ///
  /// The returned list names what is still there, checked by looking rather
  /// than by trusting the delete call. Empty means empty.
  Future<List<String>> wipeContainers() {
    final pending = _wipeInFlight;
    if (pending != null) return pending;
    final completed = Completer<List<String>>();
    // Claim the boundary before the first await. A new unlock or compaction
    // cannot enter while we wait for an earlier native rename to settle.
    _wipeInFlight = completed.future;
    Future<void> run() async {
      try {
        completed.complete(await _wipeContainersOwned());
      } catch (error, stack) {
        completed.completeError(error, stack);
      } finally {
        _wipeInFlight = null;
      }
    }

    unawaited(run());
    return completed.future;
  }

  ManagedProfileWipe? _managedWipe;
  bool _managedWipeSealed = false;
  Future<void>? _managedModelDrain;

  Future<List<String>> _wipeManagedProfile(
    ProfileStorageRouterOwner owner,
  ) async {
    try {
      if (_managedWipe == null) {
        final preferences = ProfilePreferencesLifetime.current();
        final source = preferences.legacyPreferences;
        if (source == null) {
          // An unbound/mocked preference backend cannot authorize whole-profile
          // deletion, including an otherwise empty managed catalog.
          throw StateError('managed storage requires owned profile erasure');
        }
        if (!_managedWipeSealed) {
          _managedWipeSealed = true;
          _endingSessions++;
          _endLifecycle();
          _stopMediaCapture();
          _managedModelDrain = ref.read(profileModelWorkProvider).retire();
        }
        state = const AppState(
          AppPhase.profileErasureRecovery,
          erasureBusy: true,
        );
        final runtime = ref.read(deniableBootProvider)?.runtimeDir;
        Future<void> verifyRuntime() async {
          if (runtime != null &&
              FileSystemEntity.typeSync(runtime, followLinks: false) !=
                  FileSystemEntityType.notFound) {
            throw const ManagedProfileWipeFailure();
          }
        }

        final job = _managedWipe = ManagedProfileWipe(
          router: owner,
          preferences: preferences,
          source: source,
          secretStore: ref.read(quickUnlockSecretStoreProvider),
          authentication: ref.read(localScreenAuthenticationProvider),
          retireBackground: ref
              .read(backgroundServiceProvider)
              .retireForErasure,
          verifyOtherDataAbsent: verifyRuntime,
          quiesce: () async {
            _incomplete.clear();
            Future<void> leg(String name, Future<void> Function() work) async {
              try {
                await work();
              } catch (_) {
                _incomplete.add('leg:$name');
              }
            }

            ref.read(opaqueNotificationPayloadsProvider).clear();
            ref.read(notificationOwnersProvider).clear();
            ref.read(screenLockProvider.notifier).forgetSession();
            takePendingIdentityPhrase();
            await leg('vpn', _stopVpnTunnelRecorded);
            await leg(
              'notifications',
              () => ref.read(notificationServiceProvider).cancelAllConfirmed(),
            );
            await leg('session', _teardownSession);
            await leg('node', _teardownRealStack);
            await leg('accepted-work', waitForCompaction);
            await leg('late-session', _drainRetiringSessions);
            await leg('model-work', () async => await _managedModelDrain);
            await leg('storage', () => ref.read(storageProvider).close());
            await leg('runtime', _cleanRuntimeBase);
            _clearMasterSession();
            _lastTeardown = TeardownOutcome(List.unmodifiable(_incomplete));
            if (_incomplete.isNotEmpty) throw const ManagedProfileWipeFailure();
          },
        );
        ref.onDispose(() => unawaited(job.close().catchError((Object _) {})));
      }
      state = const AppState(
        AppPhase.profileErasureRecovery,
        erasureBusy: true,
      );
      await _managedWipe!.resume();
      if (!ref.mounted) throw const ManagedProfileWipeFailure();
      // Every old facade stays sealed. Only fresh preferences, router storage
      // and model admission are published after the actual native release.
      ref.invalidate(prefsProvider);
      ref.invalidate(quickUnlockVaultProvider);
      ref.invalidate(startupUnlockOptionsProvider);
      ref.invalidate(profileModelWorkProvider);
      ref.invalidate(whisperModelControllerProvider);
      ref.invalidate(translationModelsControllerProvider);
      ref.invalidate(localeProvider);
      ref.invalidate(themeProvider);
      ref.invalidate(backgroundNodeProvider);
      ref.invalidate(backgroundServiceProvider);
      ref.invalidate(keepAllOnlineProvider);
      ref.invalidate(proxyRoutingProvider);
      ref.invalidate(vpnControllerProvider);
      _publishStorageRoute();
      await ref.read(prefsProvider.future);
      _managedWipeSealed = false;
      _endingSessions--;
      _managedWipe = null;
      _managedModelDrain = null;
      state = const AppState(AppPhase.onboarding);
      return const [];
    } catch (_) {
      if (_managedWipeSealed && ref.mounted) {
        state = const AppState(AppPhase.profileErasureRecovery);
      }
      rethrow;
    }
  }

  Future<List<String>> _wipeContainersOwned() async {
    final owner = ref.read(profileStorageRouterOwnerProvider);
    if (owner != null) return _wipeManagedProfile(owner);
    if (ref.read(profileStorageRouterProvider) != null) {
      // An empty visible catalog may still coexist with a hidden container.
      // Every managed profile needs the full owned-erasure protocol; never
      // fall through to the legacy best-effort delete while its router lives.
      throw StateError('managed storage requires owned profile erasure');
    }
    // A model installer can publish after cancellation (or have passed its last
    // cancellation check already). Seal new admission synchronously and join
    // every accepted operation before deleting models or their consent prefs.
    final modelWorkDrained = ref.read(profileModelWorkProvider).retire();
    _endLifecycle(); // invalidate pending unlocks before the first await
    _stopMediaCapture();
    _incomplete.clear();
    var quickUnlockRemoved = false;
    try {
      await _forgetStartupUnlock(verifyAbsence: true);
      quickUnlockRemoved = true;
    } catch (_) {
      /* reported as a remaining OS credential below */
    }
    await _stopVpnTunnelRecorded();
    await _teardownSession();
    await _teardownRealStack();
    await _stopBackgroundService();
    await _cleanRuntimeBase();
    // Guarded, unlike everything after it used to be. A wedged storage worker
    // threw here and took the whole rest of the wipe with it — including the
    // container delete on the very next lines. The one step whose failure
    // could skip the deletion was the one step with no handler.
    try {
      await ref.read(storageProvider).close();
    } catch (e) {
      devLog(() => 'xVeil[wipe]: storage close failed, deleting anyway: $e');
    }
    _clearMasterSession();

    // Deleting before an accepted rewrite's final rename merely unlinks the
    // old inode: the worker can then publish a complete container at this
    // same path again. Its failure is quiescent too, so deletion still runs.
    // Do not time out this barrier and claim the file cannot reappear.
    await waitForCompaction();
    await modelWorkDrained;

    // Delete the container file when we know its path (native/deniable build).
    // On the in-memory/loopback path there is no file — startOver semantics.
    final path = ref.read(deniableBootProvider)?.storePath;
    if (path != null) {
      try {
        final f = File(path);
        if (await f.exists()) await f.delete();
      } catch (e) {
        devLog(() => 'xVeil[wipe]: failed to delete container at $path: $e');
      }
      try {
        await removeContainerRewriteFiles(path);
      } catch (e) {
        devLog(() => 'xVeil[wipe]: rewrite temporary cleanup failed: $e');
      }
      // The large-file tier lives BESIDE the container, not inside it, so
      // deleting the container left the whole blob directory standing (audit
      // XV-11). The ciphertext is unreadable once the keys go with the volume,
      // but "unreadable" is not "absent": the file count, the sizes and the
      // directory's very existence still say that this machine ran xVeil and
      // roughly how much was stored. A wipe that leaves a shaped artifact
      // behind is not the wipe the confirmation dialog promised.
      final blobRoot = blobRootFor(path);
      try {
        if (await blobRoot.exists()) await blobRoot.delete(recursive: true);
      } catch (e) {
        devLog(
          () => 'xVeil[wipe]: failed to delete blobs at ${blobRoot.path}: $e',
        );
      }
    }

    final prefs = await ref.read(prefsProvider.future);
    await prefs.remove(_onboardedKey());
    await prefs.remove(_kStorageModeKey);
    await prefs.remove(_autoCompactSetupRevision);
    // The NETWORK POSTURE goes too (audit XV-15). A wipe that leaves the proxy
    // exit, the VPN app list, CIDR and DNS, the preview mode and the
    // always-online choice behind is not the wipe the confirmation promised:
    // someone who wiped because they had to would still have all of it on
    // disk, in plaintext, readable without opening anything.
    for (final key in kIdentityPosturePrefKeys) {
      await prefs.remove(identityScopedPrefKey(key));
    }
    // The speech model too, on THIS path only. It is ~57 MiB fetched from a
    // public CDN, so its presence on disk says the user enabled voice
    // transcription and roughly when — a fact about how they used the app that
    // survives a wipe of everything the app itself stored. Re-downloadable, so
    // nothing is lost that cannot be got back.
    //
    // NOT removed by `startOver`: that is the forgot-my-password escape hatch,
    // which deliberately leaves the container in place, and taking a 57 MiB
    // download away from someone who mistyped a password would be a surprise
    // rather than a wipe.
    //
    // The model's own directory is resolved and KEPT, because the re-stat at
    // the end has to look at the place the delete aimed at. Asking the platform
    // channel a second time down there would be a second answer to the same
    // question — and the case worth reporting is precisely the one where that
    // channel has already misbehaved.
    Directory? speechRoot;
    // Whether we never learned where to look, as opposed to looking and
    // finding nothing. The re-stat below is skipped when the root is null, so
    // without this a platform channel that failed reported as a clean wipe —
    // and the comment on that resolve already says the case worth reporting is
    // precisely the one where the channel has misbehaved.
    var speechUnknown = false;
    try {
      // Bounded for the same reason as the tunnel: resolving the support
      // directory goes through a platform channel, and a wipe that hangs on an
      // unresponsive plugin is worse than one that leaves a re-downloadable
      // file behind.
      final store = ref.read(whisperModelStoreProvider);
      speechRoot = await store.modelDirectory().timeout(
        const Duration(seconds: 3),
      );
      await store.remove().timeout(const Duration(seconds: 3));
    } catch (e) {
      // Only when the PATH is still unknown. A resolve that succeeded and a
      // remove that then failed is the ordinary case the re-stat handles.
      speechUnknown = speechRoot == null;
      devLog(() => 'xVeil[wipe]: failed to remove the speech model: $e');
    }
    // The translation models too, and for a STRONGER reason than the speech
    // one. Whisper's model is a single generic file: its presence says the
    // person enabled transcription. A translation model is one directory per
    // DIRECTION, named `ru-en`, so what survives a wipe is a list of the
    // languages they read — a fact about the person, not just about their use
    // of the app, sitting in plaintext directory names that need nothing
    // unlocked to read.
    //
    // Same bound and the same best-effort handling: resolving the support
    // directory goes through a platform channel, and a wipe that hangs on an
    // unresponsive plugin is worse than one that leaves a re-downloadable
    // file behind.
    Directory? translationRoot;
    var translationsUnknown = false;
    try {
      translationRoot = await ref
          .read(translationModelsRootProvider)()
          .timeout(const Duration(seconds: 3));
      if (translationRoot != null && translationRoot.existsSync()) {
        translationRoot.deleteSync(recursive: true);
      }
    } catch (e) {
      // A null root RETURNED is a platform that has no such directory, which
      // is nothing to report. A throw before we had one means we do not know.
      translationsUnknown = translationRoot == null;
      devLog(() => 'xVeil[wipe]: failed to remove translation models: $e');
    }
    // Look, do not assume. `delete()` returning without throwing is not the
    // same as the file being gone: a partial recursive delete leaves children,
    // and a platform can report success on a handle it has only unlinked.
    final remaining = <String>[];
    if (!quickUnlockRemoved) remaining.add('quick-unlock');
    if (path != null && File(path).existsSync()) remaining.add('container');
    if (path != null) {
      try {
        if ((await containerRewriteFiles(path)).isNotEmpty) {
          remaining.add('container-rewrite');
        }
      } catch (_) {
        remaining.add('container-rewrite-unknown');
      }
    }
    if (path != null && blobRootFor(path).existsSync()) {
      remaining.add('files');
    }
    // The two model deletes belong here as much as the container does, and for
    // a while they were the only steps of the wipe that could NOT be reported.
    // They are also the likeliest to fail: each goes through a platform
    // channel, each is bounded by a timeout, and each catch swallows
    // everything. So the one arrangement in which a wipe most plausibly leaves
    // something behind was the one arrangement it told the person nothing
    // about — "everything went" over a directory that is still there.
    //
    // The `.part` file counts too. An interrupted download says the same thing
    // about this person as a finished one does, and `remove()` deletes both.
    if (speechRoot != null) {
      final model = '${speechRoot.path}/${WhisperModelStore.fileName}';
      if (File(model).existsSync() || File('$model.part').existsSync()) {
        remaining.add('speech-model');
      }
    }
    // Named apart from the speech model because what survives is different in
    // kind. Whisper's file is generic: its presence says transcription was
    // enabled. A translation model is one directory per DIRECTION, `ru-en`, so
    // what is left is the list of languages this person reads — in plaintext
    // directory names that need nothing unlocked to read.
    if (translationRoot != null && translationRoot.existsSync()) {
      remaining.add('translations');
    }
    // Unknown is its own answer, and the one this re-stat used to lose. Both
    // model deletes go through a platform channel and both catches swallow
    // everything, so a channel that failed left the root null, the check
    // skipped, and the person told the wipe was complete over a directory
    // nobody had looked at.
    if (speechUnknown) remaining.add('speech-model-unknown');
    if (translationsUnknown) remaining.add('translations-unknown');
    // A survivor that is not on disk. The wipe reported only what it could
    // re-stat, so a tunnel that would not stop, a node that outlived its
    // budget or a container whose lock was never released showed the same
    // screen as a clean wipe — while the network side of this person was
    // still up (report17 XV17-M14).
    _lastTeardown = TeardownOutcome(List.unmodifiable(_incomplete));
    if (_incomplete.isNotEmpty) remaining.add('network');
    if (remaining.isNotEmpty) {
      errorJournal.record(
        kind: 'wipe-incomplete',
        error: StateError('still on disk after wipe: ${remaining.join(', ')}'),
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
    }

    // The phase still flips. Parking someone on a lock screen for a container
    // that may already be gone is its own failure, and in a deniable app the
    // wrong screen is a disclosure.
    ref.invalidate(whisperModelControllerProvider);
    ref.invalidate(translationModelsControllerProvider);
    ref.invalidate(profileModelWorkProvider);
    state = const AppState(AppPhase.onboarding);
    return remaining;
  }

  /// What to show for a space that opened but holds NO profile record.
  ///
  /// An anomaly, not a normal state: the space unlocked, so the keys were
  /// right, and every space this app creates gets a record written at creation.
  /// So an absent one means something removed it, and the clash guards — which
  /// read this record's presence to decide whether a space is free to write a
  /// roster into — will read that space as empty.
  ///
  /// It is now an EMPTY profile, not a minted identity. This used to hand back
  /// a fresh random node id (audit XV-18), so the UI presented a
  /// plausible-looking identity, a DIFFERENT one on every call — "my node id
  /// keeps changing" was people describing exactly this. There is no id to
  /// invent any more: the session takes it from the transport either way, and
  /// all that is missing here is a display name.
  ///
  /// Recorded every time, because the guards' reading of it is the part that
  /// can still cost data.
  UserProfile _profileOfSpaceWithNoRecord() {
    devLog(
      () =>
          'xVeil[identity]: space opened but holds NO profile record. The '
          'container unlocked, so this is a missing record, not a wrong '
          'password.',
    );
    errorJournal.record(
      kind: 'identity',
      error: StateError('space has no profile record'),
      stack: StackTrace.current,
      atMs: DateTime.now().millisecondsSinceEpoch,
    );
    return const UserProfile();
  }

  /// Stop hosting before retaining narrowly scoped authenticated setup authority.
  /// Only an inspected blank root may explicitly continue ordinary onboarding.
  Future<void> _parkSetupRecovery(
    Storage storage,
    bool canInitialize,
    int gen,
  ) async {
    final keys = await storage.exportSpaceKeys();
    var adopted = false;
    try {
      if (!ref.mounted || _supersededSince(gen)) return;
      final hosted = ref.read(sessionProvider) != null;
      var root =
          ref.read(profileStorageRouterProvider)?.location ??
          const LegacyStorageLocator();
      if (hosted) {
        for (final row in _pendingRoster ?? const <RosterEntry>[]) {
          if (row.label == _activeLabel) root = row.storageLocator;
        }
      }
      await _teardownSession();
      if (!ref.mounted || _supersededSince(gen)) return;
      await _teardownRealStack();
      if (!ref.mounted || _supersededSince(gen)) return;
      var replayable = false;
      var replayableMaster = false;
      var appendingMaster = false;
      StorageProtection? childProtection;
      final marker = await storage.getSetting(kPendingIdentitySetupSetting);
      final masterMarker = await storage.getSetting(kPendingMasterSetupSetting);
      if (!canInitialize &&
          !hosted &&
          masterMarker == '1' &&
          ref.read(profileStorageRouterProvider) != null) {
        MasterSetupIntent? masterIntent;
        void check() {
          if (!ref.mounted || _supersededSince(gen)) {
            throw StateError('master setup inspection ended');
          }
        }

        try {
          check();
          masterIntent = await MasterSetupJournal.read(storage, check);
          if (masterIntent != null) {
            await MasterSetupJournal.validate(
              storage: storage,
              intent: masterIntent,
              root: root,
              keys: keys,
              check: check,
            );
            replayableMaster = true;
            appendingMaster = masterIntent.append;
            if (!masterIntent.childKnown) {
              childProtection = switch (masterIntent.childLocator) {
                LegacyStorageLocator() => StorageProtection.hidden,
                ManagedStorageLocator(:final protection) => protection,
              };
            }
          }
        } catch (error, stack) {
          errorJournal.record(
            kind: 'master-setup-journal',
            error: error is MasterSetupFailure
                ? error
                : const MasterSetupFailure(MasterSetupFailureKind.unavailable),
            stack: stack,
            atMs: DateTime.now().millisecondsSinceEpoch,
          );
        } finally {
          masterIntent?.destroy();
        }
      }
      if (!canInitialize && !hosted && (marker == '1' || marker == '2')) {
        IdentitySetupIntent? intent;
        void check() {
          if (!ref.mounted || _supersededSince(gen)) {
            throw StateError('setup inspection ended');
          }
        }

        try {
          check();
          intent = await IdentitySetupJournal.read(storage, check);
          if (intent != null) {
            await IdentitySetupJournal.validate(
              storage,
              intent,
              root,
              keys,
              check,
              payloadComplete: marker == '2',
            );
            replayable = true;
          }
        } catch (error, stack) {
          errorJournal.record(
            kind: 'identity-setup-journal',
            error: error is IdentitySetupFailure
                ? error
                : const IdentitySetupFailure(
                    IdentitySetupFailureKind.unavailable,
                  ),
            stack: stack,
            atMs: DateTime.now().millisecondsSinceEpoch,
          );
        } finally {
          intent?.destroy();
        }
      }
      if (!ref.mounted || _supersededSince(gen)) return;
      await storage.close();
      if (!ref.mounted || _supersededSince(gen)) return;
      _endLifecycle();
      _stopMediaCapture();
      _clearMasterSession();
      _activeLabel = null;
      _setupRecovery = _SetupRecovery(
        root,
        keys,
        canInitialize: canInitialize && !hosted,
        canReplay: replayable,
        canReplayMaster: replayableMaster,
        childProtection: childProtection,
        appendingMaster: appendingMaster,
      );
      adopted = true;
      state = const AppState(AppPhase.identitySetupRecovery);
    } finally {
      if (!adopted) wipeSecretBytes(keys);
    }
  }

  /// Missing data never authorizes minting an identity during unlock. Known
  /// legacy config/credential-only identities retain their cryptographic ID;
  /// blank spaces require explicit setup and partial writes remain preserved.
  Future<UserProfile?> _loadProfileOrHalt(Storage storage) async {
    final gen = _lifecycle;
    try {
      final profile = await storage.loadProfile();
      if (!ref.mounted || _supersededSince(gen)) return null;
      final pendingIdentity = await storage.getSetting(
        kPendingIdentitySetupSetting,
      );
      if (!ref.mounted || _supersededSince(gen)) return null;
      final pendingMaster = await storage.getSetting(
        kPendingMasterSetupSetting,
      );
      if (!ref.mounted || _supersededSince(gen)) return null;
      if (identitySetupIsPending(pendingIdentity) ||
          masterSetupIsPending(pendingMaster)) {
        final blank =
            pendingIdentity == '1' &&
            profile == null &&
            !masterSetupIsPending(pendingMaster) &&
            storage is StorageInitializationSource &&
            await (storage as StorageInitializationSource)
                .initializationIsBlank();
        if (!ref.mounted || _supersededSince(gen)) return null;
        await _parkSetupRecovery(storage, blank, gen);
        return null;
      }
      if (profile != null) return profile;
      final blank =
          storage is StorageInitializationSource &&
          await (storage as StorageInitializationSource)
              .initializationIsBlank();
      if (!ref.mounted || _supersededSince(gen)) return null;
      if (blank) {
        await _parkSetupRecovery(storage, true, gen);
        return null;
      }
      // Legacy config/credential-only identities are supported: a missing
      // display name must not replace their existing cryptographic identity.
      final config = !usesManagedStorage
          ? await storage.loadNodeConfig()
          : null;
      final credentialPresent =
          !usesManagedStorage &&
          await () async {
            final held = await readSovereignCredential(storage);
            try {
              return !held.corrupt && (held.bundle?.isNotEmpty ?? false);
            } finally {
              final bytes = held.bundle;
              if (bytes != null) wipeSecretBytes(bytes);
            }
          }();
      if (!ref.mounted || _supersededSince(gen)) return null;
      if (config != null || credentialPresent) {
        return _profileOfSpaceWithNoRecord();
      }
      throw CorruptIdentityRecord(
        0,
        StateError('identity record absent with unrecognized contents'),
      );
    } on CorruptIdentityRecord catch (e, st) {
      if (!ref.mounted || _supersededSince(gen)) return null;
      await _haltOnDamagedIdentity(e, st);
      return null;
    }
  }

  /// Stop everything and park on [AppPhase.identityDamaged] WITHOUT writing.
  ///
  /// Order matters: the node never boots (booting mines and STORES a node
  /// config into this space), the space is closed, and only then does the phase
  /// change. Nothing between the failed read and here touches storage, so the
  /// damaged bytes are exactly as they were found.
  Future<void> _haltOnDamagedIdentity(
    CorruptIdentityRecord e,
    StackTrace st,
  ) async {
    final gen = _lifecycle;
    devLog(
      () =>
          'xVeil[identity]: DAMAGED identity record — refusing to open a '
          'session over it: $e',
    );
    errorJournal.record(
      kind: 'identity',
      error: e,
      stack: st,
      atMs: DateTime.now().millisecondsSinceEpoch,
    );
    try {
      await _teardownSession();
    } catch (_) {}
    if (!ref.mounted || _supersededSince(gen)) return;
    try {
      await _teardownRealStack();
    } catch (_) {}
    if (!ref.mounted || _supersededSince(gen)) return;
    try {
      await ref.read(storageProvider).close();
    } catch (_) {}
    if (!ref.mounted || _supersededSince(gen)) return;
    _clearMasterSession();
    state = const AppState(AppPhase.identityDamaged);
  }
}

/// The storage-maintenance readout: what the container costs on disk, what
/// compacting it would give back, and whether that is worth saying unprompted.
///
/// Built ONLY by [AppController.estimateStorageReclaim] so the "is this worth
/// mentioning" rule has a single home.
final class StorageReclaim {
  const StorageReclaim({
    required this.sizeBytes,
    required this.reclaimableBytes,
    required this.deadFraction,
    required this.worthCompacting,
  });

  /// Current on-disk size of the container.
  final int sizeBytes;

  /// Roughly what a compaction would return to the filesystem. An estimate:
  /// dead slots are counted, not measured, and the rewrite also drops the
  /// commit history — so the real result tends to be a little better.
  final int reclaimableBytes;

  /// Share of the file that is dead padding, in `[0, 1]`.
  final double deadFraction;

  /// Whether the app should point this out on its own.
  ///
  /// It is a DISK-SPACE remark and nothing more: the container is healthy, the
  /// data is intact, and the padding is the deniability design working as
  /// intended. Nothing here may be dressed up as a warning, and nothing here
  /// starts a compaction — that needs the password and tears the session down,
  /// so it stays the user's explicit act.
  final bool worthCompacting;
}

final appControllerProvider = NotifierProvider<AppController, AppState>(
  AppController.new,
);

/// Identity allowed to create ordinary UI session services. Teardown seals
/// admission before its first await, while the old identity is still retained.
/// This is a full-session boundary, not the cover-only screen lock.
final sessionWorkIdentityProvider = Provider<NodeId?>((ref) {
  if (ref.watch(sessionEndDepthProvider) != 0 ||
      ref.watch(identityStorageWorkDepthProvider) != 0) {
    return null;
  }
  return ref.watch(
    appControllerProvider.select(
      (state) => state.phase == AppPhase.ready ? state.identity?.nodeId : null,
    ),
  );
});

/// What a teardown could not confirm it finished.
///
/// "Locked" is a claim about the network, not about the screen: the tunnel is
/// down, the node has stopped, the session is disposed and the container's
/// lock is released. Each leg already knew when it had failed — and each one
/// wrote that into a journal nobody reads and then returned as if it had
/// worked, so `lock`, `startOver` and the API's `/v1/account/lock` all
/// reported a closed privacy boundary over a tunnel that might still be
/// carrying traffic (report17 XV17-M14).
///
/// Codes, not sentences, for the same reason [WipeReport] uses them: the
/// sentence has to be a translated one, and this list also crosses the API.
@immutable
class TeardownOutcome {
  const TeardownOutcome(this.incomplete);

  /// Empty means every critical leg was CONFIRMED finished. Anything in here
  /// is a leg that failed, timed out, or was abandoned — `vpn`, `session`,
  /// `node`, `container-lock-unknown`, or `leg:<name>` for a step of [lock]
  /// that threw.
  final List<String> incomplete;

  bool get complete => incomplete.isEmpty;

  static const clean = TeardownOutcome([]);
}

/// What a wipe could not delete, as a fact about the app rather than about a
/// screen.
///
/// See [WipeReportController] for why it has to be one.
@immutable
class WipeReport {
  const WipeReport({
    required this.remaining,
    required this.stopped,
    this.storageAccessFailure,
  });

  final ManagedFsFailure? storageAccessFailure;

  /// The codes [AppController.wipeContainers] returns for what it re-stat'd and
  /// found still present (`container`, `files`, `speech-model`,
  /// `translations`), plus what it could not re-stat at all
  /// (`speech-model-unknown`, `translations-unknown` — the platform channel
  /// that resolves those roots failed, so nothing looked). Codes rather than
  /// sentences, precisely so the sentence can be a translated one.
  final List<String> remaining;

  /// The wipe threw instead of returning. Nothing was verified, so a report
  /// with this set cannot claim the rest was destroyed.
  final bool stopped;
}

/// Runs the irreversible wipe and holds its verdict until something has shown
/// it.
///
/// This exists because the screen that ASKS for a wipe cannot be the screen
/// that reports it. [AppController.wipeContainers] flips the phase to
/// `onboarding` as its last act — deliberately, and for a reason recorded
/// there: parking someone on a lock screen for a container that may already be
/// gone is its own disclosure. The lock screen used to raise the dialog itself,
/// and nobody ever saw it: the router redirects on that flip, and the dialog is
/// a ROUTE over the page the redirect removes, so the navigator took it away
/// again in the same frame it appeared. See `_LockScreenState._runWipe` for the
/// measurement, including which suspect turned out to be innocent.
///
/// What made it invisible is that every test mounted the lock screen with no
/// router at all: nothing ever swapped a page, the dialog stayed, and the suite
/// was green over an app that never showed it.
///
/// A provider is what outlives the flip. It is not disposed by a route change,
/// so the verdict is written from here, after the phase has already moved, and
/// a host above the router paints it over wherever the flip landed.
class WipeReportController extends Notifier<WipeReport?> {
  @override
  WipeReport? build() => null;

  /// Guards Retry against a second press while the first is still running —
  /// the dialog stays up for the whole wipe, so the button is live throughout.
  bool _running = false;

  /// Run the wipe and publish what survived. Never throws: a wipe that failed
  /// to report is the defect this whole class is about, and an exception
  /// escaping into an unawaited future would be exactly that again.
  Future<void> runWipe() async {
    if (_running) return;
    _running = true;
    try {
      final remaining = await ref
          .read(appControllerProvider.notifier)
          .wipeContainers();
      if (!ref.mounted) return;
      state = remaining.isEmpty
          ? null
          : WipeReport(remaining: remaining, stopped: false);
    } catch (error, stack) {
      // A throw became an uncaught async error, the confirmation closed and the
      // screen sat there — which reads as "nothing happened" for the one action
      // that cannot be undone.
      errorJournal.record(
        kind: 'wipe',
        error: error,
        stack: stack,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      if (!ref.mounted) return;
      state = WipeReport(
        remaining: const [],
        stopped: true,
        storageAccessFailure: appStorageFailure(error),
      );
    } finally {
      _running = false;
    }
  }

  /// The person has read it.
  void dismiss() => state = null;
}

final wipeReportProvider = NotifierProvider<WipeReportController, WipeReport?>(
  WipeReportController.new,
);
