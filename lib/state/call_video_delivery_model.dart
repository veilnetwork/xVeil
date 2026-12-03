import 'dart:math' as math;

import '../core/diagnostic_journal.dart';

typedef CallVideoBudget = ({int maxBitrateKbps, double maxFps});

enum CallVideoDeliveryPhase { startup, drain, cruise, probe }

/// BBR-inspired source search, not a replacement for transport congestion
/// control. Only authenticated remote decoder progress funds a new probe.
/// Rate samples are bounded by production, so ACK compression cannot invent
/// capacity. Low application-limited samples never erase the recent maximum.
class CallVideoDeliveryModel {
  static const _maximumVideoDelayMs = 500;
  final _peers = <String, _DeliverySample>{};
  final _senderWatermarks = <String, (int, int, int)>{};
  final _barriers = <String, (int, int, int)>{};
  final _rates = <(DateTime, double)>[];
  final _qualified = <String>{};
  final _streamEpochs = <String, String>{};
  CallVideoDeliveryPhase phase = CallVideoDeliveryPhase.startup;
  DateTime? _lastApply, _drainUntil, _nextProbe;
  Duration? _measuredProbeInterval;
  Duration get _probeInterval =>
      _measuredProbeInterval ?? const Duration(seconds: 3);
  int? _route;
  String? _membership;
  bool supported = false, queuePressure = false, _credit = false;
  int generation = 0;
  double deliveryKbps = 0;
  VideoGrowthDecision? _growthDecision;

  /// Let the acknowledged reduction drain before reacting to another video
  /// loss observation. Audio protection remains independent of this interval.
  bool draining(DateTime now) =>
      _drainUntil != null &&
      _lastApply != null &&
      !now.isBefore(_lastApply!) &&
      now.isBefore(_drainUntil!);

  void reset() {
    generation++;
    _peers.clear();
    _senderWatermarks.clear();
    _barriers.clear();
    _qualified.clear();
    _streamEpochs.clear();
    _rates.clear();
    supported = queuePressure = _credit = false;
    deliveryKbps = 0;
    _growthDecision = null;
    phase = CallVideoDeliveryPhase.startup;
    _lastApply = _drainUntil = _nextProbe = null;
    _measuredProbeInterval = null;
    _route = null;
    _membership = null;
  }

