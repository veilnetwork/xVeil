import 'dart:collection';

/// Opt-in release instrumentation. No raw log, network API or automatic upload.
const kDiagnosticReportEnabled = bool.fromEnvironment('XVEIL_DIAGNOSTICS');

/// Source-owned labels only: neither event nor metric accepts user strings.
enum DiagnosticEvent {
  startup,
  lifecycle,
  onboardingBegin,
  containerOpen,
  onboardingSession,
  onboardingFailed,
  transportSent,
  transportFailed,
  transportReceived,
  messageAcknowledged,
  messageRetry,
  nativeSendFailed,
  callState,
  callRelayRecovery,
  callP2PUpgrade,
  callSignalSent,
  callSignalFailed,
  callSignalReceived,
  audioStart,
  mediaSample,
  videoDelivery,
  videoBudgetCut,
  videoHandoverBufferHold,
  videoPauseDecision,
  videoPauseApply,
  videoPauseRecovery,
  videoEncoderAudioDecision,
  videoResolutionProbe,
  videoDirectRecoveryProbe,
  videoResumeApply,
  downloadRetry,
  downloadParked,
  downloadFailed,
  downloadReceived,
  backgroundService,
  callEnded,
  p2pBootstrapSent,
  p2pBootstrapFailed,
  p2pBootstrapReceived,
  modelInventorySent,
  modelInventoryFailed,
  modelInventoryReceived,
  backgroundSnapshot,
  audioRoute,
  preferenceStoreFallback,
  microphonePermission,
  cameraPermission,
  networkChange,
  callAudioOutput,
  audioOutputSnapshot,
  microphoneControl,
  callSignalDecision,
  callHistoryRestore,
  callReplayRejected,
  cameraStart,
  folderSavedFailure,
  cameraStopped,
  spaceDiscoveryFailed,
  callAlert,
  callAlertDismissed,
  videoPreview,
  // code: observed=0, deadline=1, failure=2; background is the chosen fallback
  // or actual observation, not an OS window handle or user presentation data.
  callAlertWindowQuery,
  androidCameraPreview,
  notificationPermission,
  profilePreferencesOpenFailed,
  profilePreferencesReadFailed,
  // code: unreadable=0, busy=1.
  profileChoiceReadFailed,
  profilePreferencesFormatFailed,
  windowsRuntimeProfile,
  windowsRuntimeLocalAppData,
  windowsRuntimeProgramData,
  windowsRuntimeOverride,
  networkCostChange,
  fileServeStalled,
  fileTransferSample,
  // code: active call=0, stop pending=1; state is the local slot owner.
  callSetupBlocked,
  groupCallAdmissionTimeout,
  groupCallSetupTimeout,
  // code: calendar mismatch direction, not an identity or absolute timestamp.
  groupCallCalendarMismatch,
  callMediaControlFailed,
  inboundStreamFailed,
  transportEventRegistrationFailed,
  nativeSendRejected,
  filePullRouteRecovery,
  nativeRealtimeSendRejected,
  nativeKeyLookupFailure,
  nativeRealtimeKeyLookupFailure,
  nativeKeyDocumentQuery,
  nativeKeyRegistryQuery,
  nativeKeyCertificateQuery,
  nativeKeyDocumentSelection,
  nativeKeyRegistrySelection,
  nativeKeyCertificateSelection,
  nativeKeyDocumentAuthorization,
  nativeKeyPublication,
  nativeKeyCertificateRejection,
  mailboxBuild,
  ordinaryInboundAdmission,
  realtimeInboundAdmission,
  historyInboundAdmission,
  inboundAdmissionRefused,
  inboundStreamRegistered,
  nativeChatReceiveStatus,
  nativeRealtimeReceiveStatus,
  nativeMailboxReceiveStatus,
  nativeCapabilityReceiveStatus,
  nativeMediaReceiveStatus,
  nativeDaemonDeliveryStatus,
  nativeDaemonRealtimeDeliveryStatus,
  nativeDaemonMailboxDeliveryStatus,
  nativeDaemonCapabilityDeliveryStatus,
  nativeDaemonMediaDeliveryStatus,
  nativeDeliveryStages,
  nativeRatchetRecovery,
}

enum InboundStreamFailure {
  identityRegistration,
  siblingRegistration,
  realtimeRegistration,
  ordinaryStream,
  realtimeStream,
  identityClosed,
  siblingClosed,
  realtimeClosed,
}

enum DiagnosticIpcLane { chat, realtime, mailbox, capability, media }

enum DiagnosticInboundLane { ordinary, realtime, history }

/// Fixed outcomes, with refusal categories separated from normal settlement.
enum DiagnosticInboundOutcome {
  admitted,
  coalesced,
  settled,
  closed,
  frames,
  laneBytes,
  peerBytes,
  strangerBytes,
}

enum TransportEventSource { runtime, mailbox }

/// Stages on the optional call-key-authenticated media control lane.
enum CallMediaControlOperation { readiness, send, probe, receive }

enum SpaceDiscoveryFailureStage {
  transportUnavailable,
  routeResolve,
  searchInterface,
  subscriptions,
  memberships,
}

enum SpaceDiscoveryFailureKind {
  other,
  nodeUnavailable,
  nativeCall,
  invalidData,
  localState,
  binding,
}

/// Source-owned stages; never a device ID, label or native error string.
enum CameraStartOrigin {
  callStart,
  toggle,
  deviceSelection,
  recovery,
  channelAdmission,
  previousCameraClose,
}

enum AndroidCameraPreviewBackend { camera2, cameraX }

/// Append values to preserve the codes in exported reports.
enum CallRelayRecoveryOrigin {
  establishedAudioStalled,
  directSessionClosed,
  networkHandover,
  mediaReceiveDeadline,
  diagnostic,
}

/// Append values to preserve the codes in exported reports.
enum CallP2PUpgradeStage {
  offline,
  upgradeNotAllowed,
  routeOperationInProgress,
  retryCooldown,
  waitingForDiscovery,
  peerUnreachable,
  directSessionNotAdmitted,
  waitingForPeerReadiness,
  qualifyingCandidate,
  active,
  candidateRejected,
  failed,
  superseded,
  localPolicyRefused,
}

/// Append values to preserve the codes in exported reports.
enum VideoGrowthDecision {
  policyHold,
  awaitingDecoderProgress,
  nativeBudgetCooldown,
  draining,
  atCeiling,
  probeCooldown,
  proposed,
  awaitingAppliedBudget,
}

enum AndroidCameraPreviewLens { unknown, front, back, external }

enum FolderSavedDiagnosticAction { listing, exporting, discarding }

enum FileServeStallStage { manifest, sourceRead, payload, close }

enum FileServeStallCause {
  waitingForCredit,
  noWriteProgress,
  partialWrite,
  other,
}

/// Append values to preserve diagnostic codes. No native text or paths.
enum FolderSavedDiagnosticFailure {
  unavailable,
  busy,
  rootChanged,
  recovery,
  preparation,
  reading,
  publication,
  changed,
  destinationPermission,
  destinationOpen,
  destinationWrite,
  destinationFinish,
  other,
  cleanup,
}

