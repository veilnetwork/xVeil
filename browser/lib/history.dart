import 'dart:convert';
import 'package:flutter/material.dart';

typedef HistoryRow = Map<String, dynamic>;

// Only the bounded suffix belongs in the encrypted live chat checkpoint.
// Count the JSON brackets and separators as well as the UTF-8 text.
List<HistoryRow> recentHistory(List<HistoryRow> rows) {
  var remaining = 60000 - 2;
  var count = 0;
  for (final row in rows.reversed.take(100)) {
    remaining -= utf8.encode(jsonEncode(row)).length + (count == 0 ? 0 : 1);
    if (remaining < 0) break;
    count++;
  }
  return rows.sublist(rows.length - count);
}

class HistoryView extends StatefulWidget {
  const HistoryView({
    super.key,
    required this.rows,
    required this.remove,
    this.temporary = false,
  });
  final List<HistoryRow> rows;
  final VoidCallback remove;
  final bool temporary;

  @override
  State<HistoryView> createState() => _HistoryViewState();
}

class _HistoryViewState extends State<HistoryView> {
  String query = '';
  late List<HistoryRow> matches = widget.rows;

  void filter(String input) {
    query = input.trim().toLowerCase();
    matches = query.isEmpty
        ? widget.rows
        : widget.rows
              .where(
                (row) => (row['b'] as String).toLowerCase().contains(query),
              )
              .toList();
  }

  @override
  void didUpdateWidget(HistoryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.rows != oldWidget.rows) filter(query);
  }

  @override
  Widget build(BuildContext context) {
    return ExpansionTile(
      title: Text('Из архива · ${widget.rows.length}'),
      initiallyExpanded: widget.temporary,
      children: [
        if (widget.temporary)
          const Text(
            'Вся история доступна до смены чата или выхода. В браузере сохраняются только последние сообщения в пределах 100 записей и 60 КБ.',
          ),
        TextField(
          decoration: const InputDecoration(
            labelText: 'Поиск в архиве',
            prefixIcon: Icon(Icons.search),
          ),
          onChanged: (input) => setState(() => filter(input)),
        ),
        if (matches.isEmpty)
          const Text('Совпадений нет')
        else
          SizedBox(
            height: 320,
            child: ListView.builder(
              key: ValueKey(query),
              primary: false,
              reverse: true,
              itemCount: matches.length,
              itemBuilder: (context, index) {
                final row = matches[matches.length - 1 - index];
                return ListTile(
                  title: SelectableText(row['b'] as String),
                  subtitle: Text(row['mine'] == true ? 'Вы' : 'Собеседник'),
                );
              },
            ),
          ),
        TextButton(
          onPressed: widget.remove,
          child: const Text('Убрать архивную копию из чата'),
        ),
      ],
    );
  }
}
