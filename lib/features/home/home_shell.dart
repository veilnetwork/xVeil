import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/log.dart';
import '../../core/continuous_elapsed_clock.dart';

import '../../state/local_ipc_recovery.dart';
import '../../state/app_update_controller.dart';
import '../../data/update/desktop_channel.dart';
import '../../state/desktop_updates.dart';
import '../settings/desktop_update_tile.dart';
import '../../state/whisper_model_controller.dart';
import '../../l10n/app_localizations.dart';
import '../../state/folder_panel_controller.dart';
import '../../state/group_service_providers.dart';
import '../../state/device_delegation_health.dart';
import '../../state/trusted_device_renewal.dart';
import '../../data/node/device_delegation_health.dart';
import '../../state/workspace_folders.dart';
import '../chat/chats_screen.dart';
import '../chat/notification_binder.dart';
import '../chat/signature_ask_host.dart';
import '../groups/group_tile.dart' show showCreateGroupDialog;
import '../network/background_permission_offer.dart'
    show maybeOfferBackgroundPermission;
import '../onboarding/first_model_offer.dart';
import '../onboarding/bundled_seeds_choice.dart' show maybeOfferBundledSeeds;
import '../spaces/space_feed_screen.dart';
import '../spaces/space_list_screen.dart';
import 'home_section_scaffold.dart';
import 'menu_tiles_screen.dart';
import '../settings/hardening_sync_notice.dart';
import '../settings/device_delegation_renewal.dart';
import '../settings/compaction_offer_dialog.dart' show showCompactionOffer;
import '../settings/storage_settings_screen.dart'
    show CompactPasswordDialog, fmtBytes;
import '../../domain/storage_compaction_policy.dart';
import '../../state/app_controller.dart';
import '../../state/background_node_controller.dart';
import '../../state/screen_lock_controller.dart';