enum DiagnosticMetric {
  code,
  transport,
  direction,
  endReason,
  video,
  state,
  success,
  durationMs,
  fileTxBytes,
  fileRxBytes,
  fileSourceReadUs,
  fileTransportWriteUs,
  fileDestinationWriteUs,
  fileTransportReadUs,
  fileTransportReadCalls,
  fileTransportReadBytes,
  fileCreditWaitUs,
  fileCreditWaitCalls,
  fileTxAnonymousBytes,
  fileTxSessionBytes,
  activeFileTransfers,
  anonymous,
  background,
  wantReply,
  attempt,
  sources,
  enabled,
  nodeUp,
  txPackets,
  rxPackets,
  audioTxPackets,
  audioPayloadBytes,
  audioPayloadPackets,
  audioPacketDurationMs,
  audioPacketizationHold,
  audioLongPacketsRequested,
  audioRxPackets,
  audioReceiveAgeMs,
  micMuted,
  audioDelayMs,
  audioRtpLagMs,
  audioRtpArrivalExcessMs,
  audioPressureDelayMs,
  audioInputDurationMs,
  audioRecoveryCount,
  audioDiscardedMs,
  audioLocalDamageWindowMs,
  audioPeerDamageWindowMs,
  audioRecoveryFallbackFrames,
  audioInsertedSamples,
  audioAcceleratedSamples,
  jitterMs,
  lossPercent,
  rttMs,
  txDrops,
  rxDrops,
  workerStalled,
  videoWorkerStalled,
  videoTxFps,
  videoRxFps,
  videoTxFrames,
  videoConfiguredFps,
  videoConfiguredBitrateBps,
  videoEncoderTargetBps,
  videoEncoderInputFrames,
  videoEncoderOutputFrames,
  videoEncoderQueueDrops,
  videoEncoderRateDrops,
  videoEncoderCongestionDrops,
  videoEncoderCodecDrops,
  videoEncoderAverageMs,
  videoEncoderCpuFpsLimit,
  videoEncoderBandwidthFpsLimit,
  videoEncoderLimitReason,
  videoSourceSinkFps,
  videoEncodedPixels,
  videoFramePixelCap,
  videoAudioFeedbackState,
  videoAudioPixelCuts,
  videoAudioPixelRecoveries,
  videoAudioRateRecoveries,
  videoAudioGrowthHolds,
  videoPacerDelayMs,
  videoRtpDrops,
  videoCaptureSubmittedFrames,
  videoCaptureProcessedFrames,
  videoCaptureReplacedFrames,
  videoAdmittedFrames,
  videoTxHolds75Ms,
  videoArrivalFrames,
  videoArrivalHolds75Ms,
  videoDeliveryHolds75Ms,
  videoRxFrames,
  videoSendPaused,
  concealedSamples,
  silentConcealedSamples,
  audioPayloadAgeMs,
  videoDeliveryPhase,
  videoGrowthDecision,
  videoDeliverySupported,
  videoDeliveryProbeConfirmed,
  videoDeliveryQueuePressure,
  videoDeliveryKbps,
  videoProbeIntervalMs,
  videoAppliedFps,
  videoSourceBudgetPressured,
  videoQuietPlayoutProbeEligible,
  videoRelayStartupProbeEligible,
  videoDirectHandoverProbeEligible,
  videoDirectRecoveryProbeEligible,
  videoDirectRecoveryPeerReportAgeMs,
  videoCutAudioUnverified,
  videoCutAudioInterruption,
  videoCutAudioAdmission,
  videoCutAudioRtpLoss,
  videoCutAudioDamage,
  videoCutAudioBuffer,
  videoCutVideoRtpLoss,
  videoCutVideoSourceDrop,
  videoCutVideoReceiverLoss,
  videoCutVideoQueuePressure,
  videoCutTransportPressure,
  videoPauseSharedSourcePressure,
  videoPauseRecoveryTrialFailed,
  videoPauseRecoveryProbeUnavailable,
  videoPauseRecoveryPlayoutUnverified,
  videoPauseRecoveryHeadroomInsufficient,
  videoPauseRecoveryStreak,
  videoPauseRecoveryWithoutRtt,
  videoPauseRecoveryAwaitingFeedback,
  videoPauseRecoveryAwaitingPeer,
  videoPauseRecoveryAudioFailure,
  videoPauseRecoveryBufferPressure,
  videoPauseRecoveryReceiveHold,
  videoPauseRecoveryUpstreamLagOnly,
  videoEncoderReserveUnfilled,
  videoPauseAudioTransmitDrop,
  videoPauseAudioInterruption,
  videoPauseLocalAudioInterruption,
  videoPausePeerAudioInterruption,
  videoPauseAudioRtpLoss,
  videoPausePeerAudioDamage,
  videoPauseLocalAudioDamage,
  videoPauseLocalBufferCeiling,
  videoPausePeerBufferCeiling,
  videoPauseLocalBufferGrowth,
  videoPausePeerBufferGrowth,
  videoPauseIncomingAudioGap,
  videoPauseTransmitLoss,
  videoPauseTransmitJitter,
  videoPauseRoundTripDelay,
  videoPausePeerAudioPressureDelayMs,
  origin,
  supported,
  serviceForeground,
  wakeLockHeld,
  nodeRetentionActive,
  interactive,
  powerSave,
  deviceIdle,
  batteryExempt,
  backgroundRestricted,
  audioInputLevelBand,
  audioOutputLevelBand,
  audioCaptureStartResult,
  audioPlayoutStartResult,
  speakerMuted,
  callVolumePercent,
  systemMicMuted,
  appAudioSessionState,
  outputVolumePercent,
  outputMuted,
  appOutputVolumePercent,
  appOutputMuted,
  outputIsDefault,
  outputIsCommunicationsDefault,
  outputDefaultsSame,
  audioAecEnabled,
  audioNsEnabled,
  audioAgcEnabled,
  audioTargetDelayMs,
  networkSnapshotAvailable,
  networkPresent,
  networkCapabilitiesAvailable,
  networkMetered,
  processNetworkBound,
  processNetworkIsDefault,
  networkWifi,
  networkCellular,
  networkVpn,
  networkInternet,
  networkValidated,
  networkNotSuspended,
  restrictBackgroundStatus,
  cameraCapturing,
  cameraCaptureStatus,
  cameraCaptureHresult,
  cameraCaptureReads,
  cameraCaptureSamples,
  cameraCaptureFrames,
  cameraCaptureDropped,
  localPreviewFrames,
  localPreviewReadErrors,
  remotePreviewReadErrors,
  localPreviewAgeMs,
  previewBackend,
  previewLens,
  previewQuarterTurns,
  previewExtraMirror,
  ancestorDepth,
  ancestorCause,
  runtimeDirectoryRefusal,
  keyLookupDocument,
  keyLookupRegistry,
  keyLookupCertificate,
  keyLookupExpired,
  keyLookupAuthorization,
  keyLookupNegativeCache,
  keyQuerySelected,
  keyQueryAdmitted,
  keyQueryValueReplies,
  keyQueryEmptyReplies,
  keyQueryTimeouts,
  keyQueryClosed,
  keyQueryRejected,
  keyCandidates,
  keyVerifiedCandidates,
  keyOlderCandidates,
  keyCheckpointPending,
  keyAuthorizationReady,
  keyPublicationSessions,
  keyPublicationLocalMask,
  keyPublicationOfferedOne,
  keyPublicationOfferedThree,
  inboundArrived,
  inboundAdmitted,
  inboundCoalesced,
  inboundRefused,
  inboundSettled,
  inboundQueuedFrames,
  inboundQueuedBytes,
  sdkReceived,
  sdkEnqueued,
  sdkQueueFull,
  sdkReceiverClosed,
  sdkEndpointMissing,
  sdkMalformed,
  daemonQueueFull,
  daemonReceiverClosed,
  daemonRegistryRefused,
  daemonReliableRefused,
  deliveryFamilyCertificates,
  deliveryFamilyNoHops,
  deliveryFamilySealed,
  deliveryFamilySourceAccepted,
  deliveryFamilySourceRejected,
  deliveryFamilySourceTimedOut,
  deliverySourceRelayAccepted,
  deliverySourceRelayRefused,
  deliveryForwardReceived,
  deliveryForwardExpired,
  deliveryTerminalReceived,
  deliveryTerminalOpenRefused,
  deliveryTerminalAppAccepted,
  deliveryTerminalAppRefused,
  deliveryEndpointMissing,
  deliveryEndpointFull,
  deliveryEndpointClosed,
  deliveryRelayAdmitted,
  deliveryRelayRefused,
  deliveryTerminalAdmissionDeferred,
  ratchetNoLocalInstance,
  ratchetWrongInstance,
  ratchetNoSession,
  ratchetSenderKeyChanged,
  ratchetWedgedDropped,
  ratchetPrologueRefused,
  ratchetMessageKeyUnavailable,
  ratchetAuthenticationFailed,
  ratchetSkipLimit,
  ratchetOpenBudgetRefused,
  ratchetOtherOpenRefused,
  ratchetFeedbackAttempted,
  ratchetFeedbackSignUnavailable,
  ratchetFeedbackAdmitted,
  ratchetFeedbackAdmissionFailed,
  ratchetFeedbackArrived,
  ratchetFeedbackQueueRefused,
  ratchetFeedbackDocumentUnavailable,
  ratchetFeedbackSignatureRefused,
  ratchetFeedbackAuthorizationRefused,
  ratchetFeedbackReplayRefused,
  ratchetFeedbackApplied,
  ratchetFeedbackForgottenChains,
  ratchetFeedbackSuppressed,


}