  void observe(
    Map<String, dynamic> stats,
    DateTime now,
    int expectedPeers, {
    bool sourcePaused = false,
    int? rttMs,
  }) {
    queuePressure = _credit = false;
    _growthDecision = null;
    if (sourcePaused) {
      _qualified.clear();
      _barriers.addAll(_senderWatermarks);
    }
    final raw = stats['video_delivery_peers'];
    if (raw is! Map) return;
    final names = raw.keys.whereType<String>().toList()..sort();
    final epochs = <String, String>{};
    for (final name in names) {
      final peer = raw[name];
      epochs[name] = peer is Map && peer.isNotEmpty
          ? '${peer['route_epoch']}:${peer['source_epoch']}'
          : _streamEpochs[name] ?? 'null:null';
    }
    final membership = names.map((n) => '$n:${epochs[n]}').join(',');
    final route = stats['video_rtt_route_epoch'];
    if ((_route != null && route != _route) ||
        (_membership != null && membership != _membership) ||
        (_lastApply != null && now.isBefore(_lastApply!))) {
      reset();
    }
    _membership = membership;
    _streamEpochs
      ..clear()
      ..addAll(epochs);
    _route = route is int ? route : null;
    // A causal decoder ACK closes each probe; keep at least two measured
    // round trips between cruise probes, with the native 950ms pacing floor.
    // While RTT is unknown, use the conservative interval for this sample.
    // Only measured waits can extend the deadline for subsequent samples.
    final measuredInterval = rttMs != null && rttMs > 0 && rttMs <= 60000
        ? Duration(milliseconds: (2 * rttMs).clamp(950, 3000))
        : null;
    _measuredProbeInterval = measuredInterval;
    final lastApply = _lastApply;
    if (phase != CallVideoDeliveryPhase.startup &&
        lastApply != null &&
        measuredInterval != null) {
      final deadline = lastApply.add(measuredInterval);
      if (_nextProbe == null || deadline.isAfter(_nextProbe!)) {
        _nextProbe = deadline;
      }
    }
    var all = names.length == expectedPeers && expectedPeers > 0;
    var complete = all;
    var slowest = double.infinity;
    for (final name in names) {
      final next = _DeliverySample.parse(raw[name], now);
      final old = _peers[name];
      if (next == null) {
        complete = false;
        all = false;
        continue;
      }
      if (old != null && next.origin < old.origin) {
        all = false;
        continue;
      }
      if (old != null && next.origin > old.origin) {
        _senderWatermarks.remove(name);
        _barriers.remove(name);
        _qualified.remove(name);
        _rates.clear();
      }
      final same = old != null && next.origin == old.origin;
      final cached =
          same && (next.sample <= old.sample || next.arrival <= old.arrival);
      // The sender clock is sampled locally even when the decoder report is
      // cached. Keep it without refreshing the decoder evidence or rate sample.
      if (next.sentTimestampValid) {
        _senderWatermarks[name] = (
          next.origin,
          cached ? old.sample : next.sample,
          next.sentTimestamp,
        );
      }
      final watermark = _senderWatermarks[name];
      if (cached) {
        if (sourcePaused && watermark != null) _barriers[name] = watermark;
        all &=
            _qualified.contains(name) &&
            now.difference(old.at) <= const Duration(seconds: 3);
        continue;
      }
      final progress =
          same && next.frames > old.frames && next.bytes > old.bytes;
      if (watermark != null) _barriers.putIfAbsent(name, () => watermark);
      final barrier = _barriers[name];
      // RTP timestamps use serial arithmetic, including the 32-bit wrap. A
      // fresh report of frames predating the last probe earns nothing.
      final causal =
          barrier != null &&
          (next.origin == barrier.$1 &&
              next.sample > barrier.$2 &&
              _newerTimestamp(next.timestamp, barrier.$3));
      if (progress && causal) _qualified.add(name);
      if (!_qualified.contains(name)) all = false;
      if (same && (next.frames < old.frames || next.bytes < old.bytes)) {
        all = false;
        continue;
      }
      final sourceDrained =
          same &&
          next.frames > 0 &&
          next.frames == old.frames &&
          next.sentTimestampValid &&
          old.sentTimestampValid &&
          next.sentBytes > 0 &&
          next.sentBytes == old.sentBytes &&
          next.sentTimestamp == old.sentTimestamp &&
          next.timestamp == next.sentTimestamp;
      if (sourcePaused || sourceDrained) {
        // During a pause or absent production, the receiver clock can still
        // advance around the last decoded frame. Start a new observation
        // window and require a decoded frame sent beyond this barrier to grow.
        // An active source still observes the independent hard delay ceiling.
        if (!sourcePaused && next.delay >= _maximumVideoDelayMs) {
          queuePressure = true;
        }
        if (watermark != null) _barriers[name] = watermark;
        _qualified.remove(name);
        _peers[name] = next;
        all = false;
        continue;
      }
      if (progress) {
        final remoteUs = next.sample - old.sample;
        final localUs = now.difference(old.at).inMicroseconds;
        if (remoteUs >= 100000 &&
            localUs >= 100000 &&
            next.sentBytes >= old.sentBytes) {
          final receiveRate = (next.bytes - old.bytes) * 8000 / remoteUs;
          final sendRate = (next.sentBytes - old.sentBytes) * 8000 / localUs;
          slowest = math.min(slowest, math.min(receiveRate, sendRate));
        }
      }
      // WebRTC's current_delay_ms includes its adaptive playout target. A
      // target rising while decoded RTP keeps pace is not a growing backlog.
      // Compare elapsed receiver time with decoded RTP media time, accounting
      // for the target bounded by current delay in the same receiver report.
      // Filling adaptive playout once is not sustained network queue growth.
      // Clock offsets cancel; a bounded window limits clock-rate drift.
      // Allow one frame of quantization (important at the one-fps floor).
      if (same && old.frames > 0 && next.frames >= old.frames) {
        final ticks = (next.timestamp - old.timestamp) & 0xffffffff;
        if (ticks < 0x80000000) {
          final mediaUs = ticks * 1000 ~/ 90;
          final frames = next.frames - old.frames;
          next.mediaLagUs = old.mediaLagUs + next.sample - old.sample - mediaUs;
          next.lagWindow = [
            for (final point
                in old.lagWindow.isEmpty
                    ? [(old.sample, old.mediaLagUs, old.reportedReserveUs)]
                    : old.lagWindow)
              if (next.sample - point.$1 <= 10000000) point,
            (next.sample, next.mediaLagUs, next.reportedReserveUs),
          ];
          next.framePeriodUs = frames > 0 && ticks > 0
              ? mediaUs ~/ frames
              : old.framePeriodUs;
        }
        final excessLagUs = next.lagWindow.fold(0, (maximum, point) {
          var lag = next.mediaLagUs - point.$2;
          // Unknown/unsupported targets retain the raw comparison; do not
          // turn an older unqualified sample into reserve evidence later.
          final reserve = next.reportedReserveUs;
          if (reserve != null && point.$3 != null) lag -= reserve - point.$3!;
          return math.max(maximum, lag);
        });
        final growing = excessLagUs >= 80000 + next.framePeriodUs;
        next.growingSince = growing ? old.growingSince ?? now : null;
        next.growthStartLagUs = growing
            ? old.growthStartLagUs ?? next.mediaLagUs
            : null;
        final confirmed =
            next.growingSince != null &&
            now.difference(next.growingSince!) >= const Duration(seconds: 3);
        final continuing =
            next.growthStartLagUs != null &&
            next.mediaLagUs - next.growthStartLagUs! >=
                math.max(40000, next.framePeriodUs);
        if (confirmed && !continuing) {
          // A stable offset (or a target falling ahead of the render clock)
          // is not continuing queue growth. Rebase only after fresh reports
          // confirm the plateau; retain causal ACKs and the hard delay rail.
          next.lagWindow = [
            (next.sample, next.mediaLagUs, next.reportedReserveUs),
          ];
          next.growingSince = null;
          next.growthStartLagUs = null;
        }
        if (next.delay >= _maximumVideoDelayMs || (confirmed && continuing)) {
          queuePressure = true;
          // A cached copy must not restore growth credit after a bad report.
          // Only a fresh, causal decoder advance can earn credit again.
          _qualified.remove(name);
          all = false;
        }
      }
      _peers[name] = next;
    }
    supported |= complete;
    _rates.removeWhere(
      (r) => now.difference(r.$1) > const Duration(seconds: 10),
    );
    if (all && slowest.isFinite && slowest > 0) _rates.add((now, slowest));
    deliveryKbps = _rates.fold(0, (value, r) => math.max(value, r.$2));
    final queueGrowing = _peers.values.any((p) => p.growingSince != null);
    _credit = !sourcePaused && all && !queuePressure && !queueGrowing;
  }

