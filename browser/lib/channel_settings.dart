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
      ListTile(
        leading: const Icon(Icons.create_new_folder_outlined),
        title: const Text('Создать категорию'),
        onTap: () => change('createCategory', null),
      ),
      for (final c in channels)
        ListTile(
          key: ValueKey(c['cid']),
          leading: Icon(
            c['kind'] == 'category' ? Icons.folder_outlined : Icons.tag,
          ),
          title: Text(c['name']),
          subtitle: Text(
            [
              if (c['default'] == true) 'Основной',
              if (c['archived'] == true) 'В архиве',
              if (c['parentArchived'] == true) 'Сначала восстановите категорию',
              if (c['category'] != null)
                for (final parent in channels)
                  if (parent['cid'] == c['category']) parent['name'] as String,
              (c['cid'] as String).substring(0, 8),
            ].join(' · '),
          ),
          trailing: c['parentArchived'] == true
              ? null
              : PopupMenuButton<String>(
                  tooltip: c['kind'] == 'category'
                      ? 'Действия с категорией'
                      : 'Действия с каналом',
                  onSelected: (action) => change(action, c),
                  itemBuilder: (_) => [
                    if (c['archived'] == true)
                      const PopupMenuItem(
                        value: 'restore',
                        child: Text('Вернуть из архива'),
                      )
                    else ...[
                      const PopupMenuItem(
                        value: 'edit',
                        child: Text('Изменить'),
                      ),
                      if (c['default'] != true) ...[
                        if (c['kind'] != 'category')
                          const PopupMenuItem(
                            value: 'default',
                            child: Text('Сделать основным'),
                          ),
                        if (c['hasChildren'] != true)
                          const PopupMenuItem(
                            value: 'archive',
                            child: Text('В архив'),
                          ),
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
    this.channels = const [],
  });
  final List channels;
  final String action, space;
  final Map? channel;
  @override
  State<ChannelDialog> createState() => _ChannelDialogState();
}

class _ChannelDialogState extends State<ChannelDialog> {
  late String name = widget.channel?['name'] ?? '';
  late String description = widget.channel?['desc'] ?? '';
  late String parent = widget.channel?['category'] ?? '';
  @override
  Widget build(BuildContext context) {
    final folder =
        widget.action == 'createCategory' ||
        widget.channel?['kind'] == 'category';
    final editing =
        widget.action == 'create' ||
        widget.action == 'createCategory' ||
        widget.action == 'edit';
    final folders = widget.channels.where(
      (c) => c['kind'] == 'category' && c['archived'] != true,
    );
    final canMove =
        !folder &&
        folders.isNotEmpty &&
        (parent.isEmpty || folders.any((c) => c['cid'] == parent));
    final label = switch (widget.action) {
      'create' || 'createCategory' => 'Создать',
      'edit' => 'Сохранить',
      'default' => 'Сделать основным',
      'archive' => 'В архив',
      _ => 'Вернуть из архива',
    };
    return AlertDialog(
      scrollable: true,
      title: Text(
        editing
            ? folder
                  ? (widget.channel == null
                        ? 'Новая категория'
                        : 'Изменить категорию')
                  : (widget.channel == null ? 'Новый канал' : 'Изменить канал')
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
            if (canMove)
              DropdownButtonFormField<String>(
                initialValue: parent,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Категория'),
                items: [
                  const DropdownMenuItem(
                    value: '',
                    child: Text('Без категории'),
                  ),
                  for (final c in folders)
                    DropdownMenuItem(
                      value: c['cid'] as String,
                      child: Text(
                        "${c['name']} · ${c['cid'].substring(0, 8)}",
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (id) => setState(() => parent = id ?? ''),
              ),
            if (folder)
              const Text('В категорию можно объединить текстовые каналы.')
            else
              const Text('Канал доступен участникам с правом просмотра.'),
          ] else ...[
            Text(folder ? name : '#$name'),
            if (widget.action == 'archive')
              Text(
                folder
                    ? 'Категория исчезнет из списка.'
                    : 'Канал исчезнет из списка. История сохранится.',
              ),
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
                    if (canMove) 'category': parent,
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
