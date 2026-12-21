import 'dart:async' show unawaited;
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:veil_media/veil_media.dart' show VeilVideoFrame;

import '../../core/ids.dart';
import '../../domain/call_signal.dart';
import '../../domain/group.dart';
import '../../domain/group_call.dart';
import '../../domain/group_policy.dart';
import '../../l10n/app_localizations.dart';
import '../../state/mac_media_permissions.dart';
import '../../state/call_noise_suppression.dart';
import '../../state/app_controller.dart';
import '../../state/call_audio_route.dart';
import '../../state/call_service.dart' show CallMediaDevice;
import '../../state/group_call_service.dart';
import '../../state/group_service_providers.dart';
import '../../state/veil_group_call_media.dart';
import 'call_lifecycle_bridge.dart' show callPipMode;
import 'call_device_picker.dart';
import 'call_surface.dart';
import 'screen_capture_permission.dart';
import 'video_frame_view.dart';

/// Global room surface for the signed group-call control plane.
///
/// It is mounted above every route, just like the 1:1 call overlay, so an
/// incoming announce can ring while the user is outside the group chat. The
/// surface deliberately renders the actual participant projection maintained
/// by [GroupCallService]; no synthetic roster is inferred from group members.
/// What to call a room at the top of a call: its name, or the plain fact that
/// this is a group call — never a hex id.
///
/// The overlay used `groupId.short` when the name was missing, and `state` is
/// also null while the lookup is in flight, so the id was not just the
/// fallback for an unnamed room: it flashed on the first frame of EVERY call
/// before the name arrived. Neither case is something a person in a call can
/// act on, and the string for saying it plainly sat unused in both ARBs.
///
/// A function rather than three lines inside a `FutureBuilder` because that is
/// the difference between a rule that can be asserted and one that needs the
/// whole app mounted around a live call to look at.
String groupCallTitleFor(AppL10n l, String? groupName) {
  final name = groupName?.trim();
  return name == null || name.isEmpty ? l.groupCallTitle : name;
}

class GroupCallOverlay extends ConsumerStatefulWidget {
  const GroupCallOverlay({super.key});

  @override
  ConsumerState<GroupCallOverlay> createState() => _GroupCallOverlayState();
}

typedef _GroupScreenOwner = ({
  GroupCallService calls,
  NodeId groupId,
  NodeId? channelId,
  String callId,
  DateTime? joinedAt,
});

class _GroupCallOverlayState extends ConsumerState<GroupCallOverlay> {
  _GroupScreenOwner? _screenOwner;
  bool _minimized = false;
  bool _pipActive = false;
  bool _screenDevicesLoading = false;
  bool _joining = false;
  bool _joinFailed = false;
  List<CallMediaDevice>? _screenDevices;

  @override
  void initState() {
    super.initState();
    _pipActive = callPipMode.value;
    callPipMode.addListener(_onPipModeChanged);
  }

  @override
  void dispose() {
    callPipMode.removeListener(_onPipModeChanged);
    super.dispose();
  }

  void _onPipModeChanged() {
    if (!mounted) return;
    setState(() => _pipActive = callPipMode.value);
  }

  _GroupScreenOwner _ownerFor(GroupCallService calls, GroupCall call) => (
    calls: calls,
    groupId: call.groupId,
    channelId: call.channelId,
    callId: call.callId,
    joinedAt: call.joinedAt,
  );

  void _updateRoom(_GroupScreenOwner? owner) {
    if (_screenOwner == owner) return;
    _screenOwner = owner;
    _minimized = false;
    _screenDevices = null;
    _screenDevicesLoading = false;
    _joining = false;
    _joinFailed = false;
  }

  bool _ownsScreenAction(_GroupScreenOwner owner) {
    final current = owner.calls.current;
    return mounted &&
        _screenOwner == owner &&
        current != null &&
        current.isLive &&
        _ownerFor(owner.calls, current) == owner &&
        ref.read(appControllerProvider).phase == AppPhase.ready &&
        identical(ref.read(groupCallServiceProvider), owner.calls);
  }

