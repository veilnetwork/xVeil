import 'package:flutter/material.dart';

class PersonalCloud extends StatefulWidget {
  const PersonalCloud({
    super.key,
    required this.rows,
    required this.downloading,
    required this.download,
    this.upload,
    this.createFolder,
    this.editFolder,
  });

  final List<Map<String, dynamic>> rows;
  final String? downloading;
  final void Function(String?, Map<String, dynamic>?)? upload;
  final void Function(String?, String)? createFolder;
  final ValueChanged<Map<String, dynamic>>? editFolder;
  final void Function(String id, String cid) download;

  @override
  State<PersonalCloud> createState() => _PersonalCloudState();
}

class _PersonalCloudState extends State<PersonalCloud> {
  String? folder;
  int limit = 30;

  void open(String? id) => setState(() {
    folder = id;
    limit = 30;
  });

  @override
  void didUpdateWidget(PersonalCloud oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (folder != null &&
        !widget.rows.any((r) => r['type'] == 'folder' && r['id'] == folder)) {
      folder = null;
      limit = 30;
    }
  }

  Future<void> addFolder([Map<String, dynamic>? row]) async {
    final parent = folder;
    String name = row?['name'] ?? '';
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, redraw) => AlertDialog(
          title: Text(row == null ? 'Новая папка' : 'Переименовать папку'),
          content: TextFormField(
            initialValue: row?['name'],
            autofocus: true,
            maxLength: 180,
            decoration: const InputDecoration(labelText: 'Название'),
            onChanged: (value) => redraw(() => name = value.trim()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed:
                  name.isEmpty ||
                      name == row?['name'] ||
                      RegExp(r'[/\\:]').hasMatch(name)
                  ? null
                  : () => Navigator.pop(ctx, name),
              child: Text(row == null ? 'Создать' : 'Сохранить'),
            ),
          ],
        ),
      ),
    );
    if (mounted && chosen != null && folder == parent) {
      if (row == null) {
        widget.createFolder?.call(parent, chosen);
      } else {
        update(row, 'rename', parent, chosen);
      }
    }
  }

  void update(
    Map<String, dynamic> row,
    String operation,
    String? parent,
    String name,
  ) {
    widget.editFolder?.call({
      'folder': true,
      'operation': operation,
      'replace': row,
      'parent': parent,
      'name': name,
    });
  }

  Map<String, String> destinations(Map<String, dynamic> row) {
    final folders = {
      for (final f in widget.rows)
        if (f['type'] == 'folder') f['id'] as String: f,
    };
    final paths = <String, String>{if (folder != null) '': 'Личное облако'};
    for (final id in folders.keys) {
      if (id == folder) continue;
      final seen = <String>{row['id']};
      final names = <String>[];
      String? cursor = id;
      while (cursor != null &&
          seen.add(cursor) &&
          folders.containsKey(cursor)) {
        names.add(folders[cursor]!['name']);
        cursor = folders[cursor]!['parent'];
      }
      if (cursor == null) paths[id] = names.reversed.join(' / ');
    }
    return paths;
  }

  Future<void> changeFolder(Map<String, dynamic> row, String action) async {
    if (action == 'rename') return addFolder(row);
    final original = folder;
    final String name = row['name'];
    if (action == 'move') {
      final paths = destinations(row);
      final destination = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text('Куда переместить «$name»?'),
          children: [
            for (final entry in paths.entries)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, entry.key),
                child: Text(
                  paths.values.where((v) => v == entry.value).length > 1
                      ? '${entry.value} · ${entry.key}'
                      : entry.value,
                ),
              ),
          ],
        ),
      );
      if (mounted && destination != null && original == folder) {
        update(row, action, destination.isEmpty ? null : destination, name);
      }
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Удалить папку «$name»?'),
        content: const Text(
          'Папка исчезнет на всех связанных устройствах. Её содержимое переместится на уровень выше.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true && original == folder) {
      update(row, 'delete', original, name);
    }
  }

  @override
  Widget build(BuildContext context) {
    final parent = widget.rows
        .where((r) => r['type'] == 'folder' && r['id'] == folder)
        .firstOrNull;
    final children = widget.rows.where((r) => r['parent'] == folder).toList()
      ..sort((a, b) {
        final af = a['type'] == 'folder';
        if (af != (b['type'] == 'folder')) return af ? -1 : 1;
        return (a['name'] as String).toLowerCase().compareTo(
          (b['name'] as String).toLowerCase(),
        );
      });
    return ExpansionTile(
      leading: const Icon(Icons.cloud_outlined),
      title: const Text('Личное облако'),
      subtitle: const Text(
        'До 16 МиБ на файл. Для передачи держите оба устройства в сети.',
      ),
      children: [
        if (parent != null)
          ListTile(
            leading: const Icon(Icons.arrow_upward),
            title: Text(parent['name']),
            subtitle: const Text('На уровень выше'),
            onTap: () => open(parent['parent']),
          ),
        Wrap(
          children: [
            if (widget.upload != null)
              TextButton.icon(
                icon: const Icon(Icons.upload_file),
                label: const Text('Загрузить файл'),
                onPressed: () => widget.upload!(folder, null),
              ),
            if (widget.createFolder != null)
              TextButton.icon(
                icon: const Icon(Icons.create_new_folder_outlined),
                label: const Text('Новая папка'),
                onPressed: addFolder,
              ),
          ],
        ),
        if (children.isEmpty) const ListTile(title: Text('Папка пуста')),
        for (final row in children.take(limit))
          if (row['type'] == 'folder')
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(row['name']),
              trailing: widget.editFolder == null
                  ? const Icon(Icons.chevron_right)
                  : PopupMenuButton<String>(
                      tooltip: 'Действия с папкой',
                      onSelected: (action) => changeFolder(row, action),
                      itemBuilder: (_) => [
                        const PopupMenuItem(
                          value: 'rename',
                          child: Text('Переименовать'),
                        ),
                        if (destinations(row).isNotEmpty)
                          const PopupMenuItem(
                            value: 'move',
                            child: Text('Переместить'),
                          ),
                        const PopupMenuItem(
                          value: 'delete',
                          child: Text('Удалить папку'),
                        ),
                      ],
                    ),
              onTap: () => open(row['id']),
            )
          else
            file(row),
        if (children.length > limit)
          TextButton(
            onPressed: () => setState(() => limit += 30),
            child: const Text('Показать ещё'),
          ),
      ],
    );
  }

  Widget file(Map<String, dynamic> row) {
    final int size = row['size'];
    final String cid = row['cid'];
    final reason = size > 16 * 1024 * 1024
        ? 'Для файлов больше 16 МиБ нужен установленный xVeil'
        : size == 0
        ? 'Пустой файл'
        : row['source'] == null
        ? 'Нет подтверждённого источника'
        : null;
    return ListTile(
      leading: Icon(switch (row['type']) {
        'note' => Icons.note_outlined,
        'task' => Icons.task_alt,
        'calendarEvent' => Icons.event,
        _ => Icons.insert_drive_file_outlined,
      }),
      title: Text(row['name']),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            [
              if (row['conflict'] == true)
                'Параллельная версия №${row['revision']} · ${cid.substring(0, 8)}',
              if (size > 0)
                size < 1024 ? '$size Б' : '${(size / 1024).ceil()} КиБ',
              ?reason,
            ].join(' · '),
          ),
          if (widget.upload != null && row['type'] == 'file')
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => widget.upload!(folder, row),
                child: const Text('Заменить файл'),
              ),
            ),
        ],
      ),
      trailing: reason != null
          ? null
          : widget.downloading == cid
          ? const SizedBox.square(
              dimension: 24,
              child: CircularProgressIndicator(
                semanticsLabel: 'Скачивание файла',
              ),
            )
          : IconButton(
              tooltip: 'Скачать файл',
              icon: const Icon(Icons.download),
              onPressed: widget.downloading == null
                  ? () => widget.download(row['id'], cid)
                  : null,
            ),
    );
  }
}
