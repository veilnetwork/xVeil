import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../contacts/qr_scan_screen.dart';
import '../../core/secure_screen.dart';
import '../../data/transport/nostr_device_code.dart';
import '../../core/clipboard_secret.dart';
import '../../core/ids.dart';
import '../../l10n/app_localizations.dart';
import '../../state/identity_guard.dart';
import '../../state/nostr_chat.dart';
import '../../state/p2p_endpoint_service.dart';
import '../../state/volunteer_session.dart';
import '../../data/node/volunteer_offer.dart';
import '../../data/transport/bootstrap_invite.dart';

Future<void> showNostrChatDialog(
  BuildContext context,
  WidgetRef ref,
  NodeId peer,
  NostrChats chats, {
  bool device = false,
}) async {
  final lease = ref.leaseIdentity();
  final ready = await chats.ready;
  if (!context.mounted || !ref.holdsIdentity(lease)) return;
  if (!ready) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(AppL10n.of(context).nostrChatError)));
    return;
  }
  final paired = chats.isDeviceRoute(peer);
  if (device && !paired && chats.settings(peer) != null) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(AppL10n.of(context).nostrDeviceConflict)),
    );
    return;
  }
  final deviceMode = device || paired;
  final dialog = _Dialog(
    chats,
    peer,
    deviceMode ? null : ref.read(volunteerSessionProvider),
    () => context.mounted && ref.holdsIdentity(lease),
    deviceMode,
  );
  final share = await showDialog<bool>(
    context: context,
    builder: (_) => deviceMode ? SecureScreenGuard(child: dialog) : dialog,
  );
  if (share == true &&
      context.mounted &&
      ref.holdsIdentity(lease) &&
      ref.read(nostrChatsProvider) == chats) {
    unawaited(
      ref
          .read(p2pEndpointServiceProvider)
          ?.maybeShare(peer, force: true, requestReshare: true),
    );
  }
}

class _Dialog extends StatefulWidget {
  const _Dialog(this.chats, this.peer, this.session, this.current, this.device);
  final bool device;
  final VolunteerSession? session;
  final NostrChats chats;
  final NodeId peer;
  final bool Function() current;
  @override
  State<_Dialog> createState() => _DialogState();
}

class _DialogState extends State<_Dialog> {
  late final existing = widget.chats.settings(widget.peer);
  late final code = TextEditingController(
    text: widget.device && existing?.code.startsWith('xvd1.') != true
        ? null
        : existing?.code,
  );
  bool showQr = false;
  bool get validDeviceCode {
    try {
      NostrDeviceCode.parse(
        code.text.trim(),
        widget.chats.me,
        widget.chats.deviceId,
        widget.peer,
      );
      return true;
    } on FormatException {
      return false;
    }
  }

  Future<void> scan() async {
    if (!widget.current()) return;
    final value = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScanScreen(nostrDevice: true)),
    );
    if (!mounted || !widget.current() || value == null) return;
    setState(() {
      code.text = value;
      showQr = false;
      notice = validDeviceCode ? null : AppL10n.of(context).nostrChatError;
    });
  }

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
    final config = (
      code: code.text.trim(),
      urls: urls.text.trim(),
      alongsideRelays: alongsideRelays,
      groups: !widget.device && groups,
      endpoints: widget.device || endpoints,
    );
    final result = widget.device && !remove
        ? await widget.chats.saveDevice(widget.peer, config)
        : await widget.chats.save(widget.peer, remove ? null : config);
    if (!mounted) return;
    if (result || !widget.current()) {
      if (result &&
          !remove &&
          !widget.device &&
          widget.current() &&
          !widget.chats.hasCheckpoint(widget.peer)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(AppL10n.of(context).nostrChatNoCache)),
        );
      }
      Navigator.pop(context, result && widget.device && !remove);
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
      title: Text(
        widget.device
            ? '${l.nostrDeviceTitle} · ${widget.peer.short}'
            : l.nostrChatTitle,
      ),
      scrollable: true,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.device ? l.nostrDeviceHelp : l.nostrChatHelp),
          const SizedBox(height: 12),
          Text(widget.device ? l.nostrDevicePrivacy : l.nostrChatPrivacy),
          if (!widget.device &&
              existing != null &&
              !widget.chats.hasCheckpoint(widget.peer))
            Text(l.nostrChatNoCache),
          TextField(
            controller: code,
            obscureText: widget.device,
            enableIMEPersonalizedLearning: !widget.device,
            enabled: !saving,
            onChanged: (_) => setState(() => showQr = false),
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: widget.device ? l.nostrDeviceCode : l.nostrChatCode,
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
                      setState(() {
                        showQr = false;
                        code.text = widget.device
                            ? NostrDeviceCode.create(
                                widget.chats.me,
                                widget.chats.deviceId,
                                widget.peer,
                              )
                            : NostrChatCode.create(
                                widget.chats.me,
                                widget.peer,
                              );
                      });
                    }
                  },
            child: Text(l.nostrChatCreate),
          ),
          if (widget.device) ...[
            Wrap(
              children: [
                if (validDeviceCode)
                  IconButton(
                    icon: const Icon(Icons.qr_code),
                    tooltip: l.nostrDeviceCode,
                    onPressed: saving
                        ? null
                        : () {
                            if (widget.current()) {
                              setState(() => showQr = !showQr);
                            }
                          },
                  ),
                if (defaultTargetPlatform == TargetPlatform.android ||
                    defaultTargetPlatform == TargetPlatform.iOS)
                  IconButton(
                    icon: const Icon(Icons.qr_code_scanner),
                    tooltip: l.inviteScanTooltip,
                    onPressed: saving ? null : scan,
                  ),
              ],
            ),
            if (showQr && validDeviceCode && widget.current())
              Center(
                child: SizedBox.square(
                  dimension: 252,
                  child: QrImageView(
                    data: code.text.trim(),
                    backgroundColor: Colors.white,
                  ),
                ),
              ),
          ],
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
            subtitle: widget.device ? null : Text(l.nostrChatAlongsideHelp),
            onChanged: saving
                ? null
                : (value) => setState(() => alongsideRelays = value == true),
          ),
          if (!widget.device) ...[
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
          ],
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
          onPressed: saving || (widget.device && !validDeviceCode)
              ? null
              : () => save(),
          child: Text(widget.device ? l.nostrDeviceAllow : l.actionSave),
        ),
      ],
    );
  }
}