  Future<void> _join(_GroupScreenOwner owner) async {
    if (_joining || !_ownsScreenAction(owner)) return;
    setState(() {
      _joining = true;
      _joinFailed = false;
    });
    var joined = false;
    try {
      joined = await owner.calls.join();
    } finally {
      if (_ownsScreenAction(owner)) {
        setState(() {
          _joining = false;
          _joinFailed =
              !joined && owner.calls.current?.status == GroupCallStatus.ringing;
        });
      }
    }
  }

  void _showConnectionFailure(
    AsyncValue<GroupCall?>? previous,
    AsyncValue<GroupCall?> next,
  ) {
    final before = previous?.asData?.value;
    final failed = next.asData?.value;
    if (before == null ||
        failed == null ||
        before.status != GroupCallStatus.connecting ||
        failed.status != GroupCallStatus.ended ||
        failed.endReason != CallEndReason.error) {
      return;
    }
    final calls = ref.read(groupCallServiceProvider);
    if (calls == null ||
        !identical(calls.current, failed) ||
        _ownerFor(calls, before) != _ownerFor(calls, failed)) {
      return;
    }
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(content: Text(AppL10n.of(context).groupCallConnectionFailed)),
    );
  }

  Future<List<CallMediaDevice>?> _loadScreenDevices(
    _GroupScreenOwner owner,
  ) async {
    if (_screenDevicesLoading || !_ownsScreenAction(owner)) return null;
    setState(() => _screenDevicesLoading = true);
    try {
      final devices = await owner.calls.listScreens();
      return _ownsScreenAction(owner) ? devices : null;
    } finally {
      if (_ownsScreenAction(owner)) {
        setState(() => _screenDevicesLoading = false);
      }
    }
  }

  Future<void> _toggleCapture(
    _GroupScreenOwner owner,
    bool on, {
    required bool camera,
  }) async {
    if (!_ownsScreenAction(owner)) return;
    if (on) {
      final status =
          await (camera
                  ? MacMediaPermissions.requestCameraAccess()
                  : MacMediaPermissions.requestMicrophoneAccess())
              .timeout(
                const Duration(seconds: 10),
                onTimeout: () => MediaPermissionStatus.unavailable,
              );
      if (!mounted || !_ownsScreenAction(owner)) return;
      if (status != MediaPermissionStatus.allowed) {
        final l = AppL10n.of(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(switch (status) {
              MediaPermissionStatus.denied =>
                camera
                    ? l.mediaCameraPermissionDenied
                    : l.mediaMicrophonePermissionDenied,
              MediaPermissionStatus.restricted => l.mediaPermissionRestricted,
              _ => l.mediaPermissionCheckUnavailable,
            }),
          ),
        );
        return;
      }
    }
    if (owner.calls.mediaController
        case final VeilGroupCallMediaController media when on) {
      media.onCaptureAccessGranted(camera: camera);
    }
    if (camera) {
      await owner.calls.setCameraEnabled(on);
    } else {
      await owner.calls.setMicEnabled(on);
    }
  }

  Future<void> _toggleScreen(_GroupScreenOwner owner, GroupCall call) async {
    if (!_ownsScreenAction(owner)) return;
    final calls = owner.calls;
    if (call.screenOn) {
      await calls.setScreenShareEnabled(false);
      if (mounted &&
          _ownsScreenAction(owner) &&
          calls.current?.screenOn == true) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(AppL10n.of(context).mediaScreenStopUnconfirmed),
          ),
        );
      }
      return;
    }
    if (!Platform.isMacOS) {
      await calls.setScreenShareEnabled(true);
      if (mounted &&
          _ownsScreenAction(owner) &&
          calls.current?.screenOn != true) {
        final l = AppL10n.of(context);
        final message = calls.screenCaptureConsentDeclined
            ? l.mediaScreenPermissionDeclined
            : l.mediaScreenStartFailed;
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
      return;
    }
    if (!calls.screenCaptureAccessGranted &&
        !calls.requestScreenCaptureAccess()) {
      if (mounted) {
        showScreenCapturePermissionSnackBar(context);
      }
      return;
    }
    final devices = await _loadScreenDevices(owner);
    if (devices == null || !_ownsScreenAction(owner)) return;
    if (devices case [final only]) {
      await _startSelectedScreen(owner, only.id);
    } else if (devices.isEmpty) {
      await calls.setScreenShareEnabled(true);
    } else {
      setState(() => _screenDevices = devices);
    }
  }

  Future<void> _selectScreen(
    _GroupScreenOwner owner,
    CallMediaDevice device,
  ) async {
    if (!_ownsScreenAction(owner)) return;
    setState(() => _screenDevices = null);
    await _startSelectedScreen(owner, device.id);
  }

  Future<void> _startSelectedScreen(_GroupScreenOwner owner, String id) async {
    if (await owner.calls.selectScreen(id) && _ownsScreenAction(owner)) {
      await owner.calls.setScreenShareEnabled(true);
    }
  }

  Future<void> _openSettings(_GroupScreenOwner owner) async {
    final devices = await _loadScreenDevices(owner);
    if (devices == null || !_ownsScreenAction(owner)) return;
    // An empty list still opens audio output routing in the shared sheet.
    setState(() => _screenDevices = devices);
  }

  @override
  Widget build(BuildContext context) {
    final ready = ref.watch(
      appControllerProvider.select((s) => s.phase == AppPhase.ready),
    );
    if (!ready) {
      _updateRoom(null);
      return const SizedBox.shrink();
    }
    ref.listen(currentGroupCallProvider, _showConnectionFailure);
    final call = ref.watch(currentGroupCallProvider).value;
    final calls = ref.watch(groupCallServiceProvider);
    final groups = ref.watch(groupServiceProvider);
    if (call == null || !call.isLive || calls == null || groups == null) {
      _updateRoom(null);
      return const SizedBox.shrink();
    }
    final owner = _ownerFor(calls, call);
    _updateRoom(owner);
    final media = calls.mediaController;
    final nativeMedia = media is VeilGroupCallMediaController ? media : null;
    // PiP renders only a remote video surface or an opaque cover. It does
    // not need room metadata or any of the full room's controls.
    if (_pipActive) {
      return Positioned.fill(
        child: Material(
          color: Colors.black,
          child: _GroupPipView(
            call: call,
            selfId: groups.selfId,
            videoFrameFor: nativeMedia?.videoFrameFor,
          ),
        ),
      );
    }

    // Bound the room before the asynchronous group metadata resolves. This
    // overlay is a sibling of the router's Navigator, so controls below must
    // not rely on Navigator-owned Tooltip/Overlay infrastructure.
    return Positioned.fill(
      child: FutureBuilder<GroupState?>(
        future: groups.stateOf(call.groupId),
        builder: (context, snapshot) {
          final state = snapshot.data;
          final title = groupCallTitleFor(AppL10n.of(context), state?.name);
          final role = state?.roleOf(groups.selfId);
          final isAdmin = role != null && role.rank >= GroupRole.admin.rank;
          if (_minimized && call.status != GroupCallStatus.ringing) {
            return GroupCallMiniView(
              call: call,
              title: title,
              onExpand: () => setState(() => _minimized = false),
              onLeave: () => unawaited(calls.leave()),
            );
          }
          final room = Material(
            color: const Color(0xF20E1116),
            child: SafeArea(
              child: GroupCallRoomView(
                call: call,
                title: title,
                selfId: groups.selfId,
                isAdmin: isAdmin,
                onMinimize: call.status == GroupCallStatus.ringing
                    ? null
                    : () => setState(() => _minimized = true),
                onAccept: _joining ? null : () => unawaited(_join(owner)),
                joinFailed: _joinFailed,
                onDecline: () => unawaited(calls.decline()),
                onLeave: () => unawaited(calls.leave()),
                onEndEveryone: () => unawaited(calls.endForEveryone()),
                onMic: () => unawaited(
                  _toggleCapture(owner, !call.micOn, camera: false),
                ),
                onCamera: () => unawaited(
                  _toggleCapture(owner, !call.cameraOn, camera: true),
                ),
                onScreen: () => unawaited(_toggleScreen(owner, call)),
                onSettings: () => unawaited(_openSettings(owner)),
                microphonePermission: nativeMedia?.microphonePermission,
                cameraPermission: nativeMedia?.cameraPermission,
                localVideoFrame: nativeMedia?.localVideoFrame,
                videoFrameFor: nativeMedia?.videoFrameFor,
                directPeers: nativeMedia?.directPeers,
              ),
            ),
          );
          final devices = _screenDevices;
          if (devices == null) return room;
          return Stack(
            fit: StackFit.expand,
            children: [
              room,
              CallDevicePickerPanel(
                noiseSuppression: ref.watch(callNoiseSuppressionProvider),
                devices: devices,
                onDismiss: () {
                  if (_ownsScreenAction(owner)) {
                    setState(() => _screenDevices = null);
                  }
                },
                onSelect: (device) => unawaited(_selectScreen(owner, device)),
              ),
            ],
          );
        },
      ),
    );
  }
}

