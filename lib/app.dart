import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/secure_screen.dart';
import 'core/storage_acl_vault.dart';
import 'data/storage/managed_fs_contract.dart';
import 'data/storage/async_kv_log_store.dart'
    show ManagedWorkerFailure, managedStorageFailureReason;
import 'data/storage/profile_prefs_store.dart' show ProfilePreferencesStore;
import 'features/bootstrap/startup_failed_app.dart'
    show showStorageAccessReview, preferencesFailureText;
import 'features/calls/call_overlay.dart';
import 'features/calls/group_call_overlay.dart';
import 'features/calls/call_lifecycle_bridge.dart';
import 'features/lock/lock_screen.dart' show WipeReportHost;
import 'features/lock/screen_lock_overlay.dart';
import 'l10n/app_localizations.dart';
import 'routing/router.dart';
import 'state/api_server.dart';
import 'state/app_controller.dart';
import 'state/call_log.dart';
import 'state/hosted_calls.dart';
import 'state/cloud_capability_service.dart';
import 'state/cloud_service.dart';
import 'state/folder_sync_controller.dart';
import 'state/public_directory_providers.dart';
import 'state/device_sync_bridge.dart';
import 'state/resume_reconnect.dart';
import 'state/network_reconnect.dart';
import 'state/group_service_providers.dart';
import 'state/group_call_service.dart';
import 'state/nostr_chat.dart';
import 'state/volunteer_session.dart';
import 'state/p2p_endpoint_service.dart';
import 'state/locale_controller.dart';
import 'state/model_exchange_service.dart';
import 'state/protected_screen_capture.dart';
import 'state/theme_controller.dart';
import 'theme/app_theme.dart';

