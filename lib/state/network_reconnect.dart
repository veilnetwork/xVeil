import 'dart:async';
import 'dart:io' show Platform;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/log.dart';
import '../core/diagnostic_journal.dart';
import '../core/diagnostic_background.dart';
import '../data/node/embedded_node.dart';
import '../data/veil_stack.dart' show RealVeilStack;
import '../data/transport/veil_transport.dart';
import 'network_observation.dart';
import 'network_retry.dart';
import 'providers.dart';

export 'network_observation.dart'
    show networkAttachmentOf, networkConnectivityProvider;

const mobileDiscoveryEconomyKey = 'network.metered_discovery.v1';

final mobileDiscoveryEconomyProvider = FutureProvider<bool>((ref) async {
  final preferences = await ref.watch(prefsProvider.future);
  return preferences.getBool(mobileDiscoveryEconomyKey) ?? true;
});

/// Coalesce repeated attachments, and reconcile handovers and discovery policy
/// independently. Each operation has one pending IPC request per node,
/// unless a stalled attachment request has exceeded its deadline.
class NetworkReconnect {
  NetworkReconnect({
    required Future<List<ConnectivityResult>> Function() current,
    required Stream<List<ConnectivityResult>> changes,
    required this.notify,
    this.onAttachmentChanged,
  }) : pendingNotification = null,
       pendingDiscoveryEconomy = null,
       resolveDiscoveryEconomy = null,
       setDiscoveryEconomy = null,
       current = (() async => NetworkObservation.types(await current())),
       changes = changes.map(NetworkObservation.types);

  NetworkReconnect.observations({
    required this.current,
    required this.changes,
    required this.notify,
    this.onAttachmentChanged,
    this.pendingNotification,
    this.pendingDiscoveryEconomy,
    this.resolveDiscoveryEconomy,
    this.setDiscoveryEconomy,
  });

  final Future<NetworkObservation> Function() current;
  final Stream<NetworkObservation> changes;
  // Generation distinguishes wifi -> cellular -> wifi from a retry of the
  // same observation. Fanout uses it to retry only failed identity nodes.
  final Future<void> Function(NetworkAttachment, int generation) notify;
  final void Function(NetworkAttachment)? onAttachmentChanged;
  // A retired observer may still own either of these operations.
  final Future<void>? Function()? pendingNotification;
  final Future<void>? Function()? pendingDiscoveryEconomy;
  final bool? Function(NetworkObservation)? resolveDiscoveryEconomy;
  final Future<void> Function(bool)? setDiscoveryEconomy;
  StreamSubscription<NetworkObservation>? _subscription;
  NetworkObservation? _desired;
  int _desiredGeneration = 0;
  int _appliedGeneration = 0;
  int _lateNotificationRevision = 0;
  Future<void>? _retiredNotification;
  static const _notificationDeadline = Duration(seconds: 20);
  bool? _wantedEconomy;
  bool? _appliedEconomy;
  int _economyGeneration = 0;
  int _lateEconomyRevision = 0;
  Future<void>? _retiredEconomy;
  static const _economyDeadline = Duration(seconds: 5);
  bool _notifying = false;
  bool _applyingEconomy = false;
  bool _disposed = false;
  final _initialObservationRetry = NetworkRetry();
  final _notificationRetry = NetworkRetry();
  final _economyRetry = NetworkRetry();

  Future<void> start() async {
    if (_disposed || _subscription != null) return;
    // Listen first: an old checkConnectivity answer must not overwrite a
    // newer handover event delivered while the platform query was pending.
    _subscription = changes.listen(_observe, onError: (Object _) {});
    await _readInitialObservation();
  }

  Future<void> _readInitialObservation() async {
    if (_disposed || _desired != null) return;
    try {
      final initial = await current();
      if (!_disposed && _desired == null) _observe(initial);
    } catch (_) {
      if (!_disposed && _desired == null) {
        _initialObservationRetry.schedule(_readInitialObservation);
      }
    }
  }

  void _observe(NetworkObservation observation) {
    if (_disposed) return;
    if (_desired == null) _initialObservationRetry.reset();
    final attachmentChanged =
        observation.attachment != _desired?.attachment ||
        observation.revision != _desired?.revision;
    var economy = _wantedEconomy;
    try {
      economy = resolveDiscoveryEconomy?.call(observation);
    } catch (_) {
      devLog(() => 'xVeil[net]: discovery policy could not be read');
    }
    _desired = observation;
    if (!attachmentChanged && economy == _wantedEconomy) return;
    if (economy != _wantedEconomy) _economyGeneration++;
    _wantedEconomy = economy;
    if (attachmentChanged) {
      _desiredGeneration++;
      _notificationRetry.reset();
      try {
        onAttachmentChanged?.call(observation.attachment);
      } catch (_) {
        // Optional evidence must not prevent network repair.
      }
    }
    _economyRetry.reset();
    unawaited(_applyDiscoveryEconomy());
    if (attachmentChanged) unawaited(_notifyAttachment());
  }