/// Pure room widget kept separate from provider wiring so layout and all
/// destructive controls can be covered by widget tests.
class GroupCallRoomView extends StatelessWidget {
  const GroupCallRoomView({
    super.key,
    required this.call,
    required this.title,
    required this.selfId,
    required this.isAdmin,
    required this.onAccept,
    required this.onDecline,
    required this.onLeave,
    required this.onEndEveryone,
    required this.onMic,
    required this.onCamera,
    required this.onScreen,
    this.onSettings,
    this.onMinimize,
    this.joinFailed = false,
    this.microphonePermission,
    this.cameraPermission,
    this.localVideoFrame,
    this.videoFrameFor,
    this.directPeers,
  });

  final GroupCall call;
  final ValueListenable<Set<NodeId>>? directPeers;
  final String title;
  final NodeId selfId;
  final bool isAdmin;
  final VoidCallback? onMinimize;
  final VoidCallback? onAccept;
  final bool joinFailed;
  final VoidCallback onDecline;
  final VoidCallback onLeave;
  final VoidCallback onEndEveryone;
  final VoidCallback onMic;
  final VoidCallback onCamera;
  final VoidCallback onScreen;
  final VoidCallback? onSettings;
  final MediaPermissionStatus? microphonePermission;
  final MediaPermissionStatus? cameraPermission;
  final ValueListenable<VeilVideoFrame?>? localVideoFrame;
  final ValueListenable<VeilVideoFrame?>? Function(NodeId)? videoFrameFor;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final participants = call.participants.values.toList()
      ..sort((a, b) {
        if (a.nodeId == selfId) return -1;
        if (b.nodeId == selfId) return 1;
        return a.joinedAt.compareTo(b.joinedAt);
      });
    return Column(
      children: [
        KeyedSubtree(
          key: const ValueKey('group-call-title'),
          child: CallSurfaceHeader(
            title: title,
            subtitle:
                '${call.status == GroupCallStatus.ringing ? l.groupCallIncoming : _statusLabel(l, call.status)} · ${l.groupMembers(participants.length)}',
            group: true,
            onMinimize: onMinimize,
            onSettings: onSettings,
            minimizeKey: const ValueKey('group-call-minimize'),
            minimizeLabel: l.groupCallMinimize,
          ),
        ),
        if (microphonePermission == MediaPermissionStatus.denied ||
            cameraPermission == MediaPermissionStatus.denied ||
            microphonePermission == MediaPermissionStatus.restricted ||
            cameraPermission == MediaPermissionStatus.restricted ||
            microphonePermission == MediaPermissionStatus.unavailable ||
            cameraPermission == MediaPermissionStatus.unavailable)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(
              [
                if (microphonePermission == MediaPermissionStatus.denied)
                  l.mediaMicrophonePermissionDenied,
                if (cameraPermission == MediaPermissionStatus.denied)
                  l.mediaCameraPermissionDenied,
                if (microphonePermission == MediaPermissionStatus.restricted ||
                    cameraPermission == MediaPermissionStatus.restricted)
                  l.mediaPermissionRestricted,
                if (microphonePermission == MediaPermissionStatus.unavailable ||
                    cameraPermission == MediaPermissionStatus.unavailable)
                  l.mediaPermissionCheckUnavailable,
              ].join(' '),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        const SizedBox(height: 8),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final columns = constraints.maxWidth >= 720 ? 3 : 2;
              return GridView.builder(
                key: const ValueKey('group-call-participants'),
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: columns,
                  childAspectRatio: constraints.maxWidth < 420 ? 0.95 : 1.35,
                  crossAxisSpacing: 10,
                  mainAxisSpacing: 10,
                ),
                itemCount: participants.length,
                itemBuilder: (context, index) {
                  final participant = participants[index];
                  final isSelf = participant.nodeId == selfId;
                  final media = isSelf
                      ? CallMedia(
                          audio: call.micOn,
                          video: call.cameraOn && call.media.video,
                          screen: call.screenOn,
                        )
                      : participant.media;
                  Widget card(bool direct) => _ParticipantCard(
                    participant: participant,
                    label: isSelf ? l.reactorsYou : participant.nodeId.short,
                    direct: direct,
                    media: media,
                    videoFrame: isSelf
                        ? localVideoFrame
                        : videoFrameFor?.call(participant.nodeId),
                    // A remote tile whose stream stalls (backgrounded peer
                    // app, dead leg) must badge the frozen frame — same
                    // honesty rule as the 1:1 call view. The self preview
                    // stays unbadged: local capture state is visible anyway.
                    staleLabel: isSelf ? null : l.callVideoPaused,
                    mirrored:
                        isSelf && selfViewMirrored(screenSharing: media.screen),
                  );
                  final routes = directPeers;
                  if (routes == null || isSelf) return card(false);
                  return ValueListenableBuilder<Set<NodeId>>(
                    valueListenable: routes,
                    builder: (_, peers, _) =>
                        card(peers.contains(participant.nodeId)),
                  );
                },
              );
            },
          ),
        ),
        if (call.status == GroupCallStatus.ringing) ...[
          if (joinFailed)
            Semantics(
              liveRegion: true,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  l.groupCallConnectionFailed,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            ),
          _RingingControls(onAccept: onAccept, onDecline: onDecline),
        ] else
          _ActiveControls(
            call: call,
            isAdmin: isAdmin,
            onMic: onMic,
            onCamera: onCamera,
            onScreen: onScreen,
            onLeave: onLeave,
            onEndEveryone: onEndEveryone,
          ),
        const SizedBox(height: 24),
      ],
    );
  }

  static String _statusLabel(AppL10n l, GroupCallStatus status) =>
      switch (status) {
        GroupCallStatus.ringing => l.groupCallIncoming,
        GroupCallStatus.connecting => l.callConnecting,
        GroupCallStatus.active => l.callActive,
        GroupCallStatus.ended => l.callEnded,
      };
}

