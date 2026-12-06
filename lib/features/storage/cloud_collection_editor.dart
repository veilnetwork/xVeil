import 'dart:async';

import 'package:flutter/material.dart';

import '../../domain/cloud_collection_crdt.dart';
import '../../domain/cloud_document.dart';
import '../../l10n/app_localizations.dart';
import '../../state/cloud_document_replication_service.dart';

enum _CollectionDraftResult { saved, retry, obsolete }

typedef _TaskDraft = ({String title, String notes, int? due});
typedef _EventDraft = ({
  String title,
  String notes,
  String location,
  int start,
  int end,
  bool allDay,
});

class CloudCollectionEditor extends StatefulWidget {
  const CloudCollectionEditor({
    super.key,
    required this.service,
    required this.documentId,
    this.onManage,
    this.onClose,
  });

  final CloudDocumentReplicationService service;
  final String documentId;
  final VoidCallback? onManage;
  final VoidCallback? onClose;

  @override
  State<CloudCollectionEditor> createState() => _CloudCollectionEditorState();
}

class _CloudCollectionEditorState extends State<CloudCollectionEditor> {
  StreamSubscription<void>? _subscription;
  CloudCollectionDocumentState? _state;
  bool _loading = true;
  bool _busy = false;
  bool _readFailed = false;
  bool _requiresRefresh = false;
  int _binding = 0;
  int _readTicket = 0;