  void refreshDiscoveryEconomy() {
    final observation = _desired;
    if (observation != null) _observe(observation);
  }

  Future<void> _boundedNotification(
    Future<void> operation, {
    int? generation,
  }) async {
    try {
      await operation.timeout(_notificationDeadline);
    } on TimeoutException {
      // The underlying IPC may already have been issued. If an older command
      // finally settles after its retirement, reconcile the newest state once
      // more. Never let a late acknowledgement mark an older state applied.
      void reconcileLateSettlement() {
        if (_disposed || generation == _desiredGeneration) return;
        _lateNotificationRevision++;
        _appliedGeneration = 0;
        unawaited(_notifyAttachment());
      }

      unawaited(
        operation.then<void>(
          (_) => reconcileLateSettlement(),
          // A failed receipt does not prove the daemon did not apply it.
          onError: (Object _, StackTrace _) => reconcileLateSettlement(),
        ),
      );
      rethrow;
    }
  }

  Future<void> _notifyAttachment() async {
    if (_notifying || _disposed) return;
    _notifying = true;
    try {
      while (!_disposed && _desiredGeneration != _appliedGeneration) {
        final pending = pendingNotification?.call();
        if (pending != null && !identical(pending, _retiredNotification)) {
          try {
            await _boundedNotification(pending);
            // A newer observation may have arrived while waiting.
            continue;
          } on TimeoutException {
            // The predecessor no longer owns this notification lane.
            _retiredNotification = pending;
          }
        }
        final next = _desired!.attachment;
        final generation = _desiredGeneration;
        final revision = _lateNotificationRevision;
        final timing = Stopwatch()..start();
        var success = false;
        try {
          await _boundedNotification(
            notify(next, generation),
            generation: generation,
          );
          if (revision == _lateNotificationRevision) {
            _appliedGeneration = generation;
          }
          _notificationRetry.reset();
          success = true;
        } catch (error) {
          if (error is TimeoutException) {
            _retiredNotification = pendingNotification?.call();
          }
          devLog(() => 'xVeil[net]: handover notification failed');
          if (!_disposed && _desiredGeneration == generation) {
            _notificationRetry.schedule(_notifyAttachment);
            break;
          }
        } finally {
          diagnosticJournal.record(
            DiagnosticEvent.networkChange,
            values: {
              DiagnosticMetric.state: next.index,
              DiagnosticMetric.success: success ? 1 : 0,
              DiagnosticMetric.durationMs: timing.elapsedMilliseconds,
            },
          );
        }
      }
    } finally {
      _notifying = false;
    }
  }

  Future<void> _boundedEconomy(
    Future<void> operation, {
    int? generation,
  }) async {
    var expired = false;
    try {
      await operation.timeout(
        _economyDeadline,
        onTimeout: () {
          expired = true;
          throw TimeoutException('discovery economy update', _economyDeadline);
        },
      );
    } on TimeoutException {
      if (!expired) rethrow;
      void reconcile() {
        if (_disposed || generation == _economyGeneration) return;
        _lateEconomyRevision++;
        _appliedEconomy = null;
        unawaited(_applyDiscoveryEconomy());
      }

      unawaited(
        operation.then<void>(
          (_) => reconcile(),
          onError: (Object _, StackTrace _) => reconcile(),
        ),
      );
      rethrow;
    }
  }

