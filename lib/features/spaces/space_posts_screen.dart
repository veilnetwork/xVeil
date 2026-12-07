import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart' show StateController;
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../core/ids.dart';
import '../../core/log.dart';
import '../../domain/group_policy.dart';
import '../../domain/group_reaction.dart';
import '../../domain/space_post.dart';
import '../../domain/video_publication.dart';
import 'video_publication_media.dart';
import '../../state/mac_media_permissions.dart';
import '../../l10n/app_localizations.dart';
import '../../routing/back_affordance.dart';
import '../../state/group_service_providers.dart';
import '../../state/notifications.dart' show activeConversationProvider;
import '../../state/vnote_record_controller.dart';
import '../../state/voice_message.dart' show formatVoiceDuration;
import '../../state/voice_record_controller.dart';
import '../chat/custom_emoji_controller.dart';
import '../chat/vnote_preview.dart';
import '../chat/voice_waveform.dart';
import 'space_post_body.dart';
import 'space_post_body_editor.dart';
import 'space_post_actions.dart';
import 'space_post_media.dart';
import 'space_post_reactions.dart';

typedef SpacePostVoiceMediaRegistrar =
    Future<MediaObject?> Function(VoiceClip clip);
typedef SpacePostVnoteMediaRegistrar =
    Future<MediaObject?> Function(VnoteClip clip);

class SpacePostsScreen extends ConsumerStatefulWidget {
  const SpacePostsScreen({
    super.key,
    required this.spaceIdHex,
    this.mediaPicker,
    this.voiceMediaRegistrar,
    this.vnoteMediaRegistrar,
    this.videoSupplementPicker,
    this.videoCreatorMode = false,
  });

  final String spaceIdHex;
  final Future<SpacePostMediaPickResult> Function(int remaining)? mediaPicker;
  final SpacePostVoiceMediaRegistrar? voiceMediaRegistrar;
  final SpacePostVnoteMediaRegistrar? vnoteMediaRegistrar;
  final Future<MediaObject?> Function(VideoPublicationSupplement)?
  videoSupplementPicker;
  final bool videoCreatorMode;

  @override
  ConsumerState<SpacePostsScreen> createState() => _SpacePostsScreenState();
}

class _SpacePostsScreenState extends ConsumerState<SpacePostsScreen> {
  StateController<String?>? _activeConversation;
  bool _editorOpen = false;

