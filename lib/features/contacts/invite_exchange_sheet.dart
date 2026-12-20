import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../data/transport/bootstrap_invite.dart';
import '../../data/transport/peers_invite.dart';
import '../../l10n/app_localizations.dart';
import '../common/clipboard_feedback.dart';
import 'qr_scan_screen.dart';

/// Contact-add UX over veil bootstrap invites. Shows THIS device's invite as a
/// QR to share, and accepts a peer's invite (pasted; camera scan plugs in
/// later). Both directions are needed: each device shares its invite and
/// redeems the other's, which forms the bidirectional session veil requires.
///
/// Deliberately decoupled from the node: [myInvite] is supplied by the caller
/// and [onAddContact] fires with the parsed peer invite — so the whole flow is
/// widget-testable without a running node.
class InviteExchangeSheet extends StatefulWidget {
  const InviteExchangeSheet({
    super.key,
    required this.myInvite,
    this.yggInvite,
    required this.onAddContact,
    this.onImportPeers,
    this.onAddNickname,
  });

  /// This device's `veil:bootstrap?…` URI, or null while the node is starting.
  final String? myInvite;
  final String? yggInvite;

  final void Function(BootstrapInvite invite) onAddContact;

  /// Optional: handle a pasted/scanned `veil:peers?…` entry-node share — adds
  /// the bootstrap peers WITHOUT creating a contact. Null ⇒ the sheet treats a
  /// peers-share as an invalid invite (the contact-only callers).
  final void Function(List<BootstrapInvite> peers)? onImportPeers;

  /// Optional: handle a pasted `@name` (leading `@`, already stripped) — the
  /// host resolves the nickname to a node id (verified DHT lookup) and opens
  /// the normal invite flow. Null ⇒ `@name` input reads as an invalid invite.
  final void Function(String name)? onAddNickname;

  @override
  State<InviteExchangeSheet> createState() => _InviteExchangeSheetState();
}

class _InviteExchangeSheetState extends State<InviteExchangeSheet> {
  final _paste = TextEditingController();
  String? _error;
  bool _sharing = true;
  bool _includeAddress = false;
  String? get _shared =>
      _includeAddress ? widget.yggInvite ?? widget.myInvite : widget.myInvite;

  @override
  void dispose() {
    _paste.dispose();
    super.dispose();
  }

  void _add() {
    final text = _paste.text.trim();
    // A peers-share (entry nodes, no identity) is a distinct token — import it
    // as bootstrap peers when the caller supports that, never as a contact.
    if (SharedPeers.looksLikeSharedPeers(text) &&
        widget.onImportPeers != null) {
      try {
        final shared = SharedPeers.parse(text);
        setState(() => _error = null);
        widget.onImportPeers!(shared.peers);
        return;
      } on FormatException {
        setState(() => _error = AppL10n.of(context).inviteInvalid);
        return;
      }
    }
    // `@name` → the nicknames path (verified DHT resolve by the caller),
    // when the host supports it. Only an explicit leading @ is treated as a
    // name — bare text still goes down the invite parser so its error stays.
    if (widget.onAddNickname != null && text.startsWith('@')) {
      setState(() => _error = null);
      widget.onAddNickname!(text.substring(1));
      return;
    }
    try {
      final invite = BootstrapInvite.parse(text);
      setState(() => _error = null);
      widget.onAddContact(invite);
    } on FormatException {
      setState(() => _error = AppL10n.of(context).inviteInvalid);
    }
  }

