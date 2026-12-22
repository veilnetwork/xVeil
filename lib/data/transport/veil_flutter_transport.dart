import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';

// `SenderProvenance` now exists on BOTH sides of this boundary: veil_flutter's
// (the SDK's decode of veil's wire byte) and this app's port type. They are the
// same four levels with the same bytes, but the app must speak its own
// vocabulary, so the SDK's name is hidden here and its value crosses as a
// `wireByte` — the one representation both sides agree on by construction.
import 'package:veil_flutter/veil_ffi.dart' hide SenderProvenance;

import '../../core/cleanup_legs.dart';
import '../../core/ids.dart';
import '../../core/log.dart';
import '../../core/diagnostic_journal.dart';
import '../../state/mailbox_orchestrator.dart';
import '../../state/mailbox_service.dart';
import 'native_stream.dart';
import 'relay_key_cache.dart';
import 'veil_addressing.dart';
import 'veil_mailbox.dart';
import 'veil_mailbox_network.dart';
import 'veil_transport.dart';

/// Which path a live send may take.
enum SendRoute {
  /// None. The destination is our own identity, and no live path can reach a
  /// sibling device — the mailbox deposit the caller makes IS the delivery.
  deviceSync,

  /// Onion rendezvous circuit; the sender's location stays hidden.
  onion,

  /// Ordinary addressed send.
  direct,
}

/// Direct sessions attribute app frames to their authenticated peer identity.
/// A presealed relay envelope names this node's physical device even when a
/// direct session also exists. Its source app must be derived from that name.
bool mediaSenderUsesIdentity({
  required bool relay,
  required bool sessionAdmitted,
}) => !relay && sessionAdmitted;

@visibleForTesting
Stream<int> observeOverlaySessionCount({
  required Stream<VeilEvent> Function() changes,
  required Future<int> Function() snapshot,
  Stream<void>? retirement,
}) => Stream.multi((output) {
  var observedCount = false;
  var watching = false;
  var retired = false;
  var terminalSeen = false;
  Timer? retry;
  var retrySeconds = 1;
  var snapshotEpoch = 0;
  int? lastCount;

  void retire() {
    retired = true;
    retry?.cancel();
  }

  void publish(int count) {
    if (lastCount == count) return;
    lastCount = count;
    output.add(count);
  }

  Future<void> readSnapshot(int epoch) async {
    bool current() => !retired && !observedCount && snapshotEpoch == epoch;
    if (!current()) return;
    try {
      final count = await snapshot();
      if (!current()) return;
      publish(count);
      if (watching) return;
    } catch (_) {
      if (!current()) return;
    }
    // Poll while registration is unavailable. With an attached observer,
    // retry only the initial read, since a steady node emits no count events.
    retry = Timer(
      Duration(seconds: retrySeconds),
      () => unawaited(readSnapshot(epoch)),
    );
    retrySeconds = (retrySeconds * 2).clamp(1, 30);
  }

  final subscription =
      observeNativeStream(
        changes,
        retirement: retirement,
        onRegistrationFailure: _recordEventRegistrationFailure,
        onSourceClosed: retire,
        onUnexpectedSourceClosed: () {
          if (!terminalSeen) {
            terminalSeen = true;
            output.addError(const LocalIpcClosed(LocalIpcLane.chat));
          }
        },
        onRegistered: () {
          // Take a fresh baseline after subscribing, including after a failed
          // registration. An outstanding fallback read belongs to the old view.
          watching = true;
          retry?.cancel();
          retrySeconds = 1;
          unawaited(readSnapshot(++snapshotEpoch));
        },
      ).listen(
        (event) {
          final status = event.sdkReceiveStatus;
          if (status != null && status.endReason != 0) {
            if (terminalSeen) return;
            terminalSeen = true;
            // The last peer count now describes an unreachable local runtime,
            // not proof that this transport can still receive messages.
            retire();
            output.addError(
              LocalIpcClosed(LocalIpcLane.chat, status.endReason),
            );
            return;
          }
          if (retired) return;
          if (event.kind == VeilEventKind.eventsLagged && event.payload.isEmpty) {
            observedCount = false;
            retry?.cancel();
            retrySeconds = 1;
            unawaited(readSnapshot(++snapshotEpoch));
            return;
          }
          final count = event.sessionCount;
          if (count == null) return;
          observedCount = true;
          retry?.cancel();
          publish(count);
        },
        onError: output.addError,
        onDone: () {
          retire();
          unawaited(output.close());
        },
      );
  output.onCancel = () {
    retire();
    return subscription.cancel();
  };
  // Joining the event subscription's shutdown must not join an IPC read.
  if (!watching) unawaited(readSnapshot(snapshotEpoch));
});

void _recordEventRegistrationFailure() => diagnosticJournal
    .recordTransportEventRegistrationFailure(TransportEventSource.runtime);

/// A chat or call-signaling client's asynchronous IPC refusals are best-effort,
/// uncorrelated evidence, not a delivery status for a particular message.
/// This observer is attached once per diagnostic transport and shares the
/// existing native event stream. It is retired before the client closes.
@visibleForTesting
StreamSubscription<VeilEvent> observeNativeSendRejections({
  required Stream<VeilEvent> Function() changes,
  required Stream<void> retirement,
  required DiagnosticJournal journal,
  bool realtime = false,
  DiagnosticIpcLane? lane,
  void Function(int? reason)? onEnded,
}) =>
    observeNativeStream(
      changes,
      retirement: retirement,
      onRegistrationFailure: () =>
          journal.recordTransportEventRegistrationFailure(
            TransportEventSource.runtime,
          ),
      onUnexpectedSourceClosed: () => onEnded?.call(null),
    ).listen(
      (event) {
        final diagnosticLane = lane ?? (realtime ? DiagnosticIpcLane.realtime : DiagnosticIpcLane.chat);
        final status = event.sdkReceiveStatus;
        if (status != null) {
          journal.recordNativeReceiveStatus(
            status.endReason,
            status.counters,
            realtime: realtime,
            lane: diagnosticLane,
          );
          if (status.endReason != 0) onEnded?.call(status.endReason);
        }
        final daemonStatus = event.ipcDeliveryStatus;
        if (daemonStatus != null) {
          journal.recordDaemonDeliveryStatus(diagnosticLane, daemonStatus);
        }
        // Key/send events belong only to the primary and signaling
        // diagnostic lanes; do not multiply node-wide broadcasts.
        if (diagnosticLane != DiagnosticIpcLane.chat &&
            diagnosticLane != DiagnosticIpcLane.realtime) {
          return;
        }
        final code = event.sendFailureCode;
        if (code != null) {
          journal.recordNativeSendRejection(code, realtime: realtime);
        }
        // Stage details are broadcast by the node to every IPC connection.
        // Observe once, on the primary client, not again on the realtime lane.
        if (!realtime) {
          final delivery = event.deliveryDiagnostic;
          if (delivery != null) journal.recordNativeDeliveryStages(delivery);
          final recovery = event.ratchetDiagnostic;
          if (recovery != null) journal.recordNativeRatchetRecovery(recovery);
          final detail = event.keyDiagnosticDetail;
          if (detail != null) {
            journal.recordNativeKeyDetail(
              detail.stage,
              detail.kind,
              detail.values,
            );
          }
        }
        final keyFailure = event.keyLookupFailure;
        if (keyFailure != null) {
          journal.recordNativeKeyLookupFailure(
            keyFailure.reason,
            keyFailure.counters,
            realtime: realtime,
          );
        }
      },
      onError: (Object _, StackTrace _) =>
          journal.recordTransportEventRegistrationFailure(
            TransportEventSource.runtime,
          ),
    );

/// Decide the path BEFORE anonymity does.
///
/// The ordering is the whole point, and getting it wrong is what a comment
/// cannot catch. Anonymity is on by default, and the anonymous branch used to
/// return first — so a send addressed at our own identity went out over a path
/// that cannot deliver it, and no check further down was ever reached.
///
/// Why no live path works: every device of an identity registers as a
/// rendezvous publisher under the SAME address, so resolving it picks one
/// device, and for the sender that device is itself. Measured on a two-device
/// stand as seven `INBOUND from=<our own id>` at the source and `recovered=0`
/// at the sibling, for a snapshot the source reported sent. The non-anonymous
/// path is no better: the node short-circuits a self-addressed send into a
/// local delivery.
///
/// The mailbox is the only path that knows an identity has several devices — it
/// seals one envelope per instance from the document this device holds. So a
/// device sync is deposit-only, deliberately against the usual "live leg first,
/// mailbox for whatever went unacknowledged". Until the direct path learns
/// instances, a live leg here is not a faster copy; it is a copy handed to the
/// wrong device.
SendRoute sendRouteFor(
  Uint8List? myIdentity,
  NodeId dst, {
  required bool anonymous,

  /// This node's OWN transport id. A send addressed here is a send to
  /// ourselves — never useful, and the shape a loop takes: the frame arrives,
  /// is ingested, and provokes the next one. Measured on a restored device as
  /// 286 entries in a device group against 34 on its sibling, from a caller
  /// that had guessed wrong about which member it was.
  ///
  /// Refused whatever the reason it was asked for, because a caller that gets
  /// this wrong cannot be the one to catch it.
  Uint8List? myNode,
}) {
  // Truly ourselves: this node's own transport id. Deposit-only, whoever asks.
  if (_addressesUs(myNode, dst)) return SendRoute.deviceSync;
  if (_addressesUs(myIdentity, dst)) {
    // The identity address, from a device PROVABLY not the master — our own
    // node id is known and differs. The anonymous path stays deposit-only:
    // every device publishes rendezvous under this address, so the resolve
    // picks one of them and for the sender that is itself (measured: seven
    // INBOUND from our own id for a snapshot reported sent). But a DIRECT
    // dial goes by node id to a session with a DIFFERENT node — the master is
    // a real listener at these 32 bytes — and refusing it kept every
    // sibling→master content stream waiting on a manifest that could never
    // come. With our own id unknown the answer stays deposit-only: we cannot
    // prove we are not the master, and a self-directed live send
    // short-circuits into a local delivery.
    final provablySibling = myNode != null && !_addressesUs(myNode, dst);
    if (!anonymous && provablySibling) return SendRoute.direct;
    return SendRoute.deviceSync;
  }
  return anonymous ? SendRoute.onion : SendRoute.direct;
}

bool _addressesUs(Uint8List? mine, NodeId dst) =>
    mine != null &&
    mine.length == dst.bytes.length &&
    _sameBytesFor(mine, dst.bytes);

