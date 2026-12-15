import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show DragStartBehavior;

import '../../l10n/app_localizations.dart';

/// The grid is chosen by the person unlocking, so the prompt never displays
/// the grid size saved for a particular identity.
class UnlockPattern extends StatefulWidget {
  const UnlockPattern({
    super.key,
    required this.enabled,
    required this.submit,
    this.onOpened,
  });

  final bool enabled;
  final void Function(int grid, List<int> nodes) submit;
  final VoidCallback? onOpened;

  @override
  State<UnlockPattern> createState() => _UnlockPatternState();
}

class _UnlockPatternState extends State<UnlockPattern> {
  int _grid = 3;
  int _attempt = 0;
  List<int> _nodes = const [];

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return ExpansionTile(
      title: Text(l.quickUnlockPattern),
      onExpansionChanged: (expanded) {
        if (expanded) {
          widget.onOpened?.call();
        } else {
          setState(() {
            _nodes = const [];
            _attempt++;
          });
        }
      },
      children: [
        SegmentedButton<int>(
          segments: [
            for (final grid in [3, 4, 5])
              ButtonSegment(value: grid, label: Text('$grid × $grid')),
          ],
          selected: {_grid},
          onSelectionChanged: widget.enabled
              ? (selection) => setState(() {
                  _grid = selection.single;
                  _nodes = const [];
                  _attempt++;
                })
              : null,
        ),
        Center(
          child: PatternPad(
            key: ValueKey(_attempt),
            grid: _grid,
            onChanged: (nodes) => _nodes = nodes,
          ),
        ),
        TextButton(
          onPressed: widget.enabled
              ? () {
                  final nodes = _nodes;
                  setState(() {
                    _nodes = const [];
                    _attempt++;
                  });
                  widget.submit(_grid, nodes);
                }
              : null,
          child: Text(l.quickUnlockWithPattern),
        ),
      ],
    );
  }
}

/// Exact, non-repeating sequence. Dragging and tapping select the same nodes;
/// keyboard and accessibility users can activate each numbered dot as a button.
class PatternPad extends StatefulWidget {
  const PatternPad({super.key, required this.grid, required this.onChanged});
  final int grid;
  final ValueChanged<List<int>> onChanged;

  @override
  State<PatternPad> createState() => _PatternPadState();
}

class _PatternPadState extends State<PatternPad> {
  final _nodes = <int>[];
  Offset? _previous;

  @override
  void didUpdateWidget(PatternPad oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.grid != widget.grid) _nodes.clear();
  }

  void _add(int node) {
    if (_nodes.contains(node)) return;
    setState(() => _nodes.add(node));
    widget.onChanged(List.unmodifiable(_nodes));
  }

  void _point(Offset position, double size) {
    final cell = size / widget.grid;
    final previous = _previous ?? position;
    final delta = position - previous;
    final hits = <(double, int)>[];
    for (var n = 0; n < widget.grid * widget.grid; n++) {
      final centre = Offset(
        (n % widget.grid + .5) * cell,
        (n ~/ widget.grid + .5) * cell,
      );
      final t = delta.distanceSquared == 0
          ? 0.0
          : ((centre - previous).dx * delta.dx +
                    (centre - previous).dy * delta.dy) /
                delta.distanceSquared;
      final progress = t.clamp(0.0, 1.0);
      if ((centre - (previous + delta * progress)).distance <= cell * .30) {
        hits.add((progress, n));
      }
    }
    hits.sort((a, b) => a.$1.compareTo(b.$1));
    for (final hit in hits) {
      _add(hit.$2);
    }
    _previous = position;
  }

  @override
  Widget build(BuildContext context) {
    assert(widget.grid >= 3 && widget.grid <= 5);
    final scheme = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: 280,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.maxWidth;
          // Size the visible marks for the densest grid while retaining the
          // complete cell as a touch target, including on sparse grids.
          final diameter = (size / 5 - 6).clamp(0.0, 40.0);
          return GestureDetector(
            dragStartBehavior: DragStartBehavior.down,
            behavior: HitTestBehavior.opaque,
            onPanStart: (d) {
              _previous = null;
              _point(d.localPosition, size);
            },
            onPanUpdate: (d) => _point(d.localPosition, size),
            onPanEnd: (_) => _previous = null,
            onPanCancel: () => _previous = null,
            child: GridView.count(
              crossAxisCount: widget.grid,
              padding: EdgeInsets.zero,
              physics: const NeverScrollableScrollPhysics(),
              children: [
                for (var n = 0; n < widget.grid * widget.grid; n++)
                  TextButton(
                    key: ValueKey('pattern-node-$n'),
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      shape: const CircleBorder(),
                    ),
                    onPressed: () => _add(n),
                    child: Container(
                      key: ValueKey('pattern-mark-$n'),
                      width: diameter,
                      height: diameter,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: _nodes.contains(n)
                            ? scheme.primaryContainer
                            : null,
                        border: Border.all(
                          color: _nodes.contains(n)
                              ? scheme.primary
                              : scheme.outline,
                        ),
                      ),
                      child: FittedBox(child: Text('${n + 1}')),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
