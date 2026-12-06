import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/node/bundled_seeds.dart';
import '../../data/node/bundled_seeds_prefs.dart';
import '../../l10n/app_localizations.dart';
import '../../state/app_controller.dart';
import '../../state/managed_nodes_controller.dart';
import '../../state/providers.dart';

/// The shared-seed question, asked while the identity is being created.
///
/// Both answers are stated with what they COST, because that is the only thing
/// that makes this a choice rather than a dark pattern. Keeping the shared
/// entry nodes is how the app finds the network with nothing to configure, and
/// those nodes learn that a node of yours exists and the address it dials from.
/// Declining means the app does nothing at all until a node is added by hand —
/// said here, on the step, and not discovered later from a messenger that
/// silently never connects.
///
/// The recommended answer is the one that works, and it is preselected. An
/// onboarding step whose safe-looking default breaks the app would be a trap of
/// a different kind.
///
/// ## Why the whole step scrolls, and why picking "decline" scrolls it
///
/// Three separate things went wrong at 407x904 — a perfectly ordinary phone —
/// and the one that mattered was the last: choosing the private answer pushed
/// the red consequence below the Continue button, cut mid-glyph, with nothing
/// on screen saying there was more. It was reachable by scrolling, which is
/// exactly the problem: the sentence this file itself calls "the consequence,
/// once more, where the eye already is" was the one part of the step a person
/// could act without ever seeing.
///
///   * the heading and the intro were PINNED above an [Expanded] scroll view,
///     spending roughly a third of the screen on text nobody needs a second
///     time while the part that changes fought over what was left. They scroll
///     with everything else now, and only the button stays put;
///   * nothing said the region scrolled. A [Scrollbar] with a visible thumb
///     does, permanently — the standard affordance, and the one a person
///     already knows how to read;
///   * and the consequence is brought INTO view when it appears
///     ([Scrollable.ensureVisible]), rather than being laid out below the fold
///     and left there. That is what makes the guarantee independent of screen
///     size, font scale and translated string length — none of which a fixed
///     layout can be tuned against, and all of which decide whether a warning
///     about an app that will not work is read or missed.
class BundledSeedsChoiceStep extends StatefulWidget {
  const BundledSeedsChoiceStep({
    super.key,
    required this.useBundledSeeds,
    required this.onChanged,
    required this.onNext,
    this.additionalChoice,
  });

  /// An optional local-device choice during identity creation/restoration.
  final Widget? additionalChoice;
  final bool useBundledSeeds;
  final ValueChanged<bool> onChanged;
  final VoidCallback onNext;

  @override
  State<BundledSeedsChoiceStep> createState() => _BundledSeedsChoiceStepState();
}

class _BundledSeedsChoiceStepState extends State<BundledSeedsChoiceStep> {
  /// Owned explicitly: [Scrollbar] needs an attached controller before it will
  /// keep its thumb on screen, and without the thumb the region looks like the
  /// end of the page.
  final _scroll = ScrollController();

