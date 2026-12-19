import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../core/ids.dart';
import '../domain/identity.dart';
import 'app_controller.dart';
import 'call_log.dart';
import 'call_service.dart';
import 'call_slot.dart';
import 'incoming_call_policy.dart';
import 'cloud_document_providers.dart';
import 'group_call_service.dart';
import 'messaging_providers.dart';
import 'providers.dart';

/// A view of an already unlocked identity. Never runs the application's
/// bootstrap, selects a different space or owns the underlying transport.
class _HostedApp extends AppController {
  _HostedApp(this.label, this.id, this.anonymous);
  final String label;
  final NodeId id;
  final bool anonymous;

  @override
  AppState build() => AppState(
    AppPhase.ready,
    identity: Identity(nodeId: id),
    identities: [label],
    activeIdentity: label,
  );
  @override
  bool get activeIsAnonymous => anonymous;
  @override
  bool isIdentityAnonymous(String label) => anonymous;
}

class HostedIdentity {
  HostedIdentity(this.label, this.id, this.scope);
  final String label;
  final NodeId id;
  final ProviderContainer scope;
  bool closed = false;
  void dispose() {
    closed = true;
    scope.dispose();
  }
}

// A sibling completing its retry adds a scope. Keep existing scopes, including
// their live calls, until a session boundary or an actual configuration change.
final _hostedScopesProvider = Provider<Map<String, HostedIdentity>>((ref) {
  ref.watch(sessionProvider);
  ref.watch(sessionWorkIdentityProvider.select((id) => id != null));
  ref.watch(activeIdentityProvider);
  ref.watch(callSlotProvider);
  ref.watch(spaceCallDefaultsProvider);
  ref.watch(anonymityRevisionProvider);
  final scopes = <String, HostedIdentity>{};
  ref.onDispose(() {
    for (final scope in scopes.values) {
      scope.dispose();
    }
  });
  return scopes;
});

/// One service per live pipeline. The selected identity is already served by
/// the root providers. Keep UI navigation and storage out of the other scopes.
final hostedIdentitiesProvider = Provider<List<HostedIdentity>>((ref) {
  final scopes = ref.watch(_hostedScopesProvider);
  ref.watch(pipelineRevisionProvider);
  final session = ref.watch(sessionProvider);
  if (session == null || ref.watch(sessionWorkIdentityProvider) == null) {
    return const [];
  }
  final active = ref.watch(activeIdentityProvider);
  if (active == null || !session.labels.contains(active)) return const [];
  final result = <HostedIdentity>[];
  final slot = ref.watch(callSlotProvider);
  final defaults = ref.watch(spaceCallDefaultsProvider);
  ref.watch(anonymityRevisionProvider);
  for (final label in session.labels) {
    if (label == active) continue;
    final storage = session.storageFor(label);
    final messaging = session.messagingFor(label);
    if (storage == null || messaging == null) continue;
    final stack = session.stackFor(label);
    if (stack == null || !storage.isOpen) continue;
    final existing = scopes[label];
    if (existing != null) {
      result.add(existing);
      continue;
    }
    final id = stack.myInvite.nodeId;
    final anonymous = ref
        .read(appControllerProvider.notifier)
        .isIdentityAnonymous(label);
    final scope = ProviderContainer(
      overrides: [
        appControllerProvider.overrideWith(
          () => _HostedApp(label, id, anonymous),
        ),
        storageProvider.overrideWithValue(storage),
        messagingServiceProvider.overrideWithValue(messaging),
        realStackProvider.overrideWith((_) => stack),
        veilTransportProvider.overrideWithValue(stack.transport),
        callSlotProvider.overrideWithValue(slot),
        spaceCallDefaultsProvider.overrideWithValue(defaults),
        // The parent already attaches cloud ingress to every hosted pipeline.
        cloudDocumentReplicationServiceProvider.overrideWithValue(null),
      ],
    );
    final host = HostedIdentity(label, id, scope);
    scopes[label] = host;
    result.add(host);
  }
  return List.unmodifiable(result);
});

/// The media lease excludes concurrent rings. Only the owner of the actual
/// live call may supply media controls or resolve caller information.
class HostedCallOwner extends StateNotifier<HostedIdentity?> {
  HostedCallOwner(List<HostedIdentity> hosts) : super(null) {
    for (final host in hosts) {
      final scope = host.scope;
      scope.read(callLogRecorderProvider);
      final direct = scope.read(callServiceProvider);
      void refresh() {
        if (!mounted || host.closed) return;
        if (direct.current?.isLive == true ||
            scope.read(groupCallServiceProvider)?.current?.isLive == true) {
          state = host;
        } else if (identical(state, host)) {
          state = null;
        }
      }

      _subscriptions.add(direct.changes.listen((_) => refresh()));
      StreamSubscription<Object?>? room;
      final listener = scope.listen(groupCallServiceProvider, (_, service) {
        unawaited(room?.cancel());
        room = service?.changes.listen((_) => refresh());
        refresh();
      }, fireImmediately: true);
      _close.add(() {
        listener.close();
        unawaited(room?.cancel());
      });
    }
  }

  final _subscriptions = <StreamSubscription<Object?>>[];
  final _close = <void Function()>[];
  @override
  void dispose() {
    for (final sub in _subscriptions) {
      unawaited(sub.cancel());
    }
    for (final close in _close) {
      close();
    }
    super.dispose();
  }
}

final hostedCallOwnerProvider =
    StateNotifierProvider<HostedCallOwner, HostedIdentity?>(
      (ref) => HostedCallOwner(ref.watch(hostedIdentitiesProvider)),
    );

final presentedDirectCallsProvider = Provider<CallService>((ref) {
  final active = ref.watch(callServiceProvider);
  final host = ref.watch(hostedCallOwnerProvider);
  return host == null ? active : host.scope.read(callServiceProvider);
});

final presentedGroupCallsProvider = Provider<GroupCallService?>((ref) {
  final active = ref.watch(groupCallServiceProvider);
  final host = ref.watch(hostedCallOwnerProvider);
  return host == null ? active : host.scope.read(groupCallServiceProvider);
});

final presentedCallStorageProvider = Provider((ref) {
  final host = ref.watch(hostedCallOwnerProvider);
  return host == null
      ? ref.watch(storageProvider)
      : host.scope.read(storageProvider);
});
