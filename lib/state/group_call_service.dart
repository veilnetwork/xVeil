import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier, visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../core/diagnostic_journal.dart';
import '../core/elapsed_clock.dart';
import '../core/ids.dart';
import '../core/log.dart';
import '../data/transport/veil_flutter_transport.dart';
import '../domain/call_signal.dart';
import '../domain/group.dart';
import '../domain/group_call.dart';
import '../domain/group_policy.dart' show GroupState;
import 'application_clock_provider.dart';
import 'call_noise_suppression.dart';
import 'call_service.dart';
import 'call_slot.dart';
import 'incoming_call_policy.dart';
import 'group_service_providers.dart';
import 'p2p_policy_controller.dart';
import 'providers.dart';
import 'veil_group_call_media.dart';

const _uuid = Uuid();

const Duration _groupCallAdmissionTimeout = Duration(seconds: 5);
const Duration _groupCallSetupTimeout = Duration(seconds: 15);
const Duration _groupMediaStartTimeout = Duration(seconds: 30);
const Duration kGroupCallRingTimeout = Duration(seconds: 45);
const Duration kGroupCallHeartbeatInterval = Duration(seconds: 5);
const Duration kGroupCallLivenessTimeout = Duration(seconds: 20);

/// How long a live unmuted participant may stay silent before we treat our
/// inbound leg from them as black-holed and re-announce a JOIN so they
/// re-dial us (stale-rendezvous media circuit repair).
const Duration kGroupCallMediaRepairSilence = Duration(seconds: 10);

/// Once pictures have arrived, a full missed heartbeat without another
/// frame warrants a targeted repair. Cold starts retain their longer grace.
const Duration kGroupCallVideoStall = kGroupCallHeartbeatInterval;

/// Floor between two repair JOIN re-announces so a genuinely unreachable
/// peer cannot make us spam the room.
const Duration kGroupCallMediaRepairMinInterval = Duration(seconds: 15);
const Duration kGroupCallReannounceInterval = Duration(seconds: 60);
const Duration kGroupCallTombstoneTtl = Duration(minutes: 3);

/// How long after the last received `announce` a room still counts as ongoing
/// for the passive "group call in progress" banner. Joined members re-announce
/// every [kGroupCallReannounceInterval]; 2.5 minutes tolerates one lost
/// announce plus delivery jitter before the banner honestly disappears.
const Duration kGroupCallRoomTtl = Duration(seconds: 150);

/// A group room known to be ongoing from its periodic `announce` frames —
/// the state behind the chat-header "join the call" banner. Purely passive:
/// holding one of these neither rings nor joins.
class ActiveGroupRoom {
  const ActiveGroupRoom({
    required this.groupId,
    this.channelId,
    this.channelEpoch,
    required this.callId,
    required this.initiator,
    required this.membershipEpoch,
    required this.media,
    required this.lastAnnounceAt,
    // This timestamp is used only for local room expiry.
    required this.receivedElapsed,
    required this.mediaPosition,
  });

  final NodeId groupId;
  final NodeId? channelId;
  final int? channelEpoch;
  final String callId;
  final NodeId initiator;
  final int membershipEpoch;
  final CallMedia media;
  final DateTime lastAnnounceAt;
  final DateTime receivedElapsed;
  final GroupCallPosition mediaPosition;
}

typedef _RoomMember = (NodeId, NodeId?, String, NodeId);

typedef _RoomMemberTimes = ({
  GroupCallPosition? presence,
  GroupCallPosition? leave,
  DateTime receivedAt,
});

/// Local capture failure belongs to a room, including its group/channel scope.
/// It does not contain a driver error or any caller presentation metadata.
class GroupCallCameraFailure {
  const GroupCallCameraFailure({
    required this.groupId,
    required this.channelId,
    required this.callId,
  });

  final NodeId groupId;
  final NodeId? channelId;
  final String callId;

  bool belongsTo(GroupCall call) =>
      groupId == call.groupId &&
      channelId == call.channelId &&
      callId == call.callId;
}

/// Native/media-plane boundary for an N-party room. The control FSM is useful
/// and fully testable independently, while the production implementation owns
/// one capture/mixer and a membership-synchronized set of peer channels.
abstract class GroupCallMediaController {
  Future<bool> start(GroupCall call);
  Future<void> update(GroupCall call);
  Future<void> retryMissingPeers(GroupCall call) async {}
  Future<void> stop();
  Future<void> setMicMuted(bool muted) async {}
  Future<void> setCameraEnabled(bool enabled) async {}
  bool get startedWithoutCamera => false;
  Stream<GroupCallCameraFailure> get cameraUnavailable =>
      const Stream<GroupCallCameraFailure>.empty();

  /// Remember the camera choice while the screen owns the source, without
  /// starting/stopping capture or interrupting the active screen projection.
  void updateCameraIntent(bool enabled) {}
  Future<bool> setVideoEnabled(bool enabled) async => false;
  Future<bool> setScreenShareEnabled(bool enabled) async => false;
  Future<List<CallMediaDevice>> listScreens() async => const [];
  Future<bool> selectScreen(String id) async => false;
  bool get screenCaptureAccessGranted => true;
  bool get screenCaptureConsentDeclined => false;
  bool requestScreenCaptureAccess() => true;
  Stream<void> get screenShareStopped => const Stream<void>.empty();
  // A local open retry owns missing channels. A remote repair can only
  // help after the local receiver has had time to observe the new stream.
  bool canRequestMediaRepair(NodeId peer) => true;
  // Receive activity uses the same process-local elapsed clock as the FSM.
  DateTime? lastMediaRxAt(NodeId peer) => null;
  bool get supportsAudioReceiveStats => false;
  DateTime? lastAudioRxAt(NodeId peer) => null;
  bool get supportsVideoReceiveStats => false;
  DateTime? lastVideoRxAt(NodeId peer) => null;
  bool get videoSendingPaused => false;

  /// Repair the route toward [peer] or drop it so the next roster sync
  /// dials a fresh one. A repeated JOIN may signal a restarted session
  /// or a one-way outage while the reverse media stream is still live.
  Future<void> invalidatePeerChannel(NodeId peer) async {}
}

class GroupCallService {
  GroupCallService(
    this._groups, {
    GroupCallMediaController? media,
    CallSlot? callSlot,
    this.incomingPolicy,
    DateTime Function()? now,
    DateTime Function()? elapsedNow,
    bool Function()? otherCallBusy,
    Duration heartbeatInterval = kGroupCallHeartbeatInterval,
    Duration reannounceInterval = kGroupCallReannounceInterval,
    List<Duration> channelEpochReannounceDelays = const [
      Duration(seconds: 2),
      Duration(seconds: 5),
      Duration(seconds: 10),
    ],
  }) : // Named public `media:` parameter intentionally initializes private field.
       // ignore: prefer_initializing_formals
       _media = media,
       // ignore: prefer_initializing_formals
       _callSlot = callSlot,
       _now = now ?? DateTime.now,
       _elapsedNow = elapsedNow ?? now ?? startElapsedClock(),
       _otherCallBusy = otherCallBusy ?? (() => false),
       // ignore: prefer_initializing_formals
       _heartbeatInterval = heartbeatInterval,
       // ignore: prefer_initializing_formals
       _reannounceInterval = reannounceInterval,
       _channelEpochReannounceDelays = List.unmodifiable(
         channelEpochReannounceDelays,
       );

  final IncomingCallPolicy? incomingPolicy;
  final GroupService _groups;
  final GroupCallMediaController? _media;
  final CallSlot? _callSlot;
  final DateTime Function() _now;
  // Shared with the media controller; never used for signed timestamps.
  final DateTime Function() _elapsedNow;
  final _participantSeenElapsed = <String, DateTime>{};
  final bool Function() _otherCallBusy;
  final Duration _heartbeatInterval;
  final Duration _reannounceInterval;
  final List<Duration> _channelEpochReannounceDelays;
  final StreamController<GroupCall?> _changes = StreamController.broadcast();

  StreamSubscription<GroupCallSignal>? _subscription;
  StreamSubscription<void>? _screenShareStoppedSubscription;
  StreamSubscription<GroupCallCameraFailure>? _cameraUnavailableSubscription;
  int _cameraOperationEpoch = 0;
  int _mediaRevision = 0;
  int _callAttemptEpoch = 0;
  Completer<GroupCallSignal?>? _pendingSetup;
  int _membershipCheckEpoch = 0;
  ({GroupCallSignal signal, DateTime receivedAt})? _pendingRoomSwitch;
  Timer? _ringTimer;
  Timer? _heartbeatTimer;
  Timer? _reannounceTimer;
  final _audioRepairAt = <String, DateTime>{};
  final Map<String, DateTime> _audioExpectedSince = {};
  final _videoExpectedSince = <String, DateTime>{};
  final _videoRepairAt = <String, DateTime>{};
  final _incomingMediaRepairAt = <String, DateTime>{};
  final List<Timer> _channelEpochReannounceTimers = [];
  GroupCall? _current;
  bool _started = false;

