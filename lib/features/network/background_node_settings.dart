import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../state/background_node_controller.dart';
import 'background_permission_offer.dart';

class BackgroundNodeSettings extends ConsumerStatefulWidget {
  const BackgroundNodeSettings({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.showPermissionDetails = false,
  });

  final IconData icon;
  final Widget title;
  final Widget? subtitle;
  final bool showPermissionDetails;

  @override
  ConsumerState<BackgroundNodeSettings> createState() =>
      _BackgroundNodeSettingsState();
}

class _BackgroundNodeSettingsState
    extends ConsumerState<BackgroundNodeSettings> {
  int _choice = 0;

  Future<void> _setEnabled(bool enabled) async {
    final choice = ++_choice;
    bool current() =>
        choice == _choice &&
        ModalRoute.isCurrentOf(context) != false &&
        ref.read(backgroundNodeProvider) == enabled;
    try {
      await ref.read(backgroundNodeProvider.notifier).set(enabled);
    } catch (error) {
      if (!mounted || !current()) return;
      final l = AppL10n.of(context);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(error is BackgroundPreferenceWriteFailed
              ? l.networkBackgroundPreferenceNotSaved
              : l.networkBackgroundServiceChangeFailed),
        ),
      );
      return;
    }
    if (!enabled || !mounted || !current()) return;
    if (widget.showPermissionDetails) {
      await _showPermissionDetails(
        context,
        onlyIfMissing: true,
        stillCurrent: current,
      );
    } else {
      await requestBackgroundExemption(context, stillCurrent: current);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = ref.watch(backgroundNodeProvider);
    return Column(
      children: [
        SwitchListTile(
          secondary: Icon(widget.icon),
          title: widget.title,
          subtitle: widget.subtitle,
          isThreeLine: widget.subtitle != null,
          value: enabled,
          onChanged: _setEnabled,
        ),
        if (enabled && widget.showPermissionDetails)
          const _BackgroundPermissionTile(),
        if (enabled && widget.showPermissionDetails)
          const _BackgroundHealthTile(),
      ],
    );
  }
}

/// The choice can remain enabled after Android refuses or stops the service.
class _BackgroundHealthTile extends ConsumerStatefulWidget {
  const _BackgroundHealthTile();
  @override
  ConsumerState<_BackgroundHealthTile> createState() =>
      _BackgroundHealthTileState();
}

class _BackgroundHealthTileState extends ConsumerState<_BackgroundHealthTile> {
  late Future<BackgroundNodeHealth> _health;
  late AppLifecycleListener _lifecycle;
  @override
  void initState() {
    super.initState();
    _health = ref.read(backgroundNodeHealthProbeProvider)();
    _lifecycle = AppLifecycleListener(onResume: _refresh);
  }

  void _refresh() {
    if (mounted) {
      final health = ref.read(backgroundNodeHealthProbeProvider)();
      setState(() {
        _health = health;
      });
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return FutureBuilder<BackgroundNodeHealth>(
      future: _health,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done ||
            snapshot.data == BackgroundNodeHealth.running) {
          return const SizedBox.shrink();
        }
        final message = switch (snapshot.data) {
          BackgroundNodeHealth.inactive => l.networkBackgroundServiceInactive,
          BackgroundNodeHealth.restricted =>
            l.networkBackgroundSystemRestricted,
          _ => l.networkBackgroundServiceUnknown,
        };
        return ListTile(
          leading: Icon(
            Icons.warning_amber_rounded,
            color: Theme.of(context).colorScheme.error,
          ),
          title: Text(message),
          trailing: IconButton(
            icon: const Icon(Icons.refresh),
            onPressed: _refresh,
          ),
        );
      },
    );
  }
}

class _BackgroundPermissionTile extends StatefulWidget {
  const _BackgroundPermissionTile();

  @override
  State<_BackgroundPermissionTile> createState() =>
      _BackgroundPermissionTileState();
}

class _BackgroundPermissionTileState extends State<_BackgroundPermissionTile> {
  late Future<bool?> _status;
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _status = backgroundExemptionStatus();
    _lifecycle = AppLifecycleListener(
      onResume: () {
        final status = backgroundExemptionStatus();
        setState(() {
          _status = status;
        });
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return FutureBuilder<bool?>(
      future: _status,
      builder: (context, snapshot) {
        final checked = snapshot.connectionState == ConnectionState.done;
        final exempt = checked ? snapshot.data : null;
        return ListTile(
          leading: Icon(
            exempt == false ? Icons.warning_amber_rounded : Icons.info_outline,
            color: exempt == false ? Theme.of(context).colorScheme.error : null,
          ),
          title: Text(l.networkBackgroundAllowTitle),
          subtitle: checked
              ? Text(switch (exempt) {
                  true => l.networkBackgroundPermissionGranted,
                  false => l.networkBackgroundAllowBody,
                  null => l.networkBackgroundPermissionUnknown,
                })
              : null,
          onTap: () => _showPermissionDetails(context),
        );
      },
    );
  }
}

enum _PermissionAction { settings, request }

Future<void> _showPermissionDetails(
  BuildContext context, {
  bool onlyIfMissing = false,
  bool Function()? stillCurrent,
}) async {
  if (onlyIfMissing && await backgroundExemptionStatus() == true) return;
  if (!context.mounted || stillCurrent?.call() == false) return;
  final l = AppL10n.of(context);
  final action = await showDialog<_PermissionAction>(
    context: context,
    builder: (dialog) => AlertDialog(
      title: Text(l.networkBackgroundAllowTitle),
      content: Text(l.networkBackgroundAllowBody),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(dialog),
          child: Text(l.networkBackgroundLater),
        ),
        TextButton(
          onPressed: () => Navigator.pop(dialog, _PermissionAction.settings),
          child: Text(l.networkBackgroundOpenSettings),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(dialog, _PermissionAction.request),
          child: Text(l.networkBackgroundAllowGrant),
        ),
      ],
    ),
  );
  if (!context.mounted || stillCurrent?.call() == false) return;
  switch (action) {
    case _PermissionAction.settings:
      await openBackgroundSettings(context);
    case _PermissionAction.request:
      await requestBackgroundExemption(context, stillCurrent: stillCurrent);
    case null:
      break;
  }
}
