import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/line_meter.dart';

void main() {
  final t = DateTime(2026);
  DateTime at(double s) => t.add(Duration(milliseconds: (s * 1000).round()));

  test('the speed of a slow line, known after five seconds of it', () {
    final m = LineMeter()..begin(t);
    expect(m.rate(at(1)), null);
    for (var s = 1; s <= 8; s++) {
      m.add(100000, at(s.toDouble()));
    }
    expect(m.rate(at(8)), closeTo(100000, 1000));
    // Nothing more comes: the speed falls.
    expect(m.rate(at(16)), lessThan(40000));
  });

  test('a fast piece tells at once, and the speed is kept between pieces', () {
    final m = LineMeter()..begin(t);
    m.add(2500000, at(1));
    m.end();
    expect(m.rate(at(60)), closeTo(2500000, 1000));
  });

  test('the quality that fits the line', () {
    const hs = [1080, 720, 480, 360];
    // 1080p of 620 KB/s: 720p takes some 325, 480p 170, 360p 107.
    expect(LineMeter.fitting(hs, 1080, 620000, 450000), 720);
    expect(LineMeter.fitting(hs, 1080, 620000, 230000), 480);
    expect(LineMeter.fitting(hs, 1080, 620000, 100000), 360);
    expect(LineMeter.fitting(hs, 360, 100000, 50000), null);
  });
}