  /// The consequence's own context, so it can be scrolled to by identity rather
  /// than by a measured offset that every translation would falsify.
  final _consequenceKey = GlobalKey();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant BundledSeedsChoiceStep oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Only on the transition INTO the declined answer. Running it on every
    // rebuild would yank the view back down while someone was reading the other
    // option, and running it when the seeds are kept has nothing to reveal.
    if (!widget.useBundledSeeds && oldWidget.useBundledSeeds) {
      _revealConsequence();
    }
  }

  /// Put the red consequence on screen, after the frame that creates it.
  ///
  /// Post-frame because the widget does not exist yet at the moment the answer
  /// changes — it is built by the rebuild this callback is scheduled from.
  void _revealConsequence() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _consequenceKey.currentContext;
      if (ctx == null || !_scroll.hasClients) return;
      // `alignment: 1.0` puts the BOTTOM of the warning at the bottom of the
      // viewport: the defect was a last line cut in half, so the last line is
      // the edge that has to be inside.
      Scrollable.ensureVisible(
        ctx,
        alignment: 1.0,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Scrollbar(
            controller: _scroll,
            thumbVisibility: true,
            child: SingleChildScrollView(
              controller: _scroll,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l.seedsChoiceTitle,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    l.seedsChoiceBody,
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                  if (widget.additionalChoice != null) ...[
                    const SizedBox(height: 16),
                    widget.additionalChoice!,
                  ],
                  const SizedBox(height: 20),
                  _SeedsOption(
                    selected: widget.useBundledSeeds,
                    icon: Icons.public,
                    title: l.seedsUseTitle,
                    body: l.seedsUseBody,
                    onTap: () => widget.onChanged(true),
                  ),
                  const SizedBox(height: 12),
                  _SeedsOption(
                    selected: !widget.useBundledSeeds,
                    icon: Icons.dns_outlined,
                    title: l.seedsDeclineTitle,
                    body: l.seedsDeclineBody,
                    onTap: () => widget.onChanged(false),
                  ),
                  if (!widget.useBundledSeeds) ...[
                    const SizedBox(height: 12),
                    // The consequence, once more, where the eye already is. A
                    // person who picks this and adds nothing has an app that
                    // cannot work; the difference between a choice and a trap is
                    // whether that was said before they met it.
                    Row(
                      key: _consequenceKey,
                      children: [
                        Icon(
                          Icons.warning_amber_rounded,
                          color: scheme.error,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            l.seedsNoNodeBody,
                            style: TextStyle(color: scheme.error),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    l.seedsChoiceChangeLater,
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton(onPressed: widget.onNext, child: Text(l.actionContinue)),
      ],
    );
  }
}

class _SeedsOption extends StatelessWidget {
  const _SeedsOption({
    required this.selected,
    required this.icon,
    required this.title,
    required this.body,
    required this.onTap,
  });

  final bool selected;
  final IconData icon;
  final String title;
  final String body;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return InkWell(
      borderRadius: BorderRadius.circular(16),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? scheme.primary : scheme.outlineVariant,
            width: selected ? 2 : 1,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: selected ? scheme.primary : null),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Theme.of(context).textTheme.titleMedium),
                  const SizedBox(height: 4),
                  Text(body, style: Theme.of(context).textTheme.bodyMedium),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Put the shared-seed question in front of someone again, once a session, when
/// they declined it and never added a node.
///
/// Only reached through [shouldOfferBundledSeeds], which is where the three
/// states are decided. This is the surface for the one state that speaks.
class BundledSeedsReofferDialog extends ConsumerStatefulWidget {
  const BundledSeedsReofferDialog({super.key, this.lease});

  final IdentityLease? lease;

  @override
  ConsumerState<BundledSeedsReofferDialog> createState() =>
      _BundledSeedsReofferDialogState();
}

class _BundledSeedsReofferDialogState
    extends ConsumerState<BundledSeedsReofferDialog> {
  bool _dontAsk = false;
  bool _busy = false;
  bool _dismissScheduled = false;

  late final _app = ref.read(appControllerProvider.notifier);
  late final _lease = widget.lease ?? _app.leaseIdentity();
  late final _storage = ref.read(storageProvider);

  bool get _current =>
      mounted &&
      _app.holdsIdentity(_lease) &&
      identical(ref.read(storageProvider), _storage);

  bool get _hasLivePeer =>
      (ref.read(sessionCountProvider).asData?.value ?? 0) > 0;

  void _dismissIfObsolete() {
    if (_busy || _dismissScheduled) return;
    _dismissScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _dismissScheduled = false;
      if (!mounted || _busy || (_current && !_hasLivePeer)) return;
      final route = ModalRoute.of(context);
      if (route != null && route.isActive) {
        // Retire this exact dialog, not a newer route. This is not a change
        // of the user's discovery preference or remembered suppression.
        Navigator.of(context).removeRoute(route, false);
      }
    });
  }

  /// Leave the refusal in place, honouring the checkbox.
  ///
  /// The suppression is written even though the answer is unchanged — that is
  /// the whole of what the box promises, and writing it only on the other
  /// branch is exactly how a "don't show this again" comes back next launch.
  Future<void> _keep() async {
    if (_busy) return;
    if (!_current || _hasLivePeer) {
      _dismissIfObsolete();
      return;
    }
    setState(() => _busy = true);
    if (_dontAsk) await setBundledSeedsReofferSuppressed(true);
    if (mounted) _finish(false);
  }

  /// Accept the shared seeds after all — and REBOOT the node onto them.
  ///
  /// ## Why the reboot is the whole of the fix
  ///
  /// This shipped writing the setting and the provider and nothing else, under
  /// a comment claiming the seeds would reach "the next node boot without
  /// waiting for a restart". Nothing booted a node. Confirmed on Android and
  /// iOS: the button closed the dialog and the running node stayed exactly as
  /// it was — `relays=0`, no mailbox, every send logging `stash SKIP … NO
  /// mailbox` — for as long as anyone watched. Force-stopping the app and
  /// launching it again registered the seeds in seconds, so the answer was
  /// correct and only the moment it was read was wrong.
  ///
  /// And the write made it unrecoverable rather than merely late:
  /// [shouldOfferBundledSeeds] goes quiet for an identity that is on the seeds,
  /// so the one prompt that could have explained anything could never appear
  /// again. A person who pressed the button that says it fixes the app was left
  /// in a dead app with nothing left to press.
  ///
  /// So the choice is applied where it is made. [AppController.rebootHostedNodes]
  /// is the path identity switching, the anonymity toggle and the routing
  /// toggle already take — stop the node, re-read the space, boot again — and
  /// the space is re-read on the way up ([planIdentitySeeds]), so the answer
  /// written a line earlier is the answer the new node is composed from.
  ///
  /// The settings switch ([SharedSeedsSwitch]) deliberately does NOT do this
  /// and says "applies at the next start" instead, because a reboot drops every
  /// live session and a settings toggle must not do that silently. That
  /// argument does not reach here, and its absence is the reason: this dialog
  /// is shown only in the state [shouldOfferBundledSeeds] describes — declined,
  /// no node of one's own, no configured peer — where there is no session, no
  /// relay and no mailbox to lose. The reboot costs nothing because nothing is
  /// running that works.
  ///
  /// ## Order, and what is said when a step fails
  ///
  ///   * a REFUSED write changes nothing at all — not the provider either. The
  ///     old code moved the live value anyway, which is how a screen ends up
  ///     showing an answer no node will ever read; the switch on the network
  ///     screen already refuses that, for the same reason, in the same words;
  ///   * the dialog is popped BEFORE the reboot. The reboot walks the app
  ///     through `preparingNode`, which replaces this route's subtree — so the
  ///     messenger and the strings are captured while there is still a context
  ///     to read them from;
  ///   * a reboot that does not come back is SAID. Otherwise this is the same
  ///     defect one layer down: the prompt is spent, the app still cannot
  ///     reach anything, and nothing on screen mentions the restart that would
  ///     fix it.
  ///
  /// Suppression is irrelevant here — the prompt cannot fire again for an
  /// identity that is using the seeds — but an unticked box must not silently
  /// clear a suppression the person set earlier, so it is only ever written on.
  ///
  /// Written into the ACTIVE identity's own space. This dialog speaks for the
  /// identity in front of the person; a profile-level write would have answered
  /// on behalf of every other identity in the same container, including a decoy
  /// master, none of which was asked.
  Future<void> _accept() async {
    if (_busy) return;
    if (!_current || _hasLivePeer) {
      _dismissIfObsolete();
      return;
    }
    setState(() => _busy = true);
    // Captured before the first await: after the pop below — and certainly
    // after the reboot — this State's context is gone, and with it the only
    // route to the localizations and the messenger that has to carry the
    // failure notice.
    final l = AppL10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final saved = await setBundledSeedsAllowedInSpace(_storage, true);
    if (!mounted) return;
    if (!_current) {
      _finish(false);
      return;
    }
    if (!saved) {
      // Nothing was recorded, so nothing is applied and nothing is rebooted.
      // The refusal stands, which also means the prompt is still allowed to
      // speak next launch — the dead end only exists when the write succeeds.
      messenger.showSnackBar(SnackBar(content: Text(l.seedsSwitchSaveFailed)));
      _finish(false);
      return;
    }
    ref.read(bundledSeedsChoiceProvider.notifier).state = true;
    _finish(true);
    if (!await _app.rebootHostedNodes() && messenger.mounted) {
      // Recorded but not live. Long, because it is the only thing standing
      // between the person and an app that looks accepted and still does
      // nothing.
      messenger.showSnackBar(
        SnackBar(
          content: Text(l.seedsRestartToApply),
          duration: const Duration(seconds: 10),
        ),
      );
    }
  }

  void _finish(bool accepted) {
    final route = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    if (route?.isCurrent == true) {
      navigator.pop(accepted);
    } else if (route != null && route.isActive) {
      navigator.removeRoute(route, accepted);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    ref.watch(appControllerProvider);
    ref.watch(storageProvider);
    final livePeers = ref.watch(sessionCountProvider).asData?.value ?? 0;
    if (!_current || livePeers > 0) {
      _dismissIfObsolete();
    }
    return AlertDialog(
      // The body has to say what BOTH answers cost, which is several lines, and
      // an AlertDialog does not scroll its content on its own — on a short
      // screen the checkbox and the buttons would be the part that overflowed.
      scrollable: true,
      title: Text(l.seedsReofferTitle),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.seedsReofferBody),
          const SizedBox(height: 8),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: _dontAsk,
            onChanged: _busy
                ? null
                : (v) => setState(() => _dontAsk = v ?? false),
            title: Text(l.seedsReofferDontAsk),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : _keep,
          child: Text(l.seedsReofferKeep),
        ),
        FilledButton(
          onPressed: _busy ? null : _accept,
          child: Text(l.seedsReofferUse),
        ),
      ],
    );
  }
}

