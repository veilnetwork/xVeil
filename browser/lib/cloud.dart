import 'package:flutter/material.dart';

class PersonalCloud extends StatefulWidget {
  const PersonalCloud({
    super.key,
    required this.rows,
    required this.downloading,
    required this.download,
  });

  final List<Map<String, dynamic>> rows;
  final String? downloading;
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
        'Только для чтения. Файлы скачиваются с другого устройства по запросу.',
      ),
      children: [
        if (parent != null)
          ListTile(
            leading: const Icon(Icons.arrow_upward),
            title: Text(parent['name']),
            subtitle: const Text('На уровень выше'),
            onTap: () => open(parent['parent']),
          ),
        if (children.isEmpty) const ListTile(title: Text('Папка пуста')),
        for (final row in children.take(limit))
          if (row['type'] == 'folder')
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: Text(row['name']),
              trailing: const Icon(Icons.chevron_right),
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
      subtitle: Text(
        [
          if (row['conflict'] == true)
            'Параллельная версия №${row['revision']} · ${cid.substring(0, 8)}',
          if (size > 0) size < 1024 ? '$size Б' : '${(size / 1024).ceil()} КиБ',
          ?reason,
        ].join(' · '),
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
              tooltip: 'Скачать с другого устройства',
              icon: const Icon(Icons.download),
              onPressed: widget.downloading == null
                  ? () => widget.download(row['id'], cid)
                  : null,
            ),
    );
  }
}