  /// Recently terminal room ids, RAM-only and slightly longer than the
  /// two-minute durable call-frame TTL. An admin `end` and an older periodic
  /// `announce` can traverse different relays and arrive out of order; without
  /// this guard the delayed announce rings the already-ended room again.
  /// Holds only rooms that are OVER (admin end / we lost membership) — a
  /// decline or missed ring must not bury a room that is still going.
  final Map<String, DateTime> _endedCallTombstones = <String, DateTime>{};

  /// Call ids that already had their one full-screen ring on this device
  /// (declined, missed, or left). Later announces refresh the passive room
  /// banner but never ring again — re-ringing every tombstone expiry was the
  /// old behavior and it reads as harassment, not as an invitation.
  final Set<String> _ringSuppressedCallIds = <String>{};

  // Signed positions order announcements and departures from one member.
  // Keep the record across packet reordering, even before a room is visible.
  static const _roomMemberHistoryLimit = 2048;
  final _roomMemberTimes = <_RoomMember, _RoomMemberTimes>{};

  /// Ongoing rooms learned from periodic announces, keyed by group hex —
  /// feeds the chat-header "group call in progress" banner. Purely passive.
  final Map<String, ActiveGroupRoom> _knownRooms = <String, ActiveGroupRoom>{};

  /// Bumped whenever [_knownRooms] changes so banner widgets can listen
  /// without the service pushing full call snapshots at them.
  final ValueNotifier<int> roomsRevision = ValueNotifier<int>(0);

  GroupCall? get current => _current;
  GroupCallMediaController? get mediaController => _media;
  Stream<GroupCall?> get changes => _changes.stream;

  void start() {
    if (_started) return;
    _started = true;
    _groups.changes.addListener(_onGroupChanged);
    _subscription = _groups.groupCallIncoming.listen(
      (signal) => unawaited(_onSignal(signal)),
    );
    _screenShareStoppedSubscription = _media?.screenShareStopped.listen((_) {
      if (_current?.screenOn == true) {
        unawaited(_setScreenShareEnabled(false, observedStop: true));
      }
    });
    _cameraUnavailableSubscription = _media?.cameraUnavailable.listen((
      failure,
    ) {
      final call = _current;
      if (_disposed ||
          call == null ||
          !call.isLive ||
          !call.cameraOn ||
          !failure.belongsTo(call) ||
          !_media.startedWithoutCamera) {
        return;
      }
      ++_cameraOperationEpoch;
      _media.updateCameraIntent(false);
      _set(call.copyWith(cameraOn: false));
      unawaited(_announceMedia());
    });
  }

  void _onGroupChanged() {
    unawaited(
      _reconcileMembership().catchError((Object error) {
        devLog(
          () =>
              'xVeil[group-call]: membership check failed (${error.runtimeType})',
        );
      }),
    );
  }

  /// The call this pass was about, as it stands NOW — or null if it is no
  /// longer the one to publish against.
  ///
  /// Every pass in here starts by taking `_current` into a local, then awaits
  /// the group state, an admission read or a broadcast. What comes back is a
  /// decision about the call as it was; publishing it as `was.copyWith(...)`
  /// writes back the WHOLE snapshot, so anything the person changed while the
  /// awaits ran — a mic toggled, a camera turned on, a peer joined — is
  /// silently undone, and an ended call can be put back on screen as live
  /// (report14 X14-M7).
  ///
  /// Matching the id is not enough on its own: it says the room is the same
  /// room, not that the snapshot is still the truth about it. So the caller
  /// takes the CURRENT one from here and merges only the fields it owns.
  GroupCall? _stillCurrent(GroupCall was, int attempt) =>
      attempt == _callAttemptEpoch && _stillOn(was) ? _current : null;

  Future<void> _reconcileMembership() async {
    final call = _current;
    if (call == null || !call.isLive) return;
    final attempt = _callAttemptEpoch;
    final check = ++_membershipCheckEpoch;
    final admission = await _groups.currentVoiceChannelAdmission(
      call.groupId,
      call.channelId,
    );
    if (check != _membershipCheckEpoch) return;
    final live = _stillCurrent(call, attempt);
    if (live == null) return;
    if (admission == null || !admission.recipients.contains(_groups.selfId)) {
      _end(CallEndReason.error, roomOver: true);
      return;
    }
    final participants = Map<String, GroupCallParticipant>.from(
      live.participants,
    );
    participants.removeWhere(
      (_, participant) => !admission.recipients.contains(participant.nodeId),
    );
    final epochChanged = admission.membershipEpoch != live.membershipEpoch;
    final channelEpochChanged = admission.channelEpoch != live.channelEpoch;
    if (participants.length != live.participants.length ||
        epochChanged ||
        channelEpochChanged) {
      _set(
        live.copyWith(
          membershipEpoch: admission.membershipEpoch,
          channelEpoch: admission.channelEpoch,
          participants: participants,
        ),
      );
      await _syncMedia();
      if (check != _membershipCheckEpoch ||
          _stillCurrent(live, attempt) == null) {
        return;
      }
      if ((epochChanged || channelEpochChanged) &&
          live.isJoined(_groups.selfId)) {
        if (channelEpochChanged) {
          _scheduleChannelEpochReannounces(live.callId, admission.channelEpoch);
        }
        await _reannounce();
      }
    }
  }

  Future<GroupVoiceAdmission?> _tryReadCallAdmission(
    NodeId groupId,
    NodeId? channelId,
  ) async {
    try {
      return await _groups
          .currentVoiceChannelAdmission(groupId, channelId)
          .timeout(_groupCallAdmissionTimeout);
    } catch (error) {
      if (error is TimeoutException && !_disposed) {
        diagnosticJournal.record(
          DiagnosticEvent.groupCallAdmissionTimeout,
          values: {
            DiagnosticMetric.durationMs:
                error.duration?.inMilliseconds ??
                _groupCallAdmissionTimeout.inMilliseconds,
          },
        );
      }
      devLog(
        () => 'xVeil[group-call]: admission read failed (${error.runtimeType})',
      );
      return null;
    }
  }

  bool get _canStartCall =>
      !_disposed &&
      !(_current?.isLive ?? false) &&
      !_otherCallBusy() &&
      _callSlot?.owner == null;

  Future<bool> startCall(
    NodeId groupId,
    CallMedia media, {
    NodeId? channelId,
  }) async {
    if (media.isEmpty || !_canStartCall) return false;
    final attempt = _callAttemptEpoch;
    final admission = await _tryReadCallAdmission(groupId, channelId);
    if (attempt != _callAttemptEpoch ||
        admission == null ||
        !admission.recipients.contains(_groups.selfId) ||
        !_canStartCall ||
        !_takeSlot()) {
      return false;
    }
    final now = _now();
    final call = GroupCall(
      groupId: groupId,
      channelId: channelId,
      channelEpoch: admission.channelEpoch,
      callId: _uuid.v4(),
      initiator: _groups.selfId,
      membershipEpoch: admission.membershipEpoch,
      media: media,
      status: GroupCallStatus.connecting,
      startedAt: now,
      joinedAt: now,
      micOn: media.audio,
      cameraOn: media.video && !media.screen,
      screenOn: media.screen,
      participants: {
        _groups.selfId.hex: GroupCallParticipant(
          nodeId: _groups.selfId,
          media: media,
          joinedAt: now,
          lastSeenAt: now,
        ),
      },
    );
    _set(call);
    return _connect(call, GroupCallSignalType.announce);
  }

