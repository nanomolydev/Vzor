import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'widgets.dart';

/// The opening animation over the app at launch: the Vzor mark draws its outline, fills with its
/// orange, catches a glint of light, and then the view flies through it into the app (which is
/// already loading underneath). Plays once per launch, ~1.7 s; shorter with reduced motion.
class Splash extends StatefulWidget {
  const Splash({super.key});

  @override
  State<Splash> createState() => _SplashState();
}

class _SplashState extends State<Splash> with SingleTickerProviderStateMixin {
  static bool _played = false;
  late final AnimationController _c;
  bool _done = _played;

  @override
  void initState() {
    super.initState();
    _played = true;
    _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1700));
    if (!_done) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (MediaQuery.of(context).disableAnimations) _c.value = 0.72;
        _c.forward().whenComplete(() {
          if (mounted) setState(() => _done = true);
        });
      });
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  static double _in(double t, double a, double b, [Curve c = Curves.linear]) =>
      c.transform(((t - a) / (b - a)).clamp(0.0, 1.0));

  @override
  Widget build(BuildContext context) {
    if (_done) return const SizedBox.shrink();
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          final t = _c.value;
          final exit = _in(t, 0.72, 1.0, Curves.easeInCubic);
          final pop = _in(t, 0.22, 0.55, Curves.easeOutBack);
          final scale = (0.88 + 0.12 * pop) * (1 + 9 * exit);
          final word = _in(t, 0.4, 0.62, Curves.easeOutCubic) * (1 - _in(t, 0.72, 0.84));
          final size = min(MediaQuery.sizeOf(context).shortestSide * 0.3, 150.0);
          return Container(
            color: AppColors.bg.withValues(alpha: 1 - _in(t, 0.76, 1.0, Curves.easeOut)),
            alignment: Alignment.center,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Opacity(
                  opacity: 1 - _in(t, 0.82, 1.0),
                  child: Transform.scale(
                    scale: scale,
                    child: CustomPaint(
                      size: Size(size, size * 676 / 612),
                      painter: _MarkPainter(
                        trace: _in(t, 0.0, 0.38, Curves.easeInOutCubic),
                        fill: _in(t, 0.26, 0.46, Curves.easeOut),
                        glow: _in(t, 0.32, 0.5) - 0.6 * _in(t, 0.5, 0.72),
                        sheen: t < 0.42 || t > 0.76 ? null : _in(t, 0.42, 0.76, Curves.easeInOut),
                      ),
                    ),
                  ),
                ),
                SizedBox(height: size * 0.22),
                Opacity(
                  opacity: word,
                  child: Transform.translate(
                    offset: Offset(0, 12 * (1 - word)),
                    child: const Text(
                      'Vzor',
                      textDirection: TextDirection.ltr,
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 30,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 6,
                        decoration: TextDecoration.none,
                      ),
                    ),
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

/// The mark of brand/vzor-mark.svg: one rounded outline (viewBox 272 174 612 676).
class _MarkPainter extends CustomPainter {
  _MarkPainter({required this.trace, required this.fill, required this.glow, required this.sheen});
  final double trace, fill, glow;
  final double? sheen;

  static const _from = Color(0xFFFF9A3D), _to = Color(0xFFFF4A1C);
  static final _path = Path()
    ..moveTo(328, 230)
    ..lineTo(449, 298)
    ..lineTo(449, 602)
    ..lineTo(718, 450)
    ..lineTo(828, 512)
    ..lineTo(328, 794)
    ..close();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 612);
    canvas.translate(-272, -174);
    const box = Rect.fromLTWH(272, 174, 612, 676);
    final shader = ui.Gradient.linear(box.topLeft, box.bottomRight, const [_from, _to]);

    if (glow > 0) {
      canvas.drawPath(
        _path,
        Paint()
          ..color = _to.withValues(alpha: 0.55 * glow)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 90
          ..strokeJoin = StrokeJoin.round
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 70),
      );
    }

    canvas.saveLayer(box.inflate(60), Paint());
    final stroke = Paint()
      ..shader = shader
      ..style = PaintingStyle.stroke
      ..strokeWidth = 30
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    if (fill > 0) {
      final a = (255 * fill).round();
      canvas.drawPath(_path, Paint()..shader = shader..color = Color.fromARGB(a, 255, 255, 255));
      canvas.drawPath(_path, Paint()
        ..shader = shader
        ..color = Color.fromARGB(a, 255, 255, 255)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 56
        ..strokeJoin = StrokeJoin.round);
    }
    if (trace < 1) {
      // The outline being drawn, from the top corner round the whole shape.
      final m = _path.computeMetrics().first;
      canvas.drawPath(m.extractPath(0, m.length * trace), stroke);
    } else if (fill < 1) {
      canvas.drawPath(_path, stroke);
    }
    final s = sheen;
    if (s != null) {
      // A band of light sweeping across, kept to the mark's own pixels.
      final x = box.left - 300 + (box.width + 600) * s;
      canvas.drawRect(
        box.inflate(60),
        Paint()
          ..blendMode = BlendMode.srcATop
          ..shader = ui.Gradient.linear(
            Offset(x - 140, box.center.dy - 140),
            Offset(x + 140, box.center.dy + 140),
            [Colors.white.withValues(alpha: 0), Colors.white.withValues(alpha: 0.55), Colors.white.withValues(alpha: 0)],
            const [0, 0.5, 1],
          ),
      );
    }
    canvas.restore();
    canvas.restore();
  }

  @override
  bool shouldRepaint(_MarkPainter o) => o.trace != trace || o.fill != fill || o.glow != glow || o.sheen != sheen;
}
