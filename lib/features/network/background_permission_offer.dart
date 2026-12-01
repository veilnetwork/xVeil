import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../data/storage/profile_preferences.dart';
import '../../l10n/app_localizations.dart';
import '../../state/background_node_controller.dart'
    show kKeepNodeBackgroundPrefKey;

/// The start-up offer covers two independent choices: running the node in a
/// visible foreground service, and exempting this app from battery optimisation.
/// An OS exemption alone does not enable the service. Never enable it without
/// consent: its persistent notification and battery use are a deliberate trade.
/// Suppression follows the current profile's SharedPreferences storage.
const kBackgroundOfferSuppressedPrefKey =
    'network.background_permission.offer_suppressed.v1';

Future<bool> backgroundOfferSuppressed() async {
  final prefs = await profilePreferences();
  return prefs.getBool(kBackgroundOfferSuppressedPrefKey) ?? false;
}

Future<void> suppressBackgroundOffer() async {
  final prefs = await profilePreferences();
  await prefs.setBool(kBackgroundOfferSuppressedPrefKey, true);
}

/// A missing preference means no choice yet; stored false is an explicit opt-out.
bool shouldOfferBackgroundPermission({
  required bool onAndroid,
  required bool exempt,
  required bool suppressed,
  bool? backgroundEnabled,
}) =>
    onAndroid &&
    !suppressed &&
    backgroundEnabled != false &&
    (backgroundEnabled != true || !exempt);

Future<void> maybeOfferBackgroundPermission(
  BuildContext context, {
  required Future<void> Function() enableBackground,
  required bool Function() stillEnabled,
}) async {
  if (defaultTargetPlatform != TargetPlatform.android) return;
  final prefs = await profilePreferences();
  final enabled = prefs.getBool(kKeepNodeBackgroundPrefKey);
  final suppressed = prefs.getBool(kBackgroundOfferSuppressedPrefKey) ?? false;
  if (suppressed || enabled == false) return;
  final exempt = await backgroundExemptionStatus() ?? false;
  if (!shouldOfferBackgroundPermission(
        onAndroid: true,
        exempt: exempt,
        suppressed: suppressed,
        backgroundEnabled: enabled,
      ) ||
      !context.mounted) {
    return;
  }
  await showBackgroundPermissionOffer(
    context,
    enableBackground: enableBackground,
    requestExemption: () =>
        requestBackgroundExemption(context, stillCurrent: stillEnabled),
    openSettings: () => openBackgroundSettings(context),
  );
}

const _backgroundLifecycle = MethodChannel('veil_flutter/lifecycle');
const _backgroundPermissions = MethodChannel('xveil/background_permissions');

Future<bool?> _backgroundPermissionCall(
  String method, {
  MethodChannel channel = _backgroundLifecycle,
}) async {
  try {
    final result = await channel.invokeMethod<Object>(method);
    return result is bool ? result : null;
  } on PlatformException {
    return null;
  } on MissingPluginException {
    return null;
  }
}

Future<bool?> backgroundExemptionStatus() =>
    defaultTargetPlatform == TargetPlatform.android
    ? _backgroundPermissionCall('status', channel: _backgroundPermissions)
    : Future.value(true);

Future<void> openBackgroundSettings(BuildContext context) async {
  final opened = await _backgroundPermissionCall('openBackgroundSettings');
  if (opened == true || !context.mounted) return;
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(AppL10n.of(context).networkBackgroundSettingsUnavailable),
    ),
  );
}

Future<void> requestBackgroundExemption(
  BuildContext context, {
  bool Function()? stillCurrent,
}) async {
  if (defaultTargetPlatform != TargetPlatform.android) return;
  if (await backgroundExemptionStatus() == true ||
      !context.mounted ||
      stillCurrent?.call() == false) {
    return;
  }
  final opened = await _backgroundPermissionCall(
    'requestIgnoreBatteryOptimizations',
  );
  if (opened == true || !context.mounted || stillCurrent?.call() == false) {
    return;
  }
  final l = AppL10n.of(context);
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(
      content: Text(l.networkBackgroundRequestUnavailable),
      action: SnackBarAction(
        label: l.networkBackgroundOpenSettings,
        onPressed: () async {
          if (context.mounted && stillCurrent?.call() != false) {
            await openBackgroundSettings(context);
          }
        },
      ),
    ),
  );
}

enum _BackgroundChoice { later, never, settings, allow }

/// The same consent dialog is used whether the OS exemption already exists or
/// still needs requesting. Only Allow changes the app's background preference.
Future<void> showBackgroundPermissionOffer(
  BuildContext context, {
  required Future<void> Function() enableBackground,
  required Future<void> Function() requestExemption,
  required Future<void> Function() openSettings,
}) async {
  final l = AppL10n.of(context);
  final choice = await showDialog<_BackgroundChoice>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(l.networkBackgroundAllowTitle),
      content: Text(l.networkBackgroundOfferBody),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx, _BackgroundChoice.later),
          child: Text(l.networkBackgroundLater),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, _BackgroundChoice.never),
          child: Text(l.networkBackgroundNeverAsk),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, _BackgroundChoice.settings),
          child: Text(l.networkBackgroundOpenSettings),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, _BackgroundChoice.allow),
          child: Text(l.networkBackgroundAllowGrant),
        ),
      ],
    ),
  );
  if (!context.mounted) return;
  try {
    switch (choice) {
      case _BackgroundChoice.allow:
        // Persist and start while the Activity is still in front. Opening the
        // OS prompt first can background it before startForeground is allowed.
        await enableBackground();
        if (context.mounted) await requestExemption();
      case _BackgroundChoice.never:
        await suppressBackgroundOffer();
      case _BackgroundChoice.settings:
        await openSettings();
      case _BackgroundChoice.later:
      case null:
        break;
    }
  } catch (_) {
    // Platform exceptions can contain private paths; show only a fixed message.
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l.networkBackgroundSetupFailed)));
    }
  }
}
