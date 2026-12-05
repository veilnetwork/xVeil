import 'dart:async';
import 'dart:io' show Platform;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:connectivity_plus_platform_interface/connectivity_plus_platform_interface.dart'
    show ConnectivityPlatform;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nm/nm.dart';

import '../data/transport/veil_transport.dart';
import 'network_retry.dart';

NetworkAttachment networkAttachmentOf(List<ConnectivityResult> results) {
  if (results.isEmpty || results.every((r) => r == ConnectivityResult.none)) {
    return NetworkAttachment.offline;
  }
  if (results.contains(ConnectivityResult.wifi)) return NetworkAttachment.wifi;
  if (results.contains(ConnectivityResult.ethernet)) {
    return NetworkAttachment.ethernet;
  }
  if (results.contains(ConnectivityResult.mobile)) {
    return NetworkAttachment.cellular;
  }
  return NetworkAttachment.unknown;
}

/// An observer-local revision, never a network handle, SSID, BSSID or address.
class NetworkObservation {
  const NetworkObservation(this.attachment, {this.revision, this.metered});
  factory NetworkObservation.types(List<ConnectivityResult> results) =>
      NetworkObservation(networkAttachmentOf(results));

  final NetworkAttachment attachment;
  final int? revision;
  final bool? metered;

  static NetworkObservation decode(Object? value) {
    if (value is! Map) {
      throw const FormatException('Invalid network observation');
    }
    final revision = value['revision'];
    final metered = value['metered'];
    final attachment = switch (value['kind']) {
      'wifi' => NetworkAttachment.wifi,
      'cellular' => NetworkAttachment.cellular,
      'ethernet' => NetworkAttachment.ethernet,
      'offline' => NetworkAttachment.offline,
      'unknown' => NetworkAttachment.unknown,
      _ => null,
    };
    if (attachment == null ||
        revision is! int ||
        revision < 0 ||
        (metered != null && metered is! bool)) {
      throw const FormatException('Invalid network observation');
    }
    return NetworkObservation(
      attachment,
      revision: revision,
      metered: metered as bool?,
    );
  }
}

const _networkSnapshotDeadline = Duration(seconds: 3);

class _RawConnectivity implements Connectivity {
  @override
  Future<List<ConnectivityResult>> checkConnectivity() =>
      ConnectivityPlatform.instance.checkConnectivity();

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      !kIsWeb && Platform.isLinux
      ? _watchLinuxDefaultConnection()
      : ConnectivityPlatform.instance.onConnectivityChanged;

  Stream<List<ConnectivityResult>> _watchLinuxDefaultConnection() {
    final client = NetworkManagerClient();
    return watchLinuxDefaultConnection(
      connect: client.connect,
      changes: () => client.propertiesChanged,
      read: checkConnectivity,
      close: client.close,
    );
  }
}

/// Own the native observer's deadlines independently of its outstanding I/O.
/// An async* generator cannot retire its timeout until an awaited connect or
/// snapshot returns, even when the application has already been disposed.
@visibleForTesting
Stream<List<ConnectivityResult>> watchLinuxDefaultConnection({
  required Future<void> Function() connect,
  required Stream<List<String>> Function() changes,
  required Future<List<ConnectivityResult>> Function() read,
  required Future<void> Function() close,
}) {
  late final StreamController<List<ConnectivityResult>> events;
  StreamSubscription<List<String>>? native;
  Timer? deadline;
  var stopped = false;
  var reading = false;
  var pending = false;

  void closeClient() => unawaited(Future<void>.sync(close).catchError((_) {}));
  void retire() {
    if (stopped) return;
    stopped = true;
    deadline?.cancel();
    unawaited(native?.cancel().catchError((_) {}));
    closeClient();
  }

  void fail(Object error, StackTrace stack) {
    if (stopped) return;
    events.addError(error, stack);
    retire();
    unawaited(events.close());
  }

  void arm(String operation) {
    deadline?.cancel();
    deadline = Timer(_networkSnapshotDeadline, () {
      fail(
        TimeoutException(operation, _networkSnapshotDeadline),
        StackTrace.current,
      );
    });
  }

  void snapshot() {
    if (stopped) return;
    if (reading) {
      pending = true;
      return;
    }
    reading = true;
    arm('Linux default network snapshot');
    unawaited(
      Future<List<ConnectivityResult>>.sync(read).then<void>((results) {
        if (stopped) return;
        deadline?.cancel();
        events.add(results);
        reading = false;
        if (pending) {
          pending = false;
          snapshot();
        }
      }, onError: fail),
    );
  }

  void start() {
    arm('Linux default network connection');
    unawaited(
      Future<void>.sync(connect).then<void>((_) {
        if (stopped) {
          // A native connection may have completed after its owner retired it.
          closeClient();
          return;
        }
        deadline?.cancel();
        try {
          native = changes().listen(
            (properties) {
              // connectivity_plus observes only Connectivity on Linux. A new
              // default connection can keep both that value and the link type.
              if (properties.contains('PrimaryConnection') ||
                  properties.contains('PrimaryConnectionType') ||
                  properties.contains('Connectivity')) {
                snapshot();
              }
            },
            onError: fail,
            onDone: () {
              retire();
              unawaited(events.close());
            },
          );
        } catch (error, stack) {
          fail(error, stack);
        }
      }, onError: fail),
    );
  }

  events = StreamController<List<ConnectivityResult>>(
    onListen: start,
    onCancel: retire,
  );
  return events.stream;
}

