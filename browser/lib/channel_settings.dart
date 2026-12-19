import 'package:flutter/material.dart';

class ChannelSettings extends StatelessWidget {
  const ChannelSettings({
    super.key,
    required this.channels,
    required this.change,
  });
  final List channels;
  final void Function(String, Map?) change;

  @override
  Widget build(BuildContext context) => ExpansionTile(
    leading: const Icon(Icons.tune),
    title: const Text('Управление каналами'),
    children: [
      ListTile(
        leading: const Icon(Icons.add),
        title: const Text('Создать текстовый канал'),
        onTap: () => change('create', null),
      ),
      for (final c in channels)
        ListTile(
          key: ValueKey(c['cid']),
          title: Text(c['name']),
          subtitle: Text(
            [
              if (c['default'] == true) 'Основной',
              if (c['archived'] == true) 'В архиве',
              (c['cid'] as String).substring(0, 8),
            ].join(' · '),
          ),
          trailing: PopupMenuButton<String>(
            tooltip: 'Действия с каналом',
            onSelected: (action) => change(action, c),
            itemBuilder: (_) => [
              if (c['archived'] == true)
                const PopupMenuItem(
                  value: 'restore',
                  child: Text('Вернуть из архива'),
                )
              else ...[
                const PopupMenuItem(value: 'edit', child: Text('Изменить')),
                if (c['default'] != true) ...[
                  const PopupMenuItem(
                    value: 'default',
                    child: Text('Сделать основным'),
                  ),
                  const PopupMenuItem(value: 'archive', child: Text('В архив')),
                ],
              ],
            ],
          ),
        ),
    ],
  );
}

class ChannelDialog extends StatefulWidget {
  const ChannelDialog({
    super.key,
    required this.action,
    required this.channel,
    required this.space,
  });
  final String action, space;
  final Map? channel;
  @override
  State<ChannelDialog> createState() => _ChannelDialogState();
}

class _ChannelDialogState extends State<ChannelDialog> {
  late String name = widget.channel?['name'] ?? '';
  late String description = widget.channel?['desc'] ?? '';
  @override
  Widget build(BuildContext context) {
    final editing = widget.action == 'create' || widget.action == 'edit';
    final label = switch (widget.action) {
      'create' => 'Создать',
      'edit' => 'Сохранить',
      'default' => 'Сделать основным',
      'archive' => 'В архив',
      _ => 'Вернуть из архива',
    };
    return AlertDialog(
      scrollable: true,
      title: Text(
        editing
            ? (widget.channel == null ? 'Новый канал' : 'Изменить канал')
            : '$label?',
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.space),
          if (editing) ...[
            const SizedBox(height: 12),
            TextFormField(
              autofocus: true,
              initialValue: name,
              maxLength: 100,
              decoration: const InputDecoration(labelText: 'Название'),
              onChanged: (v) => setState(() => name = v),
            ),
            TextFormField(
              initialValue: description,
              maxLength: 1024,
              maxLines: 3,
              decoration: const InputDecoration(labelText: 'Описание'),
              onChanged: (v) => setState(() => description = v),
            ),
            const Text('Канал доступен всем участникам сообщества.'),
          ] else ...[
            Text('#$name'),
            if (widget.action == 'archive')
              const Text('Канал исчезнет из списка. История сохранится.'),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed:
              name.trim().isEmpty ||
                  name.length > 100 ||
                  description.length > 1024
              ? null
              : () => Navigator.pop(context, {
                  'action': widget.action,
                  if (widget.channel != null) 'id': widget.channel!['cid'],
                  if (editing) ...{
                    'name': name.trim(),
                    'description': description.trim(),
                  },
                }),
          child: Text(label),
        ),
      ],
    );
  }
}
