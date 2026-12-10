import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/core/continuous_elapsed_clock.dart';
import 'package:xveil/state/group_document_refresh_cadence.dart';

void main() {
  test('unresolved document retries after three elapsed seconds', () {
    var elapsed = Duration.zero;
    final cadence = GroupDocumentRefreshCadence(elapsed: () => elapsed);
    expect(cadence.due(unresolved: true), isTrue);
    cadence.readStarted();
    expect(cadence.due(unresolved: true), isFalse);
    elapsed += const Duration(seconds: 3);
    expect(cadence.due(unresolved: true), isFalse);
    elapsed += const Duration(milliseconds: 1);
    expect(cadence.due(unresolved: true), isTrue);
    cadence.readStarted();
    expect(cadence.due(unresolved: true), isFalse);
  });

  test('first lookup after a long suspend requests a refresh', () {
    var uptime = const Duration(hours: 100);
    final elapsed = startContinuousElapsedClock(
      native: () => uptime,
      fallback: () => Duration.zero,
    );
    final cadence = GroupDocumentRefreshCadence(elapsed: elapsed);
    cadence.readStarted();
    expect(cadence.due(unresolved: false), isFalse);
    uptime += const Duration(hours: 12);
    expect(cadence.due(unresolved: false), isTrue);
    cadence.readStarted();
    expect(cadence.due(unresolved: false), isFalse);
  });

  test('held document refreshes on its own sixty-second cadence', () {
    var elapsed = const Duration(hours: 1);
    final cadence = GroupDocumentRefreshCadence(elapsed: () => elapsed);
    expect(cadence.due(unresolved: false), isTrue);
    cadence.readStarted();
    elapsed += const Duration(seconds: 4);
    expect(cadence.due(unresolved: false), isFalse);
    expect(cadence.due(unresolved: true), isTrue);
    elapsed += const Duration(seconds: 56);
    expect(cadence.due(unresolved: false), isFalse);
    elapsed += const Duration(milliseconds: 1);
    expect(cadence.due(unresolved: false), isTrue);
    cadence.readStarted();
    expect(cadence.due(unresolved: false), isFalse);
  });
}
