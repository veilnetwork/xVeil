import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../core/ids.dart';
import '../core/log.dart';
import '../data/node/node_controller.dart';
import '../data/serve_source.dart';
import '../data/transport/relay_key_cache.dart';
import '../data/transport/veil_flutter_transport.dart';
import '../data/transport/veil_transport.dart' show PeerInfo;
import '../data/transport/wire_envelope.dart' show isServiceEchoBody;
import '../domain/chat.dart';
import '../domain/peer_authorization.dart';
import '../domain/clear_request.dart';
import '../domain/chat_folder.dart';
import 'app_controller.dart';
import 'chat_page_size_controller.dart';
import 'mailbox_orchestrator.dart';
import 'mailbox_service.dart';
import 'messaging_core.dart';
import 'p2p_policy_controller.dart';
import 'providers.dart';
import 'ratchet_persistence.dart';
import 'signature_policy_controller.dart';
import 'thumbnail.dart';
import 'video_thumb.dart';
import '../data/veil_stack.dart';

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
    deviceAuthorization: deviceAuthority is PeerDeviceAuthorizationHandle
        ? deviceAuthority
        : null,
    anonymous: anonymous,
    streamRangeParallelism: xveilConfiguredStreamRangeParallelism(),
    streamRangeTargetBytes: xveilConfiguredStreamRangeTargetBytes(),
    p2pStreamAllowed: (peer) =>
        ref.read(p2pPolicyProvider.notifier).allowsPeer(peer),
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

  // Offline delivery: over the real veil transport, advertise a mailbox relay
  // (a configured bootstrap peer) and drain our mailbox into the inbound path.
  // Best-effort + inert on the loopback transport or when no bootstrap peers
  // are configured — live delivery is unaffected if this never registers.
  // Declared before the closures that read it: a late-resolving mailbox must
  // not be attached to, or retried on, a provider that is already gone.
  final providerDisposed = Completer<void>();
  ref.onDispose(providerDisposed.complete);
  final configuredRelays = mailboxRelayCandidates(
    ref.read(deniableBootProvider)?.bootstrapPeers ?? const [],
  );

  /// The candidate list, resolved at the moment it is needed rather than once
  /// at build time.
  ///
  /// It used to be the configured list alone, computed here and reused for
  /// every later start — and on the production network that list is EMPTY BY
  /// DESIGN. The node finds its peers through discovery, so a device could sit
  /// there showing "connected, 2 peers" while the mailbox had no candidate,
  /// was never built, and answered every deposit with `false`. A contact
  /// request is the one send with no retry, so first contact simply could not
  /// be made.
  ///
  /// Asked again on each start because discovery is not instant: at the first
  /// call the node may have nobody yet, and the reconnect below is exactly the
  /// moment it does.
  Future<void>? mailboxCarrierWatch;
  Future<void> startWithLiveRelays(MailboxService m) {
    final activeWatch = mailboxCarrierWatch;
    if (activeWatch != null) return activeWatch;
    final watch = startMailboxWhenCarriersExist(
      candidates: () async {
        var found = const <PeerInfo>[];
        final relays = await liveMailboxRelayCandidates(
          peers: () async => found = await transport.peers(),
          configured: configuredRelays,
        );
        devLog(() {
          final active = found.where((p) => p.isActive);
          int count(bool? flag) =>
              active.where((p) => p.relayCapable == flag).length;
          return 'xVeil[mailbox]: candidates — ${configuredRelays.length} '
              'configured + ${relays.length - configuredRelays.length} '
              'discovered (active peers relay=${count(true)} '
              'not=${count(false)} unknown=${count(null)})';
        });
        return relays;
      },
      start: (relays) => m.start(relays: relays),
      stopped: providerDisposed,
    );
    final tracked = watch.whenComplete(() {
      mailboxCarrierWatch = null;
    });
    mailboxCarrierWatch = tracked;
    return tracked;
  }

  devLog(
    () =>
        'xVeil[mailbox]: setup — transport=${transport.runtimeType} '
        'configured=${configuredRelays.length}',
  );
  MailboxService? mailbox;
  // The provider rebuilds whenever the real stack changes (node reboot, identity
  // create/switch tears down then re-boots — TWO rapid rebuilds). buildMailboxService
  // is async, so its `.then` can resolve AFTER this provider was already disposed.
  // If we attached then, the orphaned mailbox's retry timer would run forever on
  // a dead veil handle ("handle already closed" spam). Track disposal and drop a
  // late-arriving mailbox instead of leaking it.
  // WHICH ADDRESS IS OURS is not a mailbox question, and it used to be asked
  // inside the mailbox's `if`. A build with no relay candidates therefore left
  // the transport not knowing the identity's address at all — and the transport
  // needs it for the opposite direction: a send addressed HERE is a sync to our
  // other devices, and only the transport can tell the node so. Without it every
  // such send is an ordinary self-addressed one, which the node answers by
  // handing it straight back to the sender. Two unrelated things behind one
  // condition, and the one that decides routing lost.
  if (transport is VeilFlutterTransport) {
    unawaited(
      RealVeilStack.sovereignReceiveAddress(storage).then((receiveAddress) {
        if (!providerDisposed.isCompleted) {
          // Assigned even when it is null. "This identity has no document" is
          // an ANSWER, and withholding it left the transport unable to tell it
          // apart from "the boot has not looked yet" — which is the state
          // call-media key derivation must never guess at.
          transport.identityAddress = receiveAddress;
        }
      }).catchError((Object e) {
        devLog(() => 'xVeil[identity]: transport receive address FAILED: $e');
        // A failure is also an answer for this purpose: no address we can
        // trust. Unblock the waiters rather than making them time out.
        if (!providerDisposed.isCompleted) transport.identityAddress = null;
      }),
    );
  }
  if (transport is VeilFlutterTransport) {
    // Persist verified relay keys INSIDE the active deniable space so a cold
    // restart can stay reachable through a transient resolve failure (the fresh
    // one-hop resolve is still preferred — see MailboxService._register).
    // Hold the relay copy back while the recipient may still confirm having
    // STORED the message (the ack is sent after the write, not on receipt).
    // Reaching one device of an identity is reaching the identity: its devices
    // mirror what they receive among themselves, deduplicating by message id.
    service.mailboxAckGrace = const Duration(seconds: 6);
    final relayKeyCache = StorageRelayKeyCache(storage);
    // Receive under the IDENTITY's address, not the node's. The same value for
    // every identity that has no transport key of its own, and the difference
    // between reachable and silently unreachable for one that has. Chained
    // rather than awaited: this provider body is synchronous, and the mailbox
    // has always been built off a future it does not block on.
    RealVeilStack.sovereignReceiveAddress(storage)
        .then((receiveAddress) {
          return transport.buildMailboxService(
            deliver: (message) =>
                service.deliverInbound(message, waitForReceipts: false),
            relayKeyCache: relayKeyCache,
            receiveAddress: receiveAddress == null
                ? null
                : NodeId(receiveAddress),
            // Durable quarantine for permanently-undecryptable deposits —
            // without it one poisoned blob kept the drain at max cadence for
            // its whole 7-day relay TTL (re-fetch + re-fail + backoff reset
            // every tick).
            poisonedBlobs: PoisonedBlobRegistry(
              getSetting: storage.getSetting,
              putSetting: storage.putSetting,
              loadFile: storage.loadFile,
              storeFile: (id, bytes) =>
                  storage.storeFile(id, bytes, name: 'poisoned'),
            ),
          );
        })
        .then((m) {
          if (providerDisposed.isCompleted) {
            // This stack/transport is already gone — don't start a timer on it.
            unawaited(m.dispose());
            return;
          }
          mailbox = m;
          service.attachMailbox(m);
          ref.onDispose(m.dispose);
          unawaited(startWithLiveRelays(m));
        })
        .catchError((e) {
          devLog(() => 'xVeil[mailbox]: build/start FAILED: $e');
        });
  } else {
    devLog(
      () =>
          'xVeil[mailbox]: NOT started — this transport has no mailbox '
          '(${transport.runtimeType})',
    );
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
      final m = mailbox;
      if (m != null) {
        m.nudgeDrain();
        unawaited(startWithLiveRelays(m));
      }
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
