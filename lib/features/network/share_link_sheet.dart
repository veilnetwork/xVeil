import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../common/safe_modal_sheet.dart';
import '../../domain/chat.dart';
import '../../l10n/app_localizations.dart';
import '../common/shown_cause.dart';
import '../../state/messaging_providers.dart';
import '../../state/app_controller.dart';
import '../../state/identity_guard.dart';

/// Hand a link to somebody: the link, a QR of it, and the contact list.
///
/// The server half of sharing a proxy is the allowlist — the operator admits a
/// node id and that node may route through the exit. This is the other half,
/// and without it the only way to tell someone WHICH node to point at was to
/// read sixty-four hex characters out over another channel.
///
/// The link carries the node id and a name and nothing else: no identity of the
/// sharer, no credentials, nothing dialable.
class ShareLinkSheet extends ConsumerStatefulWidget {
  const ShareLinkSheet({
    super.key,
    required this.title,
    required this.hint,
    required this.uri,
  });

  /// What is being handed over, named.
  final String title;

  /// What the recipient should know before they act on it. Different per link:
  /// an exit says admission is decided on the server, an entry point says what
  /// it does and does not carry.
  final String hint;

  /// The link itself. Built by the caller so this widget never has to know
  /// which kind it is showing.
  final String uri;

  @override
  ConsumerState<ShareLinkSheet> createState() => _ShareLinkSheetState();
}

class _ShareLinkSheetState extends ConsumerState<ShareLinkSheet> {
  /// Anything this sheet has to SAY, said inside the sheet.
  ///
  /// A snackbar from here is posted to the ScaffoldMessenger under the modal
  /// route, so the sheet covers it: measured on a phone, pressing "send to a
  /// contact" with no contacts produced nothing visible at all. A button that
  /// answers in a place the person cannot see has not answered.
  String? _notice;
  bool _busy = false;
  late final IdentityLease _lease;

  @override
  void initState() {
    super.initState();
    _lease = ref.leaseIdentity();
  }

  bool get _current => mounted && ref.holdsIdentity(_lease);