  Future<bool> join() async {
    final call = _current;
    if (call == null ||
        !call.isLive ||
        call.status != GroupCallStatus.ringing ||
        _otherCallBusy()) {
      return false;
    }
    final attempt = _callAttemptEpoch;
    final admission = await _tryReadCallAdmission(call.groupId, call.channelId);
    final ringing = _current;
    if (attempt != _callAttemptEpoch ||
        !_stillOn(call) ||
        ringing == null ||
        ringing.status != GroupCallStatus.ringing) {
      return false;
    }
    if (admission == null) {
      // TRANSIENT unavailability: the group snapshot or the (possibly
      // rotated) channel admission simply has not arrived yet — announces
      // and control frames ride the relay and can lag the ring by tens of
      // seconds. Ending the room here turned every eager join into
      // "join → ended" on the live stand (2026-07-24). Keep ringing so a
      // retry (user tap, hook, or the next announce) can succeed.
      devLog(
        () => 'xVeil[group-call]: join deferred while admission is unavailable',
      );
      return false;
    }
    if (!admission.recipients.contains(_groups.selfId)) {
      // AUTHORITATIVE exclusion: the admission is present and we are not in
      // it — kicked or channel membership revoked. This one is final.
      _end(CallEndReason.error, roomOver: true);
      return false;
    }
    final now = _now();
    final participants =
        Map<String, GroupCallParticipant>.from(ringing.participants)
          ..[_groups.selfId.hex] = GroupCallParticipant(
            nodeId: _groups.selfId,
            media: ringing.media,
            joinedAt: now,
            lastSeenAt: now,
          );
    final joined = ringing.copyWith(
      membershipEpoch: admission.membershipEpoch,
      channelEpoch: admission.channelEpoch,
      status: GroupCallStatus.connecting,
      joinedAt: now,
      participants: participants,
    );
    _set(joined);
    _cancelRingTimer();
    return _connect(joined, GroupCallSignalType.join);
  }

  Future<bool> _connect(GroupCall call, GroupCallSignalType type) async {
    final attempt = _callAttemptEpoch;
    final pending = Completer<GroupCallSignal?>();
    _pendingSetup = pending;
    bool current() => _stillCurrent(call, attempt) != null;
    GroupCallSignal? sent;
    var timedOut = false;
    try {
      sent = await Future.any<GroupCallSignal?>([
        _groups.broadcastGroupCallSignal(
          call.groupId,
          channelId: call.channelId,
          callId: call.callId,
          type: type,
          media: call.media,
          canPublish: current,
        ),
        pending.future,
      ]).timeout(_groupCallSetupTimeout);
    } catch (error) {
      timedOut = error is TimeoutException;
      devLog(
        () => 'xVeil[group-call]: ${type.name} failed (${error.runtimeType})',
      );
    } finally {
      if (identical(_pendingSetup, pending)) _pendingSetup = null;
    }
    // The room ID can be reused by an immediate rejoin after leaving.
    if (!current()) return false;
    if (sent == null) {
      if (timedOut) {
        diagnosticJournal.record(
          DiagnosticEvent.groupCallSetupTimeout,
          values: {
            DiagnosticMetric.code: type.index,
            DiagnosticMetric.durationMs: _groupCallSetupTimeout.inMilliseconds,
          },
        );
      }
      _end(CallEndReason.error, roomOver: type == GroupCallSignalType.announce);
      if (timedOut) _sendLeave(call, CallEndReason.error);
      return false;
    }
    _startTimers();
    unawaited(_startMedia(call.callId));
    return true;
  }

  Future<void> decline() async {
    final call = _current;
    if (call == null || call.status != GroupCallStatus.ringing) return;
    // Declining is local-only. Broadcasting it would disclose a recipient's
    // choice to the whole group while adding no room state. The room keeps
    // going without us — the banner still offers a way in.
    _end(CallEndReason.declined);
  }

  /// Join an ongoing room from the passive banner: a declined or missed ring,
  /// or re-joining after leave. Adopts the announced room as a local ringing
  /// call, then runs the ordinary join path.
  Future<bool> joinRoom(NodeId groupId, {NodeId? channelId}) async {
    final current = _current;
    if (current != null && current.isLive) return false;
    if (_otherCallBusy()) return false;
    final room = activeRoomFor(groupId, channelId: channelId);
    if (room == null) return false;
    if (!_takeSlot()) return false;
    _suppressRing(room.callId);
    final at = room.lastAnnounceAt;
    _set(
      GroupCall(
        groupId: room.groupId,
        channelId: room.channelId,
        channelEpoch: room.channelEpoch,
        callId: room.callId,
        initiator: room.initiator,
        membershipEpoch: room.membershipEpoch,
        media: room.media,
        status: GroupCallStatus.ringing,
        startedAt: at,
        micOn: room.media.audio,
        cameraOn: room.media.video && !room.media.screen,
        screenOn: room.media.screen,
        participants: {
          room.initiator.hex: GroupCallParticipant(
            nodeId: room.initiator,
            media: room.media,
            joinedAt: at,
            lastSeenAt: _now(),
            mediaPosition: room.mediaPosition,
          ),
        },
      ),
    );
    _armRingTimer();
    return join();
  }

  Future<void> leave() async {
    final call = _current;
    if (call == null || !call.isLive) return;
    _leave(call, CallEndReason.hangup);
  }

  void _leave(GroupCall call, CallEndReason reason) {
    // Local teardown never waits on the network: the leave broadcast is a
    // durable enqueue PER MEMBER, so awaiting it held the UI "in call" for
    // seconds (same class as the 1:1 hangup fix). A lost leave only costs the
    // peers one liveness timeout before they drop us.
    _end(reason);
    _sendLeave(call, reason);
  }

  void _sendLeave(GroupCall call, CallEndReason reason) {
    if (call.isJoined(_groups.selfId)) {
      Future<GroupCallSignal?>.sync(
        () => _groups.broadcastGroupCallSignal(
          call.groupId,
          channelId: call.channelId,
          callId: call.callId,
          type: GroupCallSignalType.leave,
          reason: reason,
        ),
      ).ignore();
    }
  }

  Future<bool> endForEveryone() async {
    final call = _current;
    if (call == null || !call.isLive) return false;
    // The permission gate stays synchronous-local (group state read); the
    // room-wide end broadcast rides in the background like every other
    // teardown signal — an admin's hangup must clear the UI instantly.
    final state = await _groups.stateOf(call.groupId);
    final role = state?.roleOf(_groups.selfId);
    if (role == null || role.rank < GroupRole.admin.rank) return false;
    // The permission was checked for THIS call; ending whatever is current
    // instead would end a room this answer says nothing about.
    if (!_stillOn(call)) return false;
    unawaited(
      _groups.broadcastGroupCallSignal(
        call.groupId,
        channelId: call.channelId,
        callId: call.callId,
        type: GroupCallSignalType.end,
        reason: CallEndReason.hangup,
      ),
    );
    _end(CallEndReason.hangup, roomOver: true);
    return true;
  }

  Future<void> setMicEnabled(bool enabled) async {
    final call = _current;
    if (call == null || !call.isLive || call.micOn == enabled) return;
    _set(call.copyWith(micOn: enabled));
    await _media?.setMicMuted(!enabled);
    await _announceMedia();
  }

  Future<void> setCameraEnabled(bool enabled) async {
    final call = _current;
    if (call == null || !call.isLive) return;
    if (call.media.video && call.cameraOn == enabled) return;
    final operation = ++_cameraOperationEpoch;
    if (!call.media.video) {
      if (!enabled) {
        _media?.updateCameraIntent(false);
        return;
      }
      final ready = await _media?.setVideoEnabled(true) ?? false;
      if (!ready || !_stillOn(call) || operation != _cameraOperationEpoch) {
        return;
      }
      final current = _current!;
      _set(
        current.copyWith(
          media: current.media.copyWith(video: true),
          cameraOn: true,
        ),
      );
      _media?.updateCameraIntent(true);
      await _applyCameraIntent(call, true, operation);
      if (!_stillOn(call)) return;
      await _announceMedia();
      return;
    }
    _set(call.copyWith(cameraOn: enabled));
    _media?.updateCameraIntent(enabled);
    if (!call.screenOn) await _applyCameraIntent(call, enabled, operation);
    if (!_stillOn(call)) return;
    await _announceMedia();
  }

  Future<void> _applyCameraIntent(
    GroupCall call,
    bool enabled,
    int operation,
  ) async {
    var failed = false;
    try {
      await _media?.setCameraEnabled(enabled);
      failed = enabled && _media?.startedWithoutCamera == true;
    } catch (_) {
      failed = enabled;
    }
    if (!failed || !_stillOn(call) || operation != _cameraOperationEpoch) {
      return;
    }
    _media?.updateCameraIntent(false);
    _set(_current!.copyWith(cameraOn: false));
  }

  Future<void> setScreenShareEnabled(bool enabled) =>
      _setScreenShareEnabled(enabled);

