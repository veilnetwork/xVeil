import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/ids.dart';
import '../../l10n/app_localizations.dart';
import '../../state/messaging_providers.dart';
import '../common/shown_cause.dart';

/// "N messages arrived while this contact was blocked — Show / Delete".
///
/// A message from a blocked contact is kept aside, out of the chat, instead of
/// being re-driven by its sender until the block is lifted and then simply
/// appearing. The owner's decision (2026-09-27): after unblocking, the person
/// chooses. Shown on every device that holds some — including one whose
/// unblock came from a sibling, where nobody was there to ask at that moment.
class HeldWhileBlockedBanner extends ConsumerStatefulWidget {
  const HeldWhileBlockedBanner({super.key, required this.peer});

  final NodeId peer;

  @override
  ConsumerState<HeldWhileBlockedBanner> createState() =>
      _HeldWhileBlockedBannerState();
}

class _HeldWhileBlockedBannerState
    extends ConsumerState<HeldWhileBlockedBanner> {
  int _count = 0;
  int _readRequest = 0;
  bool _busy = false;
  String? _readError;
  StreamSubscription<void>? _changes;

  @override
  void initState() {
    super.initState();
    _changes = ref
        .read(messagingServiceProvider)
        .changes
        .listen((_) => unawaited(_refresh()));
    unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final request = ++_readRequest;
    final peer = widget.peer;
    bool current() => mounted && widget.peer == peer && request == _readRequest;
    try {
      final n = await ref.read(messagingServiceProvider).heldWhileBlocked(peer);
      if (current() && (n != _count || _readError != null)) {
        setState(() {
          _count = n;
          _readError = null;
        });
      }
    } catch (error) {
      if (!current()) return;
      final reason = shownCause(error, kind: 'held-messages-read');
      if (reason != _readError) setState(() => _readError = reason);
    }
  }

  @override
  void didUpdateWidget(covariant HeldWhileBlockedBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.peer != widget.peer) {
      _count = 0;
      _busy = false;
      _readError = null;
      unawaited(_refresh());
    }
  }

  Future<void> _act(Future<void> Function() action) async {
    if (_busy) return;
    final peer = widget.peer;
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      if (mounted && widget.peer == peer) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(shownCause(error, kind: 'held-messages-update')),
          ),
        );
      }
    } finally {
      if (mounted && widget.peer == peer) {
        await _refresh();
        if (mounted && widget.peer == peer) setState(() => _busy = false);
      }
    }
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final readError = _readError;
    if (_count == 0 && readError == null) return const SizedBox.shrink();
    final l = AppL10n.of(context);
    final svc = ref.read(messagingServiceProvider);
    final scheme = Theme.of(context).colorScheme;
    return Material(
      key: const ValueKey('held-while-blocked'),
      color: scheme.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: Row(
          children: [
            Icon(
              Icons.mark_email_unread_outlined,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                readError == null
                    ? l.chatHeldWhileBlocked(_count)
                    : '${l.chatHeldLoadFailed} $readError',
              ),
            ),
            TextButton(
              key: const ValueKey('held-discard'),
              onPressed: _busy
                  ? null
                  : () => _act(() => svc.discardHeldWhileBlocked(widget.peer)),
              child: Text(l.chatHeldDiscard),
            ),
            if (readError != null)
              TextButton(
                onPressed: _busy ? null : _refresh,
                child: Text(l.startupRetry),
              )
            else
              TextButton(
                key: const ValueKey('held-show'),
                onPressed: _busy
                    ? null
                    : () =>
                          _act(() => svc.releaseHeldWhileBlocked(widget.peer)),
                child: Text(l.chatHeldShow),
              ),
          ],
        ),
      ),
    );
  }
}
