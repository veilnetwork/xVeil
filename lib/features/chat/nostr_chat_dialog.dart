import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/clipboard_secret.dart';
import '../../core/ids.dart';
import '../../l10n/app_localizations.dart';
import '../../state/identity_guard.dart';
import '../../state/nostr_chat.dart';
import '../../state/volunteer_session.dart';
import '../../data/node/volunteer_offer.dart';
import '../../data/transport/bootstrap_invite.dart';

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
  final session = ref.read(volunteerSessionProvider);
  await showDialog<void>(
    context: context,
    builder: (_) => _Dialog(
      chats,
      peer,
      session,
      () => context.mounted && ref.holdsIdentity(lease),
    ),
  );
}

class _Dialog extends StatefulWidget {
  const _Dialog(this.chats, this.peer, this.session, this.current);
  final VolunteerSession? session;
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
  late bool groups = existing?.groups ?? false;
  late bool endpoints = existing?.endpoints ?? false;
  bool saving = false;
  String? notice;
  ({VolunteerOffer offer, BootstrapInvite target})? found;
  Timer? expiry;
  late final route = widget.chats.volunteerRoute(widget.peer);
  bool current() =>
      mounted &&
      (ModalRoute.of(context)?.isCurrent ?? false) &&
      widget.current() &&
      route != null &&
      widget.chats.volunteerRoute(widget.peer) == route &&
      existing != null &&
      code.text == existing!.code &&
      urls.text == existing!.urls &&
      alongsideRelays == existing!.alongsideRelays &&
      groups == existing!.groups &&
      endpoints == existing!.endpoints;

  Future<void> runOffer(
    Future<String> Function(VolunteerSession, AppL10n) action,
  ) async {
    if (saving || !current()) return;
    final l = AppL10n.of(context);
    expiry?.cancel();
    setState(() {
      saving = true;
      notice = null;
      found = null;
    });
    String result;
    try {
      result = await action(widget.session!, l);
    } catch (_) {
      result = l.volFailed;
    }
    if (mounted) {
      setState(() {
        saving = false;
        notice = current() ? result : l.volFailed;
      });
    }
  }

  Future<String> find(VolunteerSession session, AppL10n l) async {
    final offer = await route!.findOffer(current);
    if (!current() || offer == null) return l.volNone;
    final target = parseVolunteer(offer.uri);
    if (target == null || !offer.current) return l.volNone;
    found = (offer: offer, target: target);
    expiry = Timer(
      DateTime.fromMillisecondsSinceEpoch(
        offer.expires * 1000,
      ).difference(DateTime.now()),
      () {
        if (mounted) {
          setState(() {
            found = null;
            notice = l.volNone;
          });
        }
      },
    );
    return l.volCheck;
  }

  Future<String> share(VolunteerSession session, AppL10n l) async {
    final original = session.invite;
    final offer = await session.reachableOffer(widget.chats.deviceId);
    if (offer == null || original != session.invite || !current()) {
      return l.volUnreachable;
    }
    final count = await route!.shareOffer(
      offer,
      () => current() && session.canShare(offer),
    );
    return count > 0 ? l.volSent : l.volFailed;
  }

  @override
  void dispose() {
    expiry?.cancel();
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
              groups: groups,
              endpoints: endpoints,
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
            enabled: !saving,
            onChanged: (_) => setState(() {}),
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
            enabled: !saving,
            onChanged: (_) => setState(() {}),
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
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: groups,
            title: Text(l.nostrChatGroups),
            subtitle: Text(l.nostrChatGroupsHelp),
            onChanged: saving
                ? null
                : (value) => setState(() => groups = value == true),
          ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: endpoints,
            title: Text(l.nostrChatEndpoints),
            subtitle: Text(l.nostrChatEndpointsHelp),
            onChanged: saving
                ? null
                : (value) => setState(() => endpoints = value == true),
          ),
          if (widget.session != null && current()) ...[
            const Divider(),
            Text(l.volTitle, style: Theme.of(context).textTheme.titleMedium),
            OutlinedButton(
              onPressed: saving ? null : () => runOffer(find),
              child: Text(l.volFind),
            ),
            if (widget.session!.invite case final invite?) ...[
              Text(l.volDisclosure),
              SelectableText(invite.transport!),
              OutlinedButton(
                onPressed: saving
                    ? null
                    : () => widget.session!.invite == invite
                          ? runOffer(share)
                          : setState(() {
                              notice = l.volUnreachable;
                            }),
                child: Text(l.volSend),
              ),
            ],
            if (found case (:final offer, :final target)) ...[
              SelectableText('${target.transport}\n${target.nodeId.hex}'),
              Text(l.volCheck),
              FilledButton(
                onPressed: saving
                    ? null
                    : () => runOffer(
                        (session, l) async => !offer.current
                            ? l.volNone
                            : await session.joinOffer(offer)
                            ? l.volConnected
                            : l.volPending,
                      ),
                child: Text(l.volJoin),
              ),
            ],
            if (saving) const LinearProgressIndicator(),
          ],
          if (notice != null && found == null) Text(notice!),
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
