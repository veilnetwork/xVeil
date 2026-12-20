import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/clipboard_secret.dart';
import '../../core/ids.dart';
import '../../l10n/app_localizations.dart';
import '../../state/identity_guard.dart';
import '../../state/nostr_chat.dart';

Future<void> showNostrChatDialog(
  BuildContext context,
  WidgetRef ref,
  NodeId peer,
  NostrChats chats,
) async {
  final lease = ref.leaseIdentity();
  final ready = await chats.ready;
  if (!context.mounted || !ref.holdsIdentity(lease)) return;
  if (!ready) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(AppL10n.of(context).nostrChatError)));
    return;
  }
  await showDialog<void>(
    context: context,
    builder: (_) =>
        _Dialog(chats, peer, () => context.mounted && ref.holdsIdentity(lease)),
  );
}

class _Dialog extends StatefulWidget {
  const _Dialog(this.chats, this.peer, this.current);
  final NostrChats chats;
  final NodeId peer;
  final bool Function() current;
  @override
  State<_Dialog> createState() => _DialogState();
}

class _DialogState extends State<_Dialog> {
  late final existing = widget.chats.settings(widget.peer);
  late final code = TextEditingController(text: existing?.code);
  late final urls = TextEditingController(text: existing?.urls);
  late bool alongsideRelays = existing?.alongsideRelays ?? false;
  bool saving = false;
  String? notice;

  @override
  void dispose() {
    code.dispose();
    urls.dispose();
    super.dispose();
  }

  Future<void> save({bool remove = false}) async {
    if (!widget.current()) return;
    setState(() => saving = true);
    final result = await widget.chats.save(
      widget.peer,
      remove
          ? null
          : (
              code: code.text.trim(),
              urls: urls.text.trim(),
              alongsideRelays: alongsideRelays,
            ),
    );
    if (!mounted) return;
    if (result || !widget.current()) {
      if (result &&
          !remove &&
          widget.current() &&
          !widget.chats.hasCheckpoint(widget.peer)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppL10n.of(context).nostrChatNoCache)),
        );
      }
      Navigator.pop(context);
    } else {
      setState(() {
        saving = false;
        notice = AppL10n.of(context).nostrChatError;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return AlertDialog(
      title: Text(l.nostrChatTitle),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l.nostrChatHelp),
          const SizedBox(height: 12),
          Text(l.nostrChatPrivacy),
          if (existing != null && !widget.chats.hasCheckpoint(widget.peer))
            Text(l.nostrChatNoCache),
          TextField(
            controller: code,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: l.nostrChatCode,
              suffixIcon: IconButton(
                icon: const Icon(Icons.copy),
                tooltip: l.actionCopy,
                onPressed: () async {
                  if (!widget.current() || code.text.isEmpty) return;
                  try {
                    await Clipboard.setData(ClipboardData(text: code.text));
                    unawaited(clearClipboardLater());
                    if (mounted) {
                      setState(
                        () => notice = l.devicesCodeCopiedClears(
                          kClipboardSecretLifetime.inSeconds,
                        ),
                      );
                    }
                  } catch (_) {
                    if (mounted) {
                      setState(() => notice = l.clipboardCopyUnconfirmed);
                    }
                  }
                },
              ),
            ),
          ),
          TextButton(
            onPressed: saving
                ? null
                : () {
                    if (widget.current()) {
                      code.text = NostrChatCode.create(
                        widget.chats.me,
                        widget.peer,
                      );
                    }
                  },
            child: Text(l.nostrChatCreate),
          ),
          TextField(
            controller: urls,
            minLines: 2,
            maxLines: 4,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(hintText: l.nostrChatRelays),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: alongsideRelays,
            title: Text(l.nostrChatAlongside),
            subtitle: Text(l.nostrChatAlongsideHelp),
            onChanged: saving
                ? null
                : (value) => setState(() => alongsideRelays = value == true),
          ),
          if (notice != null) Text(notice!),
        ],
      ),
      actions: [
        if (existing != null)
          TextButton(
            onPressed: saving ? null : () => save(remove: true),
            child: Text(l.actionRemove),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: saving ? null : () => save(),
          child: Text(l.actionSave),
        ),
      ],
    );
  }
}
