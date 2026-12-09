import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/node/rendezvous_settings.dart';
import '../../l10n/app_localizations.dart';
import '../../state/app_controller.dart';
import '../../state/providers.dart';

class RendezvousSettingsTile extends ConsumerStatefulWidget {
  const RendezvousSettingsTile({super.key});

  @override
  ConsumerState<RendezvousSettingsTile> createState() =>
      _RendezvousSettingsTileState();
}

class _RendezvousSettingsTileState
    extends ConsumerState<RendezvousSettingsTile> {
  RendezvousSettings? _settings;
  int _generation = 0;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_read());
  }

  Future<void> _read() async {
    final generation = ++_generation;
    final storage = ref.read(storageProvider);
    final settings = await rendezvousSettingsInSpace(storage);
    if (!mounted ||
        generation != _generation ||
        !identical(storage, ref.read(storageProvider))) {
      return;
    }
    setState(() {
      _settings = settings;
      _loading = false;
    });
  }

  void _changedIdentity() {
    setState(() {
      _settings = null;
      _loading = true;
    });
    unawaited(_read());
  }

  Future<void> _edit() async {
    final before = _settings;
    if (before == null || _busy) return;
    final controller = ref.read(appControllerProvider.notifier);
    final lease = controller.leaseIdentity();
    final generation = _generation;
    final storage = ref.read(storageProvider);
    bool current() =>
        mounted &&
        generation == _generation &&
        identical(storage, ref.read(storageProvider)) &&
        controller.holdsIdentity(lease);
    setState(() => _busy = true);
    try {
      final choice = await showDialog<RendezvousSettings>(
        context: context,
        builder: (_) => _RendezvousDialog(initial: before),
      );
      if (!current() || choice == null) return;
      final saved = await setRendezvousSettingsInSpace(storage, choice);
      if (!mounted || !current()) return;
      if (saved) {
        setState(() => _settings = choice);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppL10n.of(context).rendezvousSaveFailed)),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(storageProvider, (before, after) {
      if (!identical(before, after)) _changedIdentity();
    });
    ref.listen(sessionWorkIdentityProvider, (before, after) {
      if (before != after) _changedIdentity();
    });
    final l = AppL10n.of(context);
    final settings = _settings;
    if (_loading || !ref.watch(storageProvider).isOpen) {
      return const SizedBox.shrink();
    }
    return ListTile(
      key: const ValueKey('rendezvous-settings'),
      leading: const Icon(Icons.hub_outlined),
      title: Text(l.rendezvousTitle),
      subtitle: Text(
        settings == null
            ? l.rendezvousReadFailed
            : '${settings.effectiveName}\n'
                  '${settings.key.isEmpty ? l.rendezvousKeyEmpty : l.rendezvousKeySet}\n'
                  '${l.routeAppliesNextStart}',
      ),
      isThreeLine: settings != null,
      trailing: const Icon(Icons.chevron_right),
      onTap: _busy || settings == null ? null : _edit,
    );
  }
}

class _RendezvousDialog extends StatefulWidget {
  const _RendezvousDialog({required this.initial});
  final RendezvousSettings initial;

  @override
  State<_RendezvousDialog> createState() => _RendezvousDialogState();
}

class _RendezvousDialogState extends State<_RendezvousDialog> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.initial.name);
  late final _key = TextEditingController(text: widget.initial.key);

  @override
  void dispose() {
    _name.dispose();
    _key.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return AlertDialog(
      title: Text(l.rendezvousTitle),
      scrollable: true,
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l.rendezvousExplain),
            const SizedBox(height: 12),
            TextFormField(
              key: const ValueKey('rendezvous-name'),
              controller: _name,
              decoration: InputDecoration(
                labelText: l.rendezvousName,
                hintText: defaultRendezvousNetwork,
                helperText: l.rendezvousNameHint,
                helperMaxLines: 2,
                errorMaxLines: 4,
              ),
              autocorrect: false,
              validator: (value) =>
                  RendezvousSettings(name: value ?? '').validName
                  ? null
                  : l.rendezvousInvalidName,
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: const ValueKey('rendezvous-key'),
              controller: _key,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: l.rendezvousKey,
                helperText: l.rendezvousKeyHint,
                helperMaxLines: 2,
                errorMaxLines: 3,
              ),
              validator: (value) =>
                  RendezvousSettings(key: value ?? '').validKey
                  ? null
                  : l.rendezvousInvalidKey,
            ),
            const SizedBox(height: 12),
            Text(l.routeAppliesNextStart),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: () {
            if (_form.currentState!.validate()) {
              Navigator.of(
                context,
              ).pop(RendezvousSettings(name: _name.text, key: _key.text));
            }
          },
          child: Text(l.actionSave),
        ),
      ],
    );
  }
}
