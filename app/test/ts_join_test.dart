import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/alloha.dart';
import 'package:vzor/core/streams.dart';
import 'package:vzor/core/ts_join.dart';

Uint8List _packet(int pid, List<int> body) => Uint8List(188)
  ..fillRange(0, 188, 0xff)
  ..setAll(0, [0x47, 0x40 | pid >> 8, pid & 0xff, 0x10, ...body]);

/// The start of a frame shown at [s] seconds.
List<int> _frame(int s) {
  final t = s * 90000;
  return [0, 0, 1, 0xe0, 0, 0, 0x80, 0x80, 5, 0x21 | t >> 29 & 0xe, t >> 22 & 0xff, t >> 14 & 0xfe | 1, t >> 7 & 0xff, t << 1 & 0xfe | 1];
}

/// A piece as CCDN gives it: its tables at 0 and 0xfff, one stream at 0x100.
Uint8List _piece(int type, List<int> seconds) => Uint8List.fromList([
      ..._packet(0, [0, 0, 0xb0, 13, 0, 1, 0xc1, 0, 0, 0, 1, 0xef, 0xff, 1, 2, 3, 4]),
      ..._packet(0xfff, [0, 2, 0xb0, 18, 0, 1, 0xc1, 0, 0, 0xe1, 0, 0xf0, 0, type, 0xe1, 0, 0xf0, 0, 1, 2, 3, 4]),
      for (final s in seconds) ..._packet(0x100, _frame(s)),
    ]);

void main() {
  test('the sound goes by the frames of its time, each only once', () {
    List<int> pids(Uint8List b) => [for (var i = 0; i < b.length; i += 188) (b[i + 1] & 0x1f) << 8 | b[i + 2]];
    final sounds = [_piece(0x0f, [0, 1, 2]), _piece(0x0f, [3, 4])];
    const v = TsJoin.video, a = TsJoin.audio;
    final one = TsJoin.merge(_piece(0x1b, [0, 1]), sounds, double.negativeInfinity, 2);
    final two = TsJoin.merge(_piece(0x1b, [2, 4]), sounds, 2, double.infinity);
    expect(pids(one), [0, 0x1000, a, v, a, v]);
    expect(pids(two), [0, 0x1000, a, v, a, a, v]);
    expect(() => TsJoin.merge(_piece(0x0f, [0]), sounds, 0, 1), throwsFormatException);
  });

  test('CCDN: the quality asked or the next below, with the voice by its place', () {
    const m = '''
#EXTM3U
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="rus0",URI="a0.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",NAME="eng1",URI="a1.m3u8"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="b",NAME="rus0",URI="b0.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=9,RESOLUTION=1272x530,AUDIO="a"
v1.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=9,RESOLUTION=1272x530,AUDIO="b"
w1.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=3,RESOLUTION=640x360,AUDIO="a"
v2.m3u8''';
    final base = Uri.parse('https://x/y/master.m3u8');
    final hd = HLS.pick(m, base, 1080, 1)!;
    expect((hd.video, hd.audio, hd.height), ('https://x/y/v1.m3u8', 'https://x/y/a1.m3u8', 720));
    expect(HLS.pick(m, base, 480, 0)!.video, 'https://x/y/v2.m3u8');
    expect(HLS.pick(m, base, 1080, 5), isNull);
  });

  test('ACDN: the dub asked for is the one marked default, whatever its name', () {
    final s = [
      {'label': '(Russian) Dream Cast'},
      {'label': '(Russian) Deep'},
      {'label': '(Russian) Deep (AniStar)'},
      {'label': '(Russian) AniLibriaTV', 'default': 1},
    ];
    expect(AllohaClient.pickSource(s, 'AniLiberty · WEB-DL')['label'], '(Russian) AniLibriaTV');
    expect(AllohaClient.pickSource(s, 'DEEP · WEB-DL')['label'], '(Russian) Deep');
  });
}
