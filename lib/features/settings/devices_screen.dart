import 'dart:async';
import 'dart:convert' show jsonDecode, jsonEncode;
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:veil_flutter/veil_flutter.dart' show VeilException;

import '../common/safe_modal_sheet.dart';
import '../chat/nostr_chat_dialog.dart';
import '../../state/nostr_chat.dart';
import 'browser_link_qr.dart';
import 'device_routes.dart';
import '../network/add_peer_sheet.dart';
import '../common/help_label.dart';
import '../../core/log.dart';
import '../../core/bounded_file.dart';

import '../../core/secret_display.dart';
export '../../core/secret_display.dart' show SecretCopyButton, SecretText;
import '../../core/ids.dart';
import '../../core/qr_payload.dart';
import '../../state/messaging_providers.dart';
import '../../data/transport/device_pairing_lan.dart';
import '../../data/transport/device_pairing_overlay.dart';
import '../../data/storage/local_history_media_window.dart';
import '../../data/storage/local_history_retention_clock.dart';
import '../../data/veil_stack.dart';
import '../../data/transport/device_link_invite.dart';
import '../../data/node/identity_config_fields.dart';
import '../../data/node/device_delegation_health.dart';
import '../../state/device_delegation_health.dart';
import 'device_delegation_renewal.dart';
import '../../state/trusted_device_renewal.dart';
import '../../data/node/sovereign_identity_material.dart'
    show decodeSovereignIdentity, kIdentityDocumentFile, readSovereignMaterial;
import '../../data/transport/bootstrap_invite.dart';
import '../../domain/chat.dart' show Contact;
import '../../domain/device_link.dart';
import '../../domain/device_pairing.dart';
import '../../domain/sovereign_secret.dart';
import '../../domain/device_history_ask.dart';
import '../../domain/sovereign_recovery.dart';
import '../../domain/recovery_certificate_export.dart';
import '../../l10n/app_localizations.dart';
import '../../routing/back_affordance.dart';
import '../../state/app_controller.dart';
import '../../state/application_clock_provider.dart';
import '../../state/device_silence.dart';
import '../../state/group_service_providers.dart';
import '../../state/providers.dart';
import '../contacts/qr_scan_screen.dart';
import '../common/relative_time.dart';
import '../../core/secure_screen.dart';

import 'sovereign_secret_dialog.dart';
import 'recovery_protection_picker.dart';

/// How long a device-group snapshot send is allowed to take before the person
/// is told something instead of nothing.
///
/// Generous on purpose. The same transfer measured 1.9–3.0 s for 200 KB and
/// 2.7 s for 5 MB over the live overlay, so a minute is not a race — it is the
/// point at which "still going" stops being a plausible reading of a spinner.
const kDeviceSnapshotSendTimeout = Duration(seconds: 60);

/// What a device-group snapshot send did.
enum DeviceSnapshotSend {
  /// Delivered to at least one other member.
  sent,

  /// The group has nobody else in it, so there was nothing to send.
  noTargets,

  /// Still unfinished when the clock ran out — almost always the other device
  /// being offline.
  timedOut,

  /// It threw.
  failed,
}

/// Send the device-group snapshot, bounded.
///
/// The linking sheet used to `await service.broadcastDeviceGroup()` with no
/// limit of any kind, and that call awaits delivery to every member in turn. A
/// device that is not reachable therefore produced a spinner that could not
/// finish and said nothing while it did not — a person pressed send and was
/// still watching it five minutes later.
///
/// The timeout stops the WAITING, not the sending: the broadcast keeps running
/// and may still land. That is deliberate — the point is to stop lying to the
/// person about what is happening, not to cancel a transfer that might yet
/// succeed.
///
/// Takes the send itself rather than the service so all four outcomes are
/// reachable from a test with no group, no transport and no second device.
Future<DeviceSnapshotSend> sendDeviceSnapshotBounded(
  Future<int> Function() broadcast, {
  Duration timeout = kDeviceSnapshotSendTimeout,
}) async {
  try {
    final count = await broadcast().timeout(timeout);
    return count < 1 ? DeviceSnapshotSend.noTargets : DeviceSnapshotSend.sent;
  } on TimeoutException {
    return DeviceSnapshotSend.timedOut;
  } catch (_) {
    return DeviceSnapshotSend.failed;
  }
}

/// The QR for a link code, or — when the code is longer than a QR can hold —
/// what to do instead.
///
/// Both link envelopes carry the identity document, and a document grows with
/// the identity: one entry per device, one tombstone per revocation, up to the
/// 16 KiB the node accepts. A QR tops out at [kQrMaxBytes], five and a half
/// times smaller, and `QrImageView` handed a string above that does not fall
/// back and does not call `errorStateBuilder` — it throws
/// `QrInputTooLongException` from inside the paint (see [fitsInQrCode]). So the
/// camera path has a ceiling the other paths do not, and the person is told
/// which of the ones beside it to use rather than being shown a broken square.
Widget _linkCodeQr(BuildContext context, String data, double size) {
  if (fitsInQrCode(data)) {
    return Container(
      color: Colors.white,
      padding: const EdgeInsets.all(12),
      child: QrImageView(data: data, size: size),
    );
  }
  return Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      border: Border.all(color: Theme.of(context).colorScheme.outline),
      borderRadius: BorderRadius.circular(8),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          Icons.qr_code_2_outlined,
          color: Theme.of(context).colorScheme.error,
        ),
        const SizedBox(width: 12),
        Expanded(child: Text(AppL10n.of(context).devicesQrTooLarge)),
      ],
    ),
  );
}

/// Whether the onboarding hand-off should open the join sheet on THIS build.
///
/// Extracted as a pure function for the same reason `redirectForPhase` was:
/// the invariant is not observable through the widget. Arriving from
/// onboarding, the node is still coming up, so [ready] is false for the first
/// frames and the sheet's two providers read null. Firing anyway burns the
/// one shot on a call that returns silently at its own null guard, and the
/// user is left on a Devices list that never opens anything — a failure with
/// no visible symptom to test against.
bool shouldOpenJoinSheet({
  required bool autoJoin,
  required bool ready,
  required bool alreadyOpened,
}) => autoJoin && ready && !alreadyOpened;

/// Same shape, same reason, for the recovery certificate an identity has just
/// been created with and nobody has saved yet.
///
/// Separate one-shot from the join sheet because the two arrive by different
/// routes and a single flag would let whichever fired first swallow the other.
bool shouldOpenRecoverySheet({
  required bool autoRecovery,
  required bool ready,
  required bool alreadyOpened,
}) => autoRecovery && ready && !alreadyOpened;

class DevicesScreen extends ConsumerStatefulWidget {
  const DevicesScreen({
    super.key,
    this.autoJoin = false,
    this.autoRecovery = false,
  });

  /// Arrived here straight from the onboarding "link to a device you already
  /// use" path — open the join sheet as soon as the node is up, instead of
  /// making someone who just asked to link hunt for the same row by hand.
  final bool autoJoin;

  /// Opened straight after an identity was CREATED: its certificate is the
  /// only thing that restores it, and it has never been saved.
  final bool autoRecovery;

  @override
  ConsumerState<DevicesScreen> createState() => _DevicesScreenState();
}

/// The identity document could not be amended, so the ceremony stopped
/// before the device group grew. Its own type because the screen must say
/// something specific: a retry with the right credential is the way forward,
/// not the generic "could not complete".
class _DocumentNotAmended implements Exception {
  const _DocumentNotAmended();
}

class _DevicesScreenState extends ConsumerState<DevicesScreen> {
  List<NodeId> _members = const [];

  static const _lastSeenRefreshEvery = Duration(seconds: 5);
  Timer? _lastSeenTimer;
  bool _refreshingLastSeen = false;

  /// When each linked device was last heard from, authenticated. Null means
  /// never — which for a member of the device group says it has not been seen
  /// since it was linked.
  Map<String, DateTime?> _lastSeen = const {};

  /// Past this, a device is worth a nudge toward unlinking: it is long enough
  /// that a phone in a drawer over a holiday does not trip it, and short enough
  /// that a handset replaced months ago is obvious.
  static const _awayIsLong = kDeviceAwayLong;

  /// Devices this one may unlink that have been silent for [_awayIsLong]:
  /// each gets a card at the top with the action on it, not only a red line
  /// in the list.
  List<NodeId> _unlinkOffers = const [];
  bool _loading = true;
  bool _trustBusy = false;
  bool _hasSovereignBundle = false;
  bool _certificateSaved = true;
  bool _rosterReadFailed = false;
  bool _hasDeviceGroup = false;
  String? _credentialKind;

  /// This device's OWN bootstrap invite — its transport key and nonce — read
  /// once with the rest of the screen's state.
  ///
  /// Not the stack's `myInvite`: that carries the IDENTITY's key, so every
  /// device of an identity produces the same string. This is what tells this
  /// device from its siblings and what makes one of them addressable.
  BootstrapInvite? _myDevice;
  NodeId? _rosterSelf;

  /// This device's identity document, carried in the link QR beside its key.
  Uint8List? _myDocument;

  /// The auto-open has fired. Guards against re-opening the sheet on every
  /// rebuild, and against re-opening it after the user closes it.
  bool _autoJoinFired = false;
  bool _autoRecoveryFired = false;
  bool _openingTarget = false;

  /// A re-send is in flight. Separate from `_loading`, which is the initial
  /// member read: a re-send must not blank the list it was started from.
  bool _resending = false;

  /// The device ids this device may actually unlink — the control log's own
  /// members, which is NOT the same as the rows on screen.
  ///
  /// The list now also carries the device group's OWNER (so a linked device can
  /// see its master at all), and unlinking the master is not a thing a linked
  /// device can do: only the owner signs a revocation. Offering the action
  /// anyway would put a button on screen whose only possible outcome is an
  /// error — the same mistake the self-row revoke button made, one row over.
  Set<String> _revocable = const {};

