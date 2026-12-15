import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:go_router/go_router.dart';

import '../../state/app_controller.dart';
import '../../routing/back_affordance.dart';
import 'identity_title.dart';
import '../../state/hosted_calls.dart';
import '../../state/messaging_providers.dart';
import '../../state/providers.dart';
import '../../state/unified_inbox.dart';

typedef Owner = ({String? label, HostedIdentity? host});

List<Owner> sectionOwners(WidgetRef ref, String? filter) {
  final labels = ref.watch(unifiedInboxIdentitiesProvider);
  if (labels.length < 2) return [(label: null, host: null)];
  final active = ref.watch(activeIdentityProvider);
  return [
    if (active != null && (filter == null || filter == active))
      (label: active, host: null),
    for (final host in ref.watch(hostedIdentitiesProvider))
      if (!host.closed &&
          labels.contains(host.label) &&
          (filter == null || filter == host.label))
        (label: host.label, host: host),
  ];
}

// Subscribe in the original container so changes, caches and permissions stay
// with their owner. A replaced host gets a fresh subscription, even on relock.
Stream<T> hostedUpdates<T>(
  Ref ref,
  HostedIdentity host,
  ProviderListenable<T> source,
) {
  final controller = StreamController<T>();
  final sub = host.scope.listen(source, (_, next) {
    if (!host.closed && !controller.isClosed) controller.add(next);
  }, fireImmediately: true);
  ref.onDispose(() {
    sub.close();
    unawaited(controller.close());
  });
  return controller.stream;
}

Widget ownedWidget(Owner owner, Widget child) {
  final host = owner.host;
  return KeyedSubtree(
    key: ValueKey(owner),
    child: host == null
        ? child
        : UncontrolledProviderScope(container: host.scope, child: child),
  );
}

Future<void> openOwnedRoute(WidgetRef ref, Owner owner, String route) async {
  final context = ref.context;
  if (await activateOwner(ref, owner) && context.mounted) context.push(route);
}

Future<bool> activateOwner(WidgetRef ref, Owner owner) async {
  final context = ref.context;
  final label = owner.label;
  if (label != null) {
    final session = ref.read(sessionProvider);
    if (session == null || owner.host?.closed == true) return false;
    final storage = session.storageFor(label);
    final wire = session.messagingFor(label);
    if (storage == null || wire == null) return false;
    if (ref.read(activeIdentityProvider) != label) {
      await ref.read(appControllerProvider.notifier).switchIdentity(label);
    }
    if (!context.mounted ||
        !identical(session, ref.read(sessionProvider)) ||
        ref.read(sessionWorkIdentityProvider) == null ||
        ref.read(activeIdentityProvider) != label ||
        !identical(ref.read(storageProvider), storage) ||
        !identical(ref.read(messagingServiceProvider), wire)) {
      return false;
    }
  }
  return context.mounted;
}

// Operations that write to a single store keep the original screen. All shows
// a read-only overview and resolves the owner before opening its detail view.
class IdentityOverview extends ConsumerStatefulWidget {
  const IdentityOverview({
    super.key,
    required this.title,
    required this.section,
    required this.detail,
    required this.overview,
  });
  final String title, section;
  final Widget Function(Widget title, String? itemKey) detail;
  final Widget Function(List<Owner> owners, void Function(Owner, String?) open)
  overview;
  @override
  ConsumerState<IdentityOverview> createState() => _OverviewState();
}

class _OverviewState extends ConsumerState<IdentityOverview> {
  bool _all = false;
  bool _opening = false;
  String? _item;
  Object? _store;
  @override
  Widget build(BuildContext context) {
    final multiple = ref.watch(unifiedInboxEnabledProvider);
    final all = multiple && _all;
    final owners = multiple ? sectionOwners(ref, null) : const <Owner>[];
    Future<void> open(Owner owner, String? key) async {
      if (_opening) return;
      _opening = true;
      try {
        if (await activateOwner(ref, owner) && mounted) {
          setState(() {
            _all = false;
            _item = key;
            _store = key == null ? null : ref.read(storageProvider);
          });
        }
      } finally {
        _opening = false;
      }
    }

    final title = IdentityTitle(
      widget.title,
      section: widget.section,
      filter: all ? null : ref.watch(activeIdentityProvider),
      onFilter: (label) {
        if (label == null) {
          setState(() {
            _all = true;
            _item = null;
            _store = null;
          });
        } else {
          final owner = owners.where((o) => o.label == label).firstOrNull;
          if (owner != null) unawaited(open(owner, null));
        }
      },
    );
    if (!all) {
      return widget.detail(
        title,
        _item != null && identical(ref.watch(storageProvider), _store)
            ? _item
            : null,
      );
    }
    return Scaffold(
      appBar: AppBar(leading: const RootedBackButton(), title: title),
      body: widget.overview(owners, open),
    );
  }
}
