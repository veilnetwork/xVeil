import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../core/ids.dart';
import '../data/storage/storage.dart';
import '../domain/chat.dart';
import 'app_controller.dart';
import 'messaging_core.dart';
import 'providers.dart';

/// One chat row in the unified inbox, tagged with the identity that OWNS it.
///
/// The label is not decoration. Two identities can both hold a contact with the
/// same node id — the same peer added twice, or a person who talks to both of
/// the user's identities. `/chat/<peer>` resolves against whichever identity is
/// active, so a row that carries only the peer hex cannot say which conversation
/// it stands for. Carrying the owner is what lets the tap re-point the view
/// first and prove the owner afterwards instead of opening the same peer in the
/// wrong identity.
///
/// [savedSelf] is the owning identity's OWN Saved Messages address, captured
/// with the row. The active identity's address is wrong for every other
/// identity's rows: it would either miss that identity's Saved Messages or, if
/// the addresses ever coincide, label a foreign peer as the user's own notes.
class UnifiedInboxEntry {
  const UnifiedInboxEntry({
    required this.identityLabel,
    required this.conversation,
    this.savedSelf,
  });

  final String identityLabel;
  final Conversation conversation;
  final NodeId? savedSelf;

  String get peerHex => conversation.peer.nodeId.hex;

  /// Identity-qualified row key. The peer hex alone collides across identities.
  String get key => '$identityLabel/$peerHex';

  int get unread => conversation.unread;
  bool get archived => conversation.peer.archived;
  bool get isSaved =>
      savedSelf != null && conversation.peer.nodeId == savedSelf;

  int get sortMs =>
      conversation.lastMessage?.timestamp.millisecondsSinceEpoch ?? 0;
}

/// One recency-ordered list across identities, newest first.
///
/// Ties break on (label, peer hex) rather than insertion order so the list does
/// not reshuffle when two identities report the same timestamp — an unstable
/// order makes rows jump under the user's finger between rebuilds.
List<UnifiedInboxEntry> sortUnifiedInbox(Iterable<UnifiedInboxEntry> entries) {
  final byKey = <String, UnifiedInboxEntry>{};
  for (final entry in entries) {
    byKey[entry.key] = entry;
  }
  final out = byKey.values.toList()
    ..sort((a, b) {
      final byTime = b.sortMs.compareTo(a.sortMs);
      if (byTime != 0) return byTime;
      final byLabel = a.identityLabel.compareTo(b.identityLabel);
      if (byLabel != 0) return byLabel;
      return a.peerHex.compareTo(b.peerHex);
    });
  return out;
}

List<UnifiedInboxEntry> mergeUnifiedInbox(
  Map<String, List<UnifiedInboxEntry>> byIdentity,
) => sortUnifiedInbox([for (final rows in byIdentity.values) ...rows]);

/// Null = every identity. A label that no longer exists selects nothing rather
/// than silently falling back to All: the caller resets the filter when the
/// identity leaves the session.
List<UnifiedInboxEntry> filterUnifiedInbox(
  List<UnifiedInboxEntry> entries,
  String? identityLabel,
) => identityLabel == null
    ? entries
    : entries
          .where((e) => e.identityLabel == identityLabel)
          .toList(growable: false);

int unifiedInboxUnread(Iterable<UnifiedInboxEntry> entries) =>
    entries.fold(0, (sum, e) => sum + e.unread);

Map<String, int> unifiedInboxUnreadByLabel(
  Iterable<UnifiedInboxEntry> entries,
) {
  final out = <String, int>{};
  for (final e in entries) {
    out[e.identityLabel] = (out[e.identityLabel] ?? 0) + e.unread;
  }
  return out;
}

/// Combine per-identity row streams into one, re-emitting on every update.
///
/// A source that errors drops OUT of the merge instead of failing the whole
/// list: one identity's store being mid-teardown must not blank the others, and
/// must not leave its last-known rows on screen either — stale rows are the
/// locked-data leak this guards against.
///
/// A source that CLOSES is dropped the same way, and its subscription is
/// released: a finished identity must not keep contributing rows or unread.
Stream<List<UnifiedInboxEntry>> mergeInboxStreams(
  Map<String, Stream<List<UnifiedInboxEntry>>> sources,
) {
  if (sources.isEmpty) return Stream.value(const <UnifiedInboxEntry>[]);
  final latest = <String, List<UnifiedInboxEntry>>{};
  final subs = <String, StreamSubscription<List<UnifiedInboxEntry>>>{};
  late final StreamController<List<UnifiedInboxEntry>> controller;
  // Cancel does not close the controller, so a source that emits while the
  // cancellations are still in flight would otherwise buffer rows nobody will
  // ever read.
  var released = false;
  void emit() {
    if (released || controller.isClosed) return;
    controller.add(mergeUnifiedInbox(latest));
  }

  controller = StreamController<List<UnifiedInboxEntry>>(
    onListen: () {
      sources.forEach((label, stream) {
        subs[label] = stream.listen(
          (rows) {
            latest[label] = rows;
            emit();
          },
          onError: (Object error, StackTrace stack) {
            latest.remove(label);
            emit();
          },
          onDone: () {
            // A source that CLOSES is gone for good, exactly like one that
            // errors: its rows and unread must leave the merge with it. Keeping
            // them would keep a closed identity's chats and badge on screen
            // until something else rebuilt the whole list.
            latest.remove(label);
            final sub = subs.remove(label);
            emit();
            // Nothing more can arrive on a done source; drop the subscription
            // so the source can release its own resources.
            unawaited(sub?.cancel());
          },
        );
      });
    },
    onCancel: () async {
      released = true;
      final pending = subs.values.toList(growable: false);
      subs.clear();
      latest.clear();
      for (final sub in pending) {
        await sub.cancel();
      }
    },
  );
  return controller.stream;
}

