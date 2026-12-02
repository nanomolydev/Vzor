// The real thing behind Aligner: hidden mpv players write the sound of two files to WAV and the
// shift between them is found. Run on a computer: flutter test integration_test -d macos
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';
import 'package:vzor/core/aligner.dart';

/// Film-like sound at 8 kHz: phrases and swells of random loudness.
Float64List track(int secs, int seed) {
  final r = Random(seed);
  final out = Float64List(secs * 8000);
  var i = 0, lvl = 0.0;
  while (i < out.length) {
    final len = ((0.15 + r.nextDouble() * 2.3) * 8000).round();
    final target = [0.0, 0.02, 0.1, 0.3, 0.8][r.nextInt(5)] * (0.5 + r.nextDouble() / 2);
    for (var k = 0; k < len && i < out.length; k++, i++) {
      lvl += (target - lvl) * 0.005;
      out[i] = ((r.nextDouble() - 0.5) + sin(2 * pi * 220 * i / 8000)) * lvl;
    }
  }
  return out;
}

File wav(String path, Iterable<double> x) {
  final pcm = Int16List.fromList([for (final v in x) (v.clamp(-1.0, 1.0) * 30000).round()]);
  final h = ByteData(44);
  void s(int o, String t) => t.codeUnits.asMap().forEach((i, c) => h.setUint8(o + i, c));
  s(0, 'RIFF');
  h.setUint32(4, 36 + pcm.lengthInBytes, Endian.little);
  s(8, 'WAVEfmt ');
  h.setUint32(16, 16, Endian.little);
  h.setUint16(20, 1, Endian.little);
  h.setUint16(22, 1, Endian.little);
  h.setUint32(24, 8000, Endian.little);
  h.setUint32(28, 16000, Endian.little);
  h.setUint16(32, 2, Endian.little);
  h.setUint16(34, 16, Endian.little);
  s(36, 'data');
  h.setUint32(40, pcm.lengthInBytes, Endian.little);
  return File(path)..writeAsBytesSync([...h.buffer.asUint8List(), ...pcm.buffer.asUint8List()]);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('hidden players find a 12.5 s shift between two files', (t) async {
    MediaKit.ensureInitialized();
    final dir = (await getTemporaryDirectory()).path;
    final film = track(300, 1);
    final a = wav('$dir/align-a.wav', film);
    final b = wav('$dir/align-b.wav', [...track(13, 9).take(100000), ...film]); // 12.5 s in front
    final started = DateTime.now();
    final off = await t.runAsync(() => Aligner.offset(AlignSource(a.path, const {}), AlignSource(b.path, const {}), 150));
    // ignore: avoid_print
    print('offset $off in ${DateTime.now().difference(started).inMilliseconds} ms');
    expect(off, isNotNull);
    expect(off!, closeTo(12.5, 0.2));
  }, timeout: const Timeout(Duration(minutes: 3)));
}
