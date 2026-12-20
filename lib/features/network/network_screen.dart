import '../home/identity_rows.dart';
import '../../domain/node_errors.dart';

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../common/help_label.dart';
import 'background_node_settings.dart';
import 'rendezvous_settings_tile.dart';
import 'mainline_seeds_tile.dart';
import '../bootstrap/startup_failed_app.dart' show RuntimeRefusalDetails;
import '../common/shown_cause.dart';
import '../calls/call_screen_permission.dart';
import '../../core/error_journal.dart';
import '../../data/node/dht_participation.dart';
import '../../data/node/device_delegation_health.dart';
import '../../data/node/bundled_seeds.dart'
    show
        meetingPointsInSpace,
        meetingPolicyInSpace,
        setMeetingPointsInSpace,
        setMeetingPolicyInSpace,
        shouldOfferBundledSeeds;
import '../../data/node/bundled_seeds_prefs.dart'
    show setBundledSeedsAllowedFor, storedBundledSeedsAnswerFor;
import '../../data/node/embedded_node.dart' show EmbeddedNode;
import '../../data/node/node_controller.dart';
import '../../l10n/app_localizations.dart';
import '../../routing/back_affordance.dart';
import '../../data/transport/veil_transport.dart' show LocalIpcLane;
import '../../state/app_controller.dart' show appControllerProvider;
import '../../state/managed_nodes_controller.dart';
import '../../state/device_delegation_health.dart';
import '../settings/device_delegation_renewal.dart';
import '../../state/network_reconnect.dart';
import '../../state/providers.dart';
import '../../state/proxy_routing_controller.dart';

class _LocalIpcFailureCard extends ConsumerStatefulWidget {
  const _LocalIpcFailureCard({required this.failures});
  final Map<LocalIpcLane, int?> failures;
  @override
  ConsumerState<_LocalIpcFailureCard> createState() =>
      _LocalIpcFailureCardState();
}

class _LocalIpcFailureCardState extends ConsumerState<_LocalIpcFailureCard> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    String lane(LocalIpcLane lane) => switch (lane) {
      LocalIpcLane.chat => l.localIpcChat,
      LocalIpcLane.realtime => l.localIpcCalls,
      LocalIpcLane.mailbox => l.localIpcMailbox,
      LocalIpcLane.capability => l.localIpcCloud,
      LocalIpcLane.media => l.localIpcMedia,
      LocalIpcLane.files => l.localIpcFiles,
      LocalIpcLane.sibling => l.localIpcSibling,
    };
    String reason(int? code) => switch (code) {
      1 => l.localIpcEof,
      2 => l.localIpcIo,
      3 => l.localIpcProtocol,
      4 => l.localIpcWriter,
      5 => l.localIpcEof,
      6 || 8 => l.localIpcQueue,
      7 => l.localIpcIdle,
      9 => l.localIpcCapacity,
      _ => l.localIpcEof,
    };
    return Card(
      color: Theme.of(context).colorScheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.failures.values.every((reason) => reason == 9)
                  ? l.localIpcCapacity
                  : l.localIpcFailureTitle,
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (widget.failures.values.any((reason) => reason != 9))
              Text(l.localIpcFailureDetail),
            for (final entry in widget.failures.entries)
              Text('${lane(entry.key)} — ${reason(entry.value)}'),
            if (widget.failures.values.any((reason) => reason != 9))
              TextButton(
                onPressed: _busy ? null : () => _recover(l),
                child: Text(l.localIpcRecover),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _recover(AppL10n l) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.localIpcRecover),
        content: Text(l.localIpcRecoverConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l.actionCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.localIpcRecover),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || _busy) return;
    setState(() => _busy = true);
    var ok = false;
    try {
      ok = await ref.read(appControllerProvider.notifier).rebootHostedNodes();
    } catch (_) {
      // The existing recovery action can fail during a storage/lifecycle step.
      // Keep the warning visible and report failure rather than an uncaught error.
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        if (!ok) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(SnackBar(content: Text(l.localIpcRecoveryFailed)));
        }
      }
    }
  }
}

/// The part of a node failure that is safe to put on screen.
///
/// The node's message is a raw native error and can quote a store path, a
/// bind address or a peer id. Why the network is down is the useful half and
/// worth keeping — a snackbar that says only "offline" helps nobody diagnose a
/// firewall. The identifying half is not: a snackbar is on screen for anyone
/// standing nearby, and it is the kind of thing people photograph and send.
///
/// So: redact, cap short enough for a snackbar, and let the full text reach
/// the error report instead.
String nodeFailureDetail(String? message) {
  if (message == null || message.trim().isEmpty) return '';
  return '\n${ErrorJournal.redact(message, maxLength: 160)}';
}

