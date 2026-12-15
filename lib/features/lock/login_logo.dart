import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Transparent vector mark. Only the foreground glint repaints during a pulse.
class LoginLogo extends StatefulWidget {
  const LoginLogo({super.key, required this.size});
  final double size;

  @override
  State<LoginLogo> createState() => _LoginLogoState();
}

class _LoginLogoState extends State<LoginLogo>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1250),
  )..addStatusListener(_advance);
  Timer? _pause;
  int _node = 0;

  void _advance(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    _pause = Timer(const Duration(milliseconds: 350), () {
      _pause = null;
      _node = (_node + 1) % _Mark.nodes.length;
      _pulse.forward(from: 0);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      _pause?.cancel();
      _pause = null;
      _pulse.reset();
    } else if (_pause == null && !_pulse.isAnimating) {
      _pulse.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _pause?.cancel();
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: widget.size,
    child: Stack(
      fit: StackFit.expand,
      children: [
        const RepaintBoundary(child: CustomPaint(painter: _Mark())),
        RepaintBoundary(
          child: CustomPaint(painter: _Glint(_pulse, () => _node)),
        ),
      ],
    ),
  );
}

class _Mark extends CustomPainter {
  const _Mark();
  static const nodes = [
    Offset(39, 5),
    Offset(69, 22),
    Offset(69, 56),
    Offset(39, 73),
    Offset(9, 56),
    Offset(9, 22),
  ];
  static const cyan = Color(0xff04c5e0);
  static const violet = Color(0xff7150ff);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 78);
    final ink = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.bottomLeft,
        end: Alignment.topRight,
        colors: [Color(0xff9638ff), Color(0xff465dfc), Color(0xff00d9ee)],
        stops: [0, .45, 1],
      ).createShader(const Rect.fromLTRB(9, 5, 69, 73))
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.8;
    canvas.drawPath(Path()..addPolygon(nodes, true), ink);
    ink.strokeWidth = 1.5;
    for (var i = 0; i < 3; i++) {
      final a = nodes[i], b = nodes[i + 3];
      for (var j = 0; j < 22; j += 2) {
        canvas.drawLine(
          Offset.lerp(a, b, j / 22)!,
          Offset.lerp(a, b, (j + 1) / 22)!,
          ink,
        );
      }
    }
    canvas.drawPath(
      Path()
        ..moveTo(9, 22)
        ..quadraticBezierTo(38, 65, 69, 22)
        ..quadraticBezierTo(57, 41, 69, 56)
        ..quadraticBezierTo(39, 35, 9, 56)
        ..quadraticBezierTo(21, 40, 9, 22),
      ink..style = PaintingStyle.fill,
    );
    canvas.drawPath(
      Path()
        ..moveTo(10, 25)
        ..quadraticBezierTo(39, 68, 68, 25),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0xa6ffffff),
    );
    for (final (i, point) in nodes.indexed) {
      canvas.drawCircle(point, 4.5, Paint()..color = i < 3 ? cyan : violet);
    }
  }

  @override
  bool shouldRepaint(_Mark oldDelegate) => false;
}

class _Glint extends CustomPainter {
  _Glint(this.pulse, this.node) : super(repaint: pulse);
  final Animation<double> pulse;
  final int Function() node;

  @override
  void paint(Canvas canvas, Size size) {
    if (pulse.value == 0 || pulse.value == 1) return;
    final strength = math.pow(math.sin(math.pi * pulse.value), 2).toDouble();
    final index = node();
    final center = _Mark.nodes[index] * (size.width / 78);
    final radius = size.width * .15;
    final color = index < 3 ? _Mark.cyan : _Mark.violet;
    canvas.drawCircle(
      center,
      radius,
      Paint()
        ..shader = RadialGradient(
          colors: [
            color.withValues(alpha: .85 * strength),
            color.withValues(alpha: 0),
          ],
        ).createShader(Rect.fromCircle(center: center, radius: radius)),
    );
    canvas.drawCircle(
      center,
      size.width * .046,
      Paint()..color = Colors.white.withValues(alpha: .86 * strength),
    );
  }

  @override
  bool shouldRepaint(_Glint oldDelegate) => oldDelegate.pulse != pulse;
}