  CallVideoBudget? propose(
    CallVideoBudget applied,
    CallVideoBudget ceiling,
    DateTime now, {
    required bool healthy,
    bool probeOnly = false,
    CallVideoBudget? startupBudget,
    CallVideoBudget? recoveryBudget,
  }) {
    if (!healthy) {
      _growthDecision = VideoGrowthDecision.policyHold;
      return null;
    }
    if (!_credit) {
      _growthDecision = VideoGrowthDecision.awaitingDecoderProgress;
      return null;
    }
    if (_lastApply != null &&
        now.difference(_lastApply!) < const Duration(milliseconds: 950)) {
      _growthDecision = VideoGrowthDecision.nativeBudgetCooldown;
      return null;
    }
    if (_drainUntil != null) {
      if (now.isBefore(_drainUntil!)) {
        _growthDecision = VideoGrowthDecision.draining;
        return null;
      }
      _drainUntil = null;
      phase = CallVideoDeliveryPhase.cruise;
    }
    if (applied == ceiling) {
      phase = CallVideoDeliveryPhase.cruise;
      _growthDecision = VideoGrowthDecision.atCeiling;
      return null;
    }
    final startup = phase == CallVideoDeliveryPhase.startup;
    final lastApply = _lastApply;
    if (!startup &&
        ((_nextProbe != null && now.isBefore(_nextProbe!)) ||
            (lastApply != null &&
                now.isBefore(lastApply.add(_probeInterval))))) {
      _growthDecision = VideoGrowthDecision.probeCooldown;
      return null;
    }
    // A new causal decoder ACK already closes the previous startup probe.
    // The 950-ms native-ACK pacing above bounds the next step even under an
    // RTT warning. A separate three-second cruise timer can miss a short
    // healthy window and leave a proven sparse source stalled for seconds.
    // Transport-only probes normally grow both cadence and bytes by 25%.
    // A caller can supply a smaller, measured budget for fast startup. Each
    // step remains bounded by that budget and the negotiated route ceiling.
    final trial = startup ? startupBudget : recoveryBudget;
    final bounded =
        trial != null &&
        applied.maxFps < trial.maxFps &&
        applied.maxBitrateKbps <= trial.maxBitrateKbps;
    final fast = startup && (!probeOnly || bounded);
    final gain = fast ? 2.0 : bounded ? 1.5 : 1.25;
    final fpsIncrement = fast ? 1.0 : applied.maxFps * 0.25;
    final bitrateCeiling = bounded
        ? math.min(ceiling.maxBitrateKbps, trial.maxBitrateKbps)
        : ceiling.maxBitrateKbps;
    final fpsCeiling = bounded
        ? math.min(ceiling.maxFps, trial.maxFps)
        : ceiling.maxFps;
    _growthDecision = VideoGrowthDecision.proposed;
    return (
      maxBitrateKbps: math.min(
        bitrateCeiling,
        math.max(
          applied.maxBitrateKbps + 1,
          (applied.maxBitrateKbps * gain).ceil(),
        ),
      ),
      maxFps: math.min(
        fpsCeiling,
        math.max(applied.maxFps + fpsIncrement, applied.maxFps * gain),
      ),
    );
  }

