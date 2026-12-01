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
import 'providers.dart';

export 'network_observation.dart'
    show networkAttachmentOf, networkConnectivityProvider;

const mobileDiscoveryEconomyKey = 'network.metered_discovery.v1';

final mobileDiscoveryEconomyProvider = FutureProvider<bool>((ref) async {
  final preferences = await ref.watch(prefsProvider.future);
  return preferences.getBool(mobileDiscoveryEconomyKey) ?? true;
});

/// Serialized, bounded handover notifications. Duplicate OS observations do
/// not repeatedly tear down sessions; a new state during an IPC await is kept
/// as the next observation, rather than launching overlapping reconnects.
class NetworkReconnect {
  NetworkReconnect({
    required Future<List<ConnectivityResult>> Function() current,
    required Stream<List<ConnectivityResult>> changes,
    required this.notify,
    this.onAttachmentChanged,
  }) : pendingNotification = null,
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
    this.resolveDiscoveryEconomy,
    this.setDiscoveryEconomy,
  });

  final Future<NetworkObservation> Function() current;
  final Stream<NetworkObservation> changes;
  // Generation distinguishes wifi -> cellular -> wifi from a retry of the
  // same observation. Fanout uses it to retry only failed identity nodes.
  final Future<void> Function(NetworkAttachment, int generation) notify;
  final void Function(NetworkAttachment)? onAttachmentChanged;
  // A retired observer may still own the same transport's IPC operation.
  final Future<void>? Function()? pendingNotification;
  final bool? Function(NetworkObservation)? resolveDiscoveryEconomy;
  final Future<void> Function(bool)? setDiscoveryEconomy;
  StreamSubscription<NetworkObservation>? _subscription;
  NetworkObservation? _desired;
  int _desiredGeneration = 0;
  int _appliedGeneration = 0;
  bool? _wantedEconomy;
  bool? _appliedEconomy;
  bool _busy = false;
  bool _disposed = false;
  int _observations = 0;
  Timer? _retryTimer;
  int _retrySeconds = 1;

  Future<void> start() async {
    if (_disposed || _subscription != null) return;
    // Listen first: an old checkConnectivity answer must not overwrite a
    // newer handover event delivered while the platform query was pending.
    _subscription = changes.listen(_observe, onError: (Object _) {});
    final before = _observations;
    try {
      final initial = await current();
      if (!_disposed && _observations == before) _observe(initial);
    } catch (_) {
      // A later platform event can still restore the observation.
    }
  }

  void _observe(NetworkObservation observation) {
    if (_disposed) return;
    _observations++;
    final attachmentChanged =
        observation.attachment != _desired?.attachment ||
        observation.revision != _desired?.revision;
    final economy = resolveDiscoveryEconomy?.call(observation);
    _desired = observation;
    if (!attachmentChanged && economy == _wantedEconomy) return;
    _wantedEconomy = economy;
    _retrySeconds = 1;
    if (attachmentChanged) {
      _desiredGeneration++;
      try {
        onAttachmentChanged?.call(observation.attachment);
      } catch (_) {
        // Optional evidence must not prevent network repair.
      }
    }
    _retryTimer?.cancel();
    _retryTimer = null;
    if (!_busy) unawaited(_drain());
  }

  void refreshDiscoveryEconomy() {
    final observation = _desired;
    if (observation != null) _observe(observation);
  }

  void _scheduleRetry() {
    if (_disposed || _retryTimer != null) return;
    _retryTimer = Timer(Duration(seconds: _retrySeconds), () {
      _retryTimer = null;
      if (!_disposed && !_busy) unawaited(_drain());
    });
    _retrySeconds = (_retrySeconds * 2).clamp(1, 30);
  }

  Future<void> _drain() async {
    _busy = true;
    try {
      while (!_disposed &&
          (_desiredGeneration != _appliedGeneration ||
              (_wantedEconomy != null && _wantedEconomy != _appliedEconomy))) {
        final pending = pendingNotification?.call();
        if (pending != null) {
          await pending;
          // A newer observation may have arrived while this transport waited.
          continue;
        }
        final next = _desired!.attachment;
        final generation = _desiredGeneration;
        final economy = _wantedEconomy;
        var economyFailed = false;
        if (economy != null && economy != _appliedEconomy) {
          try {
            await setDiscoveryEconomy?.call(economy);
            _appliedEconomy = economy;
          } catch (_) {
            // The node may have applied the command before its reply was
            // lost. Reassert the latest choice even if it matches an old ACK.
            _appliedEconomy = null;
            // Policy failure must not block network recovery.
            economyFailed = true;
            devLog(() => 'xVeil[net]: discovery policy update failed');
          }
          if (_disposed) break;
          if (generation != _desiredGeneration || economy != _wantedEconomy) {
            continue;
          }
        }
        if (generation != _appliedGeneration) {
          final timing = Stopwatch()..start();
          var success = false;
          try {
            await notify(next, generation);
            _appliedGeneration = generation;
            _retrySeconds = 1;
            success = true;
          } catch (_) {
            devLog(() => 'xVeil[net]: handover notification failed');
            // IPC can fail while the node restarts during handover, with no
            // further OS event forthcoming. Retry with one bounded timer and
            // no overlapping notifications; a newer observation runs now.
            if (_desiredGeneration == generation) {
              _scheduleRetry();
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
        if (economyFailed && economy == _wantedEconomy) {
          _scheduleRetry();
          break;
        }
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    _retryTimer?.cancel();
    _retryTimer = null;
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
      Future<void> runControl(Future<void> Function() operation) async {
        if (disposed || !identical(observers[transport], observer)) return;
        final completed = Completer<void>();
        notifying[transport] = completed.future;
        try {
          await operation();
        } finally {
          notifying.remove(transport);
          completed.complete();
        }
      }

      observer = NetworkReconnect.observations(
        current: current,
        changes: observations.stream,
        onAttachmentChanged: transport.observeNetworkAttachment,
        pendingNotification: () => notifying[transport],
        setDiscoveryEconomy: canSetEconomy
            ? (enabled) =>
                  runControl(() => node!.setMobileDiscoveryEconomy(enabled))
            : null,
        resolveDiscoveryEconomy: canSetEconomy
            ? (observation) {
                final setting = ref.read(mobileDiscoveryEconomyProvider).value;
                if (setting == null) return null;
                return setting && observation.metered != false;
              }
            : null,
        notify: (attachment, _) =>
            runControl(() => transport.networkChanged(attachment)),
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