/// The main authenticated surface. Chats and Communities are real tabs:
/// switching keeps the bottom bar and highlights the active destination —
/// pushing a route on top used to leave "Chats" lit while a different screen
/// showed). A community owns its text/voice channels; personal chats remain
/// separate. Personal cloud and the app-actions menu are the other tabs.
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  int _tab = 0;
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _delegationSchedule = DelegationRenewalSchedule<IdentityLease>();
  final _delegationClock = startContinuousElapsedClock();
  Timer? _delegationRetryTimer;
  bool _delegationPromptRunning = false;
  bool _startupDialogsRunning = false;

  @override
  void initState() {
    super.initState();
    // Background resume requires prior consent. A fresh profile gets an
    // explicit choice in the serialized startup dialogs below.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref
            .read(whisperModelControllerProvider.notifier)
            .ensureDownloadedInBackground(),
      );
      // An identity that declined the shared entry nodes and never added one of
      // its own cannot send or receive anything. Said here, once the session is
      // actually open, rather than left as a messenger that quietly never
      // connects. Silent for everyone else — see [maybeOfferBundledSeeds].
      unawaited(_offerStartupDialogs());
      _showTrustedEnrollmentIssue();
      // Once a day at most, and silent unless there is something to say. The
      // check itself decides whether to ask at all — see [checkIfDue] — so
      // calling it on every launch costs nothing on the days it declines.
      if (DesktopHost.desktop) {
        _updateTimer = Timer.periodic(
          const Duration(seconds: 20),
          (_) => unawaited(_pollDesktop()),
        );
        unawaited(_pollDesktop());
      } else {
        unawaited(_offerUpdateIfAny());
      }
      // A container that has grown into gigabytes of dead padding, said where
      // somebody will see it. This is the only automatic path a container with
      // SEVERAL identities has: compaction keeps exactly the spaces whose
      // passwords it is given, so it can never run unattended there — and
      // leaving it to be discovered on a settings screen meant, in practice,
      // never. Silent unless the policy says this is worth an interruption:
      // a gigabyte or more to reclaim, and not asked again for three days.
      unawaited(_offerCompactionIfDue());
    });
  }

  @override
  void dispose() {
    _updateTimer?.cancel();
    _delegationRetryTimer?.cancel();
    super.dispose();
  }

  void _stopDelegationRetry() {
    _delegationRetryTimer?.cancel();
    _delegationRetryTimer = null;
  }

  void _checkDelegationLater() {
    // Health's provider refreshes on time, but equal health observations do
    // not emit new events. Recheck only while there is a renewal issue; the
    // scheduler separately throttles actual vault/renewal attempts.
    _delegationRetryTimer ??= Timer.periodic(
      const Duration(minutes: 1),
      (_) => unawaited(
        _offerExpiredDelegation(allowInteractive: !_startupDialogsRunning),
      ),
    );
  }

  Future<void> _offerExpiredDelegation({bool allowInteractive = true}) async {
    if (!mounted ||
        _delegationPromptRunning ||
        ref.read(sessionWorkIdentityProvider) == null ||
        ref.read(screenLockProvider).locked ||
        ref.read(screenLockProvider).backgroundReentry) {
      return;
    }
    final health = ref.read(deviceDelegationHealthProvider);
    final expired = health.state == DeviceDelegationState.expired;
    final canVerifyPublicationTime =
        ref.read(delegationPublicationTimeProvider) != null;
    if (!expired &&
        health.state != DeviceDelegationState.expiring &&
        !(canVerifyPublicationTime &&
            health.state == DeviceDelegationState.notYetValid)) {
      _stopDelegationRetry();
      return;
    }
    _checkDelegationLater();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;

    final offer = _delegationSchedule.choose(
      lease: ref.read(appControllerProvider.notifier).leaseIdentity(),
      health: health,
      canPrompt: allowInteractive && ModalRoute.of(context)?.isCurrent == true,
      now: _delegationClock(),
      canVerifyPublicationTime: canVerifyPublicationTime,
    );
    if (offer == DelegationRenewalOffer.none) return;

    _delegationPromptRunning = true;
    try {
      await offerDeviceDelegationRenewal(
        context,
        ref,
        expired: expired,
        automaticOnly: offer == DelegationRenewalOffer.automaticOnly,
      );
    } catch (error) {
      // A periodic offer must never leave an unhandled zone error. The same
      // certificate can be retried, and no recovery material goes to logs.
      devLog(() => 'delegation renewal offer failed (${error.runtimeType})');
    } finally {
      _delegationPromptRunning = false;
    }
  }

  void _showTrustedEnrollmentIssue() {
    if (!mounted) return;
    final issue = ref.read(trustedDeviceEnrollmentIssueProvider);
    if (issue == null || issue != ref.read(sessionWorkIdentityProvider)) return;
    ref.read(trustedDeviceEnrollmentIssueProvider.notifier).state = null;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppL10n.of(context).trustedDeviceSetupFailed)),
    );
  }

  /// A credential fault must be the first actionable notice after unlock,
  /// not another dialog hidden behind a seed or battery permission prompt.
  Future<void> _offerStartupDialogs() async {
    if (!mounted || _startupDialogsRunning) return;
    _startupDialogsRunning = true;
    final controller = ref.read(appControllerProvider.notifier);
    final lease = controller.leaseIdentity();
    bool current() => mounted && controller.holdsIdentity(lease);
    try {
      await _offerExpiredDelegation();
      if (!mounted || !current()) return;
      final health = ref.read(deviceDelegationHealthProvider).state;
      if (health != DeviceDelegationState.expired &&
          health != DeviceDelegationState.notYetValid &&
          health != DeviceDelegationState.unavailable) {
        await maybeOfferBundledSeeds(context, ref);
      }
      if (!mounted || !current()) return;
      await maybeWarnHardeningSync(context, ref);
      if (!mounted || !current()) return;
      bool backgroundCurrent() {
        if (!current()) return false;
        final lock = ref.read(screenLockProvider);
        return !lock.locked && !lock.backgroundReentry;
      }

      await maybeOfferBackgroundPermission(
        context,
        enableBackground: () async {
          if (!backgroundCurrent()) return;
          await ref.read(backgroundNodeProvider.notifier).set(true);
        },
        stillEnabled: () =>
            backgroundCurrent() && ref.read(backgroundNodeProvider),
        stillCurrent: backgroundCurrent,
      );
      if (mounted && backgroundCurrent() && controller.takeFirstModelOffer()) {
        await showDialog<void>(
          context: context,
          builder: (_) => const FirstModelOffer(),
        );
      }
    } finally {
      _startupDialogsRunning = false;
      if (mounted && !controller.holdsIdentity(lease)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            unawaited(_offerExpiredDelegation());
          }
        });
      }
    }
  }

  /// Offer to reclaim storage, when there is enough of it to be worth saying.
  ///
  /// A banner rather than a dialog, for the same reason the update is one: the
  /// person opened a messenger to read something, and maintenance can wait for
  /// them to look at it. Marked as offered the moment it is SHOWN, so "ask no
  /// more often than" measures from the asking.
  Future<void> _offerCompactionIfDue() async {
    final ctrl = ref.read(appControllerProvider.notifier);
    if (ctrl.usesManagedStorage) return;
    final lease = ctrl.leaseIdentity();
    final offer = await ctrl.compactionOffer();
    if (offer == null || offer.verdict != CompactionOfferVerdict.offer) return;
    if (!mounted || !ctrl.holdsIdentity(lease)) return;
    await ctrl.noteCompactionOffered();
    if (!mounted || !ctrl.holdsIdentity(lease)) return;
    final l = AppL10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final estimate = offer.estimate;
    messenger.showMaterialBanner(
      MaterialBanner(
        content: Text(
          l.compactOfferBody(
            fmtBytes(estimate.fileBytes),
            fmtBytes(estimate.liveBytes),
          ),
        ),
        leading: const Icon(Icons.compress),
        actions: [
          TextButton(
            onPressed: messenger.hideCurrentMaterialBanner,
            child: Text(l.actionCancel),
          ),
          TextButton(
            onPressed: () async {
              messenger.hideCurrentMaterialBanner();
              if (mounted && ctrl.holdsIdentity(lease)) {
                await _compactFromBanner(l, estimate, ctrl, lease);
              }
            },
            child: Text(l.compactOfferRun),
          ),
        ],
      ),
    );
  }

  /// The password, then the list of identities, then the compaction.
  ///
  /// The same path the storage screen takes, and deliberately not a shortcut
  /// around it: the list is what keeps a compaction from being a deletion.
  Future<void> _compactFromBanner(
    AppL10n l,
    CompactionEstimate estimate,
    AppController ctrl,
    IdentityLease lease,
  ) async {
    final password = await showDialog<String>(
      context: context,
      builder: (d) => CompactPasswordDialog(
        title: l.compactOfferTitle,
        hint: l.settingsStoragePasswordHint,
        confirmLabel: l.actionContinue,
        cancelLabel: l.actionCancel,
      ),
    );
    if (password == null ||
        password.isEmpty ||
        !mounted ||
        !ctrl.holdsIdentity(lease)) {
      return;
    }
    // Taken BEFORE the await: compaction tears the session down and reopens it,
    // so this screen's context may be gone by the time there is a result.
    final messenger = ScaffoldMessenger.of(context);
    final sizes = await showCompactionOffer(
      context,
      ref,
      estimate: estimate,
      currentPassword: password,
    );
    if (sizes == null || !messenger.mounted || !ctrl.holdsIdentity(lease)) {
      return;
    }
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          '${l.settingsStorageCompactDone}: '
          '${fmtBytes(sizes.before)} → ${fmtBytes(sizes.after)}',
        ),
      ),
    );
  }

  Timer? _updateTimer;
  Future<void> _pollDesktop() async {
    if (!mounted ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    await ref.read(desktopUpdates.notifier).check();
  }

  /// Say that a newer release exists, where a person will actually see it.
  ///
  /// A banner rather than a dialog: an update is not urgent, and this is a
  /// messenger somebody opened to read something. It stays until dismissed
  /// instead of sliding away like a snackbar, because "there is a new version"
  /// is worth a decision rather than a glimpse.
  ///
  /// The app installs nothing itself. What it can honestly offer is the
  /// release page.
  Future<void> _offerUpdateIfAny() async {
    await ref.read(appUpdateProvider.notifier).checkIfDue();
    if (!mounted) return;
    final update = ref.read(appUpdateProvider);
    if (update == null) return;
    // "Not now" is an answer about this banner and this session, so it is
    // asked here rather than by clearing the offer — which is what used to
    // happen, and made Settings claim "Up to date" (report4 UI-2).
    if (ref.read(appUpdateProvider.notifier).bannerDismissedFor(update.tag)) {
      return;
    }
    final l = AppL10n.of(context);
    final messenger = ScaffoldMessenger.of(context);
    messenger.showMaterialBanner(
      MaterialBanner(
        content: Text(l.updateAvailable(update.tag)),
        leading: const Icon(Icons.system_update_outlined),
        actions: [
          TextButton(
            onPressed: () {
              messenger.hideCurrentMaterialBanner();
              // Dismissing is "not now", not "never": the next check finds it
              // again, and the settings screen shows it in the meantime.
              ref.read(appUpdateProvider.notifier).dismiss();
            },
            child: Text(l.actionCancel),
          ),
          TextButton(
            onPressed: () async {
              final uri = Uri.tryParse(update.url);
              // OPEN FIRST, hide after — and only if it opened. The banner
              // used to be hidden before the launch and the launch was
              // unawaited, so a failure left no banner, no error and no way
              // back to the offer from this screen (report4 UI-3). The
              // settings tile has always done it this way round.
              var opened = false;
              if (uri != null) {
                try {
                  opened = await launchUrl(
                    uri,
                    mode: LaunchMode.externalApplication,
                  );
                } catch (_) {
                  opened = false;
                }
              }
              if (!context.mounted) return;
              if (opened) {
                messenger.hideCurrentMaterialBanner();
              } else {
                messenger.hideCurrentMaterialBanner();
                messenger.showSnackBar(
                  SnackBar(content: Text(l.linkOpenFailed)),
                );
              }
            },
            child: Text(l.updateOpenRelease),
          ),
        ],
      ),
    );
  }

  void _openNavigation(bool atEnd) {
    final scaffold = _scaffoldKey.currentState;
    if (atEnd) {
      scaffold?.openEndDrawer();
    } else {
      scaffold?.openDrawer();
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(localIpcRecoveryProvider);
    void scheduleDelegationOffer() {
      // An all-online identity switch need not remount HomeShell. It still
      // gets its own prompt, without reusing the previous identity's answer.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(
            _offerExpiredDelegation(allowInteractive: !_startupDialogsRunning),
          );
        }
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }

    ref.listen(deviceDelegationHealthProvider, (previous, next) {
      if (next.state == DeviceDelegationState.expired ||
          (next.state == DeviceDelegationState.notYetValid &&
              ref.read(delegationPublicationTimeProvider) != null) ||
          next.state == DeviceDelegationState.expiring) {
        scheduleDelegationOffer();
      } else {
        _stopDelegationRetry();
      }
    });
    ref.listen(trustedDeviceEnrollmentIssueProvider, (_, next) {
      if (next != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showTrustedEnrollmentIssue();
        });
      }
    });
    ref.listen(sessionWorkIdentityProvider, (previous, next) {
      if (next == null) {
        _stopDelegationRetry();
      } else if (next != previous) {
        scheduleDelegationOffer();
      }
    });
    ref.listen(
      screenLockProvider.select((s) => s.locked || s.backgroundReentry),
      (previous, covered) {
        if (covered) {
          _stopDelegationRetry();
          if (_delegationPromptRunning) _delegationSchedule.interrupted();
        } else {
          scheduleDelegationOffer();
        }
      },
    );
    final l = AppL10n.of(context);
    final panelPosition = ref.watch(folderPanelPositionProvider);
    final atEnd = panelPosition == FolderPanelPosition.right;
    final folders = ref.watch(workspaceFoldersProvider).folders;
    var selectedFolder = ref.watch(selectedFolderProvider);
    if (selectedFolder != null &&
        !folders.any((folder) => folder.id == selectedFolder)) {
      selectedFolder = null;
    }
    final drawer = HomeNavigationDrawer(
      folders: folders,
      selected: selectedFolder,
      onCreateGroup: () => showCreateGroupDialog(
        context,
        ref.read(groupServiceProvider),
        onCreated: () => ref.read(selectedFolderProvider.notifier).state = null,
      ),
    );
    // Alive for the whole authenticated session (stays mounted under pushed
    // chat routes), so OS notifications fire whenever a message arrives.
    return NotificationBinder(
      child: SignatureAskHost(
        child: Scaffold(
          key: _scaffoldKey,
          drawer: atEnd ? null : drawer,
          endDrawer: atEnd ? drawer : null,
          // IndexedStack keeps the chats state (scroll, search, folders)
          // alive while the user peeks at another tab.
          body: HomeNavigationScope(
            openNavigation: () => _openNavigation(atEnd),
            navigationAtEnd: atEnd,
            child: IndexedStack(
              index: _tab,
              children: const [
                ChatsScreen(),
                SpaceListScreen(),
                SpaceFeedScreen(),
                MenuTilesScreen(),
              ],
            ),
          ),
          bottomNavigationBar: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (DesktopHost.desktop) const DesktopUpdateButton(),
              NavigationBar(
                selectedIndex: _tab,
                onDestinationSelected: (i) {
                  setState(() => _tab = i);
                },
                destinations: [
                  NavigationDestination(
                    icon: const Icon(Icons.chat_bubble_outline),
                    selectedIcon: const Icon(Icons.chat_bubble),
                    label: l.navChats,
                  ),
                  NavigationDestination(
                    icon: const Icon(Icons.campaign_outlined),
                    selectedIcon: const Icon(Icons.campaign),
                    label: l.navCommunities,
                  ),
                  NavigationDestination(
                    icon: const Icon(Icons.dynamic_feed_outlined),
                    selectedIcon: const Icon(Icons.dynamic_feed),
                    label: l.navFeed,
                  ),
                  NavigationDestination(
                    icon: const Icon(Icons.apps_outlined),
                    label: l.navMenuTiles,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
