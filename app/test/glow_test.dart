import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/ui/glow.dart';

void main() {
  const wide = Rect.fromLTWH(0, 0, 1920, 800);

  test('a wide film leaves bars above and below', () {
    expect(Glow.hole(const Size(1920, 1200), wide, BoxFit.contain), const Rect.fromLTWH(0, 200, 1920, 800));
  });

  test('an old series leaves bars at the sides', () {
    expect(Glow.hole(const Size(1600, 900), const Rect.fromLTWH(0, 0, 640, 480), BoxFit.contain), const Rect.fromLTWH(200, 0, 1200, 900));
  });

  test('nothing to light: no video yet, no bars, or the picture fills the screen', () {
    expect(Glow.hole(const Size(1600, 900), null, BoxFit.contain), null);
    expect(Glow.hole(const Size(1600, 900), const Rect.fromLTWH(0, 0, 1, 1), BoxFit.contain), null);
    expect(Glow.hole(const Size(1600, 900), const Rect.fromLTWH(0, 0, 1920, 1080), BoxFit.contain), null);
    expect(Glow.hole(const Size(1920, 1200), wide, BoxFit.cover), null);
  });

  test('bars inside the file are lit too', () {
    final hole = Glow.hole(const Size(1600, 900), const Rect.fromLTWH(0, 0, 1920, 1080), BoxFit.contain, const Offset(0, .1))!;
    expect([hole.left, hole.width], [0, 1600]);
    expect(hole.top, closeTo(90, .01));
    expect(hole.height, closeTo(720, .01));
  });

  // 320x180, grey between the bars, rows padded as mpv does.
  Uint8List frame(int top, int bottom, {int from = 0, int to = 320}) {
    const stride = 320 * 4 + 64;
    final f = Uint8List(stride * 180);
    for (var y = top; y < 180 - bottom; y++) {
      f.fillRange(y * stride + from * 4, y * stride + to * 4, 90);
    }
    return f;
  }

  BarGuess guess(List<Uint8List> frames) {
    final g = BarGuess(.18);
    for (final f in frames) {
      g.add(FileBars.measure(f, 320, 180, rows: true, most: g.most));
    }
    return g;
  }

  test('bars are taken after two frames that agree', () {
    expect(guess([frame(18, 18)]).bar, 0);
    expect(guess([frame(18, 18), frame(18, 18)]).bar, closeTo(.102, .0001));
  });

  test('a black frame, a logo on black and a dark sky are not bars', () {
    expect(guess([frame(180, 0), frame(180, 0)]).bar, 0);
    expect(guess([frame(20, 20, from: 140, to: 180), frame(20, 20, from: 140, to: 180)]).bar, 0);
    expect(guess([frame(25, 0), frame(25, 0)]).none, true);
  });

  test('a taller picture later in the file makes them smaller, a dark scene does not make them bigger', () {
    expect(guess([frame(18, 18), frame(18, 18), frame(9, 9)]).bar, closeTo(.052, .0001));
    expect(guess([frame(18, 18), frame(18, 18), frame(30, 30)]).bar, closeTo(.102, .0001));
    expect(guess([frame(18, 18), frame(18, 18), frame(0, 0)]).bar, 0);
  });

  // Red on the left and blue on the right, in the upper half; green and white in the lower one.
  Widget film() => const Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(child: ColoredBox(color: Color(0xFFFF0000))), Expanded(child: ColoredBox(color: Color(0xFF0000FF))),
        ])),
        Expanded(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(child: ColoredBox(color: Color(0xFF00FF00))), Expanded(child: ColoredBox(color: Color(0xFFFFFFFF))),
        ])),
      ]);

  Future<List<int> Function(int, int)> light(WidgetTester t, Rect picture) async {
    final key = GlobalKey();
    await t.pumpWidget(Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: RepaintBoundary(key: key, child: SizedBox(width: 400, height: 300, child: GlowLight(video: film(), picture: picture)))),
    ));
    final data = await t.runAsync(() async {
      final image = await (key.currentContext!.findRenderObject()! as RenderRepaintBoundary).toImage();
      return image.toByteData(format: ui.ImageByteFormat.rawRgba);
    });
    return (x, y) => [for (var c = 0; c < 4; c++) data!.getUint8((y * 400 + x) * 4 + c)];
  }

  testWidgets('bars above and below have the colours of the edge they touch, left on the left', (t) async {
    final at = await light(t, const Rect.fromLTRB(0, 60, 400, 240));
    final [r, g, b, a] = at(10, 50);
    expect([r > 150, r > b * 3, g < 10, a], [true, true, true, 255]);
    final [r2, g2, b2, _] = at(390, 50);
    expect([b2 > 150, b2 > r2 * 3, g2 < 10], [true, true, true]);
    final [r3, g3, _, _] = at(10, 250);
    expect([g3 > 150, g3 > r3 * 3], [true, true]);
    expect(at(200, 150), [0, 0, 0, 0]); // the picture itself is left alone
  });

  testWidgets('bars at the sides have the colours beside them, top at the top', (t) async {
    final at = await light(t, const Rect.fromLTRB(60, 0, 340, 300));
    final [r, g, b, _] = at(50, 10);
    expect([r > 150, r > g * 3, b < 10], [true, true, true]);
    final [r2, g2, _, _] = at(50, 290);
    expect([g2 > 150, g2 > r2 * 3], [true, true]);
    final [r3, _, b3, _] = at(350, 10);
    expect([b3 > 150, b3 > r3 * 3], [true, true]);
  });
}