String? _nodeMessage(AppL10n l, String? message) {
  if (isNodeFileLimitError(message)) {
    return l.networkFileLimit;
  }
  return message;
}

class NetworkScreen extends ConsumerWidget {
  const NetworkScreen({super.key});

  /// Where the "could not verify the device certificate" card sends a person.
  /// Named here so the card and the router cannot drift apart: the card used to
  /// offer no action at all while its own text said to restore.
  static const restoreRoute = '/identity-restore';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    return IdentityOverview(
      title: l.networkTitle,
      section: 'network',
      detail: (title, _) =>
          Consumer(builder: (context, ref, _) => _detail(context, ref, title)),
      overview: (owners, open) => ListView(
        children: [
          for (final owner in owners)
            ownedWidget(
              owner,
              Consumer(
                builder: (context, ref, _) {
                  final count = ref.watch(sessionCountProvider);
                  return ListTile(
                    leading: const Icon(Icons.hub_outlined),
                    title: Text(owner.label!),
                    subtitle: Text(
                      count.when(
                        data: l.networkPeers,
                        loading: () => l.networkStatusConnecting,
                        error: (_, _) => l.networkStatusError,
                      ),
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => open(owner, null),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _detail(BuildContext context, WidgetRef ref, Widget title) {
    final l = AppL10n.of(context);
    final status = ref.watch(nodeStatusProvider);
    // Non-blocking notice when the node can't come up / reach the network — so
    // the user is told the truth instead of seeing a fabricated "connected".
    ref.listen(nodeStatusProvider, (prev, next) {
      final s = next.asData?.value;
      if (s == null) return;
      final justFailed =
          s.phase == NodePhase.error || s.phase == NodePhase.offline;
      final prevPhase = prev?.asData?.value.phase;
      final changed = prevPhase != s.phase;
      if (justFailed && changed && context.mounted) {
        final headline = s.identityMaterialUnavailable
            ? l.deviceDelegationUnavailableHeadline
            : s.phase == NodePhase.error
            ? l.networkStatusError
            : l.networkStatusOffline;
        // The node's message is a raw native error: it can quote a store
        // path, a bind address or a peer id. Telling the user WHY the network
        // is down is the useful part and worth keeping — the identifying part
        // is not, and a snackbar is on screen for anyone standing nearby. So
        // redact for display and keep the original for the error report.
        final raw = s.message;
        if (raw != null && raw.isNotEmpty) {
          errorJournal.record(
            kind: 'node',
            error: raw,
            atMs: DateTime.now().millisecondsSinceEpoch,
          );
        }
        final detail = s.identityMaterialUnavailable
            ? '\n${l.identityMaterialUnavailableDetail}'
            : nodeFailureDetail(_nodeMessage(l, raw));
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 6),
              content: Text('$headline$detail'),
            ),
          );
      }
    });
    final peers = ref.watch(sessionCountProvider).asData?.value;
    final ipcFailures =
        ref.watch(localIpcFailuresProvider).asData?.value ??
        const <LocalIpcLane, int?>{};
    final delegation = ref.watch(deviceDelegationHealthProvider).state;
    final timeUnavailable = delegation == DeviceDelegationState.timeUnavailable;
    final showDelegationWarning =
        delegation == DeviceDelegationState.expired ||
        delegation == DeviceDelegationState.notYetValid ||
        timeUnavailable ||
        delegation == DeviceDelegationState.unavailable;
    final canRenewDelegation =
        delegation == DeviceDelegationState.expired ||
        (delegation == DeviceDelegationState.notYetValid &&
            ref.watch(delegationPublicationTimeProvider) != null);
    final VoidCallback? renewDelegation = canRenewDelegation
        ? () => offerDeviceDelegationRenewal(
            context,
            ref,
            expired: delegation == DeviceDelegationState.expired,
          )
        : null;
    final materialUnavailable =
        status.asData?.value.identityMaterialUnavailable == true;
    return Scaffold(
      appBar: AppBar(leading: const RootedBackButton(), title: title),
      body: ListView(
        children: [
          if (ipcFailures.isNotEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: _LocalIpcFailureCard(failures: ipcFailures),
            ),
          if (showDelegationWarning)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Card(
                color: Theme.of(context).colorScheme.errorContainer,
                child: ListTile(
                  leading: const Icon(Icons.warning_amber_rounded),
                  title: Text(
                    delegation == DeviceDelegationState.expired
                        ? l.deviceDelegationExpiredHeadline
                        : delegation == DeviceDelegationState.notYetValid
                        ? l.deviceDelegationNotYetValidHeadline
                        : timeUnavailable
                        ? l.deviceDelegationTimeUnavailableHeadline
                        : l.deviceDelegationUnavailableHeadline,
                  ),
                  subtitle: Text(
                    delegation == DeviceDelegationState.expired
                        ? l.deviceDelegationExpiredDetail
                        : delegation == DeviceDelegationState.notYetValid
                        ? l.deviceDelegationNotYetValidDetail
                        : timeUnavailable
                        ? l.deviceDelegationTimeUnavailableDetail
                        : materialUnavailable
                        ? l.identityMaterialUnavailableDetail
                        : l.deviceDelegationUnavailableDetail,
                  ),
                  trailing: renewDelegation != null
                      ? TextButton(
                          onPressed: renewDelegation,
                          child: Text(l.devicesRenewNow),
                        )
                      : materialUnavailable
                      // The card used to end here with no action at all, while
                      // its own text told the person to restore from the
                      // certificate. Nothing accepted a certificate for an
                      // identity already in this container, so the instruction
                      // could not be carried out. This opens that way back.
                      ? TextButton(
                          key: const Key('network-restore-certificate'),
                          onPressed: () => context.push(restoreRoute),
                          child: Text(l.identityRestoreAction),
                        )
                      : delegation == DeviceDelegationState.notYetValid
                      ? null
                      : const Icon(Icons.chevron_right),
                  onTap:
                      renewDelegation ??
                      (materialUnavailable
                          ? () => context.push(restoreRoute)
                          : delegation == DeviceDelegationState.notYetValid
                          ? null
                          : () => context.push('/settings/devices')),
                ),
              ),
            ),
          if (!showDelegationWarning || (peers ?? 0) > 0)
            status.when(
              loading: () => const _StatusCard(phase: NodePhase.starting),
              error: (e, _) => _StatusCard(
                phase: NodePhase.error,
                message: shownCause(e, kind: 'node'),
              ),
              data: (s) => _StatusCard(
                phase: s.phase,
                peers: peers,
                message: _nodeMessage(l, s.message),
              ),
            ),
          if (status.asData?.value.phase == NodePhase.error &&
              ref.watch(nodeRuntimeFailureProvider) != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: RuntimeRefusalDetails(
                ref.watch(nodeRuntimeFailureProvider)!,
              ),
            ),
          // An identity that declined the shared entry nodes and has added none
          // of its own cannot reach anything, and the status card above says
          // only "offline" — which reads as a fault. Name the actual reason and
          // the way out, on the screen someone lands on when nothing works.
          const _NoWayToTheNetworkCard(),
          const Divider(),
          // How this identity reaches the network at all — first, because every
          // control below it is about a network this one decides whether there
          // is any way into. It is also the control the onboarding step promises
          // is here.
          const SharedSeedsSwitch(),
          if (defaultTargetPlatform == TargetPlatform.android)
            const _MobileDiscoveryEconomySwitch(),
          const Divider(),
          // Secondary controls: proxy routing (oproxy SOCKS5 client + exit) is
          // live below; node management (ogate, SSH provisioning) is still a
          // later milestone behind the Extensions stub.
          Consumer(
            builder: (context, ref, _) {
              final routing = ref.watch(proxyRoutingProvider);
              return ListTile(
                leading: Icon(
                  Icons.vpn_lock_outlined,
                  color: routing.isActive
                      ? Theme.of(context).colorScheme.primary
                      : null,
                ),
                title: Text(l.networkRouteTitle),
                subtitle: Text(
                  routing.isActive
                      ? l.networkRouteSubActive
                      : l.networkRouteSubIdle,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/route'),
              );
            },
          ),
          // Background operation — Android only (a foreground service keeps the
          // node, proxy and delivery alive when backgrounded). Opt-in: it shows
          // a persistent notification, so it's off by default for deniability.
          if (defaultTargetPlatform == TargetPlatform.android)
            const CallScreenPermission(),
          if (defaultTargetPlatform == TargetPlatform.android)
            BackgroundNodeSettings(
              icon: Icons.battery_charging_full_outlined,
              title: HelpLabel(
                title: l.networkBackgroundTitle,
                help: l.networkBackgroundHint,
              ),
              showPermissionDetails: true,
            ),
          Consumer(
            builder: (context, ref, _) {
              final registry = ref.watch(managedNodesProvider);
              final count = knownManagedNodeCount(registry);
              return ListTile(
                leading: const Icon(Icons.dns_outlined),
                title: Text(l.networkNodesTitle),
                subtitle: Text(
                  count == null
                      ? registry.isLoading
                            ? l.networkNodesSub
                            : l.errorLoadFailed
                      : count > 0
                      ? l.networkNodesSubCount(count)
                      : l.networkNodesSub,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => context.push('/nodes'),
              );
            },
          ),
          _advanced(l),
          // Lua extensions are not implemented. The row was a chevron that led
          // to a "coming later" snackbar, which reads as a feature that exists
          // and is merely switched off. The strings stay in the ARB files so
          // restoring the entry is one widget, not a translation round.
        ],
      ),
    );
  }

  /// The technical tail: this network's name/key and whether the device serves
  /// the DHT. Both are decided once and then left alone, and neither carries a
  /// warning of its own — the credential, refusal and "no way in" cards above
  /// stay outside, so collapsing hides clutter without hiding state. The
  /// subtitle names what is inside using the rows' own strings, so it is
  /// translated wherever they are.
  Widget _advanced(AppL10n l) => ExpansionTile(
    // Inside a ListView: a page-storage key keeps the open state when the row
    // scrolls out of view and is built again.
    key: const PageStorageKey<String>('network-advanced'),
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    leading: const Icon(Icons.tune),
    title: Text(l.settingsAdvanced),
    subtitle: Text('${l.rendezvousTitle} · ${l.dhtServeTitle}'),
    children: const [RendezvousSettingsTile(), ServeDhtSwitch()],
  );
}

class _MobileDiscoveryEconomySwitch extends ConsumerStatefulWidget {
  const _MobileDiscoveryEconomySwitch();

  @override
  ConsumerState<_MobileDiscoveryEconomySwitch> createState() =>
      _MobileDiscoveryEconomySwitchState();
}

class _MobileDiscoveryEconomySwitchState
    extends ConsumerState<_MobileDiscoveryEconomySwitch> {
  bool _saving = false;

  Future<void> _save(bool value) async {
    if (_saving) return;
    final container = ProviderScope.containerOf(context, listen: false);
    setState(() => _saving = true);
    try {
      final preferences = await ref.read(prefsProvider.future);
      if (!await preferences.setBool(mobileDiscoveryEconomyKey, value)) {
        throw StateError('Could not save discovery economy');
      }
      container.invalidate(mobileDiscoveryEconomyProvider);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppL10n.of(context).dhtServeSaveFailed)),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final choice = ref.watch(mobileDiscoveryEconomyProvider);
    final value = choice.value;
    if (value == null) return const SizedBox.shrink();
    return SwitchListTile(
      secondary: const Icon(Icons.data_saver_on_outlined),
      title: Text(l.networkMeteredEconomyTitle),
      subtitle: Text(l.networkMeteredEconomyDescription),
      value: value,
      onChanged: _saving || choice.isLoading ? null : _save,
    );
  }
}

/// The shared-seed question, after onboarding — the control the onboarding step
/// promises is here ("You can change this later in Network settings").
///
/// That sentence shipped with nothing behind it. `setBundledSeedsAllowed` had
/// exactly two call sites: the onboarding step, which asks once, and the
/// startup re-offer, which can only ever write `true`. So an identity that
/// ACCEPTED could never decline, and one that declined and then ticked "don't
/// show this again" had no route back at all — the app promised a control it
/// did not have.
///
/// ## Why both halves are written here
///
/// Exactly the reasoning onboarding is built on, and it is not optional:
///
///   * the PREFERENCE is what `RealVeilStack.startDeniable` resolves when it
///     composes the node config, and therefore what decides
///     `builtin_seed_policy` (see [EmbeddedNode.withBuiltinSeedPolicy]);
///   * [bundledSeedsChoiceProvider] is what [deniableBootProvider] rebuilds its
///     bootstrap peer list from, so it decides whether the bundled descriptors
///     from `assets/prod/seeds.json` are handed to the node at all.
///
/// Writing only the preference would leave the boot config still holding those
/// addresses; setting only the provider would leave the node splicing in its
/// own compile-time seeds. Either alone is the theatre the choice exists to
/// prevent.
///
/// ## What happens to a node that is already running
///
/// Nothing, until it next starts — which is what the note under the switch
/// says, in the same words the proxy-routing screen uses for the same reason.
/// Both halves are consumed while a node config is being COMPOSED: the policy
/// line at `startDeniable`, the peer list when the messaging stack is built
/// around a fresh node. A running node keeps the posture it booted with, and
/// flipping this switch neither tears down a connection it already has nor
/// dials anything new. The switch deliberately does not restart the node on its
/// own: that drops every live session, and doing it silently under a settings
/// toggle is worse than saying when the change lands.
///
/// ## Whose answer this is
///
/// The ACTIVE identity's, written into its own space
/// ([setBundledSeedsAllowedFor]).
///
/// It used to say "profile-scoped… so a decoy neither inherits nor discloses
/// the real identity's network posture", and that was false. The preference
/// store is one file per app PROFILE — a directory choice, not an identity —
/// and a duress master is another space in the SAME container, opened by the
/// same process out of that same directory. So it read the same value, and with
/// several identities online at once every node resolved the one answer: two
/// identities could not disagree, and the last write won for all of them.
/// Whether this device does DHT work for OTHER people.
///
/// ## Why it exists
///
/// Measured on an idle client: 13.6 KB/s received, of which about 85% was work
/// for strangers — storing their records, answering their lookups, being a hop
/// of their walks — while the node's own application traffic was three bytes
/// per second. On a phone that was 5 GB a day.
///
/// ## Why it works, when the budget did not
///
/// A byte budget shipped before this refuses roughly half that work and was
/// measured to change the traffic by NOTHING: the bytes cross the network and
/// are counted before any local decision happens. Receive-side metering cannot
/// reduce receive-side traffic. This switch instead ADVERTISES the refusal at
/// handshake time, so upgraded peers stop choosing this device as a candidate.
///
/// ## What it does not touch
///
/// Reachability. The node still publishes its own records, still resolves
/// others, still receives mail. The contact even stays in peers' routing
/// tables — that is what lets them serve this node's own transport
/// announcement. What stops is the unpaid work.
///
/// ## Why both answers are labelled with a cost
///
/// The cost of turning it off falls on the network, not on the person turning
/// it off: every xVeil client runs as `leaf` and only the seeds are `core`, so
/// a fleet that all declined would put the replica set on three machines. A
/// switch that named only the traffic saved would make that invisible.
class ServeDhtSwitch extends ConsumerStatefulWidget {
  const ServeDhtSwitch({super.key});

  @override
  ConsumerState<ServeDhtSwitch> createState() => _ServeDhtSwitchState();
}

class _ServeDhtSwitchState extends ConsumerState<ServeDhtSwitch> {
  bool _busy = false;
  bool? _on;

  /// Which read is still entitled to publish its answer.
  ///
  /// The answer is PER IDENTITY, and switching identity re-points
  /// `storageProvider` at another space without stopping any node — the
  /// provider says so, and `identityOriginProvider` beside it already follows
  /// that. This widget read the store once, in `initState`, and never again:
  /// after a switch it went on showing the previous identity's choice while
  /// `_set` wrote to the new identity's space. Two identities, one of them
  /// silently reconfigured, and the switch showing the other one's answer.
  ///
  /// The counter covers the other half of the same race: a read that started
  /// against A and completed after the switch to B would publish A's answer
  /// for B.
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_syncFromStore());
  }

  Future<void> _syncFromStore() async {
    final generation = ++_generation;
    final stored = await dhtParticipationEffective(ref.read(storageProvider));
    if (!mounted || generation != _generation) return;
    setState(() => _on = stored);
  }

  Future<void> _set(bool participate) async {
    if (_busy) return;
    final generation = _generation;
    setState(() => _busy = true);
    try {
      // Persist FIRST and treat a refused write as "nothing happened" — the
      // node config is composed from the STORE at the next boot, so moving the
      // switch over a failed write would show an answer no node will read.
      final saved = await setDhtParticipation(
        ref.read(storageProvider),
        participate,
      );
      if (!mounted) return;
      // The identity changed under the write. Whatever was stored belongs to
      // whichever space was current when it landed; this switch is now showing
      // a different one, and its answer is the pending read's to publish.
      if (generation != _generation) return;
      if (!saved) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(content: Text(AppL10n.of(context).dhtServeSaveFailed)),
          );
        return;
      }
      setState(() => _on = participate);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Follow identity switches, the way `identityOriginProvider` does. Blank
    // while the new space is asked rather than leaving the old answer on
    // screen: showing one identity's choice under another's name is the defect
    // this closes, and a stale value for a frame is the same defect, briefly.
    ref.listen(storageProvider, (previous, next) {
      if (identical(previous, next)) return;
      setState(() => _on = null);
      unawaited(_syncFromStore());
    });
    final l = AppL10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    final on = _on;
    // Nothing until the store answers: rendering the platform default first
    // and correcting it a frame later shows some people their switch moving on
    // its own.
    if (on == null) return const SizedBox.shrink();
    return Column(
      children: [
        SwitchListTile(
          key: const ValueKey('serve-dht-switch'),
          secondary: const Icon(Icons.hub_outlined),
          title: Text(l.dhtServeTitle),
          subtitle: Text(on ? l.dhtServeOnSub : l.dhtServeOffSub),
          isThreeLine: true,
          value: on,
          onChanged: _busy ? null : _set,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Row(
            children: [
              Icon(Icons.refresh, size: 18, color: scheme.outline),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  // Same fact, same sentence as the switch above: a running
                  // node keeps the config it booted with.
                  l.routeAppliesNextStart,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: scheme.outline),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class SharedSeedsSwitch extends ConsumerStatefulWidget {
  const SharedSeedsSwitch({super.key});

  @override
  ConsumerState<SharedSeedsSwitch> createState() => _SharedSeedsSwitchState();
}

class _SharedSeedsSwitchState extends ConsumerState<SharedSeedsSwitch> {
  bool _busy = false;

  /// Which identity the fields below belong to.
  ///
  /// The same counter [_ServeDhtSwitchState] next door already uses, and for
  /// the same reason: a read or a write that started against A and completed
  /// after the switch to B would publish A's answer for B. Here it is worse
  /// than one stale field — `_setPoints` builds a FULL meeting-point set out
  /// of the stale `_points` and writes it to whatever store is current, so
  /// with A on `{local_network}` and B on `{dht_bit_torrent}` one Nostr
  /// toggle stored B as `{local_network, nostr}`: DHT off and LAN on, neither
  /// of them asked for.
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_syncFromStore());
  }

  /// Re-read the ACTIVE identity's own answer, from its own space.
  ///
  /// The stated reason for this re-read used to be fiction: "switching identity
  /// swaps the preference file underneath it". Nothing swaps that file —
  /// `switchIdentity` does not, and a PROFILE switch is restart-gated — so the
  /// re-read corrected nothing, because there was only ever one value to read.
  ///
  /// The real reason is the one that now holds. [bundledSeedsChoiceProvider] is
  /// live UI state; the answer lives in the identity's space, and the control
  /// must show the space it is about to write. The boot paths re-point the
  /// provider on activation, so this is the belt to that braces — it also covers
  /// an answer changed by something other than this switch.
  ///
  /// [storedBundledSeedsAnswerFor] rather than `bundledSeedsAllowedFor` because
  /// a store that will not answer must move nothing: the latter reports `true`
  /// on a failed read, which is the right default when a node config has to be
  /// composed regardless, and exactly the wrong one here — it would put an
  /// identity that refused the shared seeds back on them without anyone asking.
  /// This identity's meeting points, or `null` for veil's default — all of
  /// them. `null` is not the same as "every box ticked": it means the identity
  /// has not answered, so a version that adds a point gives it to them.
  List<String>? _points;

  /// This identity's meeting policy, or `null` for veil's default.
  String? _policy;

  /// Which boxes to draw ticked. An unanswered identity is on everything.
  Set<String> get _ticked => (_points ?? EmbeddedNode.meetingPoints).toSet();

  /// The name veil uses, in the language the person reads.
  ///
  /// A `switch` rather than a map so a meeting point added to
  /// [EmbeddedNode.meetingPoints] without a string here shows its raw name
  /// rather than a blank row.
  String _meetingPointTitle(AppL10n l, String point) => switch (point) {
    'dht_bit_torrent' => l.meetingPointDhtBitTorrent,
    'local_network' => l.meetingPointLocalNetwork,
    'nostr' => l.meetingPointNostr,
    _ => point,
  };

  String _meetingPointSub(AppL10n l, String point) => switch (point) {
    'dht_bit_torrent' => l.meetingPointDhtBitTorrentSub,
    'local_network' => l.meetingPointLocalNetworkSub,
    'nostr' => l.meetingPointNostrSub,
    _ => '',
  };

  Future<void> _setPoints(String point, bool on) async {
    if (_busy) return;
    final generation = _generation;
    final next = _ticked.toSet();
    if (on) {
      next.add(point);
    } else {
      next.remove(point);
    }
    // Written in the order veil declares them, so two devices with the same
    // boxes ticked produce the same config line.
    final ordered = EmbeddedNode.meetingPoints
        .where(next.contains)
        .toList(growable: false);
    setState(() => _busy = true);
    try {
      // Persist FIRST: the node config is composed from the store at the next
      // boot, so a box that moved over a failed write would show an answer no
      // node will read.
      final saved = await setMeetingPointsInSpace(
        ref.read(storageProvider),
        ordered,
      );
      if (!mounted) return;
      // The identity changed under the write. What landed belongs to
      // whichever space was current when it did; this switch now shows a
      // different one, and the pending re-read owns what it displays.
      if (generation != _generation) return;
      if (!saved) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: Text(AppL10n.of(context).meetingPointsSaveFailed),
            ),
          );
        return;
      }
      setState(() => _points = ordered);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setPolicy(bool always) async {
    if (_busy) return;
    final generation = _generation;
    final next = always ? 'always' : 'fallback';
    setState(() => _busy = true);
    try {
      final saved = await setMeetingPolicyInSpace(
        ref.read(storageProvider),
        next,
      );
      if (!mounted) return;
      if (generation != _generation) return;
      if (!saved) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(
              content: Text(AppL10n.of(context).meetingPointsSaveFailed),
            ),
          );
        return;
      }
      setState(() => _policy = next);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _syncFromStore() async {
    final generation = ++_generation;
    final storage = ref.read(storageProvider);
    final points = await meetingPointsInSpace(storage);
    final policy = await meetingPolicyInSpace(storage);
    if (!mounted || generation != _generation) return;
    setState(() {
      _points = points;
      _policy = policy;
    });
    final stored = await storedBundledSeedsAnswerFor(storage);
    if (!mounted || generation != _generation || stored == null) return;
    // The global choice provider too: three awaits in, this used to check
    // only `mounted` and could overwrite it under an identity that never
    // answered the question.
    if (ref.read(bundledSeedsChoiceProvider) != stored) {
      ref.read(bundledSeedsChoiceProvider.notifier).state = stored;
    }
  }

  Future<void> _set(bool allowed) async {
    if (_busy) return;
    final generation = _generation;
    setState(() => _busy = true);
    try {
      // Persist FIRST, and treat a refused write as "nothing happened". The
      // onboarding step can afford the opposite — there the node has not booted
      // yet and the session that follows really does run on the answer just
      // given — but here the node config is composed from the STORE at the next
      // boot. Moving the switch over a failed write would show an answer no
      // node will ever read, which is the exact shape of promise this control
      // exists to stop making.
      //
      // Into the ACTIVE identity's space — the one whose node is composed from
      // it. Writing the profile preference instead is what made this switch
      // answer for every identity in the container at once.
      final saved = await setBundledSeedsAllowedFor(
        ref.read(storageProvider),
        allowed,
      );
      if (!mounted) return;
      if (generation != _generation) return;
      if (!saved) {
        ScaffoldMessenger.of(context)
          ..clearSnackBars()
          ..showSnackBar(
            SnackBar(content: Text(AppL10n.of(context).seedsSwitchSaveFailed)),
          );
        return;
      }
      ref.read(bundledSeedsChoiceProvider.notifier).state = allowed;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Follow identity switches, exactly as the DHT switch above does. Blank
    // the local fields rather than leaving one identity's meeting points on
    // screen under another's name — and, more to the point, rather than
    // letting the next toggle build its full set out of them.
    ref.listen(storageProvider, (previous, next) {
      if (identical(previous, next)) return;
      setState(() {
        _points = null;
        _policy = null;
      });
      unawaited(_syncFromStore());
    });
    final l = AppL10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    final on = ref.watch(bundledSeedsChoiceProvider);
    return Column(
      children: [
        SwitchListTile(
          secondary: const Icon(Icons.public),
          title: HelpLabel(
            title: l.seedsSwitchTitle,
            help: on ? l.seedsSwitchOnSub : l.seedsSwitchOffSub,
          ),
          // Both answers stated with what they cost, as on the onboarding step:
          // a switch labelled only "shared entry nodes" would make the private
          // answer look free and the shared one look like nothing at all.
          subtitle: Text(on ? l.seedsSwitchOnBrief : l.seedsSwitchOffBrief),
          value: on,
          onChanged: _busy ? null : _set,
        ),
        // Where, and when. Only while looking is allowed at all: a list of
        // places under an "off" switch is a control that does nothing.
        if (on) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                l.meetingPointsTitle,
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ),
          ),
          for (final point in EmbeddedNode.meetingPoints)
            CheckboxListTile(
              dense: true,
              title: Text(_meetingPointTitle(l, point)),
              // Each says what it costs, as the switch above does. A tick box
              // labelled only with a name makes every option look free.
              subtitle: Text(_meetingPointSub(l, point)),
              isThreeLine: true,
              value: _ticked.contains(point),
              onChanged: _busy ? null : (v) => _setPoints(point, v ?? false),
            ),
          if (_ticked.contains('dht_bit_torrent')) const MainlineSeedsTile(),
          if (_ticked.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Row(
                children: [
                  Icon(Icons.warning_amber, size: 18, color: scheme.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l.meetingPointsNoneChosen,
                      style: Theme.of(
                        context,
                      ).textTheme.bodySmall?.copyWith(color: scheme.error),
                    ),
                  ),
                ],
              ),
            ),
          SwitchListTile(
            dense: true,
            title: Text(l.meetingPointsAlwaysTitle),
            subtitle: Text(l.meetingPointsAlwaysSub),
            isThreeLine: true,
            value: _policy == 'always',
            onChanged: _busy ? null : _setPolicy,
          ),
        ],
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Row(
            children: [
              Icon(Icons.refresh, size: 18, color: scheme.outline),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  // The same sentence the routing screen shows for the same
                  // fact: a running node keeps the config it booted with.
                  l.routeAppliesNextStart,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: scheme.outline),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Why this identity is offline, when the reason is that it was told to be.
///
/// Shown on exactly the state [shouldOfferBundledSeeds] describes — declined
/// and nothing to connect through — minus the suppression, which silences the
/// startup PROMPT and is not a request to be lied to on the network screen. The
/// difference between a choice and a trap is whether the app says what to do
/// next; a person who ticked "don't show this again" still deserves the answer
/// when they come looking for it.
class _NoWayToTheNetworkCard extends ConsumerWidget {
  const _NoWayToTheNetworkCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(bundledSeedsChoiceProvider)) return const SizedBox.shrink();
    // Here — unlike the startup prompt — the LIVE peer count is worth watching
    // too: this screen is looked at over time, not sampled once at boot, so a
    // node that has since connected to something should stop being told it
    // cannot reach anything.
    final livePeers = ref.watch(peersProvider).asData?.value.length ?? 0;
    if (!shouldOfferBundledSeeds(
      useBundledSeeds: false,
      // The card answers "why is nothing working", which a silenced prompt does
      // not stop being a fair question — so suppression is not consulted.
      reofferSuppressed: false,
      ownNodeCount: knownManagedNodeCount(ref.watch(managedNodesProvider)),
      configuredPeerCount: ref
          .watch(deniableBootProvider)
          ?.bootstrapPeers
          .length,
      connectedPeerCount: livePeers,
    )) {
      return const SizedBox.shrink();
    }
    final l = AppL10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Card(
      color: scheme.errorContainer,
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.link_off, color: scheme.onErrorContainer),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    l.seedsNoNodeTitle,
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: scheme.onErrorContainer,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              l.seedsNoNodeBody,
              style: TextStyle(color: scheme.onErrorContainer),
            ),
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: FilledButton.icon(
                icon: const Icon(Icons.add),
                label: Text(l.seedsNoNodeAction),
                onPressed: () => context.push('/nodes'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _StatusCard extends ConsumerWidget {
  const _StatusCard({required this.phase, this.peers, this.message});
  final NodePhase phase;
  final int? peers;
  final String? message;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    final peers = this.peers;
    final (label, color, icon) = switch (phase) {
      NodePhase.connected when peers == 0 => (
        l.reachOffline,
        scheme.outline,
        Icons.wifi_tethering_off,
      ),
      NodePhase.connected when peers != null => (
        l.networkStatusConnected,
        Colors.green,
        Icons.check_circle,
      ),
      NodePhase.starting || NodePhase.connected => (
        l.networkStatusConnecting,
        scheme.tertiary,
        Icons.sync,
      ),
      NodePhase.offline => (
        l.networkStatusOffline,
        scheme.outline,
        Icons.cloud_off,
      ),
      NodePhase.error => (
        l.networkStatusError,
        scheme.error,
        Icons.error_outline,
      ),
      NodePhase.stopped => (
        l.networkStatusOffline,
        scheme.outline,
        Icons.power_settings_new,
      ),
    };
    final sub = phase == NodePhase.connected && peers != null
        ? l.networkPeers(peers)
        : ((message != null && message!.isNotEmpty) ? message! : '—');
    // The peer list is also where a running node adds its first peer.
    final tappable = phase == NodePhase.connected;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: tappable ? () => context.push('/peers') : null,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              children: [
                Icon(icon, color: color, size: 36),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      const SizedBox(height: 4),
                      Text(sub, style: Theme.of(context).textTheme.bodyMedium),
                    ],
                  ),
                ),
                if (tappable) const Icon(Icons.chevron_right),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
