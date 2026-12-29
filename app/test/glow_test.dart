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
}