  Future<void> _setScreenShareEnabled(
    bool enabled, {
    bool observedStop = false,
  }) async {
    final call = _current;
    if (call == null ||
        !call.isLive ||
        !call.media.video ||
        call.screenOn == enabled) {
      return;
    }
    final changed = await _media?.setScreenShareEnabled(enabled) ?? false;
    // Validate the room BEFORE another capture command, not only before state
    // publication. A late source stop cannot enable a camera in a retired or
    // replacement room. A refused stop must not claim a completed transition.
    // An OS stop is independent evidence that sharing ended. A redundant
    // cleanup refusal must not hide it; a refused manual stop proves nothing.
    if ((!changed && !observedStop) || !_stillOn(call)) return;
    final current = _current!;
    _set(current.copyWith(screenOn: enabled));
    if (!enabled && current.cameraOn) {
      // Camera intent can change while the source stop is awaiting the OS.
      await _applyCameraIntent(call, true, ++_cameraOperationEpoch);
      if (!_stillOn(call)) return;
    }
    await _announceMedia();
  }

  Future<List<CallMediaDevice>> listScreens() =>
      _media?.listScreens() ?? Future.value(const []);

  Future<bool> selectScreen(String id) async {
    final call = _current;
    if (call == null || !call.isLive) return false;
    return await _media?.selectScreen(id) ?? false;
  }

  bool get screenCaptureConsentDeclined =>
      _media?.screenCaptureConsentDeclined ?? false;

  bool get screenCaptureAccessGranted =>
      _media?.screenCaptureAccessGranted ?? true;

  bool requestScreenCaptureAccess() =>
      _media?.requestScreenCaptureAccess() ?? true;

  // A later track announcement supersedes pending copies on every path.
  // Merely comparing the flags would revive an old mute after two toggles.
  bool Function() _mediaCurrent(GroupCall call, CallMedia media) {
    final attempt = _callAttemptEpoch;
    final revision = _mediaRevision;
    return () {
      final current = _stillCurrent(call, attempt);
      if (revision != _mediaRevision ||
          current == null ||
          !current.isJoined(_groups.selfId)) {
        return false;
      }
      final capture = _localMedia(current);
      return capture.audio == media.audio &&
          capture.video == media.video &&
          capture.screen == media.screen;
    };
  }

  Future<void> _announceMedia() async {
    var call = _current;
    if (call == null || !call.isLive || !call.isJoined(_groups.selfId)) return;
    final media = _localMedia(call);
    _mediaRevision++;
    final current = _mediaCurrent(call, media);
    final now = _now();
    final participants = Map<String, GroupCallParticipant>.from(
      call.participants,
    );
    final self = participants[_groups.selfId.hex];
    if (self != null) {
      participants[_groups.selfId.hex] = self.copyWith(
        media: media,
        lastSeenAt: now,
      );
      call = call.copyWith(participants: participants);
      _set(call);
    }
    await _groups.broadcastGroupCallSignal(
      call.groupId,
      channelId: call.channelId,
      callId: call.callId,
      type: GroupCallSignalType.renegotiate,
      media: media,
      canPublish: current,
    );
  }

  Future<void> _onSignal(GroupCallSignal signal) async {
    if (_disposed) return;
    if (signal.type == GroupCallSignalType.end) {
      await _onRoomEnd(signal);
      return;
    }
    if (!_acceptMemberSignal(signal)) return;
    if (signal.type == GroupCallSignalType.leave) {
      _onLeave(signal);
      return;
    }
    if (signal.type == GroupCallSignalType.announce) {
      await _onAnnounce(signal);
      return;
    }
    final call = _current;
    if (call == null ||
        !call.isLive ||
        call.groupId != signal.groupId ||
        call.channelId != signal.channelId ||
        call.callId != signal.callId) {
      return;
    }
    switch (signal.type) {
      case GroupCallSignalType.join:
        final rejoined = call.participants.containsKey(signal.author.hex);
        _touchParticipant(signal, joinedIfMissing: true);
        if (rejoined) {
          // The peer restarted its media session (leave/crash/app restart);
          // the channel we opened toward its previous session is dead.
          await _media?.invalidatePeerChannel(signal.author);
        }
        await _syncMedia();
      case GroupCallSignalType.repairAudio:
      case GroupCallSignalType.repairVideo:
        final capture = _localMedia(call);
        final now = _elapsedNow();
        // Both streams share a channel, so throttle resets together.
        final sending = signal.type == GroupCallSignalType.repairAudio
            ? capture.audio
            : capture.video || capture.screen;
        final previous = _incomingMediaRepairAt[signal.author.hex];
        if (call.status == GroupCallStatus.active &&
            call.isJoined(_groups.selfId) &&
            call.participants.containsKey(signal.author.hex) &&
            sending &&
            (previous == null ||
                now.difference(previous) >= kGroupCallMediaRepairMinInterval)) {
          _incomingMediaRepairAt[signal.author.hex] = now;
          await _media?.invalidatePeerChannel(signal.author);
          if (_stillOn(call)) await _syncMedia();
        }
      case GroupCallSignalType.heartbeat:
        final previous = call.participants[signal.author.hex]?.media;
        _touchParticipant(signal, joinedIfMissing: false);
        final actual = _current?.participants[signal.author.hex]?.media;
        if (previous != null &&
            actual != null &&
            (previous.audio != actual.audio ||
                previous.video != actual.video ||
                previous.screen != actual.screen)) {
          await _syncMedia();
        }
      case GroupCallSignalType.renegotiate:
        _touchParticipant(signal, joinedIfMissing: false);
        await _syncMedia();
      case GroupCallSignalType.busy:
        // Busy is per-recipient feedback, not a room-wide terminal event.
        break;
      case GroupCallSignalType.announce:
      case GroupCallSignalType.end:
      case GroupCallSignalType.leave:
      case GroupCallSignalType.freshnessCheck:
      case GroupCallSignalType.freshnessConfirmed:
      case GroupCallSignalType.unknown:
        break;
    }
  }

  _RoomMember _memberOf(GroupCallSignal signal) => (
    signal.groupId,
    signal.channelId,
    signal.callId,
    signal.author,
  );

  _RoomMemberTimes? _memberTimes(_RoomMember member, DateTime now) {
    final times = _roomMemberTimes[member];
    if (times != null &&
        now.difference(times.receivedAt) <= kGroupCallTombstoneTtl) {
      return times;
    }
    _roomMemberTimes.remove(member);
    return null;
  }

  bool _predatesMemberDeparture(GroupCallSignal signal) {
    final leave = _memberTimes(_memberOf(signal), _elapsedNow())?.leave;
    return leave != null && signal.position.compareTo(leave) <= 0;
  }

  bool _acceptMemberSignal(GroupCallSignal signal) {
    final now = _elapsedNow();
    final member = _memberOf(signal);
    final previous = _memberTimes(member, now);
    final presence = previous?.presence;
    final leave = previous?.leave;
    final leaving = signal.type == GroupCallSignalType.leave;
    final stamp = signal.position;
    if (!leaving) {
      if (leave != null && stamp.compareTo(leave) <= 0) return false;
      if (signal.type != GroupCallSignalType.announce &&
          signal.type != GroupCallSignalType.join) {
        return true;
      }
    }
    final previousPosition = leaving ? leave : presence;
    final advanced =
        previousPosition == null || stamp.compareTo(previousPosition) > 0;
    if (advanced) {
      _roomMemberTimes.remove(member);
      _roomMemberTimes[member] = (
        presence: leaving ? presence : stamp,
        leave: leaving ? stamp : leave,
        receivedAt: now,
      );
      while (_roomMemberTimes.length > _roomMemberHistoryLimit) {
        _roomMemberTimes.remove(_roomMemberTimes.keys.first);
      }
    }
    return !leaving ||
        (advanced && (presence == null || stamp.compareTo(presence) >= 0));
  }

  void _onLeave(GroupCallSignal signal) {
    final room = _knownRooms[_roomKey(signal.groupId, signal.channelId)];
    if (room?.initiator == signal.author) {
      _forgetRoom(signal.groupId, signal.channelId, signal.callId);
    }
    final call = _current;
    if (call == null ||
        !call.isLive ||
        call.groupId != signal.groupId ||
        call.channelId != signal.channelId ||
        call.callId != signal.callId ||
        !call.participants.containsKey(signal.author.hex)) {
      return;
    }

    final participants = Map<String, GroupCallParticipant>.from(
      call.participants,
    )..remove(signal.author.hex);
    _audioRepairAt.remove(signal.author.hex);
    _audioExpectedSince.remove(signal.author.hex);
    _videoExpectedSince.remove(signal.author.hex);
    _videoRepairAt.remove(signal.author.hex);
    if (call.status == GroupCallStatus.ringing && participants.isEmpty) {
      // Other participants may still announce this room, so withdraw this
      // ring and leave any later passive invitation available.
      _end(CallEndReason.cancelled);
      return;
    }
    _set(call.copyWith(participants: participants));
    unawaited(_syncMedia());
  }