  /// The stamp of the last history ask this screen posted.
  ///
  /// The answering device serves an ask only when it is NEWER than the one it
  /// last served, so two presses inside the same wall-clock millisecond would
  /// leave the second unanswered — and nothing on either screen would say why.
  int _lastAskMs = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _reload());
    _lastSeenTimer = Timer.periodic(
      _lastSeenRefreshEvery,
      (_) => unawaited(_refreshLastSeen()),
    );
  }

  @override
  void dispose() {
    _lastSeenTimer?.cancel();
    super.dispose();
  }

  /// The roster and certificate rarely change; only the presence stamps need
  /// another read while this page stays open. This skips the group and
  /// certificate reads in [_reloadFromStore].
  Future<void> _refreshLastSeen() async {
    if (!mounted || _loading || _refreshingLastSeen || _members.isEmpty) return;
    if (ModalRoute.of(context)?.isCurrent == false) return;
    _refreshingLastSeen = true;
    final members = _members;
    try {
      final messaging = ref.read(messagingServiceProvider);
      final seen = <String, DateTime?>{};
      for (final member in members) {
        seen[member.hex] = await messaging.lastSeen(member);
      }
      if (!mounted || !identical(members, _members)) return;
      // Also updates the relative "last seen" text as time passes.
      setState(() => _lastSeen = seen);
    } catch (error) {
      devLog(() => 'xVeil[devices]: last-seen refresh failed: $error');
    } finally {
      _refreshingLastSeen = false;
    }
  }

  /// Subtitle for a linked device: how long it has been away, and a nudge when
  /// that is long enough to be worth acting on.
  ///
  /// This exists because a member list alone cannot tell "my other phone" from
  /// a handset wiped months ago that still collects every state change — on the
  /// stand one such device had 3473 undelivered frames against it.
  Widget _awayLine(BuildContext context, AppL10n l, NodeId device) {
    final seen = _lastSeen[device.hex];
    if (seen == null) {
      return Text(
        '${device.short} · ${l.devicesNeverSeen}',
        style: TextStyle(color: Theme.of(context).colorScheme.error),
      );
    }
    final away = DateTime.now().difference(seen);
    final line =
        '${device.short} · ${l.devicesLastSeen(formatAgoL10n(l, away))}';
    if (away < _awayIsLong) return Text(line);
    return Text(
      '$line\n${l.devicesAwayLong}',
      style: TextStyle(color: Theme.of(context).colorScheme.error),
    );
  }

  Future<void> _reload() async {
    try {
      await _reloadFromStore();
    } catch (e) {
      // A read failure is not an empty device group. In particular an expired
      // identity document can make addressableOwnDevices fail closed; the
      // renewal action must remain available independently of this read.
      devLog(() => 'xVeil[devices]: device roster unavailable: $e');
      if (mounted) {
        setState(() {
          _rosterReadFailed = ref.read(sessionWorkIdentityProvider) != null;
          _members = const [];
          _rosterSelf = null;
          _revocable = const {};
          _unlinkOffers = const [];
          _lastSeen = const {};
        });
      }
    } finally {
      // LOADING HAS TO END, whatever happened. `_loading` was cleared only at
      // the tail of a successful read, so any failure left it true — and the
      // screen renders an indeterminate LinearProgressIndicator while it is.
      // That bar then spins for as long as the screen is open, which is a
      // person watching an empty page load forever, and in a widget test it is
      // a tree that never settles because an indeterminate animation schedules
      // a frame every frame.
      //
      // Finishing empty is the honest end state: it says "there is nothing
      // here", which is true, instead of "still coming", which is not.
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _reloadFromStore() async {
    final svc = ref.read(groupServiceProvider);
    final gidHex = await svc?.deviceGroupIdHex();
    final state = gidHex == null
        ? null
        : await svc?.stateOf(NodeId.fromHex(gidHex));
    final hasBundle = await svc?.localSovereignBundle() != null;
    final credentialKind = await svc?.sovereignCredentialKind();
    // Defaults to "saved" while unknown: a reminder that appears because a
    // read failed would be crying wolf, and this one must stay believable.
    final certificateSaved = await svc?.hasSavedRecoveryCertificate() ?? true;
    // The recipient list includes the master on a linked device and excludes
    // the sovereign identity alias on the master. The control log alone does
    // neither, so it cannot be used as a physical-device roster.
    final addressed = await svc?.addressableOwnDevices() ?? const <NodeId>[];
    final storedIdentity = await readSovereignMaterial(
      ref.read(storageProvider),
    );
    final myDocument = storedIdentity == null
        ? null
        : decodeSovereignIdentity(storedIdentity)?[kIdentityDocumentFile];
    final toml = await ref.read(storageProvider).loadNodeConfig();
    final myDevice = _deviceInviteFromConfig(toml);
    // The control log can carry the sovereign identity as an address for the
    // master. That address is not another physical device. Use the same
    // deduplicated recipient list as sync, and resolve our own key from the
    // config if the service was created before the store was unlocked.
    final self = await svc?.resolveMyDevice() ?? myDevice?.nodeId;
    final members = <NodeId>{...addressed, ?self}.toList()
      ..sort((a, b) => a.hex.compareTo(b.hex));
    final revocable = {...?state?.members.values.map((m) => m.nodeId.hex)};
    final messaging = ref.read(messagingServiceProvider);
    final seen = <String, DateTime?>{};
    for (final m in members) {
      seen[m.hex] = await messaging.lastSeen(m);
    }
    final offer = <NodeId>[];
    for (final m in members) {
      if (!revocable.contains(m.hex) || m == self) continue;
      if (suggestUnlinkingAfter(await messaging.silentFor(m))) {
        offer.add(m);
      }
    }
    if (!mounted) return;
    setState(() {
      _lastSeen = seen;
      _unlinkOffers = offer;
      _members = members;
      _rosterSelf = self;
      _revocable = revocable;
      _hasSovereignBundle = hasBundle;
      _certificateSaved = certificateSaved;
      _rosterReadFailed = false;
      _hasDeviceGroup = gidHex != null;
      _credentialKind = credentialKind;
      _myDevice = myDevice;
      _myDocument = myDocument;
      _loading = false;
    });
  }

  BootstrapInvite? _deviceInviteFromConfig(String? toml) {
    final fields = toml == null ? null : identityConfigFields(toml);
    if (fields == null) return null;
    return BootstrapInvite(
      publicKey: fields.publicKey,
      nonce: fields.nonce,
      algo: fields.algo,
    );
  }

  Future<void> _showSource() async {
    final svc = ref.read(groupServiceProvider);
    final stack = ref.read(realStackProvider);
    if (svc == null || stack == null) return;
    final changed = await showAppModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _SourceLinkSheet(
        service: svc,
        stack: stack,
        credentialKind: _credentialKind,
        myDevice: _myDevice,
      ),
    );
    if (changed == true) await _reload();
  }

  /// Renew this device's delegation: one secret, and the window moves.
  ///
  /// Deliberate, unlike the ride-along, so the outcome is reported either way.
  Future<void> _changeTrustedDevice(bool enabled) async {
    if (_trustBusy) return;
    setState(() => _trustBusy = true);
    try {
      await configureTrustedDeviceRenewal(context, ref, enabled: enabled);
    } catch (_) {
      if (mounted) {
        final l = AppL10n.of(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              enabled
                  ? l.trustedDeviceSetupFailed
                  : l.trustedDeviceForgetFailed,
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _trustBusy = false);
    }
  }

  Future<void> _renewDelegation() async {
    final expired =
        ref.read(deviceDelegationHealthProvider).state ==
        DeviceDelegationState.expired;
    await offerDeviceDelegationRenewal(context, ref, expired: expired);
    if (mounted) await _reload();
  }

  Future<void> _showRecoveryExport() async {
    final svc = ref.read(groupServiceProvider);
    if (svc == null) return;
    await showAppModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) =>
          _RecoveryExportSheet(service: svc, credentialKind: _credentialKind),
    );
    if (!mounted) return;
    ref.invalidate(identityRecoveryProvider);
    await _reload();
  }

  Future<void> _showRecoveryImport() async {
    final svc = ref.read(groupServiceProvider);
    if (svc == null) return;
    final changed = await showAppModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _RecoveryImportSheet(service: svc),
    );
    if (changed == true) await _reload();
  }

  Future<void> _showTarget() async {
    if (_openingTarget) return;
    final svc = ref.read(groupServiceProvider);
    final stack = ref.read(realStackProvider);
    if (svc == null || stack == null) return;
    _openingTarget = true;
    try {
      var device = _myDevice;
      var document = _myDocument;
      // The join action can be ready before the roster, and must also work
      // when a stale document prevents the roster from loading.
      if (device == null) {
        final storage = ref.read(storageProvider);
        device = _deviceInviteFromConfig(await storage.loadNodeConfig());
        final material = await readSovereignMaterial(storage);
        document = material == null
            ? null
            : decodeSovereignIdentity(material)?[kIdentityDocumentFile];
      }
      if (!mounted || svc.isDisposed || ref.read(realStackProvider) != stack) {
        return;
      }
      final changed = await showAppModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true,
        builder: (_) => _TargetLinkSheet(
          service: svc,
          stack: stack,
          myDevice: device,
          myDocument: document,
          restartNode: ref
              .read(appControllerProvider.notifier)
              .rebootHostedNodes,
        ),
      );
      if (changed == true && mounted) {
        if (widget.autoJoin &&
            ModalRoute.of(context)?.isCurrent == true &&
            Navigator.canPop(context)) {
          Navigator.of(context).pop();
        } else {
          await _reload();
        }
      }
    } catch (error) {
      devLog(
        () => 'xVeil[devices]: unable to open join sheet: ${error.runtimeType}',
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppL10n.of(context).devicesOperationFailed)),
        );
      }
    } finally {
      _openingTarget = false;
    }
  }

  /// Re-send the device-group snapshot to everyone already in the group.
  ///
  /// No phrase and no token: the membership is already signed, so this is only
  /// the delivery half repeating itself. Bounded, and it says which of the
  /// three things happened.
  Future<void> _resendSnapshot() async {
    final l = AppL10n.of(context);
    final svc = ref.read(groupServiceProvider);
    if (svc == null) return;
    setState(() => _resending = true);
    final outcome = await sendDeviceSnapshotBounded(svc.broadcastDeviceGroup);
    if (!mounted) return;
    setState(() => _resending = false);
    final text = switch (outcome) {
      DeviceSnapshotSend.sent => l.devicesSetupSent,
      DeviceSnapshotSend.timedOut => l.devicesSendUnreachable,
      DeviceSnapshotSend.noTargets => l.devicesSendNoTargets,
      DeviceSnapshotSend.failed => l.devicesOperationFailed,
    };
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  /// Ask [device] for the history this one was linked too late to see.
  ///
  /// The scope is the PERSON'S, up to a full copy — which is why this opens a
  /// sheet instead of doing something reasonable on their behalf. What comes
  /// back is ordinary device-sync events, so it arrives the same way anything
  /// else from a sibling does: gradually, and only while both are online.
  Future<void> _pullHistory(NodeId device) async {
    final l = AppL10n.of(context);
    final ask = await showAppModalBottomSheet<DeviceHistoryAsk>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => _HistoryAskSheet(device: device, ref: ref),
    );
    if (ask == null || !mounted) return;
    final svc = ref.read(groupServiceProvider);
    if (svc == null) return;
    var ok = false;
    try {
      final me = await svc.resolveMyDevice() ?? svc.selfId;
      final now = DateTime.now().millisecondsSinceEpoch;
      _lastAskMs = now > _lastAskMs ? now : _lastAskMs + 1;
      ok = await svc.postDeviceEvent(
        ask.toEvent(byDeviceHex: me.hex, tsMs: _lastAskMs),
      );
    } catch (e) {
      devLog(() => 'xVeil[devices]: history ask failed: $e');
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          ok ? l.devicesPullAsked(device.short) : l.devicesPullNotSent,
        ),
      ),
    );
  }

  Future<void> _revoke(NodeId device) async {
    final svc = ref.read(groupServiceProvider);
    final stack = ref.read(realStackProvider);
    if (svc == null || stack == null) return;
    bool isCurrent() =>
        mounted &&
        !svc.isDisposed &&
        identical(ref.read(groupServiceProvider), svc) &&
        identical(ref.read(realStackProvider), stack);

    final l = AppL10n.of(context);
    final usesCertificate = isRecoveryCredentialKind(_credentialKind);
    final words = await showDialog<String>(
      context: context,
      builder: (dialog) => SovereignSecretDialog(
        title: l.devicesRevokeTitle(device.short),
        confirmLabel: l.devicesRevoke,
        fieldLabel: usesCertificate ? l.devicesRecoveryCode : l.devicesPhrase,
        helperText: usesCertificate
            ? l.devicesRecoveryCodeHint
            : l.devicesPhraseHint,
        isRecoveryCode: usesCertificate,
        credentialKind: _credentialKind,
      ),
    );
    if (words == null || words.isEmpty || !isCurrent()) return;

    NativeSovereignGroupSigner? signer;
    var removed = false;
    var announced = false;
    var keyStillCertified = false;
    try {
      signer = await svc.openLocalSovereign(words);
      if (!isCurrent()) return;
      await svc.renewOwnDelegationQuietly(words);
      if (!isCurrent()) return;
      // Retire the cryptographic key before dropping group membership. Keep
      // both local operations independent of the node's network publication.
      final revocation = await RealVeilStack.revokeDeviceFromDocument(
        svc.storage,
        secret: words,
        deviceId: device.bytes,
        stagingBase: Directory.systemTemp.path,
        publicationTimeConfig: ref.read(delegationPublicationTimeProvider),
      );
      keyStillCertified = !revocation.keyIsRetired;
      if (!keyStillCertified && isCurrent()) {
        await svc.refreshOwnIdentityDocument?.call();
        if (!isCurrent()) return;
        removed = await svc.revokeDevice(device, sovereign: signer);
        if (!isCurrent()) return;
        announced = await svc.announceCurrentIdentityDocument(
          stack,
          isCurrent: isCurrent,
        );
      }
    } catch (error) {
      devLog(() => 'xVeil[devices]: revoke failed (${error.runtimeType})');
    } finally {
      signer?.close();
    }

    if (!isCurrent()) return;
    if (removed) {
      await _reload();
      if (!isCurrent() || announced) return;
    }
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          removed
              ? l.devicesRevokePublishFailed
              : keyStillCertified
              ? l.devicesRevokeKeyStillCertified
              : l.devicesRevokeFailed,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    // THIS DEVICE, asked of the device id and not the identity.
    //
    // The member list holds DEVICE ids while `identity.nodeId` is the
    // identity every device of the family shares, so on a linked or restored
    // device the two never match: this device drew itself as a sibling and
    // offered a revoke button for its own key. The native guard refuses to
    // retire the key it signs with, so the attempt could not succeed — it
    // simply presented an action that could only ever fail. Reported
    // 2026-08-18. The identity remains the fallback for the one device where
    // the two genuinely coincide and the device invite has not loaded yet.
    final identityId = ref.watch(appControllerProvider).identity?.nodeId;
    // Use the physical key resolved for this roster even if the stored
    // bootstrap invite is unavailable.
    final self = _rosterSelf ?? identityId;
    final nostr = ref.watch(nostrChatsProvider);
    final ready =
        ref.watch(groupServiceProvider) != null &&
        ref.watch(realStackProvider) != null;
    final phraseBacked = ref.watch(identityOriginProvider).value == 'phrase';
    final canOwn = ready && (_hasSovereignBundle || phraseBacked);
    // Driven from build, not initState: right after onboarding the node is
    // still coming up, so both providers read null for the first frames and an
    // initState call would open nothing and never retry.
    if (shouldOpenJoinSheet(
      autoJoin: widget.autoJoin,
      ready: ready,
      alreadyOpened: _autoJoinFired,
    )) {
      _autoJoinFired = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showTarget();
      });
    }
    if (shouldOpenRecoverySheet(
      autoRecovery: widget.autoRecovery,
      ready: ready,
      alreadyOpened: _autoRecoveryFired,
    )) {
      _autoRecoveryFired = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showRecoveryExport();
      });
    }
    return Scaffold(
      appBar: AppBar(
        leading: const RootedBackButton(),
        title: Text(l.settingsDevices),
      ),
      body: ListView(
        children: [
          // The marker records a local file export, not the current presence
          // of a backup. The reminder offers export without claiming that a
          // previously saved copy is missing.
          if (!_loading && _hasSovereignBundle && !_certificateSaved)
            Card(
              margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
              color: Theme.of(context).colorScheme.secondaryContainer,
              child: ListTile(
                leading: Icon(
                  Icons.info_outline,
                  color: Theme.of(context).colorScheme.onSecondaryContainer,
                ),
                title: Text(
                  l.devicesNoBackupTitle,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSecondaryContainer,
                  ),
                ),
                subtitle: Text(
                  l.devicesNoBackupBody,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onSecondaryContainer,
                  ),
                ),
                onTap: _showRecoveryExport,
              ),
            ),
          Consumer(
            builder: (context, trustRef, _) {
              final trust = trustRef.watch(trustedDeviceStateProvider);
              final state = trust.asData?.value;
              // Even if the stack cannot establish its binding anymore,
              // a previously stored trust record must remain revocable.
              if (trustRef.watch(deviceDelegationHealthProvider).state ==
                      DeviceDelegationState.notApplicable &&
                  (state == null || state == TrustedDeviceState.off)) {
                return const SizedBox.shrink();
              }
              final canEnable =
                  trustRef.watch(realStackProvider)?.trustedRenewalBinding !=
                  null;
              return Card(
                margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                child: Column(
                  children: [
                    SwitchListTile(
                      key: const ValueKey('trusted-device-renewal'),
                      secondary: const Icon(Icons.verified_user_outlined),
                      title: Text(l.trustedDeviceTitle),
                      subtitle: Text(
                        state == TrustedDeviceState.trusted
                            ? l.trustedDeviceEnabled
                            : state == TrustedDeviceState.unavailable
                            ? l.trustedDeviceUnavailable
                            : '${l.trustedDeviceDescription}\n${l.trustedDeviceOff}',
                      ),
                      value: state == TrustedDeviceState.trusted,
                      onChanged: _trustBusy || trust.isLoading || !canEnable
                          ? null
                          : _changeTrustedDevice,
                    ),
                    if (state == TrustedDeviceState.unavailable)
                      TextButton(
                        onPressed: _trustBusy
                            ? null
                            : () => _changeTrustedDevice(false),
                        child: Text(l.trustedDeviceDisable),
                      ),
                  ],
                ),
              );
            },
          ),
          // Credential health is independent of the roster. An expired
          // document can make that read fail, and must not hide its own fix.
          Builder(
            builder: (context) {
              final health = ref.watch(deviceDelegationHealthProvider).state;
              if (health == DeviceDelegationState.current ||
                  health == DeviceDelegationState.notApplicable) {
                return const SizedBox.shrink();
              }
              final expired = health == DeviceDelegationState.expired;
              final unavailable = health == DeviceDelegationState.unavailable;
              final timeUnavailable =
                  health == DeviceDelegationState.timeUnavailable;
              final notYetValid = health == DeviceDelegationState.notYetValid;
              final canRenew =
                  !unavailable &&
                  !timeUnavailable &&
                  (!notYetValid ||
                      ref.watch(delegationPublicationTimeProvider) != null);
              final scheme = Theme.of(context).colorScheme;
              final problem = expired || unavailable || notYetValid;
              final bg = problem
                  ? scheme.errorContainer
                  : scheme.secondaryContainer;
              final fg = problem
                  ? scheme.onErrorContainer
                  : scheme.onSecondaryContainer;
              return Card(
                margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                color: bg,
                child: ListTile(
                  leading: Icon(
                    problem ? Icons.warning_amber_rounded : Icons.schedule,
                    color: fg,
                  ),
                  title: Text(
                    expired
                        ? l.deviceDelegationExpiredHeadline
                        : notYetValid
                        ? l.deviceDelegationNotYetValidHeadline
                        : timeUnavailable
                        ? l.deviceDelegationTimeUnavailableHeadline
                        : unavailable
                        ? l.deviceDelegationUnavailableHeadline
                        : l.devicesDelegationExpiringTitle,
                    style: TextStyle(color: fg),
                  ),
                  subtitle: Text(
                    expired
                        ? l.deviceDelegationExpiredDetail
                        : notYetValid
                        ? l.deviceDelegationNotYetValidDetail
                        : timeUnavailable
                        ? l.deviceDelegationTimeUnavailableDetail
                        : unavailable
                        ? l.deviceDelegationUnavailableDetail
                        : l.devicesDelegationExpiringBody,
                    style: TextStyle(color: fg),
                  ),
                  trailing: !canRenew
                      ? null
                      : TextButton(
                          onPressed: _renewDelegation,
                          child: Text(l.devicesRenewNow),
                        ),
                  onTap: canRenew ? _renewDelegation : null,
                ),
              );
            },
          ),
          if (!_loading)
            for (final device in _unlinkOffers)
              Card(
                key: ValueKey('unlink-offer-${device.hex}'),
                margin: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                color: Theme.of(context).colorScheme.secondaryContainer,
                child: ListTile(
                  leading: Icon(
                    Icons.link_off,
                    color: Theme.of(context).colorScheme.onSecondaryContainer,
                  ),
                  title: Text(
                    l.devicesUnlinkOfferTitle(device.short),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSecondaryContainer,
                    ),
                  ),
                  subtitle: Text(
                    l.devicesUnlinkOfferBody,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSecondaryContainer,
                    ),
                  ),
                  isThreeLine: true,
                  trailing: TextButton(
                    onPressed: () => _revoke(device),
                    child: Text(l.devicesUnlinkAction),
                  ),
                ),
              ),
          if (_loading)
            const LinearProgressIndicator()
          else if (_rosterReadFailed)
            ListTile(
              leading: const Icon(Icons.error_outline),
              title: Text(l.devicesRosterUnavailable),
              trailing: TextButton(
                onPressed: _reload,
                child: Text(l.startupRetry),
              ),
            )
          else if (_members.isEmpty)
            ListTile(
              leading: const Icon(Icons.devices_outlined),
              title: Text(l.devicesNoGroup),
            )
          else
            for (final device in _members)
              ListTile(
                leading: Icon(
                  device == self ? Icons.devices : Icons.phonelink_outlined,
                ),
                title: Text(
                  device == self ? l.devicesThisDevice : device.short,
                ),
                subtitle: device == self
                    ? Text(device.short)
                    : _awayLine(context, l, device),
                trailing: device == self
                    ? const Icon(Icons.check)
                    // ONE MENU, not a row of icons. Unlinking used to be the
                    // only thing a device offered, so it sat here as a single
                    // button; asking it for history is the second, and a
                    // destructive action next to an ordinary one — as two
                    // adjacent taps — is how the wrong one gets pressed.
                    : PopupMenuButton<String>(
                        tooltip: l.devicesPullHistory,
                        onSelected: (choice) {
                          if (choice == 'routes') {
                            if (mounted && _members.contains(device)) {
                              showDeviceRoutes(context, ref, device);
                            }
                          } else if (choice == 'pull') {
                            _pullHistory(device);
                          } else if (choice == 'revoke') {
                            _revoke(device);
                          } else if (choice == 'nostr' && nostr != null &&
                              ref.read(nostrChatsProvider) == nostr) {
                            showNostrChatDialog(
                              context, ref, device, nostr, device: true,
                            );
                          }
                        },
                        itemBuilder: (_) => [
                          PopupMenuItem(
                            value: 'routes',
                            child: ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.route_outlined),
                              title: Text(l.deviceRouteTitle),
                            ),
                          ),
                          PopupMenuItem(
                            value: 'pull',
                            child: ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(Icons.history),
                              title: Text(l.devicesPullHistory),
                              subtitle: Text(l.devicesPullHistoryHint),
                              isThreeLine: true,
                            ),
                          ),
                          if (nostr != null &&
                              nostr.me != nostr.deviceId &&
                              device != nostr.me &&
                              device != nostr.deviceId)
                            PopupMenuItem(
                              value: 'nostr',
                              child: ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(Icons.hub_outlined),
                                title: Text(l.nostrDeviceTitle),
                              ),
                            ),
                          if (_revocable.contains(device.hex))
                            PopupMenuItem(
                              value: 'revoke',
                              child: ListTile(
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(Icons.link_off),
                                title: Text(l.devicesRevoke),
                              ),
                            ),
                        ],
                      ),
              ),
          const Divider(),
          // THE WAY BACK TO "SEND", which did not exist.
          //
          // Linking signs the new device into the registry and THEN sends it
          // the snapshot, and those are two separate steps in one sheet. The
          // joining side persists its half — it restores the pending admission
          // and shows "waiting" for as long as it takes. This side kept the
          // whole thing in a field: close the sheet and the minted token is
          // gone, the sheet reopens at "paste an invite", and the send step is
          // unreachable.
          //
          // So the pair stranded. The other device sat waiting for a send that
          // no screen could offer any more, and the membership it was waiting
          // on had already been signed. Reported by a person in exactly that
          // position, on a phone that could not join a desktop three metres
          // away.
          //
          // Offered whenever the group has somebody else in it, because that
          // is precisely when a re-send can do something.
          if (_members.length > 1)
            ListTile(
              leading: const Icon(Icons.send_outlined),
              title: Text(l.devicesResendSetup),
              subtitle: Text(
                _resending ? l.devicesWaitHint : l.devicesResendHint,
              ),
              enabled: !_resending,
              onTap: _resending ? null : _resendSnapshot,
            ),
          ListTile(
            leading: const Icon(Icons.add_link),
            title: HelpLabel(
              title: l.devicesLinkNew,
              help: l.devicesPhraseHint,
            ),
            enabled: canOwn,
            trailing: const Icon(Icons.chevron_right),
            onTap: canOwn ? _showSource : null,
          ),
          ListTile(
            leading: const Icon(Icons.qr_code_scanner),
            title: Text(l.devicesJoinExisting),
            enabled: ready,
            trailing: const Icon(Icons.chevron_right),
            onTap: ready ? _showTarget : null,
          ),
          const Divider(),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              l.devicesRecoverySection,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          ),
          ListTile(
            leading: const Icon(Icons.key_outlined),
            title: HelpLabel(
              title: l.devicesCreateRecovery,
              help: l.devicesCreateRecoveryHint,
            ),
            enabled: canOwn,
            trailing: const Icon(Icons.chevron_right),
            onTap: canOwn ? _showRecoveryExport : null,
          ),
          ListTile(
            leading: const Icon(Icons.settings_backup_restore),
            title: HelpLabel(
              title: l.devicesRecover,
              help: l.devicesRecoverHint,
            ),
            enabled: ready && !_hasDeviceGroup && !_hasSovereignBundle,
            trailing: const Icon(Icons.chevron_right),
            onTap: ready && !_hasDeviceGroup && !_hasSovereignBundle
                ? _showRecoveryImport
                : null,
          ),
        ],
      ),
    );
  }
}

