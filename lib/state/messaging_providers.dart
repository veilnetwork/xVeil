import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../core/boot_session_clock.dart';
import '../core/elapsed_clock.dart';
import '../core/ids.dart';
import '../core/log.dart';
import '../data/node/node_controller.dart';
import '../data/serve_source.dart';
import '../data/transport/veil_flutter_transport.dart';
import '../data/transport/wire_envelope.dart' show isServiceEchoBody;
import '../domain/chat.dart';
import '../domain/peer_authorization.dart';
import '../domain/clear_request.dart';
import '../domain/chat_folder.dart';
import 'app_controller.dart';
import 'application_clock_provider.dart';
import 'chat_page_size_controller.dart';
import 'identity_mailbox.dart';
import 'messaging_core.dart';
import 'p2p_policy_controller.dart';
import 'providers.dart';
import 'ratchet_persistence.dart';
import 'signature_policy_controller.dart';
import 'thumbnail.dart';
import 'video_thumb.dart';

/// Saved Messages uses the local device's conversation bucket, just like
/// saveNote/saveFileNote and local reactions. The public identity address may
/// differ. Key by the exact service so an open chat keeps its captured owner
/// across an identity switch rather than resolving the replacement's address.
final savedMessagesPeerProvider = FutureProvider.autoDispose
    .family<NodeId, MessagingService>((ref, service) async {
      return NodeId.fromHex(await service.savedSelfHex());
    });

/// Constructed once and kept alive for the session; starts listening eagerly.
final messagingServiceProvider = Provider<MessagingService>((ref) {
  final admitted = ref.watch(sessionWorkIdentityProvider) != null;
  // All-online: use the ACTIVE identity's OWN pipeline from the session, so we
  // don't spin up a second service on its transport (which would double-process
  // its inbound). The session owns/disposes it; switching just re-resolves here.
  ref.watch(pipelineRevisionProvider);
  final session = ref.watch(sessionProvider);
  final active = ref.watch(activeIdentityProvider);
  if (session != null && active != null) {
    final m = session.messagingFor(active);
    if (m != null) return m;
  }
  // The send anonymity MUST match the value the node booted with
  // (AppController._activeAnonymous): an anonymous send needs the node's onion
  // service armed, and a non-anonymous send goes clearnet/direct. Hardcoding
  // `true` here (the old anonymity-first default) ignored the user's per-space
  // anonymity toggle — so disabling anonymity had NO effect on send, and the
  // forced-anonymous send had no onion path on a node that booted non-anon, so
  // it never delivered. Track the live setting instead. The loopback fake
  // ignores the flag.
  final anonymous = ref.read(appControllerProvider.notifier).activeIsAnonymous;
  final transport = ref.watch(veilTransportProvider);
  final storage = ref.watch(storageProvider);
  final Object? deviceAuthority = ref.watch(realStackProvider)?.ratchetState;
  devLog(
    () =>
        'xVeil[messaging]: fallback service (no session pipeline) '
        'anonymous=$anonymous '
        'streamRangeEnabled=${xveilConfiguredStreamRangeEnabled()} '
        'streamRangeParallelism=${xveilConfiguredStreamRangeParallelism() ?? 'default'} '
        'streamRangeTargetBytes=${xveilConfiguredStreamRangeTargetBytes() ?? 'default'}',
  );
  final service = MessagingService(
    transport,
    storage,
    now: ref.watch(applicationWallClockProvider),
    retryNow: startElapsedClock(),
    downloadBootClock: discoverBootSessionClock,
    deviceAuthorization: deviceAuthority is PeerDeviceAuthorizationHandle
        ? deviceAuthority
        : null,
    anonymous: anonymous,
    streamRangeParallelism: xveilConfiguredStreamRangeParallelism(),
    streamRangeTargetBytes: xveilConfiguredStreamRangeTargetBytes(),
    p2pStreamAllowed: (peer) =>
        ref.read(p2pPolicyProvider.notifier).inspectPeer(peer),
    videoThumbMaker: makeVideoThumbB64,
    imageThumbMaker: makeMessageThumbB64,
  );
  if (!admitted) {
    // Eager UI listeners may rebuild this provider while the old native stack
    // is detached, or remain subscribed on the locked screen. Expose streams,
    // but start no reads, retries or registrations.
    ref.onDispose(service.dispose);
    return service;
  }
  final close = ref.read(sessionServiceOwnerProvider).register(service.dispose);
  ref.onDispose(() => unawaited(close().catchError((Object error) {
      // The owner retains a failed closer so lock also reports this failure.
      devLog(() => 'xVeil[messaging]: provider shutdown failed: $error');
    })));
  service.sourceOpener = veilSourceOpener; // DURABLE offers: re-open by path
  // The durable half of the ratchet, over the SAME storage this service writes
  // messages to — so an identity's chain keys can only ever land in that
  // identity's own container. Null on the loopback fake and on builds without
  // the embedded-node FFI, which have no ratchet to keep.
  service.ratchet = ratchetPersistenceFor(
    ref.watch(realStackProvider),
    storage,
  );
  // Author-side answer to incoming signature requests, read live from settings.
  service.signaturePolicyResolver = () => ref.read(signaturePolicyProvider);
  service.start();

  IdentityMailbox? mailbox;
  if (transport is MailboxTransport) {
    mailbox = IdentityMailbox(
      service,
      transport,
      storage,
      mailboxRelayCandidates(
        ref.read(deniableBootProvider)?.bootstrapPeers ?? const [],
      ),
    );
    ref.onDispose(mailbox.dispose);
  }

  // Flush the local outbox whenever the node (re)connects: messages composed
  // while offline stay `sent` and go out the moment transport is up again. Also
  // (re)attempt mailbox registration — the DHT resolve needs the node connected.
  ref.listen<AsyncValue<NodeStatus>>(nodeStatusProvider, (prev, next) {
    final was = prev?.value?.phase;
    final now = next.value?.phase;
    if (now == NodePhase.connected && was != NodePhase.connected) {
      // Reconcile on reconnect: fire the gap-fill beacons immediately + flush the
      // outbox so messages composed while offline (and any the peer missed) heal.
      unawaited(service.reconcileOnConnect());
      mailbox?.reconnect();
    }
  });
  return service;
});

