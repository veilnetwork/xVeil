import 'dart:convert';

import 'package:flutter/material.dart';

class PersonalCloud extends StatefulWidget {
  const PersonalCloud({
    super.key,
    required this.rows,
    required this.downloading,
    required this.download,
    this.upload,
    this.createFolder,
    this.editEntry,
    this.saveTrash,
    this.openMedia,
    this.createNote,
    this.readNote,
    this.saving = false,
  });

  final List<Map<String, dynamic>> rows;
  final VoidCallback? openMedia;
  final ValueChanged<String?>? createNote;
  final ValueChanged<String>? readNote;
  final String? downloading;
  final bool saving;
  final void Function(String?, Map<String, dynamic>?)? upload;
  final void Function(String?, String)? createFolder;
  final ValueChanged<Map<String, dynamic>>? editEntry;
  final ValueChanged<Map<String, dynamic>>? saveTrash;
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

  Future<void> chooseName([Map<String, dynamic>? row]) async {
    final parent = folder;
    String name = row?['name'] ?? '';
    final chosen = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, redraw) => AlertDialog(
          title: Text(
            row == null
                ? 'Новая папка'
                : row['type'] == 'file'
                ? 'Переименовать файл'
                : 'Переименовать папку',
          ),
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
    widget.editEntry?.call({
      'folder': row['type'] == 'folder',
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
      final seen = <String>{if (row['type'] == 'folder') row['id']};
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

  Future<void> changeEntry(Map<String, dynamic> row, String action) async {
    if (action == 'replace') {
      widget.upload?.call(folder, row);
      return;
    }
    if (action == 'rename') return chooseName(row);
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
    if (action == 'restore') {
      update(row, action, original, name);
      return;
    }
    final prompt = switch (action) {
      'trash' => (
        'Переместить «$name» в корзину?',
        'Файл исчезнет из облака на всех устройствах. Браузер сохранит зашифрованную копию для восстановления. Если потребуется, он сначала скачает файл.',
        'В корзину',
      ),
      'purge' => (
        'Удалить «$name» из корзины?',
        'Восстановить эту копию из браузера больше не получится.',
        'Удалить навсегда',
      ),
      'delete' => (
        'Удалить папку «$name»?',
        'Папка исчезнет на всех связанных устройствах. Её содержимое переместится на уровень выше.',
        'Удалить',
      ),
      _ => null,
    };
    if (prompt == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(prompt.$1),
        content: Text(prompt.$2),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(prompt.$3),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true && original == folder) {
      update(row, action, original, name);
    }
  }

  @override
  Widget build(BuildContext context) {
    final parent = widget.rows
        .where((r) => r['type'] == 'folder' && r['id'] == folder)
        .firstOrNull;
    final trash = widget.rows.where((r) => r['type'] == 'trash').toList();
    final children =
        widget.rows
            .where((r) => r['type'] != 'trash' && r['parent'] == folder)
            .toList()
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
        if (widget.saving)
          const LinearProgressIndicator(semanticsLabel: 'Сохранение изменений'),
        if (parent != null)
          ListTile(
            leading: const Icon(Icons.arrow_upward),
            title: Text(parent['name']),
            subtitle: const Text('На уровень выше'),
            onTap: () => open(parent['parent']),
          ),
        Wrap(
          children: [
            if (widget.createNote != null)
              TextButton.icon(
                icon: const Icon(Icons.note_add_outlined),
                label: const Text('Новая заметка'),
                onPressed: () => widget.createNote!(folder),
              ),
            if (widget.openMedia != null)
              TextButton.icon(
                icon: const Icon(Icons.perm_media_outlined),
                label: const Text('Медиа облака'),
                onPressed: widget.openMedia,
              ),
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
                onPressed: chooseName,
              ),
          ],
        ),
        if (folder == null && trash.isNotEmpty)
          ExpansionTile(
            leading: const Icon(Icons.delete_outline),
            title: Text('Корзина · ${trash.length}'),
            subtitle: const Text('Только в этом браузере'),
            children: [
              for (final row in trash)
                ListTile(
                  title: Text(row['name']),
                  subtitle: row['restorable'] == true
                      ? null
                      : Text(
                          row['deferred'] == true
                              ? 'Проверьте время на устройствах. Часть изменений ожидает синхронизации.'
                              : 'В облаке уже есть более новая версия',
                        ),
                  trailing: widget.editEntry == null
                      ? null
                      : PopupMenuButton<String>(
                          tooltip: 'Действия в корзине',
                          onSelected: (action) {
                            if (action == 'download') {
                              widget.saveTrash?.call(row);
                            } else {
                              changeEntry(row, action);
                            }
                          },
                          itemBuilder: (_) => [
                            if (widget.saveTrash != null)
                              PopupMenuItem(
                                enabled: widget.downloading == null,
                                value: 'download',
                                child: const Text('Скачать копию'),
                              ),
                            if (row['restorable'] == true)
                              const PopupMenuItem(
                                value: 'restore',
                                child: Text('Восстановить'),
                              ),
                            const PopupMenuItem(
                              value: 'purge',
                              child: Text('Удалить навсегда'),
                            ),
                          ],
                        ),
                ),
            ],
          ),
        if (children.isEmpty) const ListTile(title: Text('Папка пуста')),
        for (final row in children.take(limit))
          if (row['type'] == 'folder')
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(row['name']),
              trailing: widget.editEntry == null
                  ? const Icon(Icons.chevron_right)
                  : menu(row),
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

  Widget menu(Map<String, dynamic> row) {
    final directory = row['type'] == 'folder';
    return PopupMenuButton<String>(
      tooltip: directory ? 'Действия с папкой' : 'Действия с файлом',
      onSelected: (action) => changeEntry(row, action),
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'rename', child: Text('Переименовать')),
        if (destinations(row).isNotEmpty)
          const PopupMenuItem(value: 'move', child: Text('Переместить')),
        if (!directory && widget.upload != null)
          const PopupMenuItem(value: 'replace', child: Text('Заменить файл')),
        if (!directory &&
            row['source'] != null &&
            row['size'] > 0 &&
            row['size'] <= 16 * 1024 * 1024)
          const PopupMenuItem(value: 'trash', child: Text('В корзину')),
        if (directory)
          const PopupMenuItem(value: 'delete', child: Text('Удалить папку')),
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
      onTap: row['type'] == 'note' && reason == null && widget.readNote != null
          ? () => widget.readNote!(row['id'])
          : null,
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
              if (row['type'] == 'note' &&
                  reason == null &&
                  widget.readNote != null)
                'Открыть заметку',
              if (row['conflict'] == true)
                'Параллельная версия №${row['revision']} · ${cid.substring(0, 8)}',
              if (size > 0)
                size < 1024 ? '$size Б' : '${(size / 1024).ceil()} КиБ',
              ?reason,
            ].join(' · '),
          ),
          if (widget.editEntry == null &&
              widget.upload != null &&
              row['type'] == 'file')
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: () => widget.upload!(folder, row),
                child: const Text('Заменить файл'),
              ),
            ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (reason == null)
            widget.downloading == cid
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
          if (widget.editEntry != null && row['type'] == 'file') menu(row),
        ],
      ),
    );
  }
}

