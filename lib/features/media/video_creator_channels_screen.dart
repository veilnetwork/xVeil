import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../domain/group.dart';
import '../../domain/group_policy.dart';
import '../../l10n/app_localizations.dart';
import '../../routing/back_affordance.dart';
import '../../state/group_service_providers.dart';

/// Creator tools operate only on this identity's existing member channels.
/// The channel itself owns publication policy, audience and signed drafts.
class VideoCreatorChannelsScreen extends ConsumerWidget {
  const VideoCreatorChannelsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = AppL10n.of(context);
    final service = ref.watch(groupServiceProvider);
    final result = ref.watch(spaceListProvider);
    final rows = result.isLoading || result.hasError ? null : result.value;
    return Scaffold(
      appBar: AppBar(
        leading: const RootedBackButton(),
        title: Text(l.mediaCreatorStudio),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(l.mediaCreatorChannelHint),
            ),
            if (result.isLoading) const LinearProgressIndicator(),
            if (result.hasError)
              ListTile(
                title: Text(l.mediaSourceError),
                trailing: TextButton(
                  onPressed: () => ref.invalidate(spaceListProvider),
                  child: Text(l.mediaRetry),
                ),
              ),
            Expanded(
              child: rows == null || service == null
                  ? const SizedBox.shrink()
                  : rows.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            l.mediaCreatorNoChannels,
                            textAlign: TextAlign.center,
                          ),
                          TextButton(
                            onPressed: () => context.push('/spaces'),
                            child: Text(l.navCommunities),
                          ),
                        ],
                      ),
                    )
                  : ListView.builder(
                      itemCount: rows.length,
                      itemBuilder: (context, index) {
                        final row = rows[index];
                        return FutureBuilder<GroupState?>(
                          key: ValueKey((service, row.groupId.hex)),
                          future: service.stateOf(row.groupId),
                          builder: (context, state) {
                            final group =
                                state.connectionState == ConnectionState.done
                                ? state.data
                                : null;
                            final canPublish =
                                group != null &&
                                SpaceAcl(group).allows(
                                  service.selfId,
                                  SpacePermission.publishPosts,
                                );
                            final audience = switch (row.visibility) {
                              SpaceVisibility.public => l.spaceVisibilityPublic,
                              SpaceVisibility.private ||
                              SpaceVisibility.secret => l.mediaMembersOnly,
                              null => l.mediaAudienceUnknown,
                            };
                            return ListTile(
                              leading: Icon(
                                canPublish
                                    ? Icons.video_call_outlined
                                    : Icons.movie_outlined,
                              ),
                              title: Text(
                                row.name,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '$audience · ${canPublish ? l.mediaCreatorCanPublish : l.mediaCreatorManageOnly}',
                              ),
                              trailing: const Icon(Icons.chevron_right),
                              // Even when publish permission has been revoked, the
                              // channel's existing own-post rules decide editing and deletion.
                              onTap: group == null
                                  ? null
                                  : () {
                                      if (identical(
                                        ref.read(groupServiceProvider),
                                        service,
                                      )) {
                                        context.push(
                                          '/space/${row.groupId.hex}/posts?studio=video',
                                        );
                                      }
                                    },
                            );
                          },
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