  Future<void> _scan() async {
    final uri = await Navigator.of(
      context,
    ).push<String>(MaterialPageRoute(builder: (_) => const QrScanScreen()));
    if (uri == null || !mounted) return;
    // Drop the scanned URI into the paste field (so it's visible/editable) then
    // run the same validation+add path as a manual paste.
    _paste.text = uri;
    _add();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    return DefaultTabController(
      length: 2,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          24,
          24,
          24,
          24 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TabBar(
                onTap: (index) => setState(() {
                  _sharing = index == 0;
                  if (!_sharing) _includeAddress = false;
                }),
                tabs: [
                  Tab(text: l.inviteShareTab),
                  Tab(text: l.inviteAddTab),
                ],
              ),
              const SizedBox(height: 16),
              if (_sharing && widget.myInvite == null) Text(l.inviteNotReady),
              if (_sharing && widget.myInvite != null) ...[
                Text(
                  l.inviteShowToContact,
                  style: Theme.of(context).textTheme.labelMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 12),
                if (widget.yggInvite != null)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(l.inviteYggShare),
                    subtitle: Text(l.inviteYggShareHint),
                    value: _includeAddress,
                    onChanged: (value) =>
                        setState(() => _includeAddress = value),
                  ),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final qrSize = (constraints.maxWidth - 24).clamp(
                      100.0,
                      240.0,
                    );
                    return Center(
                      child: Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: QrImageView(
                          data: _shared!,
                          size: qrSize,
                          // Errors (e.g. data too long) render inline, never throw.
                          errorStateBuilder: (_, _) => SizedBox(
                            width: qrSize,
                            height: qrSize,
                            child: Center(child: Text(l.inviteTooLarge)),
                          ),
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(height: 12),
                // The raw link, so it works on desktop (no camera) — selectable +
                // copyable.
                ExpansionTile(
                  key: const ValueKey('invite-link'),
                  title: Text(l.inviteShowLink),
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.all(10),
                  children: [
                    SelectableText(
                      _shared!,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Center(
                  child: TextButton.icon(
                    onPressed: () async {
                      final invite = _shared;
                      if (invite == null) return;
                      await copyTextWithFeedback(
                        context,
                        invite,
                        successMessage: l.inviteCopied,
                        stillCurrent: () => mounted && _shared == invite,
                      );
                    },
                    icon: const Icon(Icons.copy, size: 18),
                    label: Text(l.inviteCopyMine),
                  ),
                ),
                // Identity details — your node_id (what others address you by; it is
                // the BLAKE3 of the public key the invite already encodes), plus the
                // raw public key / nonce / algorithm, readable + copyable.
                Builder(
                  builder: (context) {
                    BootstrapInvite? id;
                    try {
                      id = BootstrapInvite.parse(widget.myInvite!);
                    } catch (_) {}
                    if (id == null) return const SizedBox.shrink();
                    return Theme(
                      data: Theme.of(
                        context,
                      ).copyWith(dividerColor: Colors.transparent),
                      child: ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        childrenPadding: const EdgeInsets.only(bottom: 8),
                        title: Text(
                          l.identityDetails,
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                        children: [
                          _idRow(context, 'node_id', id.nodeId.hex),
                          _idRow(
                            context,
                            l.identityPublicKey,
                            base64.encode(id.publicKey),
                          ),
                          _idRow(context, 'nonce', base64.encode(id.nonce)),
                          _idRow(context, l.identityAlgo, id.algo),
                        ],
                      ),
                    );
                  },
                ),
              ],
              if (!_sharing) ...[
                Text(
                  l.invitePasteTheirs,
                  style: Theme.of(context).textTheme.labelMedium,
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: _paste,
                  minLines: 1,
                  maxLines: 3,
                  decoration: InputDecoration(
                    hintText: 'veil:bootstrap?…',
                    // WHAT it takes. The hint shows one accepted form and the
                    // field takes three; a person holding an @name had no way to
                    // learn that from here, and pasting one bare got them
                    // "invalid invite" from the parser that never saw it.
                    //
                    // A bare node id is deliberately NOT listed: `_add` hands
                    // anything without a leading @ to the invite parser, which
                    // refuses it. The string that used to sit unused here
                    // promised exactly that, which is why it was not wired up.
                    helperText: l.inviteAcceptsHint,
                    errorText: _error,
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.qr_code_scanner),
                      tooltip: l.inviteScanTooltip,
                      onPressed: _scan,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _add,
                  style: FilledButton.styleFrom(
                    backgroundColor: scheme.primary,
                  ),
                  child: Text(l.inviteAddButton),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// One labelled, monospace, copyable identity field (node_id / key / nonce).
  Widget _idRow(BuildContext context, String label, String value) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: Theme.of(
              context,
            ).textTheme.labelSmall?.copyWith(color: scheme.outline),
          ),
          Row(
            children: [
              Expanded(
                child: SelectableText(
                  value,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: AppL10n.of(context).actionCopy,
                icon: const Icon(Icons.copy, size: 16),
                onPressed: () async {
                  await copyTextWithFeedback(
                    context,
                    value,
                    successMessage: AppL10n.of(context).inviteCopied,
                  );
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}
