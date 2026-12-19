import 'dart:convert';
import 'package:flutter/material.dart';

typedef CollectionRowData = Map<String, dynamic>;

// Keep a handle to the exact editor and any nested picker. An access
// change must never dismiss an unrelated route above the document.
class DocumentDialogs {
  final _open = <Route<dynamic>, CollectionRowData>{};

  Future<T?> show<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    CollectionRowData? document,
  }) async {
    if (document == null) {
      return showDialog<T>(context: context, builder: builder);
    }
    final route = DialogRoute<T>(context: context, builder: builder);
    _open[route] = document;
    try {
      return await Navigator.of(context, rootNavigator: true).push(route);
    } finally {
      _open.remove(route);
    }
  }

  void reconcile(Iterable<CollectionRowData> documents) {
    for (final route in _open.keys.toList().reversed) {
      final original = _open[route]!;
      if (documents.any(
        (d) =>
            d['id'] == original['id'] &&
            d['grant'] == original['grant'] &&
            d['editor'] == true,
      )) {
        continue;
      }
      _open.remove(route);
      if (route.isActive) route.navigator!.removeRoute(route);
    }
  }
}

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
  final DocumentDialogs dialogs;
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
    final add = tasks ? 'Добавить задачу' : 'Добавить событие';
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
      title: Text(tasks ? 'Задачи' : 'Календарь'),
      subtitle: Text(
        rows.isEmpty ? 'Пока пусто' : rows.first['title'],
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
                    tooltip: 'Изменить',
                    onPressed: () => open(row),
                    icon: const Icon(Icons.edit_outlined),
                  )
                : null,
          ),
        if (document['conflict'] == true)
          const Text(
            'Два устройства изменили одну версию. Здесь сохранён ваш вариант. Сверьте его с владельцем.',
          )
        else if (waiting)
          TextButton.icon(
            onPressed: () => send({'retry': true}),
            icon: const Icon(Icons.refresh),
            label: const Text('Нет подтверждения · Повторить'),
          )
        else if (edit)
          TextButton.icon(
            onPressed: () => open(),
            icon: const Icon(Icons.add),
            label: Text(add),
          )
        else
          const Text('Только просмотр'),
      ],
    );
  }
}

class _Editor extends StatefulWidget {
  final DocumentDialogs dialogs;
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
        () => error =
            'Данные изменились или доступ закрыт. Откройте список заново.',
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
      setState(() => error = 'Укажите название и проверьте длину полей.');
      return;
    }
    if (!task && end < start!) {
      setState(() => error = 'Окончание раньше начала.');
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
          ? 'Удалить запись?'
          : task
          ? 'Задача'
          : 'Событие',
    ),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!removing) ...[
          TextFormField(
            initialValue: title,
            decoration: const InputDecoration(labelText: 'Название'),
            onChanged: (v) => title = v,
          ),
          if (!task) ...[
            TextFormField(
              initialValue: location,
              decoration: const InputDecoration(labelText: 'Место'),
              onChanged: (v) => location = v,
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Весь день'),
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
                      ? 'Добавить срок'
                      : '${task ? "Срок" : "Начало"} · ${_date(start!, allDay)}',
                ),
              ),
              if (task && start != null)
                IconButton(
                  onPressed: () => setState(() => start = null),
                  icon: const Icon(Icons.close),
                  tooltip: 'Убрать срок',
                ),
              if (!task)
                TextButton(
                  onPressed: () => pick(true),
                  child: Text('Конец · ${_date(end, allDay)}'),
                ),
            ],
          ),
          TextFormField(
            initialValue: notes,
            maxLines: 3,
            decoration: const InputDecoration(labelText: 'Описание'),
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
          tooltip: 'Удалить',
          onPressed: () => setState(() => removing = true),
          icon: const Icon(Icons.delete_outline),
        ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Отмена'),
      ),
      FilledButton(
        onPressed: save,
        child: Text(removing ? 'Удалить' : 'Сохранить'),
      ),
    ],
  );
}
