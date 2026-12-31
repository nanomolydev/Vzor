import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/cast_server.dart';
import 'package:vzor/core/fmp4_ts.dart';

List<int> _u32(int n) => [n >> 24 & 0xff, n >> 16 & 0xff, n >> 8 & 0xff, n & 0xff];
List<int> _box(String type, List<int> body) => [..._u32(body.length + 8), ...type.codeUnits, ...body];
List<int> _zeros(int n) => List.filled(n, 0);

List<int> _trak(int id, int scale, List<int> entry) => _box('trak', [
      ..._box('tkhd', [..._zeros(12), ..._u32(id), ..._zeros(68)]),
      ..._box('mdia', [
        ..._box('mdhd', [..._zeros(12), ..._u32(scale), ..._zeros(8)]),
        ..._box('minf', _box('stbl', _box('stsd', [..._zeros(4), ..._u32(1), ...entry]))),
      ]),
    ]);

/// H.264 with one SPS and one PPS, and AAC-LC 48 kHz stereo.
final _init = Uint8List.fromList(_box('moov', [
  ..._trak(1, 1000, _box('avc1', [..._zeros(78), ..._box('avcC', [1, 77, 64, 40, 0xff, 0xe1, 0, 3, 0x67, 1, 2, 1, 0, 2, 0x68, 3])])),
  ..._trak(2, 48000, _box('mp4a', [..._zeros(28), ..._box('esds', [..._zeros(4), 3, 22, 0, 0, 0, 4, 17, 0x40, ..._zeros(12), 5, 2, 0x11, 0x90])])),
]));

/// A piece from [second]: a key picture of 400 bytes and an ordinary one, and two bits of sound.
Uint8List _piece(int second) {
  final key = [..._u32(400), 0x65, ..._zeros(399)], next = [..._u32(10), 0x41, ..._zeros(9)];
  List<int> moof(int at) => _box('moof', [
        ..._box('traf', [
          ..._box('tfhd', [0, 2, 0, 0, ..._u32(1)]),
          ..._box('tfdt', [..._zeros(4), ..._u32(second * 1000)]),
          ..._box('trun', [0, 0, 11, 1, ..._u32(2), ..._u32(at), ..._u32(500), ..._u32(404), ..._u32(80), ..._u32(500), ..._u32(14), ..._u32(0)]),
        ]),
        ..._box('traf', [
          ..._box('tfhd', [0, 2, 0, 0, ..._u32(2)]),
          ..._box('tfdt', [..._zeros(4), ..._u32(second * 48000)]),
          ..._box('trun', [0, 0, 3, 1, ..._u32(2), ..._u32(at + 418), ..._u32(1024), ..._u32(20), ..._u32(1024), ..._u32(20)]),
        ]),
      ]);
  return Uint8List.fromList([...moof(moof(0).length + 8), ..._box('mdat', [...key, ...next, ..._zeros(40)])]);
}

void _check(Uint8List ts) {
  expect(ts.length % 188, 0);
  final counts = <int, int>{};
  for (var i = 0; i < ts.length; i += 188) {
    expect(ts[i], 0x47);
    final pid = (ts[i + 1] & 0x1f) << 8 | ts[i + 2], n = ts[i + 3] & 15;
    if (counts[pid] case final was?) expect(n, (was + 1) & 15, reason: 'packets of $pid go in turn');
    counts[pid] = n;
  }
  expect(counts.keys.toSet(), {0, 0x100, 0x101, 0x1000});
}

void main() {
  test('MP4 pieces go on from one another as a TS', () {
    final made = Fmp4Ts.of(_init)!;
    final one = made.piece(_piece(8)), two = made.piece(_piece(9));
    _check(Uint8List.fromList([...one, ...two]));
    expect(String.fromCharCodes(one), contains(String.fromCharCodes([0, 0, 0, 1, 9, 0xf0, 0, 0, 0, 1, 0x67, 1, 2, 0, 0, 0, 1, 0x68, 3, 0, 0, 0, 1, 0x65])));
    expect(() => made.piece(Uint8List.sublistView(_piece(9), 0, 500)), throwsFormatException);
    expect(Fmp4Ts.of(Uint8List.sublistView(_init, 0, 200)), isNull);
  });

  test('a TV gets such a list as one film, from the asked place', () async {
    final asked = <String>[];
    var failed = false;
    final site = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    site.listen((r) {
      final name = r.uri.pathSegments.last;
      asked.add(name);
      if (name == '2.m4s' && !failed) {
        failed = true;
        r.response.statusCode = 503;
      } else if (name == 'a.m3u8') {
        r.response.write('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=5\nb.m3u8\n');
      } else if (name == 'b.m3u8') {
        r.response.write('#EXTM3U\n#EXT-X-MAP:URI="i.mp4"\n${[for (var i = 0; i < 4; i++) '#EXTINF:1.0,\n$i.m4s\n'].join()}#EXT-X-ENDLIST\n');
      } else {
        r.response.add(name == 'i.mp4' ? _init : _piece(int.parse(name.split('.').first)));
      }
      r.response.close();
    });
    final list = 'http://127.0.0.1:${site.port}/a.m3u8';
    final cast = await CastServer.start(InternetAddress.loopbackIPv4, InternetAddress.loopbackIPv4);
    final c = HttpClient();
    try {
      expect(await cast.joinable(list), hasLength(4));
      final r = await (await c.getUrl(Uri.parse(cast.shareJoined(list, const Duration(seconds: 2))))).close();
      _check(Uint8List.fromList(await r.expand((b) => b).toList()));
      expect(asked.where((x) => x.endsWith('.m4s')), ['2.m4s', '2.m4s', '3.m4s']);
    } finally {
      c.close(force: true);
      await cast.close();
      await site.close(force: true);
    }
  });
}