bool _sameBytesFor(Uint8List a, Uint8List b) {
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// The single surface through which the call media plane opens a datagram
/// channel. Every route goes through here and every route carries the same
/// mandatory directional keys, so the route→open mapping can be exercised
/// without a live node while the production implementation stays the only one
/// that talks to native.
abstract interface class CallMediaChannelOpener {
  Future<int> openMediaChannel(
    Uint8List dstNode, {
    required Uint8List txKey,
    required Uint8List rxKey,
    bool direct,
    bool relay,
    bool primaryOnlyPreparation,
  });
}

/// Merge the two inboxes a device answers on into one lane.
///
/// Extracted so the MERGE can be tested without a live node — the same reason
/// [peerFacingNodeIdOf] sits out here. What can go wrong with it is entirely
/// about lifetime, and lifetime is invisible from a passing send.
///
/// Hand-rolled rather than `StreamGroup`: `package:async` is not a dependency
/// of this app, and one merge does not earn one.
///
/// Closes only when BOTH sides are done. An inbox that ends first must not
/// take the other's frames with it: the sibling inbox is the one that can be
/// absent or fail, and the identity inbox carries every contact this person
/// has.
@visibleForTesting
Stream<InboundMessage> mergeInboundStreams(
  Stream<InboundMessage> a,
  Stream<InboundMessage> b,
) {
  late final StreamController<InboundMessage> out;
  StreamSubscription<InboundMessage>? subA;
  StreamSubscription<InboundMessage>? subB;
  var ended = 0;
  void endOne() {
    ended += 1;
    if (ended == 2) out.close();
  }

  out = StreamController<InboundMessage>(
    onListen: () {
      subA = a.listen(out.add, onError: out.addError, onDone: endOne);
      subB = b.listen(out.add, onError: out.addError, onDone: endOne);
    },
    onCancel: () async {
      await subA?.cancel();
      await subB?.cancel();
    },
  );
  return out.stream;
}

/// Which node id a peer knows this endpoint by, given what the boot found.
///
/// Extracted so the CHOICE can be tested without a live node: the defect it
/// exists for was never in the key derivation (which is symmetric and was
/// green) but in which id the call site handed it.
@visibleForTesting
NodeId peerFacingNodeIdOf({
  required NodeId deviceNodeId,
  required Uint8List? identityAddress,
}) => identityAddress == null ? deviceNodeId : NodeId(identityAddress);

abstract interface class MailboxTransport implements VeilTransport {
  Future<MailboxService> buildMailboxService({
    required Future<void> Function(InboundMessage) deliver,
    RelayKeyCache? relayKeyCache,
    PoisonedBlobRegistry? poisonedBlobs,
  });
}

/// Production [VeilTransport] over veil_flutter. Binds the shared `xveil/inbox`
/// named endpoint, so a peer is addressable from its node id alone (its app_id
/// is derived — see [chatAppIdFor], verified against the native bindNamed).
class VeilFlutterTransport
    implements
        MailboxTransport,
        LocalSourceTransport,
        RealtimeTransport,
        DeviceRealtimeTransport,
        RelayRealtimeTransport,
        BoundedReliableTransport,
        RelayRetryTransport,
        RealtimeInboundTransport,
        StreamTransport,
        P2PStreamTransport,
        CallMediaChannelOpener,
        NetworkChangeTransport,
        NetworkPathRevision,
        OverlaySessionAdmissionTransport,
        LocalIpcHealthTransport {
  VeilFlutterTransport._(
    this._socketPath,
    this._nodeId,
    this._client,
    this._realtimeClient,
    this._capabilityClient,
    this._mediaClient,
    this._mailboxClient,
    this._app,
    this._mediaApp,
    this._mediaDeviceApp,
    this._mediaAuxApp,
    this._mediaDeviceAuxApp,
    this._screenApp,
    this._screenDeviceApp,
    this._realtimeApp,
    this._siblingApp,
    this._p2pStreamApp,
    this._connectionCleanup,
    List<(VeilClient, LocalIpcLane)> auxiliaryClients,
  ) {
    for (final (client, lane, diagnostic) in [
      (_client, LocalIpcLane.chat, DiagnosticIpcLane.chat),
      (_realtimeClient, LocalIpcLane.realtime, DiagnosticIpcLane.realtime),
      (_mailboxClient, LocalIpcLane.mailbox, DiagnosticIpcLane.mailbox),
      (_capabilityClient, LocalIpcLane.capability, DiagnosticIpcLane.capability),
      (_mediaClient, LocalIpcLane.media, DiagnosticIpcLane.media),
    ]) {
      _ipcObservers.add(observeNativeSendRejections(
        changes: () => _disposing ? const Stream.empty() : client.events(),
        retirement: _streamRetirement.stream,
        journal: diagnosticJournal,
        realtime: lane == LocalIpcLane.realtime,
        lane: diagnostic,
        onEnded: (reason) => _markIpcFailed(lane, reason),
      ));
    }
    for (final (client, lane) in auxiliaryClients) {
      _ipcObservers.add(observeNativeStream(
        () => _disposing ? const Stream<VeilEvent>.empty() : client.events(),
        retirement: _streamRetirement.stream,
        onRegistrationFailure: _recordEventRegistrationFailure,
        onUnexpectedSourceClosed: () => _markIpcFailed(lane),
      ).listen((event) {
        final status = event.sdkReceiveStatus;
        if (status != null && status.endReason != 0) {
          _markIpcFailed(lane, status.endReason);
        }
      }, onError: (Object _) {}));
    }
  }

  final _ipcObservers = <StreamSubscription<VeilEvent>>[];
  final _ipcFailures = <LocalIpcLane, int?>{};
  final _ipcFailureChanges = StreamController<Map<LocalIpcLane, int?>>.broadcast();

  void _markIpcFailed(LocalIpcLane lane, [int? reason]) {
    if (_disposing) return;
    if (_ipcFailures.containsKey(lane)) {
      final previous = _ipcFailures[lane];
      // A later definitive closure supersedes an earlier quota refusal.
      if (previous == reason || (previous != null && previous != 9)) return;
    }
    _ipcFailures[lane] = reason;
    _ipcFailureChanges.add(Map.unmodifiable(_ipcFailures));
  }

  @override
  Stream<Map<LocalIpcLane, int?>> localIpcFailures() => Stream.multi((out) {
    final sub = _ipcFailureChanges.stream.listen(out.add, onDone: out.close);
    out.onCancel = sub.cancel;
    out.add(Map.unmodifiable(_ipcFailures));
  });

  final String _socketPath;
  final NodeId _nodeId;
  final VeilClient _client;
  final VeilClient _realtimeClient;
  final VeilClient _capabilityClient;
  final VeilClient _mediaClient;
  final VeilClient _mailboxClient;
  final List<(String, Future<void> Function())> _connectionCleanup;
  final _networkAttachments = StreamController<NetworkAttachment>.broadcast();
  final _networkChangeStarts = StreamController<void>.broadcast(sync: true);
  NetworkAttachment? _lastNetworkAttachment;
  int _networkObservations = 0;
  int _networkChangeGeneration = 0;

  /// Invalidates media candidates when a new attachment is observed or sent.
  @override
  int get networkChangeGeneration => _networkChangeGeneration;

  /// Wakes pending media checks before notification IPC can block.
  Stream<void> get networkChangeStarts => _networkChangeStarts.stream;

  /// Known local outages, followed by network changes dispatched to the node.
  Stream<NetworkAttachment> get networkAttachments => _networkAttachments.stream;

  int _recordNetworkChange(NetworkAttachment attachment) {
    final generation = ++_networkChangeGeneration;
    if (attachment == NetworkAttachment.offline &&
        _lastNetworkAttachment != attachment) {
      // The call can suspend repair now, even if the node misses this update.
      // A retry of the same outage must not refresh its recovery deadline.
      _lastNetworkAttachment = attachment;
      _networkAttachments.add(attachment);
    }
    _networkChangeStarts.add(null);
    return generation;
  }

  @override
  void observeNetworkAttachment(NetworkAttachment attachment) {
    if (_disposing) return;
    _networkObservations++;
    _recordNetworkChange(attachment);
  }

  @override
  Future<void> networkChanged(NetworkAttachment attachment) async {
    if (_disposing) return;
    final generation = _recordNetworkChange(attachment);
    // A fresh control connection cannot queue behind a mailbox resolve or a
    // media sender's writer lock. The node owns reconnecting its existing
    // peers: do not add public seeds or bypass this identity's routing policy.
    final client = await VeilClient.connect(_socketPath);
    try {
      // A newer OS observation may have arrived during IPC setup. The daemon
      // resets sessions on every dispatch, so skip the obsolete command here.
      if (_disposing || generation != _networkChangeGeneration) return;
      await client.notifyNetworkChanged(switch (attachment) {
        NetworkAttachment.unknown => NetworkKind.unknown,
        NetworkAttachment.wifi => NetworkKind.wifi,
        NetworkAttachment.cellular => NetworkKind.cellular,
        NetworkAttachment.ethernet => NetworkKind.ethernet,
        NetworkAttachment.offline => NetworkKind.offline,
      });
    } finally {
      await client.close();
    }
    if (_disposing ||
        generation != _networkChangeGeneration ||
        attachment == NetworkAttachment.offline) {
      return;
    }
    // When the baseline IPC was superseded, the first receipt may already
    // describe a handover, including a replacement of the same network kind.
    if (_lastNetworkAttachment != null || _networkObservations > 1) {
      _networkAttachments.add(attachment);
    }
    _lastNetworkAttachment = attachment;
  }
  final AppHandle _app;
  // Sender-only binding with the same chat app identity. A file's remote
  // open receipt holds the FFI AppSender mutex, so it needs its own sender
  // and IPC writer to keep ordinary chat independent of that wait.
  static const _p2pStreamEndpointId = 16;
  final AppHandle _p2pStreamApp;
  final AppHandle _mediaApp;
  static const _feedbackEndpointId = 19; // Local sender only.
  final _feedbackSenders =
      <bool, Future<({VeilClient client, AppHandle app})>>{};

  Future<void> _attachFeedback(int chan, bool identity) async {
    if (!AppHandle.supportsMediaFeedbackSender) return;
    final future = _feedbackSenders.putIfAbsent(
      identity,
      () => _bindMediaSender(identity, _feedbackEndpointId),
    );
    var bound = false;
    try {
      final sender = await future;
      bound = true;
      if (_disposing) return;
      if (sender.app.configureMediaFeedbackSender(chan)) {
        devLog(() => 'xVeil[call-media]: separate audio feedback configured');
        return;
      }
    } catch (_) {
      if (!bound && identical(_feedbackSenders[identity], future)) {
        _feedbackSenders.remove(identity);
      }
    }
    if (_disposing) return;
    if (mediaChannelStats(chan) == null) {
      throw StateError('media channel closed during feedback setup');
    }
    // The native channel can send feedback on its existing encrypted route.
    devLog(
      () => 'xVeil[call-media]: using the primary sender for audio feedback',
    );
  }

  static const _callControlEndpointId = 18; // Local sender only.
  final _callControlSenders =
      <bool, Future<({VeilClient client, AppHandle app})>>{};
  bool _disposing = false;

  /// Bound only for profiles with a private userspace Yggdrasil stack.
  Future<String> Function(String uri)? embeddedMeshDial;
  String Function(NodeId device, String transport)? embeddedMeshTransport;
  final _streamRetirement = StreamController<void>.broadcast();
  final _configuredControlChannels = <int>{};
  bool hasCallControl(int chan) =>
      !_disposing && _configuredControlChannels.contains(chan);

  bool get supportsCallControl => AppHandle.supportsCallControl;

  Future<({VeilClient client, AppHandle app})> _bindMediaSender(
    bool identity,
    int endpointId,
  ) async {
    final client = await VeilClient.connect(_socketPath);
    try {
      final app = identity
          ? await client.bindNamed(
              namespace: veilChatNamespace,
              name: veilMediaName,
              endpointId: endpointId,
            )
          : await client.bindDeviceScoped(
              namespace: veilChatNamespace,
              name: veilMediaName,
              endpointId: endpointId,
            );
      return (client: client, app: app);
    } catch (_) {
      await client.close();
      rethrow;
    }
  }

  Future<int> _attachCallControl(int chan, bool identity) async {
    _requireLiveMediaTransport(chan);
    await _attachFeedback(chan, identity);
    _requireLiveMediaTransport(chan);
    if (!supportsCallControl) return chan;
    final future = _callControlSenders.putIfAbsent(
      identity,
      () => _bindMediaSender(identity, _callControlEndpointId),
    );
    try {
      final sender = await future;
      if (!_disposing && sender.app.configureCallControl(chan)) {
        _configuredControlChannels.add(chan);
      }
    } catch (_) {
      // Regular signaling remains available if the optional sender fails.
      // A failed bind can be retried on the next channel.
      // Retain a successfully bound sender even if this channel was closed.
      try {
        await future;
      } catch (_) {
        if (identical(_callControlSenders[identity], future)) {
          _callControlSenders.remove(identity);
        }
      }
      devLog(() => 'xVeil[call-media]: compact state unavailable');
    }
    _requireLiveMediaTransport(chan);
    return chan;
  }

  void _requireLiveMediaTransport(int chan) {
    if (!_disposing) return;
    closeMediaChannel(chan);
    throw StateError('transport disposed during media setup');
  }

  bool sendCallControl(
    int chan,
    Uint8List bytes, {
    bool relayPrimary = false,
  }) =>
      !_disposing &&
      _mediaApp.sendCallControl(chan, bytes, relayPrimary: relayPrimary);
  List<Uint8List> pollCallControl(int chan) =>
      _disposing ? const [] : _mediaApp.pollCallControl(chan);
  bool takeRelayProbeRequest(int chan) =>
      !_disposing && _mediaApp.takeRelayProbeRequest(chan);

  final AppHandle? _mediaDeviceApp;
  // Sender-only IPC bindings: their app identity is unchanged and inbound
  // packets still target endpoint 13. Endpoint 15 is used only on this node.
  static const _mediaAuxEndpointId = 15;
  final AppHandle _mediaAuxApp;
  final AppHandle? _mediaDeviceAuxApp;
  // Separate sender-only screen IPC connections. Endpoint 17 is local only;
  // the remote destination and source app identity match camera and audio.
  static const _screenEndpointId = 17;
  final AppHandle _screenApp;
  final AppHandle? _screenDeviceApp;
  final AppHandle _realtimeApp;

  /// The inbox a SIBLING device addresses, bound under this node's device id.
  ///
  /// Null on a node whose two names coincide — one with no sovereign document,
  /// where the identity inbox already answers to the device id — and on an
  /// older node that cannot bind device-scoped. Both mean the same thing here:
  /// a sibling reaches this device through the mailbox only, exactly as it did
  /// before this inbox existed.
  final AppHandle? _siblingApp;

  /// Whether this node has an inbox a sibling device can address directly.
  /// Read by the stand: "did the second bind take" is otherwise only visible
  /// as a latency difference, which is the one thing it must not be judged by.
  bool get debugHasSiblingInbox => _siblingApp != null;

  /// This identity's receive address, once the boot knows it.
  ///
  /// Set rather than constructed: the transport connects before the sovereign
  /// material is read. Null on an identity with no document, where the node id
  /// is the whole story and nothing below changes.
  Uint8List? get identityAddress => _identityAddress;
  set identityAddress(Uint8List? value) {
    _identityAddress = value;
    // "Not known yet" and "known to be absent" are different answers and only
    // one of them is a reason to wait. Publishing BOTH is what lets
    // [peerFacingNodeId] block until the boot has decided, instead of racing
    // it and quietly answering with the device id.
    if (!_identityAddressKnown.isCompleted) _identityAddressKnown.complete();
  }

  Uint8List? _identityAddress;
  final Completer<void> _identityAddressKnown = Completer<void>();

  /// The node id a PEER derives this endpoint's addressing and per-call key
  /// material from: the IDENTITY when this device carries a document, its own
  /// node id when it does not.
  ///
  /// [deviceNodeId] answers "which device am I"; this answers "which address do
  /// others know me by", and call-media key derivation needs the second. Mixing
  /// them made both ends hash a different pair — one hashed its DEVICE against
  /// the peer's IDENTITY, the other the mirror image — so every sealed media
  /// cell arrived intact and failed to open. Measured on the stand 2026-09-19:
  /// `media.ingress.arrived n=1000` with `media.ingress.drop
  /// reason=seal-open-failed n=1000` on both sides of a live p2p call, while
  /// signalling over the same session was perfect.
  ///
  /// Awaits the boot's answer rather than sampling it: the address is published
  /// asynchronously, and a call that started first would otherwise derive
  /// unopenable keys on some launches and correct ones on others.
  Future<NodeId> peerFacingNodeId({
    Duration timeout = const Duration(seconds: 2),
  }) async {
    if (!_identityAddressKnown.isCompleted) {
      try {
        await _identityAddressKnown.future.timeout(timeout);
      } on TimeoutException {
        // A timeout does not establish that this identity is standalone.
        // Producing a device address here would create unusable call keys.
        throw StateError('identity receive address not established');
      }
    }
    return peerFacingNodeIdOf(
      deviceNodeId: _nodeId,
      identityAddress: _identityAddress,
    );
  }

  int _debugRealtimeRxCount = 0;

  bool get debugChatBindingMatches => _sameBytes(
    _app.appId,
    chatAppIdFor(
      peerFacingNodeIdOf(
        deviceNodeId: _nodeId,
        identityAddress: _identityAddress,
      ),
    ),
  );
  bool get debugRealtimeBindingMatches => _sameBytes(
    _realtimeApp.appId,
    realtimeAppIdFor(
      peerFacingNodeIdOf(
        deviceNodeId: _nodeId,
        identityAddress: _identityAddress,
      ),
    ),
  );
  int get debugChatEndpointId => _app.endpointId;
  int get debugRealtimeEndpointId => _realtimeApp.endpointId;
  int get debugRealtimeRxCount => _debugRealtimeRxCount;

  static bool _sameBytes(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// Connect to a running node's app IPC socket and bind the chat endpoint.
  static Future<VeilFlutterTransport> connect(String socketPath) async {
    final client = await VeilClient.connect(socketPath);
    // A native app handle keeps its client's IPC connection alive. Register
    // each close as soon as the handle is acquired, before the next await.
    final auxiliary = <(VeilClient, LocalIpcLane)>[];
    final acquired = <(String, Future<void> Function())>[
      ('chat client', client.close),
    ];

    Future<void> discardOptionalBindings(int from) async {
      final failure = await runCleanupLegs(
        'transport-bind',
        acquired.sublist(from).reversed.toList(),
      );
      if (failure != null) {
        Error.throwWithStackTrace(failure.error, failure.stack);
      }
      acquired.removeRange(from, acquired.length);
    }

    try {
      // Node identity is immutable for this transport lifetime. Cache it while
      // the IPC connection is otherwise idle so call setup never queues a
      // node-id RPC behind discovery/mailbox work on the shared client mutex.
      final nodeId = NodeId(await client.nodeId());
      // Capability hosting/fetch uses a separate IPC connection. The main
      // client may spend seconds inside mailbox/rendezvous lookups while
      // holding its native mutex; sharing it made public-link bind/send wait
      // behind unrelated traffic even though Flutter itself was responsive.
      final capabilityClient = await VeilClient.connect(socketPath);
      acquired.add(('capability client', capabilityClient.close));
      // Call accept/end must not queue behind a slow mailbox/DHT operation on
      // the main IPC client. A separate sender-only binding preserves the same
      // node identity and destination inbox while isolating its writer/locks.
      final realtimeClient = await VeilClient.connect(socketPath);
      acquired.add(('call signaling client', realtimeClient.close));
      // Per-packet call media gets its OWN IPC connection too. The node
      // handles each connection's requests inline in one loop, so a single
      // slow send on the shared main client (an anonymous send inside a
      // rendezvous resolve runs for SECONDS) froze both directions of every
      // endpoint bound to it — live RTP stalled 2-9 s bidirectionally while
      // the wire, the relay and the peer's node all measured healthy
      // (RTT-stall campaign, 2026-07-17). Same isolation precedent as
      // capabilityClient/realtimeClient above.
      final mediaClient = await VeilClient.connect(socketPath);
      acquired.add(('media client', mediaClient.close));
      // Source framing reads this connection's authenticated local node id.
      // It has its own native bundle/cache, separate from the main client.
      // Resolve once while idle; packet-cost polling never issues an RPC.
      await mediaClient.nodeId();
      // The offline mailbox drives the node's SLOWEST inline IPC requests —
      // a drain FETCH warms the relay directory over the network (~5 s), a
      // relay-key lookup walks the DHT (3-9 s), sealing resolves the
      // recipient's cert. On the shared main client every one of those froze
      // messaging sends, file streams and the UI's peer polls for its full
      // duration (the node serves each connection's requests strictly in
      // order). Same isolation move as media above: the whole mailbox
      // domain — PUT source, FETCH reply endpoint, relay sends, crypto,
      // wake events — lives on this one dedicated connection, which also
      // keeps the non-spoofable src_app_id check (per-connection state)
      // intact.
      final mailboxClient = await VeilClient.connect(socketPath);
      acquired.add(('mailbox client', mailboxClient.close));
      final app = await client.bindNamed(
        namespace: veilChatNamespace,
        name: veilChatName,
        endpointId: veilChatEndpointId,
      );
      acquired.add(('chat endpoint', app.close));
      // Endpoint 16 is local sender state only. Opens still address the
      // peer's chat endpoint 0; incoming streams remain on the chat inboxes.
      final p2pStreamClient = await VeilClient.connect(socketPath);
      acquired.add(('file stream client', p2pStreamClient.close));
      final p2pStreamApp = await p2pStreamClient.bindNamed(
        namespace: veilChatNamespace,
        name: veilChatName,
        endpointId: _p2pStreamEndpointId,
      );
      acquired.add(('file stream endpoint', p2pStreamApp.close));
      auxiliary.add((p2pStreamClient, LocalIpcLane.files));
      final mediaApp = await mediaClient.bindNamed(
        namespace: veilChatNamespace,
        name: veilMediaName,
        endpointId: veilMediaEndpointId,
      );
      acquired.add(('media endpoint', mediaApp.close));
      mediaApp.startDirectMediaReceiver(
        sourceNamespace: veilChatNamespace,
        sourceName: veilMediaName,
      );
      // A forked call addresses the answering physical device. The ordinary
      // media binding belongs to its shared identity, so packets addressed to
      // the device had no endpoint 13 and vanished before the media cipher.
      // Use a separate IPC connection because its receive table is keyed by
      // endpoint id alone, while the node distinguishes the two app ids.
      AppHandle? mediaDeviceApp;
      final beforeDeviceMedia = acquired.length;
      try {
        final mediaDeviceClient = await VeilClient.connect(socketPath);
        acquired.add(('device media client', mediaDeviceClient.close));
        await mediaDeviceClient.nodeId();
        mediaDeviceApp = await mediaDeviceClient.bindDeviceScoped(
          namespace: veilChatNamespace,
          name: veilMediaName,
          endpointId: veilMediaEndpointId,
        );
        acquired.add(('device media endpoint', mediaDeviceApp.close));
        mediaDeviceApp.startDirectMediaReceiver(
          sourceNamespace: veilChatNamespace,
          sourceName: veilMediaName,
        );
        auxiliary.add((mediaDeviceClient, LocalIpcLane.media));
      } on Object catch (error) {
        // On an identity whose device and receive addresses coincide the
        // identity binding above already owns this endpoint.
        devLog(
          () => 'xVeil[call-media]: no device-scoped media inbox ($error)',
        );
        await discardOptionalBindings(beforeDeviceMedia);
        mediaDeviceApp = null;
      }
      // Audio and video have independent writer queues and sender locks.
      // Both bindings use the existing media app name, so no media role is
      // exposed in the source app id or in outgoing network headers.
      final mediaAuxClient = await VeilClient.connect(socketPath);
      acquired.add(('auxiliary media client', mediaAuxClient.close));
      final mediaAuxApp = await mediaAuxClient.bindNamed(
        namespace: veilChatNamespace,
        name: veilMediaName,
        endpointId: _mediaAuxEndpointId,
      );
      acquired.add(('auxiliary media endpoint', mediaAuxApp.close));
      auxiliary.add((mediaAuxClient, LocalIpcLane.media));
      AppHandle? mediaDeviceAuxApp;
      if (mediaDeviceApp != null) {
        final mediaDeviceAuxClient = await VeilClient.connect(socketPath);
        acquired.add((
          'auxiliary device media client',
          mediaDeviceAuxClient.close,
        ));
        mediaDeviceAuxApp = await mediaDeviceAuxClient.bindDeviceScoped(
          namespace: veilChatNamespace,
          name: veilMediaName,
          endpointId: _mediaAuxEndpointId,
        );
        acquired.add((
          'auxiliary device media endpoint',
          mediaDeviceAuxApp.close,
        ));
        auxiliary.add((mediaDeviceAuxClient, LocalIpcLane.media));
      }
      final screenClient = await VeilClient.connect(socketPath);
      acquired.add(('screen client', screenClient.close));
      final screenApp = await screenClient.bindNamed(
        namespace: veilChatNamespace,
        name: veilMediaName,
        endpointId: _screenEndpointId,
      );
      acquired.add(('screen endpoint', screenApp.close));
      auxiliary.add((screenClient, LocalIpcLane.media));
      AppHandle? screenDeviceApp;
      if (mediaDeviceApp != null) {
        final screenDeviceClient = await VeilClient.connect(socketPath);
        acquired.add(('device screen client', screenDeviceClient.close));
        screenDeviceApp = await screenDeviceClient.bindDeviceScoped(
          namespace: veilChatNamespace,
          name: veilMediaName,
          endpointId: _screenEndpointId,
        );
        acquired.add(('device screen endpoint', screenDeviceApp.close));
        auxiliary.add((screenDeviceClient, LocalIpcLane.media));
      }
      final realtimeApp = await realtimeClient.bindNamed(
        namespace: veilChatNamespace,
        name: veilRealtimeName,
        endpointId: veilRealtimeEndpointId,
      );
      acquired.add(('call signaling endpoint', realtimeApp.close));
      // THE INBOX A SIBLING DEVICE CAN ADDRESS.
      //
      // `app` above answers to this node's PEER-FACING name, which for a
      // device carrying an identity document is the IDENTITY — the address a
      // contact holds. Every device of one person shares it, so it cannot say
      // which of them a frame is for, and the device id it would be addressed
      // by had no endpoint bound under it at all.
      //
      // Measured on a two-device stand 2026-09-21: with a live direct session
      // up and `admitted=true` on both sides, twenty of twenty frames sent to
      // a sibling's device id were dropped in silence — the transport took
      // each one in 0 ms and reported no failure. Every arrival came from the
      // mailbox within ~10 ms of a drain, while an ordinary contact on the
      // same machine delivered 7 of 9 live.
      //
      // Its OWN IPC connection, not a second bind on `client`: the client-side
      // dispatch table is keyed by endpoint id ALONE, so binding both inboxes
      // at `veilChatEndpointId` over one connection would have the second
      // registration replace the first and silence the identity inbox — the
      // address every contact holds. The node's registry keys on
      // (app_id, endpoint_id) and tells them apart; only this table does not.
      //
      // The endpoint id stays `veilChatEndpointId` deliberately: a sender
      // already derives `chatAppIdFor(dst)` from whatever name it addresses,
      // so a frame aimed at a device id matches this binding with NO change on
      // the sending side and no new wire format.
      AppHandle? siblingApp;
      final beforeSiblingInbox = acquired.length;
      try {
        final siblingClient = await VeilClient.connect(socketPath);
        acquired.add(('sibling inbox client', siblingClient.close));
        siblingApp = await siblingClient.bindDeviceScoped(
          namespace: veilChatNamespace,
          name: veilChatName,
          endpointId: veilChatEndpointId,
        );
        acquired.add(('sibling inbox endpoint', siblingApp.close));
        auxiliary.add((siblingClient, LocalIpcLane.sibling));
      } on Object catch (e) {
        // EXPECTED on a node whose two names coincide — one with no sovereign
        // document, where the device id IS the published address. There the
        // identity inbox already answers to it and the node's registry refuses
        // the duplicate (app_id, endpoint_id). Nothing is lost: this is the
        // behaviour that shipped before the second inbox existed.
        //
        // Not swallowed silently, because the OTHER reason to land here is an
        // old node without the device-scoped bind, and "sibling delivery is
        // quietly back on the mailbox" must be readable in a log rather than
        // inferred from latency.
        devLog(
          () =>
              'xVeil[transport]: no device-scoped inbox ($e) — a sibling '
              'reaches this device through the mailbox only',
        );
        await discardOptionalBindings(beforeSiblingInbox);
        siblingApp = null;
      }
      return VeilFlutterTransport._(
        socketPath,
        nodeId,
        client,
        realtimeClient,
        capabilityClient,
        mediaClient,
        mailboxClient,
        app,
        mediaApp,
        mediaDeviceApp,
        mediaAuxApp,
        mediaDeviceAuxApp,
        screenApp,
        screenDeviceApp,
        realtimeApp,
        siblingApp,
        p2pStreamApp,
        List.unmodifiable(acquired.reversed),
        List.unmodifiable(auxiliary),
      );
    } catch (_) {
      await runCleanupLegs('transport-bind', acquired.reversed.toList());
      rethrow;
    }
  }

  /// Ask the running node to assemble its own bootstrap-invite URI (from its
  /// in-memory `[identity]` + listener) over IPC — no config file, no veil-cli.
  /// This replaces the `veil-cli bootstrap invite` shell-out for the deniable
  /// boot path.
  Future<String> createInvite() async {
    final r = await _client.createBootstrapInvite();
    if (r.status != CreateBootstrapInviteStatus.ok || r.uri.isEmpty) {
      throw StateError(
        'create invite failed: ${r.status.name} ${r.detail ?? ''}',
      );
    }
    return r.uri;
  }

  // ── Media datagram channel (calls: Phase 2 lossy RTP/RTCP probe) ───────────
  // Concrete-only helpers (not on the VeilTransport/StreamTransport interface):
  // the debug soak hook casts to VeilFlutterTransport to drive the two-node
  // datagram test. Per-packet media is native↔native in production.

  /// Open a lossy media datagram channel to [dstNode] (32 bytes). Returns the
  /// channel id used by [sendMediaDatagram]/[closeMediaChannel].
  ///
  /// [txKey]/[rxKey] are the 32-byte directional call-media keys and are
  /// REQUIRED on every route. The native channel seals each cell with them and
  /// opens each inbound cell against them — there is no unsealed mode on any
  /// transport, so a channel that cannot be keyed simply does not open. The
  /// onion path in particular is NOT protected by its circuit envelope: the
  /// splicing relay must read the cell to route it.
  @override
  Future<int> openMediaChannel(
    Uint8List dstNode, {
    required Uint8List txKey,
    required Uint8List rxKey,
    bool direct = false,
    bool relay = false,
    bool primaryOnlyPreparation = false,
  }) async {
    if (direct && relay) {
      throw ArgumentError('media channel cannot be both direct and relay');
    }
    if (txKey.length != 32 || rxKey.length != 32) {
      throw ArgumentError('call-media keys must be 32 bytes');
    }
    if (!direct && !relay) {
      // ANONYMOUS-circuit media (group voice channels, onion 1:1 media) must
      // ride the MAIN client: its connection owns the node's single
      // onion-stream hub (endpoint 12, bound by the anon accept loop at
      // startup), and send/close/recvCount below already live on `_client`.
      // Opening on the dedicated media client binds a SECOND hub on another
      // connection and the node rejects it ("endpoint 12 is already bound") —
      // this silently killed every group voice channel when media moved to
      // its own connection (564008c). IPC head-of-line blocking on the main
      // connection has since been closed architecturally by per-request ids,
      // so anon media on `_client` is safe again.
      return _client.openMediaChannel(
        dstNodeId: dstNode,
        txKey: txKey,
        rxKey: rxKey,
      );
    }
    final peer = NodeId(dstNode);
    // Relay media retains the physical envelope sender regardless of an
    // unrelated direct session's admission. Match the native source-app gate.
    final useIdentity = mediaSenderUsesIdentity(
      relay: relay,
      sessionAdmitted: relay
          ? false
          : (await _mediaClient.peerPnetStatus(dstNode)).admitted,
    );
    final mediaSender = useIdentity
        ? _mediaApp
        : (_mediaDeviceApp ?? _mediaApp);
    final secondarySender = useIdentity
        ? _mediaAuxApp
        : (_mediaDeviceAuxApp ?? _mediaDeviceApp ?? _mediaAuxApp);
    final screenSender = useIdentity
        ? _screenApp
        : (_screenDeviceApp ?? _mediaDeviceApp ?? _screenApp);
    if (!useIdentity &&
        (!_sameBytes(mediaSender.appId, mediaAppIdFor(_nodeId)) ||
            !_sameBytes(secondarySender.appId, mediaAppIdFor(_nodeId)) ||
            !_sameBytes(screenSender.appId, mediaAppIdFor(_nodeId)))) {
      throw StateError('device-scoped media sender unavailable');
    }
    devLog(
      () =>
          'xVeil[call-media]: sender binding='
          '${useIdentity ? "identity" : "device"} dst=${peer.short}',
    );
    if (relay) {
      final channel = await mediaSender.openRelayMediaChannel(
        secondarySender: secondarySender,
        screenSender: screenSender,
        dstNodeId: dstNode,
        dstAppId: mediaAppIdFor(peer),
        dstEndpointId: veilMediaEndpointId,
        txKey: txKey,
        rxKey: rxKey,
        primaryOnlyPreparation: primaryOnlyPreparation,
      );
      return _attachCallControl(
        channel,
        useIdentity || _mediaDeviceApp == null,
      );
    }
    final channel = await mediaSender.openDirectMediaChannel(
      secondarySender: secondarySender,
      screenSender: screenSender,
      dstNodeId: dstNode,
      dstAppId: mediaAppIdFor(peer),
      dstEndpointId: veilMediaEndpointId,
      txKey: txKey,
      rxKey: rxKey,
    );
    return _attachCallControl(channel, useIdentity || _mediaDeviceApp == null);
  }

  /// Enqueue one media datagram on [chan]. 0 queued / 1 dropped / -1 invalid.
  int sendMediaDatagram(int chan, Uint8List payload) =>
      _client.sendMediaDatagram(chan, payload);

  /// Select the batch envelope on a relay media channel. This is a WIRE FORMAT
  /// choice, not a security one: the batch header travels inside the same seal
  /// as every other cell, so it is never a fan-out instruction anyone on the
  /// path can read or rewrite. Nothing here needs the peer's protocol version.
  int setRelayMediaBatching(int chan, bool on, {bool compact = false}) =>
      _mediaApp.setRelayMediaBatching(chan, on, compact: compact);

  /// Switch only the local capture queue; no role is exposed on the network.
  int setMediaScreenSharing(int chan, bool on) =>
      _mediaApp.setMediaScreenSharing(chan, on);

  /// Relay drain queue/IPC timing for live call diagnostics.
  Map<String, int>? mediaChannelStats(int chan) =>
      _mediaApp.mediaChannelStats(chan);

  Map<String, Object?>? mediaPacketCost(
    int chan, {
    required int packetBytes,
    MediaPacketSource source = MediaPacketSource.audio,
  }) =>
      _mediaApp.mediaPacketCost(chan, packetBytes: packetBytes, source: source);

  /// Trusted end-to-end observation for this node's own outgoing budgets.
  /// The generic IPC lease exposes no traffic role to relays or peers.
  Future<bool> reportLocalSourcePressure({
    required bool pressured,
    required DateTime sampledAt,
    DateTime? growthHoldStartedAt,
    bool recoveryProbe = false,
  }) => _mediaApp.reportLocalSourcePressure(
    pressured: pressured,
    sampledAt: sampledAt,
    growthHoldStartedAt: growthHoldStartedAt,
    recoveryProbe: recoveryProbe,
  );

  /// Refresh a black-holed anonymous media route after end-to-end silence.
  /// Direct channels reject this with -1; callers should only invoke it for an
  /// actual anonymous route.
  int repairMediaChannel(int chan) => _client.repairMediaChannel(chan);

  Future<bool> configureMediaRouteProbes(
    int chan, {
    required NodeId directPeer,
    required NodeId relayPeer,
  }) => _mediaApp.configureMediaPathProbes(
    chan,
    relaySender: _mediaDeviceApp ?? _mediaApp,
    directPeer: directPeer.bytes,
    directPeerApp: mediaAppIdFor(directPeer),
    relayPeer: relayPeer.bytes,
    relayPeerApp: mediaAppIdFor(relayPeer),
    peerEndpoint: veilMediaEndpointId,
  );

  Future<bool> qualifyMediaRoute(
    int chan, {
    Duration budget = const Duration(milliseconds: 600),
  }) => _mediaApp.qualifyMediaPath(chan, budget: budget);

  /// Inbound media datagrams from [peerNode] (32 bytes) that OPENED against the
  /// channel key, since process start. A stranger who writes into the receive
  /// point can no longer advance it, so this is a liveness signal about the
  /// peer rather than about the network — same units, strictly stronger
  /// meaning, so existing thresholds still hold.
  int mediaRecvCount(Uint8List peerNode) => _client.mediaRecvCount(peerNode);

  /// Close a media channel.
  void closeMediaChannel(int chan) {
    _configuredControlChannels.remove(chan);
    _client.closeMediaChannel(chan);
  }

  /// Redeem a peer's invite on the running node (adds the bootstrap peer + dials
  /// it) over IPC — replaces the `veil-cli bootstrap join` shell-out. Joining
  /// is idempotent: a failed link ceremony may already have registered the
  /// physical peer before its recovery secret was rejected. A retry must
  /// refresh/redial that peer and continue the separate authorization checks.
  Future<void> joinInvite(String uri) async {
    final r = await _client.joinBootstrapUri(uri: uri);
    if (r.status != JoinBootstrapStatus.ok &&
        r.status != JoinBootstrapStatus.alreadyRegistered) {
      throw StateError('join failed: ${r.status.name} ${r.detail ?? ''}');
    }
  }

  /// Redeem a P2P direct-dial endpoint URI (LAN/observed address a contact
  /// shared over the E2E channel). Like [joinInvite], `alreadyRegistered` is
  /// SUCCESS here: the node refreshes the stored dial address and re-dials —
  /// that's the endpoint-exchange refresh semantic, not a conflict.
  Future<void> joinP2PEndpoint(String uri) async {
    if (_disposing) throw StateError('transport is closing');
    // Registration may wait for daemon I/O. Do not occupy the connection
    // used by admission polls, file stream opens and media operations.
    final client = await VeilClient.connect(_socketPath);
    try {
      if (_disposing) throw StateError('transport is closing');
      final translate = embeddedMeshDial;
      final target = translate == null ? uri : await translate(uri);
      if (_disposing) throw StateError('transport is closing');
      final r = await client.joinBootstrapUri(uri: target);
      if (r.status != JoinBootstrapStatus.ok &&
          r.status != JoinBootstrapStatus.alreadyRegistered) {
        throw StateError('p2p join failed: ${r.status.name} ${r.detail ?? ''}');
      }
    } finally {
      await client.close();
    }
  }

  /// Live P-Net/session status for [peerNode] (32 bytes): `admitted` == true
  /// iff the node holds a live direct session — the same gate the direct
  /// media-channel open enforces. Poll after [joinP2PEndpoint] to learn when
  /// the direct session is actually up.
  Future<({bool admitted, bool hasCert})> peerPnetStatus(Uint8List peerNode) =>
      _client.peerPnetStatus(peerNode);

  /// Daemon listener-URI snapshot (real-P2P epic, Stage B). After the node's
  /// server-reflexive NAT probe the wildcard listener host is rewritten to
  /// the observed external IP — the app mines this for its own external
  /// `ip:port` endpoint candidate.
  Future<List<String>> listenTransports() => _client.listenTransports();

  /// Run one explicit, bounded UDP hole-punch attempt toward [peerNode]
  /// (real-P2P epic, Stage B: punch in the call path). The node drives
  /// reflector mapping discovery, coordinator signaling, the
  /// token-authenticated simultaneous punch, same-socket QUIC promotion and
  /// normal session registration under one 5-second budget;
  /// [VeilHolePunchStatus.connected] means a live direct session now exists
  /// and [peerPnetStatus] reports `admitted: true` the standard way. Repeat
  /// and concurrent calls for the same peer coalesce daemon-side.
  ///
  /// Use an independent connection: the native punch holds its client mutex
  /// for up to ten seconds, and must not block cloud capability operations.
  Future<VeilHolePunchStatus> attemptP2PHolePunch(Uint8List peerNode) async {
    if (_disposing) throw StateError('transport is closing');
    final client = await VeilClient.connect(_socketPath);
    try {
      if (_disposing) throw StateError('transport is closing');
      return await client.attemptP2PHolePunch(peerNode);
    } finally {
      await client.close();
    }
  }

  /// Native CLOUD-2B primitive: host a blinded service under a random
  /// application-owned identity. [identitySeed] is scrubbed by veil_flutter
  /// before this future yields and again by native at the ABI boundary.
  Future<Uint8List> registerEphemeralOnionService(
    Uint8List identitySeed, {
    int hopCount = 3,
    int providerSlot = 0,
  }) => _capabilityClient.registerEphemeralOnionService(
    identitySeed,
    hopCount: hopCount,
    providerSlot: providerSlot,
  );

  Future<void> withdrawEphemeralOnionService(Uint8List identityVk) =>
      _capabilityClient.withdrawEphemeralOnionService(identityVk);

  Future<AppHandle> bindCapabilityEndpoint({
    required String name,
    required int endpointId,
  }) => _capabilityClient.bindCapability(
    namespace: 'xveil-cloud-capability',
    name: name,
    endpointId: endpointId,
  );

  /// Bind an opaque app endpoint and advertise it under a random service
  /// identity. The returned endpoint owns both lifetimes; close withdraws the
  /// descriptor before releasing the app handle.
  Future<VeilCapabilityEndpoint> hostCapabilityEndpoint({
    required Uint8List identitySeed,
    required String name,
    required int endpointId,
    int providerSlot = 0,
  }) async {
    final app = await bindCapabilityEndpoint(
      name: name,
      endpointId: endpointId,
    );
    try {
      final servicePublicKey = await registerEphemeralOnionService(
        identitySeed,
        providerSlot: providerSlot,
      );
      return VeilCapabilityEndpoint._(_capabilityClient, app, servicePublicKey);
    } catch (_) {
      await app.close();
      rethrow;
    }
  }

  /// Derive the capability appId for [name] without hosting anything: a
  /// short-lived IPC client binds the endpoint, reads the natively-derived
  /// appId (node-independent for capability binds) and closes, which releases
  /// the binding server-side. A member content client uses this to compute
  /// the HOST's appId from the shared secret alias without registering the
  /// onion identity — registering would make this node a bogus provider.
  Future<Uint8List> capabilityAppId({
    required String name,
    required int endpointId,
  }) async {
    final client = await VeilClient.connect(_socketPath);
    try {
      final app = await client.bindCapability(
        namespace: 'xveil-cloud-capability',
        name: name,
        endpointId: endpointId,
      );
      final appId = Uint8List.fromList(app.appId);
      await app.close();
      return appId;
    } finally {
      await client.close();
    }
  }

  /// One public download gets a short-lived IPC client. Closing that client
  /// releases its return endpoint server-side; AppHandle.close alone does not
  /// APP_UNBIND, so a shared client would eventually exhaust endpoint ids.
  /// Mirrors `MAX_PROVIDER_SLOTS` in veil-anonymity: the native side refuses a
  /// slot at or above it, so a caller choosing one stops before asking. Its
  /// only reader used to be a loop that asked for several slots per service,
  /// which that side does not support (report27 X37).
  static const kMaxProviderSlots = 8;

  /// ONE SLOT, because that is what the API underneath can give.
  ///
  /// This used to take an `extraProviderSlots` count and loop, and the loop
  /// could not work in two independent ways. `registerEphemeralOnionService`
  /// ZEROES the seed it is handed — that is its contract — so every call after
  /// the first passed thirty-two zero bytes, which is not this service's
  /// identity but a well-known one anybody can derive. And the native side
  /// refuses the same identity in a second slot anyway, so even with the seed
  /// copied the loop would only have logged refusals (report27 X37).
  ///
  /// Removed rather than repaired: an option the layer below does not support
  /// is not an option, and a caller reading the old signature would reasonably
  /// think it had asked for something. Several introduction points for one
  /// service is a change to that API, not to this call.
  Future<VeilCapabilityEndpoint> hostTransientCapabilityEndpoint({
    required Uint8List identitySeed,
    required String name,
    required int endpointId,
    int providerSlot = 0,
  }) async {
    final client = await VeilClient.connect(_socketPath);
    AppHandle? app;
    try {
      app = await client.bindCapability(
        namespace: 'xveil-cloud-capability',
        name: name,
        endpointId: endpointId,
      );
      final servicePublicKey = await client.registerEphemeralOnionService(
        identitySeed,
        providerSlot: providerSlot,
      );
      return VeilCapabilityEndpoint._(
        client,
        app,
        servicePublicKey,
        closeClient: true,
      );
    } catch (_) {
      await app?.close();
      await client.close();
      rethrow;
    }
  }

  Future<void> sendToOnionServiceAnonymous({
    required Uint8List serviceIdentityVk,
    required Uint8List targetAppId,
    required int targetEndpointId,
    required Uint8List srcAppId,
    required Uint8List data,
  }) => _capabilityClient.sendToOnionServiceAnonymous(
    serviceIdentityVk: serviceIdentityVk,
    targetAppId: targetAppId,
    targetEndpointId: targetEndpointId,
    srcAppId: srcAppId,
    data: data,
  );

  @override
  Future<NodeId> nodeId() async => _nodeId;

  /// THIS DEVICE's transport id, synchronously.
  ///
  /// The same value [nodeId] returns — it is cached at connect — but callers
  /// that have to answer "is this member me?" cannot await, and the question is
  /// asked per member. On a device restored into an existing identity this is
  /// its OWN key and differs from the identity address; on a device that booted
  /// on the master key the two coincide. Both are correct, and confusing them
  /// is the mistake this whole area keeps making.
  NodeId get deviceNodeId => _nodeId;

  /// Recipient-bound mailbox crypto for shared-document epoch envelopes. It
  /// uses the same live node identity as offline delivery without exposing the
  /// underlying IPC client.
  VeilMailboxCrypto mailboxCrypto() =>
      VeilFlutterMailboxCrypto(_mailboxClient.mailbox);

  /// Endpoints (distinct from the chat inbox at [veilChatEndpointId] = 0) the
  /// offline-mailbox path binds on the DEDICATED mailbox client: a PUT source
  /// app (carries a non-spoofable src_app_id for anonymous deposits — the
  /// spoof check is per-connection, so source bind and relay sends must share
  /// one connection) and a FETCH reply app (the relay answers our drains over
  /// its one-time reply path here).
  static const _mailboxSrcEndpointId = 10;
  static const _mailboxReplyEndpointId = 11;

  /// Build the offline-delivery [MailboxService] over this node's client:
  /// binds the PUT-source + FETCH-reply endpoints, wires the network-path
  /// [VeilNetworkMailboxRelay] + node-side [VeilFlutterMailboxCrypto] into a
  /// [MailboxOrchestrator], and hands drained messages to [deliver] (the
  /// messaging layer routes + dedups them). Caller drives [MailboxService.start]
  /// with the relay to advertise.
  @override
  Future<MailboxService> buildMailboxService({
    required Future<void> Function(InboundMessage) deliver,
    RelayKeyCache? relayKeyCache,
    PoisonedBlobRegistry? poisonedBlobs,
  }) async {
    // The same boot-established address used for invite and media keys.
    // Decide before binding any endpoints, rather than guessing a node ID
    // on an unavailable identity.
    final me = await peerFacingNodeId();
    final src = await _mailboxClient.bind(
      namespace: veilChatNamespace,
      name: 'mailbox-src',
      endpointId: _mailboxSrcEndpointId,
    );
    AppHandle? reply;
    try {
      final boundReply = await _mailboxClient.bind(
        namespace: veilChatNamespace,
        name: 'mailbox-reply',
        endpointId: _mailboxReplyEndpointId,
      );
      reply = boundReply;
      final relay = VeilNetworkMailboxRelay(
        client: _mailboxClient,
        fetchApp: boundReply,
        // The relay RETAINS the handle (not just its app_id): a dropped handle
        // is GC-finalized into veil_app_close → daemon unbind → every deposit
        // rejected SPOOFED_SRC. See VeilNetworkMailboxRelay.srcApp.
        srcApp: src,
        replyEndpointId: _mailboxReplyEndpointId,
        // The KEM-key-given FETCH: when this relay's published KEM key is cached
        // (populated at registration), the drain routes straight to it instead of
        // the flaky rendezvous-ad self-resolve. Best-effort; absent → self-resolve.
        relayKeyCache: relayKeyCache,
      );
      final crypto = VeilFlutterMailboxCrypto(_mailboxClient.mailbox);
      return MailboxService(
        client: _mailboxClient,
        me: me,
        orchestrator: MailboxOrchestrator(
          crypto,
          relay,
          poisoned: poisonedBlobs,
        ),
        deliver: deliver,
        relayKeyCache: relayKeyCache,
        confirmRelay: relay.confirmMailboxRelay,
      );
    } catch (error, stack) {
      // The first bind can have succeeded before the second failed. Retire
      // both acquired handles explicitly, rather than letting GC eventually
      // unbind them while the next attempt is trying to acquire the endpoint.
      for (final app in [reply, src]) {
        if (app == null) continue;
        try {
          await app.close();
        } catch (cleanupError) {
          devLog(
            () => 'xVeil[mailbox]: partial bind cleanup failed: $cleanupError',
          );
        }
      }
      Error.throwWithStackTrace(error, stack);
    }
  }

  Future<void> _diagnosticSend(Future<void> Function() send) async {
    if (!kDiagnosticReportEnabled) return send();
    try {
      await send();
    } on VeilException catch (error) {
      diagnosticJournal.record(
        DiagnosticEvent.nativeSendFailed,
        values: {DiagnosticMetric.code: error.code},
        minInterval: const Duration(seconds: 1),
      );
      rethrow;
    }
  }

  @override
  Future<void> send(NodeId dst, Uint8List payload, {bool anonymous = false}) =>
      _send(dst, payload, anonymous: anonymous);

  @override
  Future<void> sendBoundedReliable(NodeId dst, Uint8List payload) =>
      _send(dst, payload, anonymous: false, boundedReliable: true);

  @override
  Future<void> sendRetryViaRelay(NodeId dst, Uint8List payload) =>
      _send(dst, payload, anonymous: false, retryViaRelay: true);

  Future<void> _send(
    NodeId dst,
    Uint8List payload, {
    required bool anonymous,
    bool boundedReliable = false,
    bool retryViaRelay = false,
  }) {
    // ADDRESSED AT OUR OWN IDENTITY: a sync to our other devices, and NO live
    // path can carry one today. Checked before the anonymous branch, because
    // anonymity is the default and that branch used to return first — which is
    // how a device sync ended up on a path that cannot deliver it.
    //
    // Every device of an identity registers as a rendezvous publisher under the
    // SAME address, so resolving it picks one device, and for the sender that
    // device is itself. Measured on a two-device stand: seven
    // `INBOUND from=<our own id>` at the source and `recovered=0` at the
    // sibling, for a snapshot the source reported sent. The plain path is no
    // better — the node short-circuits a self-addressed send into a local
    // delivery.
    //
    // The mailbox is the only path that knows an identity has several devices:
    // it seals one envelope per instance from the document we hold. So a device
    // sync is DEPOSIT-ONLY, deliberately against the usual "live leg first,
    // mailbox for what went unacknowledged" — the callers stash after every
    // send, and that deposit is the delivery. Until the direct path learns
    // instances, a live leg here would not be a faster copy; it would be a copy
    // handed to the wrong device.
    switch (sendRouteFor(
      identityAddress,
      dst,
      anonymous: anonymous,
      myNode: _nodeId.bytes,
    )) {
      case SendRoute.deviceSync:
        devLog(
          () =>
              'xVeil[send]: dst is our own identity — device sync by mailbox '
              'only (a live send resolves us, not our sibling)',
        );
        return Future<void>.value();
      case SendRoute.onion:
      case SendRoute.direct:
        break;
    }
    if (anonymous) {
      // Onion rendezvous send: the node resolves dst's rendezvous ad, builds a
      // circuit through relays, and seals an introduce — the recipient and the
      // network never see this node as the origin. The ONLY path taken for an
      // anonymous send: we never fall back to the clearnet _app.send, so the
      // sender's location can't leak even if the onion send can't complete. The
      // IPC send is fire-and-forget, so a circuit that can't be built yet does
      // NOT throw here — the message stays un-acked and the outbox retries it.
      // Proven end to end by test/native/onion_roundtrip_live_test.dart.
      return _diagnosticSend(
        () => _app.sendAnonymousAuthenticated(
          dstNodeId: dst.bytes,
          dstAppId: chatAppIdFor(dst),
          dstEndpointId: veilChatEndpointId,
          data: payload,
        ),
      );
    }
    return _diagnosticSend(
      () => _app.send(
        dstNodeId: dst.bytes,
        dstAppId: chatAppIdFor(dst),
        dstEndpointId: veilChatEndpointId,
        data: payload,
        boundedReliable: boundedReliable,
        retryViaRelay: retryViaRelay,
      ),
    );
  }

  @override
  Future<void> sendOnLocalLane(
    NodeId dst,
    Uint8List payload, {
    required int localLane,
    bool anonymous = false,
  }) {
    if (localLane < 0 || localLane > 3) {
      throw RangeError.range(localLane, 0, 3, 'localLane');
    }
    if (sendRouteFor(
          identityAddress,
          dst,
          anonymous: anonymous,
          myNode: _nodeId.bytes,
        ) ==
        SendRoute.deviceSync) {
      return Future<void>.value();
    }
    return _diagnosticSend(
      () => _app.sendOnLocalLane(
        dstNodeId: dst.bytes,
        dstAppId: chatAppIdFor(dst),
        dstEndpointId: veilChatEndpointId,
        data: payload,
        localLane: localLane,
        anonymous: anonymous,
      ),
    );
  }

  @override
  Future<void> sendRealtime(
    NodeId dst,
    Uint8List payload, {
    bool anonymous = false,
  }) {
    if (anonymous) {
      return _diagnosticSend(
        // Ordinary authored sends use the recoverable DATA credit budget.
        // Live control must not wait for a group/file cell holding that credit.
        // This is an IPC-only source choice; onion cells keep neutral headers.
        () => _realtimeApp.sendOnLocalLane(
          dstNodeId: dst.bytes,
          dstAppId: chatAppIdFor(dst),
          dstEndpointId: veilChatEndpointId,
          data: payload,
          localLane: 1,
          anonymous: true,
        ),
      );
    }
    // APP_RT_SEND uses the signaling source channel, separate from audio.
    // The old implementation merely called ordinary `send` on a separate IPC
    // connection: it avoided a local mutex but still entered route discovery,
    // so an accepted call answer could arrive minutes after the ring timeout.
    // A no-session error is intentional; call control retries through its
    // local outbox on the relay/P2P paths.
    return _diagnosticSend(
      () => _realtimeApp.sendRealtime(
        dstNodeId: dst.bytes,
        dstAppId: realtimeAppIdFor(dst),
        dstEndpointId: veilRealtimeEndpointId,
        data: payload,
      ),
    );
  }

  @override
  Future<void> sendRealtimeToDevice(
    NodeId identity,
    NodeId device,
    Uint8List payload,
  ) => _diagnosticSend(
    () => _realtimeApp.sendRealtime(
      dstNodeId: device.bytes,
      dstAppId: realtimeAppIdFor(identity),
      dstEndpointId: veilRealtimeEndpointId,
      data: payload,
    ),
  );

  @override
  Future<void> sendRelayRealtime(NodeId dst, Uint8List payload) {
    return _diagnosticSend(
      () => _realtimeApp.sendRelayRealtime(
        dstNodeId: dst.bytes,
        dstAppId: realtimeAppIdFor(dst),
        dstEndpointId: veilRealtimeEndpointId,
        data: payload,
      ),
    );
  }

  @override
  Future<void> sendWithReply(NodeId dst, Uint8List payload) {
    // Anonymous send that attaches a one-time reply block routed back to OUR
    // chat endpoint — the recipient answers (the delivery ACK) over the circuit
    // we already built, surfacing as a non-zero IncomingMessage.replyId, instead
    // of resolving + building a fresh circuit to us. No clearnet fallback (same
    // as the anonymous `send`); the reply block is one-shot, so unlinkable.
    return _diagnosticSend(
      () => _app.sendAnonymousAuthenticatedWithReply(
        dstNodeId: dst.bytes,
        dstAppId: chatAppIdFor(dst),
        dstEndpointId: veilChatEndpointId,
        replyEndpointId: veilChatEndpointId,
        data: payload,
      ),
    );
  }

  @override
  Future<void> sendReply(int replyId, Uint8List payload) =>
      _diagnosticSend(() => _app.sendReply(replyId: replyId, data: payload));

  /// Open a reliable, flow-controlled byte-stream to [dst]'s chat endpoint — the
  /// transport for any-size file transfer (Stage 6). Same app_id/endpoint as a
  /// message, so it lands on the peer's bound chat endpoint accept queue.
  @override
  Future<ReliableStream?> openStream(NodeId dst) async {
    // ANONYMOUS stream: onion-routed + congestion-controlled (veil-onion-stream),
    // so it reaches NAT'd/anonymous peers — unlike veil's DIRECT veil_stream
    // (which rides the wire AppOpen/AppData session machinery and only works to a
    // directly-reachable peer). On any failure return null → datagram fallback.
    try {
      final s = await _client.openAnonStream(
        dstNodeId: dst.bytes,
        dstAppId: streamAppIdFor(dst),
      );
      return _VeilAnonReliableStream(s);
    } catch (e) {
      devLog(
        () =>
            'xVeil[stream]: openAnonStream(${dst.short}) failed → '
            'datagram fallback: $e',
      );
      return null;
    }
  }

  @override
  Future<ReliableStream?> openP2PStream(NodeId dst) async {
    if (_ipcFailures.containsKey(LocalIpcLane.files)) return null;
    try {
      final s = await _p2pStreamApp.openStream(
        dstNodeId: dst.bytes,
        dstAppId: chatAppIdFor(dst),
        dstEndpointId: veilChatEndpointId,
      );
      return _VeilReliableStream(s);
    } catch (e) {
      if (e is VeilException && e.message.contains('connection stream capacity reached')) {
        _markIpcFailed(LocalIpcLane.files, 9);
      } else if (e is VeilException && e.isClosed) {
        _markIpcFailed(LocalIpcLane.files);
      }
      devLog(
        () =>
            'xVeil[stream-p2p]: openStream(${dst.short}) failed, '
            'falling back if possible: $e',
      );
      return null;
    }
  }

  /// Kick the native outbound circuit-pool open toward [dst] in the
  /// background so the next openStream/serve skips the cold-pool latency
  /// (first serve attempt after a restart died on the peer's 25 s manifest
  /// timeout while the pool was still opening). Best-effort: failures only
  /// mean the next stream pays the old cold-start price.
  @override
  Future<void> warmStreamPeer(NodeId dst) async {
    try {
      await _client.warmAnonStreamPeer(dstNodeId: dst.bytes);
    } catch (e) {
      devLog(() => 'xVeil[stream]: warmStreamPeer(${dst.short}) failed: $e');
    }
  }

  /// Accept the next inbound anonymous stream a peer opened to us, or null on
  /// [timeout] (so a server loop polls). The receive side of file streaming.
  ///
  /// Always [SenderProvenance.claimed], and that is the truthful answer rather
  /// than a placeholder: veil's anonymous stream hub derives the initiator from
  /// an onion cell, which is what anonymity means. `veil_stream_accept` carries
  /// a level; `veil_anon_stream_accept` has nothing to carry, because there is
  /// nothing to say. Stating it here keeps the caller from inheriting a trust
  /// level nobody established.
  @override
  Future<({ReliableStream stream, NodeId src, SenderProvenance provenance})?>
  acceptStream({Duration timeout = const Duration(seconds: 2)}) async {
    final r = await _acceptFileLane(() => _client.acceptAnonStream(timeout: timeout));
    if (r == null) return null;
    return (
      stream: _VeilAnonReliableStream(r.stream),
      src: NodeId(r.srcNodeId),
      provenance: SenderProvenance.claimed,
    );
  }

  /// The direct lane, where veil DOES know who opened the stream: a remote
  /// `APP_OPEN` is read off the authenticated OVL1 session it arrived on, never
  /// off the frame body. `veil_stream_accept` pre-seeds its out-param with the
  /// fail-closed value, so a native side that forgot to write it reads as
  /// [SenderProvenance.claimed] rather than as whatever the allocator left.
  @override
  Future<({ReliableStream stream, NodeId src, SenderProvenance provenance})?>
  acceptP2PStream({
    Duration timeout = const Duration(milliseconds: 250),
  }) async {
    // The device-scoped inbox first, and only glanced at. A sibling opens its
    // direct stream at THIS device's id — `chatAppIdFor(dst)` of the name it
    // addresses — which is the binding below, not the identity one. Only the
    // identity inbox was ever accepted from, so a sibling's open was taken by
    // the node and never answered: on the stand every pull of a file the other
    // device had sent waited out its manifest timeout, attempt after attempt.
    final sibling = _siblingApp;
    if (sibling != null) {
      final s = await _acceptFileLane(() => sibling.acceptStream(
        timeout: const Duration(milliseconds: 1),
      ));
      if (s != null) {
        return _acceptedP2P(s.stream, s.srcNodeId, s.provenance.wireByte);
      }
    }
    final r = await _acceptFileLane(() => _app.acceptStream(timeout: timeout));
    if (r == null) return null;
    return _acceptedP2P(r.stream, r.srcNodeId, r.provenance.wireByte);
  }

  Future<T> _acceptFileLane<T>(Future<T> Function() accept) async {
    if (_disposing || _ipcFailures.containsKey(LocalIpcLane.chat)) {
      throw const LocalIpcClosed(LocalIpcLane.files);
    }
    try {
      return await accept();
    } on VeilException catch (error) {
      if (!error.isClosed) rethrow;
      _markIpcFailed(LocalIpcLane.files);
      throw const LocalIpcClosed(LocalIpcLane.files);
    }
  }

  static ({ReliableStream stream, NodeId src, SenderProvenance provenance})
  _acceptedP2P(VeilStream stream, Uint8List src, int provenanceByte) => (
    stream: _VeilReliableStream(stream),
    src: NodeId(src),
    provenance: SenderProvenance.fromWire(provenanceByte),
  );

  /// What veil KNOWS about the sender of a live frame, carried the whole way
  /// (audit X/V-01).
  ///
  /// The node decides it where the claim turns into an identity — from the
  /// authenticated peer of the session the frame arrived on, never from
  /// anything the frame writes — and since veil `78d57520` it survives the last
  /// leg too: `VeilRecvCb` gained a `provenance` parameter beside the id it
  /// qualifies, so `veil_flutter`'s `IncomingMessage` carries it instead of
  /// dropping it one frame short of the app.
  ///
  /// Re-decoded through THIS app's [SenderProvenance.fromWire] rather than
  /// mapped enum-to-enum, so the two definitions are held to the same wire
  /// bytes and an unrecognised one fails closed on this side as well.
  static SenderProvenance _provenanceOf(IncomingMessage message) =>
      SenderProvenance.fromWire(message.provenance.wireByte);

  /// Test seam onto [_toInbound], the one place a delivery becomes an
  /// [InboundMessage] — and so the one place a field can be dropped on the
  /// way (the origin device, say) without anything else noticing.
  @visibleForTesting
  static InboundMessage debugToInbound(IncomingMessage message) =>
      _toInbound(message);

  static InboundMessage _toInbound(IncomingMessage message) => InboundMessage(
    src: NodeId(message.srcNodeId),
    payload: message.data,
    replyId: message.replyId,
    provenance: _provenanceOf(message),
    srcDevice: switch (message.srcDevice) {
      final device? => NodeId(device),
      null => null,
    },
  );

  /// Everything addressed to this device, by EITHER of its names.
  ///
  /// One lane, deliberately: a frame is the same frame whichever inbox it
  /// landed in, and the messaging layer above already decides what to do with
  /// it from its contents and its sender. Splitting them would push "which
  /// address was this sent to" into every caller, and not one of them has a
  /// use for the answer.
  @override
  Stream<InboundMessage> messages() {
    final identity = _receiveFrom(
      _app,
      InboundStreamFailure.identityRegistration,
    );
    final sibling = _siblingApp;
    if (sibling == null) return identity;
    return mergeInboundStreams(
      identity,
      _receiveFrom(sibling, InboundStreamFailure.siblingRegistration),
    );
  }

  @override
  Stream<InboundMessage> realtimeMessages() =>
      _receiveFrom(
        _realtimeApp,
        InboundStreamFailure.realtimeRegistration,
      ).map((message) {
        _debugRealtimeRxCount += 1;
        return message;
      });

  Stream<InboundMessage> _receiveFrom(
    AppHandle app,
    InboundStreamFailure failure,
  ) => observeNativeStream(
    () => _disposing ? const Stream.empty() : app.messages().map(_toInbound),
    retirement: _streamRetirement.stream,
    onRegistrationFailure: () =>
        diagnosticJournal.recordInboundStreamFailure(failure),
    onRegistered: () {
      if (!_disposing) diagnosticJournal.recordInboundStreamRegistered(failure);
    },
    onUnexpectedSourceClosed: () {
      if (_disposing) return;
      final closed = switch (failure) {
        InboundStreamFailure.identityRegistration =>
          InboundStreamFailure.identityClosed,
        InboundStreamFailure.siblingRegistration =>
          InboundStreamFailure.siblingClosed,
        InboundStreamFailure.realtimeRegistration =>
          InboundStreamFailure.realtimeClosed,
        _ => failure,
      };
      diagnosticJournal.recordInboundStreamFailure(closed);
      _markIpcFailed(
        switch (failure) {
          InboundStreamFailure.realtimeRegistration => LocalIpcLane.realtime,
          InboundStreamFailure.siblingRegistration => LocalIpcLane.sibling,
          _ => LocalIpcLane.chat,
        },
      );
    },
  );

  @override
  Stream<int> sessionCount() => observeOverlaySessionCount(
    changes: _openEvents,
    snapshot: () async {
      if (_disposing) throw StateError('transport is closing');
      return (await peers()).where((peer) => peer.isActive).length;
    },
    retirement: _streamRetirement.stream,
  );

  Stream<VeilEvent> _openEvents() =>
      _disposing ? const Stream.empty() : _client.events();

  Stream<VeilEvent> _observeEvents() => observeNativeStream(
    _openEvents,
    retirement: _streamRetirement.stream,
    onRegistrationFailure: _recordEventRegistrationFailure,
  );

  @override
  Stream<void> get overlaySessionAdmissions => _observeEvents()
      .where(
        (event) =>
            event.kind == VeilEventKind.sessionAdmitted &&
            event.payload.isEmpty,
      )
      .map((_) {});

  /// Empty, process-local checkpoint wake hints from this runtime. A malformed
  /// hint is ignored; a missed one is covered by the owner's periodic backstop.
  Stream<void> get peerAuthorizationChanges => _observeEvents()
      .where(
        (e) =>
            (e.kind == VeilEventKind.peerAuthorizationChanged ||
                e.kind == VeilEventKind.eventsLagged) &&
            e.payload.isEmpty,
      )
      .map((_) {});

  final _peerReads = <Future<List<PeerInfo>>>{};

  @override
  Future<List<PeerInfo>> peers() {
    if (_disposing) return Future.error(StateError('transport disposed'));
    if (_ipcFailures.containsKey(LocalIpcLane.chat)) {
      return Future.error(LocalIpcClosed(LocalIpcLane.chat, _ipcFailures[LocalIpcLane.chat]));
    }
    if (_peerReads.length >= 2) return _peerReads.last;
    late final Future<List<PeerInfo>> read;
    read = _readPeers(_client).whenComplete(() => _peerReads.remove(read));
    _peerReads.add(read);
    return read;
  }

  Future<bool> mailboxPeerAdmitted(NodeId peer) async =>
      !_disposing && (await _mailboxClient.peerPnetStatus(peer.bytes)).admitted;

  Future<List<PeerInfo>>? _mailboxPeerRead;
  final _mailboxReadClock = Stopwatch();

  Future<List<PeerInfo>> _mailboxSnapshot() async {
    // The local query budget replenishes at 10/s. Leave headroom for
    // other requests and coalesce concurrent checks while waiting.
    if (_mailboxReadClock.isRunning) {
      final wait = const Duration(milliseconds: 125) - _mailboxReadClock.elapsed;
      if (wait > Duration.zero) await Future<void>.delayed(wait);
    }
    if (_disposing) throw StateError('transport disposed');
    _mailboxReadClock..reset()..start();
    return _readPeers(_mailboxClient);
  }

  /// Chat sends can block on repeated route discovery during a partition.
  /// Share one in-flight check on the mailbox connection, with no cached
  /// decision once it completes.
  Future<List<PeerInfo>> mailboxPeers() {
    if (_disposing) return Future.error(StateError('transport disposed'));
    final failure = _ipcFailures[LocalIpcLane.mailbox];
    if (failure != null) {
      return Future.error(LocalIpcClosed(LocalIpcLane.mailbox, failure));
    }
    return _mailboxPeerRead ??= _mailboxSnapshot().whenComplete(() {
      _mailboxPeerRead = null;
    });
  }

  Future<List<PeerInfo>> _readPeers(VeilClient client) async {
    final raw = await client.peers();
    return raw.map((p) {
      final device = NodeId(p.nodeId);
      return PeerInfo(
        nodeId: device,
        state: _mapState(p.state),
        direction: _mapDir(p.direction),
        transport: embeddedMeshTransport?.call(device, p.transport) ?? p.transport,
        relayCapable: p.anonymityRelay,
      );
    }).toList(growable: false);
  }

  static PeerState _mapState(VeilPeerState s) => switch (s) {
    VeilPeerState.connecting => PeerState.connecting,
    VeilPeerState.active => PeerState.active,
    VeilPeerState.closed => PeerState.closed,
    VeilPeerState.unknown => PeerState.unknown,
  };

  static PeerDirection _mapDir(VeilPeerDirection d) => switch (d) {
    VeilPeerDirection.inbound => PeerDirection.inbound,
    VeilPeerDirection.outbound => PeerDirection.outbound,
    VeilPeerDirection.unknown => PeerDirection.unknown,
  };

  Future<void>? _disposal;

  @override
  Future<void> dispose() => _disposal ??= _dispose();

  Future<void> _dispose() async {
    _disposing = true;
    unawaited(_streamRetirement.close());
    for (final observer in _ipcObservers) { await observer.cancel(); }
    _ipcObservers.clear();
    unawaited(_ipcFailureChanges.close());
    unawaited(_networkAttachments.close());
    unawaited(_networkChangeStarts.close());
    _configuredControlChannels.clear();
    for (final pending in [
      ..._callControlSenders.values,
      ..._feedbackSenders.values,
    ]) {
      try {
        final sender = await pending;
        await runCleanupLegs('transport-sender', [
          ('endpoint', sender.app.close),
          ('client', sender.client.close),
        ]);
      } catch (_) {}
    }
    _callControlSenders.clear();
    _feedbackSenders.clear();
    // The worker owns a native handle until it returns; a UI deadline must
    // not permit closing that handle underneath an outstanding read.
    await Future.wait(_peerReads.map((read) => read.then<void>((_) {}, onError: (Object _, StackTrace _) {})).toList());
    final failure = await runCleanupLegs('transport', _connectionCleanup);
    if (failure != null) {
      Error.throwWithStackTrace(failure.error, failure.stack);
    }
  }
}

class VeilCapabilityEndpoint {
  VeilCapabilityEndpoint._(
    this._client,
    this._app,
    this.servicePublicKey, {
    this._closeClient = false,
  });

  final VeilClient _client;
  final AppHandle _app;
  final Uint8List servicePublicKey;
  final bool _closeClient;
  bool _closed = false;

  Uint8List get appId => Uint8List.fromList(_app.appId);
  int get endpointId => _app.endpointId;
  Stream<Uint8List> get messages =>
      _app.messages().map((message) => message.data);

  /// The daemon binds source app ids to their owning IPC connection. Sending
  /// through another client would be rejected as SPOOFED_SRC, so capability
  /// request/response traffic originates from this endpoint's own client.
  Future<void> sendAnonymous({
    required Uint8List servicePublicKey,
    required Uint8List targetAppId,
    required int targetEndpointId,
    required Uint8List data,
  }) => _client.sendToOnionServiceAnonymous(
    serviceIdentityVk: servicePublicKey,
    targetAppId: targetAppId,
    targetEndpointId: targetEndpointId,
    srcAppId: _app.appId,
    data: data,
  );

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _client.withdrawEphemeralOnionService(servicePublicKey);
    } finally {
      try {
        await _app.close();
      } finally {
        if (_closeClient) await _client.close();
      }
    }
  }
}