/// Content of the Android PiP window for a group call: the first remote
/// participant that is sending video (badged when its stream stalls), or an
/// opaque group-call cover. Never the room grid — and never the app UI.
class _GroupPipView extends StatelessWidget {
  const _GroupPipView({
    required this.call,
    required this.selfId,
    this.videoFrameFor,
  });

  final GroupCall call;
  final NodeId selfId;
  final ValueListenable<VeilVideoFrame?>? Function(NodeId)? videoFrameFor;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    GroupCallParticipant? source;
    ValueListenable<VeilVideoFrame?>? frames;
    for (final participant in call.participants.values) {
      if (participant.nodeId == selfId) continue;
      if (!(participant.media.video || participant.media.screen)) continue;
      frames = videoFrameFor?.call(participant.nodeId);
      if (frames == null) continue;
      source = participant;
      break;
    }
    final screen = source?.media.screen ?? false;
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Keep the renderer alive through a period without a video source.
          // A restarting camera must not reuse the frame from before the cover.
          CallVideoFrameView(
            enabled: frames != null,
            frameListenable: frames ?? const AlwaysStoppedAnimation(null),
            freshnessToken: (call.callId, source?.nodeId, screen),
            waitingLabel: screen ? l.callScreenWaiting : l.callVideoWaiting,
            staleLabel: l.callVideoPaused,
            placeholderIcon: screen
                ? Icons.screen_share_outlined
                : Icons.videocam_outlined,
            fit: BoxFit.cover,
          ),
          if (frames == null)
            const Center(
              child: Icon(
                Icons.groups_rounded,
                color: Colors.white38,
                size: 30,
              ),
            ),
        ],
      ),
    );
  }
}