  void _dismissObsolete(BuildContext routeContext) {
    final route = ModalRoute.of(routeContext);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!routeContext.mounted || _current || route?.isActive != true) return;
      Navigator.of(routeContext).removeRoute(route!);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    ref.watch(appControllerProvider);
    if (!_current) {
      _dismissObsolete(context);
      return const SizedBox.shrink();
    }
    // Keep the contacts stream active even when the chat list is not mounted.
    ref.watch(conversationsProvider);
    final uri = widget.uri;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            // Admission is a SEPARATE decision on the server. Sending the link
            // to someone who is not on the allowlist gives them something that
            // will refuse them, so say so where the link is handed over.
            Text(widget.hint),
            const SizedBox(height: 12),
            Center(
              child: Container(
                color: Colors.white,
                padding: const EdgeInsets.all(8),
                child: QrImageView(data: uri, size: 180),
              ),
            ),
            const SizedBox(height: 12),
            SelectableText(
              uri,
              maxLines: 3,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
            ),
            const SizedBox(height: 12),
            if (_notice != null) ...[
              Text(
                _notice!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              const SizedBox(height: 8),
            ],
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _busy
                        ? null
                        : () async {
                            if (!_current) return;
                            try {
                              await Clipboard.setData(ClipboardData(text: uri));
                            } catch (e) {
                              if (_current) {
                                setState(
                                  () => _notice = shownCause(
                                    e,
                                    kind: 'link-copy',
                                  ),
                                );
                              }
                              return;
                            }
                            if (!context.mounted || !_current) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text(l.chatLinkCopied)),
                            );
                          },
                    icon: const Icon(Icons.copy),
                    label: Text(l.linkCopy),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _busy ? null : () => _sendToContact(uri),
                    icon: const Icon(Icons.send),
                    label: Text(l.oproxyShareSend),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _sendToContact(String uri) async {
    if (!_current || _busy) return;
    setState(() {
      _notice = null;
      _busy = true;
    });
    try {
      await _chooseAndSend(uri);
    } finally {
      if (_current) setState(() => _busy = false);
    }
  }

  Future<void> _chooseAndSend(String uri) async {
    final l = AppL10n.of(context);
    try {
      await ref
          .read(conversationsProvider.future)
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      if (_current) setState(() => _notice = l.errorLoadFailed);
      return;
    }
    if (!mounted || !_current) return;
    final registry = ref.read(conversationsProvider);
    if (registry.isLoading || registry.hasError || registry.asData == null) {
      setState(() => _notice = l.errorLoadFailed);
      return;
    }
    final conversations = registry.asData!.value;
    // ACCEPTED only, not merely "not blocked".
    //
    // `sendText` has a consent gate and returns silently for anything else, so
    // offering a pending contact meant choosing them, watching the sheet close,
    // and being told it was sent — when nothing had been (report16 XV-17).
    // Handing an exit to somebody who has been shut out is not a thing to do by
    // accident either, and this covers that too.
    final contacts = conversations
        .map((c) => c.peer)
        .where((c) => c.status == ContactStatus.accepted)
        .toList();
    if (contacts.isEmpty) {
      setState(() => _notice = l.oproxyShareNoContacts);
      return;
    }
    final chosen = await showAppModalBottomSheet<Contact>(
      context: context,
      isScrollControlled: true,
      builder: (sheet) => Consumer(
        builder: (sheet, pickerRef, _) {
          pickerRef.watch(appControllerProvider);
          pickerRef.watch(conversationsProvider);
          if (!_current) {
            _dismissObsolete(sheet);
            return const SizedBox.shrink();
          }
          return SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                ListTile(
                  title: Text(
                    l.oproxyShareSend,
                    style: Theme.of(sheet).textTheme.titleMedium,
                  ),
                ),
                for (final contact in contacts)
                  ListTile(
                    leading: const Icon(Icons.person_outline),
                    title: Text(
                      contact.name ?? contact.nodeId.hex.substring(0, 8),
                    ),
                    subtitle: Text(
                      contact.nodeId.hex,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                      ),
                    ),
                    onTap: () => Navigator.of(sheet).pop(contact),
                  ),
              ],
            ),
          );
        },
      ),
    );
    if (chosen == null || !_current) return;
    // Asked again, from the list as it stands NOW. The picker was built before
    // it was shown, and a contact can be un-accepted while it is open — after
    // which the send is a silent no-op and this would still say it went.
    final latest = ref.read(conversationsProvider);
    if (latest.isLoading || latest.hasError || latest.asData == null) {
      setState(() => _notice = l.errorLoadFailed);
      return;
    }
    final current = latest.asData!.value
        .map((c) => c.peer)
        .where((c) => c.nodeId == chosen.nodeId)
        .firstOrNull;
    if (current == null || current.status != ContactStatus.accepted) {
      setState(() => _notice = l.oproxyShareNotAccepted);
      return;
    }
    var stored = false;
    var sent = false;
    try {
      sent = await ref
          .read(messagingServiceProvider)
          .sendText(chosen.nodeId, uri, onStored: () => stored = true);
    } catch (error) {
      if (!_current) return;
      if (!stored) {
        setState(() => _notice = shownCause(error, kind: 'oproxy-share'));
        return;
      }
    }
    if (!mounted || !_current) return;
    if (!sent && !stored) {
      setState(() => _notice = l.oproxyShareSendRefused);
      return;
    }
    // The messenger is taken BEFORE the sheet closes, and this ONE message is a
    // snackbar rather than a [_notice]: the sheet is about to go away, so there
    // is nowhere in it left to read. Looking the messenger up through a context
    // that `pop` has just removed is how a confirmation ends up thrown away — or
    // throwing — at the one moment the person needs to see it.
    final messenger = ScaffoldMessenger.of(context);
    Navigator.of(context).pop();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          sent
              ? l.oproxyShareSent(
                  chosen.name ?? chosen.nodeId.hex.substring(0, 8),
                )
              : l.oproxyShareSendUnconfirmed,
        ),
      ),
    );
  }
}
