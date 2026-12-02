import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/align_math.dart';

List<double> load(String name) {
  final out = <double>[];
  for (final l in File('test/align/$name').readAsLinesSync()) {
    AlignMath.add(out, l);
  }
  return out;
}

void main() {
  // The same sound: b has a 30 s piece sewn in front, is 4 dB quieter and went through a 32k mp3.
  // a: 40 s from 100 s; b: 190 s from 25 s. The scene at a's 100 s is at b's 130 s.
  test('finds the shift past a sewn-in piece', () {
    final a = load('la.txt'), b = load('lb.txt');
    final m = AlignMath.match(a, b);
    final offset = 25 + m.lag * 0.1 - 100;
    expect(offset, closeTo(30, 0.15));
    expect(m.r, greaterThan(0.9));
    expect(m.r - m.next, greaterThan(0.12));
  });

  test('a different sound gives no clear answer', () {
    final a = load('la.txt'), b = load('lb.txt').sublist(0, 290); // only the sewn-in piece
    final m = AlignMath.match(a.sublist(0, 200), b);
    expect(m.r, lessThan(0.7));
  });
}
