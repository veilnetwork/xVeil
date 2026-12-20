import 'language.dart';
import 'editor_dialogs.dart';
import 'dart:convert';
import 'package:flutter/material.dart';

typedef CollectionRowData = Map<String, dynamic>;

String _date(int ms, bool allDay) {
  final time = DateTime.fromMillisecondsSinceEpoch(ms).toString();
  return time.substring(0, allDay ? 10 : 16);
}

class SharedCollection extends StatelessWidget {
  const SharedCollection({
    super.key,
    required this.document,
    required this.dialogs,
    required this.current,
    required this.send,
  });
  final EditorDialogs dialogs;
  final CollectionRowData document;
  final bool Function() current;
  final ValueChanged<CollectionRowData> send;

  @override
  Widget build(BuildContext context) {
    final tasks = document['kind'] == 'taskList';
    final rows = (document['rows'] as List).cast<CollectionRowData>();
    final waiting = document['waiting'] == true;
    final edit =
        document['editable'] == true &&
        !waiting &&
        document['conflict'] != true;
    final add = tasks
        ? ui('Добавить задачу', 'Add task')
        : ui('Добавить событие', 'Add event');
    Future<void> open([CollectionRowData? row]) async {
      final result = await dialogs.show<CollectionRowData>(
        document: document,
        context: context,
        builder: (_) => _Editor(
          dialogs: dialogs,
          document: document,
          task: tasks,
          row: row,
          current: current,
          position: tasks && rows.isNotEmpty
              ? (rows.last['position'] as int) + 1
              : 0,
        ),
      );
      if (result != null && context.mounted && current()) {
        send({'body': jsonEncode(result)});
      }
    }

    return ExpansionTile(
      leading: Icon(tasks ? Icons.checklist : Icons.event),
      title: Text(tasks ? ui('Задачи', 'Tasks') : ui('Календарь', 'Calendar')),
      subtitle: Text(
        rows.isEmpty
            ? ui('Пока пусто', 'Nothing here yet')
            : rows.first['title'],
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      children: [
        for (final row in rows)
          ListTile(
            key: ValueKey(row['id']),
            leading: tasks
                ? Checkbox(
                    value: row['completed'],
                    onChanged: !edit
                        ? null
                        : (value) {
                            if (current()) {
                              send({
                                'body': jsonEncode({
                                  'id': row['id'],
                                  'fields': {'completed': value},
                                }),
                              });
                            }
                          },
                  )
                : null,
            title: SelectableText(row['title']),
            subtitle: SelectableText(
              [
                if (tasks && row['due'] != null) _date(row['due'], false),
                if (!tasks) ...[
                  '${_date(row['start'], row['allDay'])} — ${_date(row['end'], row['allDay'])}',
                  if (row['location'] != '') row['location'],
                ],
                if (row['notes'] != '') row['notes'],
              ].join('\n'),
            ),
            trailing: edit
                ? IconButton(
                    tooltip: ui('Изменить', 'Edit'),
                    onPressed: () => open(row),
                    icon: const Icon(Icons.edit_outlined),
                  )
                : null,
          ),
        if (document['conflict'] == true)
          Text(
            ui(
              'Два устройства изменили одну версию. Здесь сохранён ваш вариант. Сверьте его с владельцем.',
              'Two devices edited the same version. Your copy is saved here. Compare it with the owner’s copy.',
            ),
          )
        else if (waiting)
          TextButton.icon(
            onPressed: () => send({'retry': true}),
            icon: const Icon(Icons.refresh),
            label: Text(
              ui('Нет подтверждения · Повторить', 'No confirmation · Retry'),
            ),
          )
        else if (edit)
          TextButton.icon(
            onPressed: () => open(),
            icon: const Icon(Icons.add),
            label: Text(add),
          )
        else
          Text(ui('Только просмотр', 'View only')),
      ],
    );
  }
}

class _Editor extends StatefulWidget {
  final EditorDialogs dialogs;
  final CollectionRowData document;
  const _Editor({
    required this.dialogs,
    required this.document,
    required this.task,
    required this.row,
    required this.current,
    required this.position,
  });
  final bool task;
  final CollectionRowData? row;
  final int position;
  final bool Function() current;
  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final row = widget.row;
  late final task = widget.task;
  late String title = row?['title'] ?? '',
      notes = row?['notes'] ?? '',
      location = row?['location'] ?? '';
  late bool allDay = row?['allDay'] ?? false;
  late int? start = task
      ? (row?['due'])
      : row?['start'] ?? DateTime.now().millisecondsSinceEpoch;
  late int end = row?['end'] ?? (start ?? 0) + 3600000;
  bool removing = false;
  String? error;