  Future<void> _onAnnounce(GroupCallSignal signal) async {
    if (_isEndedCall(signal.groupId, signal.callId)) return;
    if (incomingPolicy != null && incomingPolicy!.value == null) {
      await incomingPolicy!.ready;
      if (_disposed || _isEndedCall(signal.groupId, signal.callId) ||
          _predatesMemberDeparture(signal)) {
        return;
      }
    }
    final suppressed = !_allowsGroupRing || _ringSuppressedCallIds.contains(signal.callId);
    final pending = _pendingRoomSwitch;
    if (pending != null) {
      final selected = pending.signal;
      if (selected.groupId != signal.groupId ||
          selected.channelId != signal.channelId) {
        _recordRoom(signal);
        return;
      }
      final order = signal.callId.compareTo(selected.callId);
      if (!suppressed &&
          (order < 0 ||
              (order == 0 &&
                  signal.author == selected.author &&
                  signal.position.compareTo(selected.position) >= 0) ||
              _isEndedCall(selected.groupId, selected.callId) ||
              _predatesMemberDeparture(selected) ||
              _elapsedNow().difference(pending.receivedAt) >=
                  kGroupCallRingTimeout)) {
        _pendingRoomSwitch = (signal: signal, receivedAt: _elapsedNow());
        _recordRoom(signal);
      }
      return;
    }

    final call = _current;
    if (call == null || !call.isLive) {
      _recordRoom(signal);
      if (!suppressed) _ringIncoming(signal);
      return;
    }
    if (call.groupId != signal.groupId || call.channelId != signal.channelId) {
      _recordRoom(signal);
      return;
    }
    if (call.callId != signal.callId) {
      // Simultaneous rooms converge on the lexicographically smaller id.
      if (!suppressed && signal.callId.compareTo(call.callId) < 0) {
        await _switchRooms(call, signal);
      }
      return;
    }
    _recordRoom(signal);
    // Keep an existing participant's mute state. Announce carries room
    // capabilities, while updates to capture travel in heartbeat frames.
    _touchParticipant(signal, joinedIfMissing: true, foldExistingMedia: false);
  }

  Future<void> _switchRooms(GroupCall old, GroupCallSignal signal) async {
    _pendingRoomSwitch = (signal: signal, receivedAt: _elapsedNow());
    _leave(old, CallEndReason.cancelled);
    if (_disposed || _pendingRoomSwitch == null) return;
    final attempt = _callAttemptEpoch;
    _recordRoom(signal);
    // The old call still owns the slot until capture finishes closing.
    await _mediaStop?.stopped;
    if (_disposed || attempt != _callAttemptEpoch) return;
    final admission = await _tryReadCallAdmission(
      signal.groupId,
      signal.channelId,
    );
    if (_disposed || attempt != _callAttemptEpoch) return;
    final pending = _pendingRoomSwitch;
    _pendingRoomSwitch = null;
    if (pending == null) return;
    final winner = pending.signal;
    final remaining =
        kGroupCallRingTimeout - _elapsedNow().difference(pending.receivedAt);
    if (remaining <= Duration.zero ||
        _isEndedCall(winner.groupId, winner.callId) ||
        _predatesMemberDeparture(winner) ||
        _ringSuppressedCallIds.contains(winner.callId) ||
        admission == null ||
        admission.membershipEpoch != winner.membershipEpoch ||
        admission.channelEpoch != winner.channelEpoch ||
        !admission.recipients.contains(_groups.selfId) ||
        !admission.recipients.contains(winner.author)) {
      return;
    }
    _ringIncoming(winner, timeout: remaining);
  }

  bool get _allowsGroupRing =>
      incomingPolicy == null || incomingPolicy!.value?.groups == true;

  void _ringIncoming(
    GroupCallSignal signal, {
    Duration timeout = kGroupCallRingTimeout,
  }) {
    if (!_allowsGroupRing) return;
    if ((_current?.isLive ?? false) || _otherCallBusy() || !_takeSlot()) return;
    final at = DateTime.fromMillisecondsSinceEpoch(signal.sentAtMs);
    final media = signal.media!;
    _set(
      GroupCall(
        groupId: signal.groupId,
        channelId: signal.channelId,
        channelEpoch: signal.channelEpoch,
        callId: signal.callId,
        initiator: signal.author,
        membershipEpoch: signal.membershipEpoch,
        media: media,
        status: GroupCallStatus.ringing,
        startedAt: at,
        micOn: media.audio,
        cameraOn: media.video && !media.screen,
        screenOn: media.screen,
        participants: {
          signal.author.hex: GroupCallParticipant(
            nodeId: signal.author,
            media: media,
            joinedAt: at,
            lastSeenAt: _now(),
            mediaPosition: signal.position,
          ),
        },
      ),
    );
    _armRingTimer(timeout);
  }

  Future<void> _onRoomEnd(GroupCallSignal signal) async {
    final GroupState? state;
    try {
      state = await _groups.stateOf(signal.groupId);
    } catch (error) {
      devLog(
        () => 'xVeil[group-call]: room end check failed (${error.runtimeType})',
      );
      return;
    }
    final role = state?.roleOf(signal.author);
    if (_disposed || role == null || role.rank < GroupRole.admin.rank) return;
    // An authenticated end applies to the whole room, including a ring that
    // was still being handed off when the role lookup started.
    final call = _current;
    if (call != null &&
        call.isLive &&
        call.groupId == signal.groupId &&
        call.channelId == signal.channelId &&
        call.callId == signal.callId) {
      _end(signal.reason ?? CallEndReason.hangup, roomOver: true);
    } else {
      _rememberEndedCall(signal.groupId, signal.callId);
      _forgetRoom(signal.groupId, signal.channelId, signal.callId);
    }
  }

  void _touchParticipant(
    GroupCallSignal signal, {
    required bool joinedIfMissing,
    bool foldExistingMedia = true,
  }) {
    final call = _current;
    if (call == null) return;
    final participants = Map<String, GroupCallParticipant>.from(
      call.participants,
    );
    final existing = participants[signal.author.hex];
    if (existing == null && !joinedIfMissing) return;
    final now = _now();
    final elapsed = _elapsedNow();
    _participantSeenElapsed[signal.author.hex] = elapsed;
    final incomingMedia = signal.media;
    final previousMedia = existing?.mediaPosition;
    final applyMedia =
        incomingMedia != null &&
        (existing == null ||
            (foldExistingMedia &&
                (previousMedia == null ||
                    signal.position.compareTo(previousMedia) >= 0)));
    if (existing == null ||
        signal.type == GroupCallSignalType.join ||
        (applyMedia && incomingMedia.audio && !existing.media.audio)) {
      _audioExpectedSince[signal.author.hex] = elapsed;
    }
    if (applyMedia) {
      final was = existing?.media;
      final visual = incomingMedia.video || incomingMedia.screen;
      if (!visual) {
        _videoExpectedSince.remove(signal.author.hex);
        _videoRepairAt.remove(signal.author.hex);
      } else if (was?.video != incomingMedia.video ||
          was?.screen != incomingMedia.screen ||
          signal.type == GroupCallSignalType.join) {
        _videoExpectedSince[signal.author.hex] = elapsed;
        _videoRepairAt.remove(signal.author.hex);
      }
    }
    participants[signal.author.hex] = existing == null
        ? GroupCallParticipant(
            nodeId: signal.author,
            media: incomingMedia ?? call.media,
            joinedAt: now,
            lastSeenAt: now,
            mediaPosition: incomingMedia == null ? null : signal.position,
          )
        : existing.copyWith(
            media: applyMedia ? incomingMedia : null,
            lastSeenAt: now,
            mediaPosition: applyMedia ? signal.position : null,
          );
    _set(call.copyWith(participants: participants));
  }