  bool _stillOpen(int binding) => mounted && binding == _binding;
  bool get _canEdit => _state?.canEdit == true && !_busy && !_requiresRefresh;

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(covariant CloudCollectionEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service) ||
        oldWidget.documentId != widget.documentId) {
      _bind();
    }
  }

  void _bind() {
    final binding = ++_binding;
    _loading = true;
    _state = null;
    _busy = false;
    _readFailed = false;
    _requiresRefresh = false;
    unawaited(_subscription?.cancel());
    _subscription = widget.service.changes.listen((_) {
      if (_stillOpen(binding)) unawaited(_load());
    });
    unawaited(_load());
  }

  Future<void> _load() async {
    final binding = _binding;
    final ticket = ++_readTicket;
    CloudCollectionDocumentState? state;
    var failed = false;
    try {
      state = await widget.service.loadCollection(widget.documentId);
    } catch (_) {
      failed = true;
    }
    if (!_stillOpen(binding) || ticket != _readTicket) return;
    setState(() {
      _loading = false;
      _readFailed = failed || (state == null && _requiresRefresh);
      if (!_readFailed) {
        _state = state;
        _requiresRefresh = false;
      }
    });
  }

  void _notice(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<bool> _mutate(
    Future<CloudDocumentMutationResult?> Function() mutation, {
    bool showFailure = true,
  }) async {
    if (!_canEdit) return false;
    final binding = _binding;
    setState(() => _busy = true);
    CloudDocumentMutationResult? result;
    try {
      result = await mutation();
    } catch (_) {
      result = null;
    }
    if (!_stillOpen(binding)) return false;
    if (result != null) {
      _requiresRefresh = true;
      await _load();
    }
    if (!mounted || !_stillOpen(binding)) return false;
    final l = AppL10n.of(context);
    if (result != null || showFailure) {
      _notice(
        result == null
            ? l.cloudCollectionFailed
            : result.fullyQueued
            ? l.cloudCollectionSaved
            : l.cloudSharedPartial,
      );
    }
    setState(() => _busy = false);
    return result != null;
  }

  Future<void> _toggleTask(CloudTask task, bool completed) async {
    final state = _state;
    if (state == null || !_canEdit) return;
    await _mutate(
      () => widget.service.appendCollectionEdits(widget.documentId, [
        CloudCollectionEdit.patch(task.id, {'completed': completed}),
      ], parentOperationIds: state.snapshot.headOperationIds),
    );
  }

  Future<_CollectionDraftResult> _saveDraft(
    int binding,
    CloudCollectionDocumentState base,
    CloudCollectionEdit edit,
  ) async {
    if (!_stillOpen(binding)) return _CollectionDraftResult.obsolete;
    if (!_canEdit) return _CollectionDraftResult.retry;
    if (edit.kind == CloudCollectionEditKind.patch && edit.fields.isEmpty) {
      return _CollectionDraftResult.saved;
    }
    final saved = await _mutate(
      () => widget.service.appendCollectionEdits(widget.documentId, [
        edit,
      ], parentOperationIds: base.snapshot.headOperationIds),
      showFailure: false,
    );
    if (!_stillOpen(binding)) return _CollectionDraftResult.obsolete;
    return saved ? _CollectionDraftResult.saved : _CollectionDraftResult.retry;
  }

  Future<void> _editTask([CloudTask? task]) async {
    final state = _state;
    if (state == null || !_canEdit) return;
    final binding = _binding;
    final l = AppL10n.of(context);
    // A retry of a new row keeps its initial local entity id, rather than
    // constructing another task after an ambiguous storage response.
    final id = task?.id ?? widget.service.newCollectionEntityId();
    await showDialog<void>(
      context: context,
      builder: (context) => _TaskDialog(
        l: l,
        task: task,
        save: (submitted) => _saveDraft(
          binding,
          state,
          task == null
              ? CloudCollectionEdit.create(
                  id,
                  CloudTask(
                    id: id,
                    title: submitted.title,
                    notes: submitted.notes,
                    completed: false,
                    dueAtMs: submitted.due,
                    position: state.tasks.length,
                  ).toFields(),
                )
              : CloudCollectionEdit.patch(id, {
                  if (submitted.title != task.title) 'title': submitted.title,
                  if (submitted.notes != task.notes) 'notes': submitted.notes,
                  if (submitted.due != task.dueAtMs) 'due': submitted.due,
                }),
        ),
      ),
    );
  }

  Future<void> _editEvent([CloudCalendarEvent? event]) async {
    final state = _state;
    if (state == null || !_canEdit) return;
    final binding = _binding;
    final l = AppL10n.of(context);
    final id = event?.id ?? widget.service.newCollectionEntityId();
    await showDialog<void>(
      context: context,
      builder: (context) => _EventDialog(
        l: l,
        event: event,
        save: (submitted) => _saveDraft(
          binding,
          state,
          event == null
              ? CloudCollectionEdit.create(
                  id,
                  CloudCalendarEvent(
                    id: id,
                    title: submitted.title,
                    notes: submitted.notes,
                    startAtMs: submitted.start,
                    endAtMs: submitted.end,
                    allDay: submitted.allDay,
                    location: submitted.location,
                  ).toFields(),
                )
              : CloudCollectionEdit.patch(id, {
                  if (submitted.title != event.title) 'title': submitted.title,
                  if (submitted.notes != event.notes) 'notes': submitted.notes,
                  if (submitted.start != event.startAtMs)
                    'start': submitted.start,
                  if (submitted.end != event.endAtMs) 'end': submitted.end,
                  if (submitted.allDay != event.allDay)
                    'allDay': submitted.allDay,
                  if (submitted.location != event.location)
                    'location': submitted.location,
                }),
        ),
      ),
    );
  }

  Future<void> _delete(String id, String title) async {
    final state = _state;
    if (state == null || !_canEdit) return;
    final binding = _binding;
    final l = AppL10n.of(context);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l.cloudCollectionDeleteTitle(title)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(l.actionCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(l.cloudCollectionDelete),
          ),
        ],
      ),
    );
    if (confirmed != true || !_stillOpen(binding) || !_canEdit) return;
    await _mutate(
      () => widget.service.appendCollectionEdits(widget.documentId, [
        CloudCollectionEdit.delete(id),
      ], parentOperationIds: state.snapshot.headOperationIds),
    );
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  Widget _retryButton(AppL10n l) =>
      TextButton(onPressed: _busy ? null : _load, child: Text(l.startupRetry));

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final state = _state;
    if (_loading) {
      return const SafeArea(child: Center(child: CircularProgressIndicator()));
    }
    if (state == null) {
      return SafeArea(
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [Text(l.cloudCollectionFailed), _retryButton(l)],
          ),
        ),
      );
    }
    final tasks = [...state.tasks]
      ..sort((a, b) {
        final byDone = a.completed == b.completed ? 0 : (a.completed ? 1 : -1);
        return byDone != 0 ? byDone : a.position.compareTo(b.position);
      });
    final events = [...state.events]
      ..sort((a, b) => a.startAtMs.compareTo(b.startAtMs));
    final isTasks = state.kind == CloudDocumentKind.taskList;
    return SafeArea(
      child: Column(
        children: [
          ListTile(
            leading: widget.onClose == null
                ? Icon(isTasks ? Icons.task_alt : Icons.calendar_month)
                : IconButton(
                    key: const ValueKey('cloud-collection-close'),
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).backButtonTooltip,
                    onPressed: _busy ? null : widget.onClose,
                    icon: const Icon(Icons.arrow_back),
                  ),
            title: Text(isTasks ? l.cloudTasksTitle : l.cloudCalendarTitle),
            subtitle: Text(
              state.canEdit
                  ? l.cloudCollectionCollaborative
                  : l.cloudRichReadOnly,
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_busy)
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: SizedBox.square(
                      dimension: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ),
                if (widget.onManage != null)
                  IconButton(
                    tooltip: l.cloudRichManage,
                    onPressed: _busy ? null : widget.onManage,
                    icon: const Icon(Icons.group_outlined),
                  ),
              ],
            ),
          ),
          if (_readFailed)
            MaterialBanner(
              content: Text(l.cloudCollectionFailed),
              leading: const Icon(Icons.sync_problem_outlined),
              actions: [_retryButton(l)],
            ),
          if (state.recovered)
            MaterialBanner(
              content: Text(l.cloudSharedRecoveredSnapshot),
              leading: const Icon(Icons.history_outlined),
              actions: [_retryButton(l)],
            ),
          if (state.snapshot.invalidOperationIds.isNotEmpty)
            MaterialBanner(
              content: Text(l.cloudCollectionInvalid),
              leading: const Icon(Icons.gpp_bad_outlined),
              actions: [
                TextButton(
                  onPressed: ScaffoldMessenger.of(
                    context,
                  ).hideCurrentMaterialBanner,
                  child: Text(
                    MaterialLocalizations.of(context).closeButtonLabel,
                  ),
                ),
              ],
            ),
          const Divider(height: 1),
          Expanded(
            child: isTasks
                ? _TaskList(
                    tasks: tasks,
                    editable: _canEdit,
                    onToggle: _toggleTask,
                    onEdit: _editTask,
                    onDelete: (task) => _delete(task.id, task.title),
                  )
                : _EventList(
                    events: events,
                    editable: _canEdit,
                    onEdit: _editEvent,
                    onDelete: (event) => _delete(event.id, event.title),
                  ),
          ),
          if (state.canEdit)
            Padding(
              padding: const EdgeInsets.all(16),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: ValueKey(isTasks ? 'cloud-task-add' : 'cloud-event-add'),
                  onPressed: !_canEdit
                      ? null
                      : isTasks
                      ? _editTask
                      : _editEvent,
                  icon: const Icon(Icons.add),
                  label: Text(isTasks ? l.cloudTaskAdd : l.cloudEventAdd),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _TaskList extends StatelessWidget {
  const _TaskList({
    required this.tasks,
    required this.editable,
    required this.onToggle,
    required this.onEdit,
    required this.onDelete,
  });

  final List<CloudTask> tasks;
  final bool editable;
  final Future<void> Function(CloudTask task, bool completed) onToggle;
  final Future<void> Function(CloudTask task) onEdit;
  final Future<void> Function(CloudTask task) onDelete;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    if (tasks.isEmpty) return Center(child: Text(l.cloudCollectionEmptyTasks));
    return ListView.builder(
      itemCount: tasks.length,
      itemBuilder: (context, index) {
        final task = tasks[index];
        return ListTile(
          key: ValueKey('cloud-task-${task.id}'),
          leading: Checkbox(
            value: task.completed,
            onChanged: editable
                ? (value) => onToggle(task, value ?? false)
                : null,
          ),
          title: Text(
            task.title,
            style: task.completed
                ? const TextStyle(decoration: TextDecoration.lineThrough)
                : null,
          ),
          subtitle: Text(
            [
              if (task.dueAtMs != null)
                _formatDate(
                  context,
                  DateTime.fromMillisecondsSinceEpoch(task.dueAtMs!),
                ),
              if (task.notes.isNotEmpty) task.notes,
            ].join(' · '),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: editable
              ? PopupMenuButton<String>(
                  onSelected: (action) =>
                      action == 'edit' ? onEdit(task) : onDelete(task),
                  itemBuilder: (context) => [
                    PopupMenuItem(value: 'edit', child: Text(l.cloudTaskEdit)),
                    PopupMenuItem(
                      value: 'delete',
                      child: Text(l.cloudCollectionDelete),
                    ),
                  ],
                )
              : null,
          onTap: editable ? () => onEdit(task) : null,
        );
      },
    );
  }
}

class _EventList extends StatelessWidget {
  const _EventList({
    required this.events,
    required this.editable,
    required this.onEdit,
    required this.onDelete,
  });

  final List<CloudCalendarEvent> events;
  final bool editable;
  final Future<void> Function(CloudCalendarEvent event) onEdit;
  final Future<void> Function(CloudCalendarEvent event) onDelete;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    if (events.isEmpty) {
      return Center(child: Text(l.cloudCollectionEmptyEvents));
    }
    return ListView.builder(
      itemCount: events.length,
      itemBuilder: (context, index) {
        final event = events[index];
        final start = DateTime.fromMillisecondsSinceEpoch(event.startAtMs);
        final end = DateTime.fromMillisecondsSinceEpoch(event.endAtMs);
        return ListTile(
          key: ValueKey('cloud-event-${event.id}'),
          leading: const Icon(Icons.event_outlined),
          title: Text(event.title),
          subtitle: Text(
            [
              '${_formatDateTime(context, start, event.allDay)} – ${_formatDateTime(context, end, event.allDay)}',
              if (event.location.isNotEmpty) event.location,
              if (event.notes.isNotEmpty) event.notes,
            ].join('\n'),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: editable
              ? PopupMenuButton<String>(
                  onSelected: (action) =>
                      action == 'edit' ? onEdit(event) : onDelete(event),
                  itemBuilder: (context) => [
                    PopupMenuItem(value: 'edit', child: Text(l.cloudEventEdit)),
                    PopupMenuItem(
                      value: 'delete',
                      child: Text(l.cloudCollectionDelete),
                    ),
                  ],
                )
              : null,
          onTap: editable ? () => onEdit(event) : null,
        );
      },
    );
  }
}

/// Existing dates can predate the picker window (including the local date
/// corresponding to UTC epoch zero) or postdate it. Opening a picker must
/// not assert or alter that saved value; only a confirmed selection changes it.
Future<DateTime?> _pickCollectionDate(BuildContext context, DateTime initial) {
  final first = DateTime(1970);
  final last = DateTime(2200, 12, 31);
  final day = DateUtils.dateOnly(initial);
  return showDatePicker(
    context: context,
    initialDate: day.isBefore(first)
        ? first
        : day.isAfter(last)
        ? last
        : day,
    firstDate: first,
    lastDate: last,
  );
}

Future<DateTime?> _pickDateTime(
  BuildContext context,
  DateTime initial, {
  required bool allDay,
}) async {
  final date = await _pickCollectionDate(context, initial);
  if (date == null || !context.mounted) return null;
  if (allDay) return DateTime(date.year, date.month, date.day);
  final time = await showTimePicker(
    context: context,
    initialTime: TimeOfDay.fromDateTime(initial),
  );
  if (time == null) return null;
  return DateTime(date.year, date.month, date.day, time.hour, time.minute);
}

String _formatDate(BuildContext context, DateTime value) =>
    MaterialLocalizations.of(context).formatMediumDate(value);

String _formatDateTime(BuildContext context, DateTime value, bool allDay) {
  final localizations = MaterialLocalizations.of(context);
  final date = localizations.formatMediumDate(value);
  return allDay
      ? date
      : '$date ${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(value))}';
}

/// The draft belongs to the dialog until local persistence confirms it.
/// A refused mutation leaves the same controllers in place. The parent
/// supplies a binding-aware save callback, so an obsolete dialog just closes.
class _CollectionDraftDialog extends StatefulWidget {
  const _CollectionDraftDialog({
    required this.l,
    required this.title,
    required this.content,
    required this.submit,
    this.valid = true,
  });

  final AppL10n l;
  final String title;
  final Widget content;
  final Future<_CollectionDraftResult>? Function() submit;
  final bool valid;

  @override
  State<_CollectionDraftDialog> createState() => _CollectionDraftDialogState();
}

class _CollectionDraftDialogState extends State<_CollectionDraftDialog> {
  bool _saving = false;
  bool _failed = false;

  Future<void> _save() async {
    if (_saving || !widget.valid) return;
    final Future<_CollectionDraftResult>? operation;
    try {
      operation = widget.submit();
    } catch (_) {
      setState(() => _failed = true);
      return;
    }
    if (operation == null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _failed = false;
    });
    _CollectionDraftResult result;
    try {
      result = await operation;
    } catch (_) {
      result = _CollectionDraftResult.retry;
    }
    if (!mounted) return;
    if (result != _CollectionDraftResult.retry) {
      final route = ModalRoute.of(context);
      if (route?.isCurrent == true) {
        Navigator.pop(context);
      } else if (route != null && route.isActive) {
        Navigator.of(context).removeRoute(route);
      }
      return;
    }
    setState(() {
      _saving = false;
      _failed = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: AlertDialog(
        title: Text(widget.title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeFocus(
                excluding: _saving,
                child: IgnorePointer(ignoring: _saving, child: widget.content),
              ),
              if (_failed)
                Text(
                  widget.l.cloudCollectionFailed,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _saving ? null : () => Navigator.pop(context),
            child: Text(widget.l.actionCancel),
          ),
          FilledButton(
            onPressed: _saving || !widget.valid ? null : _save,
            child: _saving
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text(widget.l.actionSave),
          ),
        ],
      ),
    );
  }
}

/// A task, owning the three pieces of state its dialog edits.
///
/// This used to be a `StatefulBuilder` beside two controllers the caller
/// disposed after `await Future.delayed(250ms)` — with a comment saying why:
/// "the dialog future resolves on pop while the reverse route animation can
/// still build EditableText for one frame". That is the disposal race, seen
/// and papered over with a sleep rather than removed. A sleep is a bet on the
/// machine: a slower one, a longer transition, or a `MaterialApp` with a
/// different `pageTransitionsTheme` and the crash is back. A controller owned
/// by the widget that renders it needs no bet.
class _TaskDialog extends StatefulWidget {
  const _TaskDialog({required this.l, required this.save, this.task});

  final AppL10n l;
  final CloudTask? task;
  final Future<_CollectionDraftResult> Function(_TaskDraft) save;

  @override
  State<_TaskDialog> createState() => _TaskDialogState();
}

class _TaskDialogState extends State<_TaskDialog> {
  late final TextEditingController _title = TextEditingController(
    text: widget.task?.title,
  );
  late final TextEditingController _notes = TextEditingController(
    text: widget.task?.notes,
  );
  late DateTime? _due = widget.task?.dueAtMs == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(widget.task!.dueAtMs!);

  @override
  void dispose() {
    _title.dispose();
    _notes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.l;
    return _CollectionDraftDialog(
      l: l,
      title: widget.task == null ? l.cloudTaskAdd : l.cloudTaskEdit,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('cloud-task-title'),
            controller: _title,
            autofocus: true,
            maxLength: 256,
            decoration: InputDecoration(labelText: l.cloudTaskTitle),
          ),
          TextField(
            key: const ValueKey('cloud-task-notes'),
            controller: _notes,
            maxLines: 4,
            decoration: InputDecoration(labelText: l.cloudTaskNotes),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.event_outlined),
            title: Text(l.cloudTaskDue),
            subtitle: Text(
              _due == null ? l.cloudTaskNoDue : _formatDate(context, _due!),
            ),
            trailing: _due == null
                ? null
                : IconButton(
                    onPressed: () => setState(() => _due = null),
                    icon: const Icon(Icons.clear),
                  ),
            onTap: () async {
              final picked = await _pickCollectionDate(
                context,
                _due ?? DateTime.now(),
              );
              if (picked != null && mounted) {
                setState(() => _due = picked);
              }
            },
          ),
        ],
      ),
      submit: () {
        final value = _title.text.trim();
        if (value.isEmpty) return null;
        return widget.save((
          title: value,
          notes: _notes.text,
          due: _due?.millisecondsSinceEpoch,
        ));
      },
    );
  }
}