class XVeilApp extends ConsumerWidget {
  const XVeilApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final router = ref.watch(routerProvider);
    final capture = supportsCapturePreference
        ? ref.watch(protectedScreenCaptureProvider)
        : null;
    final hideOnBlur = !supportsFocusPreference ||
        ref.watch(showUnfocusedProvider).asData?.value != true;
    final allowProtectedCapture =
        capture != null && !capture.isLoading && capture.asData?.value == true;
    return MaterialApp.router(
      onGenerateTitle: (context) => AppL10n.of(context).appName,
      debugShowCheckedModeBanner: false,
      // ONE theme, the one this profile chose, in the brightness it carries.
      // `themeMode` is fixed to light so that a theme declaring itself dark is
      // dark whatever the system says: a person who picked a look picked it,
      // and an OS that overrode it would make the choice mean nothing on half
      // the machines it runs on.
      theme: AppTheme.of(ref.watch(themeProvider).chosen),
      themeMode: ThemeMode.light,
      // null → follow the system locale; otherwise the user's chosen language.
      locale: ref.watch(localeProvider),
      localizationsDelegates: AppL10n.localizationsDelegates,
      supportedLocales: AppL10n.supportedLocales,
      routerConfig: router,
      // Float the call UI (incoming ring / in-call) above every route, and put
      // the task-switcher cover above THAT: the snapshot the platform takes on
      // the way out would otherwise show whatever was last on screen, call UI
      // included (audit X-11).
      // The screen lock sits INSIDE the shield and OVER everything else: it is
      // a cover, not a route, so the home shell — and with it the notification
      // binder, the node and every service below — stays mounted and keeps
      // delivering while the screen is locked. Routing to a lock screen would
      // unmount all of it, and the point of this lock is that it costs nothing
      // in delivery.
      builder: (context, child) => ProtectedScreenCapturePolicy(
        allowed: allowProtectedCapture,
        child: TaskSwitcherShield(
          enabled: hideOnBlur,
          child: ScreenLockHost(
            child: Stack(
              children: [
                ?child,
                const CallLifecycleBridge(),
                const _CallSurface(),
                // Eagerly build the group service once the identity is ready, so
                // its inbound-snapshot bridge is attached BEFORE any group frame
                // arrives (a member added on another device pushes a snapshot
                // immediately).
                const _GroupBridge(),
                // Keep the automation-API controller alive so a persisted
                // "enabled" flag re-opens the loopback server on boot (off by
                // default).
                const _ApiBridge(),
                // What an irreversible wipe could not delete, named. It has to
                // be raised from HERE, above the router: the wipe's last act is
                // to send the app to onboarding, so the lock screen that asked
                // for it is gone before the answer arrives.
                const WipeReportHost(),
                const _PreferenceWriteWarnings(),
                const _IdentitySelectionWarnings(),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _IdentitySelectionWarnings extends ConsumerWidget {
  const _IdentitySelectionWarnings();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(appControllerProvider, (_, next) {
      final failure = next.identitySelectionFailure;
      if (failure == null) return;
      final l = AppL10n.of(context);
      final message = switch (failure) {
        IdentitySelectionFailure.damagedProfile => l.identitySelectionDamaged,
        IdentitySelectionFailure.unreadableProfile =>
          l.identitySelectionUnreadable,
      };
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(SnackBar(content: Text(message)));
    });
    return const SizedBox.shrink();
  }
}

final _preferenceWriteFailures = StreamProvider<ManagedWorkerFailure>(
  (ref) => ProfilePreferencesStore.writeFailures,
);

class _PreferenceWriteWarnings extends ConsumerWidget {
  const _PreferenceWriteWarnings();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(_preferenceWriteFailures, (_, next) {
      final error = next.asData?.value;
      if (error == null) return;
      final l = AppL10n.of(context);
      final filesystem = error.filesystemFailure;
      final details = preferencesFailureText(
        l,
        error.preferencesWriteReason ??
            error.preferencesReadReason ??
            (filesystem != null
                ? managedStorageFailureReason(filesystem)
                : null),
      );
      final warnings = error.aclWarnings.isNotEmpty
          ? error.aclWarnings
          : filesystem?.aclWarnings ?? const <ManagedStorageAclWarning>[];
      if (details == null && warnings.isEmpty) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(
          content: Text(details ?? l.startupAclInsufficientPrivacy),
          action: warnings.isEmpty && filesystem?.path == null
              ? null
              : SnackBarAction(
                  label: l.startupAclDetails,
                  onPressed: () async {
                    final dialogContext = rootNavigatorKey.currentContext;
                    if (dialogContext == null) return;
                    final remember = await showStorageAccessReview(
                      dialogContext,
                      ManagedFsFailure(
                        filesystem?.kind ?? ManagedFsFailureKind.unsafe,
                        path: filesystem?.path,
                        aclWarnings: warnings,
                      ),
                      explanation: details,
                    );
                    if (remember == null || !dialogContext.mounted) return;
                    var accepted = true;
                    for (final warning in warnings) {
                      if (!await recordStorageAclApproval(
                        warning,
                        remember: remember,
                      )) {
                        accepted = false;
                        break;
                      }
                    }
                    if (!dialogContext.mounted || !messenger.mounted) return;
                    messenger.showSnackBar(
                      SnackBar(
                        content: Text(
                          accepted
                              ? l.storageAclRetryOperation
                              : l.startupAclApprovalFailed,
                        ),
                      ),
                    );
                  },
                ),
        ),
      );
    });
    return const SizedBox.shrink();
  }
}

/// A zero-size widget that keeps the group service alive so its inbound
/// snapshot bridge is attached as soon as the identity is ready.
class _GroupBridge extends ConsumerWidget {
  const _GroupBridge();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(groupServiceProvider);
    // Keep ephemeral group-call signaling attached from identity-ready onward;
    // an incoming announce must not be lost merely because no call UI is open.
    ref.watch(groupCallServiceProvider);
    // Keep the P2P endpoint service attached from identity-ready onward. The
    // provider is lazy, and until something reads it the realtime
    // `onP2PEndpoints` callback stays null — every inbound endpoints frame is
    // then dropped right after the "realtime in endpoints" log line. On a
    // fresh start that silently ate the peer's call-time endpoint exchange
    // until a call (or debug hook) happened to instantiate the service, so
    // the first calls after a restart stayed on relay (live stand,
    // 2026-07-24).
    ref.watch(p2pEndpointServiceProvider);
    ref.watch(nostrChatsProvider);
    ref.watch(volunteerSessionProvider);
    // Multi-device brick 4: contacts/settings/call-journal sync taps, plus the
    // journal recorder itself (calls are journaled even without a journal UI).
    ref.watch(deviceSyncBridgeProvider);
    ref.watch(resumeReconnectProvider);
    ref.watch(networkReconnectProvider);
    ref.watch(cloudServiceProvider);
    if (ref.watch(folderSyncAutomationProvider)) {
      ref.watch(folderSyncControllerProvider);
    }
    ref.watch(cloudCapabilityServiceProvider);
    ref.watch(publicDirectoryStatusProvider);
    // A contact's live inventory question must be answered without opening
    // Settings first. The provider follows the active identity's own pipeline.
    ref.watch(modelExchangeServiceProvider);
    ref.watch(callLogRecorderProvider);
    return const SizedBox.shrink();
  }
}

/// Keeps [apiServerControllerProvider] alive so the loopback automation server
/// starts on boot when the persisted flag is on (and reconciles on toggle).
class _ApiBridge extends ConsumerWidget {
  const _ApiBridge();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(apiServerControllerProvider);
    return const SizedBox.shrink();
  }
}

class _CallSurface extends ConsumerWidget {
  const _CallSurface();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final owner = ref.watch(hostedCallOwnerProvider);
    final children = Stack(
      children: [
        const CallOverlay(),
        const GroupCallOverlay(),
        if (owner != null)
          Positioned(
            top: MediaQuery.paddingOf(context).top + 8,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Center(
                child: Material(
                  type: MaterialType.transparency,
                  child: Chip(
                    avatar: const Icon(Icons.person_outline, size: 18),
                    label: Text(
                      owner.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
    return Positioned.fill(
      child: owner == null
          ? children
          : UncontrolledProviderScope(
              key: ObjectKey(owner),
              container: owner.scope,
              // Keep the call header below the receiving identity badge.
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  padding:
                      MediaQuery.paddingOf(context) +
                      const EdgeInsets.only(top: 52),
                ),
                child: children,
              ),
            ),
    );
  }
}
