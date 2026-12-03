import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'widgets.dart';

/// The opening animation over the app at launch: a whole "play" triangle pops up and is pressed
/// like a button, and the press itself knocks out the small triangle cut out of the Vzor mark,
/// which falls away. What is left is the "V": it moves aside while "zor" writes itself next to it (the logo of brand/vzor-logo.svg), a glint
/// runs across, and the view flies through it into the app (already loading underneath).
/// Plays once per launch, ~3.3 s; only the end with reduced motion.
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
    _c = AnimationController(vsync: this, duration: const Duration(milliseconds: _total));
    if (!_done) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (MediaQuery.of(context).disableAnimations) _c.value = 2850 / _total;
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

  static const _total = 3300; // ms

  /// How far along [a]..[b] (ms from the start) the animation is, 0 to 1.
  static double _in(double ms, double a, double b, [Curve c = Curves.linear]) =>
      c.transform(((ms - a) / (b - a)).clamp(0.0, 1.0));

  @override
  Widget build(BuildContext context) {
    if (_done) return const SizedBox.shrink();
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, _) {
          final t = _c.value * _total;
          final appear = _in(t, 0, 400, Curves.easeOutBack);
          // Pressed like a button: in, then back with a bounce, and that knocks the piece out.
          final press = _in(t, 450, 570, Curves.easeOut) * (1 - _in(t, 570, 800, Curves.easeOutBack));
          // The mark jolts a little as the piece goes.
          final recoil = sin(pi * _in(t, 570, 870)) * 0.04;
          final exit = _in(t, 2850, 3300, Curves.easeInCubic);
          final scale = (0.6 + 0.4 * appear - 0.14 * press + recoil) * (1 + 9 * exit);
          final width = min(MediaQuery.sizeOf(context).width * 0.62, 380.0);
          return Container(
            color: AppColors.bg.withValues(alpha: 1 - _in(t, 2900, 3300, Curves.easeOut)),
            alignment: Alignment.center,
            child: Opacity(
              opacity: _in(t, 0, 200) * (1 - _in(t, 2950, 3300)),
              child: Transform.scale(
                scale: scale,
                child: CustomPaint(
                  size: Size(width, width * _LogoPainter.box.height / _LogoPainter.box.width),
                  painter: _LogoPainter(
                    press: press,
                    fall: _in(t, 500, 1400),
                    slide: _in(t, 1350, 2000, Curves.easeInOutCubic),
                    write: _in(t, 1500, 2450, Curves.easeInOut),
                    glow: _in(t, 1650, 2200) - 0.6 * _in(t, 2200, 2850),
                    sheen: t < 2250 || t > 2900 ? null : _in(t, 2250, 2900, Curves.easeInOut),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The logo of brand/vzor-logo.svg in its own units: the mark (a play triangle with a smaller
/// triangle cut out of its top edge, here drawn too so it can break off) and "zor" in strokes.
class _LogoPainter extends CustomPainter {
  _LogoPainter({
    required this.press,
    required this.fall,
    required this.slide,
    required this.write,
    required this.glow,
    required this.sheen,
  });
  final double press, fall, slide, write, glow;
  final double? sheen;

  /// What the logo covers, strokes included.
  static const box = Rect.fromLTRB(60, 80, 1028, 418);

  /// The mark's middle; until "zor" comes it stands in the middle of [box], this much bigger.
  static const _markMid = Offset(213, 249);
  static const _alone = 1.6;

  static const _from = Color(0xFFFF9A3D), _to = Color(0xFFFF4A1C);
  static final _mark = Path()
    ..moveTo(328, 230)
    ..lineTo(449, 298)
    ..lineTo(449, 602)
    ..lineTo(718, 450)
    ..lineTo(828, 512)
    ..lineTo(328, 794)
    ..close();
  static final _play = Path()
    ..moveTo(328, 230)
    ..lineTo(828, 512)
    ..lineTo(328, 794)
    ..close();

  /// The cut-out as it looks next to the mark (whose outline is rounded 28 out): the triangle's
  /// inner sides moved in by 28, its outer side out by 28, so the two together make a whole play.
  static const _p1 = Offset(477, 554), _p2 = Offset(477, 281.6), _p3 = Offset(718.2, 417.7);
  static final _piece = Path()
    ..moveTo(_p1.dx, _p1.dy)
    ..lineTo(_p2.dx, _p2.dy)
    ..lineTo(_p3.dx, _p3.dy)
    ..close();
  static final _pieceMid = Offset((_p1.dx + _p2.dx + _p3.dx) / 3, (_p1.dy + _p2.dy + _p3.dy) / 3);

  /// "zor" is drawn this much smaller than in the logo file, standing on the same line.
  static const _zorScale = 0.72;
  static const _zorFoot = Offset(391, 399);

  /// "zor" in the order a hand writes it.
  static final _zor = Path()
    ..moveTo(420, 110)
    ..lineTo(620, 110)
    ..lineTo(420, 370)
    ..lineTo(620, 370)
    ..addRRect(RRect.fromLTRBR(720, 110, 956, 370, const Radius.circular(118)))
    ..moveTo(1056, 370)
    ..lineTo(1056, 110)
    ..lineTo(1168, 110)
    ..arcToPoint(const Offset(1168, 250), radius: const Radius.circular(70))
    ..lineTo(1056, 250)
    ..moveTo(1158, 250)
    ..lineTo(1246, 370);
  static final _zorParts = _zor.computeMetrics().toList();
  static final _zorLength = _zorParts.fold<double>(0, (a, m) => a + m.length);

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / box.width);
    canvas.translate(-box.left, -box.top);
    // Alone and bigger in the middle at first, then aside to make room for "zor".
    final k = _alone + (1 - _alone) * slide;
    final c = box.center;
    canvas.translate(c.dx, c.dy);
    canvas.scale(k);
    canvas.translate(-c.dx, -c.dy);
    canvas.translate((c.dx - _markMid.dx) * (1 - slide), 0);

    final shader = ui.Gradient.linear(const Offset(272, 174), const Offset(884, 850), const [_from, _to]);
    void inMark(void Function() draw) {
      canvas.save();
      canvas.translate(60, 80);
      canvas.scale(0.5);
      canvas.translate(-272, -174);
      draw();
      canvas.restore();
    }

    if (glow > 0) {
      inMark(() => canvas.drawPath(
            _mark,
            Paint()
              ..color = _to.withValues(alpha: 0.55 * glow)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 90
              ..strokeJoin = StrokeJoin.round
              ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 70),
          ));
    }

    // Whole until the piece goes: one play triangle, no seams.
    final whole = fall == 0;
    final area = box.inflate(200);
    if (!whole && fall < 1) {
      inMark(() {
        // The piece, knocked out by the press: up and to the right, clear of the mark, then down past
        // its side, turning over (behind the mark, never on top of it); solid all the way.
        final g = Curves.easeIn.transform(fall);
        canvas.save();
        final out = 1 - (1 - fall) * (1 - fall);
        canvas.translate(_pieceMid.dx + 700 * out, _pieceMid.dy + 1300 * g * g - 150 * sin(pi * min(fall * 1.3, 1)));
        canvas.rotate(1.6 * g);
        canvas.translate(-_pieceMid.dx, -_pieceMid.dy);
        final paint = Paint()
          ..shader = shader
          ..color = Colors.white.withValues(alpha: 1 - ((fall - 0.8) / 0.2).clamp(0.0, 1.0));
        canvas.drawPath(_piece, paint);
        canvas.drawPath(
          _piece,
          paint
            ..style = PaintingStyle.stroke
            ..strokeWidth = 8
            ..strokeJoin = StrokeJoin.round,
        );
        canvas.restore();
      });
    }
    canvas.saveLayer(area, Paint());
    inMark(() {
      final shape = whole ? _play : _mark;
      canvas.drawPath(shape, Paint()..shader = shader);
      canvas.drawPath(
        shape,
        Paint()
          ..shader = shader
          ..style = PaintingStyle.stroke
          ..strokeWidth = 56
          ..strokeJoin = StrokeJoin.round,
      );
    });
    if (write > 0) {
      final pen = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 58
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round;
      canvas.save();
      canvas.translate(_zorFoot.dx, _zorFoot.dy);
      canvas.scale(_zorScale);
      canvas.translate(-_zorFoot.dx, -_zorFoot.dy);
      var left = _zorLength * write;
      for (final m in _zorParts) {
        if (left <= 0) break;
        canvas.drawPath(m.extractPath(0, min(left, m.length)), pen);
        left -= m.length;
      }
      canvas.restore();
    }
    if (press > 0) {
      // A pressed button goes a shade darker.
      canvas.drawRect(area, Paint()
        ..blendMode = BlendMode.srcATop
        ..color = Colors.black.withValues(alpha: 0.12 * press));
    }
    final s = sheen;
    if (s != null) {
      // A band of light sweeping across, kept to the logo's own pixels.
      final x = box.left - 400 + (box.width + 800) * s;
      canvas.drawRect(
        area,
        Paint()
          ..blendMode = BlendMode.srcATop
          ..shader = ui.Gradient.linear(
            Offset(x - 120, box.center.dy - 120),
            Offset(x + 120, box.center.dy + 120),
            [Colors.white.withValues(alpha: 0), Colors.white.withValues(alpha: 0.55), Colors.white.withValues(alpha: 0)],
            const [0, 0.5, 1],
          ),
      );
    }
    canvas.restore();

    canvas.restore();
  }

  @override
  bool shouldRepaint(_LogoPainter o) =>
      o.press != press ||
      o.fall != fall || o.slide != slide || o.write != write || o.glow != glow || o.sheen != sheen;
}