/// In-flight download progress (contentId → fraction 0..1), fed by
/// [MessagingService.contentProgress]. A completed transfer's entry is cleared
/// shortly after the final emit so the file bubble flips to its downloaded/saved
/// state instead of lingering at 100%.
class ContentProgressNotifier extends StateNotifier<Map<String, double>> {
  ContentProgressNotifier(MessagingService svc)
    : this.forStreams(
        svc.contentProgress,
        svc.contentDownloadFailed,
        cancelled: svc.contentDownloadCancelled,
      );

  @visibleForTesting
  ContentProgressNotifier.forStreams(
    Stream<({String contentId, int done, int total})> progress,
    Stream<String> failed, {
    Stream<String> cancelled = const Stream.empty(),
  }) : super(const {}) {
    _sub = progress.listen((e) {
      final frac = e.total <= 0 ? 0.0 : e.done / e.total;
      // Late echoes of a transfer that already completed (a duplicate pull
      // draining out) must not resurrect the bar.
      if (_recentCompletions.containsKey(e.contentId)) return;
      // Monotonic latch: several emitters share this per-contentId channel
      // (restart markers are 0/1; retries and concurrent pulls count from
      // their own resume baselines) — the bar only ever moves forward. The
      // entry resets only via the completion cleanup / failure listener.
      final prev = state[e.contentId];
      if (prev != null && frac < prev) return;
      if (e.done >= e.total) {
        final contentId = e.contentId;
        _recentCompletions[contentId] = (
          clearProgress: Timer(const Duration(milliseconds: 800), () {
            state = {...state}..remove(contentId);
          }),
          expire: Timer(const Duration(seconds: 30), () {
            _recentCompletions.remove(contentId);
          }),
        );
      }
      state = {...state, e.contentId: frac};
    });
    _failedSub = failed.listen((contentId) {
      state = {...state}..remove(contentId);
    });
    _cancelledSub = cancelled.listen((contentId) {
      state = {...state}..remove(contentId);
    });
  }

  final _recentCompletions = <String, ({Timer clearProgress, Timer expire})>{};
  StreamSubscription<({String contentId, int done, int total})>? _sub;
  StreamSubscription<String>? _failedSub;
  StreamSubscription<String>? _cancelledSub;

  @override
  void dispose() {
    _sub?.cancel();
    _failedSub?.cancel();
    _cancelledSub?.cancel();
    for (final timers in _recentCompletions.values) {
      timers.clearProgress.cancel();
      timers.expire.cancel();
    }
    _recentCompletions.clear();
    super.dispose();
  }
}

/// contentId → download fraction (0..1) for transfers currently in flight.
final contentProgressProvider =
    StateNotifierProvider<ContentProgressNotifier, Map<String, double>>(
      (ref) => ContentProgressNotifier(ref.watch(messagingServiceProvider)),
    );

/// Durable requests remain visible whether they are retrying or paused.
class ContentResumeNotifier
    extends StateNotifier<Map<String, ContentResumeState>> {
  ContentResumeNotifier(MessagingService svc)
    : this.forStream(svc.contentResumeState);

  @visibleForTesting
  ContentResumeNotifier.forStream(
    Stream<Map<String, ContentResumeState>> resuming,
  ) : super(const {}) {
    _sub = resuming.listen((s) => state = s);
  }

  StreamSubscription<Map<String, ContentResumeState>>? _sub;

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}