  String get _conversationKey => 'space:${widget.spaceIdHex}';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _activeConversation = ref.read(activeConversationProvider.notifier);
      _activeConversation!.state = _conversationKey;
    });
  }

  @override
  void dispose() {
    final activeConversation = _activeConversation;
    final conversationKey = _conversationKey;
    if (activeConversation?.state == conversationKey) {
      // Riverpod forbids provider mutations while Flutter finalizes a route's
      // widget tree. Clear the marker after the synchronous navigation frame.
      scheduleMicrotask(() {
        try {
          if (activeConversation!.state == conversationKey) {
            activeConversation.state = null;
          }
        } catch (_) {
          // The ProviderScope may already be gone during test/app teardown.
        }
      });
    }
    super.dispose();
  }

  void _goBack() => goBackOrHome(context);

  Future<MediaObject?> _registerVoice(WidgetRef ref, VoiceClip clip) =>
      widget.voiceMediaRegistrar?.call(clip) ??
      registerSpacePostRecording(
        ref,
        bytes: clip.bytes,
        name: 'voice.vop1',
        kind: 'voice',
        mimeType: 'audio/x-veil-vop1',
        durationMs: clip.durationMs,
      );

  Future<MediaObject?> _registerVnote(WidgetRef ref, VnoteClip clip) =>
      widget.vnoteMediaRegistrar?.call(clip) ??
      registerSpacePostRecording(
        ref,
        bytes: clip.bytes,
        name: 'vnote.vn01',
        kind: 'vnote',
        mimeType: 'video/x-veil-vnote',
        durationMs: clip.durationMs,
      );

  Future<void> _compose(
    BuildContext context,
    WidgetRef ref,
    NodeId spaceId,
    Iterable<NodeId> mentionTargets,
  ) async {
    final l = AppL10n.of(context);
    final service = ref.read(groupServiceProvider);
    if (service == null || _editorOpen) return;
    _editorOpen = true;
    try {
      final SpacePostDraft? saved;
      try {
        saved = await service.spacePostDraft(spaceId);
      } catch (_) {
        if (context.mounted && _ownsPostEditor(service, spaceId)) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(l.spacePostScheduledReadFailed)),
          );
        }
        return;
      }
      if (!context.mounted || !_ownsPostEditor(service, spaceId)) return;
      final localDraftId = saved?.localId ?? const Uuid().v4();
      var scheduled = false;
      var draftCleared = false;
      final submitted = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _PostComposerDialog(
          initialTitle: saved?.title ?? '',
          initialBody: saved?.body ?? '',
          initialType:
              saved?.type ??
              (widget.videoCreatorMode
                  ? SpacePostType.video
                  : SpacePostType.post),
          requirePrimaryVideo: widget.videoCreatorMode,
          initialMedia: saved?.media ?? const [],
          initialScheduledAtMs: saved?.scheduledAtMs,
          mentionTargets: mentionTargets,
          onPickMedia: (remaining) =>
              widget.mediaPicker?.call(remaining) ??
              pickAndRegisterSpacePostMedia(ref, remaining: remaining),
          onPickSupplement: (kind) =>
              widget.videoSupplementPicker?.call(kind) ??
              pickAndRegisterVideoSupplement(ref, kind),
          onRecordVoice: (clip) => _registerVoice(ref, clip),
          onRecordVnote: (clip) => _registerVnote(ref, clip),
          onSaveDraft: (draft) async {
            if (!_ownsPostEditor(service, spaceId)) return false;
            return service.saveSpacePostDraft(
              spaceId,
              title: draft.title,
              body: draft.body,
              type: draft.type,
              media: draft.media,
              scheduledAtMs: draft.scheduledAtMs,
              localId: localDraftId,
            );
          },
          onSubmit: (draft) async {
            if (!_ownsPostEditor(service, spaceId)) return false;
            final submitted = SpacePostDraft(
              spaceId: spaceId,
              title: draft.title,
              body: draft.body,
              type: draft.type,
              media: draft.media,
              updatedAtMs: DateTime.now().millisecondsSinceEpoch,
              scheduledAtMs: draft.scheduledAtMs,
              localId: localDraftId,
            );
            if (submitted.scheduledAtMs == null) {
              final result = await service.publishSpacePostDraft(submitted);
              draftCleared = result.draftCleared;
              return result.published;
            }
            final result = await service.scheduleSpacePostDraft(submitted);
            scheduled = result.scheduled;
            draftCleared = result.draftCleared;
            return result.scheduled;
          },
        ),
      );
      if (!context.mounted ||
          submitted != true ||
          !_ownsPostEditor(service, spaceId)) {
        return;
      }
      final message = !draftCleared
          ? l.spacePostDraftCleanupFailed
          : scheduled
          ? l.spacePostScheduledSuccess
          : null;
      if (message != null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(message)));
      }
    } finally {
      _editorOpen = false;
    }
  }

  bool _ownsPostEditor(GroupService service, NodeId spaceId) =>
      mounted &&
      widget.spaceIdHex.toLowerCase() == spaceId.hex &&
      identical(ref.read(groupServiceProvider), service);

  Future<void> _edit(
    BuildContext context,
    WidgetRef ref,
    NodeId spaceId,
    SpacePostView post,
    Iterable<NodeId> mentionTargets,
  ) async {
    final service = ref.read(groupServiceProvider);
    if (service == null || _editorOpen) return;
    _editorOpen = true;
    try {
      await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _PostComposerDialog(
          initialTitle: post.title,
          initialBody: post.body,
          initialType: post.type,
          initialMedia: post.media,
          mentionTargets: mentionTargets,
          editing: true,
          onPickMedia: (remaining) =>
              widget.mediaPicker?.call(remaining) ??
              pickAndRegisterSpacePostMedia(ref, remaining: remaining),
          onPickSupplement: (kind) =>
              widget.videoSupplementPicker?.call(kind) ??
              pickAndRegisterVideoSupplement(ref, kind),
          onRecordVoice: (clip) => _registerVoice(ref, clip),
          onRecordVnote: (clip) => _registerVnote(ref, clip),
          onSubmit: (draft) async {
            if (!_ownsPostEditor(service, spaceId)) return false;
            return await service.editSpacePost(
                  spaceId,
                  post.postId,
                  title: draft.title,
                  body: draft.body,
                  type: draft.type,
                  media: draft.media,
                ) !=
                null;
          },
        ),
      );
    } finally {
      _editorOpen = false;
    }
  }

  Future<void> _publishScheduledNow(
    BuildContext context,
    GroupService service,
    NodeId spaceId,
    ScheduledSpacePost scheduled,
  ) async {
    if (!_ownsPostEditor(service, spaceId)) return;
    final published = await _tryScheduledAction(
      () => service.publishScheduledSpacePostNow(spaceId, scheduled.id),
    );
    if (!context.mounted || !_ownsPostEditor(service, spaceId)) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          published
              ? AppL10n.of(context).spacePostPublishedNow
              : AppL10n.of(context).spaceOperationFailed,
        ),
      ),
    );
  }

  Future<void> _cancelScheduled(
    BuildContext context,
    GroupService service,
    NodeId spaceId,
    ScheduledSpacePost scheduled,
  ) async {
    final l = AppL10n.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l.spacePostCancelScheduleTitle),
        content: Text(l.spacePostCancelScheduleBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l.actionCancel),
          ),
          FilledButton(
            key: const ValueKey('space-post-cancel-schedule-confirm'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l.spacePostCancelSchedule),
          ),
        ],
      ),
    );
    if (confirmed != true || !_ownsPostEditor(service, spaceId)) return;
    final removed = await _tryScheduledAction(
      () => service.cancelScheduledSpacePost(spaceId, scheduled.id),
    );
    if (!context.mounted || !_ownsPostEditor(service, spaceId)) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          removed ? l.spacePostScheduleCancelled : l.spaceOperationFailed,
        ),
      ),
    );
  }

  Future<bool> _tryScheduledAction(Future<bool> Function() action) async {
    try {
      return await action();
    } catch (error) {
      devLog(
        () => 'xVeil[spaces]: schedule action failed (${error.runtimeType})',
      );
      return false;
    }
  }

  Future<List<ScheduledSpacePost>?> _readScheduledPosts(
    GroupService service,
    NodeId spaceId,
  ) async {
    try {
      return await service.scheduledSpacePosts(spaceId);
    } catch (error) {
      devLog(
        () => 'xVeil[spaces]: schedule list failed (${error.runtimeType})',
      );
      return null;
    }
  }

  Widget _scheduledPostsPanel(
    BuildContext context,
    GroupService service,
    NodeId spaceId,
    List<ScheduledSpacePost> scheduled,
    bool canPublish,
  ) {
    final l = AppL10n.of(context);
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: ExpansionTile(
        key: const ValueKey('space-posts-scheduled-panel'),
        initiallyExpanded: true,
        leading: const Icon(Icons.schedule_outlined),
        title: Text(
          '${l.spacePostScheduledPublications} (${scheduled.length})',
        ),
        children: [
          for (final item in scheduled)
            ListTile(
              key: ValueKey('space-post-scheduled-${item.id}'),
              leading: Icon(
                item.status == ScheduledSpacePostStatus.failed
                    ? Icons.error_outline
                    : Icons.schedule_send_outlined,
                color: item.status == ScheduledSpacePostStatus.failed
                    ? Theme.of(context).colorScheme.error
                    : null,
              ),
              title: Text(
                item.title.isNotEmpty
                    ? item.title
                    : item.body.trim().isNotEmpty
                    ? item.body.trim().split('\n').first
                    : _postTypeLabel(l, item.type),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${_formatScheduledPostTime(context, DateTime.fromMillisecondsSinceEpoch(item.scheduledAtMs))}'
                '${item.status == ScheduledSpacePostStatus.failed ? '\n${l.spacePostScheduledFailed}' : ''}',
              ),
              isThreeLine: item.status == ScheduledSpacePostStatus.failed,
              trailing: PopupMenuButton<_ScheduledPostAction>(
                key: ValueKey('space-post-scheduled-menu-${item.id}'),
                onSelected: (action) {
                  switch (action) {
                    case _ScheduledPostAction.publishNow:
                      unawaited(
                        _publishScheduledNow(context, service, spaceId, item),
                      );
                    case _ScheduledPostAction.cancel:
                      unawaited(
                        _cancelScheduled(context, service, spaceId, item),
                      );
                  }
                },
                itemBuilder: (_) => [
                  if (canPublish)
                    PopupMenuItem(
                      value: _ScheduledPostAction.publishNow,
                      child: Text(l.spacePostPublishNow),
                    ),
                  PopupMenuItem(
                    value: _ScheduledPostAction.cancel,
                    child: Text(l.spacePostCancelSchedule),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final service = ref.watch(groupServiceProvider);
    final NodeId spaceId;
    try {
      spaceId = NodeId.fromHex(widget.spaceIdHex);
    } catch (_) {
      return Scaffold(
        appBar: AppBar(
          leading: BackButton(
            key: const ValueKey('space-posts-back'),
            onPressed: _goBack,
          ),
        ),
        body: Center(child: Text(l.spaceOperationFailed)),
      );
    }
    if (service == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return StreamBuilder<int>(
      stream: service.changes.stream,
      builder: (context, _) => FutureBuilder<List<Object?>>(
        future: Future.wait<Object?>([
          service.stateOf(spaceId),
          service.postsOf(spaceId),
          service.isSpaceFeedEnabled(spaceId),
          service.spacePostReactionsOf(spaceId),
          _readScheduledPosts(service, spaceId),
        ]),
        builder: (context, snapshot) {
          if (!snapshot.hasData) {
            return const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            );
          }
          final state = snapshot.data![0] as GroupState?;
          final allPosts = snapshot.data![1] as List<SpacePostView>;
          final posts = widget.videoCreatorMode
              ? allPosts
                    .where(
                      (post) =>
                          post.author == service.selfId &&
                          isVideoPublicationType(post.type),
                    )
                    .toList()
              : allPosts;
          final enabled = snapshot.data![2] as bool;
          final reactions = snapshot.data![3] as Map<String, MessageReactions>;
          final allScheduled = snapshot.data![4] as List<ScheduledSpacePost>?;
          final scheduled = widget.videoCreatorMode
              ? allScheduled
                    ?.where((post) => isVideoPublicationType(post.type))
                    .toList()
              : allScheduled;
          if (state == null) {
            // An unknown or already-left space (stale deep link) must still
            // offer a way out — a bare error body would be a dead end.
            return Scaffold(
              appBar: AppBar(
                leading: BackButton(
                  key: const ValueKey('space-posts-back'),
                  onPressed: _goBack,
                ),
              ),
              body: Center(child: Text(l.spaceOperationFailed)),
            );
          }
          final canPublish = SpaceAcl(
            state,
          ).allows(service.selfId, SpacePermission.publishPosts);
          final canModerate = SpaceAcl(
            state,
          ).allows(service.selfId, SpacePermission.moderate);
          final canManagePosts = SpaceAcl(
            state,
          ).allows(service.selfId, SpacePermission.managePosts);
          final displayPosts = [
            ...posts.where((post) => !post.pinned),
            ...posts.where((post) => post.pinned).toList()..sort(
              // `pinnedAtMs` is a local control-log reading; the fallback
              // takes the derived stamp so an unpinned publication claiming
              // 2027 cannot outrank every pin in the Space.
              (left, right) => (left.pinnedAtMs ?? left.orderedAtMs).compareTo(
                right.pinnedAtMs ?? right.orderedAtMs,
              ),
            ),
          ];
          if (!widget.videoCreatorMode) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              unawaited(service.markSpaceFeedSeen(spaceId));
            });
          }
          return Scaffold(
            appBar: AppBar(
              leading: BackButton(
                key: const ValueKey('space-posts-back'),
                onPressed: _goBack,
              ),
              title: Text(
                widget.videoCreatorMode
                    ? l.mediaCreatorStudio
                    : l.spacePostsTitle,
              ),
              actions: [
                if (!widget.videoCreatorMode)
                  IconButton(
                    tooltip: enabled ? l.spaceFeedDisable : l.spaceFeedEnable,
                    onPressed: () =>
                        service.setSpaceFeedEnabled(spaceId, !enabled),
                    icon: Icon(
                      enabled
                          ? Icons.dynamic_feed_outlined
                          : Icons.comments_disabled_outlined,
                    ),
                  ),
              ],
            ),
            floatingActionButton: canPublish
                ? FloatingActionButton(
                    heroTag: 'xveil-space-post-${widget.spaceIdHex}',
                    tooltip: widget.videoCreatorMode
                        ? l.mediaPublishVideo
                        : l.spacePostCreateTitle,
                    onPressed: () => _compose(
                      context,
                      ref,
                      spaceId,
                      state.members.values.map((member) => member.nodeId),
                    ),
                    child: Icon(
                      widget.videoCreatorMode
                          ? Icons.video_call_outlined
                          : Icons.edit_outlined,
                    ),
                  )
                : null,
            body: Column(
              children: [
                if (scheduled == null)
                  ListTile(
                    title: Text(l.spacePostScheduledReadFailed),
                    trailing: IconButton(
                      key: const ValueKey('space-post-retry-scheduled'),
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).refreshIndicatorSemanticLabel,
                      onPressed: () => setState(() {}),
                      icon: const Icon(Icons.refresh),
                    ),
                  )
                else if (scheduled.isNotEmpty)
                  _scheduledPostsPanel(
                    context,
                    service,
                    spaceId,
                    scheduled,
                    canPublish,
                  ),
                Expanded(
                  child: posts.isEmpty
                      ? Center(child: Text(l.spacePostsEmpty))
                      : ListView.separated(
                          reverse: true,
                          padding: const EdgeInsets.only(top: 8, bottom: 96),
                          itemCount: displayPosts.length,
                          separatorBuilder: (_, _) => const Divider(height: 1),
                          itemBuilder: (context, index) {
                            final post = displayPosts[index];
                            return ListTile(
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 20,
                                vertical: 8,
                              ),
                              title: post.title.isEmpty
                                  ? null
                                  : Text(post.title),
                              subtitle: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (post.pinned)
                                    Padding(
                                      padding: const EdgeInsets.only(bottom: 4),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.push_pin, size: 14),
                                          const SizedBox(width: 4),
                                          Text(
                                            l.spacePostPinned,
                                            style: Theme.of(
                                              context,
                                            ).textTheme.labelSmall,
                                          ),
                                        ],
                                      ),
                                    ),
                                  if (post.body.isNotEmpty)
                                    SpacePostBody(post.body),
                                  SpacePostMediaList(
                                    spaceId: spaceId,
                                    post: post,
                                  ),
                                  if (post.edited)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 4),
                                      child: Text(
                                        l.spacePostEdited,
                                        style: Theme.of(
                                          context,
                                        ).textTheme.labelSmall,
                                      ),
                                    ),
                                  const SizedBox(height: 6),
                                  SpacePostReactionBar(
                                    postId: post.postId,
                                    reactions:
                                        reactions[post.postId] ?? const {},
                                    selfId: service.selfId,
                                    onReact: (emoji) =>
                                        service.reactToSpacePost(
                                          spaceId,
                                          post.postId,
                                          emoji,
                                        ),
                                    onPublicReact:
                                        post.visibility ==
                                            SpacePostVisibility.public
                                        ? (emoji) => service.reactToSpacePost(
                                            spaceId,
                                            post.postId,
                                            emoji,
                                            publiclyVisible: true,
                                          )
                                        : null,
                                  ),
                                  TextButton.icon(
                                    key: ValueKey(
                                      'space-post-comments-${post.postId}',
                                    ),
                                    onPressed: () => context.push(
                                      '/space/${spaceId.hex}/comments?post='
                                      '${Uri.encodeQueryComponent(post.postId)}',
                                    ),
                                    icon: const Icon(
                                      Icons.forum_outlined,
                                      size: 18,
                                    ),
                                    label: Text(l.spacePostCommentsOpen),
                                  ),
                                ],
                              ),
                              leading: Icon(
                                post.type == SpacePostType.article
                                    ? Icons.article_outlined
                                    : Icons.campaign_outlined,
                              ),
                              trailing: PopupMenuButton<_PostAction>(
                                key: ValueKey('space-post-menu-${post.postId}'),
                                onSelected: (action) {
                                  switch (action) {
                                    case _PostAction.edit:
                                      unawaited(
                                        _edit(
                                          context,
                                          ref,
                                          spaceId,
                                          post,
                                          state.members.values.map(
                                            (member) => member.nodeId,
                                          ),
                                        ),
                                      );
                                    case _PostAction.delete:
                                      unawaited(
                                        confirmAndDeleteOwnSpacePost(
                                          context,
                                          service,
                                          spaceId,
                                          post,
                                        ),
                                      );
                                    case _PostAction.moderateDelete:
                                      unawaited(
                                        promptAndModerateDeleteSpacePost(
                                          context,
                                          service,
                                          spaceId,
                                          post,
                                        ),
                                      );
                                    case _PostAction.pin:
                                      unawaited(
                                        updateSpacePostPinned(
                                          context,
                                          service,
                                          spaceId,
                                          post,
                                          true,
                                        ),
                                      );
                                    case _PostAction.unpin:
                                      unawaited(
                                        updateSpacePostPinned(
                                          context,
                                          service,
                                          spaceId,
                                          post,
                                          false,
                                        ),
                                      );
                                    case _PostAction.report:
                                      unawaited(
                                        promptAndReportSpaceContent(
                                          context,
                                          service,
                                          spaceId,
                                          postId: post.postId,
                                        ),
                                      );
                                  }
                                },
                                itemBuilder: (_) => [
                                  if (canManagePosts)
                                    PopupMenuItem(
                                      value: post.pinned
                                          ? _PostAction.unpin
                                          : _PostAction.pin,
                                      child: Text(
                                        post.pinned
                                            ? l.spacePostUnpin
                                            : l.spacePostPin,
                                      ),
                                    ),
                                  if (post.author == service.selfId) ...[
                                    PopupMenuItem(
                                      value: _PostAction.edit,
                                      child: Text(l.spacePostEdit),
                                    ),
                                    PopupMenuItem(
                                      value: _PostAction.delete,
                                      child: Text(l.spacePostDelete),
                                    ),
                                  ] else if (canModerate)
                                    PopupMenuItem(
                                      value: _PostAction.moderateDelete,
                                      child: Text(l.spaceModerationDeletePost),
                                    ),
                                  if (post.author != service.selfId)
                                    PopupMenuItem(
                                      value: _PostAction.report,
                                      child: Text(l.spaceAbuseReportAction),
                                    ),
                                ],
                              ),
                            );
                          },
                        ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

enum _PostAction { pin, unpin, edit, delete, moderateDelete, report }

enum _ScheduledPostAction { publishNow, cancel }

class _PostComposerValue {
  const _PostComposerValue(
    this.title,
    this.body,
    this.type,
    this.media, {
    this.scheduledAtMs,
  });

  final String title;
  final String body;
  final SpacePostType type;
  final List<MediaObject> media;
  final int? scheduledAtMs;

  bool get hasContent =>
      title.trim().isNotEmpty || body.trim().isNotEmpty || media.isNotEmpty;
}

class _PostComposerDialog extends ConsumerStatefulWidget {
  const _PostComposerDialog({
    this.initialTitle = '',
    this.initialBody = '',
    this.initialType = SpacePostType.post,
    this.initialMedia = const [],
    this.initialScheduledAtMs,
    this.editing = false,
    this.onPickMedia,
    this.onPickSupplement,
    this.requirePrimaryVideo = false,
    this.onRecordVoice,
    this.onRecordVnote,
    this.onSaveDraft,
    required this.onSubmit,
    this.mentionTargets = const [],
  });

  final String initialTitle;
  final String initialBody;
  final SpacePostType initialType;
  final List<MediaObject> initialMedia;
  final int? initialScheduledAtMs;
  final Iterable<NodeId> mentionTargets;
  final bool editing;
  final Future<SpacePostMediaPickResult> Function(int remaining)? onPickMedia;
  final Future<MediaObject?> Function(VideoPublicationSupplement)?
  onPickSupplement;
  final bool requirePrimaryVideo;
  final SpacePostVoiceMediaRegistrar? onRecordVoice;
  final SpacePostVnoteMediaRegistrar? onRecordVnote;
  final Future<bool> Function(_PostComposerValue draft)? onSaveDraft;
  final Future<bool> Function(_PostComposerValue draft) onSubmit;

  @override
  ConsumerState<_PostComposerDialog> createState() =>
      _PostComposerDialogState();
}

enum _PostComposerError { draft, submission, videoMetadata, videoRequired }

class _PostComposerDialogState extends ConsumerState<_PostComposerDialog> {
  late final TextEditingController _title;
  late final CustomEmojiEditingController _body;
  late SpacePostType _type;
  late List<MediaObject> _media;
  DateTime? _scheduledAt;
  Timer? _draftTimer;
  bool _draftSettled = false;
  bool _saving = false;
  _PostComposerError? _saveError;
  bool _ownsVoiceRecording = false;
  bool _ownsVnoteRecording = false;
  bool _startingVoiceRecording = false;
  bool _startingVnoteRecording = false;
  final Object _recordingOwner = Object();
  int _captureGeneration = 0;
  VoiceRecordController? _voiceCapture;
  VnoteRecordController? _videoCapture;
  final List<double> _liveVoiceLevels = [];
  final ScrollController _dialogScrollController = ScrollController();

  bool get _recordingBusy =>
      _startingVoiceRecording ||
      _startingVnoteRecording ||
      _ownsVoiceRecording ||
      _ownsVnoteRecording;

  @override
  void initState() {
    super.initState();
    _title = TextEditingController(text: widget.initialTitle);
    _body = CustomEmojiEditingController()
      ..loadWireValue(widget.initialBody, const []);
    _type = widget.initialType;
    _media = List<MediaObject>.of(widget.initialMedia);
    final initialSchedule = widget.initialScheduledAtMs;
    if (!widget.editing &&
        initialSchedule != null &&
        initialSchedule > DateTime.now().millisecondsSinceEpoch) {
      _scheduledAt = DateTime.fromMillisecondsSinceEpoch(initialSchedule);
    }
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    _captureGeneration++;
    final voice = _voiceCapture;
    final video = _videoCapture;
    scheduleMicrotask(() {
      voice?.cancel(owner: _recordingOwner);
      video?.cancel(owner: _recordingOwner);
    });
    if (!widget.editing && !_draftSettled && widget.onSaveDraft != null) {
      unawaited(_saveDraft(_value));
    }
    _title.dispose();
    _body.dispose();
    _dialogScrollController.dispose();
    super.dispose();
  }

  _PostComposerValue get _value => _PostComposerValue(
    _title.text,
    _body.toWireValue().body,
    _type,
    List.unmodifiable(_media),
    scheduledAtMs: _scheduledAt?.millisecondsSinceEpoch,
  );

  Future<bool> _saveDraft(_PostComposerValue value) async {
    try {
      return await widget.onSaveDraft!(value);
    } catch (error) {
      devLog(() => 'xVeil[spaces]: draft write failed (${error.runtimeType})');
      return false;
    }
  }

  void _scheduleDraft() {
    setState(() => _saveError = null);
    if (widget.editing || widget.onSaveDraft == null) {
      return;
    }
    _draftSettled = false;
    _draftTimer?.cancel();
    final timer = Timer(const Duration(milliseconds: 450), () async {
      final attempt = _draftTimer;
      final saved = await _saveDraft(_value);
      if (!mounted || !identical(_draftTimer, attempt)) return;
      _draftSettled = saved;
      if (!saved) setState(() => _saveError = _PostComposerError.draft);
    });
    _draftTimer = timer;
  }

  Future<void> _finish({required bool publish}) async {
    if (_saving || (publish && _recordingBusy)) return;
    final value = _value;
    if (publish && !value.hasContent) return;
    if (publish &&
        widget.requirePrimaryVideo &&
        (!isVideoPublicationType(value.type) ||
            value.media.where(isPrimaryVideo).length != 1)) {
      setState(() => _saveError = _PostComposerError.videoRequired);
      return;
    }
    if (publish && !validVideoSupplements(value.type, value.media)) {
      setState(() => _saveError = _PostComposerError.videoMetadata);
      return;
    }
    _draftTimer?.cancel();
    _draftTimer = null;
    setState(() {
      _saving = true;
      _saveError = null;
    });
    if (widget.onSaveDraft != null) {
      final saved = await _saveDraft(value);
      if (!mounted) return;
      if (!saved) {
        setState(() {
          _saving = false;
          _saveError = _PostComposerError.draft;
        });
        return;
      }
      _draftSettled = true;
    }
    if (publish) {
      var submitted = false;
      try {
        submitted = await widget.onSubmit(value);
      } catch (error) {
        devLog(
          () => 'xVeil[spaces]: post submission failed (${error.runtimeType})',
        );
      }
      if (!mounted) return;
      if (!submitted) {
        setState(() {
          _saving = false;
          _saveError = _PostComposerError.submission;
        });
        return;
      }
    }
    if (mounted) Navigator.of(context).pop(publish);
  }

  Future<void> _pickMedia() async {
    final picker = widget.onPickMedia;
    if (picker == null ||
        _saving ||
        _recordingBusy ||
        _media.length >= kSpacePostMediaMax) {
      return;
    }
    setState(() => _saving = true);
    final SpacePostMediaPickResult result;
    try {
      result = await picker(kSpacePostMediaMax - _media.length);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppL10n.of(context).spacePostMediaRejected)),
      );
      return;
    }
    if (!mounted) return;
    final known = {for (final item in _media) item.contentId};
    var rejected = result.rejected;
    for (final item in result.media) {
      if (_media.length >= kSpacePostMediaMax ||
          !item.isStructurallyValid ||
          !known.add(item.contentId)) {
        rejected++;
      } else {
        _media.add(item);
      }
    }
    setState(() => _saving = false);
    _scheduleDraft();
    if (rejected > 0 && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppL10n.of(context).spacePostMediaRejected)),
      );
    }
  }

  Future<void> _startVoiceRecording() async {
    if (_saving ||
        _recordingBusy ||
        widget.onRecordVoice == null ||
        _media.length >= kSpacePostMediaMax) {
      return;
    }
    final controller = ref.read(voiceRecordControllerProvider.notifier);
    _voiceCapture = controller;
    final gen = ++_captureGeneration;
    setState(() => _startingVoiceRecording = true);
    _liveVoiceLevels.clear();
    ref.read(vnoteRecordControllerProvider.notifier).cancel();
    try {
      await controller.start(owner: _recordingOwner);
    } catch (_) {
      if (mounted && gen == _captureGeneration) {
        setState(() => _startingVoiceRecording = false);
        _showRecordingError(AppL10n.of(context).chatVoiceRecordFailed);
      }
      return;
    }
    if (!mounted) {
      controller.cancel(owner: _recordingOwner);
      return;
    }
    if (gen != _captureGeneration) return;
    final recording =
        controller.owns(_recordingOwner) &&
        ref.read(voiceRecordControllerProvider).isRecording;
    if (_type != SpacePostType.voiceMessage) {
      controller.cancel(owner: _recordingOwner);
    }
    setState(() {
      _startingVoiceRecording = false;
      _ownsVoiceRecording = recording && _type == SpacePostType.voiceMessage;
    });
    if (_ownsVoiceRecording) _revealComposerEnd();
  }

  Future<void> _startVnoteRecording() async {
    if (_saving ||
        _recordingBusy ||
        widget.onRecordVnote == null ||
        _media.length >= kSpacePostMediaMax) {
      return;
    }
    final controller = ref.read(vnoteRecordControllerProvider.notifier);
    _videoCapture = controller;
    final gen = ++_captureGeneration;
    setState(() => _startingVnoteRecording = true);
    ref.read(voiceRecordControllerProvider.notifier).cancel();
    try {
      await controller.start(owner: _recordingOwner);
    } catch (_) {
      if (mounted && gen == _captureGeneration) {
        setState(() => _startingVnoteRecording = false);
        _showRecordingError(AppL10n.of(context).chatVoiceRecordFailed);
      }
      return;
    }
    if (!mounted) {
      controller.cancel(owner: _recordingOwner);
      return;
    }
    if (gen != _captureGeneration) return;
    final recording =
        controller.owns(_recordingOwner) &&
        ref.read(vnoteRecordControllerProvider).isCapturing;
    if (_type != SpacePostType.shortVideo) {
      controller.cancel(owner: _recordingOwner);
    }
    setState(() {
      _startingVnoteRecording = false;
      _ownsVnoteRecording = recording && _type == SpacePostType.shortVideo;
    });
    if (_ownsVnoteRecording) _revealComposerEnd();
  }

  void _revealComposerEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_dialogScrollController.hasClients) return;
        _dialogScrollController.jumpTo(
          _dialogScrollController.position.maxScrollExtent,
        );
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_dialogScrollController.hasClients) return;
          _dialogScrollController.jumpTo(
            _dialogScrollController.position.maxScrollExtent,
          );
        });
      });
    });
  }

  void _cancelVoiceRecording() {
    _captureGeneration++;
    _voiceCapture?.cancel(owner: _recordingOwner);
    _ownsVoiceRecording = false;
    _startingVoiceRecording = false;
    _liveVoiceLevels.clear();
    if (mounted) setState(() {});
  }

  void _cancelVnoteRecording() {
    _captureGeneration++;
    _videoCapture?.cancel(owner: _recordingOwner);
    _ownsVnoteRecording = false;
    _startingVnoteRecording = false;
    if (mounted) setState(() {});
  }

  Future<void> _finishVoiceRecording() async {
    if (!_ownsVoiceRecording) return;
    final clip = ref
        .read(voiceRecordControllerProvider.notifier)
        .stop(owner: _recordingOwner);
    _ownsVoiceRecording = false;
    _liveVoiceLevels.clear();
    if (mounted) setState(() {});
    if (clip != null) await _attachVoiceClip(clip);
  }

  Future<void> _finishVnoteRecording() async {
    if (!_ownsVnoteRecording) return;
    final clip = ref
        .read(vnoteRecordControllerProvider.notifier)
        .stop(owner: _recordingOwner);
    _ownsVnoteRecording = false;
    if (mounted) setState(() {});
    if (clip != null) await _attachVnoteClip(clip);
  }

  Future<void> _attachVoiceClip(VoiceClip clip) async {
    final registrar = widget.onRecordVoice;
    if (registrar == null) return;
    await _attachRecordedMedia(() => registrar(clip));
  }

  Future<void> _attachVnoteClip(VnoteClip clip) async {
    final registrar = widget.onRecordVnote;
    if (registrar == null) return;
    await _attachRecordedMedia(() => registrar(clip));
  }

  Future<void> _attachRecordedMedia(
    Future<MediaObject?> Function() register,
  ) async {
    if (_saving || _media.length >= kSpacePostMediaMax) return;
    setState(() => _saving = true);
    MediaObject? recorded;
    try {
      recorded = await register();
    } catch (_) {}
    if (!mounted) return;
    final duplicate =
        recorded != null &&
        _media.any((item) => item.contentId == recorded!.contentId);
    if (recorded == null || !recorded.isStructurallyValid || duplicate) {
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppL10n.of(context).spacePostMediaRejected)),
      );
      return;
    }
    setState(() {
      _media.add(recorded!);
      _saving = false;
    });
    _scheduleDraft();
  }

  Future<void> _pickVideoSupplement(VideoPublicationSupplement kind) async {
    final picker = widget.onPickSupplement;
    if (picker == null ||
        _saving ||
        _recordingBusy ||
        _media.where(isPrimaryVideo).length != 1) {
      return;
    }
    final isCover = kind == VideoPublicationSupplement.cover;
    final existingCover = _media
        .where((e) => e.kind == videoCoverKind)
        .firstOrNull;
    if (_media.length >= kSpacePostMediaMax &&
        !(isCover && existingCover != null)) {
      return;
    }
    if (!isCover &&
        _media.where((e) => e.kind == videoSubtitleKind).length >=
            maxVideoSubtitleTracks) {
      return;
    }
    setState(() => _saving = true);
    MediaObject? result;
    try {
      result = await picker(kind);
    } catch (_) {}
    if (!mounted) return;
    final valid =
        result != null &&
        (isCover ? validVideoCover(result) : validVideoSubtitle(result)) &&
        !_media.any(
          (e) =>
              e.contentId == result!.contentId &&
              !(isCover && e.kind == videoCoverKind),
        );
    setState(() {
      if (valid) {
        if (isCover) _media.removeWhere((e) => e.kind == videoCoverKind);
        _media.add(result!);
      }
      _saving = false;
    });
    if (valid) {
      _scheduleDraft();
    } else {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(AppL10n.of(context).mediaSupplementFailed)),
      );
    }
  }

  Future<void> _editVideoTags() async {
    final initial = splitVideoBody(_body.text);
    final tags = await showDialog<List<String>>(
      context: context,
      builder: (_) => _VideoTagsDialog(initial: initial.tags),
    );
    if (!mounted || tags == null) return;
    final body = composeVideoBody(initial.description, tags);
    if (body.length > kSpacePostBodyMax) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(AppL10n.of(context).mediaTagInvalid)),
      );
      return;
    }
    _body.value = _body.value.copyWith(
      text: body,
      selection: TextSelection.collapsed(offset: body.length),
      composing: TextRange.empty,
    );
    _scheduleDraft();
  }

  Widget _videoAdvanced(AppL10n l) {
    final hasVideo = _media.where(isPrimaryVideo).length == 1;
    final cover = _media.where((e) => e.kind == videoCoverKind).firstOrNull;
    final subtitles = _media.where((e) => e.kind == videoSubtitleKind).length;
    final tags = splitVideoBody(_body.text).tags;
    final enabled = !_saving && !_recordingBusy;
    return ExpansionTile(
      key: const ValueKey('space-video-advanced'),
      tilePadding: EdgeInsets.zero,
      title: Text(l.mediaCreatorAdvanced),
      children: [
        if (!hasVideo)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(l.mediaVideoRequired),
          ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.image_outlined),
          title: Text(cover == null ? l.mediaAddCover : l.mediaReplaceCover),
          subtitle: cover == null ? null : Text(cover.name ?? ''),
          onTap:
              enabled &&
                  hasVideo &&
                  widget.onPickSupplement != null &&
                  (_media.length < kSpacePostMediaMax || cover != null)
              ? () => _pickVideoSupplement(VideoPublicationSupplement.cover)
              : null,
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.subtitles_outlined),
          title: Text(l.mediaAddSubtitleTrack),
          subtitle: subtitles == 0
              ? null
              : Text(l.mediaSubtitleTrackCount(subtitles)),
          onTap:
              enabled &&
                  hasVideo &&
                  widget.onPickSupplement != null &&
                  _media.length < kSpacePostMediaMax &&
                  subtitles < maxVideoSubtitleTracks
              ? () => _pickVideoSupplement(VideoPublicationSupplement.subtitle)
              : null,
        ),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.tag),
          title: Text(l.mediaVideoTags),
          subtitle: tags.isEmpty
              ? null
              : Text(tags.map((tag) => '#$tag').join(' ')),
          onTap: enabled ? _editVideoTags : null,
        ),
        Text(
          l.mediaCreatorAudioHint,
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }

  void _removeMedia(MediaObject media) {
    setState(() {
      _media.removeWhere((item) => item.contentId == media.contentId);
    });
    _scheduleDraft();
  }

  void _showRecordingError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _pickSchedule() async {
    if (widget.editing || _saving || _recordingBusy) return;
    final now = DateTime.now();
    final initial = _scheduledAt?.isAfter(now) == true
        ? _scheduledAt!
        : now.add(const Duration(hours: 1));
    final date = await showDatePicker(
      context: context,
      initialDate: DateTime(initial.year, initial.month, initial.day),
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 365)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
    );
    if (time == null || !mounted) return;
    final selected = DateTime(
      date.year,
      date.month,
      date.day,
      time.hour,
      time.minute,
    );
    if (!selected.isAfter(DateTime.now())) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(AppL10n.of(context).spacePostScheduleFuture)),
      );
      return;
    }
    setState(() => _scheduledAt = selected);
    _scheduleDraft();
  }

  void _clearSchedule() {
    if (_scheduledAt == null || _saving) return;
    setState(() => _scheduledAt = null);
    _scheduleDraft();
  }

  Widget _voiceRecordingCard(
    BuildContext context,
    AppL10n l,
    VoiceRecordState recording,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          children: [
            IconButton(
              key: const ValueKey('space-post-cancel-voice-recording'),
              onPressed: _cancelVoiceRecording,
              tooltip: l.actionCancel,
              icon: Icon(Icons.delete_outline, color: scheme.error),
            ),
            Icon(Icons.fiber_manual_record, color: scheme.error, size: 14),
            const SizedBox(width: 8),
            Text(
              formatVoiceDuration(Duration(milliseconds: recording.elapsedMs)),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: SizedBox(
                height: 28,
                child: _liveVoiceLevels.isEmpty
                    ? const SizedBox.shrink()
                    : VoiceWaveform(
                        bars: _liveVoiceLevels,
                        playedColor: scheme.primary,
                        unplayedColor: scheme.primary,
                      ),
              ),
            ),
            IconButton.filled(
              key: const ValueKey('space-post-use-voice-recording'),
              onPressed: _finishVoiceRecording,
              tooltip: l.spacePostUseRecording,
              icon: const Icon(Icons.check),
            ),
          ],
        ),
      ),
    );
  }

  Widget _vnoteRecordingCard(
    BuildContext context,
    AppL10n l,
    VnoteRecordState recording,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final controller = ref.read(vnoteRecordControllerProvider.notifier);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Row(
          children: [
            IconButton(
              key: const ValueKey('space-post-cancel-vnote-recording'),
              onPressed: _cancelVnoteRecording,
              tooltip: l.actionCancel,
              icon: Icon(Icons.delete_outline, color: scheme.error),
            ),
            Icon(Icons.fiber_manual_record, color: scheme.error, size: 14),
            const SizedBox(width: 8),
            Text(
              formatVoiceDuration(Duration(milliseconds: recording.elapsedMs)),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Center(
                child: ClipOval(
                  child: SizedBox.square(
                    dimension: 84,
                    child: VnotePreview(
                      frameListenable: controller.preview,
                      mirror: true,
                    ),
                  ),
                ),
              ),
            ),
            IconButton.filled(
              key: const ValueKey('space-post-use-vnote-recording'),
              onPressed: _finishVnoteRecording,
              tooltip: l.spacePostUseRecording,
              icon: const Icon(Icons.check),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    ref.listen<VoiceRecordState>(voiceRecordControllerProvider, (prev, next) {
      if (!identical(next.owner, _recordingOwner)) {
        if (identical(prev?.owner, _recordingOwner)) {
          _ownsVoiceRecording = false;
          _liveVoiceLevels.clear();
        }
        return;
      }
      if (_ownsVoiceRecording && next.isRecording) {
        setState(() {
          _liveVoiceLevels.add(next.level);
          if (_liveVoiceLevels.length > 44) _liveVoiceLevels.removeAt(0);
        });
      }
      if (next.phase == VoiceRecordPhase.denied &&
          prev?.phase != VoiceRecordPhase.denied) {
        _ownsVoiceRecording = false;
        _showRecordingError(switch (next.permissionStatus) {
          MediaPermissionStatus.restricted => l.mediaPermissionRestricted,
          MediaPermissionStatus.unavailable =>
            l.mediaPermissionStatusUnavailable,
          _ => l.chatVoiceMicDenied,
        });
      } else if (next.phase == VoiceRecordPhase.error &&
          prev?.phase != VoiceRecordPhase.error) {
        _ownsVoiceRecording = false;
        _showRecordingError(l.chatVoiceRecordFailed);
      }
      if (_ownsVoiceRecording &&
          prev?.isRecording == true &&
          next.phase == VoiceRecordPhase.idle) {
        _ownsVoiceRecording = false;
        _liveVoiceLevels.clear();
        final clip = ref
            .read(voiceRecordControllerProvider.notifier)
            .takeAutoStopped(owner: _recordingOwner);
        if (clip != null) unawaited(_attachVoiceClip(clip));
      }
    });
    ref.listen<VnoteRecordState>(vnoteRecordControllerProvider, (prev, next) {
      if (!identical(next.owner, _recordingOwner)) {
        if (identical(prev?.owner, _recordingOwner)) {
          _ownsVnoteRecording = false;
        }
        return;
      }
      if (next.phase == VnoteRecordPhase.denied &&
          prev?.phase != VnoteRecordPhase.denied) {
        _ownsVnoteRecording = false;
        _showRecordingError(switch (next.permissionStatus) {
          MediaPermissionStatus.restricted => l.mediaPermissionRestricted,
          MediaPermissionStatus.unavailable =>
            l.mediaPermissionStatusUnavailable,
          _ => l.chatVnoteDenied,
        });
      } else if (next.phase == VnoteRecordPhase.error &&
          prev?.phase != VnoteRecordPhase.error) {
        _ownsVnoteRecording = false;
        _showRecordingError(l.chatVoiceRecordFailed);
      }
      if (_ownsVnoteRecording &&
          prev?.isRecording == true &&
          next.phase == VnoteRecordPhase.idle) {
        _ownsVnoteRecording = false;
        final clip = ref
            .read(vnoteRecordControllerProvider.notifier)
            .takeAutoStopped(owner: _recordingOwner);
        if (clip != null) unawaited(_attachVnoteClip(clip));
      }
    });
    final voiceRecording = ref.watch(voiceRecordControllerProvider);
    final vnoteRecording = ref.watch(vnoteRecordControllerProvider);
    final contentMaxHeight = (MediaQuery.sizeOf(context).height * 0.62).clamp(
      280.0,
      680.0,
    );
    final error = switch (_saveError) {
      _PostComposerError.draft => l.spacePostDraftWriteFailed,
      _PostComposerError.submission => l.spacePostSubmitFailed,
      _PostComposerError.videoMetadata => l.mediaInvalidVideoSupplements,
      _PostComposerError.videoRequired => l.mediaVideoRequired,
      null => null,
    };
    final dialog = AlertDialog(
      title: Text(widget.editing ? l.spacePostEdit : l.spacePostCreateTitle),
      content: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: contentMaxHeight),
        child: SingleChildScrollView(
          controller: _dialogScrollController,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                key: const ValueKey('space-post-title-field'),
                controller: _title,
                readOnly: _saving,
                maxLength: kSpacePostTitleMax,
                onChanged: (_) => _scheduleDraft(),
                decoration: InputDecoration(hintText: l.spacePostTitleHint),
              ),
              SpacePostBodyEditor(
                controller: _body,
                mentionTargets: widget.mentionTargets,
                autofocus: true,
                readOnly: _saving,
                maxLength: kSpacePostBodyMax,
                hintText: l.spacePostBodyHint,
                onChanged: (_) => _scheduleDraft(),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<SpacePostType>(
                key: const ValueKey('space-post-type-field'),
                initialValue: _type,
                items: [
                  for (final type in SpacePostType.values)
                    DropdownMenuItem(
                      value: type,
                      child: Text(_postTypeLabel(l, type)),
                    ),
                ],
                onChanged:
                    _saving ||
                        _startingVoiceRecording ||
                        _startingVnoteRecording
                    ? null
                    : (value) {
                        if (value != null) {
                          if (_ownsVoiceRecording || _startingVoiceRecording) {
                            _cancelVoiceRecording();
                          }
                          if (_ownsVnoteRecording || _startingVnoteRecording) {
                            _cancelVnoteRecording();
                          }
                          _type = value;
                          _scheduleDraft();
                          _revealComposerEnd();
                        }
                      },
              ),
              const SizedBox(height: 12),
              if (_type == SpacePostType.voiceMessage &&
                  widget.onRecordVoice != null) ...[
                Align(
                  alignment: Alignment.centerLeft,
                  child:
                      _ownsVoiceRecording &&
                          identical(voiceRecording.owner, _recordingOwner) &&
                          voiceRecording.isRecording
                      ? _voiceRecordingCard(context, l, voiceRecording)
                      : OutlinedButton.icon(
                          key: const ValueKey('space-post-record-voice'),
                          onPressed:
                              _saving ||
                                  _recordingBusy ||
                                  _media.length >= kSpacePostMediaMax
                              ? null
                              : _startVoiceRecording,
                          icon: const Icon(Icons.mic_none_outlined),
                          label: Text(l.spacePostRecordVoice),
                        ),
                ),
                const SizedBox(height: 8),
              ],
              if (_type == SpacePostType.shortVideo &&
                  widget.onRecordVnote != null) ...[
                Align(
                  alignment: Alignment.centerLeft,
                  child:
                      _ownsVnoteRecording &&
                          identical(vnoteRecording.owner, _recordingOwner) &&
                          vnoteRecording.isCapturing
                      ? _vnoteRecordingCard(context, l, vnoteRecording)
                      : OutlinedButton.icon(
                          key: const ValueKey('space-post-record-vnote'),
                          onPressed:
                              _saving ||
                                  _recordingBusy ||
                                  _media.length >= kSpacePostMediaMax
                              ? null
                              : _startVnoteRecording,
                          icon: const Icon(Icons.video_camera_front_outlined),
                          label: Text(l.spacePostRecordShortVideo),
                        ),
                ),
                const SizedBox(height: 8),
              ],
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  key: const ValueKey('space-post-attach-media'),
                  onPressed:
                      _saving ||
                          _recordingBusy ||
                          _media.length >= kSpacePostMediaMax ||
                          widget.onPickMedia == null
                      ? null
                      : _pickMedia,
                  icon: const Icon(Icons.attach_file),
                  label: Text(l.spacePostMediaAttach),
                ),
              ),
              if (isVideoPublicationType(_type)) _videoAdvanced(l),
              if (_media.isNotEmpty) ...[
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final media in _media)
                        InputChip(
                          key: ValueKey(
                            'space-post-draft-media-${media.contentId}',
                          ),
                          avatar: Icon(
                            spacePostMediaIcon(media.kind),
                            size: 18,
                          ),
                          label: Text(
                            media.kind == videoCoverKind
                                ? l.mediaCover
                                : media.kind == videoSubtitleKind
                                ? '${l.mediaSubtitles}: ${media.name ?? ''}'
                                : media.name ?? media.kind,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onDeleted: _saving ? null : () => _removeMedia(media),
                        ),
                    ],
                  ),
                ),
              ],
              if (!widget.editing) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        key: const ValueKey('space-post-pick-schedule'),
                        onPressed: _saving || _recordingBusy
                            ? null
                            : _pickSchedule,
                        icon: const Icon(Icons.schedule_outlined),
                        label: Text(
                          _scheduledAt == null
                              ? l.spacePostSchedule
                              : _formatScheduledPostTime(
                                  context,
                                  _scheduledAt!,
                                ),
                        ),
                      ),
                    ),
                    if (_scheduledAt != null)
                      IconButton(
                        key: const ValueKey('space-post-clear-schedule'),
                        onPressed: _saving ? null : _clearSchedule,
                        tooltip: l.spacePostScheduleClear,
                        icon: const Icon(Icons.close),
                      ),
                  ],
                ),
                if (_scheduledAt != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      l.spacePostScheduleDeviceHint,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ),
              ],
              if (!widget.editing &&
                  _saveError != _PostComposerError.draft) ...[
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(top: 2),
                      child: Icon(Icons.lock_outline, size: 18),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l.spacePostDraftHint,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        if (error != null)
          Semantics(
            liveRegion: true,
            child: Text(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        TextButton(
          onPressed: _saving ? null : () => _finish(publish: false),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          key: ValueKey(
            widget.editing ? 'space-post-save-edit' : 'space-post-publish',
          ),
          onPressed: _saving || _recordingBusy || !_value.hasContent
              ? null
              : () => _finish(publish: true),
          child: Text(
            widget.editing
                ? l.actionSave
                : _scheduledAt == null
                ? l.spacePostPublish
                : l.spacePostSchedule,
          ),
        ),
      ],
    );
    return PopScope(canPop: !_saving, child: dialog);
  }
}