class CloudNoteEditor extends StatefulWidget {
  const CloudNoteEditor({
    super.key,
    required this.draft,
    required this.saving,
    required this.publish,
    required this.close,
  });

  final Map<String, dynamic> draft;
  final bool saving;
  final ValueChanged<Map<String, dynamic>> publish;
  final VoidCallback close;

  @override
  State<CloudNoteEditor> createState() => _CloudNoteEditorState();
}

class _CloudNoteEditorState extends State<CloudNoteEditor> {
  late final texts = (widget.draft['texts'] as List).cast<String>();
  late final title = TextEditingController(text: widget.draft['name']);
  late final body = TextEditingController(text: texts.join('\n\n'));
  String? error;

  @override
  void dispose() {
    title.dispose();
    body.dispose();
    super.dispose();
  }

  void save() {
    final name = title.text.trim();
    if (name.isEmpty ||
        name.length > 180 ||
        RegExp(
          r'[\x00-\x1f\x7f/\\:\u202a-\u202e\u2066-\u2069]|^\.+$',
        ).hasMatch(name)) {
      setState(
        () => error =
            'Введите название до 180 символов без двоеточия и косых черт.',
      );
      return;
    }
    if (body.text.isEmpty || utf8.encode(body.text).length > 1024 * 1024) {
      setState(() => error = 'Введите текст объёмом до 1 МиБ.');
      return;
    }
    setState(() => error = null);
    widget.publish({
      'operation': 'note',
      'name': name,
      'text': body.text,
      'parent': widget.draft['parent'],
      if (widget.draft['id'] != null) ...{
        'replace': {'id': widget.draft['id']},
        'version': widget.draft['version'],
      },
    });
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          texts.length > 1
              ? 'Объединить версии заметки'
              : texts.isEmpty
              ? 'Новая заметка'
              : 'Заметка',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (texts.length > 1) ...[
          const Text(
            'В редакторе собраны все версии. Проверьте текст перед объединением.',
          ),
          for (final (index, text) in texts.indexed)
            ExpansionTile(
              title: Text('Версия ${index + 1}'),
              children: [SelectableText(text)],
            ),
        ],
        TextField(
          onChanged: (_) => setState(() {}),
          controller: title,
          enabled: !widget.saving,
          decoration: const InputDecoration(labelText: 'Название заметки'),
        ),
        TextField(
          onChanged: (_) => setState(() {}),
          controller: body,
          enabled: !widget.saving,
          minLines: 4,
          maxLines: 12,
          decoration: const InputDecoration(labelText: 'Текст заметки'),
        ),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (widget.saving) const LinearProgressIndicator(),
        Wrap(
          spacing: 8,
          children: [
            TextButton(
              onPressed: widget.saving ? null : widget.close,
              child: const Text('Отмена'),
            ),
            FilledButton(
              onPressed:
                  widget.saving ||
                      (texts.length == 1 &&
                          title.text.trim() == widget.draft['name'] &&
                          body.text == texts.first)
                  ? null
                  : save,
              child: Text(
                texts.length > 1 ? 'Объединить и сохранить' : 'Сохранить',
              ),
            ),
          ],
        ),
      ],
    ),
  );
}
