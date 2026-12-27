import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/node/embedded_yggdrasil.dart';
import '../../data/node/yggdrasil.dart';
import '../../data/node/yggdrasil_peers.dart';
import '../../domain/p2p_policy.dart';
import '../../l10n/app_localizations.dart';
import '../../state/p2p_policy_controller.dart';
import '../../state/providers.dart' show realStackProvider, storageProvider;

final _systemReady = FutureProvider.autoDispose<bool>((ref) async {
  final stack = ref.watch(realStackProvider);
  final listener = stack?.yggdrasilListener;
  if (stack?.embeddedYggdrasil != null || listener == null) return false;
  // Toggling the system tunnel need not change the default network.
  final refresh = Timer(const Duration(seconds: 5), ref.invalidateSelf);
  ref.onDispose(refresh.cancel);
  return listener.hasLocalAddress();
});

final _mode =
    FutureProvider.autoDispose<
      ({
        bool enabled,
        bool embedded,
        bool choice,
        bool missing,
        MeshChoice? neighbours,
      })
    >((ref) async {
      final storage = ref.watch(storageProvider);
      final mode = await EmbeddedYggdrasil.readMode(storage);
      MeshChoice? neighbours;
      if (mode.embedded && EmbeddedYggdrasil.automatic) {
        try {
          neighbours = (await MeshPreferences.read(storage)).choice;
        } on FormatException {
          // Keep the editor available to repair a malformed preference.
        }
      }
      return (
        neighbours: neighbours,
        enabled: await storage.getSetting(yggdrasilSetting) == '1',
        embedded: mode.embedded,
        choice: mode.choice,
        missing:
            mode.embedded && await EmbeddedYggdrasil.bundledWorker() == null,
      );
    });

class YggdrasilSettings extends ConsumerStatefulWidget {
  const YggdrasilSettings({super.key});

  @override
  ConsumerState<YggdrasilSettings> createState() => _YggdrasilSettingsState();
}

class _YggdrasilSettingsState extends ConsumerState<YggdrasilSettings> {
  bool saving = false;

