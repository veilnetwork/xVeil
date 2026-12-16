import 'package:flutter/material.dart';

class Communities extends StatelessWidget {
  const Communities({super.key, required this.spaces, required this.onReply});
  final List<Map<String, dynamic>> spaces;
  final void Function(Map<String, dynamic>, Map) onReply;

  @override
  Widget build(BuildContext context) => ExpansionTile(
    title: const Text('Сообщества собеседника'),
    children: [
      for (final space in spaces)
        ExpansionTile(
          key: ValueKey(space['gid']),
          title: Text(space['name']),
          children: [
            for (final channel in space['channels']) _channel(space, channel),
            if ((space['missing'] as List?)?.isNotEmpty == true)
              ListTile(
                title: const Text(
                  'Чтобы ответить, откройте чаты с этими участниками и вернитесь к владельцу.',
                ),
                subtitle: SelectableText((space['missing'] as List).join('\n')),
              ),
            ExpansionTile(
              title: const Text('Сведения о сообществе'),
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

  Widget _channel(Map<String, dynamic> space, Map channel) {
    final id = channel['id'] as String;
    final messages = (space['messages'] as List).where(
      (m) => m['channel'] == id,
    );
    final canReply = (space['write'] as List?)?.contains(id) == true;
    final label = channelLabel(space, channel);
    return ExpansionTile(
      key: ValueKey(id),
      title: Text(label),
      children: [
        if (messages.isEmpty)
          const ListTile(title: Text('Нет доступных сообщений')),
        for (final msg in messages)
          ListTile(
            title: Text(
              msg['mine'] == true
                  ? 'Вы'
                  : msg['owner'] == true
                  ? 'Владелец'
                  : (msg['author'] as String).substring(0, 12),
            ),
            subtitle: SelectableText(msg['body']),
          ),
        if (canReply)
          TextButton.icon(
            onPressed: () => onReply(space, channel),
            icon: const Icon(Icons.reply),
            label: Text('Ответить в $label'),
          ),
      ],
    );
  }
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
