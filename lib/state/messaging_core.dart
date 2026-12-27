import 'package:meta/meta.dart' show visibleForTesting;
import 'dart:async';
import 'dart:convert';
import 'dart:io' show FileSystemException, OSError;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:uuid/uuid.dart';

import '../core/async_read_scope.dart';
import '../core/boot_session_clock_native.dart';
import '../core/ids.dart';
import '../core/local_showing_clock.dart';
import '../core/elapsed_clock.dart';
import '../core/filesystem_errors.dart';
import '../core/async_tasks.dart';
import '../core/diagnostic_journal.dart';
import '../core/diagnostic_background.dart';
import '../core/error_journal.dart';
import '../crypto/blake3.dart';
import '../data/node/embedded_node.dart' show BootstrapPeerCfg, EmbeddedNode;
import '../data/node/device_delegation_health.dart';
import '../data/node/yggdrasil.dart' show isYggdrasilTransport;
import '../data/node/yggdrasil_contacts.dart';
import '../data/transport/bootstrap_invite.dart';
import '../data/storage/file_store.dart'
    show
        StoredContentManifestReads,
        StoredFileGeometryReader,
        StoredFileRepair,
        StoredFileRepairResult,
        VerifiedFilePieceWrites,
        kMaxStoredFileBytes;
import '../data/storage/storage.dart';
import '../data/storage/local_history_retention_clock.dart';
import '../data/storage/local_notification_clock.dart';
import '../data/storage/local_history_media_window.dart';
import '../data/storage/message_batch_store.dart';
import '../data/storage/message_rows_reader.dart';
import '../data/transport/device_pairing_overlay.dart';
import '../data/transport/nostr_mail.dart' show NostrChatRoute;
import '../data/transport/veil_mailbox.dart' show MailboxPeerUnresolved;
import '../data/transport/veil_transport.dart';
import '../data/transport/stream_write_idle.dart';
import '../data/transport/content_stream_credit.dart';
import '../data/transport/wire_envelope.dart';
import '../data/transport/large_frame.dart';
import '../domain/device_history_ask.dart' show kHeavyHistoryMediaUntilKey;
import '../domain/device_sync.dart';
import '../domain/browser_call_signal.dart';
import '../domain/call_signal.dart';
import '../domain/group_call.dart';
import '../domain/group_content.dart';
import '../domain/chat.dart';
import '../domain/message_history_order.dart';
import '../domain/profile_avatar.dart';
import '../domain/peer_authorization.dart';
import '../domain/clear_policy.dart';
import '../domain/clear_request.dart';
import '../domain/chat_folder.dart';
import '../domain/disappearing_messages.dart';
import '../domain/inline_custom_emoji.dart';
import '../domain/message_edit.dart';
import '../domain/content_manifest.dart';
import '../domain/file_names.dart' show isSafeFileLabel;
import '../domain/content_transfer.dart';
import '../data/serve_source.dart';
import '../domain/event.dart';
import '../domain/file_download_policy.dart';
import '../domain/file_transfer.dart';
import '../domain/media_file_name.dart';
import '../domain/p2p_policy.dart';
import '../domain/verified_device_contact.dart' show policyContactFor;
import '../domain/space_recommendation.dart';
import '../domain/space_join_request.dart';
import '../domain/space_public_feed_transport.dart';
import 'inbound_admission.dart';
import 'delivery_ack_cache.dart';
import 'post_receipt_queue.dart';
import 'mailbox_service.dart' show MailboxSink;
import 'ratchet_persistence.dart';
import 'sticker_message.dart';
import 'vnote_message.dart';
import 'voice_message.dart';
import 'package:xveil/core/log.dart';
import 'mailbox_deposit_gate.dart';

part 'messaging_support.dart';
part 'messaging_profile.dart';
part 'messaging_local_chat.dart';
part 'messaging_conversation_admin.dart';
part 'messaging_attestation.dart';
part 'messaging_replication.dart';
part 'messaging_replication_expiry.dart';
part 'messaging_edit_expiry.dart';
part 'messaging_expiry_lifecycle.dart';
part 'messaging_peer_expiry.dart';
part 'messaging_inbound_expiry.dart';
part 'messaging_group_receipts.dart';
part 'messaging_group_source.dart';
part 'messaging_group_content.dart';
part 'messaging_contacts.dart';
part 'messaging_peer_sync.dart';
part 'messaging_mutations.dart';
part 'messaging_device_mirror.dart';
part 'messaging_own_history.dart';
part 'messaging_own_history_batch.dart';
part 'messaging_outbox.dart';
part 'messaging_call_route_supersession.dart';
part 'messaging_realtime_control.dart';
part 'messaging_mailbox_delivery.dart';
part 'messaging_message_delivery.dart';
part 'messaging_file_transfer.dart';
part 'messaging_content_availability.dart';
part 'messaging_download_resume.dart';
part 'messaging_content_serving.dart';
part 'messaging_content_fetching.dart';
part 'messaging_content_stream_lifecycle.dart';
part 'messaging_content_server.dart';
part 'messaging_content_pull.dart';
part 'messaging_content_publish.dart';
part 'messaging_content_receive.dart';
part 'messaging_inbound_dispatch.dart';
part 'messaging_large_frames.dart';

/// A stored relationship transition, local or mirrored. This is a UI refresh
/// hint; callers must still check current consent before network admission.
typedef ContactStatusChange = ({NodeId peer, ContactStatus status});

/// Wires the [VeilTransport] inbound stream into [Storage] and exposes a send
/// path. Persists every message, then signals [changes] so the read providers
/// refresh. Intentionally Riverpod-free (no Ref) — it owns a plain broadcast
/// stream, which keeps it testable and avoids invalidating providers from
/// async stream callbacks.
class MessagingService {
  final _avatarRequestedAt = <String, DateTime>{};
  final _avatarRepliedAt = <String, DateTime>{};
  Future<void> _avatarMutationTail = Future.value();

  /// The live-resend delay one frame actually waits, for the test that pins
  /// the SPREAD.
  ///
  /// The ladder is per frame and saturates: past about six attempts every
  /// pending frame waits the same ten minutes, so frames queued together come
  /// due together and one pass emits the lot. Measured on the phone against
  /// three offline contacts: four bursts of 1100-1600 sends inside 6-7 seconds
  /// while the ticks between them were three sends a minute.
  ///
  /// `durable_redrive_test` pins the ladder itself and would stay green with
  /// the offset deleted — it only ever advances the clock far enough for one
  /// frame. A named seam, because the spread is a property of the DELAY and
  /// standing up a live outbox to observe it would test the plumbing instead.
  @visibleForTesting
  static int debugLiveResendDelayMs(int delayMs, String frameId) =>
      _MessagingOutbox._jittered(delayMs, frameId);

  /// The unresolved-peer backoff ceiling and the lifetime of the frames it
  /// governs, for the test that holds them together.
  ///
  /// The ceiling was raised to six hours because a blind re-check of a device
  /// that cannot be sealed for was the largest line in an idle phone's
  /// traffic — bursts of ~120 sends, ~93% of its send events. Six hours is
  /// also how long a frame lives, so a frame gets at most one blind re-check
  /// inside its own lifetime. The comment beside the constant says it plainly:
  /// "Dart has no compile-time assert to hold those two numbers together;
  /// they are joined here by name only."
  @visibleForTesting
  static Duration get debugPeerUnresolvedCap =>
      _MessagingMailboxDelivery._peerUnresolvedCap;

  @visibleForTesting
  static Duration get debugReplicationMaxAge =>
      _MessagingOutbox._replicationMaxAge;

  /// Put [peerHex] into the unresolved-peer backoff, as a failed resolve does.
  @visibleForTesting
  void debugArmPeerBackoff(String peerHex, Duration wait) {
    _mailboxDelivery.debugArmBackoff(peerHex, wait);
  }

  /// Whether a deposit for [peerHex] is currently suppressed.
  @visibleForTesting
  bool debugDepositSuppressed(String peerHex) =>
      _mailboxDelivery.suppressedByBackoff(peerHex, 'test');

  /// What an authenticated delivery from [peerHex] does to that backoff.
  @visibleForTesting
  void debugNotePeerReachable(String peerHex) {
    _mailboxDelivery.notePeerReachable(peerHex);
  }

  MessagingService(
    this._transport,
    this._storage, {
    this._anonymous = false,
    PeerDeviceAuthorizationHandle? deviceAuthorization,
    DateTime Function()? now,
    DateTime Function()? retryNow,
    Future<BootSessionClock?> Function()? downloadBootClock,
    LocalHistoryRetentionClock? notificationClock,
    LocalHistoryRetentionClock? historyMediaClock,
    Duration? contentReRequestInterval,
    Duration? contentPacing,
    int? contentServeBatch,
    bool? plainFileStream,
    Duration? streamPayloadIdleTimeout,
    Duration? streamRangeStallAbandon,
    Duration? streamRangeHedgeAfter,
    int? streamPullMaxAttempts,
    int? streamRangeParallelism,
    int? streamRangeTargetBytes,
    bool? streamRangeEnabled,
    Duration? streamOpenWriteGrace,
    Duration? streamRequestTimeout,
    Duration destinationIoTimeout = const Duration(seconds: 15),
    Future<bool?> Function(NodeId peer)? p2pStreamAllowed,
    Future<String?> Function(String path)? videoThumbMaker,
    Future<String?> Function(Uint8List bytes)? imageThumbMaker,
  }) : _deviceAuthorization =
           deviceAuthorization ??
           switch (_transport) {
             final PeerDeviceAuthorizationHandle verifier => verifier,
             _ => null,
           },
       _now = now ?? DateTime.now,
       _retryNow = retryNow ?? now ?? _startRetryClock(),
       _downloadBootClockReader =
           downloadBootClock ?? discoverNativeBootSessionClock,
       _notificationClock = LocalNotificationClock(
         notificationClock ?? LocalHistoryRetentionClock(wallClock: now),
       ),
       _heavyHistoryMediaWindow = LocalHistoryMediaWindow(
         historyMediaClock ?? LocalHistoryRetentionClock(wallClock: now),
       ),
       _contentReRequestInterval =
           contentReRequestInterval ?? const Duration(seconds: 20),
       _contentPacing = contentPacing ?? _configuredContentPacing(),
       _contentServeBatch = _clampContentServeBatch(
         contentServeBatch ?? _configuredContentServeBatch(),
       ),
       _plainFileStream = plainFileStream ?? _plainFileStreamDartDefine,
       _streamPayloadIdleTimeout =
           streamPayloadIdleTimeout ?? _configuredStreamPayloadIdleTimeout(),
       _streamRangeStallAbandon =
           streamRangeStallAbandon ?? _configuredStreamRangeStallAbandon(),
       _streamRangeHedgeAfter =
           streamRangeHedgeAfter ?? _configuredStreamRangeHedgeAfter(),
       _streamPullMaxAttempts =
           streamPullMaxAttempts ?? _defaultStreamPullMaxAttempts,
       _streamRangeParallelism = _clampStreamRangeParallelism(
         streamRangeParallelism ?? _defaultStreamRangeParallelism,
       ),
       _explicitRangeFanout =
           streamRangeParallelism != null ||
           _streamRangeParallelismDartDefine > 0,
       _streamRangeTargetBytes = _clampStreamRangeTargetBytes(
         streamRangeTargetBytes ?? _defaultStreamRangeTargetBytes,
       ),
       _streamRangeEnabled =
           streamRangeEnabled ?? _streamRangeEnabledDartDefine,
       _streamOpenWriteGrace =
           streamOpenWriteGrace ?? _configuredStreamOpenWriteGrace(),
       _streamRequestTimeout =
           streamRequestTimeout ?? _configuredStreamRequestTimeout(),
       _contentStreams = _MessagingContentStreamLifecycle(destinationIoTimeout),
       _p2pStreamsEnabled = p2pStreamAllowed != null,
       _streamPolicy = p2pStreamAllowed ?? _denyP2PStream,
       _videoThumbMaker = videoThumbMaker ?? _noVideoThumb,
       _imageThumbMaker = imageThumbMaker ?? _noImageThumb;

  /// Wall-clock source, injectable so stale-transfer eviction is testable
  /// without real delays. Defaults to [DateTime.now].
  final DateTime Function() _now;

  // In-memory retries use elapsed time in production. An injected wall clock
  // drives both clocks in tests unless the retry clock is also supplied.
  final DateTime Function() _retryNow;
  final Future<BootSessionClock?> Function() _downloadBootClockReader;
  final LocalNotificationClock _notificationClock;
  final LocalHistoryMediaWindow _heavyHistoryMediaWindow;

  static DateTime Function() _startRetryClock() => startElapsedClock();

  final VeilTransport _transport;
  final Storage _storage;
  final PeerDeviceAuthorizationHandle? _deviceAuthorization;
  final bool _p2pStreamsEnabled;
  final Future<bool?> Function(NodeId peer) _streamPolicy;

  Future<bool> _p2pStreamAllowed(NodeId peer) async =>
      await _streamPolicy(peer) == true;

  /// Local consent only. This never prepares a route, requests a grant,
  /// or checks whether the peer holds a particular attachment.
  Future<bool?> inspectDirectPullPolicy(NodeId peer) =>
      _inspectPullPolicy(peer, () => !_disposed);

  Future<bool?> _inspectPullPolicy(NodeId peer, bool Function() active) async {
    try {
      if (_disposed || !active()) return null;
      final own = await isOwnDevice?.call(peer) ?? false;
      if (_disposed || !active()) return null;
      if (own) return true;
      if (!_p2pStreamsEnabled || _anonymous) return false;
      final decision = await _streamPolicy(peer);
      return !_disposed && active() ? decision : null;
    } catch (_) {
      return null;
    }
  }

  final Future<String?> Function(String path) _videoThumbMaker;
  final Future<String?> Function(Uint8List bytes) _imageThumbMaker;

  late final _MessagingConversationAdmin _conversationAdmin =
      _MessagingConversationAdmin(this);
  late final _MessagingAttestation _attestation = _MessagingAttestation(this);
  late final _MessagingReplication _replication = _MessagingReplication(this);
  late final _MessagingLargeFrames _largeFrames = _MessagingLargeFrames(this);
  late final _postReceipts = PostReceiptQueue(
    onError: (error, _) => devLog(
      () => 'xVeil[recv]: post receipt send FAILED (${error.runtimeType})',
    ),
  );
  late final _roomReceipts = PostReceiptQueue(
    maxConcurrent: 4,
    onError: (error, _) => devLog(
      () => 'xVeil[group-call]: receipt failed (${error.runtimeType})',
    ),
  );
  late final _endpointReceipts = PostReceiptQueue(
    maxConcurrent: 4,
    onError: (error, _) => devLog(
      () => 'xVeil[p2p]: endpoint receipt failed (${error.runtimeType})',
    ),
  );
  late final _groupReceiptQueue = PostReceiptQueue(
    maxConcurrent: 4,
    onError: (error, _) => devLog(
      () =>
          'xVeil[group]: committed receipt send FAILED (${error.runtimeType}); sender retry retained',
    ),
  );
  late final _contentReceiptQueue = PostReceiptQueue(
    maxConcurrent: 2,
    onError: (error, _) => devLog(
      () => 'xVeil[content]: delivery receipt send FAILED (${error.runtimeType})',
    ),
  );
  late final _groupSourceQueue = PostReceiptQueue(
    maxBytes: 512 * 1024,
    maxConcurrent: 4,
    onError: (error, _) => devLog(
      () =>
          'xVeil[group]: initial send FAILED (${error.runtimeType}); durable retry retained',
    ),
  );
  late final _documentSourceQueue = PostReceiptQueue(
    maxBytes: 512 * 1024,
    maxConcurrent: 4,
    onError: (error, _) => devLog(
      () =>
          'xVeil[document]: initial send FAILED (${error.runtimeType}); durable retry retained',
    ),
  );
  late final _contactResponseQueue = PostReceiptQueue(
    maxConcurrent: 4,
    onError: (error, _) => devLog(
      () =>
          'xVeil[contacts]: response send FAILED (${error.runtimeType}); durable retry retained',
    ),
  );
  late final _MessagingGroupContent _groupContent = _MessagingGroupContent(
    this,
  );
  late final _MessagingContacts _contacts = _MessagingContacts(this);
  late final _MessagingPeerSync _peerSync = _MessagingPeerSync(this);
  late final _MessagingMutations _mutations = _MessagingMutations(this);
  late final _MessagingDeviceMirror _deviceMirror = _MessagingDeviceMirror(
    this,
  );
  late final _MessagingOwnHistory _ownHistory = _MessagingOwnHistory(this);

  /// Installed with the active device-group bindings. Pages use the same
  /// builders/appliers as live mirrors, without republishing them to the log.
  Future<DeviceSyncEvent> Function(NodeId peer, Message message)?
  ownHistoryEncode;
  Future<void> Function(DeviceSyncEvent event)? _ownHistoryApply;
  Future<void> Function(DeviceSyncEvent event)? get ownHistoryApply =>
      _ownHistoryApply;
  set ownHistoryApply(Future<void> Function(DeviceSyncEvent event)? value) {
    _ownHistoryApply = value;
    // Rebinding or overriding the ordinary applier also invalidates its
    // prepared counterpart. A host installs the matching pair together.
    ownHistoryApplyPrepared = null;
  }

  Future<void> Function(DeviceSyncEvent event, PreparedMessageWrites writes)?
  ownHistoryApplyPrepared;

  /// The active group host has installed its callbacks and loaded the verifier
  /// documents. start() can precede that readiness, so don't wait for the next
  /// 30-second history poll. A stale host cannot wake a replacement's binding.
  void onOwnDeviceHistoryReady(Object owner) {
    if (_disposed || !identical(groupBindingsOwner, owner)) return;
    _ownHistoryBindingsReady = true;
    _ownHistory.retireStaleBindings();
    _expiryLifecycle.request();
  }

  late final _MessagingOutbox _outbox = _MessagingOutbox(this);
  late final _MessagingInboundExpiry _inboundExpiry = _MessagingInboundExpiry(
    this,
  );

  late final _MessagingExpiryLifecycle _expiryLifecycle =
      _MessagingExpiryLifecycle(this);
  late final _MessagingRealtimeControl _realtimeControl =
      _MessagingRealtimeControl(this);
  late final _MessagingMailboxDelivery _mailboxDelivery =
      _MessagingMailboxDelivery(
        retryNow: _retryNow,
        ownDevice: (peer) =>
            isOwnDevice == null ? null : _isSiblingDevice(peer),
      );

  /// One of my OTHER devices by its device id — not the identity address,
  /// which every device of mine answers to and which the mailbox still serves.
  Future<bool> _isSiblingDevice(NodeId peer) async {
    final self = await selfIdentityHex?.call();
    if (self != null && peer.hex == self) return false;
    return await isOwnDevice?.call(peer) ?? false;
  }

  late final _MessagingMessageDelivery _messageDelivery =
      _MessagingMessageDelivery(this);
  late final _MessagingFileTransfer _fileTransfer = _MessagingFileTransfer(
    this,
  );
  late final _MessagingContentAvailability _contentAvailability =
      _MessagingContentAvailability(this);
  late final _MessagingDownloadResume _downloadResume =
      _MessagingDownloadResume(this);
  late final _MessagingContentServing _contentServing =
      _MessagingContentServing(this);
  late final _MessagingContentFetching _contentFetching =
      _MessagingContentFetching(this);
  final _MessagingContentStreamLifecycle _contentStreams;
  final _pendingManifestRoutes = <NodeId, Set<Completer<void>>>{};
  final _checkingManifestRoutes = <NodeId>{};

  Future<void> _checkManifestRoute(NodeId peer) async {
    if (!_checkingManifestRoutes.add(peer)) return;
    final pending = _pendingManifestRoutes[peer];
    try {
      final peers = await _transport.peers().timeout(const Duration(seconds: 1));
      if (!_disposed &&
          identical(pending, _pendingManifestRoutes[peer]) &&
          peers.any((p) => p.nodeId == peer && p.isActive)) {
        _notifyManifestRoute(peer);
      }
    } catch (_) {
      // A failed observation leaves the current handshake intact.
    } finally {
      _checkingManifestRoutes.remove(peer);
    }
  }

  void _notifyManifestRoute(NodeId peer) {
    final pending = _pendingManifestRoutes.remove(peer);
    if (pending == null) return;
    for (final waiter in pending) {
      waiter.complete();
    }
  }

  /// Whether this identity routes over the onion rendezvous (sender-location
  /// hidden). Fixed per identity at boot from its roster `anonymous` flag — an
  /// anonymous identity sends EVERYTHING (messages, acks, accepts, file frames)
  /// anonymously and never over clearnet, so no single frame leaks its network
  /// location. An undeliverable frame stays un-acked and is retried, never
  /// degraded to a clearnet send (see [VeilTransport.send]).
  final bool _anonymous;

  /// This identity's local anonymity posture (per-identity boot flag). The call
  /// negotiator reads it to choose the media path — see [CallSignal] and the
  /// design doc's transport matrix (anon → onion, mixed → relay, direct → P2P).
  bool get isAnonymousIdentity => _anonymous;

  DevicePairingOverlay? _devicePairingOverlay;
  DevicePairingOverlay get devicePairingOverlay => _devicePairingOverlay ??=
      DevicePairingOverlay(
        sign: (bytes) async {
          final toml = await _storage.loadNodeConfig();
          if (toml == null || _disposed) {
            throw StateError('device key unavailable');
          }
          return EmbeddedNode.signMessage(toml, bytes);
        },
        send: _sendPairingFreshness,
      );

  Future<void> _sendPairingFreshness(
    NodeId destination,
    String body, {
    required int replyId,
    required bool wantReply,
    required bool Function() current,
  }) async {
    if (!current() || _disposed) return;
    final wire = WireEnvelope(WireKind.deviceLinkFreshness, body).encode();
    await _requireDurableRatchet();
    await _reserveRatchetSendWindow(destination);
    if (!current() || _disposed) return;
    if (replyId != 0) {
      await _transport.sendReply(replyId, wire);
    } else if (!_anonymous && body.startsWith(PairingChannel.prefix)) {
      final transport = _transport;
      if (PairingChannel.relayRetry(body) &&
          transport is RelayRetryTransport &&
          wire.length <= RelayRetryTransport.maxPayloadBytes) {
        await (transport as RelayRetryTransport).sendRetryViaRelay(
          destination,
          wire,
        );
      } else {
        await transport.send(destination, wire);
      }
    } else if (wantReply) {
      // The receiver may be behind NAT and has no contact session yet. Use its
      // published rendezvous instead of probing for a direct alias, and carry
      // a return route for the temporary identity at the other end.
      await _transport.sendWithReply(destination, wire);
    } else {
      await _transport.send(destination, wire, anonymous: true);
    }
    await _persistRatchet('pairing');
  }

  final _browserCalls =
      StreamController<({NodeId peer, BrowserCallSignal signal})>.broadcast();
  Stream<({NodeId peer, BrowserCallSignal signal})> get browserCalls =>
      _browserCalls.stream;

  /// Detect an open WebRTC chat without ever confirming a visible ring.
  /// A late challenge cannot switch an already selected native call.
  Future<bool> hasLiveBrowserCallPeer(
    NodeId peer, {
    required bool video,
    required Future<bool> Function() allows,
    required bool Function() isCurrent,
    Duration timeout = const Duration(milliseconds: 1500),
  }) async {
    final request = BrowserCallSignal.probe(const Uuid().v4(), video);
    final reply = Completer<bool>();
    var probing = true;
    void finish(bool found) {
      if (!reply.isCompleted) reply.complete(found);
    }

    final subscription = browserCalls.listen((event) {
      if (event.peer != peer || event.signal.id != request.id) return;
      if (event.signal.kind == 'check') finish(true);
      if (event.signal.kind == 'end') finish(false);
    }, onDone: () => finish(false));
    try {
      unawaited(sendBrowserCallSignal(
        peer, request, allows: allows,
        isCurrent: () => probing && isCurrent(),
      ).then<void>((sent) {
        if (!sent) finish(false);
      }, onError: (Object _) => finish(false)));
      final found = await reply.future.timeout(timeout, onTimeout: () => false);
      probing = false;
      if (!found || !isCurrent()) return false;
      // Retire the silent challenge before opening the media permission UI.
      // Only a new, user-confirmed call can send a matching live response.
      return await sendBrowserCallSignal(
        peer, request.end, allows: allows, isCurrent: isCurrent,
      ).timeout(timeout, onTimeout: () => false);
    } catch (_) {
      return false;
    } finally {
      probing = false;
      await subscription.cancel();
    }
  }

  /// Ephemeral signaling. No mailbox, persisted retry or direct route warming.
  Future<bool> sendBrowserCallSignal(
    NodeId peer,
    BrowserCallSignal signal, {
    required Future<bool> Function() allows,
    required bool Function() isCurrent,
  }) async {
    if (_anonymous || _disposed || !isCurrent()) return false;
    final consent = await _realtimeControl._readContactConsent(peer);
    if (consent == null || consent.contact?.status != ContactStatus.accepted) {
      return false;
    }
    bool current() =>
        _realtimeControl._consentCurrent(peer, consent.epoch) && isCurrent();
    if (!current() || !await allows() || !current()) return false;
    var admitted = false;
    await _send(
      peer,
      signal.encode(),
      requireIdentityAddress: true,
      warmDirectRoute: false,
      cancelOnDispose: true,
      admitTransport: () => admitted = current(),
    );
    return admitted;
  }

  /// Set by the call service to receive inbound [WireKind.callSignal] frames
  /// (offer/answer/reject/cancel/busy/end/renegotiate/transportInfo). Fires only
  /// for accepted contacts; a durable signal is ACKed/deduplicated at the
  /// synchronous consumer handoff. Null when no call service is attached —
  /// unseen signals then remain unacknowledged and can retry after attachment.
  void Function(NodeId peer, CallSignal signal)? get onCallSignal =>
      _realtimeControl.onCallSignal;

  set onCallSignal(void Function(NodeId peer, CallSignal signal)? callback) {
    _realtimeControl.onCallSignal = callback;
  }

  /// The call service may admit a device without a separate contact row when
  /// it proves knowledge of this device's live, E2E-delivered call id. Relayed
  /// frames carry claimed provenance even when the answer is genuine.
  bool Function(NodeId peer, CallSignal signal)? acceptsCallDeviceSignal;

  Future<NodeId> localDeviceId() => _transport.nodeId();

  void pinCallReplyDevice(String callId, NodeId identity, NodeId device) =>
      _realtimeControl.pinCallReplyDevice(callId, identity, device);

  /// Attached by the P2P endpoint service: an inbound
  /// A contact asking what translation or speech models this device holds.
  ///
  /// Answering is the service's decision, not this layer's: the set of
  /// languages a device carries is information about the person, and there is
  /// a setting for whether to give it out.
  void Function(NodeId peer)? onModelInventoryRequest;

  /// A contact's answer to that question — a JSON list of offer rows. The
  /// service matches it against a question this device actually asked.
  void Function(NodeId peer, String bodyJson)? onModelInventoryOffer;

  /// [WireKind.p2pEndpoints] direct-endpoint exchange ([bodyJson]) from an
  /// accepted [peer]. The service applies the LOCAL P2P policy before dialing
  /// anything or replying with its own endpoints — transport admission here
  /// only guarantees the sender is an accepted contact. Dropped when unset.
  void Function(NodeId peer, String bodyJson)? get onP2PEndpoints =>
      _realtimeControl.onP2PEndpoints;

  set onP2PEndpoints(void Function(NodeId peer, String bodyJson)? callback) {
    _realtimeControl.onP2PEndpoints = callback;
  }

  /// Whoever currently owns the group-layer callbacks below.
  ///
  /// In all-online this service belongs to ONE identity and lives for the whole
  /// session, while the group service is built for the ACTIVE identity and is
  /// disposed on every switch. Its callbacks stayed attached, so the next frame
  /// that arrived here was handed to a disposed service — it could still write
  /// storage and then throw on a closed controller, with durable frames already
  /// acknowledged and deduplicated by that point.
  ///
  /// The token is what makes detaching safe: a build that is going away must
  /// only clear callbacks that are still ITS OWN, never ones a newer build has
  /// since installed on this same service.
  Object? _groupBindingsOwner;
  bool _ownHistoryBindingsReady = false;
  Object? get groupBindingsOwner => _groupBindingsOwner;
  set groupBindingsOwner(Object? owner) {
    if (!identical(_groupBindingsOwner, owner)) {
      _ownHistoryBindingsReady = false;
    }
    _groupBindingsOwner = owner;
  }

  final Set<Future<void> Function()> _shutdownTasks = {};

  /// Riverpod disposal cannot await. A provider registers its asynchronous
  /// cleanup here so the session owner can join it before closing storage.
  /// Share concurrent attempts, but remove ownership only on confirmed
  /// success. A provider's bounded close can time out while native/storage
  /// retirement is still running; the session must be able to join it later.
  Future<void> Function() registerShutdownTask(
    Future<void> Function() cleanup,
  ) {
    if (_disposed) throw StateError('messaging is disposing');
    Future<void>? closing;
    late Future<void> Function() close;
    close = () {
      final active = closing;
      if (active != null) return active;
      late final Future<void> attempt;
      attempt = Future<void>.sync(cleanup).then<void>(
        (_) => _shutdownTasks.remove(close),
        onError: (Object error, StackTrace stack) {
          if (identical(closing, attempt)) closing = null;
          Error.throwWithStackTrace(error, stack);
        },
      );
      closing = attempt;
      // onDispose callers cannot await. Observe the failure without changing
      // the result for an explicit waiter or discarding the retained owner.
      unawaited(
        attempt.then<void>(
          (_) {},
          onError: (Object error, StackTrace stack) {
            errorJournal.record(
              kind: 'session-provider-shutdown',
              error: error,
              stack: stack,
              atMs: DateTime.now().millisecondsSinceEpoch,
            );
          },
        ),
      );
      return attempt;
    };
    _shutdownTasks.add(close);
    return close;
  }

  /// Attached by the group layer: an inbound group snapshot ([bundleJson]) from
  /// an accepted [peer]. True only after the snapshot is durably applied or
  /// an authorized no-op request is handled; false leaves it retryable.
  FutureOr<bool> Function(NodeId peer, String bundleJson)? onGroupEntry;

