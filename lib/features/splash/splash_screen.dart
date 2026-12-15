import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key, this.stage = 1, this.title, this.body});

  final int stage;
  final String? title;
  final String? body;

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );
  bool _slow = false;
  late final Timer _delay;

  @override
  void initState() {
    super.initState();
    _delay = Timer(
      const Duration(seconds: 2),
      () => setState(() => _slow = true),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pulse.stop();
    } else if (!_pulse.isAnimating) {
      _pulse.repeat();
    }
  }

  @override
  void dispose() {
    _delay.cancel();
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: SizedBox(
            width: 336,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                RepaintBoundary(
                  child: CustomPaint(
                    foregroundPainter: _Tips(_pulse),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(22),
                      child: Image.asset(
                        'assets/icon/app_icon.png',
                        width: 108,
                        height: 108,
                        errorBuilder: (_, _, _) =>
                            const Icon(Icons.shield_moon_outlined, size: 108),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  widget.title ?? 'xVeil',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                if (widget.body case final body?) ...[
                  const SizedBox(height: 8),
                  Text(body, textAlign: TextAlign.center),
                ],
                const SizedBox(height: 24),
                LinearProgressIndicator(
                  value: widget.stage / 3,
                  borderRadius: BorderRadius.circular(4),
                ),
                const SizedBox(height: 8),
                Text(l.loginStage(widget.stage)),
                if (_slow)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(l.loginSlow, textAlign: TextAlign.center),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Tips extends CustomPainter {
  _Tips(this.phase) : super(repaint: phase);
  final Animation<double> phase;
  static const tips = [
    Offset(.50, .12),
    Offset(.815, .307),
    Offset(.815, .68),
    Offset(.50, .87),
    Offset(.183, .68),
    Offset(.183, .307),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint();
    for (final (index, tip) in tips.indexed) {
      final intensity = math
          .pow(
            (1 + math.cos(2 * math.pi * (phase.value - index / tips.length))) /
                2,
            6,
          )
          .toDouble();
      final center = tip.scale(size.width, size.height);
      canvas.drawCircle(
        center,
        9,
        paint..color = Colors.cyanAccent.withValues(alpha: .28 * intensity),
      );
      canvas.drawCircle(
        center,
        4,
        paint..color = Colors.white.withValues(alpha: intensity),
      );
    }
  }

  @override
  bool shouldRepaint(_Tips oldDelegate) => oldDelegate.phase != phase;
}
