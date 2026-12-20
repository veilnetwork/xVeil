import 'language.dart';
import 'package:flutter/material.dart';

typedef HistoryRow = Map<String, dynamic>;

class HistoryView extends StatefulWidget {
  const HistoryView({
    super.key,
    required this.rows,
    required this.remove,
    required this.download,
  });
  final List<HistoryRow> rows;
  final VoidCallback remove;
  final void Function(String name, String data) download;

  @override
  State<HistoryView> createState() => _HistoryViewState();
}

class _HistoryViewState extends State<HistoryView> {
  final files = <String, String>{};
  @override
  void initState() {
    super.initState();
    indexFiles();
  }

  void indexFiles() {
    files.clear();
    for (final row in widget.rows) {
      if (row['file'] case {'id': final String id, 'data': final String data}) {
        files[id] = data;
      }
    }
  }

  String query = '';
  late List<HistoryRow> matches = widget.rows;

  void filter(String input) {
    query = input.trim().toLowerCase();
    matches = query.isEmpty
        ? widget.rows
        : widget.rows
              .where(
                (row) =>
                    (row['b'] as String).toLowerCase().contains(query) ||
                    ((row['file']?['name'] as String?)?.toLowerCase().contains(
                          query,
                        ) ??
                        false),
              )
              .toList();
  }

  @override
  void didUpdateWidget(HistoryView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.rows != oldWidget.rows) {
      indexFiles();
      filter(query);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ExpansionTile(
      title: Text(
        ui(
          'Из архива · ${widget.rows.length}',
          'From archive · ${widget.rows.length}',
        ),
      ),
      children: [
        TextField(
          decoration: InputDecoration(
            labelText: ui('Поиск в архиве', 'Search archive'),
            prefixIcon: Icon(Icons.search),
          ),
          onChanged: (input) => setState(() => filter(input)),
        ),
        if (matches.isEmpty)
          Text(ui('Совпадений нет', 'No matches'))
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
                final name = row['file']?['name'] as String?;
                final data = files[row['file']?['id']];
                final sender = row['mine'] == true
                    ? ui('Вы', 'You')
                    : ui('Собеседник', 'Contact');
                final body = row['b'] as String;
                return ListTile(
                  title: SelectableText(
                    name == null
                        ? body
                        : body.isEmpty || body == name
                        ? name
                        : '$name\n$body',
                  ),
                  subtitle: Text(
                    name != null && data == null
                        ? ui(
                            '$sender · Файла нет в архиве',
                            '$sender · File missing from archive',
                          )
                        : sender,
                  ),
                  trailing: name != null && data != null
                      ? IconButton(
                          tooltip: ui(
                            'Скачать вложение',
                            'Download attachment',
                          ),
                          onPressed: () => widget.download(name, data),
                          icon: const Icon(Icons.download),
                        )
                      : null,
                );
              },
            ),
          ),
        TextButton(
          onPressed: widget.remove,
          child: Text(
            ui(
              'Убрать архивную копию из чата',
              'Remove archived copy from chat',
            ),
          ),
        ),
      ],
    );
  }
}
