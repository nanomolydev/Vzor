import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/align_math.dart';
import 'package:vzor/core/aligner.dart';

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

  // A European TV copy at 25 frames a second against a 24 one: b plays 25/24 times longer here (one
  // second of a is 1.0417 s of b), quieter, with a 20 s ad sewn in front. At a's 300 s the shift is
  // already 20 + 12.5 s; looked for with one number for the whole film it was never found.
  test('finds the place and the speed of a copy at another frame rate', () {
    const k = 25 / 24;
    final film = track(420, 7), ad = track(20, 77);
    final slow = [for (var i = 0; i < (film.length * k).floor(); i++) film[min(film.length - 1, (i / k).floor())] * 0.7];
    final b = [...ad, ...slow];
    final la = AlignMath.fromPcm(pcm(film.sublist(300 * 8000, 340 * 8000)), 8000);
    final lb = AlignMath.fromPcm(pcm(b.sublist(250 * 8000, 440 * 8000)), 8000);
    final m = AlignMath.matchSpeeds(la, lb);
    expect(m.speed, closeTo(k, 1e-9));
    final fit = Fit(300, 250 + m.lag * 0.1, m.speed, m.r, m.next);
    expect(fit.map(300), closeTo(20 + 300 * k, 0.3));
    expect(fit.map(400), closeTo(20 + 400 * k, 0.3));
    expect(fit.clear, isTrue);
    expect(fit.inverse.map(fit.map(333)), closeTo(333, 1e-6));
  });

  // Lines the app logged (Пацаны, ACDN with LostFilm against KINOGO, another dub): ACDN's 40 s from
  // 4 s and from 26 s, KINOGO's from 0. Both measures find 25/24 and agree with each other.
  test('real ACDN and KINOGO lines: the speed and two agreeing measures', () {
    final lines = jsonDecode(File('test/fixtures/acdn_kinogo_lines.json').readAsStringSync()) as List;
    List<double> parse(String s) => s.split(',').map(double.parse).toList();
    final kinogo = parse(lines[2]['b'] as String);
    final fits = [
      for (final e in lines.skip(1))
        () {
          final from = max(0.0, (e['at'] as num) - 20.0);
          final m = AlignMath.matchSpeeds(parse(e['a'] as String), kinogo);
          return Fit(from, m.lag * 0.1, m.speed, m.r, m.next);
        }(),
    ];
    for (final f in fits) {
      expect(f.speed, closeTo(25 / 24, 1e-9));
      expect(f.likely, isTrue);
    }
    expect(fits[0].map(4), closeTo(0.1, 0.5));
    expect(fits[1].map(26), closeTo(22.7, 0.5));
    expect(fits[0].agrees(fits[1]), isTrue);
  });

  test('unrelated sound is never clear and rarely likely', () {
    var likely = 0;
    for (var s = 0; s < 20; s++) {
      // As Aligner cuts them: 60 s known, 210 s to search in.
      final la = AlignMath.fromPcm(pcm(track(60, 300 + s)), 8000);
      final lb = AlignMath.fromPcm(pcm(track(210, 600 + s)), 8000);
      final m = AlignMath.matchSpeeds(la, lb);
      final f = Fit(0, m.lag * 0.1, m.speed, m.r, m.next);
      expect(f.clear, isFalse);
      if (f.likely) likely++;
    }
    expect(likely, lessThan(10));
  });

  test('fits agree only on the same speed and place', () {
    const a = Fit(100, 130, 25 / 24);
    expect(a.agrees(Fit(200, 130 + 100 * 25 / 24 + 0.5, 25 / 24)), isTrue);
    expect(a.agrees(Fit(200, 130 + 100 * 25 / 24 + 3, 25 / 24)), isFalse);
    expect(a.agrees(Fit(200, 130 + 100 * 25 / 24, 1)), isFalse);
  });
}