  Future<void> _applyDiscoveryEconomy() async {
    final apply = setDiscoveryEconomy;
    if (apply == null || _applyingEconomy || _disposed) return;
    _applyingEconomy = true;
    try {
      while (!_disposed) {
        final economy = _wantedEconomy;
        if (economy == null || economy == _appliedEconomy) break;
        final pending = pendingDiscoveryEconomy?.call();
        if (pending != null && !identical(pending, _retiredEconomy)) {
          try {
            await _boundedEconomy(pending);
            continue;
          } on TimeoutException {
            _retiredEconomy = pending;
          }
        }
        // The desired cost can change while waiting for a predecessor.
        final next = _wantedEconomy;
        if (next == null) break;
        final generation = _economyGeneration;
        final revision = _lateEconomyRevision;
        try {
          await _boundedEconomy(apply(next), generation: generation);
          if (revision == _lateEconomyRevision) {
            _appliedEconomy = next;
          }
          _economyRetry.reset();
        } catch (error) {
          if (error is TimeoutException) {
            _retiredEconomy = pendingDiscoveryEconomy?.call();
          }
          // A lost reply leaves the current policy unknown. Send the latest
          // choice again even if it matches a previous acknowledgement.
          _appliedEconomy = null;
          devLog(() => 'xVeil[net]: discovery policy update failed');
          if (!_disposed && _economyGeneration == generation) {
            _economyRetry.schedule(_applyDiscoveryEconomy);
            break;
          }
        }
      }
    } finally {
      _applyingEconomy = false;
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    _initialObservationRetry.reset();
    _notificationRetry.reset();
    _economyRetry.reset();
    await _subscription?.cancel();
  }
}

final networkReconnectProvider = Provider<void>((ref) {
  final source = ref.watch(networkObservationSourceProvider);
  final diagnostics = DiagnosticBackgroundSampler();
  final observations = StreamController<NetworkObservation>.broadcast(
    sync: true,
  );
  final observers = Map<NetworkChangeTransport, NetworkReconnect>.identity();
  final notifying = Map<NetworkChangeTransport, Future<void>>.identity();
  final applyingEconomy = Map<NetworkChangeTransport, Future<void>>.identity();
  NetworkObservation? latest;
  Future<NetworkObservation>? initialQuery;
  NetworkAttachment? diagnosticAttachment;
  var disposed = false;

  void remember(NetworkObservation observation) {
    if (observation.metered != latest?.metered) {
      diagnosticJournal.record(
        DiagnosticEvent.networkCostChange,
        values: {
          DiagnosticMetric.state: observation.attachment.index,
          if (observation.metered case final bool metered)
            DiagnosticMetric.networkMetered: metered ? 1 : 0,
        },
      );
    }
    latest = observation;
    final attachment = observation.attachment;
    if (attachment != diagnosticAttachment) {
      diagnosticAttachment = attachment;
      diagnostics.request();
    }
  }

  Future<NetworkObservation> current() async {
    final observed = latest;
    if (observed != null) return observed;
    final pending = initialQuery ??= source.current();
    try {
      final results = await pending;
      // An event received during the platform query is newer. New identity
      // nodes also start from that latest observation, not the old query.
      if (!disposed && latest == null) remember(results);
      return latest ?? results;
    } finally {
      if (identical(initialQuery, pending)) initialQuery = null;
    }
  }

  void synchronize() {
    if (disposed) return;
    final active = ref.read(realStackProvider);
    final session = ref.read(sessionProvider);
    final transports = Map<NetworkChangeTransport, EmbeddedNode?>.identity();
    void add(RealVeilStack? stack) {
      if (stack?.transport case final NetworkChangeTransport transport) {
        transports[transport] = stack?.embeddedNode;
      }
    }

    add(active);
    if (session != null) {
      for (final label in session.labels) {
        add(session.stackFor(label));
      }
    }
    for (final transport in observers.keys.toList()) {
      if (!transports.containsKey(transport)) {
        unawaited(observers.remove(transport)!.dispose());
      }
    }
    for (final MapEntry(key: transport, value: node) in transports.entries) {
      if (observers.containsKey(transport)) continue;
      final canSetEconomy =
          Platform.isAndroid && node?.supportsMobileDiscoveryEconomy == true;
      // Separate identity nodes need independent receipt/retry queues. A slow
      // node must not hold the next handover of an otherwise healthy node.
      // Reuse the same OS subscription/snapshot and deduplicate an active node
      // that also appears in the all-online session by object identity.
      late final NetworkReconnect observer;
      Future<void> runControl(
        Map<NetworkChangeTransport, Future<void>> pending,
        Future<void> Function() operation,
      ) async {
        if (disposed || !identical(observers[transport], observer)) return;
        final completed = Completer<void>();
        pending[transport] = completed.future;
        try {
          await operation();
        } finally {
          if (identical(pending[transport], completed.future)) {
            pending.remove(transport);
          }
          completed.complete();
        }
      }

      observer = NetworkReconnect.observations(
        current: current,
        changes: observations.stream,
        onAttachmentChanged: transport.observeNetworkAttachment,
        pendingNotification: () => notifying[transport],
        pendingDiscoveryEconomy: () => applyingEconomy[transport],
        setDiscoveryEconomy: canSetEconomy
            ? (enabled) => runControl(
                applyingEconomy,
                () => node!.setMobileDiscoveryEconomy(enabled),
              )
            : null,
        resolveDiscoveryEconomy: canSetEconomy
            ? (observation) {
                final setting = ref.read(mobileDiscoveryEconomyProvider).value;
                if (setting == null) return null;
                return setting && observation.metered != false;
              }
            : null,
        notify: (attachment, _) =>
            runControl(notifying, () => transport.networkChanged(attachment)),
      );
      observers[transport] = observer;
      unawaited(observer.start());
    }
  }

  final subscription = source.changes.listen((results) {
    if (disposed) return;
    remember(results);
    // Keep the original fresh target lookup even if a session updated its
    // node set without replacing the provider's session object.
    synchronize();
    observations.add(latest!);
  }, onError: (Object _) {});

  ref.listen(realStackProvider, (_, _) => synchronize());
  ref.listen(sessionProvider, (_, _) => synchronize());
  if (Platform.isAndroid) {
    ref.listen(mobileDiscoveryEconomyProvider, (_, _) {
      for (final observer in observers.values) {
        observer.refreshDiscoveryEconomy();
      }
    });
  }
  ref.onDispose(() {
    disposed = true;
    diagnostics.dispose();
    unawaited(subscription.cancel());
    unawaited(
      Future.wait([
        for (final observer in observers.values) observer.dispose(),
      ]).whenComplete(observations.close),
    );
    observers.clear();
  });
  synchronize();
});