class _ParticipantCard extends StatelessWidget {
  const _ParticipantCard({
    required this.participant,
    required this.direct,
    required this.label,
    required this.media,
    this.videoFrame,
    this.staleLabel,
    this.mirrored = false,
  });

  final GroupCallParticipant participant;
  final bool direct;
  final String label;
  final CallMedia media;
  final ValueListenable<VeilVideoFrame?>? videoFrame;
  final String? staleLabel;

  /// Own tile, own camera: shown mirrored, the same as the 1:1 self preview
  /// and as every mirror its owner has used. Never for a shared screen, and
  /// never for somebody else's tile — a remote face is not yours to flip.
  final bool mirrored;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final l = AppL10n.of(context);
    final frames = videoFrame;
    final showVideo = frames != null && (media.video || media.screen);
    return Semantics(
      label: label,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withValues(alpha: 0.78),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: Colors.white12),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(18),
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (frames != null)
                CallVideoFrameView(
                  // Keep the renderer mounted while the camera is off so it
                  // can discard the frame cached by the media engine.
                  enabled: showVideo,
                  mirrored: mirrored,
                  key: ValueKey('group-call-video-${participant.nodeId.short}'),
                  frameListenable: frames,
                  freshnessToken: (participant.nodeId.hex, media.screen),
                  waitingLabel: media.screen
                      ? l.callScreenWaiting
                      : l.callVideoWaiting,
                  staleLabel: staleLabel,
                  placeholderIcon: media.screen
                      ? Icons.screen_share_outlined
                      : Icons.videocam_outlined,
                  fit: BoxFit.cover,
                ),
              if (!showVideo)
                Center(
                  child: CircleAvatar(
                    radius: 28,
                    child: Text(
                      label.characters.first.toUpperCase(),
                      style: const TextStyle(fontSize: 22),
                    ),
                  ),
                ),
              if (media.screen)
                PositionedDirectional(
                  start: 8,
                  end: 8,
                  top: 8,
                  child: Align(
                    alignment: AlignmentDirectional.topStart,
                    child: Semantics(
                      label: l.callScreenOn,
                      liveRegion: true,
                      child: Container(
                        key: ValueKey(
                          'group-call-screen-badge-${participant.nodeId.short}',
                        ),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: scheme.primaryContainer.withValues(alpha: 0.9),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.screen_share,
                              size: 14,
                              color: scheme.onPrimaryContainer,
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                l.callScreenOn,
                                style: TextStyle(
                                  color: scheme.onPrimaryContainer,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              Align(
                alignment: Alignment.bottomCenter,
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(10, 20, 10, 9),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, Colors.black54],
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (direct)
                        Text(
                          l.callPathP2P,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                          ),
                        ),
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white),
                      ),
                      const SizedBox(height: 4),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _MediaDot(
                            icon: media.audio ? Icons.mic : Icons.mic_off,
                            enabled: media.audio,
                          ),
                          if (media.video)
                            const _MediaDot(
                              icon: Icons.videocam,
                              enabled: true,
                            ),
                          if (media.screen)
                            const _MediaDot(
                              icon: Icons.screen_share,
                              enabled: true,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MediaDot extends StatelessWidget {
  const _MediaDot({required this.icon, required this.enabled});
  final IconData icon;
  final bool enabled;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 3),
    child: Icon(
      icon,
      size: 17,
      color: enabled ? Colors.tealAccent : Colors.white38,
    ),
  );
}

class _RingingControls extends StatelessWidget {
  const _RingingControls({required this.onAccept, required this.onDecline});
  final VoidCallback? onAccept;
  final VoidCallback onDecline;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return CallControlDock(
      children: [
        CallControlAction(
          key: const ValueKey('group-call-decline'),
          icon: Icons.call_end,
          label: l.callDecline,
          destructive: true,
          onPressed: onDecline,
        ),
        CallControlAction(
          key: const ValueKey('group-call-accept'),
          icon: Icons.call,
          label: l.callAccept,
          positive: true,
          onPressed: onAccept,
        ),
      ],
    );
  }
}

class _ActiveControls extends StatelessWidget {
  const _ActiveControls({
    required this.call,
    required this.isAdmin,
    required this.onMic,
    required this.onCamera,
    required this.onScreen,
    required this.onLeave,
    required this.onEndEveryone,
  });

