import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../chat/chat_actions.dart';
import '../../domain/chat.dart';
import '../../l10n/app_localizations.dart';
import '../../state/app_controller.dart';
import '../../state/group_service_providers.dart';
import '../../state/hosted_calls.dart';
import '../../state/providers.dart';
import '../../state/messaging_providers.dart';
import '../../state/unified_inbox.dart';

final _hostRows = StreamProvider.autoDispose
    .family<List<GroupListEntry>, (HostedIdentity, bool)>((ref, key) {
      final (host, spaces) = key;
      final stream = StreamController<List<GroupListEntry>>();
      final subscription = host.scope.listen(
        spaces ? spaceListProvider : groupListProvider,
        (_, next) {
          if (!host.closed && !stream.isClosed) {
            stream.add(next.asData?.value ?? const []);
          }
        },
        fireImmediately: true,
      );
      ref.onDispose(() {
        subscription.close();
        unawaited(stream.close());
      });
      return stream.stream;
    });

/// Keep one complete projection per membership. Do not mix the name,
/// notification policy or preview from one account with another's permissions.
typedef Memberships = Map<String, GroupListEntry>;

Map<String, Memberships> sharedMemberships(
  WidgetRef ref,
  List<GroupListEntry> activeRows, {
  required bool spaces,
  String? filter,
}) {
  final active = ref.watch(activeIdentityProvider);
  final result = <String, Memberships>{};
  if (active == null || !ref.watch(unifiedInboxEnabledProvider)) return result;
  void include(String label, List<GroupListEntry> rows) {
    if (filter != null && label != filter) return;
    for (final entry in rows) {
      (result[entry.groupId.hex] ??= {})[label] = entry;
    }
  }

  include(active, activeRows);
  for (final host in ref.watch(hostedIdentitiesProvider)) {
    include(
      host.label,
      ref.watch(_hostRows((host, spaces))).asData?.value ?? const [],
    );
  }
  return result;
}

Future<void> openMembership(
  BuildContext context,
  WidgetRef ref,
  Memberships members, {
  required bool spaces,
}) async {
  final session = ref.read(sessionProvider);
  if (session == null || members.isEmpty) return;
  final l = AppL10n.of(context);
  final label = members.length == 1
      ? members.keys.first
      : await showModalBottomSheet<String>(
          context: context,
          useSafeArea: true,
          builder: (ctx) => SafeArea(
            child: ListView(
              shrinkWrap: true,
              children: [
                ListTile(title: Text(l.identityPickerTitle)),
                for (final label in members.keys)
                  ListTile(
                    leading: const Icon(Icons.person_outline),
                    title: Text(label),
                    subtitle: Text(members[label]!.name),
                    onTap: () => Navigator.pop(ctx, label),
                  ),
              ],
            ),
          ),
        );
  if (label == null ||
      !context.mounted ||
      !identical(session, ref.read(sessionProvider))) {
    return;
  }
  final target = members[label]!.groupId;
  final storage = session.storageFor(label);
  final wire = session.messagingFor(label);
  if (storage == null || wire == null) return;
  try {
    final app = ref.read(appControllerProvider.notifier);
    if (ref.read(activeIdentityProvider) != label) {
      await app.switchIdentity(label);
    }
    if (!context.mounted) return;
    bool selected() =>
        identical(session, ref.read(sessionProvider)) &&
        ref.read(activeIdentityProvider) == label &&
        ref.read(sessionWorkIdentityProvider) != null &&
        identical(ref.read(storageProvider), storage) &&
        identical(ref.read(messagingServiceProvider), wire);
    if (selected()) {
      final lease = app.leaseIdentity();
      await ref.read(groupSignerProvider.future);
      if (!context.mounted || !selected() || !app.holdsIdentity(lease)) return;
      final service = ref.read(groupServiceProvider);
      if (service != null) {
        final rows = spaces
            ? await service.listSpaces()
            : await service.listGroups();
        if (!context.mounted ||
            !selected() ||
            !app.holdsIdentity(lease) ||
            !identical(ref.read(groupServiceProvider), service)) {
          return;
        }
        if (rows.any((row) => row.groupId == target)) {
          context.push('/${spaces ? "space" : "group"}/${target.hex}');
          return;
        }
      }
    }
  } catch (_) {
    // Refuse to open the route under a different owner.
  }
  if (context.mounted) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(l.groupOperationFailed)));
  }
}