  /// Consent-first Space lifecycle frames. Both are delivered only for an
  /// accepted contact; the Space layer validates sender/target/id and persists
  /// the proposal or applies the decision.
  Future<void> Function(NodeId peer, String inviteJson)? onSpaceInvite;
  Future<void> Function(NodeId peer, String decisionJson)?
  onSpaceInviteDecision;

  /// Capability-bound public Space join frames may cross the contact boundary.
  /// The callbacks return true only after the Space layer has validated and
  /// durably persisted the exact ticket/request, which is the ACK gate.
  Future<bool> Function(NodeId peer, String requestJson)? onSpaceJoinRequest;
  Future<bool> Function(NodeId peer, String decisionJson)? onSpaceJoinDecision;
  Future<bool> Function(NodeId peer, String appealJson)?
  onSpaceModerationAppeal;
  Future<bool> Function(NodeId peer, String decisionJson)?
  onSpaceModerationAppealDecision;
  Future<bool> Function(NodeId peer, String reportJson)? onSpaceAbuseReport;
  Future<bool> Function(NodeId peer, String decisionJson)?
  onSpaceAbuseReportDecision;

  /// Space-layer admission for a recommendation card. Contact consent and the
  /// receiver-wide opt-out are enforced here; this callback additionally
  /// suppresses cards for a Space already held/joined by the recipient.
  Future<bool> Function(NodeId peer, SpaceRecommendationCard card)?
  onSpaceRecommendation;

  /// Attached by shared-document replication. Both whole and reassembled
  /// frames reach this callback only from accepted contacts; the document
  /// layer then verifies root/control signatures and membership epochs. True
  /// means terminal (applied OR permanently rejected) and permits ACK. False
  /// means local persistence was unavailable, so the durable sender must retry.
  Future<bool> Function(NodeId peer, String frameJson)? onCloudDocumentFrame;

  /// Attached by the group layer: an inbound signed content-fetch request
  /// (groups content path). NOT contact-gated — the signed membership proof
  /// inside IS the authorization, judged by the group layer (silent drop when
  /// unauthorized or unset).
  void Function(NodeId peer, String requestJson)? onGroupContentRequest;

  /// A live-only completion receipt for an earlier signed group content
  /// request. The group layer matches it to bounded RAM state and silently
  /// drops invalid/non-member sources; no ACK or durable record is created.
  void Function(NodeId peer, String receiptJson)? onGroupContentReceipt;

  /// Live-only public Space feed object path. The group layer performs all
  /// signature/hash/quota/pending-request checks; messaging only preserves the
  /// authenticated transport source and keeps these frames out of chat/outbox.
  Future<void> Function(NodeId peer, String requestJson)?
  onSpacePublicFeedRequest;
  void Function(NodeId peer, String chunkJson)? onSpacePublicFeedChunk;

  /// Live-only request for a public-media `(peer, CID)` stream grant. The
  /// Space layer authenticates the exact descriptor/feed reference; messaging
  /// only preserves the source and pre-authorizes the matching response path.
  Future<void> Function(NodeId peer, String requestJson)?
  onSpacePublicMediaGrantRequest;

  /// A scoped holder hint can shorten a pending fetch delay. It never
  /// authorizes a pull or substitutes for verification of the bytes.
  void Function(NodeId peer, String contentId)? onGroupContentOffer;

  /// Fired only after a membership-scoped blob is fully hash-verified and
  /// durably stored. [sources] contains the actual stream sources that supplied
  /// verified bytes, not every member that was merely eligible.
  Future<void> Function(String contentId, Set<NodeId> sources)?
  onGroupContentVerifiedSources;

  /// Receives ordinary local 1:1 writes for projection to this identity's
  /// other devices. Mirrored writes never re-fire it.
  FutureOr<void> Function(NodeId peer, Message stored)? get onMessageStored =>
      _deviceMirror.onMessageStored;

  void Function(NodeId peer, String msgId, MessageStatus status)?
  get onMessageStatusChanged => _deviceMirror.onMessageStatusChanged;

  set onMessageStatusChanged(
    void Function(NodeId peer, String msgId, MessageStatus status)? callback,
  ) {
    _deviceMirror.onMessageStatusChanged = callback;
  }

  set onMessageStored(
    FutureOr<void> Function(NodeId peer, Message stored)? callback,
  ) {
    _deviceMirror.onMessageStored = callback;
  }

  /// Receives an erase performed HERE, for projection to the other devices.
  FutureOr<void> Function(NodeId peer, String msgId)? get onMessageDeleted =>
      _deviceMirror.onMessageDeleted;

  set onMessageDeleted(
    FutureOr<void> Function(NodeId peer, String msgId)? callback,
  ) {
    _deviceMirror.onMessageDeleted = callback;
    if (callback != null && !_disposed) {
      unawaited(retryPendingMessageDeletions());
    }
  }

  /// Retry durable local deletion effects after a commit fault or reconnect.
  Future<int> retryPendingMessageDeletions() =>
      _mutations.retryPendingDeletions();

  Future<void> Function(NodeId peer, List<String> ids)?
  publishObservedMessageDeletions;

  Future<void> applyObservedMessageDeletions(NodeId peer, Set<String> ids) =>
      _deviceMirror.applyObservedDeletions(peer, ids);

  /// Erase a message because one of this identity's other devices erased it.
  Future<void> applyMirroredDelete({
    required NodeId peer,
    required String msgId,
  }) => _deviceMirror.applyDelete(peer: peer, msgId: msgId);

  /// Receives a text replaced HERE, for projection to the other devices.
  /// Editing and incoming ACKs await durable local publication, not networking.
  FutureOr<void> Function(
    NodeId peer,
    String msgId,
    String body,
    List<InlineCustomEmoji> customEmoji,
  )?
  get onMessageEdited => _deviceMirror.onMessageEdited;

  set onMessageEdited(
    FutureOr<void> Function(
      NodeId peer,
      String msgId,
      String body,
      List<InlineCustomEmoji> customEmoji,
    )?
    callback,
  ) {
    _deviceMirror.onMessageEdited = callback;
  }

  /// Replace a message's text because one of this identity's devices did.
  Future<void> applyMirroredEdit({
    required NodeId peer,
    required String msgId,
    required String body,
    int? seq,
    List<InlineCustomEmoji> customEmoji = const [],
  }) => _deviceMirror.applyEdit(
    seq: seq,
    peer: peer,
    msgId: msgId,
    body: body,
    customEmoji: customEmoji,
  );

  /// Empty a conversation because one of this identity's other devices did.
  Future<void> applyMirroredClear({
    required NodeId peer,
    required String author,
    required int seq,
    required Map<String, int> watermark,
    required int atMs,
  }) => _deviceMirror.applyClear(
    peer: peer,
    author: author,
    seq: seq,
    watermark: watermark,
    atMs: atMs,
  );

  /// Idempotently project a message received from another local device.
  /// Move a MIRRORED message on to the status a sibling reports.
  ///
  /// Deliberately separate from [applyMirroredMessage], which refuses a
  /// message it already holds: a status arrives precisely FOR a message we
  /// already hold, and the early return is what kept the sibling's copy on one
  /// tick forever.
  Future<void> applyMirroredMessageStatus({
    required NodeId peer,
    required String msgId,
    required MessageStatus status,
  }) => _deviceMirror.applyMessageStatus(
    peer: peer,
    msgId: msgId,
    status: status,
  );

  Future<bool> applyMirroredMessage({
    PreparedMessageAppender? appendPrepared,
    PreparedOrderingAdopter? adoptPrepared,
    String? author,
    int? seq,
    bool? positionVerified,
    bool readSequencePortable = false,
    bool reflectedEdit = false,
    String? replyToId,
    String? forwardedFrom,
    required NodeId peer,
    required String msgId,
    required MessageDirection direction,
    MessageStatus? status,
    required String body,
    required int tsMs,
    String? fileContentId,
    String? fileName,
    int? fileSize,
    String? thumb,
    List<InlineCustomEmoji> customEmoji = const [],
  }) => _deviceMirror.applyMessage(
    appendPrepared: appendPrepared,
    adoptPrepared: adoptPrepared,
    author: author,
    seq: seq,
    positionVerified: positionVerified,
    readSequencePortable: readSequencePortable,
    reflectedEdit: reflectedEdit,
    replyToId: replyToId,
    forwardedFrom: forwardedFrom,
    peer: peer,
    msgId: msgId,
    direction: direction,
    status: status,
    body: body,
    tsMs: tsMs,
    fileContentId: fileContentId,
    fileName: fileName,
    fileSize: fileSize,
    thumb: thumb,
    customEmoji: customEmoji,
  );

  /// Optional authenticated content source supplied by another local device.
  Future<void> Function(String contentId)? get deviceContentPull =>
      _deviceMirror.deviceContentPull;

  set deviceContentPull(Future<void> Function(String contentId)? callback) {
    _deviceMirror.deviceContentPull = callback;
  }

  /// Optional fallback, not the owner of the download or mirrored post.
  /// Refusal must not become an unhandled root-zone error while the normal
  /// conversation peer is still able to deliver the bytes.
  Future<void> _tryDeviceContentPull(String contentId) async {
    final pull = deviceContentPull;
    if (_disposed || pull == null) return;
    try {
      await pull(contentId);
    } catch (error, stack) {
      if (!_disposed) {
        errorJournal.record(
          kind: 'device-content-pull',
          error: error,
          stack: stack,
          atMs: _now().millisecondsSinceEpoch,
        );
      }
    }
  }

  /// Receives local sync-worthy contact preference changes.
  void Function(Contact updated)? get onContactPrefsChanged =>
      _deviceMirror.onContactPrefsChanged;

  set onContactPrefsChanged(void Function(Contact updated)? callback) {
    _deviceMirror.onContactPrefsChanged = callback;
  }

  Future<Contact?> _updateContactPrefs(
    NodeId peer,
    Contact? Function(Contact current) update, {
    bool mirror = true,
  }) => _deviceMirror.updateContactPrefs(peer, update, mirror: mirror);

  /// Whether an own-event echo still represents the latest local write.
  /// The applier checks this synchronously inside its storage write turn.
  bool isCurrentContactPrefsSnapshot(Contact snapshot) =>
      _deviceMirror.isCurrentContactPrefsSnapshot(snapshot);

  /// Apply only the independently versioned policy from my device group.
  Future<bool> applyMirroredContactPolicy(
    NodeId peer,
    DisappearingSetting policy,
  ) => _deviceMirror.applyPolicy(peer, policy);

  /// Merge mirrored preferences while retaining local relationship/P2P state.
  Future<bool> applyMirroredContact({
    required NodeId peer,
    String? name,
    int? mutedUntilMs,
    NotificationMuteMode notificationMuteMode = NotificationMuteMode.none,
    required bool pinned,
    required bool archived,
    int? retentionDays,
    required bool allowPeerDelete,
    required ClearRequestPolicy clearPolicy,

    /// The sibling's view of the retention policy, or null when the event came
    /// from a build that did not carry it — in which case the policy already
    /// held here is kept rather than cleared.
    DisappearingSetting? disappearing,
    bool Function()? shouldApply,
    String? onlyIfLocalPrefsToken,
  }) => _deviceMirror.applyContact(
    peer: peer,
    name: name,
    mutedUntilMs: mutedUntilMs,
    notificationMuteMode: notificationMuteMode,
    pinned: pinned,
    archived: archived,
    retentionDays: retentionDays,
    allowPeerDelete: allowPeerDelete,
    clearPolicy: clearPolicy,
    disappearing: disappearing,
    shouldApply: shouldApply,
    onlyIfLocalPrefsToken: onlyIfLocalPrefsToken,
  );

  /// Attached by the group layer: a group snapshot from a NON-contact sender
  /// (scale-free log sync — members need no pairwise contact handshake). The
  /// group layer requires existing membership or locally saved invitation/join
  /// consent plus the corresponding signed membership grant. Reassembly alone
  /// grants nothing. The same terminal/durable contract as [onGroupEntry].
  FutureOr<bool> Function(NodeId peer, String bundleJson)?
  onGroupEntryFromStranger;

  /// Asks whether NON-contact [peer] already has group sync authority. Also
  /// supplies fragment policy for hosts without a separate RAM-lease callback.
  Future<bool> Function(NodeId peer, String gidHex)? allowStrangerGroupSync;

  /// Only a bounded partial-buffer lease. Full-frame authority remains with
  /// onGroupEntryFromStranger; absent hosts retain the existing sync policy.
  Future<bool> Function(NodeId peer, String gidHex)?
  allowStrangerGroupReassembly;

  /// Asks the identity layer whether [peer] is another device of THIS
  /// identity. A sibling is not a contact and never will be — the identity does
  /// not befriend itself — and every contact-gated decision that forgets to ask
  /// this first treats its own devices as strangers.
  Future<bool> Function(NodeId peer)? isOwnDevice;

  /// The device group's signing key, if any. This address cannot
  /// receive device sync replies. Read once per outbox pass across peers.
  Future<NodeId?> Function()? sovereignAuthority;

  /// The address a PEER knows this identity by, when that differs from the
  /// node this device runs on.
  ///
  /// `_selfHex()` is `transport.nodeId()` — the DEVICE. For an ordinary
  /// identity the two are one string; for a sovereign identity with more than
  /// one device they are not, and everything a peer says about "you" is said
  /// in the identity's name. Installed by the identity layer, like the two
  /// callbacks above, so this layer keeps knowing nothing about device groups.
  Future<String?> Function()? selfIdentityHex;

  /// My other devices, by the DEVICE names they answer to. Installed by the
  /// identity layer; null or empty on a single-device identity.
  Future<List<NodeId>> Function()? myOtherDevices;

  /// Epoch-encrypted group-call frame. Deliberately not contact-gated: the
  /// group layer authenticates the sender, current membership, epoch, AEAD,
  /// signature, replay id and TTL before emitting anything to the call FSM.
  Future<bool> Function(NodeId peer, String frameJson)? onGroupCallSignal;

  /// Ship a signed group content-fetch request to [dst] (the content holder)
  /// durably. The group id in the frame key lets the outbox re-drive to a pure
  /// co-member without opening a general stranger-send gate. Live delivery is
  /// detached after persistence so one offline candidate cannot serialize the
  /// request fanout ahead of reachable seeders. Non-contact holders never ACK
  /// this frame (no membership/read oracle); it retires at the signed request's
  /// own ten-minute freshness deadline.
  Future<void> sendGroupContentRequest(NodeId dst, String requestJson) =>
      _groupContent.sendGroupContentRequest(dst, requestJson);

  /// Live-only counterpart to [sendGroupContentRequest]. It intentionally has
  /// no outbox/mailbox fallback and receives no delivery ACK.
  Future<void> sendGroupContentReceipt(NodeId dst, String receiptJson) =>
      _groupContent.sendGroupContentReceipt(dst, receiptJson);

  /// Send one already-signed+epoch-encrypted group-call signal. Lifecycle
  /// transitions are durable for short outage tolerance; heartbeats are live
  /// only so stale liveness work never accumulates in an outbox/mailbox.
  Future<void> sendGroupCallSignal(
    NodeId dst,
    GroupCallSignal signal,
    String frameJson, {
    bool Function()? canPublish,
  }) => _realtimeControl.sendGroupCallSignal(
    dst,
    signal,
    frameJson,
    canPublish: canPublish,
  );

  /// Allow [peer] to pull membership-authorized group content [cid].
  void grantGroupContentServe(
    NodeId peer,
    String cid, {
    Duration ttl = const Duration(minutes: 10),
    NodeId? groupId,
  }) => _groupContent.grantGroupContentServe(peer, cid, ttl: ttl, groupId: groupId);

  void retainGroupContentGrants(NodeId groupId, bool Function(NodeId) keep) =>
      _groupContent.retainGroupContentGrants(groupId, keep);

  bool _groupServeGranted(NodeId peer, String cid) =>
      _groupContent.groupServeGranted(peer, cid);

  void _allowGroupPullSources(
    String cid,
    Iterable<NodeId> peers, {
    Duration ttl = const Duration(minutes: 10),
  }) => _groupContent.allowGroupPullSources(cid, peers, ttl: ttl);

  bool _groupPullSourceAllowed(NodeId peer, String cid) =>
      _groupContent.groupPullSourceAllowed(peer, cid);

  void _allowPublicPullSources(
    String cid,
    Iterable<NodeId> peers, {
    required Duration ttl,
  }) => _groupContent.allowPublicPullSources(cid, peers, ttl: ttl);

  void _clearGroupPullSources(String cid) =>
      _groupContent.clearGroupPullSources(cid);

  Future<String> registerGroupContent(
    Uint8List bytes, {
    required String name,
  }) => _groupContent.registerGroupContent(bytes, name: name);

  Future<String> registerGroupContentStreaming(
    String name,
    int size,
    Future<Uint8List> Function(int offset, int length) read, {
    required Future<void> Function() close,
    String? sourcePath,
    List<String> sourceRoots = const [],
  }) => _groupContent.registerGroupContentStreaming(
    name,
    size,
    read,
    close: close,
    sourcePath: sourcePath,
    sourceRoots: sourceRoots,
  );

  /// Verified original source for media this identity registered by path.
  /// The content layer re-hashes before exposing it so a changed file cannot
  /// masquerade as the immutable signed content id.
  Future<String?> verifiedGroupContentSourcePath(String contentId) =>
      _groupContent.verifiedSourcePath(contentId);

  List<Map<String, Object>> debugGroupServeGrants() =>
      _groupContent.debugGroupServeGrants();

  /// Persist a group snapshot to [dst], chunking oversized bundles. Sync
  /// responses may release inbound processing after persistence by setting
  /// [awaitInitialSend] false; bounded initial transport then runs separately.
  /// Own-device copies always release at durable admission: their serialized
  /// expiry validation runs afterwards, before either initial or retry sends.
  Future<void> sendGroupSnapshot(
    NodeId dst,
    String groupIdHex,
    String bundleJson, {
    bool awaitInitialSend = true,
    bool requireEnqueue = false,
  }) => _replication.sendGroupSnapshot(
    dst,
    groupIdHex,
    bundleJson,
    awaitInitialSend: awaitInitialSend,
    requireEnqueue: requireEnqueue,
  );

  Future<void> sendSpacePublicFeedRequest(NodeId dst, String requestJson) =>
      _send(dst, WireEnvelope.spacePublicFeedRequest(requestJson).encode());

  Future<void> sendSpacePublicFeedChunk(NodeId dst, String chunkJson) =>
      _send(dst, WireEnvelope.spacePublicFeedChunk(chunkJson).encode());

  Future<void> sendSpacePublicMediaGrantRequest(
    NodeId dst,
    String requestJson,
  ) async {
    final SpacePublicMediaGrantRequest? request;
    try {
      request = SpacePublicMediaGrantRequest.fromJson(jsonDecode(requestJson));
    } catch (_) {
      return;
    }
    if (request == null || request.requester.hex != await _selfHex()) return;
    _allowPublicPullSources(request.contentId, [
      dst,
    ], ttl: kSpacePublicMediaGrantRequestWindow);
    await _send(
      dst,
      WireEnvelope.spacePublicMediaGrantRequest(requestJson).encode(),
    );
  }

  Future<void> sendSpaceInvite(
    NodeId dst,
    String inviteId,
    String inviteJson,
  ) => sendDurable(
    dst,
    'space-invite:$inviteId',
    WireEnvelope.spaceInvite(inviteJson),
  );

  Future<void> sendSpaceInviteDecision(
    NodeId dst,
    String inviteId,
    String decisionJson,
  ) => sendDurable(
    dst,
    'space-invite-decision:$inviteId',
    WireEnvelope.spaceInviteDecision(decisionJson),
  );

  Future<void> sendSpaceJoinRequest(
    NodeId dst,
    String requestId,
    String requestJson,
  ) => sendDurable(
    dst,
    'space-join-request:$requestId',
    WireEnvelope.spaceJoinRequest(requestJson),
    awaitLive: false,
  );

  Future<void> sendSpaceJoinDecision(
    NodeId dst,
    String requestId,
    String decisionJson,
  ) => sendDurable(
    dst,
    'space-join-decision:$requestId',
    WireEnvelope.spaceJoinDecision(decisionJson),
    // This response is emitted while handling an incoming public join. Keep
    // the durable obligation without holding ingress behind a network attempt.
    awaitLive: false,
  );

  Future<void> sendSpaceModerationAppeal(
    NodeId dst,
    String appealId,
    String appealJson,
  ) => sendDurable(
    dst,
    'space-moderation-appeal:$appealId',
    WireEnvelope.spaceModerationAppeal(appealJson),
  );

  Future<void> sendSpaceModerationAppealDecision(
    NodeId dst,
    String appealId,
    String decisionJson,
  ) => sendDurable(
    dst,
    'space-moderation-appeal-decision:$appealId',
    WireEnvelope.spaceModerationAppealDecision(decisionJson),
  );

  Future<void> sendSpaceAbuseReport(
    NodeId dst,
    String reportId,
    String reportJson,
  ) => sendDurable(
    dst,
    'space-abuse-report:$reportId',
    WireEnvelope.spaceAbuseReport(reportJson),
  );

  Future<void> sendSpaceAbuseReportDecision(
    NodeId dst,
    String reportId,
    String decisionJson,
  ) => sendDurable(
    dst,
    'space-abuse-report-decision:$reportId',
    WireEnvelope.spaceAbuseReportDecision(decisionJson),
  );

  /// Ship a shared-document invite/snapshot/delta durably.
  Future<void> sendCloudDocumentFrame(
    NodeId dst,
    String documentIdHex,
    String frameJson, {
    bool awaitInitialSend = true,
  }) => _replication.sendCloudDocumentFrame(
    dst,
    documentIdHex,
    frameJson,
    awaitInitialSend: awaitInitialSend,
  );

  Future<void> _ingestCloudDocumentChunk(
    InboundMessage message,
    String body,
    String? frameId,
  ) => _replication.ingestCloudDocumentChunk(message, body, frameId);

  Future<bool> _deliverCloudDocumentFrame(NodeId peer, String frameJson) =>
      _replication.deliverCloudDocumentFrame(peer, frameJson);

  Future<void> _ackTerminalDocumentFrame(
    InboundMessage message,
    String? frameId,
  ) => _replication.ackTerminalDocumentFrame(message, frameId);