  final GroupCall call;
  final bool isAdmin;
  final VoidCallback onMic;
  final VoidCallback onCamera;
  final VoidCallback onScreen;
  final VoidCallback onLeave;
  final VoidCallback onEndEveryone;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return CallControlDock(
      children: [
        CallControlAction(
          key: const ValueKey('group-call-mic'),
          icon: call.micOn ? Icons.mic : Icons.mic_off,
          label: call.micOn ? l.callMicOn : l.callMicOff,
          onPressed: onMic,
        ),
        CallControlAction(
          key: const ValueKey('group-call-camera'),
          icon: call.cameraOn ? Icons.videocam : Icons.videocam_off,
          label: call.cameraOn ? l.callCameraOn : l.callCameraOff,
          onPressed: onCamera,
        ),
        if (call.media.video && (Platform.isMacOS || Platform.isAndroid))
          CallControlAction(
            key: const ValueKey('group-call-screen'),
            icon: call.screenOn ? Icons.stop_screen_share : Icons.screen_share,
            label: call.screenOn ? l.callScreenOn : l.callScreenOff,
            onPressed: onScreen,
          ),
        if (callAudioRouter.supportsPhoneRouting) const CallAudioRouteAction(),
        CallControlAction(
          key: const ValueKey('group-call-leave'),
          icon: Icons.call_end,
          label: l.groupCallLeave,
          destructive: true,
          onPressed: onLeave,
        ),
        if (isAdmin)
          CallControlAction(
            key: const ValueKey('group-call-end-everyone'),
            icon: Icons.group_off_outlined,
            label: l.groupCallEndEveryone,
            destructive: true,
            onPressed: onEndEveryone,
          ),
      ],
    );
  }
}