/// Adapts veil_flutter's [VeilStream] to the transport-agnostic [ReliableStream]
/// port, so the messaging layer drives bulk transfers without depending on
/// veil_flutter directly (and a fake pipe can stand in for tests).
class _VeilReliableStream implements ProgressiveReliableStream {
  _VeilReliableStream(this._s);
  final VeilStream _s;

  @override
  Future<void> write(Uint8List data) => _s.write(data);

  @override
  Future<void> writeWithProgress(
    Uint8List data, {
    required void Function(int) onProgress,
  }) => _s.write(data, onProgress: onProgress);

  @override
  Future<Uint8List> read({int maxBytes = 65536}) => _s.read(maxBytes: maxBytes);

  @override
  Future<void> close() => _s.close();

  @override
  Future<void> abort() => _s.close();
}

class _VeilAnonReliableStream
    implements
        ProgressiveReliableStream,
        ConnectionAwareReliableStream,
        NativeFlowControlledReliableStream {
  _VeilAnonReliableStream(this._s);
  final VeilAnonStream _s;
  @override
  bool get isConnected => _s.isConnected;
  @override
  Future<void> write(Uint8List data) => _s.write(data);
  @override
  Future<void> writeWithProgress(
    Uint8List data, {
    required void Function(int) onProgress,
  }) => _s.write(data, onProgress: onProgress);
  @override
  Future<Uint8List> read({int maxBytes = 65536}) => _s.read(maxBytes: maxBytes);
  @override
  // Send an explicit FIN before releasing the handle. Relying on handle-drop to
  // imply FIN is too racy for the pinned-circuit backend: the app can drop its
  // FFI handle before the driver has accepted the half-close, and the peer then
  // observes a reset instead of EOF under load.
  Future<void> close() async {
    try {
      await _s.finish();
    } finally {
      await _s.close();
    }
  }

  @override
  Future<void> abort() => _s.abort();
}
