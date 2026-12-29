import 'dart:typed_data';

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
}