/// Bounded process-local evidence. Events use monotonic offsets and contain
/// no wall-clock time, peer/message/content identifiers, paths, names, device
/// labels or payloads.
/// Events survive screen changes but not process exit. Export is explicit.
class DiagnosticJournal {
  DiagnosticJournal({
    this.enabled = kDiagnosticReportEnabled,
    this.capacity = 360,
  }) : assert(capacity > 0);

  final bool enabled;
  final int capacity;
  final Stopwatch _clock = Stopwatch()..start();
  final _events = ListQueue<Map<String, Object>>();
  final _counts = <DiagnosticEvent, int>{};
  final _lastAt = <DiagnosticEvent, int>{};
  Map<String, Object>? _lastCallEnd;
  // Media traffic can evict the main ring before Settings opens. Retain only
  // a small phase tail, with the same enum/numeric allowlist and monotonic
  // offsets. It is process-wide, not an identifier-linked per-call history.
  static const _callStateHistoryCapacity = 12;
  final _callStates = ListQueue<Map<String, Object>>();
  final _lastEvidence = <DiagnosticEvent, Map<String, Object>>{};
  int _dropped = 0;

  void record(
    DiagnosticEvent event, {
    Map<DiagnosticMetric, num> values = const {},
    Duration minInterval = Duration.zero,
    bool retainLatestWhenSampled = false,
  }) {
    if (!enabled) return;
    _counts.update(event, (n) => n + 1, ifAbsent: () => 1);
    final at = _clock.elapsedMilliseconds;
    final last = _lastAt[event];
    final sampled = last != null && at - last < minInterval.inMilliseconds;
    if (sampled && !retainLatestWhenSampled) return;
    if (!sampled) _lastAt[event] = at;
    final row = <String, Object>{
      'elapsed_ms': at,
      'event': event.name,
      'values': {
        for (final entry in values.entries)
          if (entry.value.isFinite && entry.value.abs() <= 1000000000000)
            entry.key.name: entry.value,
      },
    };
    if (sampled) {
      // Counters can remain exact without putting every packet in the ring.
      if (_retainedEvidence.contains(event)) _lastEvidence[event] = row;
      return;
    }
    _events.add(row);
    if (event == DiagnosticEvent.callState) {
      _callStates.add(row);
      if (_callStates.length > _callStateHistoryCapacity) {
        _callStates.removeFirst();
      }
    }
    // A busy transport can fill the ring while the person opens Settings to
    // copy the report. Keep one identifier-free terminal cause until the next
    // call ends, the journal is cleared, or this process exits.
    if (event == DiagnosticEvent.callEnded) _lastCallEnd = row;
    if (_retainedEvidence.contains(event)) _lastEvidence[event] = row;
    if (_events.length > capacity) {
      _events.removeFirst();
      _dropped++;
    }
  }

  void recordCallMediaControlFailure(CallMediaControlOperation operation) =>
      record(
        DiagnosticEvent.callMediaControlFailed,
        values: {DiagnosticMetric.code: operation.index},
        minInterval: const Duration(seconds: 1),
      );

  void recordInboundAdmission(
    DiagnosticInboundLane lane,
    DiagnosticInboundOutcome outcome, {
    required int arrived,
    required int admitted,
    required int coalesced,
    required int refused,
    required int settled,
    required int queuedFrames,
    required int queuedBytes,
  }) {
    final event = switch (lane) {
      DiagnosticInboundLane.ordinary =>
        DiagnosticEvent.ordinaryInboundAdmission,
      DiagnosticInboundLane.realtime =>
        DiagnosticEvent.realtimeInboundAdmission,
      DiagnosticInboundLane.history => DiagnosticEvent.historyInboundAdmission,
    };
    final values = {
      DiagnosticMetric.code: outcome.index,
      DiagnosticMetric.inboundArrived: arrived,
      DiagnosticMetric.inboundAdmitted: admitted,
      DiagnosticMetric.inboundCoalesced: coalesced,
      DiagnosticMetric.inboundRefused: refused,
      DiagnosticMetric.inboundSettled: settled,
      DiagnosticMetric.inboundQueuedFrames: queuedFrames,
      DiagnosticMetric.inboundQueuedBytes: queuedBytes,
    };
    record(
      event,
      values: values,
      minInterval: const Duration(seconds: 1),
      retainLatestWhenSampled: true,
    );
    if (outcome.index >= DiagnosticInboundOutcome.closed.index) {
      record(
        DiagnosticEvent.inboundAdmissionRefused,
        values: {...values, DiagnosticMetric.transport: lane.index},
        minInterval: const Duration(seconds: 1),
        retainLatestWhenSampled: true,
      );
    }
  }

  void recordInboundStreamRegistered(InboundStreamFailure source) => record(
    DiagnosticEvent.inboundStreamRegistered,
    values: {DiagnosticMetric.code: source.index},
  );

  void recordInboundStreamFailure(InboundStreamFailure failure) => record(
    DiagnosticEvent.inboundStreamFailed,
    values: {DiagnosticMetric.code: failure.index},
    minInterval: const Duration(seconds: 1),
  );

  void recordTransportEventRegistrationFailure(TransportEventSource source) =>
      record(
        DiagnosticEvent.transportEventRegistrationFailed,
        values: {DiagnosticMetric.code: source.index},
        minInterval: const Duration(seconds: 1),
      );

  /// Latest connection-local cumulative receive outcomes. No per-message
  /// attribution or remote delivery receipt.
  void recordNativeReceiveStatus(
    int endReason,
    List<int> counters, {
    required bool realtime,
    DiagnosticIpcLane? lane,
  }) {
    if (!enabled ||
        endReason < 0 ||
        endReason > 8 ||
        counters.length != 6 ||
        counters.any((n) => n < 0 || n > 0xffffffff)) {
      return;
    }
    record(
      switch (lane ?? (realtime ? DiagnosticIpcLane.realtime : DiagnosticIpcLane.chat)) {
        DiagnosticIpcLane.chat => DiagnosticEvent.nativeChatReceiveStatus,
        DiagnosticIpcLane.realtime => DiagnosticEvent.nativeRealtimeReceiveStatus,
        DiagnosticIpcLane.mailbox => DiagnosticEvent.nativeMailboxReceiveStatus,
        DiagnosticIpcLane.capability => DiagnosticEvent.nativeCapabilityReceiveStatus,
        DiagnosticIpcLane.media => DiagnosticEvent.nativeMediaReceiveStatus,
      },
      values: {
        DiagnosticMetric.code: endReason,
        DiagnosticMetric.sdkReceived: counters[0],
        DiagnosticMetric.sdkEnqueued: counters[1],
        DiagnosticMetric.sdkQueueFull: counters[2],
        DiagnosticMetric.sdkReceiverClosed: counters[3],
        DiagnosticMetric.sdkEndpointMissing: counters[4],
        DiagnosticMetric.sdkMalformed: counters[5],
      },
      minInterval: const Duration(seconds: 1),
      retainLatestWhenSampled: true,
    );
  }

