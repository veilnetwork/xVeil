import 'package:flutter/material.dart';

import '../../domain/media_playback_queue.dart';
import '../../l10n/app_localizations.dart';

class MediaLibraryOptionsFields extends StatelessWidget {
  const MediaLibraryOptionsFields({
    super.key,
    required this.options,
    required this.onChanged,
    this.includeSort = true,
    this.includeBackgroundMusic = false,
  });
  final LibraryPlaybackOptions options;
  final ValueChanged<LibraryPlaybackOptions> onChanged;
  final bool includeSort, includeBackgroundMusic;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l.mediaShuffle),
          subtitle: Text(l.mediaShuffleBody),
          value: options.shuffle,
          onChanged: (value) => onChanged(options.copyWith(shuffle: value)),
        ),
        Text(l.mediaRepeat),
        DropdownButton<LibraryRepeat>(
          isExpanded: true,
          value: options.repeat,
          items: [
            DropdownMenuItem(
              value: LibraryRepeat.off,
              child: Text(l.mediaRepeatOff),
            ),
            DropdownMenuItem(
              value: LibraryRepeat.all,
              child: Text(l.mediaRepeatAll),
            ),
            DropdownMenuItem(
              value: LibraryRepeat.one,
              child: Text(l.mediaRepeatOne),
            ),
          ],
          onChanged: (value) {
            if (value != null) onChanged(options.copyWith(repeat: value));
          },
        ),
        if (includeBackgroundMusic)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(l.mediaBackgroundMusic),
            subtitle: Text(l.mediaBackgroundMusicBody),
            value: options.backgroundMusic,
            onChanged: (value) =>
                onChanged(options.copyWith(backgroundMusic: value)),
          ),
        if (includeSort) ...[
          Text(l.mediaSort),
          DropdownButton<LibrarySort>(
            isExpanded: true,
            value: options.sort,
            items: [
              DropdownMenuItem(
                value: LibrarySort.recent,
                child: Text(l.mediaSortRecent),
              ),
              DropdownMenuItem(
                value: LibrarySort.title,
                child: Text(l.mediaSortTitle),
              ),
              DropdownMenuItem(
                value: LibrarySort.size,
                child: Text(l.mediaSortSize),
              ),
            ],
            onChanged: (value) {
              if (value != null) onChanged(options.copyWith(sort: value));
            },
          ),
        ],
      ],
    );
  }
}

class MediaLibraryOptionsDialog extends StatefulWidget {
  const MediaLibraryOptionsDialog({
    super.key,
    required this.initial,
    this.includeBackgroundMusic = false,
  });
  final LibraryPlaybackOptions initial;
  final bool includeBackgroundMusic;
  @override
  State<MediaLibraryOptionsDialog> createState() =>
      _MediaLibraryOptionsDialogState();
}

class _MediaLibraryOptionsDialogState extends State<MediaLibraryOptionsDialog> {
  late LibraryPlaybackOptions _options = widget.initial;
  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return AlertDialog(
      title: Text(l.mediaLibrarySettings),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: MediaLibraryOptionsFields(
            options: _options,
            includeBackgroundMusic: widget.includeBackgroundMusic,
            onChanged: (options) => setState(() => _options = options),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _options),
          child: Text(l.actionSave),
        ),
      ],
    );
  }
}

/// The queue is edited as a draft. Cancelling the dialog cannot affect the
/// running playback; the active entry is never removed by a list edit.
class MediaQueueDialog extends StatefulWidget {
  const MediaQueueDialog({
    super.key,
    required this.queue,
    required this.labels,
    this.active = true,
  });
  final LibraryPlaybackQueue queue;
  final Map<String, String> labels;
  final bool active;
  @override
  State<MediaQueueDialog> createState() => _MediaQueueDialogState();
}

class _MediaQueueDialogState extends State<MediaQueueDialog> {
  late final List<String> _order = [
    for (final entry in widget.queue.entries) entry.key,
  ];
  late final String _current = widget.queue.current.key;
  late LibraryPlaybackOptions _options = widget.queue.options;

  LibraryQueueEdit _edit({String? playKey}) =>
      LibraryQueueEdit(order: _order, options: _options, playKey: playKey);

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    // A separate scrollable list stays usable on a phone even with large text.
    return AlertDialog(
      title: Text(l.mediaQueue),
      content: SizedBox(
        width: 460,
        height: MediaQuery.sizeOf(context).height * .6,
        child: Column(
          children: [
            Flexible(
              flex: 2,
              child: SingleChildScrollView(
                child: MediaLibraryOptionsFields(
                  options: _options,
                  includeSort: false,
                  onChanged: (options) => setState(() => _options = options),
                ),
              ),
            ),
            const Divider(),
            Expanded(
              flex: 3,
              child: ReorderableListView.builder(
                buildDefaultDragHandles: false,
                itemCount: _order.length,
                onReorderItem: (from, to) =>
                    setState(() => _order.insert(to, _order.removeAt(from))),
                itemBuilder: (_, index) {
                  final key = _order[index];
                  final playing = key == _current;
                  return ListTile(
                    key: ValueKey(key),
                    contentPadding: EdgeInsets.zero,
                    leading: ReorderableDragStartListener(
                      index: index,
                      child: const Icon(Icons.drag_handle),
                    ),
                    title: Text(
                      widget.labels[key] ?? l.mediaUnavailable,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: playing
                        ? Text(
                            widget.active
                                ? l.mediaNowPlaying
                                : l.mediaQueueSelected,
                          )
                        : null,
                    selected: playing,
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: l.mediaPlayNow,
                          icon: const Icon(Icons.play_arrow),
                          onPressed:
                              (playing && widget.active) ||
                                  !widget.labels.containsKey(key)
                              ? null
                              : () =>
                                    Navigator.pop(context, _edit(playKey: key)),
                        ),
                        IconButton(
                          tooltip: l.actionRemove,
                          icon: const Icon(Icons.close),
                          onPressed: playing
                              ? null
                              : () => setState(() => _order.removeAt(index)),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l.actionCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _edit()),
          child: Text(l.actionSave),
        ),
      ],
    );
  }
}