class GroupCallMiniView extends StatelessWidget {
  const GroupCallMiniView({
    super.key,
    required this.call,
    required this.title,
    required this.onExpand,
    required this.onLeave,
  });

  final GroupCall call;
  final String title;
  final VoidCallback onExpand;
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return Align(
      alignment: Alignment.bottomRight,
      child: Padding(
        padding: const EdgeInsets.only(right: 12, bottom: 92),
        child: SizedBox(
          width: 270,
          height: 76,
          child: Material(
            key: const ValueKey('group-call-mini'),
            color: Colors.black.withValues(alpha: 0.9),
            elevation: 10,
            borderRadius: BorderRadius.circular(16),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onExpand,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                child: Row(
                  children: [
                    const CircleAvatar(
                      radius: 20,
                      child: Icon(Icons.groups_rounded),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white),
                          ),
                          Text(
                            l.groupMembers(call.participants.length),
                            style: const TextStyle(
                              color: Colors.white60,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Semantics(
                      container: true,
                      label: l.groupCallExpand,
                      button: true,
                      child: IconButton(
                        color: Colors.white,
                        onPressed: onExpand,
                        icon: const Icon(Icons.open_in_full, size: 19),
                      ),
                    ),
                    Semantics(
                      container: true,
                      label: l.groupCallLeave,
                      button: true,
                      child: IconButton(
                        key: const ValueKey('group-call-mini-leave'),
                        color: Colors.redAccent,
                        onPressed: onLeave,
                        icon: const Icon(Icons.call_end, size: 20),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