  /// Single egress point so every outbound frame honours [_anonymous]. The real
  /// transport routes over an onion circuit when anonymous (and never falls back
  /// to clearnet); the loopback fake ignores the flag.
  /// Live-send [payload] to [dst]. [wantReply] (only meaningful when anonymous)
  /// attaches a one-time reply block so the recipient can ACK over THIS send's
  /// circuit (surfacing as a non-zero [InboundMessage.replyId]) instead of doing
  /// a full resolve + circuit-build of its own — used for chat messages so the
  /// delivery-ACK round-trip is ~halved. Anonymity is unchanged (one-shot block,
  /// not a reused circuit).
  /// [cancelOnDispose] lets inline device notices stop before transport
  /// admission if their session closes during ratchet preparation.
  /// [prepareTransport] can refresh storage observations after ratchet
  /// preparation. [admitTransport] runs synchronously at handoff, once per
  /// carrier. Returning false leaves the payload with the caller's queue.
  Future<void> _send(
    NodeId dst,
    Uint8List payload, {
    bool wantReply = false,
    bool deferRatchetWrite = false,
    bool requireIdentityAddress = false,
    bool background = false,
    bool cancelOnDispose = false,
    bool boundedReliable = false,
    bool paceControl = false,
    bool retryViaRelay = false,
    bool warmDirectRoute = true,
    Future<void>? Function()? prepareTransport,
    bool Function()? admitTransport,
  }) async {
    if (cancelOnDispose && _disposed) {
      throw StateError('messaging is disposing');
    }
    if (paceControl &&
        _realtimeControl._racesCallPaths &&
        _transport is BoundedReliableTransport) {
      final epoch = _realtimeControl._consentEpoch(dst);
      final allowed = admitTransport;
      final prepare = prepareTransport;
      prepareTransport = prepare == null
          ? () => _realtimeControl._paceControl(dst)
          : () async {
              await prepare();
              await _realtimeControl._paceControl(dst);
            };
      admitTransport = () =>
          _realtimeControl._consentCurrent(dst, epoch) &&
          allowed?.call() != false;
    }
    if (_anonymous && payload.length > kLargeFrameMaxBytes) {
      throw ArgumentError(
        'anonymous application frame exceeds the framing bound',
      );
    }

    if (_anonymous &&
        payload.length > kLargeFrameInlineBytes &&
        largeFrameKind(payload) != null) {
      return _largeFrames.send(
        dst,
        payload,
        wantReply: wantReply,
        requireIdentityAddress: requireIdentityAddress,
        background: background,
        prepareTransport: prepareTransport,
        admitTransport: admitTransport,
      );
    }
    if (!kDiagnosticReportEnabled) {
      await _sendImpl(
        dst,
        payload,
        wantReply: wantReply,
        deferRatchetWrite: deferRatchetWrite,
        requireIdentityAddress: requireIdentityAddress,
        background: background,
        cancelOnDispose: cancelOnDispose,
        boundedReliable: boundedReliable,
        retryViaRelay: retryViaRelay,
        warmDirectRoute: warmDirectRoute,
        prepareTransport: prepareTransport,
        admitTransport: admitTransport,
      );
      return;
    }
    final clock = Stopwatch()..start();
    var success = false;
    var admitted = true;
    try {
      success = admitted = await _sendImpl(
        dst,
        payload,
        wantReply: wantReply,
        deferRatchetWrite: deferRatchetWrite,
        requireIdentityAddress: requireIdentityAddress,
        background: background,
        cancelOnDispose: cancelOnDispose,
        boundedReliable: boundedReliable,
        retryViaRelay: retryViaRelay,
        warmDirectRoute: warmDirectRoute,
        prepareTransport: prepareTransport,
        admitTransport: admitTransport,
      );
    } catch (error, stack) {
      errorJournal.record(
        kind: 'transport-send',
        error: error,
        stack: stack,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      rethrow;
    } finally {
      if (admitted) {
        diagnosticJournal.record(
          success
              ? DiagnosticEvent.transportSent
              : DiagnosticEvent.transportFailed,
          values: {
            DiagnosticMetric.durationMs: clock.elapsedMilliseconds,
            DiagnosticMetric.anonymous: _anonymous ? 1 : 0,
            DiagnosticMetric.background: background ? 1 : 0,
            DiagnosticMetric.wantReply: wantReply ? 1 : 0,
          },
          minInterval: const Duration(seconds: 1),
        );
      }
    }
  }

  // Bound by the active profile only after explicit contact consent. Never
  // count relay acceptance as an ACK or bypass the ordinary durable retry.
  NostrChatRoute? Function(NodeId peer)? nostrRouteFor;

  Future<void> _depositNostr(NodeId peer, Uint8List payload) async {
    try {
      final route = nostrRouteFor?.call(peer);
      if (route != null && route.peer == peer && !_disposed) {
        final epoch = _replication._groupEpoch;
        final published = await route.deposit(
          payload,
          groupCurrent: (id) =>
              !_disposed &&
              identical(nostrRouteFor?.call(peer), route) &&
              !_expiryLifecycle.pending &&
              _replication._canSendGroupFrame(peer, id, epoch),
          onGroupRefused: (id) {
            if (!_disposed && identical(nostrRouteFor?.call(peer), route)) {
              _outbox._retryRefusedGroup(peer, id);
            }
          },
        );
        if (published == 0 ||
            _disposed ||
            !route.groups ||
            route.allowEndpoints == null ||
            !_p2pStreamsEnabled) {
          return;
        }
        final envelope = WireEnvelope.decode(payload);
        if (envelope.kind == WireKind.groupContentRequest) {
          await _groupContent.lookupHolder(route, peer, envelope);
        }
      }
    } catch (_) {
      // Unavailable certificates and relays leave the local queue intact.
    }
  }

  Future<bool> _sendImpl(
    NodeId dst,
    Uint8List payload, {
    bool wantReply = false,
    bool deferRatchetWrite = false,
    bool requireIdentityAddress = false,
    bool background = false,
    bool cancelOnDispose = false,
    bool boundedReliable = false,
    bool retryViaRelay = false,
    bool warmDirectRoute = true,
    Future<void>? Function()? prepareTransport,
    bool Function()? admitTransport,
  }) async {
    devLog(
      () =>
          'xVeil[send]: live send dst=${dst.short} anonymous=$_anonymous '
          'wantReply=$wantReply background=$background bytes=${payload.length} '
          'transport=${_transport.runtimeType}',
    );
    // Ask for a direct route toward this peer, if the person allowed one for
    // them. Deliberately NOT awaited and deliberately after the log line: this
    // send goes out exactly as it did before, over whatever route already
    // exists, and the ladder — which reshares endpoints, dials and punches —
    // runs beside it for the sake of the next one. Self-throttled on the other
    // side, so calling it from the single egress point is a map lookup per
    // frame. A conversation with no opt-in never reaches the network here.
    if (warmDirectRoute) prepareDirectRoute?.call(dst);
    // ADDRESS THE DEVICE A SESSION ACTUALLY ENDS AT, when one is known.
    //
    // `admitted(identity)` answers "some session exists to some device of
    // this identity", so a dead device's entry keeps answering yes: measured
    // on the stand 2026-09-22, with the device holding the session killed and
    // the mailbox paused, both ends reported admitted and nothing arrived in
    // 231 s. Addressing the device makes the question — and the route —
    // specific.
    //
    // A live direct session already carries the peer's certificate. Without
    // that session, relay sealing looks up a certificate for this address.
    // A call offer may pin its reply to the caller's physical device. That
    // address is usable on an admitted direct session, but a relay/mailbox
    // seal still needs the contact's identity certificate. Routing every
    // ordinary send to the pinned device made a cold answer spend seconds
    // searching for a certificate that cannot exist under the device id.
    // `routeFor` names a device only when the endpoint service knows a live
    // route. For a pinned call reply, use that device only when it is the
    // caller's device; another live device cannot answer this call for them.
    // Otherwise keep the identity for the seal and mailbox fallback.
    final contact = dst;
    final sourceTransport = _transport;
    final relayRetry =
        retryViaRelay &&
            !_anonymous &&
            !wantReply &&
            payload.length <= RelayRetryTransport.maxPayloadBytes &&
            sourceTransport is RelayRetryTransport
        ? sourceTransport as RelayRetryTransport
        : null;
    final identityAddress = requireIdentityAddress || relayRetry != null;
    final directRoute = identityAddress ? null : routeFor?.call(dst);
    final replyDevice = identityAddress
        ? null
        : _realtimeControl.routeCallPayload(dst, payload);
    final routed = identityAddress
        ? dst
        : replyDevice == null
        ? directRoute ?? dst
        : directRoute == replyDevice
        ? replyDevice
        : dst;
    if (routed != dst) {
      devLog(
        () => 'xVeil[send]: routing ${dst.short} via device ${routed.short}',
      );
    }
    dst = routed;
    // veil's own FFI timer says no send call takes 50 ms, yet a serve pays
    // ~600 ms per chunk. Time the transport call from THIS side: what is left
    // over is the glue between the two — the isolate a send is wrapped in.
    // Only meaningful with one send in flight; with two, each await absorbs
    // the other's waiting and both numbers inflate.
    // Nothing new goes on the wire while the chain is ahead of the disk.
    //
    // A ratchet write that fails leaves one published ciphertext whose message
    // key was never persisted, and `_persistRatchet` below still reports that
    // send as finished — a lie it names, and one that cannot be taken back
    // once the frame is out. What CAN be taken back is every send after it.
    // Each one burns another key from a chain the container has not seen, so
    // if the process then dies, the state restored from disk replays all of
    // them: same header counter, same key, same nonce, different plaintext.
    // Two ciphertexts under one nonce give up the XOR of their plaintexts.
    //
    // So the exposure is not "a send failed to persist" — it is how many sends
    // follow it. This holds that number at one: try once more to get the state
    // down, and refuse if it will not go. A refusal is a live-leg failure like
    // any other, and the durable outbox re-drives the frame when the container
    // comes back, so the message is queued rather than lost.
    await _requireDurableRatchet();
    if (cancelOnDispose && _disposed) {
      throw StateError('messaging is disposing');
    }
    // Where the chain is ALLOWED to get to, on disk before anything sealed
    // from it is observable (report12 X-H5). The state itself still follows
    // the send — it is far too big to write first — but a reservation is 36
    // bytes and costs a container write only once every
    // `RatchetPersistence.reserveAhead` messages. What it buys: a state write
    // that never lands can no longer let a restart re-derive a key this frame
    // already spent, because the recovery on start steps over every index the
    // reservation covers.
    await _reserveRatchetSendWindow(dst);
    final preparation = prepareTransport?.call();
    if (preparation != null) await preparation;
    if (cancelOnDispose && _disposed) {
      throw StateError('messaging is disposing');
    }
    if (admitTransport?.call() == false) return false;
    if (!_anonymous && !_disposed && nostrRouteFor != null) {
      unawaited(_depositNostr(contact, payload));
    }
    final sw = Stopwatch()..start();
    if (relayRetry != null) {
      await relayRetry.sendRetryViaRelay(dst, payload);
    } else if (boundedReliable &&
        !_anonymous &&
        !wantReply &&
        payload.length <= BoundedReliableTransport.maxPayloadBytes &&
        sourceTransport is BoundedReliableTransport) {
      await (sourceTransport as BoundedReliableTransport).sendBoundedReliable(
        dst,
        payload,
      );
    } else if (background &&
        !wantReply &&
        sourceTransport is LocalSourceTransport) {
      await (sourceTransport as LocalSourceTransport).sendOnLocalLane(
        dst,
        payload,
        localLane: 3,
        anonymous: _anonymous,
      );
    } else if (_anonymous && wantReply) {
      await _transport.sendWithReply(dst, payload);
    } else {
      await _transport.send(dst, payload, anonymous: _anonymous);
    }
    final transportMs = sw.elapsedMilliseconds;
    // The send advanced our sending chain, and nothing else will ever mention
    // the key it burned. This is the single egress point, so the write happens
    // here once instead of at the dozen call sites that reach it — and it
    // happens BEFORE the caller is told the send finished, which is the whole
    // of the contract.
    // Serving a file is one send per CHUNK, and the ratchet write that follows
    // each one goes to the same container worker the serve is already reading
    // its chunks through. The write is 8 ms; queued behind the serve's own I/O
    // it was measured stalling for SECONDS, fifty times over — which is the
    // whole of a 200 KB file taking a minute.
    //
    // A chunk is a fire-and-forget datagram: nothing is reported to anyone when
    // one leaves, so there is no promise to keep per chunk. The serve makes the
    // write once, when it finishes, and only then is anything treated as done.
    // Every other caller — a message, an ack, a control frame — still pays it
    // inline, because those DO report success to someone.
    if (!deferRatchetWrite) await _persistRatchet('send');
    final totalMs = sw.elapsedMilliseconds;
    if (totalMs >= 50) {
      devLog(
        () =>
            'xVeil[send]: SLOW ${totalMs}ms = transport ${transportMs}ms + '
            'ratchet ${totalMs - transportMs}ms bytes=${payload.length}',
      );
    }
    return true;
  }

  final _pendingCallReceipts =
      <({String peer, String dst, String id, Object epoch}), Future<void>>{};

  /// Send a delivery ACK for [id] back to the sender of inbound [m]. When [m]
  /// carried a one-time reply path ([InboundMessage.replyId] != 0, set because
  /// the sender used `wantReply`), route the ACK over it — no fresh resolve +
  /// circuit-build — which is the latency win that flips the sender's message to
  /// "delivered" fast. Falls back to a normal anonymous send otherwise.
  ///
  /// [direct] forces the reliable full anonymous send even when a reply path is
  /// available. We set it on RE-receipts of an already-seen message: a repeat
  /// means our previous (reply-path) ACK never reached the sender — the one-time
  /// reply circuit can silently die on a NAT'd/mobile peer — so the second time
  /// we ACK over the durable resolve+circuit path instead of looping forever on
  /// a dead reply path. First receipt → fast reply path; repeat → reliable path.
  Future<void> _ackTo(
    InboundMessage m,
    String id, {
    bool direct = false,
    bool repeat = false,
    bool storedPost = false,
    bool endpoint = false,
    bool callControl = false,
    bool groupCommit = false,
    List<NodeId>? ownDeviceTargets,
    bool Function()? admitTransport,
  }) async {
    if (admitTransport?.call() == false) return;
    final ack = WireEnvelope.ack(id).encode();
    // The endpoint exchange already tries to establish the direct route.
    // Its receipt should not start another exchange on the receiving device.
    Future<void> sendAck(
      NodeId destination, {
      bool retryViaRelay = false,
      bool sibling = false,
    }) {
      // A stalled first commit ACK blocks later receipts on the same
      // identity lane. The sender retains the snapshot until acknowledged.
      // Give a replay the full reliable path if the bounded attempt expired.
      final bounded =
          (callControl || endpoint || (groupCommit && !repeat)) &&
          m.provenance.isAuthenticated;
      Future<void> submit() => _send(
        destination,
        ack,
        // A linked device can be synchronizing its document and cloud
        // while it exchanges addresses. Keep pacing and consent checks,
        // but allow the ordinary delivery budget for its endpoint ACK.
        boundedReliable: bounded && !(sibling && endpoint),
        paceControl: bounded && !groupCommit && !retryViaRelay,
        warmDirectRoute: !endpoint && !id.startsWith(_kP2PEndpointFramePrefix),
        retryViaRelay: retryViaRelay,
        admitTransport: admitTransport,
      );
      // Realtime and ordinary copies can arrive together. Share only the
      // pending contact send to this device under the same consent decision.
      // A later duplicate still repairs a lost or expired receipt.
      if (!callControl ||
          !bounded ||
          m.replyId != 0 ||
          retryViaRelay ||
          _anonymous) {
        return submit();
      }
      final key = (
        peer: m.src.hex,
        dst: destination.hex,
        id: id,
        epoch: _realtimeControl._consentEpoch(m.src),
      );
      return _pendingCallReceipts.putIfAbsent(key, () {
        return submit().whenComplete(() {
          _pendingCallReceipts.remove(key);
        });
      });
    }

    final viaReply = !direct && m.replyId != 0;
    // [timeline] which ACK path we took (reply = fast one-time circuit; direct =
    // durable resolve+circuit). id + path enum only — no body/keys. A repeat
    // (re-delivery of an already-processed frame: sender re-drive, mailbox
    // replica fan-out landing across drain passes) is labeled `re-ack` so the
    // log reads as the EXPECTED duplicate it is, not as reprocessing.
    devLog(
      () =>
          'xVeil[timeline]: ${repeat ? 're-ack' : 'ack'} id=$id '
          'via=${viaReply ? 'reply' : 'direct'} '
          't=${DateTime.now().millisecondsSinceEpoch}',
    );
    if (viaReply) {
      // Fast path: ride the sender's one-time reply circuit. Lowest latency, but
      // the circuit can silently die on a NAT'd/mobile sender — covered by the
      // durable path below on any re-receipt.
      await _transport.sendReply(m.replyId, ack);
      return;
    }
    // Without a reply circuit, answer over the live relay/P2P route. A sender
    // that misses this ACK retains its frame and retries it; dedup on receipt
    // makes the next answer safe.
    // A SIBLING'S FRAME is answered at the sibling's DEVICE. It arrives
    // under the identity, which on the master is this node's own address:
    // the ack went to ourselves, the sibling never saw it, and re-drove the
    // same frame for hours — measured on the stand 2026-09-23 as 143
    // re-deposits of one linked-device post. Which device sent it is not in
    // the frame, so every one of mine is told; an ack is a couple of hundred
    // bytes. No mailbox copy: my own devices do not go through the mailbox.
    //
    // When the node names the device the frame came from, that device alone
    // is answered: it is the one waiting.
    final device = m.srcDevice;
    final selfHex = await selfIdentityHex?.call();
    if (selfHex != null && m.src.hex == selfHex) {
      if (device != null && device != m.src) {
        try {
          await sendAck(device, sibling: true);
        } catch (_) {
          // Best-effort: a re-drive asks again.
        }
        return;
      }
      final devices =
          ownDeviceTargets ?? await myOtherDevices?.call() ?? const <NodeId>[];
      if (devices.isNotEmpty) {
        for (final device in devices) {
          try {
            await sendAck(device, sibling: true);
          } catch (_) {
            // Best-effort: a re-drive asks again.
          }
        }
        return;
      }
    }
    // A CONTACT with several devices: live to the one that sent. Addressed to
    // the identity, the ack went wherever routing pointed — measured on the
    // stand 2026-09-23 as every ack for the master's frames landing on its
    // linked device, the master re-driving 12 frames 76 times a minute and the
    // linked device drowning.
    if (device != null && device != m.src) {
      // On a relay path, let a small stored-post receipt use an independent
      // first hop. Losing it makes the sender retry the whole stored post.
      await sendAck(
        device,
        retryViaRelay: storedPost && m.provenance.isAuthenticated,
      );
      return;
    }
    // A frame that did NOT name its device is answered at every device of that
    // identity this node has seen prove itself. A device that does not hold
    // the frame retires nothing.
    final known = _devicesOfIdentity(m.src);
    if (known.isEmpty) {
      await sendAck(m.src);
      return;
    }
    for (final d in known) {
      try {
        await sendAck(d);
      } catch (_) {
        // Best-effort per device: the sender re-drives without this ACK.
      }
    }
  }

  /// Devices seen proving they speak for [identity] (see [identityOfDevice]).
  List<NodeId> _devicesOfIdentity(NodeId identity) => [
    for (final e in _identityOfDevice.entries)
      if (e.value == identity && e.key != identity.hex) NodeId.fromHex(e.key),
  ];

  /// Test seam: record that [device] proved it speaks for [identity].
  @visibleForTesting
  void debugNoteDeviceOf(NodeId device, NodeId identity) =>
      _identityOfDevice[device.hex] = identity;

  /// Stand/test seam onto [_ackTo].
  @visibleForTesting
  Future<void> debugAckTo(InboundMessage m, String id) => _ackTo(m, id);

  final _changes = StreamController<void>.broadcast();
  Future<void> Function(NodeId peer)? onP2PPolicyChanged;
  void Function(NodeId device, String body)? onOwnDeviceEndpoints;
  Future<void> Function(NodeId device)? onOwnDeviceRevoked;
  final _contactStatusChanges =
      StreamController<ContactStatusChange>.broadcast();
  // Genuinely-new incoming messages (post-dedup), for the notification layer.
  final _incoming = StreamController<IncomingNotice>.broadcast();
  StreamSubscription<InboundMessage>? _sub;
  StreamSubscription<InboundMessage>? _realtimeSub;
  StreamSubscription<int>? _outboxOverlaySub;
  StreamSubscription<void>? _outboxOverlayAdmissionSub;
  Timer? _retryTimer;

  /// The one-shot post-unlock settings-GC delay — cancellable so dispose()
  /// (provider teardown, widget tests) retracts it; see [start].
  Timer? _settingsGcTimer;

  /// The background half of disappearing messages; see
  /// [sweepAllDisappearing].
  Timer? _disappearingSweepTimer;
  Future<int>? _disappearingSweep;

  /// Erase additional own-device journal copies after the conversation pass.
  /// Wired by the current group owner and detached before identity teardown.
  Future<void> Function()? onDisappearingSweep;

  /// Current group owner validates and removes expired rows from exact queued
  /// own-device snapshots. Null/unchanged means keep the original transfer.
  Future<String?> Function(String groupIdHex, String snapshot)?
  onDeviceSnapshotExpiry;
  Future<String?> Function()? deviceSnapshotExpiryGroup;
  DateTime? _lastRetentionSweep;

  /// How often the per-conversation RETENTION (in days) is enforced by the
  /// same background pass. Hourly: the unit is a day.
  static const kRetentionSweepEvery = Duration(hours: 1);

  /// How often every conversation's disappearing window is enforced.
  static const kDisappearingSweepEvery = Duration(seconds: 30);

  @visibleForTesting
  bool get disappearingSweepArmed => _disappearingSweepTimer?.isActive ?? false;

  /// Delete what has outlived its window in EVERY conversation that has one.
  ///
  /// The window was enforced only where someone was looking: on opening the
  /// chat, every 15 s while it stayed open, and when the setting changed. A
  /// conversation nobody opened kept its "disappearing" messages in the
  /// container for as long as it stayed closed — measured on the stand: a
  /// message under a 120 s window still there six minutes later on the device
  /// that sent it, and on the other two. The feature exists for the moment the
  /// container is opened by someone else, and that person does not open the
  /// chat first.
  Future<int> sweepAllDisappearing() {
    if (_disposed) return Future<int>.value(0);
    return _disappearingSweep ??= _sweepAllDisappearing().whenComplete(() {
      _disappearingSweep = null;
    });
  }

  Future<int> _sweepAllDisappearing() async {
    var removed = 0;
    // Retention is the same "enforced only on open" gap, in days: applied
    // when the chat opened or the setting changed, never otherwise.
    final now = _retryNow();
    final last = _lastRetentionSweep;
    final retentionDue =
        last == null || now.difference(last) >= kRetentionSweepEvery;
    var retentionVisited = false;
    try {
      for (final c in await _storage.loadConversations()) {
        if (_disposed) break;
        if (retentionDue && (c.peer.retentionDays ?? 0) > 0) {
          retentionVisited = true;
          await pruneConversation(c.peer.nodeId);
        }
        if (c.peer.disappearingTtlSeconds == null &&
            c.peer.hideAfterReadSeconds == null) {
          continue;
        }
        removed += await sweepDisappearing(c.peer.nodeId);
      }
      if (retentionVisited) _lastRetentionSweep = now;
      if (!_disposed) await onDisappearingSweep?.call();
      if (!_disposed) await _replication._expiry.sweep();
      if (!_disposed) await _outbox._editExpiry.sweep();
    } catch (e) {
      devLog(() => 'xVeil[disappearing]: background sweep failed: $e');
    }
    if (removed > 0) {
      devLog(() => 'xVeil[disappearing]: background sweep removed $removed');
    }
    return removed;
  }

  /// Frames the mailbox subsystem still holds per-frame bookkeeping for.
  /// Test seam for the bound on it.
  int get mailboxTrackedFrames => _mailboxDelivery.trackedFrameCount;

  bool get backgroundStashPaused => _mailboxDelivery.paused;

  set backgroundStashPaused(bool value) {
    _mailboxDelivery.paused = value;
  }

  /// Attach the offline-delivery [MailboxService] after construction (it is
  /// built with [deliverInbound] as its drain sink, so it must exist first).
  void attachMailbox(MailboxSink mailbox) => _mailboxDelivery.attach(mailbox);

  /// Whether a relay is hosting this device's mailbox, so somebody who has
  /// never spoken to us could reach us. False means the opposite, and the app
  /// says so rather than leaving a person to discover it one failed request at
  /// a time.
  bool get canBeReachedFirst => _mailboxDelivery.canBeReachedFirst;

  /// The durable half of the hybrid ratchet, when this build has a node that
  /// runs one.
  ///
  /// Null on the loopback transport and on any build without the embedded-node
  /// FFI. That is not a degraded mode with a silent cost: without a ratchet
  /// there is no ratchet state to lose. What must never happen is a ratchet
  /// WITH this left unset — the sessions would then be rebuilt from nothing on
  /// every launch, which is the failure this whole path exists to close.
  RatchetPersistence? ratchet;

  /// Persist whatever the ratchet changed, before the caller treats its send or
  /// receive as finished.
  ///
  /// Never throws. A container write that fails is a message key we did not
  /// keep, and the message that needed it will not open — but taking the send
  /// down with it loses the message AND the key. Log and carry: the frame at
  /// least reaches the peer.
  ///
  /// The operation is still reported as finished, which is a lie worth naming
  /// rather than hiding — so it is named. What makes it survivable is that the
  /// failure no longer costs the notice: the marks are only cleared once the
  /// bytes are down, so the conversations in that batch are still listed and
  /// the next flush writes them.
  /// Refuse to publish another ciphertext while the ratchet state behind the
  /// last one is not on disk. See the call site in [_send] for what the count
  /// of following sends costs.
  Future<void> _requireDurableRatchet() async {
    final ratchet = this.ratchet;
    if (ratchet == null || !ratchet.degraded) return;
    try {
      await ratchet.flush(why: 'send-precondition', now: true);
    } catch (e) {
      throw RatchetNotDurable(e);
    }
    // `flush` clears the mark only on a pass that reached the container, so a
    // still-set flag here means the retry did not get there either.
    if (ratchet.degraded) throw const RatchetNotDurable(null);
  }

  /// Ensure a durable reservation covers the indices this send may use.
  ///
  /// THROWS when it cannot, and the frame does not go out.
  ///
  /// It used to log and carry on, on the reasoning that a send is no worse off
  /// than before the reservation existed. That reasoning was wrong in the one
  /// case that matters. Carrying on publishes a ciphertext whose key and nonce
  /// have no durable record — which is precisely the state this guard was
  /// added to prevent, so a failure here does not degrade the guarantee, it
  /// removes it while reporting success.
  ///
  /// The outbox still holds the frame, so refusing costs a delivery that will
  /// be retried, against a nonce that could be reused for a different
  /// plaintext. Nothing to reserve — a conversation that has never sealed —
  /// is not a failure and does not throw.
  Future<void> _reserveRatchetSendWindow(NodeId dst) async {
    final ratchet = this.ratchet;
    if (ratchet == null) return;
    try {
      await ratchet.reserveBeforePublish(dst);
    } catch (e) {
      devLog(
        () =>
            'xVeil[ratchet]: send-window reservation FAILED for ${dst.short}: '
            '$e — holding the frame rather than publishing one whose key we '
            'cannot account for',
      );
      throw RatchetNotDurable(e);
    }
  }

  Future<void> _persistRatchet(String why) async {
    final ratchet = this.ratchet;
    if (ratchet == null) return;
    try {
      await ratchet.flush(why: why);
    } catch (e) {
      devLog(
        () =>
            'xVeil[ratchet]: DEGRADED — $why flush FAILED: $e. The '
            'conversations it covered are still marked and the next flush '
            'retries them; until one succeeds the container is behind veil.',
      );
    }
  }

  /// Write every conversation veil holds, on the way down. Never throws: a
  /// teardown that fails part way holds the container's exclusive lock.
  Future<void> _saveAllRatchet() async {
    final ratchet = this.ratchet;
    if (ratchet == null) return;
    try {
      await ratchet.close();
    } catch (e) {
      devLog(() => 'xVeil[ratchet]: shutdown save FAILED: $e');
    }
  }

  /// Drop every ratchet conversation with [peer] — live and stored.
  ///
  /// IRREVERSIBLE, so only for a deletion the user asked for. Never throws for
  /// the same reason [_persistRatchet] does not: a failure to forget must not
  /// leave the chat half-deleted.
  Future<void> _forgetRatchetWith(NodeId peer, String why) async {
    final ratchet = this.ratchet;
    if (ratchet == null) return;
    try {
      await ratchet.forgetPeer(peer);
    } catch (e) {
      devLog(() => 'xVeil[ratchet]: forget on $why FAILED: $e');
    }
  }

  /// The app just returned to the foreground: the user is looking at the
  /// screen, so anything parked at the mailbox relay should surface NOW, not on
  /// the idle back-off (which can be minutes deep after a long background
  /// stint). One debounced drain + a short burst window; a no-op when locked.
  /// How long a user send waits for the recipient's "stored it" before paying
  /// for a relay copy. Zero deposits at once.
  ///
  /// A seam for tests that exercise the deposit itself rather than the wait:
  /// without it they would each have to sit out the grace window to observe a
  /// deposit that was never in question.
  set mailboxAckGrace(Duration value) => _mailboxDelivery.ackGrace = value;

  /// Deadline on one background mailbox deposit — see the field it forwards
  /// to for why a deposit that outlives it must be abandoned.
  set mailboxStashDeadline(Duration value) =>
      _mailboxDelivery.stashDeadline = value;

  Duration get mailboxStashDeadline => _mailboxDelivery.stashDeadline;

  Duration get mailboxAckGrace => _mailboxDelivery.ackGrace;

  /// Hard deadline on ONE awaited live leg. The deposit slot got
  /// [mailboxStashDeadline] for exactly this reason and the live leg got
  /// nothing — so the half that was left unbounded is the half that wedges.
  ///
  /// A live send has no timeout of its own anywhere below this line, and it is
  /// not ours to bound from the inside: it is a blocking FFI call
  /// (`veil_send`/`veil_send_anonymous_authenticated`) taken under the app's
  /// ONE sender mutex, over a peer that a stale direct address is keeping the
  /// node busy dialling — the e2e stand logs that dial as
  /// `peer.connect.failure … connection timed out after 10s` on a ladder that
  /// keeps re-arming. Whatever share of that the send actually waits out, this
  /// side must not wait indefinitely for it. Each delivery queue runs one
  /// pass at a time, so a live leg that never returns would prevent that
  /// queue from starting another pass. A hung native call is also why the
  /// deposit slot has a deadline.
  ///
  /// The deadline bounds the wait. The durable copy stays eligible for retry,
  /// and a late submission carries the same identifier for deduplication.
  /// `VEIL_OK` only confirms handoff to the first hop.
  ///
  /// An instance field, not a const, for the same reason as
  /// [mailboxStashDeadline]: the test that proves a pass cannot wedge must not
  /// sit out ten real seconds.
  Duration liveLegDeadline = const Duration(seconds: 10);

  void onAppResumed() => _mailboxDelivery.nudgeDrain();

  /// Check for contact handshakes after reconnect. The mailbox debounces requests.
  void nudgeMailboxDrain() => _mailboxDelivery.nudgeDrain();

  /// Recover pre-upgrade mail without reviving a call after its live route or
  /// ring window has gone. New deposits contain only the contact handshake;
  /// older user data may remain on relays until its TTL and is still ingested.
  /// Mailbox callers release responsibility after durable handling; live ACK
  /// transport runs on the receipt queue and must not hold their blob verdict.
  /// Explicit delivery/test callers keep their original receipt-joining default.
  Future<void> deliverInbound(InboundMessage m, {bool waitForReceipts = true}) {
    try {
      final kind = WireEnvelope.decode(m.payload).kind;
      if (kind == WireKind.callSignal ||
          kind == WireKind.groupCallSignal ||
          kind == WireKind.deviceHistory) {
        return Future<void>.value();
      }
    } catch (_) {
      // The normal inbound decoder records malformed legacy mail.
    }
    if (m.onDeclined != null) {
      final admitted = inboundAdmission.admit(
        m,
        known: _senderIsKnown(m),
        handle: (message) => _onInbound(message, waitForReceipts: waitForReceipts),
      );
      if (admitted == null) {
        _declinedLocally(m, 'inbound queue unavailable');
        return Future<void>.value();
      }
      return admitted;
    }
    return _onInbound(m, waitForReceipts: waitForReceipts);
  }

  /// Emits whenever stored conversations/messages change.
  Stream<void> get changes => _changes.stream;

  /// Relationship-only notifications for mounted views, without rereading all
  /// contacts on every chat/history change. Mirrored decisions do not invoke
  /// [onContactStatusChanged], which is reserved for local journal emission.
  Stream<ContactStatusChange> get contactStatusChanges =>
      _contactStatusChanges.stream;

  /// Fires once per genuinely-new incoming message (after the consent gate +
  /// dedup), so the notification layer can alert without re-alerting on a
  /// re-delivery. The active identity's service is the one observed.
  Stream<IncomingNotice> get incoming => _incoming.stream;

  void start() {
    if (_disposed || _started) return;
    _started = true;
    _expiryLifecycle.request();
    _ownHistory.start();
    // Only a live contact handshake warrants an extra mailbox lookup.
    // The regular drain can still recover older clients' pending deposits.
    //
    // The handler is deliberately NOT awaited here — a stream listener cannot
    // apply back-pressure to a datagram transport anyway — so the frame goes
    // through [inboundAdmission], which bounds what the un-awaited queue may
    // hold and DROPS the rest (audit XV-05).
    void receive(InboundMessage m) {
      var coalesceReplay = false;
      var checkMailbox = false;
      if (m.provenance.isAuthenticated &&
          m.payload.length <= inboundAdmission.maxKnownPeerBytes) {
        try {
          final envelope = WireEnvelope.decode(m.payload);
          checkMailbox = _MessagingMailboxDelivery.isHandshake(envelope.kind);
          coalesceReplay =
              envelope.kind == WireKind.groupEntry ||
              envelope.kind == WireKind.groupEntryChunk ||
              (envelope.kind == WireKind.message &&
                  (envelope.id?.isNotEmpty == true ||
                      envelope.frameId?.isNotEmpty == true));
        } catch (_) {
          // The normal handler owns malformed-frame refusal.
        }
      }
      final coalescedBefore = inboundAdmission.coalescedFrames;
      final admitted = inboundAdmission.admit(
        m,
        known: _senderIsKnown(m),
        handle: (message) =>
            _onInbound(message, waitForReceipts: false, live: true),
        coalesceIdentical: coalesceReplay,
      );
      if (inboundAdmission.coalescedFrames != coalescedBefore) {
        _persistCoalescedRatchet();
      }
      if (admitted != null) {
        if (checkMailbox) _mailboxDelivery.nudgeDrain();
        unawaited(admitted);
      }
    }

    unawaited(retryPendingMessageDeletions());
    _sub ??= _transport.messages().listen(
      receive,
      onError: (Object _) => diagnosticJournal.recordInboundStreamFailure(
        InboundStreamFailure.ordinaryStream,
      ),
    );
    final transport = _transport;
    if (_realtimeSub == null && transport is RealtimeInboundTransport) {
      _realtimeSub = (transport as RealtimeInboundTransport)
          .realtimeMessages()
          .listen(
            (message) {
              final admitted = _realtimeControl.admission.admit(
                message,
                known: _senderIsKnown(message),
                handle: _onRealtimeInbound,
              );
              if (admitted != null) unawaited(admitted);
            },
            onError: (Object _) => diagnosticJournal.recordInboundStreamFailure(
              InboundStreamFailure.realtimeStream,
            ),
          );
    }
    _retryTimer ??= Timer.periodic(
      _messageDelivery.retryInterval,
      (_) => _retryFlush(),
    );
    int? previousSessionCount;
    _outboxOverlaySub = transport.sessionCount().listen((count) {
      if (_disposed || count < 0) return;
      final recovered = previousSessionCount == 0 && count > 0;
      previousSessionCount = count;
      if (recovered) _onOverlaySessionAvailable(afterOutage: true);
    }, onError: (Object _) {});
    if (transport case final OverlaySessionAdmissionTransport admissions) {
      // Old runners can remain in the peer count until they finish closing.
      // The node separately reports when a replacement can carry traffic.
      _outboxOverlayAdmissionSub = admissions.overlaySessionAdmissions.listen(
        (_) => _onOverlaySessionAvailable(),
        onError: (Object _) {},
      );
    }
    unawaited(_loadFilePolicy()); // this identity's auto-download policy (A1)
    // Serve inbound bulk file streams (S2). The transport-scoped broker keeps
    // one native accept loop per route across synchronous service
    // replacements, so a disposed service cannot take the replacement's
    // first stream while its accept is still pending.
    if (transport is StreamTransport) {
      final streamTransport = transport as StreamTransport;
      _contentStreams.attach(
        streamTransport,
        acceptP2P: _p2pStreamsEnabled && transport is P2PStreamTransport,
        onAnonymous: _acceptAnonymousContentStream,
        onP2P: _acceptP2PContentStream,
      );
    }
    // Re-drive downloads that were interrupted before the last shutdown.
    unawaited(_startDownloadResumer());
    // Settings-namespace GC, once per unlock and off the hot path: aged stores
    // accumulate per-content bookkeeping keys (saved:<cid>, served:<cid> for
    // messages long deleted) until the namespace's B+ index budget is
    // exhausted and EVERY new file-piece persist dies with
    // HvException.IndexFull — device-observed as downloads failing on a
    // storage that looks nearly empty. Delayed so unlock/scan latency is
    // untouched; failures are non-fatal (the next unlock retries). A
    // CANCELLABLE Timer, not Future.delayed: dispose() must be able to
    // retract the pending delay itself, or every widget test that touches the
    // service dies on "A Timer is still pending" at teardown (the _disposed
    // guard silences the callback but not the timer).
    _disappearingSweepTimer = Timer.periodic(kDisappearingSweepEvery, (_) {
      unawaited(sweepAllDisappearing());
      unawaited(_askSiblingsForErasures());
    });
    _settingsGcTimer = Timer(const Duration(seconds: 20), () {
      unawaited(() async {
        if (_disposed) return;
        try {
          final swept = await _storage.sweepSettingsGarbage();
          if (swept > 0) {
            devLog(() => 'xVeil[storage]: settings GC swept $swept dead keys');
          }
        } catch (e) {
          devLog(() => 'xVeil[storage]: settings GC failed: $e');
        }
      }());
    });
  }

  /// Set in [dispose]; stops the stream accept loop.
  bool _disposed = false;
  bool _started = false;

  // Session hints carry no peer ID. Consumers must still check admission
  // for the specific contact before using a direct path.
  int _overlayGeneration = 0;
  int get overlayGeneration => _overlayGeneration;

  void _onOverlaySessionAvailable({bool afterOutage = false}) {
    if (_disposed) return;
    _overlayGeneration++;
    _outbox.onOverlayRestored(afterOutage: afterOutage);
    _messageDelivery.onOverlayRestored();
    if (afterOutage) {
      _mailboxDelivery.nudgeDrain();
      _downloadResume.onOverlayRestored();
    }
  }

  Future<void> _retryFlush() async {
    if (_disposed) return;
    // Each queue coalesces its own work. A pending storage or transport
    // operation in one queue must not block later ticks in the other.
    unawaited(retryPendingMessageDeletions());
    try {
      await _messageDelivery.flush(waitForAckStatus: false);
    } catch (_) {
      // Transport hiccup — the next tick retries.
    }
  }

  void _nudgeRetries(String peerHex) => _messageDelivery.nudge(peerHex);

  /// A DIRECT SESSION TO [peer] JUST CAME UP — re-drive what is queued for it.
  ///
  /// The live-resend ladder starts at 20 s and doubles, so a message sent
  /// before the path existed is typically two or three attempts deep by the
  /// time the ladder finishes bringing a session up — measured on the stand at
  /// about fifty seconds. Nothing told the outbox, so those frames sat out a
  /// backoff of minutes while a working direct route stood idle beside them,
  /// and the mailbox copy won every race.
  ///
  /// Measured 2026-09-22: a message sent cold reached the peer only from the
  /// mailbox (with the drain paused it did not arrive at all in 180 s, and
  /// within 47 s of unpausing it did). The same pair, with the session already
  /// warm and the drain still paused, delivered LIVE in 18 s.
  ///
  /// This is the rewind [MessagingService._nudgeRetries] already performs when
  /// authenticated inbound proves a peer alive; a session coming up is the
  /// same news, earlier, and was the one source that never reported it. Frames
  /// sent moments ago are left alone by the nudge's own grace window so their
  /// ack can still land.
  void onDirectSessionUp(NodeId peer) {
    _notifyManifestRoute(peer);
    _messageDelivery.nudge(peer.hex, force: true);
    _outbox.onDirectSessionUp(peer);
    _downloadResume.noteHolderReachable(
      peer,
      device: _anonymous ? null : routeFor?.call(peer),
      advanceRetry: true,
    );
  }

  /// Our node (re)connected — reconcile now. Clear the per-peer gap-fill throttle
  /// so the [WireKind.sync] beacon fires IMMEDIATELY for every peer (a reconnect
  /// is exactly when a peer may have missed our events while we were down), then
  /// flush the outbox (which sends the beacons + re-sends un-acked messages).
  Future<void> reconcileOnConnect() async {
    if (_disposed) return;
    _ownHistory.nudge();
    _peerSync.resetSession();
    _fileTransfer.resetSession();
    // A (re)connect is exactly when interrupted downloads become resumable
    // again — reset the failure backoff and probe each pending one.
    _downloadResume.reconcileOnConnect();
    unawaited(announcePresence());
    await _expiryLifecycle.settle();
    if (_disposed) return;
    await flushOutbox();
  }

  final Map<String, DateTime> _presenceAnnouncedTo = {};
  Future<void>? _presenceInFlight;

  DateTime? _erasuresComparedAt;

  /// Every 30 minutes, compare erasures with every one of my other devices (see
  /// [WireKind.deviceGone]); also done whenever one says it is online.
  Future<void> _askSiblingsForErasures() async {
    if (_disposed) return;
    final now = _retryNow();
    final last = _erasuresComparedAt;
    if (last != null && now.difference(last) < const Duration(minutes: 30)) {
      return;
    }
    _erasuresComparedAt = now;
    for (final device in await myOtherDevices?.call() ?? const <NodeId>[]) {
      if (_disposed) return;
      await _deviceMirror.askSiblingForErasures(device);
    }
  }

  /// Tell my other devices this one is online (see [WireKind.presence]).
  ///
  /// Called on (re)connect AND when my devices become known: at start the node
  /// connects before the device group has said who they are, and a call that
  /// found nobody to tell must not use up the window.
  Future<void> announcePresence() {
    if (_disposed) return Future<void>.value();
    final pending = _presenceInFlight;
    if (pending != null) {
      // The device list may have grown while that send was waiting on a slow
      // sibling. Re-read it after the in-flight pass; per-device windows make
      // this a no-op for recipients the first pass already reached.
      return pending.then((_) => announcePresence());
    }
    late final Future<void> run;
    run = _announcePresence().whenComplete(() {
      if (identical(_presenceInFlight, run)) _presenceInFlight = null;
    });
    _presenceInFlight = run;
    return run;
  }

  Future<void> _announcePresence() async {
    try {
      final devices = await myOtherDevices?.call() ?? const <NodeId>[];
      if (_disposed || devices.isEmpty) return;
      final now = _retryNow();
      _presenceAnnouncedTo.removeWhere(
        (_, at) => now.difference(at) >= const Duration(seconds: 30),
      );
      final due = [
        for (final device in devices)
          if (!_presenceAnnouncedTo.containsKey(device.hex)) device,
      ];
      if (due.isEmpty) return;
      final frame = WireEnvelope.presence(await _selfHex()).encode();
      if (_disposed) return;
      // A dead sibling must not delay the announcement to one that is here.
      final sent = await Future.wait([
        for (final device in due)
          () async {
            try {
              await _send(
                device,
                frame,
                cancelOnDispose: true,
              ).timeout(liveLegDeadline);
              return true;
            } catch (_) {
              // Best-effort: the probe ladder still reaches it.
              return false;
            }
          }(),
      ]);
      if (_disposed) return;
      final completedAt = _retryNow();
      var told = 0;
      for (var i = 0; i < due.length; i++) {
        if (!sent[i]) continue;
        _presenceAnnouncedTo[due[i].hex] = completedAt;
        told++;
      }
      // A failed send does not use up that device's window. At boot the node
      // can connect before the device group is ready, so a later pass matters.
      devLog(
        () =>
            'xVeil[devices]: told $told of ${due.length} device(s) I am '
            'online',
      );
    } catch (error) {
      devLog(() => 'xVeil[devices]: presence announcement failed: $error');
    }
  }

  void _signal() {
    if (!_changes.isClosed) _changes.add(null);
  }

  void _emitIncoming(
    NodeId from,
    String preview, {
    required bool isFile,
    String? messageId,
    String? fileName,
    String? sidecar,
  }) {
    if (!_incoming.isClosed) {
      _incoming.add(
        IncomingNotice(
          from: from,
          preview: preview,
          isFile: isFile,
          messageId: messageId,
          fileName: fileName,
          sidecar: sidecar,
        ),
      );
    }
  }

  Future<String?> _postStream(NodeId peer) async {
    final storage = _storage;
    if (storage is! DirectMessageStreams) return null;
    return (storage as DirectMessageStreams).directMessageStream(
      peer,
      await _selfHex(),
    );
  }

  Future<String> _newPostId(NodeId peer) async {
    final stream = await _postStream(peer);
    final nonce = _uuid.v4();
    return stream == null ? nonce : "${nonce.replaceAll('-', '')}-$stream";
  }

  /// Our own node-id hex, cached after the first resolve — the event-log author
  /// of every OUTGOING message (R1). The transport exposes it only async, so we
  /// memoise it rather than awaiting a round-trip on every store.
  String? _selfHexCache;
  Future<String> _selfHex() async =>
      _selfHexCache ??= (await _transport.nodeId()).hex;

  // Local-only chat features live in a separate collaborator. Keeping the
  // public methods here preserves MessagingService's API while the collaborator
  // reuses this class's canonical _store/event-log path.
  _MessagingLocalChat? _localChatController;
  _MessagingLocalChat get _localChat =>
      _localChatController ??= _MessagingLocalChat(this);

  Future<Map<String, Map<String, String>>> loadReactions(String convId) =>
      _localChat.loadReactions(convId);

  Future<void> _applyReaction(
    String convId,
    String msgId,
    String reactorHex,
    String emoji, {
    int? atMs,
  }) => _localChat.applyReaction(convId, msgId, reactorHex, emoji, atMs: atMs);

  Future<void> sendReaction(NodeId peer, String msgId, String emoji) =>
      _localChat.sendReaction(peer, msgId, emoji);

  /// Fires after the pinned message of a chat is changed HERE.
  void Function(NodeId peer, String encoded)? onPinnedChanged;

  /// Pin (or with [encoded] empty, unpin) a message at the top of a chat.
  Future<void> setPinnedMessage(NodeId peer, String encoded) async {
    await _storage.putSetting('pin:${peer.hex}', encoded);
    onPinnedChanged?.call(peer, encoded);
    _signal();
  }

  /// A pin one of my other devices set.
  Future<void> applyMirroredPin(NodeId peer, String encoded) async {
    if (await _isSiblingDevice(peer)) return;
    await _storage.putSetting('pin:${peer.hex}', encoded);
    _signal();
  }

  /// Fires after a reaction of MINE is applied and sent, for my other devices.
  void Function(NodeId peer, String msgId, String emoji, int atMs)?
  onReactionSent;

  /// Fires after the COUNTERPART's reaction arrived here, for my other devices.
  void Function(NodeId peer, String msgId, String emoji, int atMs)?
  onPeerReactionReceived;

  /// The counterpart's reaction, received by one of my other devices. Refused
  /// where that contact is not accepted HERE: a block is this device's
  /// decision too, and a sibling does not overrule it.
  Future<void> applyMirroredPeerReaction(
    NodeId peer,
    String msgId,
    String emoji,
    int atMs,
  ) async {
    if (_disposed) return;
    if (await _isSiblingDevice(peer)) return;
    final contact = await _storage.getContact(peer);
    if (contact?.status != ContactStatus.accepted) return;
    if (_disposed) return;
    await _applyReaction(peer.hex, msgId, peer.hex, emoji, atMs: atMs);
    _signal();
  }

  /// A reaction one of my other devices made, applied as this device's own:
  /// the peer keeps one reaction per identity, and so must every device of it.
  Future<void> applyMirroredReaction(
    NodeId peer,
    String msgId,
    String emoji,
    int atMs,
  ) async {
    if (_disposed) return;
    if (await _isSiblingDevice(peer)) return;
    if (_disposed) return;
    await _applyReaction(peer.hex, msgId, await _selfHex(), emoji, atMs: atMs);
    _signal();
  }

  /// Test seam: apply an inbound reaction with an explicit stamp, so the
  /// unordered-delivery ordering rule can be driven without a mailbox.
  Future<void> debugApplyReaction(
    String convId,
    String msgId,
    String reactorHex,
    String emoji, {
    int? atMs,
  }) => _applyReaction(convId, msgId, reactorHex, emoji, atMs: atMs);

  Future<String> savedSelfHex() => _selfHex();

  Future<void> saveNote(
    String text, {
    String? replyToId,
    String? forwardedFrom,
    List<InlineCustomEmoji> customEmoji = const [],
    void Function()? onStored,
  }) => _localChat.saveNote(
    text,
    replyToId: replyToId,
    forwardedFrom: forwardedFrom,
    customEmoji: customEmoji,
    onStored: onStored,
  );

  Future<void> saveFileNote(
    Uint8List bytes,
    String name, {
    String? sourcePath,
    String? forwardedFrom,
  }) => _localChat.saveFileNote(
    bytes,
    name,
    sourcePath: sourcePath,
    forwardedFrom: forwardedFrom,
  );

  Future<bool> saveFileNoteRef(
    Message m, {
    String? forwardedFrom,
    void Function()? onStored,
  }) => _localChat.saveFileNoteRef(
    m,
    forwardedFrom: forwardedFrom,
    onStored: onStored,
  );

  /// Null means the row expired/was erased or pre-consent admission declined.
  /// If an appended row expires/is erased, durable deletion finishes before
  /// callers suppress network/notices.
  Future<Message?> _store(
    NodeId peer,
    MessageDirection dir,
    String body,
    MessageStatus status, {
    String? fileId,
    String? fileName,
    int? fileSize,
    String? fileContentId,
    String? servedSource,
    String? thumb,
    List<InlineCustomEmoji> customEmoji = const [],
    String? id,
    DateTime? timestamp,
    int? claimedSentAtMs,
    DateTime? receivedAt,
    int? seq,
    bool? readSequencePortable,
    String? replyToId,
    String? forwardedFrom,
    // LOCAL system annotations (the chatDeleted marker): author under OUR OWN
    // event stream even though the row renders as incoming. Attributing it to
    // the peer would make [appendMessage] allocate the next GAP-FREE seq in
    // the PEER's stream — which fills an old gap and sorts the marker into
    // the MIDDLE of the chat (caught in device-verify: idx 21/66 twice).
    bool selfAuthored = false,
    // Only inbound intros: a pure owner/consent lease for guarded persistence.
    bool Function()? pendingIntroduction,
    void Function()? onStored,
  }) async {
    final outgoing = dir == MessageDirection.outgoing;
    final localAt = _now();
    if (outgoing && _disposed) return null;
    // Keep an already-installed owner across the async write: its shutdown
    // must refuse required work, rather than a detached null tap implying success.
    final publisher = onMessageStored;
    final msgId = id ?? (outgoing ? await _newPostId(peer) : _uuid.v4());
    // Resolve the author before admitting the durable write. A pending
    // transport lookup must not keep shutdown waiting or append afterwards.
    final author = selfAuthored || outgoing ? await _selfHex() : peer.hex;
    if (outgoing && _disposed) return null;
    return _deviceMirror.withStoredWrite(peer, msgId, () async {
      final message = Message(
        id: msgId,
        conversationId: peer.hex,
        direction: dir,
        replyToId: replyToId,
        forwardedFrom: forwardedFrom,
        thumb: thumb,
        customEmoji: customEmoji,
        body: body,
        // The existing bounded timeline time orders the conversation.
        // Original calendar claims and local receipt are informational only.
        timestamp: timestamp ?? localAt,
        receivedAt: outgoing || selfAuthored ? null : receivedAt ?? localAt,
        claimedSentAt: outgoing || selfAuthored
            ? null
            : informationalMessageTime(claimedSentAtMs),
        status: status,
        fileId: fileId,
        fileName: fileName,
        fileSize: fileSize,
        fileContentId: fileContentId,
        // Event-log author (R1): the message originator's node id, bound to the
        // AUTHENTICATED side — our own for an outgoing message, the peer (the
        // server-authenticated conversation id) for an incoming one. Never
        // inferred from an in-band wire field.
        author: author,
        // The SENDER's seq when this is a wire-delivered incoming event (keeps
        // the log convergent, R4); null for our own outgoing message → storage
        // allocates the next gap-free value, which the caller puts on the wire.
        seq: seq,
        positionVerified: selfAuthored || dir == MessageDirection.outgoing
            ? true
            : null,
        readSequencePortable: !outgoing && !selfAuthored &&
            seq != null && seq > 0 && isAcceptableWireSeq(seq) &&
            readSequencePortable != false,
      );
      Message? stored;
      try {
        stored = pendingIntroduction == null
            ? await (servedSource == null
                  ? _storage.appendMessage(message)
                  : _storage.appendMessageWithSource(message, servedSource))
            : await _storage.appendPendingContactIntroduction(
                message,
                isCurrent: pendingIntroduction,
              );
      } catch (_) {
        if (onStored == null) rethrow;
        // A commit may have landed even if its reply was lost. Confirm this
        // exact submission before leaving its body in the editor for retry.
        try {
          stored = await _storage.loadMessageById(peer.hex, msgId);
        } catch (_) {}
        if (stored == null) rethrow;
      }
      if (stored == null) return null;
      if (await _inboundExpiry.refuseStored(peer, stored)) return null;
      if (onStored != null) {
        _signal();
        try {
          onStored();
        } catch (error) {
          devLog(
            () => 'xVeil[chat]: stored observer failed (${error.runtimeType})',
          );
        }
      }
      // Multi-device mirror tap: after the single write path persists a 1:1 row,
      // let the device-sync bridge mirror it to my other devices. [_store] is the
      // one messaging write path; applyMirroredMessage bypasses it, so a mirrored
      // row never re-mirrors.
      // Join the local device-journal commit before reporting the send complete
      // or acknowledging receipt. A process crash after return must not strand
      // a persisted conversation row outside its own-device recovery log.
      await _deviceMirror.publishStored(
        peer,
        stored,
        publisher: publisher ?? onMessageStored,
      );
      if (await _inboundExpiry.refuseStored(peer, stored)) return null;
      return stored;
    });
  }

  /// The sender's send time off the wire as a DateTime, or null (older sender
  /// without `sentAtMs` → caller falls back to receive time).
  ///
  /// Stored as the sender said, up to [kMessageClockSkew] ahead of this
  /// device's clock, so it is byte-identical on every device the owner has —
  /// the basis for the convergent (effective_ts, seq, id) display order.
  /// Past-skew (R9: a peer stamping ts=0 to float ABOVE my messages) is not
  /// this function's business at all; the author-monotone effective_ts FLOOR in
  /// loadMessages handles it deterministically, from the converged event set.
  ///
  /// Beyond the skew the sender's number is not a time, and [messageTsOnReceipt]
  /// replaces it with the moment of receipt. This is deliberately NOT the
  /// zero-tolerance clamp that was removed here in June: THAT one rewrote every
  /// honestly-skewed message, which made the stored ts receiver-dependent for
  /// ordinary traffic and diverged the cross-author interleave across devices.
  /// With five minutes of tolerance an honest clock is never touched, so the
  /// order two devices show for honest traffic is what it is today; what is
  /// rewritten is only a stamp already outside any plausible drift, and only
  /// once, on arrival.
  DateTime? _wireSentAt(WireEnvelope env) => _wireSentAtMs(env.sentAtMs);

  /// [DateTime] for a wire send-time in ms (the file-meta and content-manifest
  /// paths have no envelope). The one place a REMOTE millisecond becomes a
  /// stored [Message.timestamp] on the wire side — the bound lives here so the
  /// six call sites cannot each grow their own opinion of it.
  DateTime? _wireSentAtMs(int? ms) => ms == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(
          messageTsOnReceipt(ms, _now().millisecondsSinceEpoch),
        );

  Future<bool> _hasMessage(NodeId peer, String id) =>
      _mutations.hasMessage(peer, id);

  Future<bool> _mirrorStoredMessageIfPresent(NodeId peer, String id) =>
      _deviceMirror.mirrorStoredIfPresent(peer, id);

  /// Fires after a local relationship transition, never after a mirrored one.
  void Function(NodeId peer, ContactStatus status)? onContactStatusChanged;

  Future<bool> applyMirroredContactStatus(
    NodeId peer,
    ContactStatus status, {
    int? atMs,
  }) => _contacts.applyMirroredContactStatus(peer, status, atMs: atMs);

  Future<bool> _handleRequestOrReconnect(
    InboundMessage message,
    WireEnvelope envelope,
    ContactStatus? status,
  ) => _contacts.handleRequestOrReconnect(message, envelope, status);

  /// Serializes inbound handling. The stream listener ([start]) does NOT await
  /// our async handler, and [deliverInbound] (mailbox drain) feeds the SAME
  /// path, so without this two frames interleave at their `await` points. That
  /// let concurrent pre-consent intros each read the stored count below the cap
  /// in [_capPreConsentIntros] and both store — busting [kMaxPreConsentIntros]
  /// (an unbounded-greeting hole on a victim's device) — and more generally
  /// raced the consent gate / id-dedup check-then-act sequences. Ordinary
  /// frames remain serial; group fragments have their own serial lane below.
  Future<void> _inboundChain = Future<void>.value();
  final _inboundReads = AsyncReadScope();

  // A completed small delta can spend seconds loading/applying its journal.
  // Do not park every fragment of a newer catch-up snapshot behind that work.
  // Fragments retain the SAME admission budget, ratchet checkpoint and ACK
  // boundary. GroupService serializes actual bundle mutations by group and
  // rechecks admission before applying a reassembled snapshot.
  Future<void> _groupChunkInboundChain = Future<void>.value();

  // Re-encrypting a repeated frame can still advance the native ratchet. Keep
  // its normal checkpoint request without adding another full dispatch
  // or an unbounded task per replay. Shutdown joins this one drainer too.
  bool _coalescedRatchetDirty = false;
  Future<void>? _coalescedRatchetFlush;

  void _persistCoalescedRatchet() {
    if (_disposed || ratchet == null) return;
    _coalescedRatchetDirty = true;
    _coalescedRatchetFlush ??=
        Future<void>.sync(() async {
          while (_coalescedRatchetDirty && !_disposed) {
            _coalescedRatchetDirty = false;
            await _persistRatchet('recv-coalesced');
          }
        }).whenComplete(() {
          _coalescedRatchetFlush = null;
          if (_coalescedRatchetDirty && !_disposed) _persistCoalescedRatchet();
        });
  }

  /// What the un-awaited durable lane may hold before it starts dropping.
  /// Public so a caller (and a test) can read what was refused: silent drops
  /// would trade one invisible failure for another.
  final InboundAdmission inboundAdmission = InboundAdmission(
    label: 'recv', diagnosticLane: DiagnosticInboundLane.ordinary,
  );

  /// The latency lane's own bound, for tests that assert both are in place.
  InboundAdmission get realtimeAdmissionForTest => _realtimeControl.admission;

  /// Independent admission budget for live sibling-history recovery work.
  InboundAdmission get historyInboundAdmission => _ownHistory.admission;

  /// Synchronous evidence that a sender is more than the name it wrote in the
  /// `src` field — the only question admission can answer before the frame is
  /// queued, since the real consent gate needs a storage read. Provenance is
  /// what the delivery itself proves; the realtime cache is what an accepted
  /// contact already established this session.
  bool _senderIsKnown(InboundMessage m) =>
      m.provenance.isAuthenticated || _realtimeControl.isAccepted(m.src);

  Future<void> _onInbound(
    InboundMessage m, {
    bool waitForReceipts = true,
    bool live = false,
  }) {
    diagnosticJournal.record(
      DiagnosticEvent.transportReceived,
      minInterval: const Duration(seconds: 1),
    );
    final receipts = <Future<void>>[];
    var groupChunk = false;
    try {
      groupChunk =
          WireEnvelope.decode(m.payload).kind == WireKind.groupEntryChunk;
    } catch (_) {
      // Malformed ordinary frames retain their existing serialized refusal.
    }
    final lane = groupChunk ? _groupChunkInboundChain : _inboundChain;
    final next = lane.then(
      (_) => _handleInbound(
        m,
        live: live,
        onReceipt: (done) {
          if (waitForReceipts) receipts.add(done);
        },
      ),
    );
    if (groupChunk) {
      _groupChunkInboundChain = next;
    } else {
      _inboundChain = next;
    }
    // Keep explicit delivery callers' original settlement semantics, but
    // release serialized durable dispatch before the receipt transport waits.
    // The live listener does not await transport settlement. Release its
    // payload/admission reservation after durable handling; queued receipts
    // retain compact metadata only. Explicit delivery callers still join ACK.
    return waitForReceipts
        ? next.then((_) async {
            await Future.wait(receipts);
          })
        : next;
  }

  Future<void> _onRealtimeInbound(InboundMessage message) =>
      _realtimeControl.deliverInbound(message);

  Future<void> _handleInbound(
    InboundMessage m, {
    required bool live,
    void Function(Future<void>)? onReceipt,
  }) async {
    // The lane outlives dispose(): cancelling the subscription stops NEW
    // frames, it does not retract the ones already chained, and the container
    // those would write into is closed moments later by
    // MultiIdentitySession.disposeAll. Leave now — dispose() waits out
    // whatever is already past this line (audit XV-05).
    if (_disposed) {
      _declinedLocally(m, 'messaging service is closed');
      return;
    }
    devLog(
      () =>
          'xVeil[recv]: INBOUND from=${m.src.short} bytes=${m.payload.length}',
    );
    // FIRST, before anything is stored and before the ack goes back. veil
    // opened this frame on the way up, which advanced the receiving chain and
    // may have banked keys for frames that have not arrived; from here the ack
    // tells the sender to stop retransmitting. Writing after the dispatch would
    // put a throw from any handler — a malformed body, a full disk — between
    // the key changing and the key being kept.
    await _persistRatchet('recv');
    // The peer answered SOMETHING — return its sync beacon to base cadence.
    _peerSync.noteInbound(m.src);
    _nudgeRetries(m.src.hex);
    var silenceEnded = _outbox.noteHeard(m.src.hex);
    // And under the DEVICE it came from, when a direct session named one. My
    // own devices are addressed by device id while their frames arrive under
    // our shared identity, so a sibling coming back rewound nothing it was
    // owed and never stopped counting as silent.
    final device = m.srcDevice;
    if (device != null && device != m.src) {
      _nudgeRetries(device.hex);
      if (_outbox.noteHeard(device.hex)) silenceEnded = true;
    }
    if (silenceEnded) unawaited(_retryFlush());
    try {
      if (isLargeFrame(m.payload)) {
        final joined = await _largeFrames.receive(m);
        if (joined == null) return;
        try {
          await _dispatch(
            joined.message,
            live: live,
            blockedWhileReassembling: joined.wasBlocked,
            onReceipt: onReceipt,
          );
        } finally {
          joined.release();
        }
      } else {
        await _dispatch(m, live: live, onReceipt: onReceipt);
      }
    } catch (error, stack) {
      // A local failure must not authorize the mailbox to delete every copy.
      // Keep the inbox usable, but distinguish failure from durable handling.
      var kind = 'inbound-dispatch';
      try {
        final wireKind = WireEnvelope.decode(m.payload).kind;
        if (wireKind == WireKind.request || wireKind == WireKind.reconnect) {
          kind = 'contact-request-persist';
        }
      } catch (_) {
        // An undecodable carrier has no finer source-owned category.
      }
      const message = 'Inbound frame could not be processed';
      final Object safe = switch (error) {
        FileSystemException(:final osError) => FileSystemException(
          message,
          null,
          osError == null
              ? null
              : OSError('operation refused', osError.errorCode),
        ),
        FormatException() => const FormatException(message),
        _ => StateError(message),
      };
      errorJournal.record(
        kind: kind,
        error: safe,
        stack: stack,
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      _declinedLocally(m, 'inbound processing failed');
      devLog(() => 'xVeil[recv]: dispatch FAILED (${error.runtimeType})');
    }
  }

  Future<void> _ackFrame(
    InboundMessage message,
    String frameId, {
    bool direct = false,
    bool callControl = false,
    bool Function()? admitTransport,
  }) => _outbox.ackFrame(
    message,
    frameId,
    direct: direct,
    callControl: callControl,
    admitTransport: admitTransport,
  );

  /// Send [env] to [peer] durably under [frameId] (see the section comment). The
  /// receiver echoes [frameId] in its ack to retire the frame.
  Future<void> sendDurable(
    NodeId peer,
    String frameId,
    WireEnvelope envelope, {
    Future<void> Function(Uint8List wire)? liveSender,
    bool awaitLive = true,
    bool startLiveBeforeEnqueue = false,
  }) => _outbox.send(
    peer,
    frameId,
    envelope,
    liveSender: liveSender,
    awaitLive: awaitLive,
    startLiveBeforeEnqueue: startLiveBeforeEnqueue,
  );

  /// Send a call control-plane [signal] to [peer]. Ring/accept/reject/cancel/
  /// busy/end/renegotiate go via the durable pipeline — keyed `call:<id>:<type>`
  /// so a dropped frame re-drives and a re-delivery is acked+processed once.
  /// Health and live offer confirmation are best-effort signals, never
  /// durable work. A P2P→relay [CallSignalType.transportInfo] transition is
  /// durable because losing it can leave the peers on different media routes;
  /// stale re-delivery after call end is harmlessly ignored by the call-id FSM.
  Future<void> sendCallSignal(NodeId peer, CallSignal signal) =>
      _realtimeControl.sendCallSignal(peer, signal);

  /// Send a best-effort health or offer-confirmation signal if its call
  /// and network still own it
  /// when the live transport is called.
  Future<void> sendCallHealth(
    NodeId peer,
    CallSignal signal, {
    required bool Function() admitTransport,
  }) {
    if (signal.type != CallSignalType.health && !signal.isOfferCheckControl) {
      throw ArgumentError.value(
        signal.type, 'signal.type', 'Expected live call control',
      );
    }
    return _realtimeControl.sendCallSignal(
      peer,
      signal,
      admitHealth: admitTransport,
    );
  }

  /// Ask [peer] what models they have, or answer that question.
  ///
  /// Live-only, on the ordinary contact path: nothing
  /// durable, nothing acked, nothing re-driven, nothing in chat history. A
  /// question the contact was not online to hear is a question nobody heard,
  /// and a durable one would arrive days later to answer something long since
  /// settled -- with a list of this device's languages attached.
  Future<void> sendModelInventoryRequest(NodeId peer) => _realtimeControl
      .sendModelInventory(peer, const WireEnvelope.modelInventoryRequest());

  Future<void> sendModelInventoryOffer(NodeId peer, String bodyJson) =>
      _realtimeControl.sendModelInventory(
        peer,
        WireEnvelope.modelInventoryOffer(bodyJson),
      );

  /// Share this device's direct dial endpoints with an accepted contact (P2P
  /// epic). [bodyJson] is the [WireKind.p2pEndpoints] payload built by the
  /// endpoint service, which ALSO enforces the P2P policy before calling this —
  /// here we only re-assert the contact gate. Durable with a live leg, keyed by
  /// [sentAtMs] so a refreshed endpoint set is a NEW frame (the old one may
  /// still be un-acked in the outbox); the receiver treats each frame
  /// idempotently and stale addresses simply fail to dial. Returns whether the
  /// active pipeline accepted the share for sending.
  Future<bool> sendP2PEndpoints(
    NodeId peer,
    String bodyJson, {
    required int sentAtMs,
  }) => _realtimeControl.sendP2PEndpoints(peer, bodyJson, sentAtMs: sentAtMs);

  /// Re-drive un-acked durable frames over live routes, with mailbox fallback
  /// only for contact acceptance. Called from
  /// [flushOutbox].
  Future<void> _flushOutboxFrames() => _outbox.flush();

  /// Test seam for the frame flush alone. The flush is where frames are
  /// RETIRED, and "which frames does one flush delete" is a fact worth pinning
  /// without the delivery cadence around it.
  Future<void> debugFlushOutboxFrames() => _outbox.flush();

  /// A non-contact may ACK only the exact pending group-call frame addressed to
  /// it while it is still a current member of that gid. This is narrower than
  /// the ordinary accepted-contact ACK gate and cannot forge delivery of chat
  /// messages or frames belonging to another peer/group.
  Future<bool> _authorizedGroupCallAck(NodeId peer, String frameId) =>
      _outbox.authorizedGroupCallAck(peer, frameId);

  Future<bool> _authorizedExternalSpaceProposalAck(
    NodeId peer,
    String frameId,
  ) => _outbox.authorizedExternalSpaceProposalAck(peer, frameId);

  /// Locally retire a durable frame (acked, or moot): stop re-driving and
  /// re-stashing it, and drop it from the persistent outbox. [ackOutboxFrame]
  /// is a no-op for an id that is not in the outbox, so this is safe to call
  /// with an ordinary message id too.
  void _retireOutboxFrame(String peerHex, String frameId) =>
      _outbox.retire(peerHex, frameId);

  /// Retire one durable frame, as an ACK from the peer would. Lets a test drain
  /// a queue without standing up the whole acknowledgement path. Named `debug`
  /// like the other test seams in this layer, which carry no annotation because
  /// this file has no `meta` import to hang one on.
  /// Durable frames still undelivered to [peer] — what a bulk producer paces
  /// itself against, so it never trips the replication backlog cap.
  int pendingFramesFor(NodeId peer) => _outbox.pendingFor(peer.hex);

  void debugRetireOutboxFrame(String peerHex, String frameId) =>
      _retireOutboxFrame(peerHex, frameId);

  /// Put [payload] on the LIVE leg once, with nothing behind it — no outbox
  /// entry, no retry, no mailbox deposit.
  ///
  /// This exists because every measurement of the live leg through an ordinary
  /// send is a measurement of the outbox: a frame that the live leg loses is
  /// re-driven seconds later and finally carried by the mailbox, and the
  /// conversation gains its message either way. Reading "it arrived" off the
  /// message count therefore says nothing about which leg carried it — the
  /// mistake that cost a whole evening. One shot, no safety net, so a loss is
  /// visible as a loss.
  Future<void> debugLiveSendOnce(NodeId peer, Uint8List payload) =>
      _send(peer, payload);

  /// Storage key holding when [peerHex] was last authenticated-heard-from.
  static String _lastSeenKey(String peerHex) => 'peer_seen:$peerHex';

  /// One bounded advisory cache: display date plus the elapsed write
  /// throttle. Keeping two maps duplicated the peer key and retained every
  /// peer for the lifetime of the unlocked identity.
  static const _lastSeenCacheCap = 4096;
  final _lastSeen = <String, ({int wallMs, int? writtenAtMs})>{};

  /// Persist at most this often per cached peer. A busy conversation would
  /// otherwise write a settings row per inbound frame; the answer is only
  /// ever read at human resolution ("three weeks ago").
  static const _lastSeenWriteEvery = Duration(minutes: 5);

  void _rememberLastSeen(String peerHex, int wallMs, int? writtenAtMs) {
    _lastSeen.remove(peerHex);
    _lastSeen[peerHex] = (wallMs: wallMs, writtenAtMs: writtenAtMs);
    while (_lastSeen.length > _lastSeenCacheCap) {
      _lastSeen.remove(_lastSeen.keys.first);
    }
  }

  /// Record that [peer] was heard from, authenticated, just now.
  Future<void> notePeerSeen(NodeId peer) async {
    if (_disposed) return;
    final key = peer.hex;
    final now = _now().millisecondsSinceEpoch;
    final elapsed = _retryNow().millisecondsSinceEpoch;
    final written = _lastSeen[key]?.writtenAtMs;
    final throttled =
        written != null &&
        elapsed - written < _lastSeenWriteEvery.inMilliseconds;
    _rememberLastSeen(key, now, throttled ? written : elapsed);
    if (throttled) return;
    try {
      await _storage.putSetting(_lastSeenKey(key), '$now');
    } catch (_) {
      // Best-effort: a lost timestamp costs a stale "last seen", nothing more.
    }
  }

  /// When [peer] was last heard from, or null if never — which for a device
  /// group member means it has not been seen since this container was made.
  Future<DateTime?> lastSeen(NodeId peer) async {
    final key = peer.hex;
    final cached = _lastSeen[key];
    if (cached != null) {
      return DateTime.fromMillisecondsSinceEpoch(cached.wallMs);
    }
    try {
      final raw = await _storage.getSetting(_lastSeenKey(key));
      final ms = int.tryParse(raw ?? '');
      final live = _lastSeen[key];
      if (live != null) return DateTime.fromMillisecondsSinceEpoch(live.wallMs);
      if (_disposed || ms == null) return null;
      final seen = DateTime.fromMillisecondsSinceEpoch(ms);
      _rememberLastSeen(key, ms, null);
      return seen;
    } catch (_) {
      return null;
    }
  }

  /// Device -> the identity it was proven to belong to, learned from
  /// authenticated frames whose direct session or ratchet certificate named
  /// the device. Relay envelope hints do not supply this evidence.
  final Map<String, NodeId> _identityOfDevice = {};

  /// The identity [device] speaks for, if this process has seen it prove so.
  ///
  /// Everything keyed by CONTACT — the P2P policy above all — is asked about
  /// device ids too, since acks and device-scoped sends address a device. A
  /// contact's device is not itself a contact, so every such question came
  /// back "unknown": the direct-connection ladder toward any device of a
  /// multi-device contact was refused, and a peer holding a direct session
  /// to one of its devices never got one to the other (a stand: A->E 1.2 s
  /// over the relay, E->A 0.2 s direct). Null when not seen; nothing is
  /// guessed from a frame that did not prove its device.
  NodeId? identityOfDevice(NodeId device) {
    return _identityOfDevice[device.hex];
  }

  NodeId? verifiedGroupIdentity(NodeId device) {
    final identity = identityOfDevice(device);
    return identity != null && deviceProofAllowed(identity, device)
        ? identity
        : null;
  }

  /// Historical proof alone is not current authority. A missing/broken native
  /// verifier must not turn a learned revocation back into accepted consent.
  bool deviceProofAllowed(NodeId identity, NodeId device) {
    if (_disposed || _identityOfDevice[device.hex] != identity) return false;
    try {
      return _deviceAuthorization?.peerDeviceProofAllowed(
            identity.bytes,
            device.bytes,
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  /// Preserve the node's verified device/identity relation on either inbound
  /// lane. A claimed source/device pair supplies no proof. Realtime callers
  /// invoke this after control-kind and consent checks, before event dedup:
  /// a later authenticated copy may add device evidence to an earlier copy.
  void _noteAuthenticatedDevice(InboundMessage message) {
    if (!message.provenance.isAuthenticated) return;
    final device = message.srcDevice;
    if (device == null || device == message.src) return;
    unawaited(notePeerSeen(device));
    if (_identityOfDevice[device.hex] != message.src) {
      devLog(
        () =>
            'xVeil[identity]: authenticated device proof '
            '${device.short} -> ${message.src.short}',
      );
    }
    _identityOfDevice[device.hex] = message.src;
  }

  /// How long [peer] has been silent, as the durable queue times it: from
  /// when it was last heard, or — never heard — from when the queue first had
  /// something for it. Null when neither is known. What the devices screen
  /// asks before suggesting a device be unlinked.
  Future<DateTime?> silentSince(NodeId peer) => _outbox.silentSince(peer);

  /// Elapsed silence for operational decisions; [silentSince] keeps the
  /// actual local observation date for display and diagnostics.
  Future<Duration?> silentFor(NodeId peer) => _outbox.silentFor(peer);

  /// The probe cadence for a peer silent for [silence]; see the queue.
  @visibleForTesting
  static Duration silentProbeInterval(Duration silence) =>
      _MessagingOutbox.silentProbeInterval(silence);

  /// Drop every durable frame still queued for [peer].
  ///
  /// For a peer that is going away for good — a revoked device — the queue is
  /// not an optimisation any more, it is a leak. Deliberately NOT reachable
  /// from anything that merely thinks a peer is unreachable: an absent peer
  /// keeps its frames (that is what the back-pressure cap is for), only a
  /// removed one loses them.
  Future<int> dropPendingFramesFor(NodeId peer) async {
    try {
      await onOwnDeviceRevoked?.call(peer);
    } catch (_) {
      // Transport cleanup must not prevent retirement of queued state.
    }
    final int dropped;
    try {
      dropped = await _outbox.discardRevokedPeer(peer.hex);
    } catch (e) {
      devLog(
        () => 'xVeil[durable]: could not clear the revoked device outbox: $e',
      );
      return 0;
    }
    if (dropped > 0) {
      devLog(
        () =>
            'xVeil[durable]: dropped $dropped queued frame(s) for '
            '${peer.short} — it is no longer one of my devices',
      );
    }
    return dropped;
  }

  /// Frame families that carry replicated STATE, as opposed to events.
  ///
  /// Only these are safe to abandon for a peer that has stopped listening: a
  /// returning device recomputes state by asking. An ack, a call signal or an
  /// endpoint share is an event — losing one loses it for good.
  static bool _isReplicationFrame(String frameId) =>
      frameId.startsWith('grp:') ||
      frameId.startsWith('grpc:') ||
      frameId.startsWith('doc:') ||
      frameId.startsWith('docc:');

  /// Let go of replicated state queued for a peer that has stopped listening.
  ///
  /// Explicit discard only: reaching the admission cap is not evidence that
  /// the peer stopped listening and must not invoke this purge. Fresh partial
  /// transfers need their complete retry copy until the receiver commits.
  /// Normal housekeeping uses the outbox's existing age-based state expiry.
  ///
  /// Deliberately narrower than [dropPendingFramesFor]: that one is for a
  /// device removed from the group and drops everything. This one runs while
  /// the peer is still a member, so it touches STATE only and leaves every
  /// event frame alone.
  Future<int> dropReplicationBacklogFor(NodeId peer) async {
    final List<OutboxFrame> pending;
    try {
      pending = await _storage.pendingOutboxFrames();
    } catch (e) {
      devLog(() => 'xVeil[durable]: could not read the outbox to trim: $e');
      return 0;
    }
    var dropped = 0;
    for (final frame in pending) {
      if (frame.peerHex != peer.hex) continue;
      if (!_isReplicationFrame(frame.frameId)) continue;
      _retireOutboxFrame(peer.hex, frame.frameId);
      dropped++;
    }
    if (dropped > 0) {
      devLog(
        () =>
            'xVeil[durable]: let go of $dropped replicated-state frame(s) for '
            '${peer.short} — it has not acknowledged any of them, and it will '
            'ask for the current state when it is back',
      );
    }
    return dropped;
  }

  /// Durable frames still held for [peerHex]. The back-pressure cap reads this.
  int debugPendingFor(String peerHex) => _outbox.pendingFor(peerHex);

  /// Asked, on every outbound frame, to bring up a direct route toward the
  /// peer — the P2P ladder that until now only calls ever ran, which is why a
  /// conversation had no direct session to use and every message went through
  /// the mailbox.
  ///
  /// Synchronous and returning nothing on purpose: sending must not wait on it.
  /// The implementation is expected to be self-throttled and to check the
  /// per-contact opt-in itself; null (loopback / dev stack / no real P2P) means
  /// the old behaviour exactly.
  /// The name to ADDRESS a peer by, when a live session names one of its
  /// devices; null keeps the identity the caller holds.
  ///
  /// A synchronous map lookup by contract: this is consulted on the egress
  /// path of every message, ack and receipt, and the two things that could
  /// answer it honestly — a policy read and an admission check — are a
  /// storage hit and an FFI crossing. The P2P service refreshes the answer
  /// behind its own ladder throttle instead.
  ///
  /// Only the ROUTE changes. A certificate is published under the identity
  /// either way, and the daemon resolves it from the session's own proof, so
  /// nothing about sealing depends on which of a peer's names is addressed.
  NodeId? Function(NodeId peer)? routeFor;

  /// Carries out a GROUP clear request the person said yes to. Set by the group
  /// service's wiring; see [answerClearRequest].
  Future<void> Function(PendingClearRequest request)? onGroupClearAccepted;

  void Function(NodeId peer)? prepareDirectRoute;

  /// Optional one-shot check of a saved invitation when ordinary live probes
  /// are throttled. Registration alone must never report success.
  Future<bool> Function(NodeId peer, String requestId, bool Function() current)?
  restorePendingRequest;

  // ── Opt-in authorship attestation ─────────────────────────────────────────

  /// Author-side answer to incoming requests. Null means ask every time.
  SignaturePolicy Function()? signaturePolicyResolver;

  /// Prompts emitted under [SignaturePolicy.ask].
  Stream<SignatureAsk> get signatureAsks => _attestation.asks;

  Future<void> requestSignature(NodeId peer, String msgId, String body) =>
      _attestation.request(peer, msgId, body);

  Future<void> _onSignRequest(NodeId src, WireEnvelope envelope) =>
      _attestation.onRequest(src, envelope);

  Future<void> resolveSignatureAsk(SignatureAsk ask, {required bool approve}) =>
      _attestation.resolve(ask, approve: approve);

  Future<void> _onSignResponse(NodeId src, WireEnvelope envelope) =>
      _attestation.onResponse(src, envelope);

  /// Ask [dst] to connect, with an optional [greeting].
  /// Whether the request was deposited at the recipient's relay. The local
  /// durable request retries independently of this result. An already accepted
  /// contact receives an ordinary message instead; then the result describes
  /// local message submission. Neither result proves remote delivery.
  Future<bool> sendRequest(NodeId dst, String greeting) async =>
      switch (await submitContactRequest(dst, greeting)) {
        ContactRequestSubmission.refused ||
        ContactRequestSubmission.queued => false,
        _ => true,
      };

  // Hold only the most recent explicit import until a greeting is queued.
  ({BootstrapInvite invite, Object epoch, DateTime at})? _requestRoute;

  Future<bool> stageYggdrasilRequest(BootstrapInvite invite) async {
    if (_disposed) return false;
    final peer = invite.nodeId;
    final epoch = _realtimeControl._consentEpoch(peer);
    final contact = await _storage.getContact(peer);
    if (!_realtimeControl._consentCurrent(peer, epoch) ||
        contact?.status == ContactStatus.blocked) {
      return false;
    }
    _requestRoute = null;
    if (contact?.status == ContactStatus.accepted) return true;
    final id = contact?.outgoingRequestId;
    if (id == null) {
      _requestRoute = (invite: invite, epoch: epoch, at: _now());
    } else {
      await YggdrasilContacts(_storage).rememberRequest(invite, id, _now());
    }
    return _realtimeControl._consentCurrent(peer, epoch);
  }

  ContactRequestRoute? _routeForRequest(NodeId peer, String? requestId) {
    final hint = _requestRoute;
    if (hint == null || requestId == null || hint.invite.nodeId != peer) {
      return null;
    }
    final age = _now().difference(hint.at);
    if (!_realtimeControl._consentCurrent(peer, hint.epoch) ||
        age.isNegative ||
        age >= const Duration(minutes: 15)) {
      _requestRoute = null;
      return null;
    }
    return YggdrasilContacts.requestRoute(hint.invite, requestId, hint.at);
  }

  /// Report local admission separately from relay acceptance. A queued result
  /// follows durable Outbox publication; failure to publish still throws.
  /// Existing sendRequest callers retain their relay-deposit boolean contract.
  Future<ContactRequestSubmission> submitContactRequest(
    NodeId dst,
    String greeting, {
    void Function()? onStored,
  }) => _contacts.submitRequest(dst, greeting, onStored: onStored);

  Future<bool> resendRequest(NodeId dst) => _contacts.resendRequest(dst);

  /// Retract a still-pending outgoing request. A stale confirmation returns
  /// false and preserves the relationship, history and ratchet.
  Future<bool> cancelRequest(NodeId peer) => _contacts.cancelRequest(peer);

  Future<void> acceptContact(NodeId peer) => _contacts.acceptContact(peer);

  Future<void> blockContact(NodeId peer) => _contacts.blockContact(peer);

  Future<void> unblockContact(NodeId peer) => _contacts.unblockContact(peer);

  /// Messages from [peer] kept aside while it was blocked (see
  /// [WireKind.message] handling for a blocked sender).
  Future<int> heldWhileBlocked(NodeId peer) => _contacts.heldWhileBlocked(peer);

  /// Show the messages kept aside while [peer] was blocked; returns how many.
  Future<int> releaseHeldWhileBlocked(NodeId peer) =>
      _contacts.releaseHeld(peer);

  /// Forget the messages kept aside while [peer] was blocked.
  Future<void> discardHeldWhileBlocked(NodeId peer) =>
      _contacts.discardHeld(peer);

  // Local contact preferences, folders, read markers, and destructive chat
  // actions live in _MessagingConversationAdmin. These forwarding methods keep
  // MessagingService's established public API and callback ownership intact.

  Future<void> setContactName(NodeId peer, String? name) =>
      _conversationAdmin.setContactName(peer, name);

  Future<void> setContactMutedUntil(
    NodeId peer,
    DateTime? until, {
    NotificationMuteMode mode = NotificationMuteMode.none,
  }) => _conversationAdmin.setContactMutedUntil(peer, until, mode: mode);

  Future<void> setContactMuted(NodeId peer, bool muted) =>
      setContactMutedUntil(peer, muted ? kMuteForever : null);

  Future<void> setContactArchived(NodeId peer, bool archived) =>
      _conversationAdmin.setContactArchived(peer, archived);

  Future<void> setContactAllowPeerDelete(NodeId peer, bool allow) =>
      _conversationAdmin.setContactAllowPeerDelete(peer, allow);

  /// Whose request to EMPTY this conversation this device will honour.
  Future<void> setContactClearPolicy(NodeId peer, ClearRequestPolicy policy) =>
      _conversationAdmin.setContactClearPolicy(peer, policy);

  Future<void> setContactP2POverride(NodeId peer, ContactP2POverride value) =>
      _conversationAdmin.setContactP2POverride(peer, value);

  Future<void> setContactPinned(NodeId peer, bool pinned) =>
      _conversationAdmin.setContactPinned(peer, pinned);

  Future<void> setContactRetention(NodeId peer, int? days) =>
      _conversationAdmin.setContactRetention(peer, days);

  Future<void> pruneConversation(NodeId peer) =>
      _conversationAdmin.pruneConversation(peer);

  /// The conversation's shared disappearing-message window.
  Future<DisappearingSetting> disappearingOf(NodeId peer) =>
      _conversationAdmin.disappearingOf(peer);

  /// Read-time TTL boundary on the same clock as physical expiry. A UI read
  /// must not expose expired bytes while a failed/slow prune is being retried.
  Future<DateTime?> disappearingCutoffOf(NodeId peer) async =>
      (await disappearingOf(peer)).cutoffAt(_now());

  /// Choose the window and announce it to [peer]. `null`/<=0 turns it off.
  Future<void> setContactDisappearing(NodeId peer, int? seconds) =>
      _conversationAdmin.setContactDisappearing(peer, seconds);

  Future<void> setContactHideAfterRead(NodeId peer, int? seconds) =>
      _conversationAdmin.setContactHideAfterRead(peer, seconds);

  /// Messages posted at or before this instant are hidden on THIS device by
  /// the read-after window. Zero when the window is off.
  Future<int> hiddenThroughTs(NodeId peer) =>
      _conversationAdmin.hiddenThroughTs(peer);

  /// Delete whatever has outlived the window in this conversation.
  Future<int> sweepDisappearing(NodeId peer) =>
      _conversationAdmin.sweepDisappearing(peer);

  Future<void> deleteConversation(NodeId peer, {bool notifyPeer = false}) =>
      _conversationAdmin.deleteConversation(peer, notifyPeer: notifyPeer);

  Future<List<ChatFolder>> loadFolders() => _conversationAdmin.loadFolders();

  Future<ChatFolder> createFolder(
    String name, {
    List<String> members = const [],
  }) => _conversationAdmin.createFolder(name, members: members);

  Future<void> renameFolder(String folderId, String name) =>
      _conversationAdmin.renameFolder(folderId, name);

  Future<void> deleteFolder(String folderId) =>
      _conversationAdmin.deleteFolder(folderId);

  Future<void> setFolderMembership(
    String folderId,
    String peerHex,
    bool member, {
    String? sharedName,
  }) => _conversationAdmin.setFolderMembership(
    folderId,
    peerHex,
    member,
    sharedName: sharedName,
  );

  Future<void> clearConversation(NodeId peer) =>
      _conversationAdmin.clearConversation(peer);

  /// Requests to empty a conversation that nobody has answered yet — only a
  /// chat whose policy is [ClearRequestPolicy.ask] ever makes one.
  Future<List<PendingClearRequest>> pendingClearRequests() =>
      _conversationAdmin.pendingClearRequests();

  /// Put a request in the list a person answers — for a GROUP request, whose
  /// arrival the group service decides, not this layer.
  Future<void> rememberClearRequest(PendingClearRequest request) =>
      _conversationAdmin.rememberClearRequest(request);

  /// Returns true when the exact pending request was accepted and applied.
  /// Declines and stale answers return false. The requester receives no reply.
  Future<bool> answerClearRequest(
    PendingClearRequest request, {
    required bool accept,
  }) => _conversationAdmin.answerClearRequest(request, accept: accept);

  /// Fires only after a local read marker advances, for device mirroring.
  void Function(String conversationId, int tsMs)? onConversationRead;
  void Function(String conversationId, Map<String, int> positions)?
      onConversationReadPositions;

  Future<void> markRead(String conversationId) =>
      _conversationAdmin.markRead(conversationId);

  Future<bool> applyMirroredReadMark(String conversationId, int tsMs) =>
      _conversationAdmin.applyMirroredReadMark(conversationId, tsMs);

  Future<void> applyMirroredReadPosition(
    String conversationId, String author, int seq,
  ) => _conversationAdmin.applyMirroredReadPosition(conversationId, author, seq);

  /// Returns whether the entire stored message reached transport or already
  /// has a delivery receipt. If consent changes, the row remains for retries
  /// under a later accepted decision. Expired/deleted rows cannot be sent.
  /// Empty/malformed text and a peer without consent are refused before append.
  /// The API/debug hook must not report success for a message sent nowhere.
  /// [onStored] confirms the local row before journal and network work.
  Future<bool> sendText(
    NodeId dst,
    String text, {
    String? replyToId,
    String? forwardedFrom,
    List<InlineCustomEmoji> customEmoji = const [],
    void Function()? onStored,
  }) async => (await _submitText(
    dst,
    text,
    replyToId: replyToId,
    forwardedFrom: forwardedFrom,
    customEmoji: customEmoji,
    onStored: onStored,
  )).sent;

  Future<({bool retained, bool sent})> _submitText(
    NodeId dst,
    String text, {
    String? replyToId,
    String? forwardedFrom,
    List<InlineCustomEmoji> customEmoji = const [],
    void Function()? onStored,
  }) async {
    final trimmed = text.trim();
    const refused = (retained: false, sent: false);
    if (trimmed.isEmpty) return refused;
    if (isSpaceRecommendationMessageBody(trimmed)) return refused;
    if (!isValidInlineCustomEmoji(trimmed, customEmoji)) return refused;
    // Consent gate — only free-message an accepted contact.
    final epoch = await _realtimeControl._acceptedContactEpoch(dst);
    if (epoch == null || !_realtimeControl._consentCurrent(dst, epoch)) {
      return refused;
    }
    // One send time, used for BOTH our stored copy and the wire `sentAtMs`, so
    // both ends order this message identically. From the service clock ([_now])
    // so the per-message reconnect give-up age (and tests) share one timeline.
    final sentAt = _now();
    final stored = await _store(
      dst,
      MessageDirection.outgoing,
      trimmed,
      MessageStatus.sent,
      timestamp: sentAt,
      replyToId: replyToId,
      forwardedFrom: forwardedFrom,
      customEmoji: customEmoji,
      onStored: onStored,
    );
    if (stored == null) return refused;
    _signal();
    // Stays `sent` until the peer acks; the local outbox re-sends un-acked ones
    // on reconnect, so a message written offline goes out when we come back. The
    // event seq travels so the peer folds it under OUR (author, seq) and can spot
    // a gap for gap-fill.
    final sent = await _sendStoredPost(
      dst,
      stored,
      epoch,
      WireEnvelope.message(
        trimmed,
        id: stored.id,
        sentAtMs: sentAt.millisecondsSinceEpoch,
        seq: stored.seq,
        replyTo: replyToId,
        forwardedFrom: forwardedFrom,
        customEmoji: customEmoji,
      ),
    );
    return (retained: true, sent: sent);
  }

  Future<bool> _sendStoredPost(
    NodeId dst,
    Message stored,
    Object epoch,
    WireEnvelope envelope,
  ) async {
    // wantReply: embed a one-time reply path so the peer's delivery-ACK comes
    // back over THIS circuit (fast), flipping us to "delivered" without a full
    // resolve+circuit-build round-trip on their side.
    final eligibility = _StoredPostEligibility(this, dst, stored);
    return await eligibility.send(envelope.encode(), epoch, wantReply: true) ||
        eligibility.hasReceipt;
  }

  /// Send one recommendation card after the caller's explicit recipient
  /// selection. There is intentionally no bulk/broadcast primitive here.
  Future<String?> sendSpaceRecommendation(
    NodeId dst,
    SpaceRecommendationCard card,
  ) async {
    if (!card.isStructurallyValid) return null;
    try {
      final ticket = SpaceJoinCode.parse(card.joinCode);
      if (ticket.spaceId != card.spaceId ||
          ticket.isExpiredAt(_now().millisecondsSinceEpoch)) {
        return null;
      }
    } catch (_) {
      return null;
    }
    final epoch = await _realtimeControl._acceptedContactEpoch(dst);
    if (epoch == null || !_realtimeControl._consentCurrent(dst, epoch)) {
      return null;
    }
    final sentAt = _now();
    final stored = await _store(
      dst,
      MessageDirection.outgoing,
      encodeSpaceRecommendationMessage(card),
      MessageStatus.sent,
      timestamp: sentAt,
    );
    if (stored == null) return null;
    _signal();
    final sent = await _sendStoredPost(
      dst,
      stored,
      epoch,
      WireEnvelope.spaceRecommendation(
        card,
        id: stored.id,
        sentAtMs: sentAt.millisecondsSinceEpoch,
        seq: stored.seq,
      ),
    );
    return sent ? stored.id : null;
  }

  static const _spaceRecommendationsEnabledSetting =
      'privacy.space_recommendations.enabled.v1';

  Future<SpaceRecommendationRecipientPolicy>
  spaceRecommendationRecipientPolicy() async {
    final raw = await _storage.getSetting(_spaceRecommendationsEnabledSetting);
    if (raw == null || raw.isEmpty || raw == 'true') {
      return const SpaceRecommendationRecipientPolicy();
    }
    if (raw == 'false') {
      return const SpaceRecommendationRecipientPolicy(
        mode: SpaceRecommendationRecipientMode.blockAll,
      );
    }
    try {
      return SpaceRecommendationRecipientPolicy.fromJson(jsonDecode(raw)) ??
          const SpaceRecommendationRecipientPolicy();
    } catch (_) {
      return const SpaceRecommendationRecipientPolicy();
    }
  }

  Future<bool> spaceRecommendationsEnabled() async =>
      (await spaceRecommendationRecipientPolicy()).acceptsCards;

  Future<void> setSpaceRecommendationRecipientPolicy(
    SpaceRecommendationRecipientPolicy policy,
  ) async {
    await _storage.putSetting(
      _spaceRecommendationsEnabledSetting,
      jsonEncode(policy.toJson()),
    );
    _signal();
  }

  Future<void> setSpaceRecommendationsEnabled(bool enabled) =>
      setSpaceRecommendationRecipientPolicy(
        SpaceRecommendationRecipientPolicy(
          mode: enabled
              ? SpaceRecommendationRecipientMode.acceptedContacts
              : SpaceRecommendationRecipientMode.blockAll,
        ),
      );

  /// Retract a typed recommendation from exactly one accepted conversation.
  Future<bool> revokeSpaceRecommendation(NodeId peer, String messageId) =>
      _mutations.revokeSpaceRecommendation(peer, messageId);

  /// Re-send every outgoing text message still awaiting a delivery ack (i.e.
  /// `sent`, not yet `delivered`) to accepted contacts. Driven on node-connect /
  /// app-start so messages composed while offline are delivered on reconnect;
  /// the receiver dedups by id, so re-sending an already-delivered one is safe.
  Future<void> flushOutbox() => _messageDelivery.flush();

  void _sendSyncBestEffort(NodeId peer, {bool force = false}) =>
      _peerSync.sendBestEffort(peer, force: force);

  Future<void> _handlePeerSync(NodeId peer, String body, {NodeId? device}) =>
      _peerSync.handle(peer, body, device: device);

  /// Best-effort offline deposit of [wire] (the message envelope) for [peer],
  /// keyed by a stable 32-byte content id derived from the message [id]. No-op
  /// when there is no mailbox side-channel or we already stashed this message.
  void _stashInBackground(
    NodeId peer,
    String id,
    Uint8List wire, {
    bool awaitAck = false,
    required bool Function() isCurrent,
  }) => _mailboxDelivery.stashInBackground(
    peer,
    id,
    wire,
    awaitAck: awaitAck,
    isCurrent: isCurrent,
  );

  Future<bool> _maybeStash(
    NodeId peer,
    String id,
    Uint8List wire, {
    required bool Function() isCurrent,
  }) => _mailboxDelivery.maybeStash(peer, id, wire, isCurrent: isCurrent);

  /// Delete a local copy, scrub its plaintext, and stop unreferenced serving.
  /// Pass [conversationId] when known to avoid a cross-history lookup.
  Future<void> deleteMessageLocally(
    String messageId, {
    String? conversationId,
  }) => _mutations.deleteLocally(messageId, conversationId: conversationId);

  /// Durably unsend one of our outgoing messages from both peers.
  Future<void> deleteForEveryone(
    String messageId, {
    String? conversationId,
  }) => _mutations.deleteForEveryone(messageId, conversationId: conversationId);

  /// Edit one of our outgoing messages and durably propagate the new version.
  Future<void> editOwnMessage(
    String messageId,
    String newBody, {
    String? conversationId,
    List<InlineCustomEmoji> customEmoji = const [],
  }) => _mutations.editOwnMessage(
    messageId,
    newBody,
    conversationId: conversationId,
    customEmoji: customEmoji,
  );

  int _fileSends = 0;

  bool get busyForDesktopRestart =>
      _fileSends != 0 ||
      _fileTransfer._inFlight.isNotEmpty ||
      _activeStreamServes.isNotEmpty ||
      _contentStreams._pullJobs.isNotEmpty ||
      _contentStreams._serveJobs.isNotEmpty;

  /// Send a file to [dst] (gated to accepted contacts). Stores a local copy,
  /// records an outgoing file message (filePost, on the seq stream), then streams
  /// the bytes as fileMeta + fileChunk envelopes — the meta carrying the file's
  /// event seq so the receiver folds it convergently and gap-fill can heal it.
  Future<void> sendFile(
    NodeId dst,
    Uint8List bytes,
    String name, {
    String? sourcePath,
  }) async {
    _fileSends++;
    try {
      await _fileTransfer.send(dst, bytes, name, sourcePath: sourcePath);
    } finally {
      _fileSends--;
    }
  }

  // ── Content layer: decentralized, hash-verified piece transfer (Stage 2) ────
  // Sender: advertise a manifest, then serve requested pieces as paced chunks.
  // Receiver: verify the manifest, request missing pieces, verify each piece on
  // arrival, reassemble + verify the WHOLE, then surface it. Order/loss-tolerant.

  /// Content we SERVE, by contentId — the MANIFEST plus, for a LARGE send, a live
  /// [source] over the user's ORIGINAL file. [_serveChunks] reads each requested
  /// chunk either from [source] (serve-from-source: no copy of the file is kept —
  /// the sender already HAS it, so storing one would just duplicate it, and for a
  /// big file that copy is what overflows the hidden-volume index) or, when
  /// [source] is null (small / in-RAM sends), from the on-disk blob store
  /// ([readFileRange]). Either way only a small manifest sits in RAM.
  /// [servedAt] is refreshed on every advertise/request so an ACTIVE transfer
  /// stays; an idle one is evicted by [_evictServing], which closes its [source].
  Map<String, _ServedContent> get _serving => _contentServing.entries;

  /// A long serve aborts if the receiver hasn't re-requested within this window
  /// (it refreshes [_serving] freshness on every request) — i.e. it abandoned the
  /// download. Comfortably above the receiver's re-request interval so an active
  /// transfer is never cut, but well under the idle [_servingTtl].
  static const _serveAbandonTimeout = Duration(seconds: 50);

  /// Active stream serves by content id. A same-content re-send may arrive while
  /// a large file is already being streamed; in that case we must not replace the
  /// live source/path underneath the running stream. This is especially important
  /// for Android file_picker cache paths, where a second pick of the same file can
  /// invalidate the previous temporary handle.
  Map<String, int> get _activeStreamServes => _contentServing.activeStreams;

  /// Re-opens a serve source for a persisted file path (DURABLE offers): on a
  /// reoffer request after our [_serving] entry is gone (restart / TTL), the
  /// sender re-opens the original file and re-serves. Injected because the
  /// dart:io open lives in the data layer (the service stays io-free). Null ⇒
  /// durable re-serve is off (tests / not wired) — a stale offer then needs a
  /// re-send. Returns null if the path can't be opened (file moved / SAF expired).
  Future<ServeSource?> Function(String path)? get sourceOpener =>
      _contentServing.sourceOpener;
  set sourceOpener(Future<ServeSource?> Function(String path)? value) {
    _contentServing.sourceOpener = value;
  }

  /// May the durable source at `path`, authorized when it was sent by `roots`,
  /// still be opened?
  ///
  /// Set by whoever owns the grants — the API layer, which is the only place
  /// that knows which folders a live token allows. Consulted ONLY for records
  /// that carry roots, so a file a person picked in this app is unaffected.
  /// Null with a rooted record means refuse: see [_openVerifiedServedSource].
  ///
  /// Never cached. A durable offer used to outlive both the folder leaving the
  /// token and the token being revoked, and kept serving out of the former
  /// root for as long as a peer kept asking.
  Future<bool> Function(String path, List<String> roots)?
  servedSourceAuthorizer;

  /// Test seam: how many files are currently cached for serving / being fetched
  /// (so a test can assert the RAM caches stay bounded by the eviction logic).
  int get servingCount => _contentServing.count;
  int get fetchingCount => _contentFetching.count;

  // This transport hint expires with the exact in-memory offer. It never
  // grants consent or changes the transport for other files or members.
  final _datagramOnlyHolders = Expando<NodeId>();
  final _waitingForHolder = <String, void Function(NodeId)>{};

  /// RAM-only handles for offered-but-not-yet-downloaded files. Full manifests
  /// and compact refs share one bounded registry in [_contentAvailability].
  Map<String, Map<NodeId, ContentManifest>> get _offered =>
      _contentAvailability.offered;
  Map<String, _ContentManifestRefOffer> get _offeredRefs =>
      _contentAvailability.offeredRefs;

  /// Test seam for the combined full-manifest + compact-ref memory bound.
  int get offeredContentCount => _contentAvailability.offerCount;

  /// Per-identity auto-download policy (size cap + blocked types): which incoming
  /// files download silently vs. surface as an OFFER the user must accept — so a
  /// peer can't silently fill the disk or push an executable unbidden (Phase A1).
  /// Loaded from THIS identity's storage on [start]; the safe default applies
  /// until then (and for a fresh identity). Edited via [setFileDownloadPolicy].
  FileDownloadPolicy _filePolicy = FileDownloadPolicy.defaults;
  static const _kFilePolicySetting = 'file_policy';

  /// This identity's current incoming-file policy (read by the settings UI).
  FileDownloadPolicy get fileDownloadPolicy => _filePolicy;

  /// Apply + persist a new auto-download policy for THIS identity. Takes effect
  /// immediately (the next offer is judged against it) and survives restart.
  Future<void> setFileDownloadPolicy(FileDownloadPolicy policy) async {
    _filePolicy = policy;
    await _storage.putSetting(_kFilePolicySetting, jsonEncode(policy.toJson()));
  }

  /// Load this identity's stored policy (called from [start]); a missing or
  /// corrupt blob leaves the safe default in place.
  Future<void> _loadFilePolicy() async {
    try {
      final raw = await _storage.getSetting(_kFilePolicySetting);
      if (raw != null && raw.isNotEmpty) {
        _filePolicy = FileDownloadPolicy.fromJson(
          jsonDecode(raw) as Map<String, dynamic>,
        );
      }
    } catch (_) {
      // Unparseable / store hiccup → keep defaults (fail safe, not open).
    }
  }

  /// Fires when a content transfer COMPLETES (all pieces streamed to disk). No
  /// bytes — the blob is on disk under contentId; read it via loadFile /
  /// readFileRange rather than holding the whole file in RAM.
  /// [savedToPath] is set only for an unencrypted download-to-file completion —
  /// the plaintext file's path (so the UI can say where it landed); null for a
  /// normal store (encrypted tier / in-volume).
  final _contentReceived =
      StreamController<
        ({String contentId, String name, String? savedToPath})
      >.broadcast();
  Stream<({String contentId, String name, String? savedToPath})>
  get contentReceived => _contentReceived.stream;

  void _publishContentReceived(
    String contentId,
    String name, {
    required int progressTotal,
    String? savedToPath,
  }) {
    if (_contentReceived.isClosed) return;
    _downloadResume.received(contentId, savedToPath);
    if (!_contentProgress.isClosed) {
      _contentProgress.add((
        contentId: contentId,
        done: progressTotal,
        total: progressTotal,
      ));
    }
    _contentReceived.add((
      contentId: contentId,
      name: name,
      savedToPath: savedToPath,
    ));
  }

  /// Download progress in pieces or bytes, shown on the file bubble.
  /// The final update has done == total and is published with completion.
  final _contentProgress =
      StreamController<({String contentId, int done, int total})>.broadcast();
  Stream<({String contentId, int done, int total})> get contentProgress =>
      _contentProgress.stream;

  /// Fires when a download attempt can't proceed. The UI clears the progress
  /// of that attempt while a saved request and its destination can still resume.
  final _contentFailed =
      StreamController<_ContentDownloadFailure>.broadcast();
  late final Stream<String> contentDownloadFailed = _contentFailed.stream.map(
    (failure) => failure.contentId,
  );

  void _reportContentDownloadFailure(
    String contentId, {
    bool sourceFailure = true,
  }) {
    if (!_contentFailed.isClosed) {
      _contentFailed.add((contentId: contentId, sourceFailure: sourceFailure));
    }
  }

  /// Fires when the user explicitly cancels a content transfer. Kept separate
  /// from [contentDownloadFailed]: cancellation clears progress without showing
  /// the misleading "sender no longer serves this file" error.
  final _contentCancelled = StreamController<String>.broadcast();
  Stream<String> get contentDownloadCancelled => _contentCancelled.stream;

  /// User-cancelled ids stay latched until a fresh explicit download request.
  /// Every stream/datagram retry path consults this set, so aborting one stream
  /// cannot silently fail over to another holder behind the user's back.
  final Set<String> _cancelledDownloads = {};

  /// Re-request cadence for still-missing pieces (injectable for tests).
  final Duration _contentReRequestInterval;
  // Wire chunk per piece. Over the onion path a chunk is ONE auth_deliver message
  // (cap MAX_AUTH_DELIVER_MSG_BYTES 6144, base64+JSON framed) that fragments into
  // ceil(size/≈150 B) cells which must ALL arrive (no per-cell ARQ), so per-chunk
  // delivery is (1-p^redundancy)^cells. 512 B (~6 cells) was tuned for the BUGGY
  // rendezvous era (~50 % cell loss; 4000 B/~27 cells delivered ~2 %). With the
  // rendezvous fix delivery is now high, and a 512 B chunk wastes ~88 % of an
  // auth_deliver — millions of tiny messages for a big file. On a reliable
  // transport push it near the ceiling: 4096 B (base64+JSON ≈ 5.6 KB < 6144) is
  // the practical max, ~8× fewer messages than 512 B. Any chunk the queue/path
  // drops is healed by the chunk-granular re-request (self-correcting — never
  // lossy). Drop it back only if device logs show pieces stalling (per-chunk
  // delivery falling on a lossy path).
  static const _contentChunkBytes = 4096;
  // Per-chunk pacing: feed the local onion circuit builder steadily without
  // overflowing the per-session TX queue (a too-fast burst trips the silent
  // tx_queue drop — now logged as `LIMIT tx_queue`). Many small chunks, so keep
  // it short; tune against the tx_queue / delivery logs. Injectable so tests
  // (which deliver instantly) don't wait real-time per chunk.
  final Duration _contentPacing;

  /// How many not-yet-verified pieces a single re-request covers. Bounds the
  /// re-request size (each piece adds a ceil(chunkCount/8)-byte bitmap) so the
  /// re-request itself stays small enough to survive the lossy path, and focuses
  /// serving on a few pieces at a time so they complete sooner.
  static const _reRequestPieceWindow = 4;

  /// How many content chunks to put on the wire CONCURRENTLY before the next
  /// anti-burst pace. The serve loop used to send one chunk per [_contentPacing]
  /// (20 ms) — so a ~2250-chunk 1 MiB file spent ~45 s purely pacing. Emitting a
  /// small batch at once ("parallel parts") fills the session TX queue closer to
  /// the circuit's drain rate for a ~Nx speedup, while staying under the native
  /// auth-deliver verify queue capacity. Device logs showed batch=6 could
  /// repeatedly fill that queue (`auth-deliver verify queue unavailable`) and
  /// stall large file-save retries near the tail, so the live default is
  /// conservative and tunable with `XVEIL_CONTENT_SERVE_BATCH`.
  final int _contentServeBatch;

  /// Whether explicit plaintext save-to-file should try the fast stream/range
  /// path before the conservative piece fallback. Production defaults to the
  /// Dart define so the datagram path stays the baseline; tests and soaks can
  /// opt in without recompiling the whole app.
  final bool _plainFileStream;

  /// Files larger than this go via the content layer (hash-verified pieces over
  /// the NAT-traversing datagram path) instead of the per-chunk fileMeta push.
  // Keep the legacy fileMeta/fileChunk burst below the native session queue's
  // cell budget. Larger attachments use the paced, hash-verified content path
  // with chunk-granular retries; this includes ordinary camera screenshots.
  static const _contentThreshold = 128 * 1024;

  /// Piece size that keeps the hash-verified unit small for the stream/range
  /// path. Large manifests no longer need to fit one auth-deliver frame: when
  /// the full hash list would exceed the inline cap, we advertise a tiny
  /// manifest-ref and let the receiver fetch the full manifest over a reliable
  /// stream before pulling ranges. Keep up to a few thousand pieces before
  /// widening the piece size so very large files do not produce huge manifests.
  ///
  /// The piece is ALSO capped: it is the RAM-resident unit on every hop
  /// (hashing, verify, per-piece AEAD in the on-disk tier), so letting it
  /// scale unbounded turned "TB file" into "256 MB piece in phone RAM". Past
  /// the cap the piece COUNT grows instead — the ceiling then comes from the
  /// durable manifest (~3.6 MB storeFile cap ≈ 32 K piece hashes), i.e. ~1 TB.
  static int adaptivePieceSize(int size) {
    return ContentManifest.adaptivePieceSize(size);
  }

  /// Offer [bytes] as bare content and return its self-authenticating id.
  Future<String> sendContent(NodeId dst, Uint8List bytes, String name) =>
      _publishContent(dst, bytes, name);

  /// Share an existing content-addressed blob as a new file-post event.
  Future<bool> shareStoredContent(NodeId dst, String contentId) =>
      _shareStoredContent(dst, contentId);

  /// Send an Opus voice message with its duration and waveform sidecar.
  Future<void> sendVoice(
    NodeId dst,
    Uint8List bytes,
    int durationMs,
    List<double> waveform, {
    String? lang,
  }) => _sendVoiceContent(dst, bytes, durationMs, waveform, lang: lang);

  /// Send a round video note with an optional first-frame thumbnail.
  Future<void> sendVideoNote(
    NodeId dst,
    Uint8List bytes,
    int durationMs, {
    String? thumbB64,
  }) => _sendVideoNoteContent(dst, bytes, durationMs, thumbB64: thumbB64);

  /// Send an image sticker through the content-addressed transfer path.
  Future<void> sendSticker(NodeId dst, Uint8List bytes) =>
      _sendStickerContent(dst, bytes);

  /// Send a sticker-pack blob with an optional first-sticker thumbnail.
  Future<void> sendStickerPack(
    NodeId dst,
    Uint8List blob, {
    String? firstThumbB64,
  }) => _sendStickerPackContent(dst, blob, firstThumbB64: firstThumbB64);

  /// Hash and serve a large file directly from its source without copying it.
  ///
  /// Ownership of the source passes to the service; [close] is invoked when it
  /// is rejected, replaced, evicted, or the service is disposed.
  Future<String?> sendFileStreaming(
    NodeId dst,
    String name,
    int size,
    Future<Uint8List> Function(int offset, int length) read, {
    required Future<void> Function() close,
    String? sourcePath,
    List<String> sourceRoots = const [],
  }) => _sendFileStreamingContent(
    dst,
    name,
    size,
    read,
    close: close,
    sourcePath: sourcePath,
    sourceRoots: sourceRoots,
  );

  /// The user opted to download an OFFERED file into local STORAGE (the encrypted
  /// on-disk tier for a large file, or the hidden volume for a small one). No-op
  /// if we already hold the blob. If the in-memory manifest handle is gone (app
  /// restart — the offer MESSAGE synced via the event log but the one-shot
  /// manifest did not), ask the sender (over [peer]) to re-advertise; the
  /// download then continues automatically when the manifest arrives. The
  /// download choice itself is the §16.5 consent — a large file lands as an
  /// encrypted on-disk blob.
  Future<ContentDownloadResult> downloadContent(
    NodeId peer,
    String contentId,
  ) async {
    final preparation = _downloadResume.prepare(contentId, userInitiated: true);
    if (preparation == null) {
      return ContentDownloadResult.noOffer;
    }
    try {
      if (await preparation.wait(() => _storage.hasFile(contentId))) {
        _downloadResume.retryStoredRequest(contentId);
        _signal();
        return ContentDownloadResult.started;
      }
      devLog(
        () => 'xVeil[content]: user download ${contentId.substring(0, 12)}',
      );
      if (!await preparation.wait(
        () => _recordPendingDownload(
          contentId,
          preparation: preparation,
          mode: _PendingDownload.modeStore,
          peers: [peer],
        ),
      )) {
        return ContentDownloadResult.noOffer;
      }
      // Multi-device: in parallel, ask my OTHER devices for the bytes over the
      // membership pull (no-op unless this cid is a mirrored attachment). The
      // conversation peer may be unreachable — or, for a mirrored OUTGOING
      // file, may never have had the blob at all.
      unawaited(_tryDeviceContentPull(contentId));
      _warmStreamPeer(peer, contentId: contentId);
      // An explicit user retry overrides a terminal "gone" mark — if the bytes
      // are still gone everywhere, the next reoffer round re-marks it.
      unawaited(_clearContentGone(contentId));
      _markContentDownloadStarted(contentId);
      final retryPeers = await preparation.wait(
        () => _contentSourcePeers(
          preferred: peer,
          contentId: contentId,
          quickInventory: true,
        ),
      );
      final offered = _offered[contentId];
      final holder = offered?.containsKey(peer) == true
          ? peer
          : offered?.keys.firstOrNull;
      final manifest = offered?[holder];
      if (manifest != null &&
          await preparation.wait(
            () => _pullSwarmStream(peer, contentId, manifest, retryPeers),
          )) {
        return ContentDownloadResult.started;
      }
      final offeredRef = _offeredRefs[contentId];
      if (offeredRef != null &&
          await preparation.wait(
                () => _beginFetchFromManifestRef(
                  _offerRefPeer(offeredRef, preferred: peer),
                  contentId,
                  offeredRef.ref,
                  null,
                  null,
                ),
              ) !=
              null) {
        return ContentDownloadResult.started;
      }
      // Legacy reliable STREAM fallback for encrypted/in-store downloads: it can
      // resume across known sources after a partial payload. Keep this path, but
      // do not pre-probe the manifest here; the probe consumes a stream open and
      // can mask the very first failure that this fallback is meant to survive.
      if (await preparation.wait(
        () => _pullStream(peer, contentId, null, retryPeers: retryPeers),
      )) {
        return ContentDownloadResult.started;
      }
      // Datagram fallback (transport has no streams — e.g. a loopback fake).
      if (manifest == null || holder == null) {
        return _requestReofferFromAny(retryPeers, contentId, null);
      }
      await preparation.wait(() => _beginFetch(holder, manifest));
      return ContentDownloadResult.started;
    } on _DownloadPreparationRetired {
      return ContentDownloadResult.noOffer;
    } finally {
      preparation.finish();
    }
  }

  /// Swarm/group download primitive: fetch [contentId] from the first eligible
  /// source that can actually serve it (an accepted contact, or a peer scoped
  /// to this cid by [downloadGroupContentFromAny]). This is deliberately
  /// content-addressed — any holder of the verified blob can seed the same
  /// bytes, so a group/torrent layer can pass current members instead of
  /// depending on the original sender staying online.
  ///
  /// The normal one-peer [downloadContent] path starts the pull and returns
  /// immediately for UI responsiveness. This method awaits each stream attempt
  /// to a terminal result before trying the next source, so a dead/non-seeding
  /// peer does not strand the transfer when another eligible peer has the blob.
  Future<ContentDownloadResult> downloadGroupContentFromAny(
    Iterable<NodeId> currentMembers,
    String contentId,
  ) {
    final sources = _uniquePeers(currentMembers);
    if (sources.isEmpty) {
      return Future.value(ContentDownloadResult.noOffer);
    }
    // GroupService has already checked that self/currentMembers belong to the
    // folded group and that cid is referenced by a validated group message,
    // then sent every candidate a signed membership request. Keep this scoped
    // to (peer,cid,TTL): it must never turn group membership into a generic
    // read/probe capability.
    return _groupContent.markGroupContent(contentId).then((_) {
      if (_disposed) return ContentDownloadResult.noOffer;
      _allowGroupPullSources(contentId, sources);
      return downloadContentFromAny(sources, contentId);
    });
  }

  /// Public-Space counterpart of [downloadGroupContentFromAny]. Callers have
  /// already verified an owner-signed projection and sent every holder an
  /// exact public-media grant request; keep the receiver admission on that
  /// request's shorter lifetime rather than inheriting membership scope.
  Future<ContentDownloadResult> downloadPublicSpaceContentFromAny(
    Iterable<NodeId> holders,
    String contentId,
  ) {
    final sources = _uniquePeers(holders);
    if (sources.isEmpty) {
      return Future.value(ContentDownloadResult.noOffer);
    }
    _allowPublicPullSources(
      contentId,
      sources,
      ttl: kSpacePublicMediaGrantRequestWindow,
    );
    return downloadContentFromAny(sources, contentId);
  }

  Future<ContentDownloadResult> downloadContentFromAny(
    Iterable<NodeId> peers,
    String contentId, {
    bool userInitiated = true,
  }) => _downloadContentFromAny(peers, contentId, userInitiated: userInitiated);

  Future<ContentDownloadResult> _downloadContentFromAny(
    Iterable<NodeId> peers,
    String contentId, {
    required bool userInitiated,
    bool allowDatagramsAfterStreamFailure = false,
  }) async {
    final preparation = _downloadResume.prepare(
      contentId,
      userInitiated: userInitiated,
    );
    if (preparation == null) {
      return ContentDownloadResult.noOffer;
    }
    try {
      if (await preparation.wait(() => _storage.hasFile(contentId))) {
        if (userInitiated) _downloadResume.retryStoredRequest(contentId);
        _signal();
        return ContentDownloadResult.started;
      }
      final candidates = await preparation.wait(
        () => _downloadSourceCandidates(
          contentId,
          peers,
          quickInventory: userInitiated,
        ),
      );
      final seen = <String>{};
      var attempted = 0;
      _markContentDownloadStarted(contentId);
      if (!await preparation.wait(
        () => _recordPendingDownload(
          contentId,
          preparation: preparation,
          mode: _PendingDownload.modeStore,
          peers: candidates,
        ),
      )) {
        return ContentDownloadResult.noOffer;
      }
      final sources = await preparation.wait(
        () => _eligibleCurrentDownloadSources(contentId, candidates),
      );
      if (sources.isEmpty) {
        _downloadResume.pauseWithoutSources(contentId, candidates.length);
        return ContentDownloadResult.noOffer;
      }
      final offered = _offered[contentId];
      final offeredRef = _offeredRefs[contentId];
      Future<bool> tryDatagrams({bool siblingsOnly = false}) async {
        final known = _offered[contentId];
        for (final peer in sources) {
          final manifest = known?[peer];
          if (manifest == null) continue;
          if (siblingsOnly && _datagramOnlyHolders[manifest] != peer) continue;
          return preparation.wait(
            () => _tryDatagramFallback(
              peer,
              siblingsOnly ? [peer] : sources,
              manifest,
              preparation.isCurrent,
            ),
          );
        }
        return false;
      }

      if (await tryDatagrams(siblingsOnly: _transport is StreamTransport)) {
        return ContentDownloadResult.started;
      }
      if (offered != null) {
        // A fresh advertisement identifies peers that actually answered with
        // this content. Start the range swarm from those holders only; mixing
        // every merely-eligible group member back in here would put offline
        // non-holders ahead of the live announcer and recreate the timeout the
        // holder hint is meant to avoid. The blind candidate loop below remains
        // the compatibility fallback if every advertised holder fails.
        final advertisedSources = [
          for (final source in sources)
            if (offered.containsKey(source)) source,
        ];
        final swarmManifest = offered[advertisedSources.firstOrNull];
        if (swarmManifest != null &&
            await preparation.wait(
              () => _pullSwarmPiecesToCompletion(
                advertisedSources,
                swarmManifest,
              ),
            )) {
          return ContentDownloadResult.started;
        }
      }
      if (offeredRef != null &&
          await preparation.wait(
                () => _beginFetchFromManifestRef(
                  sources.firstWhere(
                    (source) => offeredRef.peers.containsKey(source.hex),
                    orElse: () => sources.first,
                  ),
                  contentId,
                  offeredRef.ref,
                  null,
                  null,
                ),
              ) !=
              null) {
        return ContentDownloadResult.started;
      }
      // No live offer survived (the common group-reseed case after a requester
      // restart). Probe every authorized candidate in parallel for the manifest
      // instead of spending one full native stream-open timeout per offline or
      // non-holding member. The probe asks for one payload byte, validates the
      // content-addressed manifest, and closes; the first real holder wins.
      final earlyOffer = Completer<void>();
      void onHolder(NodeId peer) {
        if (earlyOffer.isCompleted || !sources.contains(peer)) return;
        final manifest = _offered[contentId]?[peer];
        if (manifest == null) return;
        // A late reply from the only candidate supersedes its own stalled
        // header probe. Keep racing independent stream sources in a swarm.
        if (_datagramOnlyHolders[manifest] == peer || sources.length == 1) {
          earlyOffer.complete();
        }
      }

      _waitingForHolder[contentId] = onHolder;
      final discovered = await preparation
          .wait(
            () => Future.any([
              _raceManifestHeaders(sources, contentId, stop: earlyOffer),
              earlyOffer.future.then<(NodeId, ContentManifest)?>((_) => null),
            ]),
          )
          .whenComplete(() {
            if (_waitingForHolder[contentId] == onHolder) {
              _waitingForHolder.remove(contentId);
            }
          });
      // Re-read the scoped offer after the race. A device can answer a
      // redelivered request after the first stream already stalled.
      if (discovered == null && await tryDatagrams(siblingsOnly: true)) {
        return ContentDownloadResult.started;
      }
      // An existing offer already had its range attempts above. Only a
      // new probe result or a late offer justifies another range pull.
      if (sources.length == 1 &&
          _streamRangeEnabled &&
          (discovered != null || earlyOffer.isCompleted)) {
        final peer = sources.single;
        final manifest = discovered?.$2 ?? _offered[contentId]?[peer];
        if (manifest != null &&
            manifest.pieceCount > 1 &&
            (earlyOffer.isCompleted ||
                await preparation.wait(() => _hasStoredPiece(manifest))) &&
            await preparation.wait(
              () => _pullSwarmPiecesToCompletion([peer], manifest),
            )) {
          return ContentDownloadResult.started;
        }
      }
      if (discovered != null) {
        seen.add(discovered.$1.hex);
        attempted++;
        _rememberOfferedManifest(discovered.$1, discovered.$2);
        devLog(
          () =>
              'xVeil[content]: swarm manifest race '
              '${contentId.substring(0, 12)} won by ${discovered.$1.short}',
        );
        final ok = await preparation.wait(
          () => _pullStreamToCompletion(
            discovered.$1,
            contentId,
            groupAlternatives: sources,
          ),
        );
        if (ok == true ||
            await preparation.wait(() => _storage.hasFile(contentId))) {
          return ContentDownloadResult.started;
        }
      }
      for (final peer in sources) {
        if (!seen.add(peer.hex)) continue;
        if (!await preparation.wait(
          () => _eligiblePullSource(peer, contentId),
        )) {
          continue;
        }
        attempted++;
        devLog(
          () =>
              'xVeil[content]: swarm download '
              '${contentId.substring(0, 12)} trying ${peer.short}',
        );
        final ok = await preparation.wait(
          () => _pullStreamToCompletion(
            peer,
            contentId,
            groupAlternatives: sources,
          ),
        );
        if (ok == true ||
            await preparation.wait(() => _storage.hasFile(contentId))) {
          return ContentDownloadResult.started;
        }
        devLog(
          () =>
              'xVeil[content]: swarm source failed '
              '${contentId.substring(0, 12)} <- ${peer.short}',
        );
      }
      if (allowDatagramsAfterStreamFailure && await tryDatagrams()) {
        return ContentDownloadResult.started;
      }
      devLog(
        () =>
            'xVeil[content]: swarm download failed '
            '${contentId.substring(0, 12)} sources=$attempted',
      );
      _reportContentDownloadFailure(contentId);
      return ContentDownloadResult.noOffer;
    } on _DownloadPieceWriteFailure catch (failure) {
      if (preparation.isCurrent()) _reportPiecePullFailure(contentId, failure);
      return ContentDownloadResult.noOffer;
    } on _DownloadPreparationRetired {
      return ContentDownloadResult.noOffer;
    } finally {
      preparation.finish();
    }
  }

  /// The user opted to download an OFFERED file UNENCRYPTED, straight to a
  /// plaintext file they picked. [write]/[close] is the file sink (created in the
  /// UI); each verified piece is written at its byte offset, nothing is kept in
  /// the app. On completion the file is closed and a [contentReceived] event
  /// fires carrying [savedPath]. If the manifest handle is gone, the sender is
  /// asked to re-advertise (the sink is held until it arrives or times out).
  /// [flush] confirms buffered writes before publishing a completed save.
  /// [discardOnIntentWriteFailure] is for a newly reserved file. The callback
  /// runs after closing its sink if saving the resume intent fails.
  Future<ContentDownloadResult> downloadContentToFile(
    NodeId peer,
    String contentId,
    String savedPath, {
    required Future<void> Function(int offset, Uint8List bytes) write,
    required Future<void> Function() close,
    Future<void> Function()? flush,
    String? destinationIdentity,
    void Function()? discardOnIntentWriteFailure,
  }) async {
    destinationIdentity ??= plainDownloadDestinationIdentity(savedPath);
    Future<void>? closing;
    Future<void> closeSink() async {
      await _contentStreams.waitForDestination(
        closing ??= Future<void>.sync(close).timeout(const Duration(seconds: 5)),
      );
    }

    final preparation = _downloadResume.prepare(contentId, userInitiated: true);
    if (preparation == null) {
      await closeSink();
      return ContentDownloadResult.noOffer;
    }
    try {
      final _FetchSink sink = (
        saveOwner: preparation.token,
        destinationIdentity: destinationIdentity,
        write: (offset, bytes) => _contentStreams.destinationIo(
          savedPath, 'write', () => write(offset, bytes),
        ),
        flush: flush,
        close: closeSink,
        read: null,
      );
      _fetchSavePath[contentId] = (path: savedPath, sink: sink);
      devLog(
        () =>
            'xVeil[content]: user download-to-file (unencrypted) '
            '${contentId.substring(0, 12)} -> $savedPath',
      );
      unawaited(_clearContentGone(contentId));
      _markContentDownloadStarted(contentId);
      final hasStoredCopy = await preparation.wait(
        () => _hasLocalDownloadCopy(contentId),
      );
      // The selected path supersedes any previous request even when the
      // container already holds a copy.
      if (!await preparation.wait(
        () => _recordPendingDownload(
          contentId,
          preparation: preparation,
          mode: _PendingDownload.modeFile,
          savedPath: savedPath,
          destinationIdentity: destinationIdentity,
          peers: [peer],
          failedClose: closeSink,
          discardOnIntentWriteFailure: discardOnIntentWriteFailure,
        ),
      )) {
        return ContentDownloadResult.noOffer;
      }
      if (hasStoredCopy) {
        final exported = await preparation.wait(
          () => _exportStoredContentToSink(contentId, sink, savedPath),
        );
        if (exported == _StoredDownloadExport.saved) {
          return ContentDownloadResult.started;
        }
        if (exported == _StoredDownloadExport.failed) {
          return ContentDownloadResult.noOffer;
        }
      }
      _warmStreamPeer(peer, contentId: contentId);
      final retryPeers = await preparation.wait(
        () => _contentSourcePeers(
          preferred: peer,
          contentId: contentId,
          quickInventory: true,
        ),
      );
      // A save during auto-download can export that verified copy when ready.
      // Join before opening a plaintext stream, which would download it twice.
      final activeFetch = _contentFetching.active(contentId);
      if (activeFetch != null && activeFetch.sink == null) {
        await preparation.wait(
          () => _beginFetch(activeFetch.peer, activeFetch.manifest, sink: sink),
        );
        return ContentDownloadResult.started;
      }
      final offered = _offered[contentId];
      final holder = offered?.containsKey(peer) == true
          ? peer
          : offered?.keys.firstOrNull;
      final manifest = offered?[holder];
      if (holder != null && manifest != null) {
        return await preparation.wait(
          () => _beginDownloadWithManifest(
            holder,
            contentId,
            manifest,
            sink,
            savedPath,
            retryPeers: retryPeers,
          ),
        );
      }
      final offeredRef = _offeredRefs[contentId];
      if (offeredRef != null) {
        final result = await preparation.wait(
          () => _beginFetchFromManifestRef(
            _offerRefPeer(offeredRef, preferred: peer),
            contentId,
            offeredRef.ref,
            sink,
            savedPath,
          ),
        );
        if (result != null) return result;
      }
      // The caller knows the sender and content id, but the one-shot manifest/ref
      // announcement may have been lost. Probe the manifest from a reliable stream
      // and then use the parallel range/swarm path before parking a plaintext save
      // behind the lossy reoffer control path.
      final result = await preparation.wait(
        () => _beginFetchFromStreamManifest(
          peer,
          contentId,
          sink,
          savedPath: savedPath,
          peers: retryPeers,
        ),
      );
      if (result != null) return result;
      return _requestReofferFromAny(retryPeers, contentId, sink);
    } on _DownloadPreparationRetired {
      return ContentDownloadResult.noOffer;
    } catch (_) {
      try {
        await closeSink();
      } catch (_) {
        // Keep the original preparation error and still release this owner.
      }
      _forgetFetchSavePath(contentId, owner: preparation.token);
      rethrow;
    } finally {
      if (!preparation.isCurrent()) {
        try {
          await closeSink();
        } catch (_) {}
        _forgetFetchSavePath(contentId, owner: preparation.token);
      }
      preparation.finish();
    }
  }

  /// Swarm/group variant of [downloadContentToFile]: write verified plaintext
  /// bytes to [savedPath] from the first known holder that can serve [contentId].
  ///
  /// This is used by debug/soak automation and the future group/torrent layer:
  /// the caller may pass all accepted holders it knows about, while the service
  /// augments that list with live offers and persisted incoming file-offer
  /// messages. The app storage remains empty; successful completion only records
  /// [savedPath] as an external plaintext destination.
  /// As in [downloadContentToFile], the caller can release a fresh reservation
  /// with [discardOnIntentWriteFailure] after its sink closes.
  Future<ContentDownloadResult> downloadContentToFileFromAny(
    Iterable<NodeId> peers,
    String contentId,
    String savedPath, {
    required Future<void> Function(int offset, Uint8List bytes) write,
    required Future<void> Function() close,
    Future<void> Function()? flush,
    // Non-null on a RESUME: reads pieces back off disk so the swarm skips the
    // ones already written (see [_FetchSink.read]).
    Future<Uint8List?> Function(int offset, int length)? read,
    bool userInitiated = true,
    String? destinationIdentity,
    void Function()? discardOnIntentWriteFailure,
  }) async =>
      await _downloadContentToFileFromAny(
        peers,
        contentId,
        savedPath,
        (write: write, close: close, read: read),
        userInitiated: userInitiated,
        flush: flush,
        destinationIdentity:
            destinationIdentity ?? plainDownloadDestinationIdentity(savedPath),
        discardOnIntentWriteFailure: discardOnIntentWriteFailure,
      ) ??
      ContentDownloadResult.noOffer;

  /// In verification-only mode, null means the destination lacks valid bytes.
  Future<ContentDownloadResult?> _downloadContentToFileFromAny(
    Iterable<NodeId> peers,
    String contentId,
    String savedPath,
    VeilPlainFileSink destination, {
    required bool userInitiated,
    bool preferStoredCopy = false,
    Future<void> Function()? flush,
    String? destinationIdentity,
    FileSystemException? writeFailure,
    _PendingFileVerification? verifyOnly,
    void Function()? discardOnIntentWriteFailure,
  }) async {
    Future<void>? closing;
    Future<void> closeSink() async {
      await _contentStreams.waitForDestination(
        closing ??= Future<void>.sync(destination.close).timeout(
          const Duration(seconds: 5),
        ),
      );
    }

    final preparation = _downloadResume.prepare(
      contentId,
      userInitiated: userInitiated,
    );
    if (preparation == null) {
      await closeSink();
      return ContentDownloadResult.noOffer;
    }
    try {
      final read = destination.read;
      final _FetchSink sink = (
        saveOwner: preparation.token,
        destinationIdentity: destinationIdentity,
        write: (offset, bytes) => _contentStreams.destinationIo(
          savedPath, 'write', () => destination.write(offset, bytes),
        ),
        flush: flush,
        close: closeSink,
        read: read == null ? null : (offset, length) =>
            _contentStreams.destinationIo(
              savedPath, 'read', () => read(offset, length),
            ),
      );
      _fetchSavePath[contentId] = (path: savedPath, sink: sink);
      bool ownsDestination() =>
          preparation.isCurrent() && _ownsFetchSavePath(contentId, sink);
      Future<ContentDownloadResult?> verifySavedDestination() async {
        if (sink.read == null) return null;
        final verification = await preparation.wait(
          () => _downloadResume.verificationFor(contentId, ownsDestination),
        );
        if (verification == null) return null;
        return preparation.wait(
          () => _verifyPendingFileOnDisk(
            contentId,
            verification,
            sink,
            isCurrent: ownsDestination,
          ),
        );
      }

      if (verifyOnly != null) {
        return await preparation.wait(
          () => _verifyPendingFileOnDisk(
            contentId,
            verifyOnly,
            sink,
            isCurrent: ownsDestination,
          ),
        );
      }
      devLog(
        () =>
            'xVeil[content]: user download-to-file-any (unencrypted) '
            '${contentId.substring(0, 12)} -> $savedPath',
      );
      _markContentDownloadStarted(contentId);
      if (writeFailure != null) {
        final verified = await verifySavedDestination();
        if (verified != null) return verified;
        // The destination still needs bytes. Keep the saved request and let
        // the resumer surface the original OS error without opening a stream.
        throw writeFailure;
      }
      final hasStoredCopy =
          preferStoredCopy ||
          await preparation.wait(() => _hasLocalDownloadCopy(contentId));
      final knownCandidates = hasStoredCopy
          ? null
          : await preparation.wait(
              () => _downloadSourceCandidates(
                contentId,
                peers,
                quickInventory: userInitiated,
              ),
            );
      // An automatic local export already has a durable request. An explicit
      // save must replace it before touching the destination.
      if ((userInitiated || !hasStoredCopy) &&
          !await preparation.wait(
            () => _recordPendingDownload(
              contentId,
              preparation: preparation,
              mode: _PendingDownload.modeFile,
              savedPath: savedPath,
              destinationIdentity: destinationIdentity,
              peers: knownCandidates ?? peers,
              failedClose: closeSink,
              discardOnIntentWriteFailure: discardOnIntentWriteFailure,
            ),
          )) {
        return ContentDownloadResult.noOffer;
      }
      if (hasStoredCopy) {
        final exported = await preparation.wait(
          () => _exportStoredContentToSink(contentId, sink, savedPath),
        );
        if (exported == _StoredDownloadExport.saved) {
          return ContentDownloadResult.started;
        }
        if (exported == _StoredDownloadExport.failed) {
          return ContentDownloadResult.noOffer;
        }
        final recovered = await verifySavedDestination();
        if (recovered != null) return recovered;
        if (!userInitiated &&
            await preparation.wait(() => isContentUnavailable(contentId))) {
          if (ownsDestination()) _downloadResume.finishUnavailable(contentId);
          _forgetFetchSavePath(contentId, owner: preparation.token);
          await closeSink();
          return ContentDownloadResult.noOffer;
        }
      }
      final candidates =
          knownCandidates ??
          await preparation.wait<List<NodeId>>(
            () => _downloadSourceCandidates(
              contentId,
              peers,
              quickInventory: userInitiated,
            ),
          );
      final activeFetch = _contentFetching.active(contentId);
      if (activeFetch != null && activeFetch.sink == null) {
        await preparation.wait(
          () => _beginFetch(activeFetch.peer, activeFetch.manifest, sink: sink),
        );
        return ContentDownloadResult.started;
      }
      final sources = await preparation.wait(
        () => _eligibleCurrentDownloadSources(contentId, candidates),
      );
      if (sources.isEmpty) {
        return _contentAvailability.requestReofferFromAny(
          sources,
          contentId,
          sink,
          unavailableCandidates: candidates.length,
        );
      }
      final offered = _offered[contentId];
      final offeredRef = _offeredRefs[contentId];
      final preferred = sources
          .where((source) => offered?.containsKey(source) ?? false)
          .firstOrNull;
      final manifest = offered?[preferred];
      if (preferred != null && manifest != null) {
        return await preparation.wait(
          () => _beginDownloadWithManifest(
            preferred,
            contentId,
            manifest,
            sink,
            savedPath,
            retryPeers: sources,
          ),
        );
      }
      if (offeredRef != null) {
        final result = await preparation.wait(
          () => _beginFetchFromManifestRef(
            sources.firstWhere(
              (source) => offeredRef.peers.containsKey(source.hex),
              orElse: () => sources.first,
            ),
            contentId,
            offeredRef.ref,
            sink,
            savedPath,
          ),
        );
        if (result != null) return result;
      }
      final result = await preparation.wait(
        () => _beginFetchFromStreamManifest(
          sources.first,
          contentId,
          sink,
          savedPath: savedPath,
          peers: sources,
        ),
      );
      if (result != null) return result;
      return _requestReofferFromAny(sources, contentId, sink);
    } on _DownloadPreparationRetired {
      return ContentDownloadResult.noOffer;
    } catch (_) {
      try {
        await closeSink();
      } catch (_) {
        // Keep the original preparation error and still release this owner.
      }
      _forgetFetchSavePath(contentId, owner: preparation.token);
      rethrow;
    } finally {
      if (verifyOnly != null || !preparation.isCurrent()) {
        try {
          await closeSink();
        } catch (_) {}
        _forgetFetchSavePath(contentId, owner: preparation.token);
      }
      preparation.finish();
    }
  }

  /// Surface user intent immediately. The stream path may spend seconds opening
  /// an anonymous circuit before the manifest / first verified piece arrives;
  /// without this, the file bubble looks like the tap was ignored.
  void _markContentDownloadStarted(String contentId) {
    if (!_contentProgress.isClosed) {
      _contentProgress.add((contentId: contentId, done: 0, total: 1));
    }
  }

  /// Cancel an in-flight or parked download. The UI can request cleanup of
  /// the partial file after the service verifies its stored identity.
  Future<String?> cancelContentDownload(
    String contentId, {
    bool discardPartial = false,
  }) => _downloadResume.cancel(contentId, discardPartial: discardPartial);

  /// Retry a paused request with its persisted destination and saved pieces.
  void resumePausedContentDownload(String contentId) =>
      _downloadResume.resumePausedRequest(contentId);

  // ------------------------------------------------------------------------
  // AUTO-RESUME of interrupted downloads (torrent-like).
  //
  // Every explicit download request (the four public entry points) writes a
  // durable record into the settings KV. The record survives restarts; it is
  // cleared only when the content completes (contentReceived / blob present /
  // plaintext savedPath recorded). A driver re-issues the download:
  //   - on service start (post-unlock), staggered;
  //   - on node (re)connect (reconcileOnConnect);
  //   - when an offer/manifest for a pending content id arrives (sender came
  //     back online);
  //   - after each contentDownloadFailed, with exponential backoff.
  // The encrypted tier resumes at PIECE granularity (verified pieces persist
  // in the blob store). A plain-file restart hash-verifies existing destination
  // pieces without separate piece bookkeeping. A destination that cannot reopen
  // retains its intent through bounded retries, then parks; a lost sandbox grant
  // may require the user to select a destination again.

  /// Tunable delays (tests shrink these; production keeps the defaults).
  Duration get downloadResumeStartDelay => _downloadResume.startDelay;
  set downloadResumeStartDelay(Duration value) {
    _downloadResume.startDelay = value;
  }

  Duration get downloadResumeBackoffBase => _downloadResume.backoffBase;
  set downloadResumeBackoffBase(Duration value) {
    _downloadResume.backoffBase = value;
  }

  Duration get downloadResumeBackoffCap => _downloadResume.backoffCap;
  set downloadResumeBackoffCap(Duration value) {
    _downloadResume.backoffCap = value;
  }

  Duration get downloadResumeLiveGrace => _downloadResume.liveGrace;
  set downloadResumeLiveGrace(Duration value) {
    _downloadResume.liveGrace = value;
  }

  /// Cancel every durable auto-resume: stop the timers, forget the parked
  /// set + attempt counters, and wipe the persisted registry. Used by the
  /// bench purge hook to clear obsolete durable download requests.
  /// Returns how many pending downloads were dropped.
  Future<int> clearPendingDownloads() => _downloadResume.clearPending();

  /// Pending-download records that should auto-resume (test/UI introspection).
  /// Test seam, see [_MessagingDownloadResume.resumeTicks].
  int get autoResumeTicks => _downloadResume.resumeTicks;

  Future<List<String>> pendingAutoResumeContentIds() =>
      _downloadResume.pendingContentIds();

  /// Current durable requests and their retry state, including paused downloads
  /// waiting for new evidence that a holder is available.
  Stream<Map<String, ContentResumeState>> get contentResumeState =>
      _downloadResume.resumeState;
  Stream<String> get contentDownloadDestinationAccessDenied =>
      _downloadResume.destinationAccessDenied;

  Stream<String> get contentDownloadDestinationNeedsSelection =>
      _downloadResume.destinationNeedsSelection;

  Future<bool> _recordPendingDownload(
    String contentId, {
    required String mode,
    required _DownloadPreparation preparation,
    String? savedPath,
    String? destinationIdentity,
    required Iterable<NodeId> peers,
    Future<void> Function()? failedClose,
    void Function()? discardOnIntentWriteFailure,
  }) async {
    try {
      await _downloadResume.record(
        contentId,
        mode: mode,
        savedPath: savedPath,
        destinationIdentity: destinationIdentity,
        peers: peers,
        isCurrent: preparation.isCurrent,
        userInitiated: preparation.userInitiated,
      );
      if (!preparation.isCurrent()) {
        if (failedClose != null) {
          _forgetFetchSavePath(contentId, owner: preparation.token);
          try {
            await failedClose();
          } catch (_) {}
        }
        return false;
      }
      return true;
    } catch (_) {
      if (!preparation.isCurrent()) {
        _forgetFetchSavePath(contentId, owner: preparation.token);
        try {
          await failedClose?.call();
        } catch (_) {}
        return false;
      }
      errorJournal.record(
        kind: 'download-resume-write',
        error: StateError('Download request could not be saved'),
        atMs: DateTime.now().millisecondsSinceEpoch,
      );
      if (failedClose != null) {
        _forgetFetchSavePath(contentId, owner: preparation.token);
        try {
          await failedClose();
          if (preparation.isCurrent()) discardOnIntentWriteFailure?.call();
        } catch (_) {}
      }
      if (!preparation.isCurrent()) return false;
      _reportContentDownloadFailure(contentId);
      throw StateError('Download request could not be saved');
    }
  }

  /// Per-content count of pull executions currently in flight (sequential
  /// [_runPull] / the range swarm). The auto-resume driver consults it so it
  /// never stacks a second concurrent pull onto a live one — a duplicate
  /// wastes bandwidth and makes the shared progress channel oscillate.
  void _pullStarted(String contentId) {
    _fileActivity.enter();
    _downloadResume.pullStarted(contentId);
  }

  void _pullEnded(String contentId) {
    _downloadResume.pullEnded(contentId);
    _fileActivity.leave();
  }

  /// Persist [m] once if a durable pending download exists for it — offers
  /// often arrive as manifest-REFS, so the full manifest only becomes known
  /// mid-pull (stream header / ref resolve); this is what makes a
  /// piece-granular resume possible after a restart.
  Future<void> _persistManifestIfPending(ContentManifest manifest) =>
      _downloadResume.persistManifestIfPending(manifest);

  Future<ContentManifest?> _loadPersistedManifest(String contentId) =>
      _downloadResume.loadPersistedManifest(contentId);

  void _completePendingDownload(String contentId) =>
      _downloadResume.complete(contentId);

  Future<void> _startDownloadResumer() => _downloadResume.start();

  /// Best-effort pre-warm of the outbound stream path toward [peer] (see
  /// [StreamTransport.warmStreamPeer]). Fire-and-forget: never blocks the
  /// caller and never throws. For a pull, warm the same offering device that
  /// openStream will use; the identity's advertisement can be mailbox-only or
  /// point to a sibling without the bytes.
  void _warmStreamPeer(NodeId peer, {String? contentId}) =>
      _downloadResume.warmPeer(peer, contentId: contentId);

  /// Sink opener used to re-drive plain-file downloads (injectable for tests;
  /// dart:io stays in the data layer). [resume]=true reopens WITHOUT truncating
  /// and exposes a reader so already-written pieces are hash-verified + skipped.
  Future<VeilPlainFileSink?> Function(String path, {bool resume})
  get plainFileSinkOpener => _downloadResume.plainFileSinkOpener;
  set plainFileSinkOpener(
    Future<VeilPlainFileSink?> Function(String path, {bool resume}) value,
  ) {
    _downloadResume.plainFileSinkOpener = value;
  }

  /// Destination paths for in-flight unencrypted-to-file downloads (so the
  /// completion event can report where the plaintext file landed).
  final Map<String, ({String path, _FetchSink sink})> _fetchSavePath = {};

  bool _ownsFetchSavePath(String contentId, _FetchSink sink) =>
      !_disposed &&
      identical(_fetchSavePath[contentId]?.sink.saveOwner, sink.saveOwner);

  Future<void> _verifyPlainFileEndAt(
    _FetchSink sink,
    int length, {
    bool requireVerifiedEnd = false,
  }) async {
    final tail = await sink.read?.call(length, 1);
    if (tail?.isNotEmpty == true || (requireVerifiedEnd && tail == null)) {
      throw StateError('Download destination length does not match');
    }
  }

  String? _forgetFetchSavePath(String contentId, {Object? owner}) {
    final destination = _fetchSavePath[contentId];
    if (destination == null ||
        (owner != null && !identical(destination.sink.saveOwner, owner))) {
      return null;
    }
    return _fetchSavePath.remove(contentId)?.path;
  }

  // The leading NUL distinguishes a versioned record from any legacy path.
  static const _savedPathPrefix = '\u0000xveil:1:';

  Future<({String path, String? identity})?> _savedContentRecord(
    String contentId,
  ) async {
    final raw = await _storage.getSetting('saved:$contentId');
    if (raw == null || raw.isEmpty) return null;
    if (!raw.startsWith('\u0000')) return (path: raw, identity: null);
    if (!raw.startsWith(_savedPathPrefix)) return null;
    final separator = raw.indexOf('\n', _savedPathPrefix.length);
    if (separator <= _savedPathPrefix.length || separator == raw.length - 1) {
      return null;
    }
    return (
      path: raw.substring(separator + 1),
      identity: raw.substring(_savedPathPrefix.length, separator),
    );
  }

  /// A fast availability check for the chat row. Opening an old path requires
  /// content verification through [verifiedContentSavedFile].
  Future<String?> contentSavedPath(String contentId) async {
    final saved = await _savedContentRecord(contentId);
    if (_disposed || saved == null) return null;
    final identity = saved.identity;
    if (identity == null) return saved.path;
    final actual = await inspectPlainDownloadDestination(saved.path).timeout(
      const Duration(seconds: 2),
      onTimeout: () => null,
    );
    return !_disposed && actual == identity ? saved.path : null;
  }

  Future<({String path, String identity})?> verifiedContentSavedFile(
    String contentId, {
    String? originalName,
  }) async {
    final saved = await _savedContentRecord(contentId);
    if (_disposed || saved == null) return null;
    final path = saved.path;
    final identity = await inspectPlainDownloadDestination(path);
    if (_disposed || identity == null) return null;
    if (saved.identity != null) {
      return identity == saved.identity
          ? (path: path, identity: identity)
          : null;
    }

    // Older versions remembered only the path. Establish what it points at
    // from the original manifest before letting an open or export use it.
    final manifest = await _downloadResume.loadPersistedManifest(contentId);
    if (_disposed || (manifest == null && (originalName?.isEmpty ?? true))) {
      return null;
    }
    final stamp = await veilSourceStamp(path);
    if (stamp == null ||
        await inspectPlainDownloadDestination(path) != identity ||
        _disposed) {
      return null;
    }
    final source = await veilOpenSourceForSend(path);
    if (source == null) return null;
    try {
      if (await inspectPlainDownloadDestination(path) != identity ||
          _disposed) {
        return null;
      }
      if (manifest == null) {
        final reconstructed = await ContentManifest.fromReader(
          name: originalName!,
          size: source.size,
          pieceSize: ContentManifest.adaptivePieceSize(source.size),
          readRange: (offset, length) {
            if (_disposed) throw StateError('Messaging is closed');
            return source.read(offset, length);
          },
        );
        if (reconstructed.contentId != contentId) return null;
      } else {
        if (source.size != manifest.size) return null;
        for (var index = 0; index < manifest.pieceCount; index++) {
          if (_disposed) return null;
          final bytes = await source.read(
            index * manifest.pieceSize,
            manifest.pieceLength(index),
          );
          if (!manifest.verifyPiece(index, bytes)) return null;
        }
      }
    } on FileSystemException {
      return null;
    } on StateError {
      return null;
    } finally {
      try {
        await source.close();
      } on FileSystemException {
        // A read-only handle does not need to be flushed.
      }
    }
    if (_disposed || await veilSourceStamp(path) != stamp) return null;
    final latest = await _savedContentRecord(contentId);
    if (_disposed ||
        latest != saved ||
        await inspectPlainDownloadDestination(path) != identity ||
        _disposed) {
      return null;
    }
    return (path: path, identity: identity);
  }

  Future<void> _recordSavedContentPath(
    String contentId,
    String path,
    _FetchSink sink,
  ) async {
    final identity = sink.destinationIdentity;
    await _requirePlainDownloadDestination(path, identity);
    if (!_ownsFetchSavePath(contentId, sink)) {
      throw const _DownloadPreparationRetired();
    }
    await _storage.putSetting(
      'saved:$contentId',
      identity == null ? path : '$_savedPathPrefix$identity\n$path',
    );
  }

  Future<void> _requirePlainDownloadDestination(
    String path,
    String? identity,
  ) async {
    if (identity != null &&
        await inspectPlainDownloadDestination(path, reportFailure: true) !=
            identity) {
      throw FileSystemException('Download destination changed', path);
    }
  }

  /// A source failure can leave the destination open for a network pull to
  /// reuse the verified bytes already written to it.
  Future<_StoredDownloadExport> _exportStoredContentToSink(
    String contentId,
    _FetchSink sink,
    String savedPath, {
    bool allowSourceFallback = true,
  }) async {
    final short = contentId.substring(0, 12);
    void checkOwner() {
      if (!_ownsFetchSavePath(contentId, sink)) {
        throw const _DownloadPreparationRetired();
      }
    }

    Future<T> readSource<T>(Future<T> Function() read) async {
      checkOwner();
      final T value;
      try {
        value = await read();
      } catch (error) {
        throw _StoredDownloadSourceUnavailable(error);
      }
      checkOwner();
      return value;
    }

    var keepDestination = false;
    try {
      if (!await readSource(() => _storage.hasFile(contentId))) {
        throw const _StoredDownloadSourceUnavailable('Stored file is missing');
      }
      final manifest =
          await readSource(
            () => _storage.loadStoredContentManifest(
              contentId,
              checkOwner: checkOwner,
            ),
          ) ??
          _offered[contentId]?.values.firstOrNull;
      final name = manifest?.name ?? contentId;
      // Older local blobs can have a recorded size without a stream manifest.
      final total = await readSource(() => _storage.fileSize(contentId));
      if (total == null ||
          total < 0 ||
          (manifest != null && total != manifest.size)) {
        throw const _StoredDownloadSourceUnavailable('Stored size mismatch');
      }

      final read = sink.read;
      if (read != null) {
        await _verifyPlainFileEndAt(sink, total, requireVerifiedEnd: true);
        checkOwner();
      }
      devLog(
        () =>
            'xVeil[content]: exporting stored $short '
            '(${total}B) -> $savedPath',
      );
      final chunkSize = manifest?.pieceSize ?? 1024 * 1024;
      var offset = 0;
      while (offset < total) {
        final end = (offset + chunkSize).clamp(offset, total);
        final length = end - offset;
        final bytes = await readSource(
          () => _storage.readFileRange(contentId, offset, length),
        );
        if (bytes == null ||
            bytes.length != length ||
            (manifest != null &&
                !manifest.verifyPiece(offset ~/ chunkSize, bytes))) {
          throw const _StoredDownloadSourceUnavailable('Stored piece invalid');
        }
        var matching = 0;
        if (read != null) {
          final existing = await read(offset, length);
          checkOwner();
          if (existing == null || existing.length > length) {
            throw FileSystemException(
              'Cannot verify download destination',
              savedPath,
            );
          }
          while (matching < existing.length &&
              existing[matching] == bytes[matching]) {
            matching++;
          }
        }
        if (matching < length) {
          await sink.write(
            offset + matching,
            Uint8List.sublistView(bytes, matching),
          );
          checkOwner();
        }
        offset = end;
        if (offset < total && !_contentProgress.isClosed) {
          _contentProgress.add((
            contentId: contentId,
            done: offset,
            total: total,
          ));
        }
      }

      if (read != null) {
        await _verifyPlainFileEndAt(sink, total, requireVerifiedEnd: true);
        checkOwner();
      }

      if (sink.flush case final flush?) {
        await _contentStreams.waitForDestination(flush());
        checkOwner();
      }
      await sink.close();
      checkOwner();
      await _recordSavedContentPath(contentId, savedPath, sink);
      checkOwner();
      await _requirePlainDownloadDestination(
        savedPath,
        sink.destinationIdentity,
      );
      checkOwner();
      _publishContentReceived(
        contentId,
        name,
        progressTotal: total,
        savedToPath: savedPath,
      );
      if (manifest == null) _clearGroupPullSources(contentId);
      devLog(
        () =>
            'xVeil[content]: COMPLETE $short (${total}B) exported to $savedPath',
      );
      return _StoredDownloadExport.saved;
    } on _DownloadPreparationRetired {
      return _StoredDownloadExport.failed;
    } on _StoredDownloadSourceUnavailable catch (error) {
      devLog(
        () => 'xVeil[content]: stored export source $short: ${error.reason}',
      );
      if (_ownsFetchSavePath(contentId, sink)) {
        _downloadResume.noteRejectedStoredCopy(contentId);
        if (allowSourceFallback) {
          keepDestination = true;
          return _StoredDownloadExport.sourceUnavailable;
        }
        _reportContentDownloadFailure(contentId);
      }
      return _StoredDownloadExport.failed;
    } catch (e) {
      devLog(() => 'xVeil[content]: export stored $short failed: $e');
      if (_ownsFetchSavePath(contentId, sink)) {
        if (e is FileSystemException) {
          _downloadResume.reportDestinationWriteDenied(contentId, e);
        }
        _reportContentDownloadFailure(contentId, sourceFailure: false);
      }
      return _StoredDownloadExport.failed;
    } finally {
      if (!keepDestination) {
        _forgetFetchSavePath(contentId, owner: sink.saveOwner);
        try {
          await sink.close();
        } catch (_) {}
      }
    }
  }

  Future<bool> _consumeParkedPlainFileSave(String contentId) async {
    if (!_contentAvailability.hasPending(contentId)) return false;
    final sink = _contentAvailability.takePending(contentId);
    if (sink == null) return false;
    final savedPath = _fetchSavePath[contentId]?.path;
    if (savedPath == null) {
      try {
        await sink.close();
      } catch (_) {}
      return true;
    }
    await _exportStoredContentToSink(
      contentId,
      sink,
      savedPath,
      allowSourceFallback: false,
    );
    return true;
  }

  /// Ask all known candidate holders to re-advertise [contentId] (we have an
  /// offer message but not the live manifest) and park the download until one
  /// manifest arrives. A timeout closes the file handle for this attempt
  /// while the saved request remains available for a later retry.
  ContentDownloadResult _requestReofferFromAny(
    Iterable<NodeId> peers,
    String contentId,
    _FetchSink? sink,
  ) => _contentAvailability.requestReofferFromAny(peers, contentId, sink);

  /// Ask [peer] to re-advertise [contentId] without parking or starting a
  /// download. Used by headless/test waiters that know the content id from the
  /// sender's /send_file result and only need the one-shot manifest to
  /// materialise as an OFFER in storage before they trigger an explicit save.
  Future<bool> requestContentReoffer(NodeId peer, String contentId) =>
      _contentAvailability.requestContentReoffer(peer, contentId);

  /// Debug/soak helper: materialise a lost one-shot content offer by fetching
  /// only the manifest over a reliable stream. The normal app path still relies
  /// on the advertised manifest/ref and reoffer semantics; headless tests know
  /// the content id from `/send_file`, so they can safely ask the sender for the
  /// manifest directly and surface the same offer the datagram would have stored.
  Future<bool> resolveContentOfferViaStream(NodeId peer, String contentId) =>
      _contentAvailability.resolveContentOfferViaStream(peer, contentId);

  /// A peer asked us to re-advertise [contentId] (their manifest handle is gone).
  /// Re-send the manifest if we are still serving it (refreshing its TTL), or —
  /// DURABLE offer — re-open the persisted source file and re-serve from the
  /// persisted manifest (so an offer survives our restart / the serve TTL). Fails
  /// quietly (→ receiver times out → re-send) if there is no durable record, no
  /// opener, or the file is gone.
  Future<void> _onContentReoffer(NodeId peer, String contentId, Object epoch) =>
      _contentAvailability.onContentReoffer(peer, contentId, epoch);

  /// True when every known holder of [contentId] said GONE — persisted, so the
  /// chat bubble can render "ask the sender to re-send" across restarts.
  /// [afterStoredCopyFailure] selects terminal marks that also record a failed
  /// attempt to read or verify a copy in local storage.
  Future<bool> isContentUnavailable(
    String contentId, {
    bool afterStoredCopyFailure = false,
  }) => _contentAvailability.isContentUnavailable(
    contentId,
    afterStoredCopyFailure: afterStoredCopyFailure,
  );

  List<NodeId> _filterGoneSources(String contentId, Iterable<NodeId> peers) =>
      _contentAvailability.filterGoneSources(contentId, peers);

  Future<void> _onContentGone(NodeId peer, String contentId) =>
      _contentAvailability.onContentGone(peer, contentId);

  /// An explicit retry clears the terminal mark and lets all holders answer
  /// again. A new advertisement only clears its own holder's mark.
  Future<void> _clearContentGone(String contentId) =>
      _contentAvailability.clearContentGone(contentId);

  /// Content ids with a [_serveChunks] loop currently running — only ONE serve
  /// per content at a time. A serve-from-source [RandomAccessFile] is a single
  /// cursor, so two concurrent serves thrash it ("An async operation is currently
  /// pending", and almost every read fails → the transfer crawls). A request that
  /// lands mid-serve is skipped; the receiver's re-request loop re-asks for
  /// whatever is still missing once the current serve finishes.
  final Set<String> _servingNow = {};
  final _pieceServeOwner = <String, NodeId>{};
  final _pieceServeWaiters = <String, Map<NodeId, PieceRequestFrame>>{};
  final _pieceServeInterest = <String, DateTime>{};
  final _storedSourceReads = AsyncReadScope();

  // ── Stream-based bulk transfer (S2/S3) ──────────────────────────────────────
  // Large files ride veil's RELIABLE, window-flow-controlled stream instead of
  // fire-and-forget datagrams + manual re-request: the transport's congestion
  // control fills the circuit without overflowing the tx_queue (the datagram path
  // blasted ~6:1 → ~80% drops). Wire: the receiver opens a stream and writes the
  // 32-byte contentId; the sender replies [u32 manifest-len][manifest JSON][file
  // bytes…] then closes (EOF). The receiver checks the manifest binds the
  // REQUESTED cid (cid binds manifest binds pieces → a malicious sender can't
  // substitute), then verifies each piece as it reassembles from the byte stream.
  // Request frame: [cid 32][offset u64][length u64][padding]. A zero length is
  // the legacy "stream to EOF" form; a non-zero length lets swarm/range pulls
  // ask a holder for exactly one piece without wasting tail bytes.

  static const int _streamReadChunk =
      256 * 1024; // source read / wire write unit
  static const int _streamRequestBytes =
      48; // fixed request frame: cid + offset + length
  // The responder may need to wake/reopen its outbound return circuit before a
  // SYN-ACK/request can complete. Real phone↔desktop logs showed the native
  // layer reopening a quiet path at ~21s; a 20s app read timeout reset the stream
  // just before recovery. Keep this above the native quiet-path reopen window.
  static const Duration _defaultStreamRequestTimeout = Duration(seconds: 60);
  static const Duration _streamManifestTimeout = Duration(seconds: 25);
  // Short "did this source even START answering" bound on the manifest read: a
  // holder that hasn't sent the 4-byte length prefix within this window is
  // treated as dead so [_fetchManifestFromStream] moves to the NEXT source
  // immediately, instead of blocking the whole 25s manifest cap on one silent
  // peer. This is the manifest-phase analogue of the range/data stall-abandon
  // detector — without it a resume whose first-tried holder is offline stalled
  // up to 25s per attempt (masked by hedging, but real added latency). The
  // full 25s cap still governs a manifest that HAS started streaming. Tunable.
  Duration streamManifestFirstByteTimeout = const Duration(seconds: 8);
  static const Duration _streamSourceReadTimeout = Duration(seconds: 30);
  static const Duration _defaultStreamOpenWriteGrace = Duration(
    milliseconds: 75,
  );
  // Receiver-side payload idle. Keep this below the sender's write-idle timeout:
  // live traces showed the native route layer detecting no-progress within a
  // few seconds, but the single-stream app pull still waited 60s before retrying
  // while the sender gave up after 30s. Retrying first preserves the sender's
  // serving slot/window for resumable pulls instead of waking up to "not
  // serving" after the old write timed out.
  static const Duration _defaultStreamPayloadIdleTimeout = Duration(
    seconds: 20,
  );
  // Range streams are independently retryable and verified per piece, but their
  // idle timer is per worker while all workers share one onion/circuit budget.
  // At 12 workers a healthy range can legitimately go quiet for several seconds
  // while other ranges drain; treating that as dead caused resume storms (dozens
  // of partial 512 KiB ranges timed out at 3s and reopened together). Ten
  // seconds cuts real zero-progress plateaus quickly enough to avoid long
  // 64 MiB tail stalls. The current default fanout is p8, not p12, and the
  // range target is large enough to keep resume storms low: live phone↔desktop
  // soaks with 1 MiB ranges completed intact above the 1.5 MiB/s target while
  // 20s left stalled ranges parked too long.
  static final Duration _streamRangePayloadIdleTimeout =
      _streamRangePayloadIdleMsDartDefine > 0
      ? Duration(milliseconds: _streamRangePayloadIdleMsDartDefine)
      : const Duration(seconds: 10);
  // Per-stream stall detector for range pulls. The absolute idle timeout above
  // must stay long enough for a globally quiet circuit (route churn can pause
  // EVERY stream for seconds), but when OTHER range workers keep receiving
  // bytes while this stream stays silent, the silence is evidence of a
  // stalled/black-holed route, not global congestion. Live traces showed the
  // native layer remapping such a stream after ~2 consecutive RTOs (~3s with
  // the 1s RTO floor) while the app reader still parked the worker for the
  // full 10s idle window. Abandoning at 2.5s aborts the read, frees the
  // sender's serve slot with a RST and resumes from the received byte count on
  // a fresh stream, which the native pool routes around the cooled relay.
  static const Duration _streamRangeStallProbe = Duration(milliseconds: 500);
  // Tail hedging: when the pending queue is empty, an idle worker duplicates
  // the quietest in-flight range on a fresh stream instead of exiting. At the
  // tail there may be no "other workers progressing" signal left for the stall
  // detector, so a single stalled range would otherwise pin the transfer until
  // its full idle timeout. Prefer another holder when one is available. The
  // first pull to verify and write the range retires its companion stream.
  static const int _maxStreamRangeHedges = 2;
  // Experimental: range workers share the same small native route/control pool,
  // so a future per-route scheduler may want to pace stream opens/retry-opens.
  // A fixed 25ms default regressed p12 on-device, so keep this opt-in for live
  // matrix probes instead of production behavior.
  static final Duration _streamRangeOpenPace =
      _streamRangeOpenPaceMsDartDefine > 0
      ? Duration(milliseconds: _streamRangeOpenPaceMsDartDefine)
      : Duration.zero;
  // Range workers are already inside a verified, resumable transfer. If a
  // payload stream died, waiting the full request timeout for every retry-open
  // turns one bad tail range into a minute-scale completion stall. Keep the
  // long timeout for initial/sequential opens, but fail range retry-opens fast
  // so another route/attempt can take over.
  static final Duration _streamRangeRetryOpenTimeout =
      _streamRangeRetryOpenMsDartDefine > 0
      ? Duration(milliseconds: _streamRangeRetryOpenMsDartDefine)
      : const Duration(seconds: 10);
  // Sender-side write idle. Keep this close to the receiver's range-idle window:
  // when a circuit route black-holes, old serve streams can otherwise sit in a
  // flow-controlled write for minutes and consume all per-content serve slots,
  // while receiver retry streams see EOF-before-manifest / "not serving".
  static const Duration _streamPayloadWriteTimeout = Duration(seconds: 30);
  // The native pinned-circuit backend keeps a small outbound route pool per
  // peer, so range workers can fan out over multiple receiver rendezvous relays
  // while each reliable stream remains pinned to its chosen route. On the
  // phone↔desktop 3-seed stand after the route-RTO/retry-open fixes, p8/p10
  // completed 64 MiB intact around 1.25 MiB/s, while p12+ repeatedly tripped
  // rendezvous reset/no-progress storms and regressed below 1 MiB/s. After the
  // native TX batching work a single stream reaches ~3.5 MiB/s, so fewer,
  // longer streams beat wide fanout: on-device 64 MiB measured p8/1MiB at
  // ~2.1 MiB/s vs p4/8MiB at ~3.4 MiB/s (longer DATA runs amortize per-cell
  // route/pacing/lock work and per-range manifest rounds).
  //
  // 2026-07-02: re-measured after the 4 KiB cell flag-day + BBR. p8 looked
  // faster on a 64 MiB file (13s vs 15.7s) but that was start-up noise; a
  // head-to-head on 256 MiB (both with zero range resumes) showed p4 holds
  // ~6.24 MiB/s active while p8 drops to ~4.2 — 8 streams contend on the same
  // 3 rendezvous routes in steady state. p4 stays the default; higher fanout
  // remains opt-in via XVEIL_STREAM_RANGE_PARALLELISM.
  static const int _defaultStreamRangeParallelism = 4;
  static const int _maxStreamRangeParallelism = 32;
  static const int _defaultStreamRangeTargetBytes = 8 * 1024 * 1024;
  // After the native TX batching work a single stream sustains ~6 MiB/s, so
  // per-range fixed costs (open + request + manifest round) dominate small
  // ranges: 64 MiB at 1 MiB ranges paid 64 of them (~2.1 MiB/s total) while
  // 2 MiB ranges reached ~3 MiB/s. Resume stays byte-granular within a range
  // and verification stays per 256 KiB piece, so coarser ranges do not
  // meaningfully coarsen recovery; the cap only bounds worst-case hedge
  // duplication.
  static const int _maxStreamRangeTargetBytes = 16 * 1024 * 1024;
  static const int _defaultStreamPullMaxAttempts = 24;
  final Duration _streamPayloadIdleTimeout;
  final Duration _streamRangeStallAbandon;
  final Duration _streamRangeHedgeAfter;
  final int _streamPullMaxAttempts;
  final int _streamRangeParallelism;
  final int _streamRangeTargetBytes;
  final bool _streamRangeEnabled;
  // True when range fanout was requested explicitly (constructor or
  // XVEIL_STREAM_RANGE_PARALLELISM) — then even a single-source pull uses the
  // range swarm; the sequential-stream shortcut applies only to the default.
  final bool _explicitRangeFanout;
  final Duration _streamOpenWriteGrace;
  final Duration _streamRequestTimeout;
  static int _clampStreamRangeParallelism(int value) {
    if (value < 1) return 1;
    if (value > _maxStreamRangeParallelism) return _maxStreamRangeParallelism;
    return value;
  }

  static int _clampStreamRangeTargetBytes(int value) {
    if (value < 1) return 1;
    if (value > _maxStreamRangeTargetBytes) {
      return _maxStreamRangeTargetBytes;
    }
    return value;
  }

  final _legacyContentStreams = <NodeId, DateTime>{};

  Uint8List _streamRequest(
    String cid, {
    required NodeId peer,
    int offset = 0,
    int length = 0,
    bool legacy = false,
  }) {
    final seen = _legacyContentStreams[peer];
    final age = seen == null ? null : _retryNow().difference(seen);
    final oldPeer =
        age != null && age >= Duration.zero && age < const Duration(minutes: 5);
    return Uint8List(_streamRequestBytes)
      ..setAll(0, _hexDecode(cid))
      ..setAll(
        32,
        _u64be(
          offset | (legacy || oldPeer ? 0 : ContentStreamCredit.offsetFlag),
        ),
      )
      ..setAll(40, _u64be(length));
  }

  ({int length, ReliableStream stream}) _contentStreamHeader(
    NodeId peer,
    ReliableStream stream,
    Uint8List request,
    Uint8List prefix,
  ) {
    final offered = ContentStreamCredit.requested(
      _readU64be(Uint8List.sublistView(request, 32, 40)),
    );
    final rawLength = _readU32be(prefix);
    final accepted = rawLength & ContentStreamCredit.manifestFlag != 0;
    if (offered && !accepted) {
      _legacyContentStreams.remove(peer);
      _legacyContentStreams[peer] = _retryNow();
      if (_legacyContentStreams.length > 256) {
        _legacyContentStreams.remove(_legacyContentStreams.keys.first);
      }
      throw const _LegacyContentStream();
    }
    if (accepted && !offered) {
      throw StateError('unrequested content stream credit');
    }
    return (
      length: rawLength & ~ContentStreamCredit.manifestFlag,
      stream: accepted
          ? ContentStreamCreditReceiver(
              stream,
              ackTimeout: _streamPayloadWriteTimeout,
            )
          : stream,
    );
  }

  static Future<Uint8List> _awaitPayloadChunk(
    Future<Uint8List> read, {
    required Duration idle,
    required Duration stallAfter,
    required Stopwatch silence,
    required int tickAtLastChunk,
    required int Function() otherRangeTick,
    required String Function(String reason) timeoutLabel,
  }) async {
    final pending = read.then<Uint8List?>((bytes) => bytes);
    while (true) {
      final remaining = idle - silence.elapsed;
      if (remaining <= Duration.zero) {
        pending.ignore();
        throw TimeoutException(timeoutLabel('idle'), idle);
      }
      final slice = remaining < _streamRangeStallProbe
          ? remaining
          : _streamRangeStallProbe;
      // Only a watchdog poll returns null. A failed read must reach the
      // retry logic immediately, including a timeout while writing credit.
      final bytes = await pending.timeout(slice, onTimeout: () => null);
      if (bytes != null) return bytes;
      if (otherRangeTick() != tickAtLastChunk &&
          silence.elapsed >= stallAfter) {
        throw _RangeStallTimeout(timeoutLabel('stalled'), silence.elapsed);
      }
    }
  }

  static Duration _streamPullRetryDelay(int attempt) {
    final ms = 250 * attempt;
    return Duration(milliseconds: ms > 3000 ? 3000 : ms);
  }

  /// Finalise a completed RECEIVE: an unencrypted-to-file download closes the
  /// sink, remembers the path (tap → open), and reports it; an in-app store
  /// surfaces offer→downloaded. Acks the sender either way (flips sent→delivered).
  static Future<Uint8List?> _readExactly(ReliableStream s, int n) async {
    final out = BytesBuilder(copy: false);
    var got = 0;
    while (got < n) {
      final chunk = await s.read(maxBytes: n - got);
      if (chunk.isEmpty) return null; // EOF
      out.add(chunk);
      got += chunk.length;
    }
    return out.takeBytes();
  }

  static Uint8List _u32be(int v) =>
      Uint8List(4)..buffer.asByteData().setUint32(0, v);
  static int _readU32be(Uint8List b) =>
      b.buffer.asByteData(b.offsetInBytes, 4).getUint32(0);
  static Uint8List _u64be(int v) =>
      Uint8List(8)..buffer.asByteData().setUint64(0, v);
  static int _readU64be(Uint8List b) =>
      b.buffer.asByteData(b.offsetInBytes, 8).getUint64(0);

  static String _hexEncode(Uint8List b) {
    const d = '0123456789abcdef';
    final sb = StringBuffer();
    for (final x in b) {
      sb
        ..write(d[(x >> 4) & 0xf])
        ..write(d[x & 0xf]);
    }
    return sb.toString();
  }

  static Uint8List _hexDecode(String s) {
    final out = Uint8List(s.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(s.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  void _ensureContentTimer() => _contentFetching.ensureTimer();

  Future<void> dropLiveServingStateForTest() => _clearServingState();

  Future<void> _clearServingState() => _contentServing.clear();

  /// Stop admitting inbound frames and WAIT for the serialized lanes to run
  /// dry (audit XV-05).
  ///
  /// Cancelling the subscriptions above ends new deliveries; it says nothing
  /// about the frames already chained on a `Future.then()` queue. Those keep
  /// running, and right after this dispose returns
  /// [MultiIdentitySession.disposeAll] closes the container they write into —
  /// so an un-awaited chain is a write into a closing store. Every handler
  /// leaves immediately on `_disposed`, so what is actually waited for is the
  /// frames already past that check, at most one per lane.
  ///
  /// BOUNDED: a handler parked on a transport call must not hold the teardown
  /// — and with it the container's exclusive lock — open indefinitely. Past
  /// the deadline the close proceeds; the handler's next store call fails
  /// where before it corrupted quietly.
  Future<void> _quiesceInboundLanes() async {
    inboundAdmission.close();
    _realtimeControl.admission.close();
    try {
      await Future.wait([
        _inboundChain,
        _groupChunkInboundChain,
        _realtimeControl.inboundChain,
        ?_coalescedRatchetFlush,
      ]).timeout(const Duration(seconds: 3));
    } catch (e) {
      devLog(() => 'xVeil[recv]: inbound lanes did not quiesce cleanly: $e');
    } finally {
      _inboundReads.close();
    }
  }

  Future<void>? _disposal;
  bool _shutdownTasksOnly = false;

  /// Riverpod cannot await onDispose. A session owner can join that same
  /// shutdown before closing the native node and encrypted container. If all
  /// other teardown completed but a provider timed out, retry only retained
  /// provider owners; never tear down ratchets/transports a second time.
  Future<void> dispose() {
    final active = _disposal;
    if (active != null) return active;
    late final Future<void> attempt;
    attempt = (_shutdownTasksOnly ? _joinShutdownTasks() : _dispose())
        .then<void>(
          (_) => _shutdownTasksOnly = false,
          onError: (Object error, StackTrace stack) {
            if (_shutdownTasksOnly && identical(_disposal, attempt)) {
              _disposal = null;
            }
            Error.throwWithStackTrace(error, stack);
          },
        );
    _disposal = attempt;
    return attempt;
  }

  Future<void> _joinShutdownTasks() async {
    await Future.wait([for (final close in _shutdownTasks.toList()) close()]);
  }

  final _fileActivity = DiagnosticFileActivity();

  Future<void> _dispose() async {
    _fileActivity.dispose();
    _requestRoute = null;
    _disposed = true; // stops transfer retry/serve work
    _devicePairingOverlay?.close();
    _lastSeen.clear();
    final erasureWritesClosed = _deviceMirror.closeErasureWrites();
    final readStateClosed = _conversationAdmin.closeReadState();
    final largeFramesClosed = _largeFrames.close();
    final postReceiptsClosed = _postReceipts.close();
    final roomReceiptsClosed = _roomReceipts.close();
    final endpointReceiptsClosed = _endpointReceipts.close();
    final groupReceiptsClosed = _groupReceiptQueue.close();
    final contentReceiptsClosed = _contentReceiptQueue.close();
    final groupSourceClosed = _groupSourceQueue.close();
    final documentSourceClosed = _documentSourceQueue.close();
    final documentAdmissionsClosed = _replication._documentAdmissions
        .close()
        .then<void>(
          (_) {},
          onError: (Object error, StackTrace _) => devLog(
            () =>
                'xVeil[document]: durable admission failed before shutdown (${error.runtimeType})',
          ),
        );
    final contactResponsesClosed = _contactResponseQueue.close();
    final contactAcceptancesClosed = _contacts.close();
    final snapshotValidationClosed = _replication._expiry.close();
    _contentAvailability.cancelReoffers();
    final historyClosed = _ownHistory.close();
    _outbox.dispose();
    final editExpiryClosed = _outbox._editExpiry.close();
    // Starts synchronously: the transport-scoped broker lease is detached
    // before Riverpod can construct a replacement service, while native
    // serve/pull streams are aborted and joined in the returned future.
    final contentStreamsDisposed = _contentStreams.dispose();
    final overlayClosed = _outboxOverlaySub?.cancel();
    _outboxOverlaySub = null;
    final overlayAdmissionsClosed = _outboxOverlayAdmissionSub?.cancel();
    _outboxOverlayAdmissionSub = null;
    _retryTimer?.cancel();
    _retryTimer = null;
    _settingsGcTimer?.cancel();
    _settingsGcTimer = null;
    _disappearingSweepTimer?.cancel();
    _disappearingSweepTimer = null;
    await overlayClosed;
    await overlayAdmissionsClosed;
    await _expiryLifecycle.close();
    await _disappearingSweep;
    await snapshotValidationClosed;
    await editExpiryClosed;
    await _downloadResume.dispose();
    await _sub?.cancel();
    _sub = null;
    await _realtimeSub?.cancel();
    _realtimeSub = null;
    await _quiesceInboundLanes();
    // Finish admitted appends and their required journal publication before
    // shutdown tasks detach the journal provider or the host closes storage.
    await _deviceMirror.closeStoredWrites();
    final clearRequests = _conversationAdmin.pendingClearRequestWrites;
    if (clearRequests != null) await clearRequests;
    final folderWrites = _conversationAdmin.pendingFolderWrites;
    if (folderWrites != null) await folderWrites;
    _storedSourceReads.close();
    await _messageDelivery.quiesce();
    await largeFramesClosed;
    await postReceiptsClosed;
    await roomReceiptsClosed;
    await endpointReceiptsClosed;
    await groupReceiptsClosed;
    await contentReceiptsClosed;
    await groupSourceClosed;
    await documentAdmissionsClosed;
    await documentSourceClosed;
    await contactResponsesClosed;
    await contactAcceptancesClosed;
    await historyClosed;
    await readStateClosed;
    await erasureWritesClosed;
    await _mutations.quiesce();
    await _outbox.quiesceRetirements();
    Object? shutdownError;
    StackTrace? shutdownTrace;
    try {
      await _joinShutdownTasks();
    } catch (error, trace) {
      // Finish ratchet/resource cleanup even when an owned task failed.
      shutdownError = error;
      shutdownTrace = trace;
    }
    await _localChatController?.closeReactions();
    // A serve may still be finishing its last chunk and ratchet flush. Join
    // those jobs before the final snapshot, while the container is open.
    await contentStreamsDisposed;
    // The lanes are quiet and the container is still open: the last chance to
    // write anything the ratchet changed. A coalesced write may still be
    // scheduled; saveAll cancels that timer and writes the current state. The
    // dirty marks stay in place so a crash during teardown cannot hide work.
    await _saveAllRatchet();
    await _clearServingState();
    _groupContent.clear();
    await _contentFetching.clear();
    await _contentAvailability.clearSession();
    // UI consumers may pause their subscriptions during identity teardown.
    // Stop producing events without waiting for those consumers to resume.
    unawaited(_contactStatusChanges.close());
    unawaited(_browserCalls.close());
    unawaited(_changes.close());
    unawaited(_incoming.close());
    await _attestation.dispose();
    unawaited(_contentReceived.close());
    unawaited(_contentProgress.close());
    unawaited(_contentFailed.close());
    unawaited(_contentCancelled.close());
    if (shutdownError != null) {
      _shutdownTasksOnly = true;
      Error.throwWithStackTrace(shutdownError, shutdownTrace!);
    }
  }
}

/// A durable record of an explicitly-requested download that has not
/// completed yet — the unit of the torrent-like auto-resume registry
/// (a chunked registry inside the encrypted container).
class _PendingDownload {
  const _PendingDownload({
    required this.contentId,
    required this.mode,
    required this.peers,
    required this.requestedAt,
    this.lastRetryRequestedAt,
    this.retryElapsedStamp,
    this.savedPath,
    this.destinationIdentity,
  });

  static const modeStore = 'store'; // encrypted tier / in-volume
  static const modeFile = 'file'; // plaintext to a user-picked path

  final String contentId;
  final String mode;
  final String? savedPath;
  final String? destinationIdentity;
  final Set<NodeId> peers;
  final DateTime requestedAt;
  final DateTime? lastRetryRequestedAt;
  final BootElapsedStamp? retryElapsedStamp;
  DateTime get retryRequestedAt => lastRetryRequestedAt ?? requestedAt;

  _PendingDownload withRetryRequestedAt(
    DateTime value,
    BootSessionClock? boot,
  ) => _PendingDownload(
    contentId: contentId,
    mode: mode,
    savedPath: savedPath,
    destinationIdentity: destinationIdentity,
    peers: peers,
    requestedAt: requestedAt,
    lastRetryRequestedAt: value,
    retryElapsedStamp: BootElapsedStamp.observe(
      boot,
      value.millisecondsSinceEpoch,
    ),
  );

  String? get externalPath => mode == modeFile ? savedPath : null;

  Map<String, Object?> toJson() => {
    'cid': contentId,
    'mode': mode,
    if (savedPath != null) 'path': savedPath,
    if (destinationIdentity != null) 'destinationIdentity': destinationIdentity,
    'peers': [for (final peer in peers) peer.hex],
    'at': requestedAt.toIso8601String(),
    if (lastRetryRequestedAt != null)
      'retryAt': lastRetryRequestedAt!.toIso8601String(),
    if (retryElapsedStamp != null) 'retryElapsed': retryElapsedStamp!.toJson(),
  };

  static _PendingDownload? fromJson(Map<String, dynamic> json) {
    final cid = json['cid'];
    final mode = json['mode'];
    if (cid is! String || cid.isEmpty || mode is! String) return null;
    final peers = <NodeId>{};
    final encodedPeers = json['peers'];
    if (encodedPeers is List) {
      for (final hex in encodedPeers.whereType<String>()) {
        try {
          peers.add(NodeId.fromHex(hex));
        } on ArgumentError {
          // A bad holder hint does not invalidate this download request.
        } on FormatException {
          // Keep the remaining holders and allow later source discovery.
        }
      }
    }
    return _PendingDownload(
      contentId: cid,
      mode: mode == modeFile ? modeFile : modeStore,
      savedPath: json['path'] as String?,
      destinationIdentity: json['destinationIdentity'] as String?,
      peers: Set.unmodifiable(peers),
      requestedAt:
          DateTime.tryParse(json['at'] as String? ?? '') ?? DateTime.now(),
      lastRetryRequestedAt: json['retryAt'] is String
          ? DateTime.tryParse(json['retryAt'] as String)
          : null,
      retryElapsedStamp: BootElapsedStamp.parse(json['retryElapsed']),
    );
  }
}

/// One in-flight swarm-range pull, tracked for tail hedging: [lastChunk]
/// restarts on every payload chunk the owning worker receives, so an idle
/// worker can duplicate the quietest range on a fresh stream.
class _ActiveRangeTask {
  _ActiveRangeTask(this.pieces, this.peer, this.retired)
    : lastChunk = Stopwatch()..start();

  final List<int> pieces;
  final NodeId peer;
  final Completer<void> retired;
  final Stopwatch lastChunk;
  int payloadTicks = 0;
  int receivedBytes = 0;
  int savedBytes = 0;
  Future<void>? hedge;
  final finished = Completer<void>();
  final _streams = <ReliableStream>{};

  bool get isFinished => finished.isCompleted || retired.isCompleted;

  bool track(ReliableStream stream) {
    if (isFinished) {
      unawaited(_MessagingContentStreamLifecycle._abort(stream));
      return false;
    }
    _streams.add(stream);
    return true;
  }

  void finish() {
    if (finished.isCompleted) return;
    finished.complete();
    for (final stream in _streams) {
      unawaited(_MessagingContentStreamLifecycle._abort(stream));
    }
    _streams.clear();
  }
}

/// A range payload read abandoned early because the swarm kept receiving
/// bytes while this stream stayed silent — evidence of a stalled route rather
/// than a sender that stopped serving. Distinguished from the plain idle
/// [TimeoutException] so the resume loop retries in place even at zero
/// received bytes instead of failing the range.
/// A send refused because the ratchet chain is ahead of what the container
/// holds — see [MessagingService._requireDurableRatchet].
///
/// Typed rather than a bare exception so a caller can tell "the container is
/// behind" from "the peer is unreachable": the first means the frame must wait
/// and the second means it must be re-driven at the transport.
class RatchetNotDurable implements Exception {
  const RatchetNotDurable(this.cause);

  /// The write error, when the retry produced one. Null when the retry
  /// completed without throwing but the state still had not reached disk.
  final Object? cause;

  @override
  String toString() =>
      'RatchetNotDurable: ratchet state is not on disk; refusing to burn '
      'another message key${cause == null ? '' : ' ($cause)'}';
}

class _RangeStallTimeout extends TimeoutException {
  _RangeStallTimeout(String super.message, Duration super.duration);
}