final contentResumeStateProvider =
    StateNotifierProvider<
      ContentResumeNotifier,
      Map<String, ContentResumeState>
    >((ref) => ContentResumeNotifier(ref.watch(messagingServiceProvider)));

final contentDownloadStatusProvider = Provider.autoDispose
    .family<({double? progress, bool pending, bool paused}), String?>((
      ref,
      contentId,
    ) {
      if (contentId == null) {
        return (progress: null, pending: false, paused: false);
      }
      final resume = ref.watch(
        contentResumeStateProvider.select((states) => states[contentId]),
      );
      if (resume == ContentResumeState.paused) {
        return (progress: null, pending: true, paused: true);
      }
      final progress = ref.watch(
        contentProgressProvider.select((items) => items[contentId]),
      );
      return (
        progress: progress,
        pending: progress != null || resume != null,
        paused: false,
      );
    });

Stream<T> _messagingSnapshots<T>(
  Stream<void> changes,
  Future<T> Function() read,
) => Stream<void>.multi((events) {
  // Subscribe before the first read. The broadcast stream cannot replay a
  // change that lands while the initial storage snapshot is in flight.
  final subscription = changes.listen(
    events.add,
    onError: events.addError,
    onDone: events.close,
  );
  events.onCancel = subscription.cancel;
  events.add(null);
}).asyncMap((_) => read());

/// Conversations, re-loaded on first build and whenever the service signals a
/// change. StreamProvider yields the same AsyncValue the UI already consumes.
final conversationsProvider = StreamProvider<List<Conversation>>((ref) {
  // DesktopTrayHost watches this provider for its unread badge even while the
  // app is locked. Do not let that eager listener construct the messaging
  // pipeline or touch HiddenVolumeStorage before AppController has completed
  // open(). Watching the phase makes the provider restart automatically when
  // unlock reaches ready; without this guard the first locked read terminated
  // the stream with "storage is locked" and the chat list stayed on that error
  // after a successful unlock.
  if (ref.watch(sessionWorkIdentityProvider) == null) {
    return Stream.value(const <Conversation>[]);
  }
  final service = ref.watch(messagingServiceProvider);
  final storage = ref.watch(storageProvider);
  Future<List<Conversation>> visibleConversations() async {
    final result = <Conversation>[];
    for (final conversation in await storage.loadConversations()) {
      final last = conversation.lastMessage;
      if (last != null && (conversation.peer.disappearingTtlSeconds ?? 0) > 0) {
        final cutoff = await service.disappearingCutoffOf(
          conversation.peer.nodeId,
        );
        if (cutoff != null && !last.timestamp.isAfter(cutoff)) {
          // Keep identity and unread accounting until the physical prune;
          // only the expired preview body must stop reaching the screen.
          result.add(
            Conversation(peer: conversation.peer, unread: conversation.unread),
          );
          continue;
        }
      }
      result.add(conversation);
    }
    return result;
  }

  return _messagingSnapshots(service.changes, visibleConversations);
});

/// Requests to empty a conversation that nobody has answered yet.
///
/// Only a chat whose policy is [ClearRequestPolicy.ask] ever makes one. The
/// list is what turns that policy from a quiet "no" into a real question, so
/// it is watched app-wide rather than per-chat: a request the person never
/// sees is the same as a request that was declined for them.
///
/// Guarded by the same locked-phase check as [conversationsProvider], and for
/// the same reason — an eager listener must not touch the container before
/// unlock has finished.
final pendingClearRequestsProvider = StreamProvider<List<PendingClearRequest>>((
  ref,
) {
  if (ref.watch(sessionWorkIdentityProvider) == null) {
    return Stream.value(const <PendingClearRequest>[]);
  }
  final service = ref.watch(messagingServiceProvider);
  return _messagingSnapshots(service.changes, service.pendingClearRequests);
});

/// Reactions overlay for one conversation: msgId → (reactorHex → emoji).
/// Reloaded on every service change so a new reaction (local or inbound)
/// re-renders the affected bubble. `autoDispose` — scoped to an open chat.
final reactionsProvider = StreamProvider.autoDispose
    .family<Map<String, Map<String, String>>, String>((ref, convId) {
      final service = ref.watch(messagingServiceProvider);
      return _messagingSnapshots(
        service.changes,
        () => service.loadReactions(convId),
      );
    });

final otherChatFoldersProvider = StreamProvider.autoDispose
    .family<List<ChatFolder>, MessagingService>(
      (ref, service) =>
          _messagingSnapshots(service.changes, service.loadFolders),
    );

