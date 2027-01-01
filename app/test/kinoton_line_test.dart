import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/kinoton_line.dart';

void main() {
  test('a file is read whole though most connections are never answered', () async {
    HttpOverrides.global = null;
    final rnd = Random(1);
    final film = Uint8List.fromList(List.generate(3 << 20, (_) => rnd.nextInt(256)));
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var sent = 0;
    server.listen((q) async {
      if (q.uri.path.startsWith('/from')) {
        q.response.statusCode = 302;
        q.response.headers.set('location', 'http://b.test/film.mp4');
        return q.response.close();
      }
      if (q.uri.path != '/film.mp4') {
        q.response.statusCode = 404;
        return q.response.close();
      }
      final m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(q.headers.value('range')!)!;
      final a = int.parse(m[1]!), b = min(int.parse(m[2]!), film.length - 1);
      q.response.statusCode = 206;
      q.response.headers.set('content-range', 'bytes $a-$b/${film.length}');
      q.response.contentLength = b - a + 1;
      // One piece breaks in the middle.
      if (++sent == 3) {
        final s = await q.response.detachSocket();
        s.add(Uint8List.sublistView(film, a, a + 1000));
        await s.flush();
        return s.destroy();
      }
      q.response.add(Uint8List.sublistView(film, a, b + 1));
      return q.response.close();
    });
    var dials = 0;
    final line = KinotonLine.shared
      ..dialer = (host, port, tls) {
        if (++dials % 3 != 0) return Completer<Socket>().future; // never answered
        return Socket.connect(InternetAddress.loopbackIPv4, server.port);
      };
    final address = await line.open('http://a.test/from.mp4');
    final c = HttpClient();
    Future<(int, Uint8List)> get(String url, [String? range]) async {
      final q = await c.getUrl(Uri.parse(url));
      if (range != null) q.headers.set('range', range);
      final r = await q.close();
      final out = BytesBuilder();
      await r.forEach(out.add);
      return (r.statusCode, out.takeBytes());
    }

    final (code, whole) = await get(address);
    expect(code, 200);
    expect(whole, film);
    final (part, tail) = await get(address, 'bytes=2000000-');
    expect(part, 206);
    expect(tail, Uint8List.sublistView(film, 2000000));
    expect(dials, lessThan(15), reason: 'the connections are kept');
    final (gone, _) = await get(await line.wrap('http://a.test/old.mp4'));
    expect(gone, 404);
    c.close(force: true);
    await server.close(force: true);
  });

  test('a TV: pieces are kept ready ahead of the player', () async {
    HttpOverrides.global = null;
    KinotonLine.ahead = 5;
    addTearDown(() => KinotonLine.ahead = 1);
    final asked = <int>[];
    var busy = 0, most = 0;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((q) async {
      if (q.uri.path.endsWith('.m3u8')) {
        q.response.write('#EXTM3U\n${[for (var i = 0; i < 9; i++) '#EXTINF:6,\nseg-$i.ts'].join('\n')}\n#EXT-X-ENDLIST\n');
        return q.response.close();
      }
      final n = int.parse(RegExp(r'seg-(\d)').firstMatch(q.uri.path)![1]!);
      asked.add(n);
      most = max(most, ++busy);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      busy--;
      q.response.add(List.filled(5000, n));
      return q.response.close();
    });
    final line = KinotonLine.shared..dialer = (_, _, _) => Socket.connect(InternetAddress.loopbackIPv4, server.port);
    final c = HttpClient();
    Future<List<int>> get(String url) async =>
        (await (await c.getUrl(Uri.parse(url))).close()).fold<List<int>>([], (a, b) => a..addAll(b));
    final list = String.fromCharCodes(await get(await line.openList('http://tv.test/film.m3u8')));
    final pieces = [for (final l in list.split('\n')) if (l.startsWith('http')) l];
    expect(pieces, hasLength(9));

    expect(await get(pieces[0]), List.filled(5000, 0));
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(asked, [0, 1, 2, 3, 4, 5], reason: 'five ahead, nearest first, no further');
    expect(most, 1, reason: 'one by one');
    expect(await get(pieces[1]), List.filled(5000, 1));
    expect(asked.where((n) => n == 1), hasLength(1), reason: 'from memory');
    // A jump: its own piece, then those after it.
    expect(await get(pieces[7]), List.filled(5000, 7));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(asked.last, 8);
    c.close(force: true);
    await server.close(force: true);
  });

  test('the real file of a quality comes from the download list', () {
    const body = '[{"quality":"1080p","url":"https://s/1080.mp4","badge":"FullHD"},{"quality":"720p","url":"https://s/720.mp4"}]';
    expect(KinotonLine.listed(body, 1080), 'https://s/1080.mp4');
    expect(KinotonLine.listed(body, 480), isNull);
    expect(KinotonLine.listed('{"error":"x"}', 480), isNull);
  });
}