  void recordDaemonDeliveryStatus(DiagnosticIpcLane lane, List<int> counters) {
    if (counters.length != 4) return;
    record(switch (lane) {
      DiagnosticIpcLane.chat => DiagnosticEvent.nativeDaemonDeliveryStatus,
      DiagnosticIpcLane.realtime => DiagnosticEvent.nativeDaemonRealtimeDeliveryStatus,
      DiagnosticIpcLane.mailbox => DiagnosticEvent.nativeDaemonMailboxDeliveryStatus,
      DiagnosticIpcLane.capability => DiagnosticEvent.nativeDaemonCapabilityDeliveryStatus,
      DiagnosticIpcLane.media => DiagnosticEvent.nativeDaemonMediaDeliveryStatus,
    }, values: {
      DiagnosticMetric.transport: lane.index,
      DiagnosticMetric.daemonQueueFull: counters[0],
      DiagnosticMetric.daemonReceiverClosed: counters[1],
      DiagnosticMetric.daemonRegistryRefused: counters[2],
      DiagnosticMetric.daemonReliableRefused: counters[3],
    }, minInterval: const Duration(seconds: 1), retainLatestWhenSampled: true);
  }

  /// Cumulative independent native stage counters; not per-send receipts.
  void recordNativeDeliveryStages(List<int> counts) {
    const metrics = [
      DiagnosticMetric.deliveryFamilyCertificates,
      DiagnosticMetric.deliveryFamilyNoHops,
      DiagnosticMetric.deliveryFamilySealed,
      DiagnosticMetric.deliveryFamilySourceAccepted,
      DiagnosticMetric.deliveryFamilySourceRejected,
      DiagnosticMetric.deliveryFamilySourceTimedOut,
      DiagnosticMetric.deliverySourceRelayAccepted,
      DiagnosticMetric.deliverySourceRelayRefused,
      DiagnosticMetric.deliveryForwardReceived,
      DiagnosticMetric.deliveryForwardExpired,
      DiagnosticMetric.deliveryTerminalReceived,
      DiagnosticMetric.deliveryTerminalOpenRefused,
      DiagnosticMetric.deliveryTerminalAppAccepted,
      DiagnosticMetric.deliveryTerminalAppRefused,
      DiagnosticMetric.deliveryEndpointMissing,
      DiagnosticMetric.deliveryEndpointFull,
      DiagnosticMetric.deliveryEndpointClosed,
      DiagnosticMetric.deliveryRelayAdmitted,
      DiagnosticMetric.deliveryRelayRefused,
      DiagnosticMetric.deliveryTerminalAdmissionDeferred,
    ];
    if (!enabled || counts.length != metrics.length ||
        counts.any((n) => n < 0 || n > 0xffffffff)) {
      return;
    }
    record(DiagnosticEvent.nativeDeliveryStages, values: {
      for (var i = 0; i < metrics.length; i++) metrics[i]: counts[i],
    }, minInterval: const Duration(seconds: 1), retainLatestWhenSampled: true);
  }

  void recordNativeRatchetRecovery(List<int> counts) {
    const metrics = [
      DiagnosticMetric.ratchetNoLocalInstance,
      DiagnosticMetric.ratchetWrongInstance,
      DiagnosticMetric.ratchetNoSession,
      DiagnosticMetric.ratchetSenderKeyChanged,
      DiagnosticMetric.ratchetWedgedDropped,
      DiagnosticMetric.ratchetPrologueRefused,
      DiagnosticMetric.ratchetMessageKeyUnavailable,
      DiagnosticMetric.ratchetAuthenticationFailed,
      DiagnosticMetric.ratchetSkipLimit,
      DiagnosticMetric.ratchetOpenBudgetRefused,
      DiagnosticMetric.ratchetOtherOpenRefused,
      DiagnosticMetric.ratchetFeedbackAttempted,
      DiagnosticMetric.ratchetFeedbackSignUnavailable,
      DiagnosticMetric.ratchetFeedbackAdmitted,
      DiagnosticMetric.ratchetFeedbackAdmissionFailed,
      DiagnosticMetric.ratchetFeedbackArrived,
      DiagnosticMetric.ratchetFeedbackQueueRefused,
      DiagnosticMetric.ratchetFeedbackDocumentUnavailable,
      DiagnosticMetric.ratchetFeedbackSignatureRefused,
      DiagnosticMetric.ratchetFeedbackAuthorizationRefused,
      DiagnosticMetric.ratchetFeedbackReplayRefused,
      DiagnosticMetric.ratchetFeedbackApplied,
      DiagnosticMetric.ratchetFeedbackForgottenChains,
      DiagnosticMetric.ratchetFeedbackSuppressed,
    ];
    if (!enabled || counts.length != metrics.length ||
        counts.any((n) => n < 0 || n > 0xffffffff)) {
      return;
    }
    record(DiagnosticEvent.nativeRatchetRecovery, values: {
      for (var i = 0; i < metrics.length; i++) metrics[i]: counts[i],
    }, minInterval: const Duration(seconds: 1), retainLatestWhenSampled: true);
  }

  /// An asynchronous local-node send refusal is not a correlated delivery
  /// receipt. Export only the reason code; do not include any message or
  /// endpoint data, even when a native event offers extra fields.
  void recordNativeSendRejection(int code, {bool realtime = false}) {
    if (!enabled || code <= 0 || code > 0xffff) return;
    final event = realtime
        ? DiagnosticEvent.nativeRealtimeSendRejected
        : DiagnosticEvent.nativeSendRejected;
    final previous = _lastEvidence[event]?['values'];
    final same = previous is Map && previous['code'] == code;
    record(
      event,
      values: {DiagnosticMetric.code: code},
      minInterval: same ? const Duration(seconds: 1) : Duration.zero,
    );
  }

  /// Fixed local failure categories and cumulative resolver counters.
  /// No raw payload, identity or destination data is exported.
  void recordNativeKeyLookupFailure(
    int reason,
    List<int>? counters, {
    bool realtime = false,
  }) {
    if (!enabled || reason < 1 || reason > 4) return;
    const metrics = [
      DiagnosticMetric.keyLookupDocument,
      DiagnosticMetric.keyLookupRegistry,
      DiagnosticMetric.keyLookupCertificate,
      DiagnosticMetric.keyLookupExpired,
      DiagnosticMetric.keyLookupAuthorization,
      DiagnosticMetric.keyLookupNegativeCache,
    ];
    if (counters != null &&
        (counters.length != metrics.length ||
            counters.any((n) => n < 0 || n > 0xffffffff))) {
      return;
    }
    final event = realtime
        ? DiagnosticEvent.nativeRealtimeKeyLookupFailure
        : DiagnosticEvent.nativeKeyLookupFailure;
    final values = {
      DiagnosticMetric.code: reason,
      if (counters != null)
        for (var i = 0; i < metrics.length; i++) metrics[i]: counters[i],
    };
    final previous = _lastEvidence[event]?['values'];
    final same =
        previous is Map &&
        previous.length == values.length &&
        values.entries.every(
          (entry) => previous[entry.key.name] == entry.value,
        );
    record(
      event,
      values: values,
      minInterval: same ? const Duration(seconds: 1) : Duration.zero,
    );
  }

