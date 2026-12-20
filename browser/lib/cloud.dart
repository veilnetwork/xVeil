import 'language.dart';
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
                ? ui('Новая папка', 'New folder')
                : row['type'] == 'file'
                ? ui('Переименовать файл', 'Rename file')
                : ui('Переименовать папку', 'Rename folder'),
          ),
          content: TextFormField(
            initialValue: row?['name'],
            autofocus: true,
            maxLength: 180,
            decoration: InputDecoration(labelText: ui('Название', 'Name')),
            onChanged: (value) => redraw(() => name = value.trim()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(ui('Отмена', 'Cancel')),
            ),
            FilledButton(
              onPressed:
                  name.isEmpty ||
                      name == row?['name'] ||
                      RegExp(r'[/\\:]').hasMatch(name)
                  ? null
                  : () => Navigator.pop(ctx, name),
              child: Text(
                row == null ? ui('Создать', 'Create') : ui('Сохранить', 'Save'),
              ),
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
    final paths = <String, String>{
      if (folder != null) '': ui('Личное облако', 'Personal cloud'),
    };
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
          title: Text(
            ui('Куда переместить «$name»?', 'Where should “$name” go?'),
          ),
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
        ui('Переместить «$name» в корзину?', 'Move “$name” to trash?'),
        ui(
          'Файл исчезнет из облака на всех устройствах. Браузер сохранит зашифрованную копию для восстановления. Если потребуется, он сначала скачает файл.',
          'This file will disappear from the cloud on all devices. This browser will keep an encrypted copy for recovery and download it first if needed.',
        ),
        ui('В корзину', 'Move to trash'),
      ),
      'purge' => (
        ui('Удалить «$name» из корзины?', 'Delete “$name” from trash?'),
        ui(
          'Восстановить эту копию из браузера больше не получится.',
          'You will no longer be able to restore this copy from the browser.',
        ),
        ui('Удалить навсегда', 'Delete permanently'),
      ),
      'delete' => (
        ui('Удалить папку «$name»?', 'Delete folder “$name”?'),
        ui(
          'Папка исчезнет на всех связанных устройствах. Её содержимое переместится на уровень выше.',
          'This folder will disappear on all linked devices. Its contents will move up one level.',
        ),
        ui('Удалить', 'Delete'),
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
            child: Text(ui('Отмена', 'Cancel')),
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
      title: Text(ui('Личное облако', 'Personal cloud')),
      subtitle: Text(
        ui(
          'До 16 МиБ на файл. Для передачи держите оба устройства в сети.',
          'Up to 16 MiB per file. Keep both devices online during transfers.',
        ),
      ),
      children: [
        if (widget.saving)
          LinearProgressIndicator(
            semanticsLabel: ui('Сохранение изменений', 'Saving changes'),
          ),
        if (parent != null)
          ListTile(
            leading: const Icon(Icons.arrow_upward),
            title: Text(parent['name']),
            subtitle: Text(ui('На уровень выше', 'Up one level')),
            onTap: () => open(parent['parent']),
          ),
        Wrap(
          children: [
            if (widget.createNote != null)
              TextButton.icon(
                icon: const Icon(Icons.note_add_outlined),
                label: Text(ui('Новая заметка', 'New note')),
                onPressed: () => widget.createNote!(folder),
              ),
            if (widget.openMedia != null)
              TextButton.icon(
                icon: const Icon(Icons.perm_media_outlined),
                label: Text(ui('Медиа облака', 'Cloud media')),
                onPressed: widget.openMedia,
              ),
            if (widget.upload != null)
              TextButton.icon(
                icon: const Icon(Icons.upload_file),
                label: Text(ui('Загрузить файл', 'Upload file')),
                onPressed: () => widget.upload!(folder, null),
              ),
            if (widget.createFolder != null)
              TextButton.icon(
                icon: const Icon(Icons.create_new_folder_outlined),
                label: Text(ui('Новая папка', 'New folder')),
                onPressed: chooseName,
              ),
          ],
        ),
        if (folder == null && trash.isNotEmpty)
          ExpansionTile(
            leading: const Icon(Icons.delete_outline),
            title: Text(
              ui('Корзина · ${trash.length}', 'Trash · ${trash.length}'),
            ),
            subtitle: Text(
              ui('Только в этом браузере', 'Only in this browser'),
            ),
            children: [
              for (final row in trash)
                ListTile(
                  title: Text(row['name']),
                  subtitle: row['restorable'] == true
                      ? null
                      : Text(
                          row['deferred'] == true
                              ? ui(
                                  'Проверьте время на устройствах. Часть изменений ожидает синхронизации.',
                                  'Check the clocks on your devices. Some changes are waiting to sync.',
                                )
                              : ui(
                                  'В облаке уже есть более новая версия',
                                  'The cloud already has a newer version',
                                ),
                        ),
                  trailing: widget.editEntry == null
                      ? null
                      : PopupMenuButton<String>(
                          tooltip: ui('Действия в корзине', 'Trash actions'),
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
                                child: Text(
                                  ui('Скачать копию', 'Download a copy'),
                                ),
                              ),
                            if (row['restorable'] == true)
                              PopupMenuItem(
                                value: 'restore',
                                child: Text(ui('Восстановить', 'Restore')),
                              ),
                            PopupMenuItem(
                              value: 'purge',
                              child: Text(
                                ui('Удалить навсегда', 'Delete permanently'),
                              ),
                            ),
                          ],
                        ),
                ),
            ],
          ),
        if (children.isEmpty)
          ListTile(title: Text(ui('Папка пуста', 'Empty folder'))),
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
            child: Text(ui('Показать ещё', 'Show more')),
          ),
      ],
    );
  }

  Widget menu(Map<String, dynamic> row) {
    final directory = row['type'] == 'folder';
    return PopupMenuButton<String>(
      tooltip: directory
          ? ui('Действия с папкой', 'Folder actions')
          : ui('Действия с файлом', 'File actions'),
      onSelected: (action) => changeEntry(row, action),
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'rename',
          child: Text(ui('Переименовать', 'Rename')),
        ),
        if (destinations(row).isNotEmpty)
          PopupMenuItem(value: 'move', child: Text(ui('Переместить', 'Move'))),
        if (!directory && widget.upload != null)
          PopupMenuItem(
            value: 'replace',
            child: Text(ui('Заменить файл', 'Replace file')),
          ),
        if (!directory &&
            row['source'] != null &&
            row['size'] > 0 &&
            row['size'] <= 16 * 1024 * 1024)
          PopupMenuItem(
            value: 'trash',
            child: Text(ui('В корзину', 'Move to trash')),
          ),
        if (directory)
          PopupMenuItem(
            value: 'delete',
            child: Text(ui('Удалить папку', 'Delete folder')),
          ),
      ],
    );
  }

  Widget file(Map<String, dynamic> row) {
    final int size = row['size'];
    final String cid = row['cid'];
    final reason = size > 16 * 1024 * 1024
        ? ui(
            'Для файлов больше 16 МиБ нужен установленный xVeil',
            'Use the installed xVeil app for files over 16 MiB',
          )
        : size == 0
        ? ui('Пустой файл', 'Empty file')
        : row['source'] == null
        ? ui('Нет подтверждённого источника', 'No verified source')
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
                ui('Открыть заметку', 'Open note'),
              if (row['conflict'] == true)
                ui(
                  'Параллельная версия №${row['revision']} · ${cid.substring(0, 8)}',
                  'Concurrent version #${row['revision']} · ${cid.substring(0, 8)}',
                ),
              if (size > 0)
                size < 1024
                    ? ui('$size Б', '$size B')
                    : ui(
                        '${(size / 1024).ceil()} КиБ',
                        '${(size / 1024).ceil()} KiB',
                      ),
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
                child: Text(ui('Заменить файл', 'Replace file')),
              ),
            ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (reason == null)
            widget.downloading == cid
                ? SizedBox.square(
                    dimension: 24,
                    child: CircularProgressIndicator(
                      semanticsLabel: ui(
                        'Скачивание файла',
                        'Downloading file',
                      ),
                    ),
                  )
                : IconButton(
                    tooltip: ui('Скачать файл', 'Download file'),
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
        () => error = ui(
          'Введите название до 180 символов без двоеточия и косых черт.',
          'Enter up to 180 characters without colons, slashes or backslashes.',
        ),
      );
      return;
    }
    if (body.text.isEmpty || utf8.encode(body.text).length > 1024 * 1024) {
      setState(
        () => error = ui(
          'Введите текст объёмом до 1 МиБ.',
          'Enter up to 1 MiB of text.',
        ),
      );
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
              ? ui('Объединить версии заметки', 'Merge note versions')
              : texts.isEmpty
              ? ui('Новая заметка', 'New note')
              : ui('Заметка', 'Note'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        if (texts.length > 1) ...[
          Text(
            ui(
              'В редакторе собраны все версии. Проверьте текст перед объединением.',
              'All versions are in the editor. Review the text before merging.',
            ),
          ),
          for (final (index, text) in texts.indexed)
            ExpansionTile(
              title: Text(ui('Версия ${index + 1}', 'Version ${index + 1}')),
              children: [SelectableText(text)],
            ),
        ],
        TextField(
          onChanged: (_) => setState(() {}),
          controller: title,
          enabled: !widget.saving,
          decoration: InputDecoration(
            labelText: ui('Название заметки', 'Note title'),
          ),
        ),
        TextField(
          onChanged: (_) => setState(() {}),
          controller: body,
          enabled: !widget.saving,
          minLines: 4,
          maxLines: 12,
          decoration: InputDecoration(
            labelText: ui('Текст заметки', 'Note text'),
          ),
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
              child: Text(ui('Отмена', 'Cancel')),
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
                texts.length > 1
                    ? ui('Объединить и сохранить', 'Merge and save')
                    : ui('Сохранить', 'Save'),
              ),
            ),
          ],
        ),
      ],
    ),
  );
}