  Future<void> _save(String key, bool value) async {
    final storage = ref.read(storageProvider);
    final stack = ref.read(realStackProvider);
    final mesh = stack?.embeddedYggdrasil;
    final stop = key == yggdrasilSystemOnlySetting || !value;
    if (stop) stack?.yggdrasilListener?.revoke();
    setState(() => saving = true);
    try {
      if (key == yggdrasilSetting &&
          value &&
          ref.read(_mode).asData?.value.embedded == true) {
        // Remember the choice even if a later build lacks the helper and
        // this profile has never generated a mesh identity.
        await storage.putSetting(yggdrasilSystemOnlySetting, '0');
      }
      await Future.wait([
        storage.putSetting(key, value ? '1' : '0'),
        if (mesh != null && stop) mesh.close(),
      ]);
    } catch (_) {
      if (mounted && identical(storage, ref.read(storageProvider))) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppL10n.of(context).yggdrasilError)),
        );
      }
    } finally {
      if (mounted) {
        ref.invalidate(_mode);
        setState(() => saving = false);
      }
    }
  }

  Future<void> _editNeighbours() async {
    final storage = ref.read(storageProvider);
    setState(() => saving = true);
    try {
      MeshPreferences? current;
      try {
        current = await MeshPreferences.read(storage);
      } on FormatException {
        current = MeshPreferences(MeshChoice.custom, []);
      }
      if (!mounted || !identical(storage, ref.read(storageProvider))) return;
      final next = await showDialog<MeshPreferences>(
        context: context,
        builder: (_) => MeshEditor(current!),
      );
      if (next == null ||
          !mounted ||
          !identical(storage, ref.read(storageProvider))) {
        return;
      }
      final stack = ref.read(realStackProvider);
      stack?.yggdrasilListener?.revoke();
      await stack?.embeddedYggdrasil?.close();
      await storage.putSetting(meshPreferencesKey, next.encoded);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppL10n.of(context).yggdrasilError)),
        );
      }
    } finally {
      if (mounted) {
        ref.invalidate(_mode);
        setState(() => saving = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final state = ref.watch(_mode);
    final mode = state.asData?.value;
    final embedded = mode?.embedded ?? true;
    final missing = mode?.missing ?? true;
    final stack = ref.watch(realStackProvider);
    final mesh = stack?.embeddedYggdrasil;
    final denied = ref.watch(p2pPolicyProvider) == P2PGlobalPolicy.denied;
    final enabled = mode?.enabled == true;
    final systemReady =
        enabled &&
        !embedded &&
        !denied &&
        stack?.yggdrasilListener?.canAdvertise == true &&
        ref.watch(_systemReady).value == true;
    final hint = switch ((embedded, missing)) {
      (true, true) => l.yggdrasilEmbeddedMissing,
      (true, false) => l.yggdrasilEmbeddedHint,
      _ => l.yggdrasilHint,
    };
    return Column(
      children: [
        SwitchListTile(
          title: const Text('Yggdrasil'),
          subtitle: state.hasError
              ? Text(l.yggdrasilError)
              : enabled && denied
              ? Text(l.yggdrasilP2PDenied)
              : enabled && !embedded
              ? Text(
                  systemReady
                      ? l.yggdrasilSystemReady
                      : l.yggdrasilSystemUnavailable,
                )
              : enabled && !missing
              ? StreamBuilder<bool>(
                  stream: mesh?.connectivity,
                  builder: (context, _) {
                    final status = mesh == null || !mesh.running
                        ? l.yggdrasilStopped
                        : mesh.listener.canAdvertise
                        ? l.yggdrasilConnected
                        : l.yggdrasilWaiting;
                    return Text('$status\n$hint');
                  },
                )
              : Text(hint),
          value: mode?.enabled ?? false,
          onChanged: saving || mode == null || (missing && !mode.enabled)
              ? null
              : (value) => _save(yggdrasilSetting, value),
        ),
        if (mesh == null && stack?.yggdrasilListener?.canAdvertise == false)
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: Text(l.yggdrasilSystemRestart),
          ),
        if (mode != null && embedded && EmbeddedYggdrasil.automatic)
          ListTile(
            title: Text(l.meshNeighbours),
            subtitle: Text(switch (mode.neighbours) {
              MeshChoice.custom => '${l.meshOnly}\n${l.meshPrivate}',
              MeshChoice.mixed => '${l.meshMixed}\n${l.meshDisclosure}',
              MeshChoice.automatic => '${l.meshAutomatic}\n${l.meshDisclosure}',
              null => l.meshInvalid,
            }),
            trailing: const Icon(Icons.chevron_right),
            onTap: saving ? null : _editNeighbours,
          ),
        if (mode != null && mode.choice)
          SwitchListTile(
            title: Text(l.yggdrasilSystemOnly),
            value: !embedded,
            onChanged: saving
                ? null
                : (value) => _save(yggdrasilSystemOnlySetting, value),
          ),
      ],
    );
  }
}

class MeshEditor extends StatefulWidget {
  const MeshEditor(this.initial, {super.key});
  final MeshPreferences initial;
  @override
  State<MeshEditor> createState() => _MeshEditorState();
}

class _MeshEditorState extends State<MeshEditor> {
  late MeshChoice choice = widget.initial.choice;
  late final controller = TextEditingController(text: widget.initial.text);
  bool invalid = false;
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return AlertDialog(
      scrollable: true,
      title: Text(l.meshNeighbours),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DropdownButton<MeshChoice>(
              isExpanded: true,
              value: choice,
              items: [
                DropdownMenuItem(
                  value: MeshChoice.automatic,
                  child: Text(l.meshAutomatic),
                ),
                DropdownMenuItem(
                  value: MeshChoice.custom,
                  child: Text(l.meshOnly),
                ),
                DropdownMenuItem(
                  value: MeshChoice.mixed,
                  child: Text(l.meshMixed),
                ),
              ],
              onChanged: (v) => setState(() {
                choice = v!;
                invalid = false;
              }),
            ),
            const SizedBox(height: 8),
            Text(
              choice == MeshChoice.custom ? l.meshPrivate : l.meshDisclosure,
            ),
            if (choice != MeshChoice.automatic) ...[
              const SizedBox(height: 12),
              Text(l.meshAddress),
              TextField(
                controller: controller,
                minLines: 3,
                maxLines: 7,
                autocorrect: false,
                enableSuggestions: false,
                keyboardType: TextInputType.multiline,
                decoration: InputDecoration(
                  errorText: invalid ? l.meshInvalid : null,
                  errorMaxLines: 3,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: () {
            try {
              final value = MeshPreferences.parse(
                choice,
                choice == MeshChoice.automatic
                    ? widget.initial.text
                    : controller.text,
              );
              Navigator.pop(context, value);
            } on FormatException {
              setState(() => invalid = true);
            }
          },
          child: Text(l.actionSave),
        ),
      ],
    );
  }
}
