import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/storage/storage.dart';
import '../../state/app_controller.dart';
import '../../state/messaging_providers.dart';
import '../../state/multi_identity_session.dart';
import '../../state/providers.dart';
import '../../state/unified_inbox.dart';

/// Open a unified-inbox row in the identity that OWNS it.
///
/// Returns whether navigation happened. Every refusal is silent and stays on
/// the list: an inbox row whose identity has since locked, left the session, or
/// never held this peer must not open anything. A thrown read or a refused
/// switch is a refusal too — this never propagates an exception into the tap
/// handler and never routes on an unconfirmed claim.
///
/// The row belongs to ONE activation of ONE session, so the call pins both
/// before it touches anything and re-checks them after every await:
///
///  * The ORIGINAL master session, captured before the first await. A unified
///    row is by construction a session row; there is no single-identity
///    fallback, because that store belongs to a different container and would
///    answer for a peer this identity never had. The same session object must
///    still be installed after each await — a replacement session re-uses the
///    label over rebuilt services.
///  * The target's OWN store AND messaging pipeline, resolved from that session
///    before switching. A label with storage but no pipeline is a half-booted
///    identity: routing into it would show a conversation nothing can send on.
///  * `switchIdentity` itself. It returns `void` and SWALLOWS failure — an
///    unknown label returns immediately, a refused selection lands the app in
///    `locked`. Its completion is not evidence that the label is active.
///  * The lease taken AFTER the switch and BEFORE the contact read. THAT lease,
///    not a fresh one, must still be held when the read returns: re-leasing
///    after the read accepts the same label on a NEW activation (A -> B -> A,
///    or a lock/unlock of another container), which is not the claim the read
///    was made under.
///  * The active store and pipeline actually installed in the UI. Equal labels
///    are not equal objects; `/chat/<peer>` renders whatever is active, so the
///    active view must BE the owner's own store.
///  * The peer's existence. `/chat/<peer>` opens whatever the ACTIVE identity
///    knows about that hex, so the same peer present in two identities would
///    open the wrong conversation — or fabricate one. The owner's own store
///    must confirm the contact before routing.
///
/// The route carries the peer hex only. A label in the URL would publish which
/// identity owns the row into navigation history.
Future<bool> openUnifiedInboxEntry(
  BuildContext context,
  WidgetRef ref,
  UnifiedInboxEntry entry,
) async {
  try {
    final app = ref.read(appControllerProvider.notifier);
    final target = entry.identityLabel;

    if (ref.read(appControllerProvider).phase != AppPhase.ready) return false;

    // Pin the ORIGINAL live master session before any await. No single-mode
    // fallback: this row's owner only exists inside this session.
    final MultiIdentitySession? original = ref.read(sessionProvider);
    if (original == null) return false;
    final session = original;

    // Both halves of the owner must already exist in THIS session. Resolving
    // them before the switch also means a label that left the session is
    // refused without touching the active identity at all.
    final Storage? owned = session.storageFor(target);
    if (owned == null) return false;
    final storage = owned;
    final messaging = session.messagingFor(target);
    if (messaging == null) return false;

    final lease = app.leaseIdentity();
    if (lease.label != target) {
      await app.switchIdentity(target);
      if (!context.mounted) return false;
      if (!identical(ref.read(sessionProvider), session)) return false;
    } else if (!app.holdsIdentity(lease)) {
      return false;
    }

    if (ref.read(appControllerProvider).phase != AppPhase.ready) return false;

    // The claim the contact read is made under: taken AFTER the switch and
    // BEFORE the read, and verified unchanged afterwards.
    final settled = app.leaseIdentity();
    if (!app.holdsIdentity(settled) || settled.label != target) return false;
    if (ref.read(activeIdentityProvider) != target) return false;
    // Equal labels are not equal services: the UI must be showing THIS
    // session's own store and pipeline for the owner.
    if (!identical(ref.read(storageProvider), storage)) return false;
    if (!identical(ref.read(messagingServiceProvider), messaging)) return false;

    final contact = await storage.getContact(entry.conversation.peer.nodeId);
    if (!context.mounted) return false;
    if (!identical(ref.read(sessionProvider), session)) return false;
    if (ref.read(appControllerProvider).phase != AppPhase.ready) return false;
    // The ORIGINAL post-switch lease, not a re-lease: a new activation of the
    // same label cannot confirm a read made under the previous one.
    if (!app.holdsIdentity(settled) || settled.label != target) return false;
    if (ref.read(activeIdentityProvider) != target) return false;
    if (!identical(ref.read(storageProvider), storage)) return false;
    if (!identical(ref.read(messagingServiceProvider), messaging)) return false;

    // This identity does not know the peer: routing would open the same hex in
    // the wrong conversation, or create a chat that was never there.
    if (contact == null) return false;

    context.push('/chat/${entry.peerHex}');
    return true;
  } catch (_) {
    // Fail closed. A refused switch or an unreadable store leaves the user on
    // the list rather than in a conversation nothing has confirmed.
    return false;
  }
}
