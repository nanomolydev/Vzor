import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/cast.dart';
import 'package:vzor/core/cast_server.dart';

/// A DLNA set that does as real ones do: takes the address, reads the film from it, counts time.
class FakeTv {
  late HttpServer server;
  final calls = <String>[];
  String? uri;
  String state = 'NO_MEDIA_PRESENT', seekTo = '', got = '';
  bool refuse = false;

  Uri get page => Uri.parse('http://127.0.0.1:${server.port}/desc.xml');

  Future<void> start() async {
    server = await HttpServer.bind('127.0.0.1', 0);
    server.listen((r) async {
      if (r.uri.path == '/desc.xml') {
        r.response.write('<root><device><friendlyName>Зал &amp; кухня</friendlyName><serviceList>'
            '<service><serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType><controlURL>/rc</controlURL></service>'
            '<service><serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType><controlURL>av</controlURL></service>'
            '</serviceList></device></root>');
        return r.response.close();
      }
      final body = await utf8.decodeStream(r);
      final action = r.headers.value('soapaction')!.split('#').last.replaceAll('"', '');
      calls.add(action);
      if (action == 'SetAVTransportURI') {
        if (refuse) {
          r.response.statusCode = 500;
          return r.response.close();
        }
        uri = RegExp('<CurrentURI>(.*?)</CurrentURI>').firstMatch(body)!.group(1)!.replaceAll('&amp;', '&');
      }
      if (action == 'Play') {
        state = 'PLAYING';
        final c = HttpClient();
        final x = await (await c.getUrl(Uri.parse(uri!))).close();
        got = latin1.decode(await x.expand((b) => b).toList());
        c.close();
      }
      if (action == 'Pause') state = 'PAUSED_PLAYBACK';
      if (action == 'Seek') seekTo = RegExp('<Target>(.*?)</Target>').firstMatch(body)!.group(1)!;
      r.response.write(switch (action) {
        'GetTransportInfo' => '<CurrentTransportState>$state</CurrentTransportState>',
        'GetPositionInfo' => '<TrackDuration>0:20:00</TrackDuration><RelTime>0:00:05</RelTime>',
        'GetVolume' => '<CurrentVolume>40</CurrentVolume>',
        _ => '<ok/>',
      });
      await r.response.close();
    });
  }

  Future<CastDevice> device() async => (await CastFinder.describe(page, InternetAddress('127.0.0.1')))!;
}