class _RecoveryExportSheet extends StatefulWidget {
  const _RecoveryExportSheet({
    required this.service,
    required this.credentialKind,
  });

  final GroupService service;
  final String? credentialKind;

  @override
  State<_RecoveryExportSheet> createState() => _RecoveryExportSheetState();
}

class _RecoveryExportSheetState extends State<_RecoveryExportSheet> {
  final _secret = TextEditingController();
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  RecoveryProtection _protection = RecoveryProtection.code;
  bool _fileAccepted = false;
  String? _certificate;
  String? _code;
  NodeId? _nodeId;
  bool _busy = false;
  bool _failed = false;

  /// A refusal the person can act on, told apart from one they cannot.
  ///
  /// Every failure here used to arrive as one sentence about "the operation",
  /// because the whole body sat under `catch (_)`. The overwhelmingly common
  /// cause is a secret that does not open this identity — a dropped word, a
  /// typo — and that is the one case where saying so turns a dead end into a
  /// second attempt. Anything else keeps the generic message: guessing at a
  /// cause is worse than admitting there is none.
  bool _secretDidNotFit = false;

  @override
  void dispose() {
    _secret.clear();
    _secret.dispose();
    _password.clear();
    _password.dispose();
    _confirmation.clear();
    _confirmation.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (!validRecoveryProtection(
      _protection,
      _password.text,
      _confirmation.text,
      _fileAccepted,
    )) {
      return;
    }
    // Read by the SAME rule the phrase was written by. The native side
    // normalizes nothing — the secret goes into the KDF as raw bytes — so a
    // pasted phrase carrying a newline between two lines, a double space after
    // a wrap, or capitals from a notes app is simply the wrong key, and the
    // only symptom is a refusal. A recovery code is left alone: it is
    // base64url, where case is content.
    final secret = normalizeSovereignSecret(
      _secret.text,
      isRecoveryCode: isRecoveryCredentialKind(widget.credentialKind),
      credentialKind: widget.credentialKind,
    );
    _secret.clear();
    if (secret.isEmpty) return;
    final newPassword = _password.text;
    _password.clear();
    _confirmation.clear();
    setState(() {
      _busy = true;
      _failed = false;
      _secretDidNotFit = false;
    });
    try {
      final exported = await widget.service.exportRecoveryCertificate(
        secret,
        protection: _protection,
        password: newPassword,
      );
      // The secret is in hand for this operation anyway. Carrying the
      // delegation forward with it is the difference between a person who
      // never sees a renewal prompt and one who is asked again in a week.
      await widget.service.renewOwnDelegationQuietly(secret);
      if (exported == null) throw StateError('credential unavailable');
      final certificate = SovereignRecoveryCertificate.fromBytes(
        exported.certificate,
      );
      if (certificate.nodeId != exported.nodeId) {
        throw StateError('node id mismatch');
      }
      if (!mounted) return;
      setState(() {
        _certificate = certificate.toText();
        _code = exported.code;
        _nodeId = exported.nodeId;
      });
    } on VeilException {
      // The native layer refused to open the credential with this secret.
      // That is the answer the person needs: try the phrase again.
      if (mounted) {
        setState(() {
          _failed = true;
          _secretDidNotFit = true;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Write the certificate out as a file.
  ///
  /// The CERTIFICATE only. The code that unlocks it is deliberately not in
  /// here: the two together are the identity, and a backup that carries both
  /// in one file is a backup of the whole capability. They are a pair to be
  /// stored apart, which is the only reason the certificate may leave the
  /// device at all.
  ///
  /// The text form is what is written — it carries its own
  /// `xveil-recovery:v1:` prefix, so a file that has been renamed, pasted
  /// through a chat or recovered from a backup still identifies itself, and
  /// the import path parses exactly this.
  Future<void> _saveCertificateToFile() async {
    final l = AppL10n.of(context);
    final certificate = _certificate;
    final nodeId = _nodeId;
    if (certificate == null || nodeId == null || _busy) return;
    final suggested = 'xveil-recovery-${nodeId.hex.substring(0, 8)}.xvrc';
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final saved = await saveRecoveryCertificateToFile(certificate, suggested);
      if (!saved || !mounted) return;
      await widget.service.markRecoveryCertificateSaved();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _protection == RecoveryProtection.fileOnly
                ? l.recoveryFileOnlySaved
                : l.devicesCertificateSaved,
          ),
        ),
      );
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final usesCertificate = isRecoveryCredentialKind(widget.credentialKind);
    // The one screen in the app that shows a sovereign recovery capability:
    // the certificate AND the code that unlocks it, at the same time. A
    // screenshot, a screen recording or a shoulder is enough to reconstruct
    // the signer and mint new device-group state as this identity — a
    // long-lived capability, not a session secret.
    //
    // The lock overlay was the only place that asked for this protection.
    // Nothing here did, so the most dangerous sheet in the app was the one
    // screen a recorder could keep.
    return SecureScreenGuard(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          24,
          24,
          24,
          24 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _certificate == null
                  ? l.devicesCreateRecovery
                  : l.devicesCertificateReady,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            if (_certificate == null) ...[
              Text(l.recoveryReissueWarning),
              const SizedBox(height: 12),
              if (isFileOnlyCredentialKind(widget.credentialKind))
                Text(l.recoveryFileOnlyRisk)
              else
                TextField(
                  controller: _secret,
                  // Masked, and staying masked. A reveal toggle would read the
                  // secret back onto the screen, and `ssh_private_key_field_test`
                  // holds the invariant that a secret input either carries
                  // `obscureText: true` or goes through the widget that brings
                  // the screenshot guard with it. The word count below is the
                  // signal a bad paste actually needs, and it costs nothing.
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: isPasswordCredentialKind(widget.credentialKind)
                        ? l.recoveryPasswordLabel
                        : usesCertificate
                        ? l.devicesRecoveryCode
                        : l.devicesPhrase,
                    helperText: isPasswordCredentialKind(widget.credentialKind)
                        ? l.recoveryPasswordSaved
                        : usesCertificate
                        ? l.devicesRecoveryCodeHint
                        : l.devicesPhraseHint,
                  ),
                  onSubmitted: _busy ? null : (_) => _create(),
                ),
              // The one signal a masked field can honestly give. A phrase
              // pasted with a stray line break counts 25 against 24, and a
              // dropped word counts 23 — both invisible in a row of dots, and
              // both the whole of what went wrong.
              if (!usesCertificate) ...[
                const SizedBox(height: 8),
                Text(
                  l.devicesPhraseWordCount(
                    sovereignPhraseWordCount(_secret.text),
                    kSovereignPhraseWords,
                  ),
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 16),
              RecoveryProtectionPicker(
                protection: _protection,
                onProtectionChanged: (value) => setState(() {
                  _protection = value;
                  _fileAccepted = false;
                  _password.clear();
                  _confirmation.clear();
                }),
                password: _password,
                confirmation: _confirmation,
                accepted: _fileAccepted,
                onAccepted: (value) => setState(() => _fileAccepted = value),
                onPasswordChanged: () => setState(() {}),
                enabled: !_busy,
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed:
                    _busy ||
                        !validRecoveryProtection(
                          _protection,
                          _password.text,
                          _confirmation.text,
                          _fileAccepted,
                        )
                    ? null
                    : _create,
                icon: const Icon(Icons.key_outlined),
                label: Text(l.devicesCreateRecovery),
              ),
            ] else ...[
              Text(
                _protection == RecoveryProtection.code
                    ? l.devicesCertificateWarning
                    : _protection == RecoveryProtection.password
                    ? l.recoveryPasswordSaved
                    : l.recoveryFileOnlyRisk,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              const SizedBox(height: 12),
              Text('${l.nodeIdLabel}: ${_nodeId!.hex}'),
              const SizedBox(height: 12),
              SecretText(_certificate!, maxLines: 5, fontSize: 10),
              SecretCopyButton(
                label: l.devicesCopyCertificate,
                value: () => _certificate!,
                copiedMessage: l.devicesCertificateCopiedClears,
              ),
              OutlinedButton.icon(
                onPressed: _busy ? null : _saveCertificateToFile,
                icon: const Icon(Icons.save_alt),
                label: Text(
                  defaultTargetPlatform == TargetPlatform.macOS
                      ? l.devicesSaveCertificateInFolder
                      : l.devicesSaveCertificate,
                ),
              ),
              const SizedBox(height: 8),
              if (_protection == RecoveryProtection.code) ...[
                SecretText(_code!),
                SecretCopyButton(
                  label: l.devicesCopyCode,
                  value: () => _code!,
                  copiedMessage: l.devicesCodeCopiedClears,
                ),
              ],
            ],
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(),
              ),
            if (_failed)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _secretDidNotFit
                      ? l.devicesSecretDidNotFit
                      : l.devicesOperationFailed,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _RecoveryImportSheet extends StatefulWidget {
  const _RecoveryImportSheet({required this.service});
  final GroupService service;

  @override
  State<_RecoveryImportSheet> createState() => _RecoveryImportSheetState();
}

class _RecoveryImportSheetState extends State<_RecoveryImportSheet> {
  final _certificate = TextEditingController();
  final _code = TextEditingController();
  bool _busy = false;

  RecoveryProtection? get _protection {
    try {
      return SovereignRecoveryCertificate.parse(_certificate.text).protection;
    } catch (_) {
      return null;
    }
  }

  /// Why the last attempt failed, ready to show — not merely THAT it did.
  ///
  /// `gid == null` is a specific and fixable answer: this registry already
  /// holds devices, and recovery wants a fresh one. It used to be thrown as a
  /// StateError into a `catch (_)` that reported "Could not complete device
  /// linking" — generic, and about the wrong operation, since the reader was
  /// recovering rather than linking. The string that says the real thing sat
  /// unused in both ARBs.
  String? _failure;

  @override
  void dispose() {
    _certificate.clear();
    _certificate.dispose();
    _code.clear();
    _code.dispose();
    super.dispose();
  }

  /// Fill the field from a saved certificate file.
  ///
  /// Into the FIELD and not straight into the recovery: the person sees what
  /// was loaded and the node id it carries before anything is installed, and a
  /// file picked by mistake is corrected by picking another. The code is asked
  /// for separately because it is not in the file — by design.
  Future<void> _loadCertificateFromFile() async {
    final picked = await FilePicker.pickFiles(
      withData: false,
      withReadStream: true,
    );
    if (picked == null || !mounted) return;
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      final text = await readPickedFileTextBounded(
        picked.files.single,
        maxBytes: kMaxRecoveryCertificateFileBytes,
      );
      if (text == null) throw const FormatException('unreadable certificate');
      // Parse before showing it: a file that is not a certificate is said so
      // here, rather than becoming an opaque failure after the code is typed.
      SovereignRecoveryCertificate.parse(text);
      if (!mounted) return;
      _certificate.text = text.trim();
      setState(() {});
    } catch (_) {
      if (mounted) {
        setState(() => _failure = AppL10n.of(context).devicesOperationFailed);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _recover() async {
    final l = AppL10n.of(context);
    final code = switch (_protection) {
      RecoveryProtection.fileOnly => recoveryFileOnlyConfirmation,
      RecoveryProtection.password => _code.text,
      _ => _code.text.trim(),
    };
    _code.clear();
    setState(() {
      _busy = true;
      _failure = null;
    });
    try {
      final certificate = SovereignRecoveryCertificate.parse(_certificate.text);
      final gid = await widget.service.recoverDeviceGroupFromCertificate(
        certificate.bytes,
        code,
      );
      if (gid == null) {
        // Not an exception: it is the one outcome here the reader can act on,
        // and throwing it into the catch below is what turned it into "could
        // not complete device linking" — generic, and about the wrong
        // operation.
        if (mounted) setState(() => _failure = l.devicesFreshRegistryRequired);
        return;
      }
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l.devicesRecovered)));
      Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) setState(() => _failure = l.devicesOperationFailed);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return SecureScreenGuard(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          24,
          24,
          24,
          24 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l.devicesRecover,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(l.devicesRecoverHint),
            const SizedBox(height: 16),
            TextField(
              controller: _certificate,
              onChanged: (_) => setState(() {}),
              minLines: 3,
              maxLines: 6,
              decoration: InputDecoration(
                labelText: l.devicesCertificate,
                helperText: l.devicesCertificateHint,
              ),
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _busy ? null : _loadCertificateFromFile,
              icon: const Icon(Icons.folder_open),
              label: Text(l.devicesLoadCertificate),
            ),
            const SizedBox(height: 12),
            if (_protection == RecoveryProtection.fileOnly)
              Text(l.recoveryFileOnlyRisk)
            else
              TextField(
                controller: _code,
                obscureText: true,
                decoration: InputDecoration(
                  labelText: _protection == RecoveryProtection.password
                      ? l.recoveryPasswordLabel
                      : l.devicesRecoveryCode,
                  helperText: _protection == RecoveryProtection.password
                      ? l.recoveryPasswordSaved
                      : l.devicesRecoveryCodeHint,
                ),
                onSubmitted: _busy ? null : (_) => _recover(),
              ),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _busy ? null : _recover,
              icon: const Icon(Icons.settings_backup_restore),
              label: Text(l.devicesRecover),
            ),
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(),
              ),
            if (_failure != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _failure!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SourceLinkSheet extends ConsumerStatefulWidget {
  const _SourceLinkSheet({
    required this.service,
    required this.stack,
    required this.credentialKind,
    required this.myDevice,
  });
  final GroupService service;
  final RealVeilStack stack;
  final String? credentialKind;

  /// This device's own invite. Both devices of an identity hand out the same
  /// CONTACT invite, so "is the scanned invite me?" can only be answered by
  /// the device's own key. Null when the config cannot be read — the check
  /// then falls back to identity ids and refuses a sibling, as before.
  final BootstrapInvite? myDevice;

  @override
  ConsumerState<_SourceLinkSheet> createState() => _SourceLinkSheetState();
}

/// The usual flow starts with the existing device showing its code.
/// The reverse flow starts with the new device showing an invitation.
class DevicePairingTabs extends StatelessWidget {
  const DevicePairingTabs({
    super.key,
    required this.source,
    required this.reverse,
    required this.onChanged,
  });

  final bool source;
  final bool reverse;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return SegmentedButton<bool>(
      showSelectedIcon: false,
      expandedInsets: EdgeInsets.zero,
      segments: [
        for (final second in [false, true])
          ButtonSegment(
            value: second,
            label: Text(
              source != second ? l.devicesPairTabShow : l.devicesPairTabScan,
              textAlign: TextAlign.center,
            ),
          ),
      ],
      selected: {reverse},
      onSelectionChanged: onChanged == null
          ? null
          : (next) => onChanged!(next.single),
    );
  }
}

class _SourceLinkSheetState extends ConsumerState<_SourceLinkSheet> {
  final _phrase = TextEditingController();
  final _targetInvite = TextEditingController();
  String? _token;
  String? _error;
  bool _busy = false;
  bool _reverse = false;
  DevicePairingCode? _pairCode;
  DevicePairingLanServer? _pairServer;
  bool _pairUnavailable = false;
  void Function()? _stopListening;
  Timer? _pairExpiry;
  Timer? _readyTimeout;
  void Function()? _closeOnlineOffer;
  NodeId? _candidateIdentity;
  NodeId? _candidateDevice;
  bool _pairingApproved = false;
  bool _pairConfirmed = false;
  bool _snapshotScheduled = false;

  @override
  void initState() {
    super.initState();
    unawaited(_startPairing());
  }

  Future<void> _startPairing() async {
    final device = widget.myDevice;
    if (device == null) {
      if (mounted) setState(() => _pairUnavailable = true);
      return;
    }
    final channel = ref
        .read(messagingServiceProvider)
        .devicePairingOverlay
        .pairing;
    var code = DevicePairingCode.fresh(
      device,
      widget.stack.myInvite,
      hosts: const [],
      port: 0,
      supportsOverlay: true,
      wallClock: ref.read(applicationWallClockProvider),
    );
    try {
      final hosts = await localPairingAddresses();
      if (!mounted) return;
      if (hosts.isNotEmpty) {
        final server = await DevicePairingLanServer.start(
          code.ticket,
          _onPairRequest,
          bindAddresses: hosts.map(InternetAddress.new).toList(),
        );
        if (!mounted) {
          await server.close();
          return;
        }
        _pairServer = server;
        code = code.atEndpoint(hosts: server.boundHosts, port: server.port);
      }
    } catch (_) {
      // No private interface or permission is needed for the Veil route.
    }
    if (!mounted) return;
    try {
      _stopListening = channel.listen(code, _onPairRequest);
    } catch (_) {
      if (_pairServer == null) {
        setState(() => _pairUnavailable = true);
        return;
      }
    }
    _pairExpiry = Timer(DevicePairingCode.lifetime, () {
      if (!mounted || _candidateIdentity != null) return;
      _stopListening?.call();
      unawaited(_pairServer?.close());
      _pairServer = null;
      setState(() {
        _pairCode = null;
        _pairUnavailable = true;
      });
    });
    setState(() => _pairCode = code);
  }

  String? get _safetyCode {
    final code = _pairCode;
    final device = _candidateDevice;
    if (code == null || device == null) return null;
    return devicePairingSafetyCode(code.ticket, device);
  }

  Future<String> _onPairRequest(String raw) async {
    final code = _pairCode;
    if (!mounted || code == null) return jsonEncode({'k': 'closed'});
    try {
      final request = jsonDecode(raw) as Map<String, dynamic>;
      final kind = request['k'];
      if (kind == 'request') {
        if (_reverse) return jsonEncode({'k': 'rejected'});
        if (code.expired) return jsonEncode({'k': 'expired'});
        final invite = DeviceLinkInvite.parse(request['invite'] as String);
        final identity = NodeId.fromHex(request['id'] as String);
        if (!invite.namesTheDevice ||
            invite.isSelf(
              myDeviceNodeId: widget.myDevice!.nodeId,
              myIdentityId: widget.service.selfId,
            )) {
          return jsonEncode({'k': 'rejected'});
        }
        if (_candidateIdentity == null) {
          if (_busy || _token != null) return jsonEncode({'k': 'rejected'});
          setState(() {
            _targetInvite.text = invite.toUri();
            _candidateIdentity = identity;
            _candidateDevice = invite.nodeId;
            _pairConfirmed = false;
          });
        }
        if (_candidateIdentity != identity ||
            _candidateDevice != invite.nodeId ||
            _targetInvite.text != invite.toUri()) {
          return jsonEncode({'k': 'rejected'});
        }
        return jsonEncode(
          _pairingApproved ? {'k': 'token', 'value': _token} : {'k': 'pending'},
        );
      }
      if (kind == 'ready' &&
          _pairingApproved &&
          request['id'] == _candidateIdentity?.hex &&
          request['device'] == _candidateDevice?.hex) {
        if (!_snapshotScheduled) {
          _readyTimeout?.cancel();
          _snapshotScheduled = true;
          // Ready now comes only after the joining node has restarted under
          // the linked identity. A short gap lets the LAN ACK leave before
          // the snapshot starts using the overlay.
          Future<void>.delayed(const Duration(milliseconds: 500), () {
            if (mounted && !_busy) unawaited(_send());
          });
        }
        return jsonEncode({'k': 'ack'});
      }
      if (kind == 'failed' &&
          _pairingApproved &&
          request['id'] == _candidateIdentity?.hex &&
          request['device'] == _candidateDevice?.hex) {
        _readyTimeout?.cancel();
        setState(() => _error = AppL10n.of(context).devicesPairRestartFailed);
        return jsonEncode({'k': 'ack'});
      }
    } catch (_) {
      // Malformed local requests do not change the ceremony.
    }
    return jsonEncode({'k': 'rejected'});
  }

  @override
  void dispose() {
    _stopListening?.call();
    _pairExpiry?.cancel();
    _readyTimeout?.cancel();
    _closeOnlineOffer?.call();
    final server = _pairServer;
    if (server != null) unawaited(server.close());
    _phrase.clear();
    _phrase.dispose();
    _targetInvite.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    final raw = await Navigator.of(
      context,
    ).push<String>(MaterialPageRoute(builder: (_) => const QrScanScreen()));
    if (raw != null && mounted && _reverse) {
      setState(() => _targetInvite.text = raw);
    }
  }

  Future<void> _prepare() async {
    if (_busy) return;
    final l = AppL10n.of(context);
    if (_candidateIdentity != null && _pairCode?.expired == true) {
      // A request that arrived before expiry remains visible, but a decision
      // made after expiry must start with a new, fresh QR.
      setState(() => _error = l.devicesExpiredToken);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    NativeSovereignGroupSigner? signer;
    try {
      final link = DeviceLinkInvite.parse(_targetInvite.text);
      final target = link.device;
      if (link.isSelf(
        myDeviceNodeId: widget.myDevice?.nodeId ?? widget.service.selfId,
        myIdentityId: widget.service.selfId,
      )) {
        throw const FormatException('self device');
      }
      // Read BEFORE the merge, because the merge may need it: a hybrid
      // master's Falcon half lives only inside the credential, and the first
      // union of two documents that have never met is signed by the master.
      final words = normalizeSovereignSecret(
        _phrase.text,
        isRecoveryCode: isRecoveryCredentialKind(widget.credentialKind),
        credentialKind: widget.credentialKind,
      );
      _phrase.clear();
      await widget.service.renewOwnDelegationQuietly(words);
      if (!mounted || widget.service.isDisposed) return;
      // MERGE FIRST. Until this device's document names the one being linked,
      // the registry it publishes lists a single instance and everything sent
      // afterwards is sealed for nobody.
      final theirDoc = link.document;
      if (theirDoc != null && theirDoc.isNotEmpty) {
        // Throws when the document is refused — see `adoptCeremonyDocument`
        // for why a refusal must end the ceremony rather than read as
        // "nothing changed".
        await adoptCeremonyDocument(
          widget.service.storage,
          document: theirDoc,
          stagingBase: Directory.systemTemp.path,
          publicationTimeConfig: ref.read(delegationPublicationTimeProvider),
        );
      }
      await widget.stack.addContact(target);
      // THE DOCUMENT HALF of the same admission, FIRST. The group membership
      // is what the identity's own devices see; the DOCUMENT is what the
      // registry publishes, what mailbox envelopes fan to, and what any
      // THIRD device verifies the new subkey against. It goes before the
      // group half because a tombstoned device refuses HERE — and with the
      // group already grown the refusal used to vanish into "linked ok",
      // leaving a half-ghost member frames queue to that no verifier
      // accepts. The reverse mismatch (document names it, group add fails)
      // is harmless: nothing queues to a non-member, and a retry is
      // idempotent.
      final targetDelegation = await RealVeilStack.delegateDeviceIntoDocument(
        widget.service.storage,
        secret: words,
        devicePubkey: target.publicKey,
        stagingBase: Directory.systemTemp.path,
        publicationTimeConfig: ref.read(delegationPublicationTimeProvider),
      );
      if (!targetDelegation.documentNamesDevice) {
        // FAIL CLOSED, before the group grows. A membership the document
        // does not back is the half-linked state: the group trusts a key no
        // master certified, every row that device signs fails verification
        // on every peer, and the operator was told the link succeeded.
        // Reported 2026-08-18; the delegation's `false` used to be ignored.
        throw const _DocumentNotAmended();
      }
      signer = await widget.service.openLocalSovereign(words);
      // RETRO-delegation of members the group admitted before the document
      // learned to grow at link time — see the stand hook's twin for the
      // measurement that forced this.
      for (final entry in (await widget.service.deviceWriterKeys()).entries) {
        if (entry.key == target.nodeId) continue;
        try {
          await RealVeilStack.delegateDeviceIntoDocument(
            widget.service.storage,
            secret: words,
            devicePubkey: entry.value,
            stagingBase: Directory.systemTemp.path,
            publicationTimeConfig: ref.read(delegationPublicationTimeProvider),
          );
        } on _DocumentNotAmended {
          if (mounted) setState(() => _error = l.devicesDocumentNotAmended);
        } on TombstonedDeviceException {
          // A revoked OLD member still listed by the group is its own
          // cleanup, not this ceremony's failure.
        }
      }
      // Confirm the current document before admitting the device. Retries also
      // reach this step when a previous attempt already saved its delegation.
      final document = await widget.stack.refreshSovereignDocument(
        widget.service.storage,
      );
      if (document == null) {
        throw StateError('identity document was not loaded');
      }
      if (!mounted || widget.service.isDisposed) return;
      if (_candidateIdentity != null && _pairCode?.expired == true) {
        setState(() => _error = l.devicesExpiredToken);
        return;
      }
      final linked = await widget.service.linkDevice(
        target.nodeId,
        sovereign: signer,
        broadcastSnapshot: false,
      );
      if (!linked) throw StateError('membership rejected');
      final sourceKey = widget.myDevice?.publicKey;
      final onlineOffer =
          link.supportsOnlineFreshness &&
              sourceKey != null &&
              sourceKey.length == 32 &&
              target.publicKey.length == 32
          ? OnlineDeviceLinkOffer.create(sourceKey, target.nodeId)
          : null;
      final token = await widget.service.createDeviceLinkToken(
        sourceDevice: widget.myDevice?.nodeId,
        document: document,
        onlineOffer: onlineOffer,
        widget.stack.myInvite,
      );
      if (token == null) throw StateError('token unavailable');
      if (!mounted) return;
      if (onlineOffer != null) {
        _closeOnlineOffer?.call();
        _closeOnlineOffer = ref
            .read(messagingServiceProvider)
            .devicePairingOverlay
            .offer(token, target.publicKey);
      }
      if (_candidateIdentity != null) {
        _pairingApproved = true;
        _readyTimeout?.cancel();
        _readyTimeout = Timer(const Duration(seconds: 90), () {
          if (mounted && !_snapshotScheduled) {
            setState(() => _error = AppL10n.of(context).devicesPairCannotReach);
          }
        });
        setState(() => _token = token.toUri());
      } else {
        setState(() => _token = token.toUri());
      }
    } on TombstonedDeviceException {
      // Not "could not complete": this refusal is permanent, and the person
      // needs to know the way forward is a fresh device key, not a retry.
      if (mounted) setState(() => _error = l.devicesRelinkRevoked);
    } on TimeoutException {
      if (mounted) setState(() => _error = l.devicesIdentityRefreshTimedOut);
    } catch (_) {
      if (mounted) setState(() => _error = l.devicesOperationFailed);
    } finally {
      signer?.close();
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _send() async {
    final l = AppL10n.of(context);
    setState(() => _busy = true);
    final outcome = await sendDeviceSnapshotBounded(
      widget.service.broadcastDeviceGroup,
    );
    if (!mounted) return;
    setState(() => _busy = false);
    switch (outcome) {
      case DeviceSnapshotSend.sent:
        // MEMBERSHIP FIRST, THEN THE HISTORY. The broadcast above says who the
        // devices are and nothing about what the identity has ever said, so a
        // device linked without the seed adopts the group correctly and opens
        // to an empty app. Not awaited: the snapshots are already on their way
        // and the person is done here — the sheet closes, and a seed that takes
        // its time does not hold it open.
        unawaited(_seedHistory());
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(l.devicesSetupSent)));
        Navigator.of(context).pop(true);
      // Each of these used to be the same "could not complete device linking",
      // and one of them used to be no message at all, forever.
      case DeviceSnapshotSend.timedOut:
        setState(() => _error = l.devicesSendUnreachable);
      case DeviceSnapshotSend.noTargets:
        setState(() => _error = l.devicesSendNoTargets);
      case DeviceSnapshotSend.failed:
        setState(() => _error = l.devicesOperationFailed);
    }
  }

  /// Ship the identity's existing groups to every OTHER device of it.
  ///
  /// Best-effort and deliberately silent: the link itself has already
  /// succeeded, and a history that arrives late still arrives — the next link,
  /// nudge or reconnect re-sends whatever is missing. Failing the ceremony over
  /// it would be the wrong trade.
  Future<void> _seedHistory() async {
    try {
      for (final device in await widget.service.otherDeviceIds()) {
        await widget.service.seedDevice(device);
      }
    } catch (_) {
      // Nothing to tell the person: the devices are linked either way.
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final usesCertificate = isRecoveryCredentialKind(widget.credentialKind);
    // The recovery export sheet was guarded and this one was not, on the
    // reasoning that a QR is a picture. It is not: `QrImageView` is handed the
    // adoption token verbatim, so a photograph of the code IS the token — the
    // same capability, in a form any camera in the room can lift from across a
    // desk, and one the token's own text is printed beside anyway. The sheet
    // also takes the recovery code or phrase in the branch above.
    return SecureScreenGuard(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          24,
          24,
          24,
          24 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l.devicesLinkNew,
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 16),
            if (_token == null) ...[
              if (_candidateIdentity == null) ...[
                DevicePairingTabs(
                  source: true,
                  reverse: _reverse,
                  onChanged: _busy
                      ? null
                      : (value) => setState(() {
                          _reverse = value;
                          _error = null;
                          _targetInvite.clear();
                          _phrase.clear();
                        }),
                ),
                const SizedBox(height: 12),
                if (_reverse) ...[
                  Text(l.devicesTargetInviteHint),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    onPressed: _busy ? null : _scan,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: Text(l.devicesPairScan),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _targetInvite,
                    onChanged: (_) => setState(() {}),
                    minLines: 1,
                    maxLines: 3,
                    decoration: InputDecoration(
                      labelText: l.devicesTargetInvite,
                    ),
                  ),
                ] else if (_pairCode != null) ...[
                  Text(l.devicesPairQrHint),
                  const SizedBox(height: 12),
                  Center(child: _linkCodeQr(context, _pairCode!.toUri(), 220)),
                  const SizedBox(height: 12),
                  Text(l.devicesPairQrExpires),
                  const SizedBox(height: 8),
                  SecretCopyButton(
                    label: l.actionCopy,
                    value: () => _pairCode!.toUri(),
                    copiedMessage: l.devicesTokenCopiedClears,
                  ),
                ] else if (_pairUnavailable) ...[
                  Text(l.devicesPairLanUnavailable),
                ] else
                  const Center(child: CircularProgressIndicator()),
              ] else ...[
                Text(
                  l.devicesPairRequest(_candidateDevice!.short, _safetyCode!),
                ),
                const SizedBox(height: 8),
                Text(l.devicesPairCompare),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _pairConfirmed,
                  onChanged: _busy
                      ? null
                      : (value) =>
                            setState(() => _pairConfirmed = value ?? false),
                  title: Text(l.devicesPairCodesMatch),
                ),
              ],
              if (_candidateIdentity != null || _reverse) ...[
                const SizedBox(height: 12),
                if (isFileOnlyCredentialKind(widget.credentialKind))
                  Text(l.recoveryFileOnlyRisk)
                else
                  TextField(
                    controller: _phrase,
                    obscureText: true,
                    decoration: InputDecoration(
                      labelText: isPasswordCredentialKind(widget.credentialKind)
                          ? l.recoveryPasswordLabel
                          : usesCertificate
                          ? l.devicesRecoveryCode
                          : l.devicesPhrase,
                      helperText:
                          isPasswordCredentialKind(widget.credentialKind)
                          ? l.recoveryPasswordSaved
                          : usesCertificate
                          ? l.devicesRecoveryCodeHint
                          : l.devicesPhraseHint,
                    ),
                  ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed:
                      _busy ||
                          _targetInvite.text.isEmpty ||
                          (_candidateIdentity != null && !_pairConfirmed)
                      ? null
                      : _prepare,
                  icon: const Icon(Icons.lock_outline),
                  label: Text(l.devicesPrepare),
                ),
              ],
            ] else if (_pairingApproved) ...[
              if (_error == null) ...[
                Text(l.devicesPairSending),
                const SizedBox(height: 12),
                const LinearProgressIndicator(),
              ],
              ExpansionTile(
                title: Text(l.devicesPairManualFallback),
                children: [
                  Text(l.devicesAdoptionQrHint),
                  const SizedBox(height: 12),
                  Center(child: _linkCodeQr(context, _token!, 220)),
                  SecretCopyButton(
                    label: l.actionCopy,
                    value: () => _token!,
                    copiedMessage: l.devicesTokenCopiedClears,
                  ),
                  FilledButton.icon(
                    onPressed: _busy ? null : _send,
                    icon: const Icon(Icons.send),
                    label: Text(l.devicesSendSetup),
                  ),
                ],
              ),
            ] else ...[
              Text(
                l.devicesAdoptionQrTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              Text(l.devicesAdoptionQrHint),
              const SizedBox(height: 16),
              Center(child: _linkCodeQr(context, _token!, 220)),
              if (_token!.startsWith('veil:xveil-device?v=1&') &&
                  _token!.length > 480)
                OutlinedButton.icon(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (_) => BrowserLinkQr(_token!),
                  ),
                  icon: const Icon(Icons.qr_code),
                  label: Text(l.browserLinkQr),
                ),
              SecretText(_token!, fontSize: 10),
              SecretCopyButton(
                label: l.actionCopy,
                value: () => _token!,
                copiedMessage: l.devicesTokenCopiedClears,
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _busy ? null : _send,
                icon: const Icon(Icons.send),
                label: Text(l.devicesSendSetup),
              ),
            ],
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _TargetLinkSheet extends ConsumerStatefulWidget {
  const _TargetLinkSheet({
    required this.service,
    required this.stack,
    required this.myDevice,
    required this.myDocument,
    required this.restartNode,
  });
  final GroupService service;
  final RealVeilStack stack;

  /// Restarts this device's node under the identity it has just joined — see
  /// [adoptionNeedsNodeRestart].
  final Future<bool> Function() restartNode;

  /// Goes into the QR the source scans — this device's own key, the thing that
  /// tells it from its siblings and makes it addressable. Never in the contact
  /// invite.
  final BootstrapInvite? myDevice;

  /// Travels with it: until the source's document names this device, nothing
  /// it sends can be sealed for us. See [DeviceLinkInvite.document].
  final Uint8List? myDocument;

  @override
  ConsumerState<_TargetLinkSheet> createState() => _TargetLinkSheetState();
}

class _TargetLinkSheetState extends ConsumerState<_TargetLinkSheet> {
  final _token = TextEditingController();
  Timer? _poll;
  DeviceLinkToken? _pending;
  String? _error;
  bool _busy = false;
  bool _reverse = false;
  DevicePairingCode? _pairCode;
  Timer? _pairRetry;
  Timer? _pairTroubleTimer;
  void Function()? _cancelOnlineRequest;
  String? _pairRequesterId;
  // The target sheet closes before the node restarts. Resolve the new
  // session on each ready attempt instead of retaining the retired transport.
  late final _scope = ProviderScope.containerOf(context, listen: false);
  PairingChannel _channel() =>
      _scope.read(messagingServiceProvider).devicePairingOverlay.pairing;
  bool _requestSending = false;
  String? _pairSafetyCode;

  /// "Heavy media too?" — asked here, before the link, because this is the
  /// one moment the person is deciding what this device should hold.
  bool _heavyMedia = false;

  @override
  void initState() {
    super.initState();
    _restorePending();
  }

  Future<void> _restorePending() async {
    final pending = await widget.service.pendingDeviceAdoption();
    if (pending == null || !mounted) return;
    setState(() => _pending = pending);
    _poll = Timer.periodic(const Duration(seconds: 1), (_) => _checkDone());
    await _checkDone();
  }

  @override
  void dispose() {
    _poll?.cancel();
    _pairRetry?.cancel();
    _pairTroubleTimer?.cancel();
    _cancelOnlineRequest?.call();
    _token.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    final raw = await Navigator.of(
      context,
    ).push<String>(MaterialPageRoute(builder: (_) => const QrScanScreen()));
    if (raw == null || !mounted) return;
    if (raw.startsWith(DevicePairingCode.scheme)) {
      await _joinByQr(raw);
      return;
    }
    _token.text = raw;
    await _prepare();
  }

  Future<void> _joinByQr(String raw) async {
    final l = AppL10n.of(context);
    try {
      final code = DevicePairingCode.parse(raw);
      if (code.expired || widget.myDevice == null) {
        throw const FormatException('expired or no device key');
      }
      if (code.identity == widget.stack.myInvite.nodeId) {
        throw const FormatException('self identity');
      }
      // This is a join INTO the QR's identity, not a merge of two restored
      // devices of that identity. An already configured target has a foreign
      // document which cannot authorise the source and must not be adopted
      // there. The source certifies this physical key after code confirmation;
      // its resulting document comes back in the approved link token.
      if (!mounted) return;
      _pairRetry?.cancel();
      setState(() {
        _pairCode = code;
        _pairRequesterId = widget.stack.myInvite.nodeId.hex;
        _pairSafetyCode = devicePairingSafetyCode(
          code.ticket,
          widget.myDevice!.nodeId,
        );
        _error = null;
      });
      _pairRetry = Timer.periodic(const Duration(seconds: 4), (_) {
        unawaited(_pollPairing());
      });
      _armPairTrouble(code);
      unawaited(_pollPairing());
    } catch (_) {
      if (mounted) setState(() => _error = l.devicesInvalidToken);
    }
  }

  void _armPairTrouble(DevicePairingCode code) {
    _pairTroubleTimer?.cancel();
    _pairTroubleTimer = Timer(
      Duration(seconds: code.supportsOverlay ? 55 : 20),
      () {
        if (mounted && _pairCode == code && _pending == null) {
          _endPairingWithError(AppL10n.of(context).devicesPairCannotReach);
        }
      },
    );
  }

  void _endPairingWithError(String message) {
    _pairRetry?.cancel();
    _pairTroubleTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _pairCode = null;
      _pairRequesterId = null;
      _error = message;
    });
  }

  Future<void> _pollPairing() async {
    if (_requestSending || _pending != null || _busy) return;
    final code = _pairCode;
    final requester = _pairRequesterId;
    final device = widget.myDevice;
    if (code == null || requester == null || device == null) return;
    _requestSending = true;
    try {
      final reply = await DevicePairingLanClient.requestLink(
        code,
        channel: code.supportsOverlay ? _channel() : null,
        identity: NodeId.fromHex(requester),
        invite: DeviceLinkInvite(device: device, supportsOnlineFreshness: true),
      );
      if (!mounted || _pairCode != code) return;
      if (_error != null) setState(() => _error = null);
      final raw = reply.token;
      if (raw != null) {
        _pairRetry?.cancel();
        _pairTroubleTimer?.cancel();
        unawaited(_adopt(raw, code: code, grant: reply.grant));
      } else if (reply.kind == 'expired' || reply.kind == 'rejected') {
        _endPairingWithError(
          reply.kind == 'expired'
              ? AppL10n.of(context).devicesExpiredToken
              : AppL10n.of(context).devicesInvalidToken,
        );
      } else if (reply.kind == 'pending') {
        _armPairTrouble(code);
      }
    } on FormatException {
      if (mounted && _pairCode == code) {
        _endPairingWithError(AppL10n.of(context).devicesInvalidToken);
      }
    } catch (error) {
      if (!code.supportsOverlay &&
          mounted &&
          _pairCode == code &&
          isPairingLanAccessDenied(error)) {
        _endPairingWithError(AppL10n.of(context).devicesPairLanDenied);
      }
    } finally {
      _requestSending = false;
    }
  }

  Future<void> _signalReady(
    DevicePairingCode code,
    String requesterId,
    NodeId myDevice,
  ) async {
    final ready = jsonEncode({
      'k': 'ready',
      'id': requesterId,
      'device': myDevice.hex,
    });
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        final reply = await DevicePairingLanClient.exchange(
          code,
          ready,
          fallback: _channel,
        );
        if ((jsonDecode(reply) as Map<String, dynamic>)['k'] == 'ack') return;
      } catch (_) {
        // The source also has a manual send button if the reply was lost.
      }
      if (attempt < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
    }
  }

  Future<void> _signalRestartFailed(
    DevicePairingCode code,
    String requesterId,
    NodeId myDevice,
  ) async {
    try {
      await DevicePairingLanClient.exchange(
        code,
        jsonEncode({'k': 'failed', 'id': requesterId, 'device': myDevice.hex}),
        fallback: _channel,
      );
    } catch (_) {
      // The source also has a bounded timeout for a lost LAN response.
    }
  }

  Future<void> _prepare() async {
    if (_busy) return;
    final raw = _token.text.trim();
    if (raw.startsWith(DevicePairingCode.scheme)) {
      // The same setup code can arrive from the camera or an explicit paste,
      // including on computers without a camera. Keep source confirmation.
      await _joinByQr(raw);
      return;
    }
    await _adopt(raw);
  }

  Future<void> _adopt(
    String raw, {
    DevicePairingCode? code,
    LanDeviceLinkGrant? grant,
  }) async {
    if (_busy) return;
    final l = AppL10n.of(context);
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final token = grant?.token ?? DeviceLinkToken.parse(raw);
      if (code != null &&
          (token.source != code.identity ||
              token.sourceDevice != code.device.nodeId)) {
        throw const FormatException('pairing source mismatch');
      }
      final myDevice = widget.myDevice?.nodeId;
      final wallClock = ref.read(applicationWallClockProvider) ?? DateTime.now;
      if (grant != null
          ? !grant.permits(token, myDevice)
          : token.onlineOffer == null &&
                token.isExpired(wallClock().millisecondsSinceEpoch)) {
        throw const FormatException('expired');
      }
      if (token.onlineOffer case final offer?) {
        if (offer.recipient != myDevice) {
          throw const FormatException('pairing device mismatch');
        }
      }
      await widget.stack.addContact(token.sourceInvite);
      if (!mounted || widget.service.isDisposed) return;
      OnlineDeviceLinkGrant? onlineGrant;
      if (grant == null && token.onlineOffer != null && myDevice != null) {
        final exchange = ref
            .read(messagingServiceProvider)
            .devicePairingOverlay;
        _cancelOnlineRequest = () => exchange.cancel(token);
        onlineGrant = await exchange.confirm(
          token,
          recipient: myDevice,
          replyTo: widget.stack.myInvite.nodeId,
        );
        _cancelOnlineRequest = null;
        if (!mounted || widget.service.isDisposed) return;
      }
      final theirDoc = token.document;
      final hasDocument = theirDoc != null && theirDoc.isNotEmpty;
      final needsRestart =
          adoptionNeedsNodeRestart(
            runningIdentity: widget.stack.myInvite.nodeId,
            token: token,
          ) ||
          (hasDocument && widget.stack.identityDir == null);
      if (hasDocument) {
        await adoptCeremonyDocument(
          widget.service.storage,
          document: theirDoc,
          stagingBase: Directory.systemTemp.path,
          publicationTimeConfig: ref.read(delegationPublicationTimeProvider),
        );
        // An existing identity must confirm the document even on a retry
        // that made no storage changes. A different identity loads it at boot.
        if (!needsRestart &&
            !await widget.stack.refreshSovereignIdentity(
              widget.service.storage,
            )) {
          throw StateError('identity document was not loaded');
        }
      }
      if (!mounted || widget.service.isDisposed) return;
      if (!await widget.service.prepareDeviceAdoption(
        token,
        myDevice: myDevice,
        lanGrant: grant,
        onlineGrant: onlineGrant,
      )) {
        throw StateError('admission rejected');
      }
      _token.clear();
      await widget.service.storage.putSetting(
        kHeavyHistoryMediaUntilKey,
        LocalHistoryMediaWindow(
          LocalHistoryRetentionClock(),
        ).encodeChoice(_heavyMedia),
      );
      // The admission is on disk, so it survives the restart; the node comes
      // back as the identity the token names and takes the snapshot then.
      if (needsRestart) {
        final restart = widget.restartNode;
        final requesterId = _pairRequesterId;
        if (mounted) Navigator.of(context).pop(true);
        unawaited(() async {
          // The source must not send the snapshot while this node still runs
          // under its temporary identity. The node restart can take longer
          // than the old fixed five-second delay.
          final restarted = await signalPairingReadyAfterRestart(
            restart: restart,
            signalReady: () async {
              if (code != null && requesterId != null && myDevice != null) {
                await _signalReady(code, requesterId, myDevice);
              }
            },
          );
          if (!restarted &&
              code != null &&
              requesterId != null &&
              myDevice != null) {
            await _signalRestartFailed(code, requesterId, myDevice);
          }
        }());
        return;
      }
      if (code != null && _pairRequesterId != null && myDevice != null) {
        await _signalReady(code, _pairRequesterId!, myDevice);
      }
      if (!mounted) return;
      setState(() => _pending = token);
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 1), (_) => _checkDone());
      await _checkDone();
    } on OnlineDeviceLinkUnavailable catch (e) {
      if (!mounted) return;
      setState(
        () => _error = e.expired
            ? l.devicesExpiredToken
            : l.devicesSendUnreachable,
      );
    } on FormatException catch (e) {
      if (!mounted) return;
      setState(
        () => _error = e.message == 'expired'
            ? l.devicesExpiredToken
            : l.devicesInvalidToken,
      );
    } on TimeoutException {
      if (mounted) setState(() => _error = l.devicesIdentityRefreshTimedOut);
    } catch (_) {
      if (mounted) setState(() => _error = l.devicesOperationFailed);
    } finally {
      _cancelOnlineRequest = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _checkDone() async {
    final pending = _pending;
    if (pending == null) return;
    if (await widget.service.deviceGroupIdHex() != pending.groupId.hex) return;
    _poll?.cancel();
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(AppL10n.of(context).devicesJoined)));
    Navigator.of(context).pop(true);
  }

  Future<void> _cancel() async {
    await widget.service.cancelPendingDeviceAdoption();
    if (mounted) Navigator.of(context).pop(false);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    // The device's own invite when it is readable; the identity one only as a
    // last resort, which an older build's QR already is.
    final myInvite = widget.myDevice == null
        ? widget.stack.myInvite.toUri()
        : DeviceLinkInvite(
            device: widget.myDevice!,
            document: widget.myDocument,
            supportsOnlineFreshness: true,
          ).toUri();
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        24,
        24,
        24,
        24 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l.devicesJoinExisting,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: 12),
          if (_pending == null) ...[
            if (_pairCode == null) ...[
              DevicePairingTabs(
                source: false,
                reverse: _reverse,
                onChanged: _busy
                    ? null
                    : (value) => setState(() {
                        _reverse = value;
                        _token.clear();
                        _error = null;
                      }),
              ),
              const SizedBox(height: 12),
              if (_reverse) ...[
                Text(l.devicesShowMyInvite),
                const SizedBox(height: 8),
                Center(child: _linkCodeQr(context, myInvite, 170)),
                TextButton.icon(
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: myInvite)),
                  icon: const Icon(Icons.copy),
                  label: Text(l.actionCopy),
                ),
                Text(l.devicesPairReplyHint),
              ] else
                Text(l.devicesPairScanHint),
              if (!ref.watch(bundledSeedsChoiceProvider))
                TextButton.icon(
                  onPressed: _busy
                      ? null
                      : () => showAppModalBottomSheet<void>(
                          context: context,
                          showDragHandle: true,
                          isScrollControlled: true,
                          builder: (_) => const AddPeerSheet(),
                        ),
                  icon: const Icon(Icons.add_link),
                  label: Text(l.seedsNoNodeAction),
                ),
              const SizedBox(height: 10),
              FilledButton.icon(
                onPressed: _busy ? null : _scan,
                icon: const Icon(Icons.qr_code_scanner),
                label: Text(
                  _reverse ? l.devicesPairReplyScan : l.devicesPairScan,
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _token,
                onChanged: (_) => setState(() {}),
                minLines: 1,
                maxLines: 3,
                decoration: InputDecoration(labelText: l.devicesJoinToken),
              ),
            ] else ...[
              Text(l.devicesPairWait(_pairSafetyCode!)),
              const LinearProgressIndicator(),
              TextButton(
                onPressed: _busy
                    ? null
                    : () => setState(() {
                        _pairRetry?.cancel();
                        _pairTroubleTimer?.cancel();
                        _pairCode = null;
                        _pairRequesterId = null;
                      }),
                child: Text(l.devicesCancelPending),
              ),
            ],
            const SizedBox(height: 8),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: _heavyMedia,
              onChanged: _busy ? null : (v) => setState(() => _heavyMedia = v),
              title: Text(l.devicesHistoryHeavyMedia),
              subtitle: Text(l.devicesHistoryHeavyMediaHint),
            ),
            const SizedBox(height: 8),
            FilledButton(
              onPressed: _busy || _pairCode != null || _token.text.isEmpty
                  ? null
                  : _prepare,
              child: Text(l.devicesPrepare),
            ),
          ] else ...[
            const Icon(Icons.phonelink_lock_outlined, size: 52),
            const SizedBox(height: 12),
            Text(
              l.devicesWaitTitle,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(l.devicesWaitHint, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
            TextButton(onPressed: _cancel, child: Text(l.devicesCancelPending)),
          ],
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: LinearProgressIndicator(),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
    );
  }
}