/// A calendar event, owning its three controllers and its date state.
///
/// Same history as [`_TaskDialog`]: three controllers and a 250 ms sleep.
class _EventDialog extends StatefulWidget {
  const _EventDialog({required this.l, required this.save, this.event});

  final AppL10n l;
  final CloudCalendarEvent? event;
  final Future<_CollectionDraftResult> Function(_EventDraft) save;

  @override
  State<_EventDialog> createState() => _EventDialogState();
}

class _EventDialogState extends State<_EventDialog> {
  late final TextEditingController _title = TextEditingController(
    text: widget.event?.title,
  );
  late final TextEditingController _notes = TextEditingController(
    text: widget.event?.notes,
  );
  late final TextEditingController _location = TextEditingController(
    text: widget.event?.location,
  );
  late DateTime _start;
  late DateTime _end;
  late bool _allDay = widget.event?.allDay ?? false;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _start = widget.event == null
        ? DateTime(now.year, now.month, now.day, now.hour + 1)
        : DateTime.fromMillisecondsSinceEpoch(widget.event!.startAtMs);
    _end = widget.event == null
        ? _start.add(const Duration(hours: 1))
        : DateTime.fromMillisecondsSinceEpoch(widget.event!.endAtMs);
  }

  @override
  void dispose() {
    _title.dispose();
    _notes.dispose();
    _location.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.l;
    final invalid = _end.isBefore(_start);
    return _CollectionDraftDialog(
      l: l,
      title: widget.event == null ? l.cloudEventAdd : l.cloudEventEdit,
      valid: !invalid,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('cloud-event-title'),
            controller: _title,
            autofocus: true,
            maxLength: 256,
            decoration: InputDecoration(labelText: l.cloudEventTitle),
          ),
          TextField(
            key: const ValueKey('cloud-event-notes'),
            controller: _notes,
            maxLines: 3,
            decoration: InputDecoration(labelText: l.cloudTaskNotes),
          ),
          TextField(
            key: const ValueKey('cloud-event-location'),
            controller: _location,
            decoration: InputDecoration(labelText: l.cloudEventLocation),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(l.cloudEventAllDay),
            value: _allDay,
            onChanged: (value) => setState(() => _allDay = value),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(l.cloudEventStart),
            subtitle: Text(_formatDateTime(context, _start, _allDay)),
            onTap: () async {
              final picked = await _pickDateTime(
                context,
                _start,
                allDay: _allDay,
              );
              if (picked != null && mounted) {
                setState(() => _start = picked);
              }
            },
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(l.cloudEventEnd),
            subtitle: Text(_formatDateTime(context, _end, _allDay)),
            onTap: () async {
              final picked = await _pickDateTime(
                context,
                _end,
                allDay: _allDay,
              );
              if (picked != null && mounted) {
                setState(() => _end = picked);
              }
            },
          ),
          if (invalid)
            Text(
              l.cloudCollectionInvalidRange,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
      submit: () {
        final value = _title.text.trim();
        if (value.isEmpty) return null;
        return widget.save((
          title: value,
          notes: _notes.text,
          location: _location.text,
          start: _start.millisecondsSinceEpoch,
          end: _end.millisecondsSinceEpoch,
          allDay: _allDay,
        ));
      },
    );
  }
}