  Future<void> _startMedia(String callId) async {
    final controller = _media;
    final call = _current;
    if (controller == null ||
        call == null ||
        call.callId != callId ||
        call.status != GroupCallStatus.connecting) {
      return;
    }
    final attempt = _callAttemptEpoch;
    bool ready;
    try {
      ready = await controller.start(call).timeout(
        _groupMediaStartTimeout,
        onTimeout: () {
          devLog(() => 'xVeil[group-call]: media startup timed out');
          return false;
        },
      );
    } catch (error) {
      devLog(
        () => 'xVeil[group-call]: media startup failed (${error.runtimeType})',
      );
      ready = false;
    }
    final current = _current;
    if (attempt != _callAttemptEpoch ||
        !_stillOn(call) ||
        current == null ||
        current.status != GroupCallStatus.connecting) {
      return;
    }
    if (ready) {
      _set(current.copyWith(status: GroupCallStatus.active));
    } else {
      _leave(current, CallEndReason.error);
    }
  }

  Future<void> _syncMedia() async {
    final call = _current;
    if (call == null ||
        !call.isLive ||
        !call.isJoined(_groups.selfId) ||
        _media == null) {
      return;
    }
    await _media.update(call);
  }

  void _startTimers() {
    _heartbeatTimer ??= Timer.periodic(_heartbeatInterval, (_) {
      unawaited(_heartbeat());
    });
    if (_reannounceTimer != null) return;
    // Both producers fan out to the whole room. When their periods line
    // up, put the first refresh halfway between heartbeats and retain
    // the original cadence thereafter. Setup and rekey sends stay immediate.
    final beat = _heartbeatInterval.inMicroseconds;
    final offset =
        beat > 0 &&
            _reannounceInterval >= _heartbeatInterval &&
            _reannounceInterval.inMicroseconds % beat == 0
        ? _heartbeatInterval ~/ 2
        : Duration.zero;
    _reannounceTimer = Timer(_reannounceInterval - offset, () {
      _reannounceTimer = Timer.periodic(_reannounceInterval, (_) {
        unawaited(_reannounce(periodic: true));
      });
      unawaited(_reannounce(periodic: true));
    });
  }

  CallMedia _localMedia(GroupCall call) => CallMedia(
    audio: call.micOn,
    video:
        call.media.video && call.cameraOn && _media?.videoSendingPaused != true,
    screen:
        (call.media.video || call.media.screen) &&
        call.screenOn &&
        _media?.videoSendingPaused != true,
  );

  // A queued repair can outlive the gap that prompted it. In particular,
  // replaying an audio repair JOIN can tear down a working reverse channel.
  // Never reuse it for a later outage, even in the same call.
  bool Function() _repairCurrent(
    GroupCall call,
    GroupCallMediaController media,
    NodeId peer,
    DateTime requestedAt, {
    CallMedia? joinMedia,
  }) {
    final attempt = _callAttemptEpoch;
    final video = joinMedia == null;
    final posture = joinMedia == null ? null : _mediaCurrent(call, joinMedia);
    final requests = video ? _videoRepairAt : _audioRepairAt;
    final expectations = video ? _videoExpectedSince : _audioExpectedSince;
    final expected = expectations[peer.hex];
    DateTime? received() {
      if (video) return media.lastVideoRxAt(peer);
      return media.supportsAudioReceiveStats
          ? media.lastAudioRxAt(peer)
          : media.lastMediaRxAt(peer);
    }

    final previous = received();
    bool stillNeeded() {
      final current = _stillCurrent(call, attempt);
      final remote = current?.participants[peer.hex]?.media;
      final age = _elapsedNow().difference(requestedAt);
      if (current == null ||
          remote == null ||
          !current.isJoined(_groups.selfId) ||
          age.isNegative ||
          age >= kGroupCallMediaRepairMinInterval ||
          requests[peer.hex] != requestedAt ||
          expectations[peer.hex] != expected ||
          !media.canRequestMediaRepair(peer)) {
        return false;
      }
      final latest = received();
      if (joinMedia == null) {
        return latest == previous && (remote.video || remote.screen);
      }
      // Native audio arrival is estimated again from packet age at every
      // poll. An old estimate can move without any new audio. Invalidate
      // on a reset or evidence of audio inside or after the original gap.
      if (latest != previous &&
          (latest == null ||
              requestedAt.difference(latest) <= kGroupCallMediaRepairSilence)) {
        return false;
      }
      return remote.audio && posture!();
    }

    // The transport can check several paths independently. Once cancelled,
    // a later toggle back to the original posture cannot revive this send.
    var valid = true;
    return () => valid = valid && stillNeeded();
  }

  /// A media circuit can silently black-hole: the sender's channel resolved a
  /// stale rendezvous (peer restarted moments earlier) and every datagram is
  /// swallowed downstream while the local enqueue keeps "succeeding" — the
  /// native no-route self-heal never fires (live stand, 2026-07-24: restarted
  /// pair, mac→phone audio flowed, phone→mac stayed at zero packets forever).
  /// Only the RECEIVER can see the silence, so it re-announces its own JOIN;
  /// the affected sender refreshes its route toward us and can fall back
  /// to a fresh dial if the route remains broken.
  void _maybeRequestMediaRepair(GroupCall call) {
    final media = _media;
    if (media == null) return;
    final now = _elapsedNow();
    // A repair JOIN can reset the recipient's channel to us. Never send
    // it to healthy participants. Repair at most one peer per heartbeat,
    // preferring those we have not tried or tried least recently.
    NodeId? target;
    DateTime? oldest;
    for (final participant in call.participants.values) {
      if (participant.nodeId == _groups.selfId) continue;
      // A muted peer legitimately sends nothing.
      if (!participant.media.audio ||
          !media.canRequestMediaRepair(participant.nodeId)) {
        continue;
      }
      final expectedSince =
          _audioExpectedSince[participant.nodeId.hex] ?? now;
      if (now.difference(expectedSince) < kGroupCallMediaRepairSilence) {
        continue;
      }
      final rxAt = media.supportsAudioReceiveStats
          ? media.lastAudioRxAt(participant.nodeId)
          : media.lastMediaRxAt(participant.nodeId);
      if (rxAt == null || now.difference(rxAt) > kGroupCallMediaRepairSilence) {
        final peer = participant.nodeId;
        final last = _audioRepairAt[peer.hex];
        if (last == null) {
          target = peer;
          break;
        }
        if (now.difference(last) >= kGroupCallMediaRepairMinInterval &&
            (oldest == null || last.isBefore(oldest))) {
          oldest = last;
          target = peer;
        }
      }
    }
    if (target == null) return;
    _audioRepairAt[target.hex] = now;
    final local = _localMedia(call);
    devLog(
      () =>
          'xVeil[group-call]: no audio from a live unmuted participant — '
          'asking that peer to repair our channel',
    );
    unawaited(
      _groups.broadcastGroupCallSignal(
        call.groupId,
        channelId: call.channelId,
        callId: call.callId,
        // Legacy peers understand repair JOINs, but a listen-only peer
        // cannot send one without falsely advertising an active track.
        type: local.isEmpty
            ? GroupCallSignalType.repairAudio
            : GroupCallSignalType.join,
        target: target,
        media: local.isEmpty ? null : local,
        canPublish: _repairCurrent(call, media, target, now, joinMedia: local),
      ),
    );
  }

  Future<void> _maybeRequestVideoRepair(GroupCall call) async {
    final media = _media;
    if (media == null ||
        !media.supportsVideoReceiveStats ||
        call.status != GroupCallStatus.active) {
      return;
    }
    final now = _elapsedNow();
    NodeId? target;
    DateTime? oldestAttempt;
    for (final participant in call.participants.values) {
      final peer = participant.nodeId;
      if (peer == _groups.selfId ||
          !(participant.media.video || participant.media.screen) ||
          !media.canRequestMediaRepair(peer)) {
        continue;
      }
      final expected = _videoExpectedSince[peer.hex] ?? now;
      final video = media.lastVideoRxAt(peer);
      final started = video != null && !video.isBefore(expected);
      final since = started ? video : expected;
      final grace = started
          ? kGroupCallVideoStall
          : kGroupCallMediaRepairSilence * 2;
      final previous = _videoRepairAt[peer.hex];
      if (now.difference(since) < grace ||
          (previous != null &&
              now.difference(previous) < kGroupCallMediaRepairMinInterval)) {
        continue;
      }
      if (previous == null ||
          oldestAttempt == null ||
          previous.isBefore(oldestAttempt)) {
        target = peer;
        oldestAttempt = previous;
        if (previous == null) break;
      }
    }
    if (target == null) return;
    _videoRepairAt[target.hex] = now;
    // Local dispatch cannot establish that the peer received the request.
    // Prefer peers that have waited longest even when a dispatch fails.
    await _groups.broadcastGroupCallSignal(
      call.groupId,
      channelId: call.channelId,
      callId: call.callId,
      type: GroupCallSignalType.repairVideo,
      target: target,
      canPublish: _repairCurrent(call, media, target, now),
    );
  }