  /// A native broadcast stage observation (not correlated with a particular
  /// send). The source supplies only fixed categories and bounded integers.
  void recordNativeKeyDetail(int stage, int kind, List<int> counters) {
    if (!enabled ||
        counters.length != 7 ||
        counters.any((n) => n < 0 || n > 0xffffffff)) {
      return;
    }
    final event = switch ((stage, kind)) {
      (1, 1) => DiagnosticEvent.nativeKeyDocumentQuery,
      (2, 1) => DiagnosticEvent.nativeKeyRegistryQuery,
      (3, 1) => DiagnosticEvent.nativeKeyCertificateQuery,
      (1, 2) => DiagnosticEvent.nativeKeyDocumentSelection,
      (2, 2) => DiagnosticEvent.nativeKeyRegistrySelection,
      (3, 2) => DiagnosticEvent.nativeKeyCertificateSelection,
      (1, 3) => DiagnosticEvent.nativeKeyDocumentAuthorization,
      (4, 4) => DiagnosticEvent.nativeKeyPublication,
      (3, 5) => DiagnosticEvent.nativeKeyCertificateRejection,
      _ => null,
    };
    if (event == null) return;
    final metrics = switch (kind) {
      1 => const [
        DiagnosticMetric.keyQuerySelected,
        DiagnosticMetric.keyQueryAdmitted,
        DiagnosticMetric.keyQueryValueReplies,
        DiagnosticMetric.keyQueryEmptyReplies,
        DiagnosticMetric.keyQueryTimeouts,
        DiagnosticMetric.keyQueryClosed,
        DiagnosticMetric.keyQueryRejected,
      ],
      2 => const [
        DiagnosticMetric.keyCandidates,
        DiagnosticMetric.keyVerifiedCandidates,
        DiagnosticMetric.keyOlderCandidates,
      ],
      3 => const [
        DiagnosticMetric.keyCheckpointPending,
        DiagnosticMetric.keyAuthorizationReady,
      ],
      4 => const [
        DiagnosticMetric.keyPublicationSessions,
        DiagnosticMetric.keyPublicationLocalMask,
        DiagnosticMetric.keyPublicationOfferedOne,
        DiagnosticMetric.keyPublicationOfferedThree,
      ],
      5 => const [DiagnosticMetric.code],
      _ => const <DiagnosticMetric>[],
    };
    final values = {
      for (var i = 0; i < metrics.length; i++) metrics[i]: counters[i],
    };
    final previous = _lastEvidence[event]?['values'];
    final same =
        previous is Map &&
        previous.length == values.length &&
        values.entries.every(
          (entry) => previous[entry.key.name] == entry.value,
        );
    record(
      event,
      values: values,
      minInterval: same ? const Duration(seconds: 1) : Duration.zero,
    );
  }

  /// Native JSON can contain peer-keyed maps. Never copy it wholesale, recurse,
  /// stringify values or infer that an unknown numeric field is safe to export.
  void recordMediaStats(Map<String, dynamic> stats) {
    if (!enabled) return;
    record(
      DiagnosticEvent.mediaSample,
      values: {
        for (final entry in _mediaFields.entries)
          if (stats[entry.key] case final num number) entry.value: number,
        for (final entry in _mediaDiscreteFields.entries)
          if (stats[entry.key] case final int number)
            if (number >= entry.value.$2 && number <= entry.value.$3)
              entry.value.$1: number,
      },
      minInterval: const Duration(seconds: 5),
    );
  }

  /// Only an OS decision category; no rationale, URI, label or OS error text.
  void recordMediaPermission({required bool video, bool? granted}) {
    record(
      video
          ? DiagnosticEvent.cameraPermission
          : DiagnosticEvent.microphonePermission,
      values: {
        DiagnosticMetric.state: granted == null ? -1 : (granted ? 1 : 0),
      },
    );
  }

  /// OS flags are boolean-only; volume and policy codes are bounded. Do not
  /// stringify, recurse or export native keys from a newer/malformed plugin.
  void recordBackgroundState(Map<Object?, Object?>? state) {
    record(
      DiagnosticEvent.backgroundSnapshot,
      values: {
        DiagnosticMetric.supported: state == null ? 0 : 1,
        DiagnosticMetric.success: 1,
        if (state != null)
          for (final entry in _backgroundFields.entries)
            if (state[entry.key] case final bool value)
              entry.value: value ? 1 : 0,
        if (state?['callVolumePercent'] case final int volume)
          if (volume >= 0 && volume <= 100)
            DiagnosticMetric.callVolumePercent: volume,
        if (state?['restrictBackgroundStatus'] case final int policy)
          if (policy >= 1 && policy <= 3)
            DiagnosticMetric.restrictBackgroundStatus: policy,
      },
    );
  }

  static const _backgroundFields = {
    'serviceForeground': DiagnosticMetric.serviceForeground,
    'wakeLockHeld': DiagnosticMetric.wakeLockHeld,
    'nodeRetentionActive': DiagnosticMetric.nodeRetentionActive,
    'interactive': DiagnosticMetric.interactive,
    'powerSave': DiagnosticMetric.powerSave,
    'deviceIdle': DiagnosticMetric.deviceIdle,
    'batteryExempt': DiagnosticMetric.batteryExempt,
    'backgroundRestricted': DiagnosticMetric.backgroundRestricted,
    'systemMicMuted': DiagnosticMetric.systemMicMuted,
    'networkSnapshotAvailable': DiagnosticMetric.networkSnapshotAvailable,
    'networkPresent': DiagnosticMetric.networkPresent,
    'networkCapabilitiesAvailable':
        DiagnosticMetric.networkCapabilitiesAvailable,
    'networkMetered': DiagnosticMetric.networkMetered,
    'processNetworkBound': DiagnosticMetric.processNetworkBound,
    'processNetworkIsDefault': DiagnosticMetric.processNetworkIsDefault,
    'networkWifi': DiagnosticMetric.networkWifi,
    'networkCellular': DiagnosticMetric.networkCellular,
    'networkVpn': DiagnosticMetric.networkVpn,
    'networkInternet': DiagnosticMetric.networkInternet,
    'networkValidated': DiagnosticMetric.networkValidated,
    'networkNotSuspended': DiagnosticMetric.networkNotSuspended,
  };

  /// Only fixed protocol fields; no COM IDs, labels, paths or process IDs.
  /// Separate call/export evidence prevents a post-call empty session snapshot
  /// from overwriting the mixer state observed during the reported call.
  void recordAudioOutputState(
    Map<Object?, Object?>? state, {
    bool duringCall = false,
    bool failed = false,
  }) {
    final known = state?['schema'] == 'xveil-audio-output/1';
    final sessionState = state?['sessionState'];
    final validState =
        sessionState is int && sessionState >= 0 && sessionState <= 2;
    final single = known && validState && sessionState == 1;
    bool volumeValid(String key) =>
        state?[key] is int &&
        (state![key] as int) >= 0 &&
        (state[key] as int) <= 100;
    final complete =
        known &&
        validState &&
        state?['success'] == true &&
        (!single ||
            (volumeValid('outputVolumePercent') &&
                volumeValid('appVolumePercent') &&
                state?['outputMuted'] is bool &&
                state?['appMuted'] is bool));
    record(
      duringCall
          ? DiagnosticEvent.callAudioOutput
          : DiagnosticEvent.audioOutputSnapshot,
      values: {
        DiagnosticMetric.supported: known ? 1 : 0,
        DiagnosticMetric.success: !failed && complete ? 1 : 0,
        if (known) ...{
          for (final entry in _audioOutputBooleans.entries)
            if (single || entry.key == 'defaultOutputsSame')
              if (state?[entry.key] case final bool value)
                entry.value: value ? 1 : 0,
          for (final entry in _audioOutputNumbers.entries)
            if (single || entry.key == 'sessionState')
              if (state?[entry.key] case final int value)
                if (value >= 0 && value <= entry.value.$2)
                  entry.value.$1: value,
        },
      },
    );
  }

  static const _audioOutputBooleans = {
    'outputMuted': DiagnosticMetric.outputMuted,
    'appMuted': DiagnosticMetric.appOutputMuted,
    'usesDefaultOutput': DiagnosticMetric.outputIsDefault,
    'usesCommunicationsOutput': DiagnosticMetric.outputIsCommunicationsDefault,
    'defaultOutputsSame': DiagnosticMetric.outputDefaultsSame,
  };
  static const _audioOutputNumbers = {
    'sessionState': (DiagnosticMetric.appAudioSessionState, 2),
    'outputVolumePercent': (DiagnosticMetric.outputVolumePercent, 100),
    'appVolumePercent': (DiagnosticMetric.appOutputVolumePercent, 100),
  };

