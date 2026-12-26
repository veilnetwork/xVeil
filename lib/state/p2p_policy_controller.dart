import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/ids.dart';
import '../core/log.dart';
import '../domain/chat.dart';
import '../data/storage/storage.dart';
import '../domain/p2p_policy.dart';
import '../domain/verified_device_contact.dart';

import 'app_controller.dart';
import 'group_service_providers.dart';
import 'messaging_providers.dart';
import 'providers.dart';

export '../domain/verified_device_contact.dart' show policyContactFor;

class P2PPolicyController extends Notifier<P2PGlobalPolicy> {
  /// Whether the person on THIS identity has chosen a policy.
  ///
  /// The notifier survives a rebuild, so this had to be reset with it: left
  /// standing, A's choice made B's load return early and B ran under A's
  /// policy. What that decides is whether a conversation may take the direct
  /// ladder — so "allow" carried into an identity whose owner had said "never"
  /// hands that identity's peer its real address (report17 XV17-M3).
  bool _userSet = false;
  bool _loaded = false;

  /// The storage THIS build belongs to.
  late Storage _storage;

  @override
  P2PGlobalPolicy build() {
    // WATCHED: an all-online switch rebuilds this notifier.
    _storage = ref.watch(storageProvider);
    // Both reset with it. The choice belongs to an identity, and so does the
    // knowledge that one was made.
    _userSet = false;
    _loaded = false;
    _load(_storage);
    return kDefaultP2PGlobalPolicy;
  }

  Future<void> _load(Storage storage) async {
    try {
      final raw = await storage.getSetting(kP2PGlobalPolicySettingKey);
      // The identity moved while this read was in flight. A policy read out of
      // A's storage must not become B's — and the direction that matters is
      // the permissive one.
      if (!ref.mounted || !identical(_storage, storage) || _userSet) return;
      _loaded = true;
      _apply(p2pGlobalPolicyFromName(raw), firstDecision: true);
    } catch (_) {
      // Storage may be closed in tests/lock screen; keep the default.
    }
  }

  // Pending policy blocks device discovery. Even when the stored choice
  // equals the placeholder, the first decision changes that gate.
  void _apply(P2PGlobalPolicy value, {required bool firstDecision}) {
    if (value != state) {
      state = value;
    } else if (firstDecision) {
      ref.notifyListeners();
    }
  }

  /// Apply [value] and persist it. False means the STORE still holds the old
  /// answer — the caller must say so.
  ///
  /// The write used to be best-effort and silent. What this setting decides is
  /// whether a conversation may take the direct ladder, which hands the peer a
  /// real network address, so a failed write left the screen showing `denied`
  /// while the store kept the permissive value and the next start quietly went
  /// back to it. A privacy posture that reverts without a word is worse than
  /// one that refuses to change (report20 XV20-M2).
  Future<bool> set(P2PGlobalPolicy value) async {
    final storage = _storage;
    final stack = value == P2PGlobalPolicy.denied
        ? ref.read(realStackProvider)
        : null;
    stack?.yggdrasilListener?.revoke();
    final mesh = stack?.embeddedYggdrasil;
    final firstDecision = !_loaded && !_userSet;
    _userSet = true;
    _apply(value, firstDecision: firstDecision);
    try {
      // Into the storage this choice was made under. Equivalent to reading the
      // provider today — nothing awaits between the decision and this line, so
      // the two resolve to the same handle — and it stays correct if anything
      // ever does await in between, which is exactly how the load above came
      // to land on the wrong identity.
      await Future.wait([
        storage.putSetting(kP2PGlobalPolicySettingKey, value.name),
        if (mesh != null) mesh.close(),
      ]);
      return true;
    } catch (e) {
      // The live state KEEPS the answer the person gave: it applies for this
      // session, which is what they asked for. What must not happen is their
      // believing it survived.
      devLog(() => 'xVeil[p2p]: could not persist the P2P policy: $e');
      return false;
    }
  }

  bool get localAnonymous {
    final app = ref.read(appControllerProvider);
    final ctrl = ref.read(appControllerProvider.notifier);
    if (app.isMaster) {
      final active = app.activeIdentity;
      return active != null && ctrl.isIdentityAnonymous(active);
    }
    return ctrl.singleIdentityAnonymous;
  }

  /// Membership replaces the contact check, never the profile veto.
  /// A pending storage read must not expose the new profile's addresses.
  bool get allowsOwnDeviceEndpoints =>
      ref.mounted &&
      (_loaded || _userSet) &&
      state != P2PGlobalPolicy.denied &&
      !localAnonymous;

