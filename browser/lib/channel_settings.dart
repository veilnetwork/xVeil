import 'language.dart';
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
    title: Text(ui('Управление каналами', 'Manage channels')),
    children: [
      ListTile(
        leading: const Icon(Icons.add),
        title: Text(ui('Создать текстовый канал', 'Create text channel')),
        onTap: () => change('create', null),
      ),
      ListTile(
        leading: const Icon(Icons.create_new_folder_outlined),
        title: Text(ui('Создать категорию', 'Create category')),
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
              if (c['default'] == true) ui('Основной', 'Default'),
              if (c['archived'] == true) ui('В архиве', 'Archived'),
              if (c['parentArchived'] == true)
                ui(
                  'Сначала восстановите категорию',
                  'Restore the category first',
                ),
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
                      ? ui('Действия с категорией', 'Category actions')
                      : ui('Действия с каналом', 'Channel actions'),
                  onSelected: (action) => change(action, c),
                  itemBuilder: (_) => [
                    if (c['archived'] == true)
                      PopupMenuItem(
                        value: 'restore',
                        child: Text(
                          ui('Вернуть из архива', 'Restore from archive'),
                        ),
                      )
                    else ...[
                      PopupMenuItem(
                        value: 'edit',
                        child: Text(ui('Изменить', 'Edit')),
                      ),
                      if (c['default'] != true) ...[
                        if (c['kind'] != 'category')
                          PopupMenuItem(
                            value: 'default',
                            child: Text(
                              ui('Сделать основным', 'Set as default'),
                            ),
                          ),
                        if (c['hasChildren'] != true)
                          PopupMenuItem(
                            value: 'archive',
                            child: Text(ui('В архив', 'Archive')),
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
      'create' || 'createCategory' => ui('Создать', 'Create'),
      'edit' => ui('Сохранить', 'Save'),
      'default' => ui('Сделать основным', 'Set as default'),
      'archive' => ui('В архив', 'Archive'),
      _ => ui('Вернуть из архива', 'Restore from archive'),
    };
    return AlertDialog(
      scrollable: true,
      title: Text(
        editing
            ? folder
                  ? (widget.channel == null
                        ? ui('Новая категория', 'New category')
                        : ui('Изменить категорию', 'Edit category'))
                  : (widget.channel == null
                        ? ui('Новый канал', 'New channel')
                        : ui('Изменить канал', 'Edit channel'))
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
              decoration: InputDecoration(labelText: ui('Название', 'Name')),
              onChanged: (v) => setState(() => name = v),
            ),
            TextFormField(
              initialValue: description,
              maxLength: 1024,
              maxLines: 3,
              decoration: InputDecoration(
                labelText: ui('Описание', 'Description'),
              ),
              onChanged: (v) => setState(() => description = v),
            ),
            if (canMove)
              DropdownButtonFormField<String>(
                initialValue: parent,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: ui('Категория', 'Category'),
                ),
                items: [
                  DropdownMenuItem(
                    value: '',
                    child: Text(ui('Без категории', 'No category')),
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
              Text(
                ui(
                  'В категорию можно объединить текстовые каналы.',
                  'Group text channels into a category.',
                ),
              )
            else
              Text(
                ui(
                  'Канал доступен участникам с правом просмотра.',
                  'Members with permission to view this channel can access it.',
                ),
              ),
          ] else ...[
            Text(folder ? name : '#$name'),
            if (widget.action == 'archive')
              Text(
                folder
                    ? ui(
                        'Категория исчезнет из списка.',
                        'The category will disappear from the list.',
                      )
                    : ui(
                        'Канал исчезнет из списка. История сохранится.',
                        'The channel will disappear from the list. Its history will be preserved.',
                      ),
              ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(ui('Отмена', 'Cancel')),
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