String _postTypeLabel(AppL10n l, SpacePostType type) => switch (type) {
  SpacePostType.post => l.spacePostTypePost,
  SpacePostType.article => l.spacePostTypeArticle,
  SpacePostType.video => l.spacePostTypeVideo,
  SpacePostType.shortVideo => l.spacePostTypeShortVideo,
  SpacePostType.audio => l.spacePostTypeAudio,
  SpacePostType.voiceMessage => l.spacePostTypeVoiceMessage,
};

String _formatScheduledPostTime(BuildContext context, DateTime value) {
  final material = MaterialLocalizations.of(context);
  return '${material.formatMediumDate(value)} '
      '${material.formatTimeOfDay(TimeOfDay.fromDateTime(value))}';
}

class _VideoTagsDialog extends StatefulWidget {
  const _VideoTagsDialog({required this.initial});
  final List<String> initial;
  @override
  State<_VideoTagsDialog> createState() => _VideoTagsDialogState();
}

class _VideoTagsDialogState extends State<_VideoTagsDialog> {
  late String _input = widget.initial.join(', ');
  bool _invalid = false;
  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return AlertDialog(
      title: Text(l.mediaVideoTags),
      content: TextFormField(
        initialValue: _input,
        maxLength: 600,
        autofocus: true,
        onChanged: (value) => setState(() {
          _input = value;
          _invalid = false;
        }),
        decoration: InputDecoration(
          helperText: l.mediaVideoTagsHint,
          helperMaxLines: 3,
          errorText: _invalid ? l.mediaTagInvalid : null,
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: () {
            try {
              Navigator.pop(context, parseVideoTagInput(_input));
            } on FormatException {
              setState(() => _invalid = true);
            }
          },
          child: Text(l.actionSave),
        ),
      ],
    );
  }
}