  /// The MESSAGING gate: may a conversation with [peer] run the direct ladder?
  /// A per-contact `allow`/`deny` decides on its own; `followGlobal` follows
  /// the global policy, which is what it is called — see [p2pMessagingAllows]
  /// for what that widens and what it does not. A denial is normal and costs
  /// latency only, so it is logged at the same level as the call-path denial
  /// but must never surface as an error.
  Future<bool> allowsMessagingPeer(NodeId peer) async {
    try {
      final storage = _storage;
      final group = ref.read(groupServiceProvider);
      if (group != null && await group.isMyDeviceOrMaster(peer)) {
        return identical(_storage, storage) && allowsOwnDeviceEndpoints;
      }
      final contact = await policyContactFor(
        peer,
        getContact: ref.read(storageProvider).getContact,
        identityOfDevice: ref.read(messagingServiceProvider).identityOfDevice,
        deviceProofAllowed: ref
            .read(messagingServiceProvider)
            .deviceProofAllowed,
      );
      final override = contact?.p2pOverride ?? kDefaultContactP2POverride;
      final allowed = p2pMessagingAllows(
        global: state,
        override: override,
        contactKnown: contact != null,
        contactAccepted: contact?.status == ContactStatus.accepted,
        contactBlocked: contact?.status == ContactStatus.blocked,
        localAnonymous: localAnonymous,
      );
      if (!allowed) {
        devLog(
          () =>
              'xVeil[p2p]: messaging ladder not allowed for ${peer.short} '
              '(override=${override.name} global=${state.name} '
              'known=${contact != null} anonymous=$localAnonymous) '
              '— mailbox path unaffected',
        );
      }
      return allowed;
    } catch (e) {
      devLog(
        () =>
            'xVeil[p2p]: messaging policy check failed for '
            '${peer.short}: $e',
      );
      return false;
    }
  }

  /// Membership does not confer contact status. A pending policy read
  /// cannot grant access using the fresh-install default on another profile.
  Future<bool> allowsGroupMediaPeer(NodeId peer) async {
    final storage = _storage;
    final contact = await storage.getContact(peer);
    if (!ref.mounted ||
        !identical(storage, _storage) ||
        (!_loaded && !_userSet) ||
        contact == null ||
        contact.status != ContactStatus.accepted) {
      return false;
    }
    return p2pPolicyAllows(
      global: state,
      override: contact.p2pOverride,
      contactKnown: true,
      contactAccepted: true,
      contactBlocked: false,
      localAnonymous: localAnonymous,
    );
  }

  Future<bool> allowsPeer(NodeId peer) async {
    try {
      final storage = _storage;
      final group = ref.read(groupServiceProvider);
      if (group != null && await group.isMyDeviceOrMaster(peer)) {
        return identical(_storage, storage) && allowsOwnDeviceEndpoints;
      }
      final contact = await policyContactFor(
        peer,
        getContact: ref.read(storageProvider).getContact,
        identityOfDevice: ref.read(messagingServiceProvider).identityOfDevice,
        deviceProofAllowed: ref
            .read(messagingServiceProvider)
            .deviceProofAllowed,
      );
      final override = contact?.p2pOverride ?? kDefaultContactP2POverride;
      final accepted = contact?.status == ContactStatus.accepted;
      final blocked = contact?.status == ContactStatus.blocked;
      final anonymous = localAnonymous;
      final allowed = p2pPolicyAllows(
        global: state,
        override: override,
        contactKnown: contact != null,
        contactAccepted: accepted,
        contactBlocked: blocked,
        localAnonymous: anonymous,
      );
      if (!allowed) {
        // Name the exact deny input: a silent false here once cost a live
        // session to a phantom "transient endpoint-frame drop" (2026-07-24).
        devLog(
          () =>
              'xVeil[p2p]: policy denies ${peer.short} (global=${state.name} '
              'override=${override.name} known=${contact != null} '
              'accepted=$accepted blocked=$blocked anonymous=$anonymous)',
        );
      }
      return allowed;
    } catch (e) {
      devLog(() => 'xVeil[p2p]: policy check failed for ${peer.short}: $e');
      return false;
    }
  }
}

final p2pPolicyProvider =
    NotifierProvider<P2PPolicyController, P2PGlobalPolicy>(
      P2PPolicyController.new,
    );