  Future<void> _heartbeat() async {
    final call = _current;
    if (call == null || !call.isLive || !call.isJoined(_groups.selfId)) return;
    final media = _localMedia(call);
    // Outbound notification and local receive deadlines are independent.
    // The group service coalesces overlapping best-effort heartbeats.
    unawaited(
      _groups.broadcastGroupCallSignal(
        call.groupId,
        channelId: call.channelId,
        callId: call.callId,
        type: GroupCallSignalType.heartbeat,
        // Repeat capture posture even if the last renegotiation was lost.
        media: media,
        canPublish: _mediaCurrent(call, media),
      ),
    );
    _maybeRequestMediaRepair(call);
    unawaited(_maybeRequestVideoRepair(call));
    final now = _elapsedNow();
    final participants = Map<String, GroupCallParticipant>.from(
      call.participants,
    );
    var changed = false;
    for (final participant in call.participants.values) {
      if (participant.nodeId == _groups.selfId) continue;
      final mediaAt = _media?.lastMediaRxAt(participant.nodeId);
      final seenAt = _participantSeenElapsed[participant.nodeId.hex] ?? now;
      final aliveAt = mediaAt != null && mediaAt.isAfter(seenAt)
          ? mediaAt
          : seenAt;
      if (now.difference(aliveAt) > kGroupCallLivenessTimeout) {
        participants.remove(participant.nodeId.hex);
        _audioRepairAt.remove(participant.nodeId.hex);
        _audioExpectedSince.remove(participant.nodeId.hex);
        _videoExpectedSince.remove(participant.nodeId.hex);
        _videoRepairAt.remove(participant.nodeId.hex);
        _incomingMediaRepairAt.remove(participant.nodeId.hex);
        changed = true;
      }
    }
    if (changed) {
      _set(call.copyWith(participants: participants));
      await _syncMedia();
    } else if (call.status == GroupCallStatus.active) {
      await _media?.retryMissingPeers(call);
    }
  }

  Future<void> _reannounce({bool periodic = false}) async {
    final call = _current;
    if (call == null || !call.isLive || !call.isJoined(_groups.selfId)) return;
    final attempt = _callAttemptEpoch;
    await _groups.broadcastGroupCallSignal(
      call.groupId,
      channelId: call.channelId,
      callId: call.callId,
      type: GroupCallSignalType.announce,
      // Keep invitations and channel key recovery durable. Only a recent
      // participant in this same call can use a live periodic refresh.
      liveRefreshFor: periodic
          ? (peer) {
              final current = _stillCurrent(call, attempt);
              final seen = _participantSeenElapsed[peer.hex];
              return current?.status == GroupCallStatus.active &&
                  current!.isJoined(peer) &&
                  seen != null &&
                  _elapsedNow().difference(seen) < kGroupCallLivenessTimeout;
            }
          : null,
      // Announce remains the non-empty room capability for a peer that missed
      // join. Existing peers treat it as presence-only; heartbeat carries the
      // current (possibly all-off) posture every five seconds.
      media: call.media,
      canPublish: () => _stillCurrent(call, attempt) != null,
    );
  }

  void _scheduleChannelEpochReannounces(String callId, int? channelEpoch) {
    _cancelChannelEpochReannounces();
    for (final delay in _channelEpochReannounceDelays) {
      if (delay.isNegative) continue;
      _channelEpochReannounceTimers.add(
        Timer(delay, () {
          final call = _current;
          if (call == null ||
              !call.isLive ||
              call.callId != callId ||
              call.channelEpoch != channelEpoch) {
            return;
          }
          unawaited(_reannounce());
        }),
      );
    }
  }

  void _cancelChannelEpochReannounces() {
    for (final timer in _channelEpochReannounceTimers) {
      timer.cancel();
    }
    _channelEpochReannounceTimers.clear();
  }

  void _armRingTimer([Duration timeout = kGroupCallRingTimeout]) {
    _cancelRingTimer();
    _ringTimer = Timer(timeout, () {
      final call = _current;
      if (call != null && call.status == GroupCallStatus.ringing) {
        _end(CallEndReason.timeout);
      }
    });
  }

  void _cancelRingTimer() {
    _ringTimer?.cancel();
    _ringTimer = null;
  }

  /// Is [call] still the call this service is on?
  ///
  /// The mutators below read `_current` at entry, await the group state and
  /// the channel admission, and then act — publishing, broadcasting, ending.
  /// Between those two moments the room can change or the service can be torn
  /// down, and every one of them used to act anyway: `join` could publish a
  /// room the service had left, and the two end paths checked permission on
  /// call A and then ended whatever call was current (report18 XV18-H1).
  bool _stillOn(GroupCall call) {
    final live = _current;
    return !_disposed &&
        live != null &&
        // ENDED IS NOT STILL ON. `_end` leaves the same call in `_current`
        // with `status: ended` — the banner and the "who was in it" survive on
        // purpose — and this compared only the three ids, so a continuation
        // parked across an await came back to a call that was over and was
        // told it was current. It then started the heartbeat and the
        // re-announce timers and asked for media for a call nobody is in
        // (report21 XV20-L1). The two admin paths below reach `_end` through
        // it, which without this ran the whole teardown a second time.
        live.isLive &&
        live.callId == call.callId &&
        live.groupId == call.groupId &&
        live.channelId == call.channelId;
  }

  void _set(GroupCall call) {
    // Nothing is published after teardown, or a late continuation puts the
    // call back and undoes the boundary in [dispose].
    if (_disposed) return;
    if (call.isLive) {
      final elapsed = _elapsedNow();
      _participantSeenElapsed.removeWhere(
        (peer, _) => !call.participants.containsKey(peer),
      );
      for (final participant in call.participants.values) {
        final peer = participant.nodeId.hex;
        if (participant.nodeId == _groups.selfId) continue;
        _participantSeenElapsed.putIfAbsent(peer, () => elapsed);
        if (participant.media.audio) {
          _audioExpectedSince.putIfAbsent(peer, () => elapsed);
        }
        if (participant.media.video || participant.media.screen) {
          _videoExpectedSince.putIfAbsent(peer, () => elapsed);
        }
      }
    }
    _current = call;
    if (!_changes.isClosed) _changes.add(call);
  }

  ({int attempt, Future<void> stopped})? _mediaStop;

  Future<void> _stopMediaAndReleaseSlot() {
    // An idle group service does not own the audio route or microphone grant.
    // Once the lease is released, another call may already be using them.
    if (_callSlot != null && _slotLease == null) return Future.value();
    final attempt = _callAttemptEpoch;
    final pending = _mediaStop;
    if (pending != null && pending.attempt == attempt) return pending.stopped;
    final lease = _slotLease;
    final completion = Completer<void>();
    // A synchronous media callback can dispose the service while stop starts.
    _mediaStop = (attempt: attempt, stopped: completion.future);
    _callSlot?.beginRelease(lease);
    unawaited(() async {
      try {
        await _media?.stop();
      } catch (_) {
        // Release the lease even if media cleanup reports an error.
      } finally {
        if (identical(_slotLease, lease)) _releaseSlot();
        completion.complete();
      }
    }());
    return completion.future;
  }

  void _end(CallEndReason reason, {bool roomOver = false}) {
    final call = _current;
    if (call == null || !call.isLive) return;
    _groups.retireGroupCallConfirmations(
      call.groupId,
      call.channelId,
      call.callId,
    );
    ++_callAttemptEpoch;
    _settlePendingSetup();
    _participantSeenElapsed.clear();
    _audioExpectedSince.clear();
    _videoExpectedSince.clear();
    _videoRepairAt.clear();
    _incomingMediaRepairAt.clear();
    _audioRepairAt.clear();
    if (roomOver) {
      // The room itself is finished (admin end / membership lost): bury the
      // call id and drop the banner.
      _rememberEndedCall(call.groupId, call.callId);
    } else {
      // WE left the room (decline / missed / hangup) but it keeps going for
      // the others: never ring this call id again, keep the banner offer.
      _suppressRing(call.callId);
    }
    _cancelRingTimer();
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
    _reannounceTimer?.cancel();
    _reannounceTimer = null;
    _cancelChannelEpochReannounces();
    // Media teardown can notify a listener while stop is on the stack.
    _set(
      call.copyWith(
        status: GroupCallStatus.ended,
        endedAt: _now(),
        endReason: reason,
      ),
    );
    if (roomOver) _forgetRoom(call.groupId, call.channelId, call.callId);
    if (_media == null) {
      _releaseSlot();
    } else {
      unawaited(_stopMediaAndReleaseSlot());
    }
  }