  Future<void> pick(bool last) async {
    final previous = last ? end : start;
    final initial = previous == null
        ? DateTime.now()
        : DateTime.fromMillisecondsSinceEpoch(previous);
    final day = await widget.dialogs.show<DateTime>(
      context: context,
      document: widget.document,
      builder: (_) => DatePickerDialog(
        initialDate: initial.year < 1970 || initial.year > 9999
            ? DateTime.now()
            : initial,
        firstDate: DateTime(1970),
        lastDate: DateTime(9999, 12, 31),
      ),
    );
    if (day == null || !mounted) return;
    final time = allDay
        ? const TimeOfDay(hour: 0, minute: 0)
        : await widget.dialogs.show<TimeOfDay>(
            context: context,
            document: widget.document,
            builder: (_) =>
                TimePickerDialog(initialTime: TimeOfDay.fromDateTime(initial)),
          );
    if (time == null || !mounted) return;
    final ms = DateTime(
      day.year,
      day.month,
      day.day,
      time.hour,
      time.minute,
    ).millisecondsSinceEpoch;
    setState(() {
      if (last) {
        end = ms;
      } else {
        if (!task && end < ms) end = ms + 3600000;
        start = ms;
      }
    });
  }

  void save() {
    if (!widget.current()) {
      setState(
        () => error = ui(
          'Данные изменились или доступ закрыт. Откройте список заново.',
          'The data changed or access was revoked. Reopen the list.',
        ),
      );
      return;
    }
    if (removing) {
      Navigator.pop(context, {'id': row!['id'], 'delete': true});
      return;
    }
    if (title.trim().isEmpty ||
        utf8.encode(title.trim()).length > 512 ||
        utf8.encode(notes).length > 8192 ||
        utf8.encode(location).length > 1024) {
      setState(
        () => error = ui(
          'Укажите название и проверьте длину полей.',
          'Enter a title and check the length of each field.',
        ),
      );
      return;
    }
    if (!task && end < start!) {
      setState(
        () => error = ui(
          'Окончание раньше начала.',
          'The end is before the start.',
        ),
      );
      return;
    }
    final fields = <String, dynamic>{
      'title': title.trim(),
      'notes': notes,
      if (task) ...{
        'due': start,
        if (row == null) ...{'position': widget.position, 'completed': false},
      } else ...{
        'start': start,
        'end': end,
        'allDay': allDay,
        'location': location,
      },
    };
    if (row != null) fields.removeWhere((k, v) => row![k] == v);
    Navigator.pop(
      context,
      fields.isEmpty
          ? null
          : {if (row != null) 'id': row!['id'], 'fields': fields},
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(
      removing
          ? ui('Удалить запись?', 'Delete this entry?')
          : task
          ? ui('Задача', 'Task')
          : ui('Событие', 'Event'),
    ),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!removing) ...[
          TextFormField(
            initialValue: title,
            decoration: InputDecoration(labelText: ui('Название', 'Name')),
            onChanged: (v) => title = v,
          ),
          if (!task) ...[
            TextFormField(
              initialValue: location,
              decoration: InputDecoration(labelText: ui('Место', 'Location')),
              onChanged: (v) => location = v,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(ui('Весь день', 'All day')),
              value: allDay,
              onChanged: (v) => setState(() => allDay = v),
            ),
          ],
          Wrap(
            children: [
              TextButton(
                onPressed: () => pick(false),
                child: Text(
                  start == null
                      ? ui('Добавить срок', 'Add due date')
                      : ui(
                          '${task ? "Срок" : "Начало"} · ${_date(start!, allDay)}',
                          '${task ? "Due" : "Start"} · ${_date(start!, allDay)}',
                        ),
                ),
              ),
              if (task && start != null)
                IconButton(
                  onPressed: () => setState(() => start = null),
                  icon: const Icon(Icons.close),
                  tooltip: ui('Убрать срок', 'Remove due date'),
                ),
              if (!task)
                TextButton(
                  onPressed: () => pick(true),
                  child: Text(
                    ui(
                      'Конец · ${_date(end, allDay)}',
                      'End · ${_date(end, allDay)}',
                    ),
                  ),
                ),
            ],
          ),
          TextFormField(
            initialValue: notes,
            maxLines: 3,
            decoration: InputDecoration(
              labelText: ui('Описание', 'Description'),
            ),
            onChanged: (v) => notes = v,
          ),
        ] else
          Text(row!['title']),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    ),
    actions: [
      if (!removing && row != null)
        IconButton(
          tooltip: ui('Удалить', 'Delete'),
          onPressed: () => setState(() => removing = true),
          icon: const Icon(Icons.delete_outline),
        ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(ui('Отмена', 'Cancel')),
      ),
      FilledButton(
        onPressed: save,
        child: Text(
          removing ? ui('Удалить', 'Delete') : ui('Сохранить', 'Save'),
        ),
      ),
    ],
  );
}