/// One identity's rows, read through ITS OWN storage and service.
///
/// Mirrors [conversationsProvider]'s visibility rule: an expired disappearing
/// preview keeps its row and unread count but loses its body. The cutoff must
/// come from the owning identity's service — another identity's ratchet state
/// knows nothing about this peer's timer.
Stream<List<UnifiedInboxEntry>> _identityEntries(
  String label,
  Storage storage,
  MessagingService service,
) {
  Future<List<UnifiedInboxEntry>> read() async {
    final savedSelf = NodeId.fromHex(await service.savedSelfHex());
    final out = <UnifiedInboxEntry>[];
    for (final conversation in await storage.loadConversations()) {
      final last = conversation.lastMessage;
      var visible = conversation;
      if (last != null && (conversation.peer.disappearingTtlSeconds ?? 0) > 0) {
        final cutoff = await service.disappearingCutoffOf(
          conversation.peer.nodeId,
        );
        if (cutoff != null && !last.timestamp.isAfter(cutoff)) {
          visible = Conversation(
            peer: conversation.peer,
            unread: conversation.unread,
          );
        }
      }
      out.add(
        UnifiedInboxEntry(
          identityLabel: label,
          conversation: visible,
          savedSelf: savedSelf,
        ),
      );
    }
    return out;
  }

  return Stream<void>.multi((events) {
    // Subscribe before the first read: the broadcast stream cannot replay a
    // change that lands while the initial snapshot is in flight.
    final subscription = service.changes.listen(
      events.add,
      onError: events.addError,
      onDone: events.close,
    );
    events.onCancel = subscription.cancel;
    events.add(null);
  }).asyncMap((_) => read());
}

/// The identities the unified inbox may read: unlocked, hosted, and booted.
///
/// `session.labels` only ever contains identities whose space was OPENED, so a
/// hidden or locked identity is absent by construction. A boot failure leaves
/// storage hosted but messaging null — without that service there is no way to
/// compute a disappearing cutoff, so the identity is skipped entirely rather
/// than shown with unscrubbed previews.
final unifiedInboxIdentitiesProvider = Provider.autoDispose<List<String>>((
  ref,
) {
  // Same locked-phase gate as conversationsProvider: an eager listener must not
  // touch a container before unlock completes.
  if (ref.watch(sessionWorkIdentityProvider) == null) return const [];
  ref.watch(pipelineRevisionProvider);
  final session = ref.watch(sessionProvider);
  if (session == null) return const [];
  if (ref.watch(activeIdentityProvider) == null) return const [];
  return [
    for (final label in session.labels)
      if (session.storageFor(label) != null &&
          session.messagingFor(label) != null)
        label,
  ];
});

/// The unified inbox exists only for MULTIPLE active unlocked identities in
/// all-online mode. With one identity the screen keeps its exact existing UX.
final unifiedInboxEnabledProvider = Provider.autoDispose<bool>(
  (ref) => ref.watch(unifiedInboxIdentitiesProvider).length > 1,
);

/// Identity filter for the unified list: null = All.
///
/// autoDispose so the choice dies with the screen that owns it. A kept-alive
/// filter survives lock and reappears on the next unlock pointing at an
/// identity that is no longer in the session, which reads as an empty inbox.
final unifiedInboxFilterProvider = StateProvider.autoDispose<String?>(
  (_) => null,
);

/// Every unlocked identity's conversations in one sorted list.
final unifiedInboxProvider = StreamProvider.autoDispose<List<UnifiedInboxEntry>>((
  ref,
) {
  // Session scope: both the work identity and the session instance are watched,
  // and the provider is autoDispose, so locking (work identity clears), leaving
  // the screen, or swapping the session tears the merge down and cancels every
  // per-identity subscription instead of serving the old session's rows.
  if (ref.watch(sessionWorkIdentityProvider) == null) {
    return Stream.value(const <UnifiedInboxEntry>[]);
  }
  ref.watch(pipelineRevisionProvider);
  final session = ref.watch(sessionProvider);
  final labels = ref.watch(unifiedInboxIdentitiesProvider);
  if (session == null || labels.length < 2) {
    return Stream.value(const <UnifiedInboxEntry>[]);
  }
  final sources = <String, Stream<List<UnifiedInboxEntry>>>{};
  for (final label in labels) {
    // Re-resolve against THIS session: a label carried over from a previous
    // unlock must not resurrect the old storage/service pair.
    final storage = session.storageFor(label);
    final service = session.messagingFor(label);
    if (storage == null || service == null) continue;
    sources[label] = _identityEntries(label, storage, service);
  }
  return mergeInboxStreams(sources);
});