  void _recordRoom(GroupCallSignal signal) {
    final media = signal.media;
    if (media == null || media.isEmpty) return;
    _pruneRooms();
    final key = _roomKey(signal.groupId, signal.channelId);
    final previous = _knownRooms[key];
    if (previous != null &&
        previous.callId == signal.callId &&
        previous.initiator == signal.author &&
        signal.position.compareTo(previous.mediaPosition) < 0) {
      return;
    }
    _knownRooms[key] = ActiveGroupRoom(
      groupId: signal.groupId,
      channelId: signal.channelId,
      channelEpoch: signal.channelEpoch,
      callId: signal.callId,
      initiator: signal.author,
      membershipEpoch: signal.membershipEpoch,
      media: media,
      lastAnnounceAt: _now(),
      receivedElapsed: _elapsedNow(),
      mediaPosition: signal.position,
    );
    roomsRevision.value++;
  }

  String _roomKey(NodeId groupId, NodeId? channelId) =>
      '${groupId.hex}:${channelId?.hex ?? "legacy"}';

  void _forgetRoom(NodeId groupId, NodeId? channelId, String callId) {
    final key = _roomKey(groupId, channelId);
    if (_knownRooms[key]?.callId != callId) return;
    _knownRooms.remove(key);
    roomsRevision.value++;
  }

  void _pruneRooms() {
    final now = _elapsedNow();
    final before = _knownRooms.length;
    _knownRooms.removeWhere(
      (_, room) => now.difference(room.receivedElapsed) > kGroupCallRoomTtl,
    );
    if (_knownRooms.length != before) roomsRevision.value++;
  }

  void _suppressRing(String callId) {
    while (_ringSuppressedCallIds.length > 256) {
      _ringSuppressedCallIds.remove(_ringSuppressedCallIds.first);
    }
    _ringSuppressedCallIds.add(callId);
  }

  /// The ongoing room to offer in [groupId]'s banner, or null. The room we
  /// are currently inside is excluded — the in-call UI owns that state.
  ActiveGroupRoom? activeRoomFor(NodeId groupId, {NodeId? channelId}) {
    _pruneRooms();
    final room = _knownRooms[_roomKey(groupId, channelId)];
    if (room == null) return null;
    final call = _current;
    if (call != null && call.isLive && call.callId == room.callId) return null;
    return room;
  }

  String _endedCallKey(NodeId groupId, String callId) =>
      '${groupId.hex}:$callId';

  void _pruneEndedCalls() {
    final now = _elapsedNow();
    _endedCallTombstones.removeWhere(
      (_, endedAt) => now.difference(endedAt) > kGroupCallTombstoneTtl,
    );
    while (_endedCallTombstones.length > 256) {
      _endedCallTombstones.remove(_endedCallTombstones.keys.first);
    }
  }

  void _rememberEndedCall(NodeId groupId, String callId) {
    _pruneEndedCalls();
    _endedCallTombstones[_endedCallKey(groupId, callId)] = _elapsedNow();
  }

  bool _isEndedCall(NodeId groupId, String callId) {
    _pruneEndedCalls();
    return _endedCallTombstones.containsKey(_endedCallKey(groupId, callId));
  }

  /// Torn down. Marked before anything else, and it clears the call.
  ///
  /// `startCall` awaits the group state and the voice-channel admission, then
  /// publishes, broadcasts an announce, arms the timers and starts media —
  /// with nothing between those awaits and those side effects. `dispose` stops
  /// the timers, the media and the slot, so the announce went out and the
  /// media started with no exclusive lease behind them, from an identity the
  /// app had already left (report18 XV18-H1). `join`, `endForEveryone` and the
  /// admin branch of `_onSignal` are the same shape.
  bool _disposed = false;

  /// This room's claim on the device's one media stack, while it holds one.
  ///
  /// Held rather than re-derived: the slot compares LEASES now, so a teardown
  /// arriving after its call is gone releases nothing instead of clearing its
  /// successor's claim (report19 XV19-H4).
  CallSlotLease? _slotLease;

  /// Take the slot for this room. False means somebody else has it.
  ///
  /// A null slot is the test wiring and always succeeds. Refuses outright once
  /// disposed: a continuation acquiring after teardown holds a lease nothing
  /// gives back, and every later call is refused.
  bool _takeSlot() {
    if (_disposed) return false;
    final slot = _callSlot;
    if (slot != null) {
      final lease = slot.acquire(CallSlotOwner.group);
      if (lease == null) return false;
      _slotLease = lease;
    }
    ++_callAttemptEpoch;
    _pendingRoomSwitch = null;
    return true;
  }

  /// Give up this room's claim, if it still holds one.
  void _releaseSlot() {
    final lease = _slotLease;
    _slotLease = null;
    _callSlot?.release(lease);
  }

  Future<void>? _disposal;

  void _settlePendingSetup() {
    final pending = _pendingSetup;
    _pendingSetup = null;
    pending?.complete(null);
  }

  Future<void> dispose() => _disposal ??= _dispose();

  Future<void> _dispose() async {
    _disposed = true;
    final call = _current;
    if (call != null) {
      _groups.retireGroupCallConfirmations(
        call.groupId,
        call.channelId,
        call.callId,
      );
    }
    _pendingRoomSwitch = null;
    _roomMemberTimes.clear();
    _participantSeenElapsed.clear();
    _settlePendingSetup();
    _current = null;
    _groups.changes.removeListener(_onGroupChanged);
    _cancelRingTimer();
    _heartbeatTimer?.cancel();
    _reannounceTimer?.cancel();
    _cancelChannelEpochReannounces();
    await _subscription?.cancel();
    await _screenShareStoppedSubscription?.cancel();
    await _cameraUnavailableSubscription?.cancel();
    await _stopMediaAndReleaseSlot();
    unawaited(_changes.close());
  }
}

@visibleForTesting
final groupCallEngineFactoryProvider = Provider<GroupAudioEngineFactory>(
  (ref) => NativeGroupAudioEngine.create,
);

// A build may support one-to-one media without a native room engine.
final groupCallPlatformSupportedProvider = Provider<bool>(
  (ref) => VeilGroupCallMediaController.isSupportedPlatform,
);

final groupCallServiceProvider = Provider<GroupCallService?>((ref) {
  final groups = ref.watch(groupServiceProvider);
  if (groups == null) return null;
  final transport = ref.read(veilTransportProvider);
  if (transport is VeilFlutterTransport &&
      !ref.watch(groupCallPlatformSupportedProvider)) {
    return null;
  }
  final directCalls = ref.watch(callServiceProvider);
  final audioProcessing = transport is VeilFlutterTransport
      ? ref.watch(callNoiseSuppressionProvider)
      : null;
  final elapsedNow = startElapsedClock();
  final media = transport is VeilFlutterTransport
      ? VeilGroupCallMediaController(
          VeilGroupMediaChannelTransport(
            transport,
            allowDirect: (peer) async =>
                ref.mounted &&
                await ref
                    .read(p2pPolicyProvider.notifier)
                    .allowsGroupMediaPeer(peer) &&
                ref.mounted,
          ),
          engineFactory: ref.watch(groupCallEngineFactoryProvider),
          elapsedNow: elapsedNow,
          audioProcessingReady: audioProcessing!.ready,
          roomMediaSecret: (call) => groups.groupCallMediaSecret(
            groupId: call.groupId,
            channelId: call.channelId,
            channelEpoch: call.channelEpoch,
            membershipEpoch: call.membershipEpoch,
            callId: call.callId,
          ),
        )
      : null;
  if (media != null) {
    final detach = audioProcessing!.bind(media, media.setNoiseSuppression);
    ref.onDispose(detach);
  }
  final service = GroupCallService(
    groups,
    incomingPolicy: ref.watch(incomingCallPolicyProvider),
    media: media,
    now: ref.watch(applicationWallClockProvider),
    elapsedNow: elapsedNow,
    callSlot: ref.read(callSlotProvider),
    otherCallBusy: () => directCalls.current?.isLive ?? false,
  )..start();
  ref.onDispose(service.dispose);
  return service;
});

final currentGroupCallProvider = StreamProvider<GroupCall?>((ref) async* {
  final service = ref.watch(groupCallServiceProvider);
  if (service == null) {
    yield null;
    return;
  }
  yield service.current;
  yield* service.changes;
});
