import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/media_proxy.dart';

void main() {
  test('playlist links come back through the app, failover copies go', () {
    const master = '#EXTM3U\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio0",NAME="rus0",URI="https://a.cdn/x/index-a1.m3u8?t=1"\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="failover-audio-0",NAME="rus0",URI="https://b.cdn/x/index-a1.m3u8?t=1"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1280x720,AUDIO="audio0"\n'
        'https://a.cdn/x/index-v1.m3u8?t=1\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1,RESOLUTION=1280x720,AUDIO="failover-audio-0"\n'
        'https://b.cdn/x/index-v1.m3u8?t=1\n';
    final out = MediaProxy.rewrite(master, Uri.parse('https://a.cdn/x/master.m3u8'), (u) => 'P[$u]');
    expect(out, isNot(contains('b.cdn')));
    expect(out, contains('URI="P[https://a.cdn/x/index-a1.m3u8?t=1]"'));
    expect(out, contains('\nP[https://a.cdn/x/index-v1.m3u8?t=1]\n'));
    final media = MediaProxy.rewrite('#EXTM3U\n#EXTINF:10,\nseg-1-v1.ts?a=1\n', Uri.parse('https://a.cdn/x/index-v1.m3u8?t=1'), (u) => 'P[$u]');
    expect(media, contains('P[https://a.cdn/x/seg-1-v1.ts?a=1]'));
  });

  test('ahead: the lists a master names, then the first two pieces of a list', () {
    const master = '#EXTM3U\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio0",NAME="a1",URI="index-a1.m3u8"\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="failover",NAME="a1",URI="https://b.cdn/index-a1.m3u8"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1,AUDIO="audio0"\nindex-v1.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1,AUDIO="failover"\nhttps://b.cdn/index-v1.m3u8\n';
    expect(MediaProxy.ahead(master, Uri.parse('https://a.cdn/x/master.m3u8')),
        ['https://a.cdn/x/index-a1.m3u8', 'https://a.cdn/x/index-v1.m3u8']);
    const media = '#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n#EXTINF:4,\nseg-1.ts\n#EXTINF:4,\nseg-2.ts\n#EXTINF:4,\nseg-3.ts\n';
    expect(MediaProxy.ahead(media, Uri.parse('https://a.cdn/x/index-v1.m3u8')),
        ['https://a.cdn/x/init.mp4', 'https://a.cdn/x/seg-1.ts', 'https://a.cdn/x/seg-2.ts']);
  });

  test('rewriteDash: full links become paths through the app, templates and &amp; kept', () {
    const mpd = r'<MPD><BaseURL>https://c.cdn/v/</BaseURL>'
        r'<SegmentTemplate initialization="https://c.cdn/v/init-$RepresentationID$.mp4?t=1&amp;e=2" '
        r'media="seg-$Number$.m4s"/></MPD>';
    final out = MediaProxy.rewriteDash(mpd, (u) => 'P[$u]');
    expect(out, r'<MPD><BaseURL>P[https://c.cdn/v/]</BaseURL>'
        r'<SegmentTemplate initialization="P[https://c.cdn/v/init-$RepresentationID$.mp4?t=1&amp;e=2]" '
        r'media="seg-$Number$.m4s"/></MPD>');
  });
  test('mirrorsIn: CCDN servers that hold the same path (two BaseURLs, failover copies)', () {
    const mpd = '<MPD><BaseURL>https://a.interkh.com/11_25/19/X/</BaseURL>'
        '<BaseURL>https://b.interkh.com/11_25/19/X/</BaseURL><Period/></MPD>';
    final m = MediaProxy.mirrorsIn(mpd);
    expect(m['https://a.interkh.com'], {'https://b.interkh.com'});
    expect(m['https://b.interkh.com'], {'https://a.interkh.com'});
    const master = '#EXTM3U\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1,AUDIO="audio0"\nhttps://a.cdn/x/index-v1.m3u8?t=1\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=1,AUDIO="failover-audio-0"\nhttps://b.cdn/x/index-v1.m3u8?t=2\n';
    expect(MediaProxy.mirrorsIn(master)['https://a.cdn'], {'https://b.cdn'});
    // Different files on two servers are no mirrors.
    expect(MediaProxy.mirrorsIn('https://a.cdn/one.m3u8 https://b.cdn/two.m3u8'), isEmpty);
  });
  test('a quiet CCDN server: the film comes from its mirror, raced, not after 20 s', () async {
    final a = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final b = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final oa = 'http://127.0.0.1:${a.port}', ob = 'http://127.0.0.1:${b.port}';
    final mpd = '<MPD><BaseURL>$oa/v/</BaseURL><BaseURL>$ob/v/</BaseURL>'
        '<SegmentTemplate media="seg-\$Number\$.m4s"/></MPD>';
    a.listen((r) {
      if (r.uri.path.endsWith('.mpd')) {
        r.response.headers.contentType = ContentType('application', 'dash+xml');
        r.response.write(mpd);
        r.response.close();
      }
      // Pieces: never answered (the server that held the film up).
    });
    b.listen((r) {
      r.response.write('B:${r.uri.path}');
      r.response.close();
    });
    final address = await MediaProxy.shared.wrap('$oa/v/x.mpd', const {});
    final c = HttpClient();
    Future<String> get(String u) async => utf8.decodeStream(await (await c.getUrl(Uri.parse(u))).close());
    final rewritten = await get(address);
    final first = RegExp(r'<BaseURL>([^<]+)</BaseURL>').firstMatch(rewritten)!.group(1)!;
    final watch = Stopwatch()..start();
    expect(await get('${first}seg-1.m4s'), 'B:/v/seg-1.m4s');
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    // Ranked: the next piece straight from the mirror.
    watch.reset();
    expect(await get('${first}seg-2.m4s'), 'B:/v/seg-2.m4s');
    expect(watch.elapsed, lessThan(const Duration(seconds: 1)));
    c.close(force: true);
    await a.close(force: true);
    await b.close(force: true);
  }, timeout: const Timeout(Duration(seconds: 40)));

  test('a gzipped playlist is read as text (CCDN sends it so, asked for it plain)', () {
    const list = '#EXTM3U\n#EXT-X-STREAM-INF:RESOLUTION=1280x720\n720.m3u8\n';
    expect(MediaProxy.text(gzip.encode(utf8.encode(list))), list);
    expect(MediaProxy.text(utf8.encode(list)), list);
  });
}