void main() {
  late FakeTv tv;
  late HttpServer app;
  String list(String extra) => '#EXTM3U\n$extra#EXTINF:10,\nhttp://127.0.0.1:${app.port}/a.ts\n#EXTINF:10,\nhttp://127.0.0.1:${app.port}/b.ts\n';

  setUp(() async {
    tv = FakeTv();
    await tv.start();
    app = await HttpServer.bind('127.0.0.1', 0);
    app.listen((r) {
      final p = r.uri.path;
      if (p == '/film.m3u8') r.response.write(list(''));
      if (p == '/fmp4.m3u8') r.response.write(list('#EXT-X-MAP:URI="i.mp4"\n'));
      if (p == '/a.ts') r.response.write('AAA');
      if (p == '/b.ts') r.response.write('BBB');
      if (p == '/film.mp4') r.response.add([0, 0, 0, 8, ...ascii.encode('ftypisom'), ...List.filled(600, 1)]);
      r.response.close();
    });
  });
  tearDown(() async {
    await Cast.now?.stop();
    await tv.server.close(force: true);
    await app.close(force: true);
  });

  test('a set by its own description', () async {
    final d = await tv.device();
    expect(d.name, 'Зал & кухня');
    expect((d.av!.path, d.volume!.path), ('/av', '/rc'));
  });

  test('a list goes to a DLNA set as one file, from the place asked for; a jump opens it anew', () async {
    final cast = await Cast.start(await tv.device(), CastFilm(url: 'http://127.0.0.1:${app.port}/film.m3u8', title: 'a & b', duration: const Duration(seconds: 20)), const Duration(seconds: 12));
    expect(tv.got, 'BBB');
    await cast.seek(Duration.zero);
    expect(tv.got, 'AAABBB');
    await Future<void>.delayed(const Duration(milliseconds: 1300));
    expect((cast.position.inSeconds, cast.playing, cast.volume), (5, true, 0.4));
    await cast.toggle();
    expect(tv.state, 'PAUSED_PLAYBACK');
    await cast.stop();
    expect(tv.calls.last, 'Stop');
    await expectLater(HttpClient().getUrl(Uri.parse(tv.uri!)), throwsA(isA<SocketException>()));
  });

  test('a plain file is jumped in by the set itself', () async {
    await Cast.start(await tv.device(), CastFilm(url: 'http://127.0.0.1:${app.port}/film.mp4', title: 'x'), const Duration(minutes: 62, seconds: 5));
    expect(tv.seekTo, '01:02:05');
    expect(tv.got.length, 612);
  });

  test('pieces with the init apart stay a list, its links made reachable', () async {
    await Cast.start(await tv.device(), CastFilm(url: 'http://127.0.0.1:${app.port}/fmp4.m3u8', title: 'x'), Duration.zero);
    expect(tv.got, contains('/l/${app.port}/a.ts'));
    expect(tv.got, isNot(contains('http://127.0.0.1:${app.port}/')));
  });

  test('a set that refuses is said so', () async {
    tv.refuse = true;
    await expectLater(Cast.start(await tv.device(), CastFilm(url: 'http://127.0.0.1:${app.port}/film.mp4', title: 'x'), Duration.zero), throwsA(isA<CastError>()));
    expect(Cast.now, null);
  });

  test('strangers and other ports get nothing', () async {
    Future<int> ask(String u) async {
      final c = HttpClient();
      final s = (await (await c.getUrl(Uri.parse(u))).close()).statusCode;
      c.close(force: true);
      return s;
    }

    final own = InternetAddress('127.0.0.1');
    final mine = await CastServer.start(own, own), other = await CastServer.start(own, InternetAddress('192.168.1.7'));
    final u = mine.share('http://127.0.0.1:${app.port}/a.ts', CastFormat.ts);
    expect(await ask(u), 200);
    expect(await ask(u.replaceFirst('/l/${app.port}', '/l/${tv.server.port}')), 404);
    expect(await ask(u.replaceFirst(RegExp('/[0-9a-f]{32}/'), '/0/')), 403);
    expect(await ask(other.share('http://127.0.0.1:${app.port}/a.ts', CastFormat.ts)), 403);
    await mine.close();
    await other.close();
  });

  test('a file on this device by ranges', () async {
    final f = File('${Directory.systemTemp.path}/cast_test.mp4')..writeAsStringSync('0123456789');
    final own = InternetAddress('127.0.0.1');
    final s = await CastServer.start(own, own);
    final c = HttpClient();
    final r = await c.getUrl(Uri.parse(s.share(f.path, CastFormat.mp4)));
    r.headers.set('range', 'bytes=3-5');
    final x = await r.close();
    expect((x.statusCode, await utf8.decodeStream(x), x.headers.value('content-range')), (206, '345', 'bytes 3-5/10'));
    c.close();
    await s.close();
    f.deleteSync();
  });

  test('formats by the first bytes; home addresses', () {
    expect(CastServer.formatIn(ascii.encode('\n#EXTM3U\n')), CastFormat.hls);
    expect(CastServer.formatIn([0x1A, 0x45, 0xDF, 0xA3, 0, 0, 0, 0, 0]), CastFormat.mkv);
    expect(CastServer.formatIn(ascii.encode('nothing at all')), null);
    expect([CastFinder.isHome('192.168.0.3'), CastFinder.isHome('172.20.1.1'), CastFinder.isHome('8.8.8.8')], [true, true, false]);
  });

  test('Chromecast frames there and back', () {
    final text = '{"x":"${'я' * 200}"}';
    final f = CastFrame.encode('a', 'b', 'ns', text);
    expect(ByteData.sublistView(f).getUint32(0), f.length - 4);
    expect(CastFrame.decode(Uint8List.sublistView(f, 4)), ('a', 'ns', text));
  });

  test('a Chromecast: launched, loaded, jumped, stopped', () async {
    final dir = Directory.systemTemp.createTempSync('cast');
    final made = await Process.run('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-keyout', '${dir.path}/k', '-out', '${dir.path}/c', '-days', '2', '-subj', '/CN=x']);
    if (made.exitCode != 0) return markTestSkipped('no openssl');
    final heard = <String, Map>{};
    final cc = await SecureServerSocket.bind('127.0.0.1', 0, SecurityContext()..useCertificateChain('${dir.path}/c')..usePrivateKey('${dir.path}/k'));
    cc.listen((s) {
      var all = <int>[];
      s.listen((b) {
        all.addAll(b);
        while (all.length >= 4) {
          final n = ByteData.sublistView(Uint8List.fromList(all)).getUint32(0);
          if (all.length < n + 4) return;
          final (_, ns, text) = CastFrame.decode(Uint8List.fromList(all.sublist(4, 4 + n)));
          all = all.sublist(4 + n);
          final m = jsonDecode(text) as Map;
          heard['${m['type']}'] = m;
          void say(Map<String, Object?> x) => s.add(CastFrame.encode('app', 'vzor-0', ns, jsonEncode({...x, 'requestId': m['requestId']})));
          if (ns.endsWith('receiver')) {
            say({'type': 'RECEIVER_STATUS', 'status': {'volume': {'level': 0.5}, 'applications': [{'appId': 'CC1AD845', 'transportId': 'app', 'sessionId': 's1'}]}});
          } else if (ns.endsWith('media')) {
            say({'type': 'MEDIA_STATUS', 'status': [{'mediaSessionId': 7, 'playerState': 'PLAYING', 'currentTime': 33.5, 'media': {'duration': 100}}]});
          }
        }
      }, onError: (Object _) {});
    });
    final own = InternetAddress('127.0.0.1');
    final cast = await Cast.start(CastDevice(name: 'cc', address: own, own: own, port: cc.port), CastFilm(url: 'http://127.0.0.1:${app.port}/film.m3u8', title: 'x'), const Duration(seconds: 30));
    expect(heard['LOAD']!['currentTime'], 30);
    expect((heard['LOAD']!['media'] as Map)['contentType'], 'application/x-mpegurl');
    await cast.seek(const Duration(seconds: 50));
    expect((heard['SEEK']!['mediaSessionId'], heard['SEEK']!['currentTime']), (7, 50));
    expect((cast.playing, cast.volume, cast.duration.inSeconds), (true, 0.5, 100));
    await cast.stop();
    expect(heard['STOP']!['sessionId'], 's1');
    await cc.close();
    dir.deleteSync(recursive: true);
  });
}
