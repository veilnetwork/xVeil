import 'dart:async';
import 'dart:convert';

import '../../core/continuous_elapsed_clock.dart';
import 'device_delegation_health.dart';
import 'toml_string.dart';

export 'publication_time_config.dart' show configuredPublicationTime;

class PublicationTimeUnavailable implements Exception {
  const PublicationTimeUnavailable();
}

/// A short-lived native window for synchronous checks during a group fold.
/// The native bounds cover the whole horizon. Measuring its deadline before
/// the worker is scheduled keeps transport and suspend time in the budget.
class PublicationVerificationClock {
  PublicationVerificationClock(this._readWindow, {Duration? Function()? uptime})
    : _uptime = uptime ?? readContinuousUptime;

  static const horizon = Duration(seconds: 24);
  final Future<VerifiedDelegationTime?> Function(Duration horizon) _readWindow;
  final Duration? Function() _uptime;
  ({Duration started, VerifiedDelegationTime interval})? _window;
  Duration? _lastUptime;
  Timer? _timer;
  bool _closed = false;

  VerifiedDelegationTime? get current {
    final window = _window;
    if (window == null || _closed) return null;
    final current = _readUptime();
    if (current == null || current - window.started >= horizon) {
      return null;
    }
    return window.interval;
  }

  Future<void> start() => _refresh();

  Duration? _readUptime() {
    final reading = _uptime();
    final previous = _lastUptime;
    if (reading == null || (previous != null && reading < previous)) {
      _window = null;
      return null;
    }
    _lastUptime = reading;
    return reading;
  }

  Future<void> _refresh() async {
    if (_closed) return;
    final started = _readUptime();
    VerifiedDelegationTime? interval;
    try {
      if (started != null) interval = await _readWindow(horizon);
    } on Object {
      // The node may be restarting or waiting for a witness quorum.
    }
    if (_closed) return;
    if (interval != null && started != null) {
      _window = (started: started, interval: interval);
    } else if (current == null) {
      _window = null;
    }
    _timer = Timer(
      Duration(seconds: interval == null || current == null ? 3 : 12),
      () => unawaited(_refresh()),
    );
  }

  void close() {
    _closed = true;
    _timer?.cancel();
    _window = null;
  }
}

/// At boot there are no authenticated placement targets yet. Legacy pins
/// cannot stand in for them. An explicitly managed standalone verifier must
/// supply its own endpoints and never discover unrelated peers.
String publicationRoutesForBoot({
  required bool anonymous,
  String operatorRoutes = '',
}) {
  if (anonymous || operatorRoutes.isEmpty) return '';
  final pins = jsonDecode(operatorRoutes) as Map<String, dynamic>;
  final entries = pins['witnesses'] as List<dynamic>;
  if (entries.isEmpty ||
      entries.any((e) => e['address'] == null || e['node_id'] != null)) {
    throw const FormatException('explicit verifier endpoints required');
  }
  return operatorRoutes;
}

/// Pass the same deployment pins to native admission and device renewal.
String withPublicationTime(String toml, String configuration) {
  if (configuration.isEmpty) return toml;
  final config = jsonDecode(configuration) as Map<String, dynamic>;
  final scope = tomlBasicString(config['scope'] as String);
  final witnesses = (config['witnesses'] as List<dynamic>)
      .cast<Map<String, dynamic>>();
  final result = StringBuffer(toml)
    ..writeln()
    ..writeln('[publication_time]')
    ..writeln('scope = $scope');
  for (final witness in witnesses) {
    final address = witness['address'] as String?;
    final key = tomlBasicString(witness['public_key'] as String);
    // A pin remains part of the trust set when no route was discovered.
    result.writeln('[[publication_time.witnesses]]');
    if (address != null) {
      result.writeln('address = ${tomlBasicString(address)}');
    }
    result.writeln('public_key = $key');
  }
  return result.toString();
}