/// Show the re-offer if — and only if — this identity declined the shared seeds,
/// has nothing to connect through, and has not silenced the prompt.
///
/// The node registry is AWAITED rather than sampled. This runs from a
/// post-frame callback, before the provider has resolved: reading the snapshot
/// there gets `AsyncLoading`, whose absent value reads as ZERO — so every
/// identity that declined would be prompted, including the ones with a node of
/// their own, which is the state that is supposed to stay quiet.
///
/// A positive live session count vetoes the claim of being stranded, but
/// never await the network at startup. If a connection arrives after the
/// dialog opens, the dialog retires itself without changing preferences.
Future<void> maybeOfferBundledSeeds(BuildContext context, WidgetRef ref) async {
  // The live answer first, so an identity on the shared seeds — every install
  // that never touched this — does no I/O at all for a prompt it cannot get.
  final useBundledSeeds = ref.read(bundledSeedsChoiceProvider);
  if (useBundledSeeds) return;
  final app = ref.read(appControllerProvider.notifier);
  final lease = app.leaseIdentity();
  final storage = ref.read(storageProvider);
  bool current() =>
      context.mounted &&
      app.holdsIdentity(lease) &&
      identical(ref.read(storageProvider), storage);
  try {
    final suppressed = await bundledSeedsReofferSuppressed().timeout(
      const Duration(seconds: 5),
      onTimeout: () => true,
    );
    if (suppressed) return;
    if (!current()) return;
    await ref
        .read(managedNodesProvider.future)
        .timeout(const Duration(seconds: 5));
  } catch (_) {
    // Unknown is not empty. The registry screen can report a read failure.
    return;
  }
  if (!current()) return;
  if (!shouldOfferBundledSeeds(
    useBundledSeeds: ref.read(bundledSeedsChoiceProvider),
    reofferSuppressed: false,
    ownNodeCount: knownManagedNodeCount(ref.read(managedNodesProvider)),
    // What the boot config actually handed the node. The bundled seeds are not
    // in it for an identity that declined, so anything left here is an entry
    // point named by the operator, and it survives a restart.
    configuredPeerCount: ref.read(deniableBootProvider)?.bootstrapPeers.length,
    connectedPeerCount: ref.read(sessionCountProvider).asData?.value ?? 0,
  )) {
    return;
  }
  if (!context.mounted) return;
  await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => BundledSeedsReofferDialog(lease: lease),
  );
}