/// Choosing what a history request brings over.
///
/// Everything here is a narrowing of a FULL COPY, which is the default: the
/// person is deciding what to leave behind, not what to include. Contacts and
/// their statuses are deliberately not on the list — a device holding a
/// conversation without the contact behind it turns away the next message that
/// arrives in it, so they are correctness, not a preference.
class _HistoryAskSheet extends StatefulWidget {
  const _HistoryAskSheet({required this.device, required this.ref});

  final NodeId device;
  final WidgetRef ref;

  @override
  State<_HistoryAskSheet> createState() => _HistoryAskSheetState();
}

class _HistoryAskSheetState extends State<_HistoryAskSheet> {
  /// Null is "everything" — see the class comment.
  int? _perConversation;
  bool _calls = true;
  bool _reads = true;
  bool _files = true;

  /// Null is "every conversation"; a set is the ones chosen.
  Set<String>? _peers;

  List<Contact>? _contacts;

  @override
  void initState() {
    super.initState();
    unawaited(_loadContacts());
  }

  Future<void> _loadContacts() async {
    try {
      final conversations = await widget.ref
          .read(storageProvider)
          .loadConversations();
      if (!mounted) return;
      setState(() => _contacts = [for (final c in conversations) c.peer]);
    } catch (_) {
      // The picker is an option, not the sheet: a contact list that cannot be
      // read leaves "every conversation", which is the default anyway.
    }
  }