  // Read actual native configuration; absent fields in older libraries remain
  // absent. A stored intent is not evidence that processing was enabled.
  static const _audioStartFields = {
    'audio_aec_enabled': (DiagnosticMetric.audioAecEnabled, -1, 1),
    'audio_ns_enabled': (DiagnosticMetric.audioNsEnabled, -1, 1),
    'audio_agc_enabled': (DiagnosticMetric.audioAgcEnabled, -1, 1),
    'audio_capture_start_result': (
      DiagnosticMetric.audioCaptureStartResult,
      -1,
      1,
    ),
    'audio_playout_start_result': (
      DiagnosticMetric.audioPlayoutStartResult,
      -1,
      1,
    ),
  };

  static const _mediaDiscreteFields = {
    ..._audioStartFields,
    ..._cameraCaptureFields,
    'video_audio_feedback_state': (
      DiagnosticMetric.videoAudioFeedbackState,
      -1,
      1,
    ),
    'video_encoder_cpu_fps_limit': (
      DiagnosticMetric.videoEncoderCpuFpsLimit,
      0,
      1,
    ),
    'video_encoder_bw_fps_limit': (
      DiagnosticMetric.videoEncoderBandwidthFpsLimit,
      0,
      1,
    ),
    'video_encoder_limit_reason': (
      DiagnosticMetric.videoEncoderLimitReason,
      0,
      3,
    ),
    // Receiver reserve, not network RTT or a user-selected send interval.
    'audio_jb_target_ms': (DiagnosticMetric.audioTargetDelayMs, -1, 60000),
    // Distinguish current playout from the relative RTP age used for pressure.
    'audio_rtp_lag_ms': (DiagnosticMetric.audioRtpLagMs, -1, 60000),
    'audio_rtp_arrival_excess_ms': (
      DiagnosticMetric.audioRtpArrivalExcessMs,
      -1,
      60000,
    ),
    'audio_pressure_delay_ms': (
      DiagnosticMetric.audioPressureDelayMs,
      -1,
      60000,
    ),
    // Cumulative audio supplied to the send stream before encoding.
    'audio_input_duration_ms': (
      DiagnosticMetric.audioInputDurationMs,
      0,
      1000000000,
    ),
    'audio_input_level_band': (DiagnosticMetric.audioInputLevelBand, -1, 5),
    'audio_output_level_band': (DiagnosticMetric.audioOutputLevelBand, -1, 5),
    'speaker_muted': (DiagnosticMetric.speakerMuted, 0, 1),
    'camera_capturing': (DiagnosticMetric.cameraCapturing, -1, 1),
  };

  // Source-owned MF stages and counts, not native JSON copied wholesale.
  // Status -1 / HRESULT -1 means unavailable, never a proven source failure.
  static const _cameraCaptureFields = {
    'camera_capture_status': (DiagnosticMetric.cameraCaptureStatus, -1, 10),
    'camera_capture_hresult': (
      DiagnosticMetric.cameraCaptureHresult,
      -1,
      0xffffffff,
    ),
    'camera_capture_reads': (
      DiagnosticMetric.cameraCaptureReads,
      0,
      1000000000,
    ),
    'camera_capture_samples': (
      DiagnosticMetric.cameraCaptureSamples,
      0,
      1000000000,
    ),
    'camera_capture_frames': (
      DiagnosticMetric.cameraCaptureFrames,
      0,
      1000000000,
    ),
    'camera_capture_dropped': (
      DiagnosticMetric.cameraCaptureDropped,
      0,
      1000000000,
    ),
  };

  /// A failed start can end before the periodic media sample. Keep the two
  /// device outcomes immediately; never copy the rest of a native snapshot.
  void recordAudioStart({
    required bool success,
    Map<String, dynamic> stats = const {},
  }) {
    record(
      DiagnosticEvent.audioStart,
      values: {
        DiagnosticMetric.success: success ? 1 : 0,
        for (final entry in _audioStartFields.entries)
          if (stats[entry.key] case final int value)
            if (value >= entry.value.$2 && value <= entry.value.$3)
              entry.value.$1: value,
      },
    );
  }

  /// Desktop Dart/native preview boundary, not proof that pixels were painted,
  /// encoded or delivered. Counts restart with the owned frame pump; no camera
  /// labels, exception text, frame bytes or native timestamps enter this API.
  void recordDesktopVideoPreview({
    required bool cameraExpected,
    required bool framePumpRunning,
    required int frames,
    required int localReadErrors,
    required int remoteReadErrors,
    int? lastFrameAgeMs,
  }) {
    if (!enabled) return;
    record(
      DiagnosticEvent.videoPreview,
      values: {
        DiagnosticMetric.enabled: cameraExpected ? 1 : 0,
        DiagnosticMetric.state: framePumpRunning ? 1 : 0,
        DiagnosticMetric.localPreviewFrames: frames.clamp(0, 1000000000),
        DiagnosticMetric.localPreviewReadErrors: localReadErrors.clamp(
          0,
          1000000000,
        ),
        DiagnosticMetric.remotePreviewReadErrors: remoteReadErrors.clamp(
          0,
          1000000000,
        ),
        if (lastFrameAgeMs != null && lastFrameAgeMs >= 0)
          DiagnosticMetric.localPreviewAgeMs: lastFrameAgeMs.clamp(0, 600000),
      },
    );
  }

  /// Configuration handed to the self-preview. The Camera2 values describe
  /// Flutter's extra transforms, independent of the camera producer matrix.
  void recordAndroidCameraPreview({
    required AndroidCameraPreviewBackend backend,
    required AndroidCameraPreviewLens lens,
    int? quarterTurns,
    bool? extraMirror,
  }) {
    record(
      DiagnosticEvent.androidCameraPreview,
      values: {
        DiagnosticMetric.previewBackend: backend.index,
        DiagnosticMetric.previewLens: lens.index,
        if (quarterTurns != null && quarterTurns >= 0 && quarterTurns <= 3)
          DiagnosticMetric.previewQuarterTurns: quarterTurns,
        if (extraMirror != null)
          DiagnosticMetric.previewExtraMirror: extraMirror ? 1 : 0,
      },
    );
  }

  void recordCameraStart({
    required bool success,
    required CameraStartOrigin origin,
    Map<String, dynamic> stats = const {},
  }) {
    record(
      DiagnosticEvent.cameraStart,
      values: {
        DiagnosticMetric.success: success ? 1 : 0,
        DiagnosticMetric.origin: origin.index,
        for (final entry in _cameraCaptureFields.entries)
          if (stats[entry.key] case final int number)
            if (number >= entry.value.$2 && number <= entry.value.$3)
              entry.value.$1: number,
      },
    );
  }

  void recordCameraStopped(Map<String, dynamic> stats) => record(
    DiagnosticEvent.cameraStopped,
    values: {
      DiagnosticMetric.cameraCapturing: 0,
      for (final entry in _cameraCaptureFields.entries)
        if (stats[entry.key] case final int number)
          if (number >= entry.value.$2 && number <= entry.value.$3)
            entry.value.$1: number,
    },
  );

  void recordFolderSavedFailure({
    required FolderSavedDiagnosticAction action,
    required FolderSavedDiagnosticFailure failure,
  }) {
    record(
      DiagnosticEvent.folderSavedFailure,
      values: {
        DiagnosticMetric.origin: action.index,
        DiagnosticMetric.code: failure.index,
        DiagnosticMetric.success: 0,
      },
    );
  }

  /// Diagnose the sender's last stall without a file size, path or peer ID.
  void recordFileServeStall(
    FileServeStallStage stage,
    FileServeStallCause cause,
  ) {
    record(
      DiagnosticEvent.fileServeStalled,
      values: {
        DiagnosticMetric.state: stage.index,
        DiagnosticMetric.code: cause.index,
      },
    );
  }

