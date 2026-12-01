import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_localizations.dart';

enum _NotificationStatus { enabled, appBlocked, channelBlocked, channelReduced }

typedef _CallPermissions = ({
  bool? fullScreen,
  bool? fullScreenConfigurable,
  _NotificationStatus? notifications,
});

enum _SettingsTarget { fullScreen, notifications }

/// Android call alerts and special full-screen access have separate controls.
class CallScreenPermission extends StatefulWidget {
  const CallScreenPermission({super.key});
  @override
  State<CallScreenPermission> createState() => _CallScreenPermissionState();
}

class _CallScreenPermissionState extends State<CallScreenPermission> {
  static const _channel = MethodChannel('xveil/call_screen');
  late Future<_CallPermissions> _permissions;
  late final AppLifecycleListener _lifecycle;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    _permissions = _readPermissions();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        final next = _readPermissions();
        setState(() {
          _permissions = next;
        });
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<_CallPermissions> _readPermissions() async {
    try {
      final raw = await _channel.invokeMapMethod<String, Object?>('status');
      final allowed = raw?['fullScreen'];
      final configurable = raw?['fullScreenConfigurable'];
      return (
        fullScreen: allowed is bool ? allowed : null,
        fullScreenConfigurable: configurable is bool ? configurable : null,
        notifications: switch (raw?['notifications']) {
          'enabled' => _NotificationStatus.enabled,
          'appBlocked' => _NotificationStatus.appBlocked,
          'channelBlocked' => _NotificationStatus.channelBlocked,
          'channelReduced' => _NotificationStatus.channelReduced,
          _ => null,
        },
      );
    } catch (_) {
      return (
        fullScreen: null,
        fullScreenConfigurable: null,
        notifications: null,
      );
    }
  }

  Future<void> _openSettings(_SettingsTarget target) async {
    if (_opening) return;
    _opening = true;
    var opened = false;
    try {
      opened =
          await _channel.invokeMethod<Object>('request', {
            'target': target.name,
          }) ==
          true;
    } catch (_) {
      // Route a channel failure through the same localised settings message.
    } finally {
      _opening = false;
    }
    if (opened || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppL10n.of(context).callLockScreenSettingsFailed)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return FutureBuilder<_CallPermissions>(
      future: _permissions,
      builder: (context, snapshot) {
        final checked = snapshot.connectionState == ConnectionState.done;
        final permissions = checked ? snapshot.data : null;
        final notifications = permissions?.notifications;
        final notificationWarning =
            notifications != null &&
            notifications != _NotificationStatus.enabled;
        return Column(
          children: [
            ListTile(
              leading: Icon(
                notificationWarning
                    ? Icons.warning_amber_rounded
                    : Icons.notifications_active_outlined,
              ),
              title: Text(l.callAlertSettingsTitle),
              subtitle: checked
                  ? Text(switch (notifications) {
                      _NotificationStatus.enabled => l.callAlertSettingsEnabled,
                      _NotificationStatus.appBlocked =>
                        l.callAlertSettingsAppBlocked,
                      _NotificationStatus.channelBlocked =>
                        l.callAlertSettingsChannelBlocked,
                      _NotificationStatus.channelReduced =>
                        l.callAlertSettingsChannelReduced,
                      null => l.callAlertSettingsUnknown,
                    })
                  : null,
              onTap: () => _openSettings(_SettingsTarget.notifications),
            ),
            ListTile(
              leading: Icon(
                permissions?.fullScreen == false
                    ? Icons.warning_amber_rounded
                    : Icons.phone_locked_outlined,
              ),
              title: Text(l.callLockScreenTitle),
              subtitle: checked
                  ? Text(switch (permissions?.fullScreen) {
                      true => l.callLockScreenAllowed,
                      false => l.callLockScreenPermissionHint,
                      null => l.callLockScreenPermissionUnknown,
                    })
                  : null,
              onTap: permissions?.fullScreenConfigurable == false
                  ? null
                  : () => _openSettings(_SettingsTarget.fullScreen),
            ),
          ],
        );
      },
    );
  }
}
