import 'language.dart';
import 'channel_settings.dart';
import 'dart:js_interop';

import 'package:flutter/material.dart';
import 'reaction_picker.dart';

/// Save bytes the page already holds. The shared saver forces
/// `application/octet-stream` and sanitises the name, so a peer cannot name a
/// type this origin would execute.
@JS('saveVeilFile')
external void _saveVeilFile(JSString name, JSString data);

/// Ask for the bytes behind a reference attachment. Returns whether the ask was sent,
/// not whether bytes arrived: nothing is claimed about a fetch that has not completed.
@JS('fetchVeilReference')
external JSPromise<JSBoolean> _fetchVeilReference(
  JSString cid,
  JSString gid,
  JSString? channelId,
  JSNumber? epoch,
);

/// Keep the editor tied to the verified audience, channel and original
/// revision. A temporarily missing transport session does not revoke rights.
class CommunityDraft {
  const CommunityDraft(
    this.space, {
    this.channel,
    this.discussion,
    this.original,
    this.replyingTo,
    this.deleting = false,
  });
  final Map space;
  final Map? channel, discussion, original, replyingTo;
  final bool deleting;

  bool ready(Map current) {
    if (!matches(current)) return false;
    if (channel != null) {
      return (current['write'] as List?)?.contains(channel!['id']) == true;
    }
    if (discussion != null) return current['comment'] == true;
    return current[deleting ? 'removePost' : 'publish'] == true;
  }

  bool matches(Map current) {
    if (space['audience'] is! String ||
        current['gid'] != space['gid'] ||
        current['audience'] != space['audience']) {
      return false;
    }
    final rights = current['rights'] as Map?;
    if (rights == null) return false;
    if (channel != null) {
      return (rights['write'] as List?)?.contains(channel!['id']) == true;
    }
    final posts = (current['posts'] as List?) ?? const [];
    if (discussion != null) {
      if (rights['comment'] != true) return false;
      final post = posts.where((p) => p['id'] == discussion!['id']).firstOrNull;
      if (post == null) return false;
      final target = original ?? replyingTo;
      if (target == null) return true;
      return (post['comments'] as List?)?.any(
            (c) =>
                c['id'] == target['id'] &&
                c['public'] == target['public'] &&
                (original == null || c['revision'] == original!['revision']),
          ) ==
          true;
    }
    if (rights[deleting ? 'removePost' : 'publish'] != true) return false;
    return original == null ||
        posts.any(
          (p) =>
              p['id'] == original!['id'] &&
              p['revision'] == original!['revision'],
        );
  }
}

class Communities extends StatelessWidget {
  const Communities({
    super.key,
    required this.spaces,
    required this.onReply,
    this.onOpenMember,
    this.onPublish,
    this.onManageChannel,
    this.onReaction,
    this.onEdit,
    this.onDelete,
    this.onComment,
    this.onCommentAction,
  });
  final void Function(Map<String, dynamic>, String, Map, String, String?, bool)?
  onReaction;
  final void Function(Map<String, dynamic>, String)? onOpenMember;
  final void Function(Map<String, dynamic>)? onPublish;
  final void Function(Map<String, dynamic>, String, Map?)? onManageChannel;
  final void Function(Map<String, dynamic>, Map)? onEdit;
  final void Function(Map<String, dynamic>, Map)? onDelete;
  final void Function(Map<String, dynamic>, Map)? onComment;
  final void Function(Map<String, dynamic>, Map, Map, String)? onCommentAction;
  final List<Map<String, dynamic>> spaces;
  final void Function(Map<String, dynamic>, Map) onReply;