  /// Recovery decision for a failed direct file stream. Only numeric evidence
  /// is retained: state 1 = same direct route, 0 = alternate; code 1 = timeout,
  /// 0 = other interruption. Progress counts newly verified bytes.
  void recordFilePullRouteRecovery({
    required bool retryDirect,
    required bool timedOut,
    required int verifiedBytes,
  }) => record(
    DiagnosticEvent.filePullRouteRecovery,
    values: {
      DiagnosticMetric.state: retryDirect ? 1 : 0,
      DiagnosticMetric.code: timedOut ? 1 : 0,
      DiagnosticMetric.fileRxBytes: verifiedBytes,
    },
  );

  /// Coarse source-owned codes only: no query, route hash, identity or error
  /// message is accepted by this API or retained in the exported report.
  void recordSpaceDiscoveryFailure({
    required SpaceDiscoveryFailureStage stage,
    required SpaceDiscoveryFailureKind failure,
  }) => record(
    DiagnosticEvent.spaceDiscoveryFailed,
    values: {
      DiagnosticMetric.state: stage.index,
      DiagnosticMetric.code: failure.index,
      DiagnosticMetric.success: 0,
    },
  );

  // Busy network traffic must not erase the last audio/OS/setup evidence while
  // the user navigates to export. Fixed cardinality, process-local only.
  static const _retainedEvidence = {
    DiagnosticEvent.callAlertWindowQuery,
    DiagnosticEvent.callAlert,
    DiagnosticEvent.spaceDiscoveryFailed,
    DiagnosticEvent.callHistoryRestore,
    DiagnosticEvent.callSetupBlocked,
    DiagnosticEvent.groupCallAdmissionTimeout,
    DiagnosticEvent.groupCallSetupTimeout,
    DiagnosticEvent.groupCallCalendarMismatch,
    DiagnosticEvent.callRelayRecovery,
    DiagnosticEvent.callMediaControlFailed,
    DiagnosticEvent.inboundStreamFailed,
    DiagnosticEvent.transportEventRegistrationFailed,
    DiagnosticEvent.nativeSendRejected,
    DiagnosticEvent.nativeRealtimeSendRejected,
    DiagnosticEvent.nativeKeyLookupFailure,
    DiagnosticEvent.nativeRealtimeKeyLookupFailure,
    DiagnosticEvent.nativeKeyDocumentQuery,
    DiagnosticEvent.nativeKeyRegistryQuery,
    DiagnosticEvent.nativeKeyCertificateQuery,
    DiagnosticEvent.nativeKeyDocumentSelection,
    DiagnosticEvent.nativeKeyRegistrySelection,
    DiagnosticEvent.nativeKeyCertificateSelection,
    DiagnosticEvent.nativeKeyDocumentAuthorization,
    DiagnosticEvent.nativeKeyPublication,
    DiagnosticEvent.nativeKeyCertificateRejection,
    DiagnosticEvent.mailboxBuild,
    DiagnosticEvent.ordinaryInboundAdmission,
    DiagnosticEvent.realtimeInboundAdmission,
    DiagnosticEvent.historyInboundAdmission,
    DiagnosticEvent.inboundAdmissionRefused,
    DiagnosticEvent.inboundStreamRegistered,
    DiagnosticEvent.nativeChatReceiveStatus,
    DiagnosticEvent.nativeRealtimeReceiveStatus,
    DiagnosticEvent.nativeMailboxReceiveStatus,
    DiagnosticEvent.nativeCapabilityReceiveStatus,
    DiagnosticEvent.nativeMediaReceiveStatus,
    DiagnosticEvent.nativeDaemonDeliveryStatus,
    DiagnosticEvent.nativeDaemonRealtimeDeliveryStatus,
    DiagnosticEvent.nativeDaemonMailboxDeliveryStatus,
    DiagnosticEvent.nativeDaemonCapabilityDeliveryStatus,
    DiagnosticEvent.nativeDaemonMediaDeliveryStatus,
    DiagnosticEvent.nativeDeliveryStages,
    DiagnosticEvent.nativeRatchetRecovery,
    DiagnosticEvent.callP2PUpgrade,
    DiagnosticEvent.mediaSample,
    DiagnosticEvent.videoDelivery,
    DiagnosticEvent.videoBudgetCut,
    DiagnosticEvent.videoPauseDecision,
    DiagnosticEvent.videoPauseApply,
    DiagnosticEvent.videoPauseRecovery,
    DiagnosticEvent.videoEncoderAudioDecision,
    DiagnosticEvent.videoResolutionProbe,
    DiagnosticEvent.videoDirectRecoveryProbe,
    DiagnosticEvent.videoResumeApply,
    DiagnosticEvent.audioStart,
    DiagnosticEvent.cameraStart,
    DiagnosticEvent.cameraStopped,
    DiagnosticEvent.videoPreview,
    DiagnosticEvent.androidCameraPreview,
    DiagnosticEvent.folderSavedFailure,
    DiagnosticEvent.fileServeStalled,
    DiagnosticEvent.filePullRouteRecovery,
    DiagnosticEvent.fileTransferSample,
    DiagnosticEvent.audioRoute,
    DiagnosticEvent.backgroundSnapshot,
    DiagnosticEvent.backgroundService,
    DiagnosticEvent.onboardingBegin,
    DiagnosticEvent.containerOpen,
    DiagnosticEvent.onboardingSession,
    DiagnosticEvent.onboardingFailed,
    DiagnosticEvent.preferenceStoreFallback,
    DiagnosticEvent.profilePreferencesOpenFailed,
    DiagnosticEvent.profilePreferencesReadFailed,
    DiagnosticEvent.profileChoiceReadFailed,
    DiagnosticEvent.profilePreferencesFormatFailed,
    DiagnosticEvent.windowsRuntimeProfile,
    DiagnosticEvent.windowsRuntimeLocalAppData,
    DiagnosticEvent.windowsRuntimeProgramData,
    DiagnosticEvent.windowsRuntimeOverride,
    DiagnosticEvent.microphonePermission,
    DiagnosticEvent.cameraPermission,
    DiagnosticEvent.notificationPermission,
    DiagnosticEvent.networkChange,
    DiagnosticEvent.networkCostChange,
    DiagnosticEvent.callAudioOutput,
    DiagnosticEvent.audioOutputSnapshot,
    DiagnosticEvent.microphoneControl,
  };

  /// Source-controller state, sampled after applying the current observation.
  /// Phase codes: startup=0, drain=1, cruise=2, probe=3. No history, peer maps
  /// or native clocks are copied. Unknown fields and malformed values stay out.
  void recordVideoDelivery(
    Map<String, Object?> snapshot, {
    VideoGrowthDecision? growthDecision,
    double? appliedFps,
    bool? sourceBudgetPressured,
  }) {
    if (!enabled) return;
    final phase = switch (snapshot['phase']) {
      'startup' => 0,
      'drain' => 1,
      'cruise' => 2,
      'probe' => 3,
      _ => null,
    };
    final kbps = snapshot['delivery_kbps'];
    final interval = snapshot['probe_interval_ms'];
    record(
      DiagnosticEvent.videoDelivery,
      values: {
        DiagnosticMetric.videoDeliveryPhase: ?phase,
        DiagnosticMetric.videoGrowthDecision: ?growthDecision?.index,
        for (final entry in _videoDeliveryBooleans.entries)
          if (snapshot[entry.key] case final bool flag)
            entry.value: flag ? 1 : 0,
        if (kbps is num && kbps.isFinite && kbps >= 0 && kbps <= 1000000)
          DiagnosticMetric.videoDeliveryKbps: kbps,
        if (interval is int && interval >= 950 && interval <= 3000)
          DiagnosticMetric.videoProbeIntervalMs: interval,
        if (appliedFps != null && appliedFps > 0 && appliedFps <= 60)
          DiagnosticMetric.videoAppliedFps: appliedFps,
        if (sourceBudgetPressured != null)
          DiagnosticMetric.videoSourceBudgetPressured:
              sourceBudgetPressured ? 1 : 0,
      },
      minInterval: const Duration(seconds: 5),
    );
  }