  Future<void> _pickConversations() async {
    final all = _contacts;
    if (all == null || all.isEmpty) return;
    final chosen = Set<String>.from(_peers ?? all.map((c) => c.nodeId.hex));
    final result = await showAppModalBottomSheet<Set<String>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheet) => StatefulBuilder(
        builder: (_, setSheet) => SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final c in all)
                      CheckboxListTile(
                        value: chosen.contains(c.nodeId.hex),
                        title: Text(
                          (c.name ?? '').isNotEmpty ? c.name! : c.nodeId.short,
                        ),
                        subtitle: Text(c.nodeId.short),
                        onChanged: (on) => setSheet(
                          () => on == true
                              ? chosen.add(c.nodeId.hex)
                              : chosen.remove(c.nodeId.hex),
                        ),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: FilledButton(
                  onPressed: () => Navigator.of(sheet).pop(chosen),
                  child: Text(AppL10n.of(sheet).devicesPullConfirm),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      // Everything ticked is the same request as "every conversation", and
      // saying it the short way keeps the payload — and the answering
      // device's walk — from depending on a list that may have grown since.
      _peers = (result.isEmpty || result.length == all.length) ? null : result;
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final all = _contacts;
    final chosen = _peers;
    return SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
              child: Text(
                l.devicesPullTitle,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            if (all != null && all.isNotEmpty)
              ListTile(
                leading: const Icon(Icons.forum_outlined),
                title: Text(l.navChats),
                subtitle: Text(
                  chosen == null
                      ? l.devicesPullDepthAll
                      : '${chosen.length} / ${all.length}',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: _pickConversations,
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Text(
                l.devicesPullDepth,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            RadioGroup<int?>(
              groupValue: _perConversation,
              onChanged: (v) => setState(() => _perConversation = v),
              child: Column(
                children: [
                  for (final option in <(String, int?)>[
                    (l.devicesPullDepthAll, null),
                    (l.devicesPullDepthLast(200), 200),
                    (l.devicesPullDepthLast(50), 50),
                  ])
                    RadioListTile<int?>(
                      key: ValueKey('devices-pull-depth-${option.$2 ?? "all"}'),
                      value: option.$2,
                      title: Text(option.$1),
                    ),
                ],
              ),
            ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Text(
                l.devicesPullAlso,
                style: Theme.of(context).textTheme.titleSmall,
              ),
            ),
            SwitchListTile(
              value: _calls,
              title: Text(l.devicesPullCalls),
              onChanged: (v) => setState(() => _calls = v),
            ),
            SwitchListTile(
              value: _reads,
              title: Text(l.devicesPullReads),
              onChanged: (v) => setState(() => _reads = v),
            ),
            SwitchListTile(
              value: _files,
              title: Text(l.devicesPullFiles),
              subtitle: Text(l.devicesPullFilesHint),
              isThreeLine: true,
              onChanged: (v) => setState(() => _files = v),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Text(
                l.devicesPullContactsAlways,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton(
                onPressed: () => Navigator.of(context).pop(
                  DeviceHistoryAsk(
                    fromDeviceHex: widget.device.hex,
                    peers: chosen?.toList(),
                    perConversation: _perConversation,
                    callLog: _calls,
                    readMarks: _reads,
                    files: _files,
                  ),
                ),
                child: Text(l.devicesPullConfirm),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