/// Keep the current sender visible after the membership picker closes.
class MembershipTitle extends ConsumerWidget {
  const MembershipTitle(this.name, {super.key});
  final String name;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final title = Text(name, maxLines: 1, overflow: TextOverflow.ellipsis);
    if (ref.watch(sessionProvider) == null ||
        !ref.watch(unifiedInboxEnabledProvider)) {
      return title;
    }
    final label = ref.watch(activeIdentityProvider);
    if (label == null) return title;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Flexible(child: title),
        Flexible(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.person_outline, size: 14),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.labelMedium,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// Keep the selected services pinned across both sheets. A foreground switch
// can replace a service even when the visible label stays the same.
Future<void> showMembershipNotifications(
  BuildContext context,
  WidgetRef ref,
  Memberships members,
) async {
  final session = ref.read(sessionProvider);
  if (session == null || members.isEmpty) return;
  final l = AppL10n.of(context);
  final id = members.values.first.groupId;
  final services = <String, GroupService>{};
  GroupService? resolve(String label) {
    if (ref.read(activeIdentityProvider) == label) {
      return ref.read(groupServiceProvider);
    }
    for (final host in ref.read(hostedIdentitiesProvider)) {
      if (!host.closed && host.label == label) {
        return host.scope.read(groupServiceProvider);
      }
    }
    return null;
  }

  bool current() =>
      context.mounted &&
      identical(session, ref.read(sessionProvider)) &&
      services.entries.every((e) => identical(resolve(e.key), e.value));
  void failed() {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(l.groupOperationFailed)));
    }
  }

  try {
    for (final label in members.keys) {
      final service = resolve(label);
      if (service == null || members[label]!.groupId != id) return failed();
      services[label] = service;
    }
    final policies = <String, NotificationMutePolicy>{};
    final inherited = <String>{};
    for (final entry in services.entries) {
      policies[entry.key] = await entry.value.groupNotificationPolicy(id);
      if (await entry.value.inheritsGroupNotificationPolicy(id)) {
        inherited.add(entry.key);
      }
    }
    final common = await services.values.first.spaceGroupNotificationDefault(
      id,
    );
    if (!context.mounted || !current()) return;
    final choice = await showModalBottomSheet<({String? label, bool reset})>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            ListTile(title: Text(l.notificationsTitle)),
            if (services.length > 1)
              ListTile(
                leading: const Icon(Icons.people_outline),
                title: Text(l.spaceCallsTitle),
                subtitle: Text(notificationMutePolicyLabel(ctx, common)),
                onTap: () => Navigator.pop(ctx, (label: null, reset: false)),
              ),
            for (final label in services.keys)
              ListTile(
                leading: const Icon(Icons.person_outline),
                title: Text(label),
                subtitle: Text(
                  [
                    if (inherited.contains(label)) l.identityCallsInherit,
                    notificationMutePolicyLabel(ctx, policies[label]!),
                  ].join(' · '),
                ),
                trailing: inherited.contains(label)
                    ? null
                    : IconButton(
                        tooltip: l.identityCallsInherit,
                        icon: const Icon(Icons.restore),
                        onPressed: () =>
                            Navigator.pop(ctx, (label: label, reset: true)),
                      ),
                onTap: () => Navigator.pop(ctx, (label: label, reset: false)),
              ),
          ],
        ),
      ),
    );
    if (choice == null || !context.mounted || !current()) return;
    final target = services[choice.label];
    if (choice.reset) {
      await target!.inheritGroupNotificationPolicy(id);
      return;
    }
    await showNotificationPolicySheet(
      context,
      policies[choice.label] ?? common,
      onChanged: (mode, until) async {
        try {
          if (!current()) return;
          if (target != null) {
            await target.setGroupNotificationPolicy(id, mode, until);
          } else {
            await Future.wait(
              services.values.map(
                (service) =>
                    service.setSpaceGroupNotificationDefault(id, mode, until),
              ),
            );
          }
        } catch (_) {
          failed();
        }
      },
    );
  } catch (_) {
    failed();
  }
}