/// The user's chat folders, re-loaded whenever the service signals a change
/// (folders are mutated through the service, which signals on every write).
final chatFoldersProvider = StreamProvider<List<ChatFolder>>((ref) {
  final service = ref.watch(messagingServiceProvider);
  return _messagingSnapshots(service.changes, service.loadFolders);
});

/// The current visible window (a newest-N count) for a chat, grown by the chat
/// screen's "load earlier" action. The initial size (and the grow step) is the
/// user-configurable [chatPageSizeProvider]. `autoDispose` so it resets each
/// time the chat is (re)opened — reopening lands on the latest page, not a
/// previously-expanded one. Reading it inside [messagesProvider] makes the
/// window reactive: growing it re-yields a larger tail without re-subscribing
/// the changes stream by hand.
final chatWindowProvider = StateProvider.autoDispose.family<int, String>(
  (ref, _) => ref.watch(chatPageSizeProvider),
);

final messagesProvider = StreamProvider.autoDispose.family<List<Message>, String>((
  ref,
  conversationId,
) {
  final service = ref.watch(messagingServiceProvider);
  final storage = ref.watch(storageProvider);
  // Load only the newest `window` messages, not the whole conversation — bounds
  // the decrypt + the ListView build to the page the user actually sees.
  final window = ref.watch(chatWindowProvider(conversationId));
  // The read-after window HIDES rather than deletes, so the rows are still in
  // the store and the filtering has to happen here. One integer answers for the
  // whole conversation: everything posted at or before it was shown on this
  // device long enough ago.
  Future<int> hiddenThrough() async {
    try {
      return await service.hiddenThroughTs(NodeId.fromHex(conversationId));
    } catch (_) {
      // Not a peer conversation id, or the store is locked. Hiding nothing is
      // the direction that cannot lose a message.
      return 0;
    }
  }

  Future<List<Message>> visibleMessages() async {
    final rows = await storage.loadMessages(conversationId, limit: window);
    NodeId? peer;
    try {
      peer = NodeId.fromHex(conversationId);
    } catch (_) {
      // A legacy non-peer local conversation has no shared TTL policy.
    }
    final hidden = await hiddenThrough();
    final expiredThrough = peer == null
        ? null
        : await service.disappearingCutoffOf(peer);
    return _visibleChatMessages(
      rows,
      hiddenThroughMs: hidden,
      expiredThrough: expiredThrough,
    );
  }

  // Each `changes` tick re-loads + DECRYPTS the conversation window from the
  // container and rebuilds the ListView (+ auto-scroll). A burst of state
  // signals (sends, inbound re-sends, status flips) therefore thrashed the UI
  // isolate into a visible freeze. Coalesce bursts: reload at most ~5x/s
  // (trailing edge), so the latest state still renders within ~200ms but a
  // flurry collapses into ONE decrypt+rebuild.
  return _messagingSnapshots(
    service.changes.auditTrailing(const Duration(milliseconds: 200)),
    visibleMessages,
  );
});

List<Message> _visibleChatMessages(
  List<Message> messages, {
  int hiddenThroughMs = 0,
  DateTime? expiredThrough,
}) => messages
    .where(
      (m) =>
          !isServiceEchoBody(m.body) &&
          (expiredThrough == null || m.timestamp.isAfter(expiredThrough)) &&
          (hiddenThroughMs <= 0 ||
              m.timestamp.millisecondsSinceEpoch > hiddenThroughMs),
    )
    .toList(growable: false);

extension _AuditTrailing<T> on Stream<T> {
  /// Trailing-edge throttle: collapses a burst of events into a single
  /// downstream event carrying the LATEST value, emitted at most once per
  /// [window]. Quiet periods pass through with at most [window] added latency;
  /// no event is emitted for an idle window.
  Stream<T> auditTrailing(Duration window) {
    StreamController<T>? controller;
    StreamSubscription<T>? sub;
    Timer? timer;
    late T latest;
    var has = false;
    controller = StreamController<T>(
      onListen: () {
        sub = listen(
          (e) {
            latest = e;
            has = true;
            timer ??= Timer(window, () {
              timer = null;
              if (has) {
                has = false;
                controller!.add(latest);
              }
            });
          },
          onError: (Object err, StackTrace st) => controller!.addError(err, st),
          onDone: () {
            timer?.cancel();
            controller!.close();
          },
        );
      },
      onCancel: () {
        timer?.cancel();
        final s = sub;
        sub = null;
        return s?.cancel();
      },
    );
    return controller.stream;
  }
}

/// The stored contact (with relationship status) for a peer, refreshed on
/// every change. Null until we have a record of them.
final contactProvider = StreamProvider.family<Contact?, String>((ref, peerHex) {
  final service = ref.watch(messagingServiceProvider);
  final storage = ref.watch(storageProvider);
  final id = NodeId.fromHex(peerHex);
  return _messagingSnapshots(service.changes, () => storage.getContact(id));
});