final networkConnectivityProvider = Provider<Connectivity>(
  (_) => _RawConnectivity(),
);

final networkObservationSourceProvider = Provider<NetworkObservationSource>((
  ref,
) {
  final source = NetworkObservationSource(
    ref.watch(networkConnectivityProvider),
  );
  ref.onDispose(() => unawaited(source.dispose()));
  return source;
});

/// Android needs the identity of the default Network, not just its transport
/// type. Other platforms, and Android versions without the native port, retain
/// the existing connectivity observation. Only one source drives reconnects.
class NetworkObservationSource {
  NetworkObservationSource(this.connectivity, {bool? isAndroid}) {
    if (isAndroid ?? (!kIsWeb && Platform.isAndroid)) {
      _native = const EventChannel('xveil/default_network/events')
          .receiveBroadcastStream()
          .listen(
            (value) {
              if (_fallback || _disposed) return;
              try {
                _publish(NetworkObservation.decode(value));
              } catch (_) {
                _useFallback();
              }
            },
            onError: (Object _) => _useFallback(),
            onDone: _useFallback,
          );
    } else {
      _useFallback(reseed: false);
    }
  }

  final Connectivity connectivity;
  final _events = StreamController<NetworkObservation>.broadcast(sync: true);
  StreamSubscription<Object?>? _native;
  StreamSubscription<List<ConnectivityResult>>? _legacy;
  Future<NetworkObservation>? _legacyRead;
  final _fallbackRetry = NetworkRetry();
  final _legacySubscriptionRetry = NetworkRetry();
  Object? _legacyOwner;
  bool _fallback = false;
  bool _disposed = false;
  int _observations = 0;
  // Negative revisions belong to the fallback observer and never collide
  // with Android's native generations.
  int _legacyRevision = -1;

  Stream<NetworkObservation> get changes => _events.stream;

  Future<NetworkObservation> current() async {
    if (!_fallback) {
      try {
        final result = await const MethodChannel(
          'xveil/default_network',
        ).invokeMethod<Object?>('current').timeout(_networkSnapshotDeadline);
        if (!_fallback) return NetworkObservation.decode(result);
      } catch (_) {
        _useFallback();
      }
    }
    return _currentLegacy();
  }

  Future<NetworkObservation> _currentLegacy() async {
    final reading = _legacyRead ??= Future.sync(connectivity.checkConnectivity)
        .timeout(_networkSnapshotDeadline)
        .then(
          (results) => NetworkObservation(
            networkAttachmentOf(results),
            revision: _legacyRevision,
          ),
        );
    try {
      return await reading;
    } finally {
      if (identical(_legacyRead, reading)) _legacyRead = null;
    }
  }

  void _publish(NetworkObservation observation) {
    if (!_disposed) {
      _fallbackRetry.reset();
      _observations++;
      _events.add(observation);
    }
  }

  void _useFallback({bool reseed = true}) {
    if (_fallback || _disposed) return;
    _fallback = true;
    unawaited(_native?.cancel());
    _listenLegacy();
    if (reseed) unawaited(_seedFallback());
  }

  void _listenLegacy() {
    if (_disposed || _legacyOwner != null) return;
    final owner = _legacyOwner = Object();
    try {
      _legacy = connectivity.onConnectivityChanged.listen(
        (results) {
          if (_legacyOwner != owner || _disposed) return;
          _legacySubscriptionRetry.reset();
          final attachment = networkAttachmentOf(results);
          // Several interfaces can report going offline on the same handover.
          if (attachment != NetworkAttachment.offline) _legacyRevision--;
          _publish(NetworkObservation(attachment, revision: _legacyRevision));
        },
        onError: (Object _) => _replaceLegacy(owner),
        onDone: () => _replaceLegacy(owner),
      );
    } catch (_) {
      _replaceLegacy(owner);
    }
  }

  void _replaceLegacy(Object owner) {
    if (_disposed || _legacyOwner != owner) return;
    _legacyOwner = null;
    final retired = _legacy;
    _legacy = null;
    final closed = retired
        ?.cancel()
        .timeout(_networkSnapshotDeadline)
        .catchError((Object _) {});
    _legacySubscriptionRetry.schedule(() async {
      await closed;
      if (_disposed) return;
      // The new subscription may be quiet. Reconcile with a fresh snapshot.
      final before = _observations;
      _legacyRevision--;
      _listenLegacy();
      if (_observations == before) await _seedFallback();
    });
  }

  Future<void> _seedFallback() async {
    final before = _observations;
    try {
      final snapshot = await _currentLegacy();
      if (_observations == before) _publish(snapshot);
    } catch (_) {
      if (!_disposed && _observations == before) {
        _fallbackRetry.schedule(_seedFallback);
      }
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    _fallbackRetry.reset();
    _legacySubscriptionRetry.reset();
    _legacyOwner = null;
    final native = _native?.cancel();
    final legacy = _legacy?.cancel();
    await native;
    await legacy;
    await _events.close();
  }
}