  @override
  Widget build(BuildContext context) {
    final authors = <String>{
      for (final space in spaces)
        for (final row in [
          ...?space['messages'],
          ...?space['posts'],
          for (final post in space['posts'] ?? const []) ...?post['comments'],
        ])
          if (row['author'] case final String id) id,
    };
    final feed = [
      for (final space in spaces)
        for (final Map post in space['posts'] ?? const []) (space, post),
    ]..sort((a, b) => (b.$2['ts'] as int).compareTo(a.$2['ts']));
    return ExpansionTile(
      title: Text(ui('Сообщества собеседника', 'Contact’s communities')),
      children: [
        if (feed.isNotEmpty)
          ExpansionTile(
            title: Text(ui('Лента', 'Feed')),
            children: [
              for (final (space, post) in feed)
                ListTile(
                  key: ValueKey("${space['gid']}:${post['id']}"),
                  trailing:
                      post['revision'] is int &&
                          space['removePost'] == true &&
                          onDelete != null
                      ? PopupMenuButton<String>(
                          tooltip: ui('Действия с публикацией', 'Post actions'),
                          onSelected: (action) {
                            if (action == 'edit') {
                              onEdit!(space, post);
                            } else if (action == 'delete') {
                              onDelete!(space, post);
                            }
                          },
                          itemBuilder: (_) => [
                            if (space['publish'] == true && onEdit != null)
                              PopupMenuItem(
                                value: 'edit',
                                child: Text(ui('Изменить', 'Edit')),
                              ),
                            PopupMenuItem(
                              value: 'delete',
                              child: Text(ui('Удалить', 'Delete')),
                            ),
                          ],
                        )
                      : null,
                  title: Text(
                    [
                      space['name'],
                      if (post['revision'] is int)
                        ui('Вы', 'You')
                      else if (post['owner'] == false)
                        authorLabel(authors, post['author']),
                      if (post['edited'] == true) ui('изменено', 'edited'),
                    ].join(' · '),
                  ),
                  subtitle: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (post['title'] != '')
                        SelectableText(
                          post['title'],
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      if (post['body'] != '') SelectableText(post['body']),
                      for (final media in post['media'])
                        _attachment(media, context, space['gid']),
                      _reactions(space, post, 'spacePost'),
                      if ((post['comments'] as List?)?.isNotEmpty == true)
                        ExpansionTile(
                          tilePadding: EdgeInsets.zero,
                          title: Text(
                            ui(
                              "Комментарии · ${post['comments'].length}",
                              'Comments · ${post['comments'].length}',
                            ),
                          ),
                          children: [
                            for (final item in post['comments'])
                              ListTile(
                                contentPadding: EdgeInsets.zero,
                                trailing:
                                    space['comment'] == true &&
                                        onCommentAction != null
                                    ? PopupMenuButton<String>(
                                        tooltip: ui(
                                          'Действия с комментарием',
                                          'Comment actions',
                                        ),
                                        onSelected: (action) =>
                                            onCommentAction!(
                                              space,
                                              post,
                                              item,
                                              action,
                                            ),
                                        itemBuilder: (_) => [
                                          PopupMenuItem(
                                            value: 'reply',
                                            child: Text(
                                              ui('Ответить', 'Reply'),
                                            ),
                                          ),
                                          if (item['revision'] is int) ...[
                                            PopupMenuItem(
                                              value: 'edit',
                                              child: Text(
                                                ui('Изменить', 'Edit'),
                                              ),
                                            ),
                                            PopupMenuItem(
                                              value: 'delete',
                                              child: Text(
                                                ui('Удалить', 'Delete'),
                                              ),
                                            ),
                                          ],
                                        ],
                                      )
                                    : null,
                                title: Text(
                                  [
                                    item['mine'] == true
                                        ? ui('Вы', 'You')
                                        : authorLabel(authors, item['author']),
                                    if (item['public'] == true)
                                      ui('публично', 'public'),
                                    if (item['edited'] == true)
                                      ui('изменено', 'edited'),
                                  ].join(' · '),
                                ),
                                subtitle: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (item['replyTo'] != null)
                                      Text(
                                        _quote(
                                          post['comments'],
                                          item['replyTo'],
                                        ),
                                        style: Theme.of(
                                          context,
                                        ).textTheme.bodySmall,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    if (item['body'] != '')
                                      SelectableText(item['body']),
                                    if (item['attachment'] != null)
                                      _attachment(
                                        item['attachment'],
                                        context,
                                        space['gid'],
                                      ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      if (space['comment'] == true && onComment != null)
                        TextButton.icon(
                          icon: const Icon(Icons.chat_bubble_outline),
                          label: Text(ui('Комментировать', 'Comment')),
                          onPressed: () => onComment!(space, post),
                        ),
                    ],
                  ),
                ),
            ],
          ),
        for (final space in spaces)
          ExpansionTile(
            key: ValueKey(space['gid']),
            title: Text(space['name']),
            children: [
              if (space['publish'] == true && onPublish != null)
                TextButton.icon(
                  onPressed: () => onPublish!(space),
                  icon: const Icon(Icons.edit_note),
                  label: Text(ui('Написать публикацию', 'Write a post')),
                ),
              if (space['manageChannels'] is List && onManageChannel != null)
                ChannelSettings(
                  channels: space['manageChannels'],
                  change: (action, channel) =>
                      onManageChannel!(space, action, channel),
                ),
              ..._channels(space, authors),
              if (space['tooLarge'] == true)
                ListTile(
                  leading: Icon(Icons.info_outline),
                  title: Text(
                    ui(
                      'В браузере можно писать в группы до 64 участников.',
                      'You can post to groups of up to 64 members in the browser.',
                    ),
                  ),
                  subtitle: Text(
                    ui(
                      'Чтобы ответить здесь, откройте приложение xVeil.',
                      'Open the xVeil app to reply here.',
                    ),
                  ),
                )
              else if ((space['missing'] as List?)?.isNotEmpty == true)
                ExpansionTile(
                  title: Text(
                    ui(
                      'Нужно проверить чаты · ${space['missing'].length}',
                      'Chats to check · ${space['missing'].length}',
                    ),
                  ),
                  subtitle: Text(
                    ui(
                      'Для отправки всей группе откройте чаты участников и вернитесь к владельцу.',
                      'To reach the whole group, open the members’ chats and return to the owner.',
                    ),
                  ),
                  children: [
                    ListTile(
                      title: Text(
                        ui(
                          'Узел увидит, чей ключ вы проверяете. Запрос на знакомство автоматически не отправляется.',
                          'The node will see whose key you check. A contact request won’t be sent automatically.',
                        ),
                      ),
                    ),
                    for (final String id in space['missing'])
                      ListTile(
                        title: SelectableText(id),
                        trailing: IconButton(
                          tooltip: ui(
                            'Проверить ключ и открыть чат',
                            'Check key and open chat',
                          ),
                          icon: const Icon(Icons.person_search_outlined),
                          onPressed: onOpenMember == null
                              ? null
                              : () => onOpenMember!(space, id),
                        ),
                      ),
                  ],
                ),
              ExpansionTile(
                title: Text(ui('Сведения о сообществе', 'Community details')),
                children: [
                  ListTile(
                    title: SelectableText(
                      [
                        if ((space['desc'] as String).isNotEmpty) space['desc'],
                        space['gid'],
                      ].join('\n'),
                    ),
                  ),
                ],
              ),
            ],
          ),
      ],
    );
  }

  Widget _reactions(Map<String, dynamic> space, Map item, String kind) {
    final rows = item['reactions'] as List? ?? const [];
    final mine =
        rows.where((r) => r['mine'] == true).firstOrNull?['emoji'] as String?;
    final public = item['myPublicReaction'] as String?;
    final enabled =
        onReaction != null &&
        (item['protected'] == true
            ? (space['protectedReact'] as List?)?.contains(item['channel']) ==
                  true
            : space['react'] == true);
    if (!enabled && rows.isEmpty && public == null) {
      return const SizedBox.shrink();
    }
    return Wrap(
      spacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final reaction in rows)
          Chip(
            visualDensity: VisualDensity.compact,
            avatar: reaction['mine'] == true
                ? Icon(
                    Icons.check,
                    size: 16,
                    semanticLabel: ui('Ваша реакция', 'Your reaction'),
                  )
                : null,
            label: Text(
              ui(
                "${reaction['emoji']} · ${reaction['count']}"
                    "${reaction['publicCount'] == null ? '' : ' · публично ${reaction["publicCount"]}'}",
                '${reaction['emoji']} · ${reaction['count']}${reaction['publicCount'] == null ? '' : ' · public ${reaction["publicCount"]}'}',
              ),
              style: const TextStyle(fontFamilyFallback: ['NotoEmoji']),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        if (public != null)
          Text(
            ui(
              'Ваша публичная реакция · $public',
              'Your public reaction · $public',
            ),
            style: const TextStyle(fontFamilyFallback: ['NotoEmoji']),
          ),
        if (enabled)
          Builder(
            builder: (context) => IconButton(
              tooltip: ui('Реакция', 'Reaction'),
              icon: const Icon(Icons.add_reaction_outlined, size: 20),
              onPressed: () async {
                var publish = public != null;
                final emoji = await pickReaction(
                  context,
                  mine ?? public ?? '',
                  alreadyPublic: publish,
                  onPublic: kind == 'spacePost' && item['public'] == true
                      ? (v) => publish = v
                      : null,
                );
                if (context.mounted && emoji != null) {
                  onReaction!(
                    space,
                    kind,
                    item,
                    emoji,
                    mine,
                    public != null || (publish && emoji.isNotEmpty),
                  );
                }
              },
            ),
          ),
      ],
    );
  }

  /// An inline attachment: its bytes came with the row, so no media path is
  /// needed. Offered as a download only — never rendered inline as an image or
  /// HTML, because the type is the peer's claim.
  Widget _attachment(Map att, BuildContext context, String gid) {
    final name = att['name'] as String;
    // A REFERENCE carries no bytes: the row names external content. Offer to ask for
    // it, and say plainly that asking is not receiving. An INLINE attachment already
    // has its bytes and is saved directly.
    if (att['reference'] == true) {
      final cid = att['cid'] as String;
      return TextButton.icon(
        onPressed: () async {
          final sent = (await _fetchVeilReference(
            cid.toJS,
            gid.toJS,
            (att['channelId'] as String?)?.toJS,
            (att['channelEpoch'] as int?)?.toJS,
          ).toDart).toDart;
          if (!context.mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                sent
                    ? ui('Запрошено: $name', 'Requested: $name')
                    : ui(
                        'Не удалось запросить: $name',
                        'Could not request: $name',
                      ),
              ),
            ),
          );
        },
        icon: const Icon(Icons.cloud_download),
        label: Text(ui('Запросить $name', 'Request $name')),
      );
    }
    final size = att['size'] as int;
    return TextButton.icon(
      onPressed: () => _saveVeilFile(name.toJS, (att['data'] as String).toJS),
      icon: const Icon(Icons.download),
      label: Text(
        ui(
          'Скачать $name · ${(size / 1024).ceil()} КиБ',
          'Download $name · ${(size / 1024).ceil()} KiB',
        ),
      ),
    );
  }

  String _quote(List comments, String ref) {
    final parent = comments.where((c) => c['id'] == ref).firstOrNull;
    if (parent == null) {
      return ui('Ответ на удалённый комментарий', 'Reply to a deleted comment');
    }
    return ui(
      "↪ ${parent['body'] == '' ? 'Вложение' : parent['body']}",
      '↪ ${parent['body'] == '' ? 'Attachment' : parent['body']}',
    );
  }

  Iterable<Widget> _channels(
    Map<String, dynamic> space,
    Set<String> authors,
  ) sync* {
    final channels = space['channels'] as List;
    final folders = {
      for (final c in channels)
        if (c['kind'] == 'category') c['id'],
    };
    for (final c in channels) {
      if (c['kind'] == 'category') {
        yield ExpansionTile(
          key: ValueKey(c['id']),
          initiallyExpanded: true,
          leading: const Icon(Icons.folder_outlined),
          title: Text(c['name']),
          childrenPadding: const EdgeInsetsDirectional.only(start: 12),
          children: [
            for (final child in channels)
              if (child['category'] == c['id']) _channel(space, child, authors),
          ],
        );
      } else if (!folders.contains(c['category'])) {
        yield _channel(space, c, authors);
      }
    }
  }

  Widget _channel(
    Map<String, dynamic> space,
    Map channel,
    Set<String> authors,
  ) {
    final id = channel['id'] as String;
    final messages = (space['messages'] as List).where(
      (m) => m['channel'] == id,
    );
    final canReply = (space['write'] as List?)?.contains(id) == true;
    final label = channelLabel(space, channel);
    return ExpansionTile(
      key: ValueKey(id),
      leading: channel['protected'] == true
          ? const Icon(Icons.lock_outline)
          : null,
      title: Text(label),
      children: [
        if (messages.isEmpty)
          ListTile(
            title: Text(ui('Нет доступных сообщений', 'No messages available')),
          ),
        for (final msg in messages)
          ListTile(
            title: Text(
              msg['mine'] == true
                  ? ui('Вы', 'You')
                  : msg['owner'] == true
                  ? ui('Владелец', 'Owner')
                  : authorLabel(authors, msg['author']),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if ((msg['body'] as String).isNotEmpty)
                  SelectableText(msg['body']),
                _reactions(space, msg, 'message'),
                // An inline attachment carries its own bytes, so it can be saved
                // without a media path. Only an allow-list of types is offered as
                // a link: a peer must not be able to name a type the browser would
                // execute in this origin.
                if (msg['attachment'] != null)
                  Builder(
                    builder: (rowContext) => _attachment(
                      msg['attachment'] as Map,
                      rowContext,
                      space['gid'] as String,
                    ),
                  ),
              ],
            ),
          ),
        if (canReply)
          TextButton.icon(
            onPressed: () => onReply(space, channel),
            icon: const Icon(Icons.reply),
            label: Text(ui('Ответить в $label', 'Reply in $label')),
          ),
      ],
    );
  }
}

/// Keep the same author identifiable across the feed and channel history.
String authorLabel(Set<String> authors, String id) {
  if (id.length <= 12) return id;
  var end = 12;
  while (end < id.length &&
      authors.any(
        (other) => other != id && other.startsWith(id.substring(0, end)),
      )) {
    end++;
  }
  return id.substring(0, end);
}

String channelLabel(Map space, Map channel) {
  final name = channel['name'] as String;
  final id = channel['id'] as String;
  final others = (space['channels'] as List).where(
    (c) => c['name'] == name && c['id'] != id,
  );
  if (others.isEmpty) return '#$name';
  var end = 8;
  while (end < id.length &&
      others.any((c) => (c['id'] as String).startsWith(id.substring(0, end)))) {
    end++;
  }
  return '#$name · ${id.substring(0, end)}';
}
