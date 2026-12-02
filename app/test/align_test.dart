import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/align_math.dart';

/// Film-like sound at 8 kHz: phrases and music swells of random loudness.
Float64List track(int secs, int seed) {
  final r = Random(seed);
  final out = Float64List(secs * 8000);
  var i = 0, lvl = 0.0;
  final f = 150 + r.nextDouble() * 250;
  while (i < out.length) {
    final len = ((0.15 + r.nextDouble() * 2.3) * 8000).round();
    final target = [0.0, 0.02, 0.1, 0.3, 0.8][r.nextInt(5)] * (0.5 + r.nextDouble() / 2);
    for (var k = 0; k < len && i < out.length; k++, i++) {
      lvl += (target - lvl) * 0.005;
      out[i] = ((r.nextDouble() - 0.5) + sin(2 * pi * f * i / 8000)) * lvl;
    }
  }
  return out;
}

Int16List pcm(Iterable<double> x) => Int16List.fromList([for (final v in x) (v.clamp(-1.0, 1.0) * 30000).round()]);

void main() {
  // b has 30 s of something else sewn in front and is quieter: the scene at a's 100 s is at b's
  // 130 s. Searched as Aligner does: 40 s of a around the moment, 190 s of b around it.
  test('finds the shift past a sewn-in piece', () {
    final film = track(240, 1), ad = track(30, 99);
    final b = [...ad, for (final v in film) v * 0.6];
    final la = AlignMath.fromPcm(pcm(film.sublist(100 * 8000, 140 * 8000)), 8000);
    final lb = AlignMath.fromPcm(pcm(b.sublist(25 * 8000, 215 * 8000)), 8000);
    final m = AlignMath.match(la, lb);
    expect(25 + m.lag * 0.1 - 100, closeTo(30, 0.15));
    expect(m.r, greaterThan(0.9));
    expect(m.r - m.next, greaterThan(0.12));
  });

  test('a small shift (1.3 s) is found too', () {
    final film = track(120, 5);
    final b = [...List.filled((1.3 * 8000).round(), 0.0), ...film];
    final la = AlignMath.fromPcm(pcm(film.sublist(50 * 8000, 90 * 8000)), 8000);
    final lb = AlignMath.fromPcm(pcm(b.sublist(20 * 8000, 115 * 8000)), 8000);
    final m = AlignMath.match(la, lb);
    expect(20 + m.lag * 0.1 - 50, closeTo(1.3, 0.15));
  });

  test('unrelated sound gives no clear answer', () {
    final la = AlignMath.fromPcm(pcm(track(40, 1)), 8000);
    final lb = AlignMath.fromPcm(pcm(track(190, 2)), 8000);
    expect(AlignMath.match(la, lb).r, lessThan(0.7));
  });

  test('reads mpv WAV with an unfinished data size', () {
    final p = pcm(track(3, 3));
    final bytes = BytesBuilder()
      ..add('RIFF'.codeUnits)
      ..add(Uint8List(4))
      ..add('WAVEfmt '.codeUnits)
      ..add((ByteData(4)..setUint32(0, 16, Endian.little)).buffer.asUint8List())
      ..add((ByteData(16)
            ..setUint16(0, 1, Endian.little)
            ..setUint16(2, 1, Endian.little)
            ..setUint32(4, 8000, Endian.little)
            ..setUint32(8, 16000, Endian.little)
            ..setUint16(12, 2, Endian.little)
            ..setUint16(14, 16, Endian.little))
          .buffer
          .asUint8List())
      ..add('data'.codeUnits)
      ..add((ByteData(4)..setUint32(0, 0xFFFFFFFF, Endian.little)).buffer.asUint8List())
      ..add(p.buffer.asUint8List());
    expect(AlignMath.fromWav(bytes.toBytes()).length, 30);
  });
}
