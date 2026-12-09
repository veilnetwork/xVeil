import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Optional dependency injection for the application's calendar clock.
///
/// The default leaves the services on their normal system wall clock. A
/// local integration stand can supply a different wall clock for each
/// device without changing the host's system clock or native authentication.
final applicationWallClockProvider = Provider<DateTime Function()?>(
  (_) => null,
);
