import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/chat_folder.dart';
import 'messaging.dart';
import 'providers.dart';
import 'unified_inbox.dart';

/// Only the folder UUID and name are shared. Each encrypted store keeps
/// exclusively its own members, including when opened outside the workspace.
class WorkspaceFolders {
  WorkspaceFolders(Map<String, List<ChatFolder>> sources, String active) {
    for (final source in sources.entries) {
      for (final folder in source.value) {
        _members[(source.key, folder.id)] = folder.memberHexes.toSet();
        _visible.putIfAbsent(
          folder.id,
          () => folder.copyWith(memberHexes: const []),
        );
        if (source.key == active) _visible[folder.id] = folder;
      }
    }
  }

  final _members = <(String, String), Set<String>>{};
  final _visible = <String, ChatFolder>{};
  List<ChatFolder> get folders => _visible.values.toList(growable: false);

  bool includes(String? folderId, UnifiedInboxEntry entry) =>
      folderId == null ||
      (_members[(entry.identityLabel, folderId)]?.contains(entry.peerHex) ??
          false);
}

final workspaceFoldersProvider = Provider.autoDispose<WorkspaceFolders>((ref) {
  final local =
      ref.watch(chatFoldersProvider).asData?.value ?? const <ChatFolder>[];
  final labels = ref.watch(unifiedInboxIdentitiesProvider);
  if (labels.length < 2) return WorkspaceFolders({'': local}, '');
  final active = ref.watch(activeIdentityProvider)!;
  ref.watch(pipelineRevisionProvider);
  final session = ref.watch(sessionProvider)!;
  return WorkspaceFolders({
    for (final label in labels)
      label: label == active
          ? local
          : ref
                    .watch(
                      otherChatFoldersProvider(session.messagingFor(label)!),
                    )
                    .asData
                    ?.value ??
                const [],
  }, active);
});

final folderEditorsProvider = Provider.autoDispose<List<MessagingService>>((
  ref,
) {
  final labels = ref.watch(unifiedInboxIdentitiesProvider);
  if (labels.length < 2) return [ref.watch(messagingServiceProvider)];
  ref.watch(pipelineRevisionProvider);
  final session = ref.watch(sessionProvider)!;
  return [for (final label in labels) session.messagingFor(label)!];
});