  static const _videoDeliveryBooleans = {
    'supported': DiagnosticMetric.videoDeliverySupported,
    'probe_confirmed': DiagnosticMetric.videoDeliveryProbeConfirmed,
    'queue_pressure': DiagnosticMetric.videoDeliveryQueuePressure,
    'quiet_playout_probe_eligible':
        DiagnosticMetric.videoQuietPlayoutProbeEligible,
    'relay_startup_probe_eligible':
        DiagnosticMetric.videoRelayStartupProbeEligible,
    'direct_handover_probe_eligible':
        DiagnosticMetric.videoDirectHandoverProbeEligible,
    'direct_recovery_probe_eligible':
        DiagnosticMetric.videoDirectRecoveryProbeEligible,
  };

  static const _mediaFields = {
    'tx_pkts': DiagnosticMetric.txPackets,
    'rx_pkts': DiagnosticMetric.rxPackets,
    'audio_tx_pkts': DiagnosticMetric.audioTxPackets,
    'audio_tx_payload_bytes': DiagnosticMetric.audioPayloadBytes,
    'audio_tx_payload_pkts': DiagnosticMetric.audioPayloadPackets,
    'audio_tx_packet_duration_ms': DiagnosticMetric.audioPacketDurationMs,
    'audio_packetization_video_hold': DiagnosticMetric.audioPacketizationHold,
    'audio_packetization_long_requested':
        DiagnosticMetric.audioLongPacketsRequested,
    'audio_rx_pkts': DiagnosticMetric.audioRxPackets,
    'audio_rx_native_age_ms': DiagnosticMetric.audioReceiveAgeMs,
    'mic_muted': DiagnosticMetric.micMuted,
    'audio_delay_ms': DiagnosticMetric.audioDelayMs,
    'audio_latency_recovery_count': DiagnosticMetric.audioRecoveryCount,
    'audio_latency_discarded_ms': DiagnosticMetric.audioDiscardedMs,
    'audio_local_soft_loss_window_ms':
        DiagnosticMetric.audioLocalDamageWindowMs,
    'audio_peer_soft_loss_window_ms': DiagnosticMetric.audioPeerDamageWindowMs,
    'audio_latency_fallback_frames':
        DiagnosticMetric.audioRecoveryFallbackFrames,
    'audio_inserted_samples_for_deceleration':
        DiagnosticMetric.audioInsertedSamples,
    'audio_removed_samples_for_acceleration':
        DiagnosticMetric.audioAcceleratedSamples,
    'jitter_ms': DiagnosticMetric.jitterMs,
    'loss_pct': DiagnosticMetric.lossPercent,
    'rtt_ms': DiagnosticMetric.rttMs,
    'tx_drops': DiagnosticMetric.txDrops,
    'rx_drops': DiagnosticMetric.rxDrops,
    'worker_stalled': DiagnosticMetric.workerStalled,
    'video_worker_stalled': DiagnosticMetric.videoWorkerStalled,
    'video_tx_fps': DiagnosticMetric.videoTxFps,
    'video_rx_deliver_fps': DiagnosticMetric.videoRxFps,
    'video_tx_frames': DiagnosticMetric.videoTxFrames,
    'max_fps': DiagnosticMetric.videoConfiguredFps,
    'target_bitrate_bps': DiagnosticMetric.videoConfiguredBitrateBps,
    'video_encoder_target_bps': DiagnosticMetric.videoEncoderTargetBps,
    'video_encoder_input_frames': DiagnosticMetric.videoEncoderInputFrames,
    'video_encoder_output_frames': DiagnosticMetric.videoEncoderOutputFrames,
    'video_encoder_drop_queue': DiagnosticMetric.videoEncoderQueueDrops,
    'video_encoder_drop_rate': DiagnosticMetric.videoEncoderRateDrops,
    'video_encoder_drop_congestion':
        DiagnosticMetric.videoEncoderCongestionDrops,
    'video_encoder_drop_codec': DiagnosticMetric.videoEncoderCodecDrops,
    'video_encoder_avg_ms': DiagnosticMetric.videoEncoderAverageMs,
    'video_source_sink_fps': DiagnosticMetric.videoSourceSinkFps,
    'video_frame_encoded_pixels': DiagnosticMetric.videoEncodedPixels,
    'video_frame_pixel_cap': DiagnosticMetric.videoFramePixelCap,
    'video_audio_pixel_cuts': DiagnosticMetric.videoAudioPixelCuts,
    'video_audio_pixel_recoveries': DiagnosticMetric.videoAudioPixelRecoveries,
    'video_audio_rate_recoveries': DiagnosticMetric.videoAudioRateRecoveries,
    'video_audio_growth_holds': DiagnosticMetric.videoAudioGrowthHolds,
    'pacer_delay_ms': DiagnosticMetric.videoPacerDelayMs,
    'video_tx_rtp_drops': DiagnosticMetric.videoRtpDrops,
    'android420_submitted': DiagnosticMetric.videoCaptureSubmittedFrames,
    'android420_processed': DiagnosticMetric.videoCaptureProcessedFrames,
    'android420_replaced': DiagnosticMetric.videoCaptureReplacedFrames,
    'video_tx_admitted_frame_markers': DiagnosticMetric.videoAdmittedFrames,
    'video_tx_holds_75ms': DiagnosticMetric.videoTxHolds75Ms,
    'video_rx_arrival_frames': DiagnosticMetric.videoArrivalFrames,
    'video_rx_arrival_holds_75ms': DiagnosticMetric.videoArrivalHolds75Ms,
    'video_rx_deliver_holds_75ms': DiagnosticMetric.videoDeliveryHolds75Ms,
    'video_rx_deliver_frames': DiagnosticMetric.videoRxFrames,
    'video_send_paused': DiagnosticMetric.videoSendPaused,
    'audio_concealed_samples': DiagnosticMetric.concealedSamples,
    'audio_silent_concealed_samples': DiagnosticMetric.silentConcealedSamples,
    'audio_tx_payload_age_ms': DiagnosticMetric.audioPayloadAgeMs,
  };

  // A single, freshly sampled clock reading in an explicitly exported report.
  // Do not retain wall-clock readings with events or query any network service.
  static Map<String, int> _systemClockSnapshot() {
    final now = DateTime.now();
    return {
      'unix_seconds': now.millisecondsSinceEpoch ~/ 1000,
      'utc_offset_minutes': now.timeZoneOffset.inMinutes,
    };
  }

  Map<String, Object> toJson({bool includeSystemClock = false}) => {
    'schema': 'xveil-diagnostics/1',
    // Unlike the schema (also used by ordinary error reports), this constant
    // exists in AOT only when the release instrumentation was compiled in.
    if (kDiagnosticReportEnabled) 'build_mode': 'xveil-diagnostics-enabled/1',
    'enabled': enabled,
    if (enabled && includeSystemClock) 'system_clock': _systemClockSnapshot(),
    'retention': 'memory-until-process-exit',
    'dropped_events': _dropped,
    'counts': {
      for (final entry in _counts.entries) entry.key.name: entry.value,
    },
    'last_evidence': {
      for (final entry in _lastEvidence.entries)
        entry.key.name: {
          ...entry.value,
          'values': {...entry.value['values'] as Map},
        },
    },
    if (_lastCallEnd case final last?)
      'last_call_end': {
        ...last,
        'values': {...last['values'] as Map},
      },
    if (_callStates.isNotEmpty)
      'call_state_history': [
        for (final row in _callStates)
          {
            ...row,
            'values': {...row['values'] as Map},
          },
      ],
    // Export snapshots; callers cannot mutate the journal through the report.
    'events': [
      for (final e in _events)
        {
          ...e,
          'values': {...e['values'] as Map},
        },
    ],
  };

  void clear() {
    _events.clear();
    _counts.clear();
    _lastAt.clear();
    _lastCallEnd = null;
    _callStates.clear();
    _lastEvidence.clear();
    _dropped = 0;
    _clock.reset();
  }
}

final diagnosticJournal = DiagnosticJournal();