  void applied(DateTime now, {required bool reduced}) {
    _credit = false;
    _lastApply = now;
    _barriers
      ..clear()
      ..addAll(_senderWatermarks);
    _qualified.clear();
    if (reduced) {
      phase = CallVideoDeliveryPhase.drain;
      _drainUntil = now.add(const Duration(seconds: 3));
      _nextProbe = now.add(const Duration(seconds: 6));
      // Rebase the decoder queue only after draining, not on every report.
      for (final r in _peers.values) {
        r.lagWindow = [(r.sample, r.mediaLagUs, r.reportedReserveUs)];
        r.growingSince = null;
        r.growthStartLagUs = null;
      }
    } else {
      if (phase != CallVideoDeliveryPhase.startup) {
        phase = CallVideoDeliveryPhase.probe;
      }
      // Startup uses causal decoder ACKs and the native pacing floor. Cruise
      // additionally leaves two measured round trips after the native ACK.
      final measuredInterval = _measuredProbeInterval;
      _nextProbe = measuredInterval == null ? null : now.add(measuredInterval);
    }
  }

  static bool _newerTimestamp(int next, int before) {
    final delta = (next - before) & 0xffffffff;
    return delta > 0 && delta < 0x80000000;
  }

  Map<String, Object?> get diagnostics => {
    'phase': phase.name,
    'supported': supported,
    'delivery_kbps': deliveryKbps,
    'probe_confirmed': _credit,
    'queue_pressure': queuePressure,
    'probe_interval_ms': _probeInterval.inMilliseconds,
  };

  VideoGrowthDecision? get growthDecision => _growthDecision;
}

class _DeliverySample {
  _DeliverySample(
    this.origin,
    this.sample,
    this.arrival,
    this.bytes,
    this.frames,
    this.timestamp,
    this.delay,
    this.sentTimestamp,
    this.sentBytes,
    this.sentTimestampValid,
    this.at,
    this.targetDelay,
  );
  final int origin,
      sample,
      arrival,
      bytes,
      frames,
      timestamp,
      delay,
      sentTimestamp,
      sentBytes;
  final bool sentTimestampValid;
  final DateTime at;
  final int? targetDelay;
  // These are receiver timing estimates, not a packet queue measurement.
  // Target-only permission is bounded by the reported current delay; the
  // raw RTP-time continuation guard independently verifies growing backlog.
  // Larger targets remain on the conservative raw path, below the separate
  // 500-ms actual-delay ceiling enforced by observe().
  int? get reportedReserveUs => targetDelay != null && targetDelay! <= 400
      ? math.min(delay, targetDelay!) * 1000
      : null;
  int mediaLagUs = 0, framePeriodUs = 0;
  int? growthStartLagUs;
  List<(int, int, int?)> lagWindow = [];
  DateTime? growingSince;
  static _DeliverySample? parse(Object? raw, DateTime now) {
    if (raw is! Map) return null;
    final values = [
      for (final k in [
        'origin',
        'sample_us',
        'arrival_us',
        'bytes',
        'frames',
        'timestamp',
        'delay_ms',
        'sent_timestamp',
        'sent_bytes',
      ])
        raw[k],
    ];
    if (values.any((v) => v is! int || v < 0)) return null;
    final validClock = raw['sent_timestamp_valid'];
    if (validClock != null && validClock is! bool) return null;
    final target = raw['target_delay_ms'];
    if (target != null && (target is! int || target < 0 || target > 60000)) {
      return null;
    }
    final v = values.cast<int>();
    if (v[0] == 0 ||
        v[1] < v[0] ||
        v[2] == 0 ||
        v[6] > 60000 ||
        v[5] > 0xffffffff ||
        v[7] > 0xffffffff) {
      return null;
    }
    return _DeliverySample(
      v[0],
      v[1],
      v[2],
      v[3],
      v[4],
      v[5],
      v[6],
      v[7],
      v[8],
      validClock is bool ? validClock : v[8] > 0,
      now,
      target as int?,
    );
  }
}
