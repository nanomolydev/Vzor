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

  test('trimToStart: drops segments before start, keeps map, updates sequence', () {
    const playlist = '#EXTM3U\n'
        '#EXT-X-TARGETDURATION:4\n'
        '#EXT-X-PLAYLIST-TYPE:VOD\n'
        '#EXT-X-MEDIA-SEQUENCE:1\n'
        '#EXT-X-MAP:URI="init.mp4"\n'
        '#EXTINF:4.000,\nseg-1.m4s\n'
        '#EXTINF:4.000,\nseg-2.m4s\n'
        '#EXTINF:4.000,\nseg-3.m4s\n'
        '#EXTINF:4.000,\nseg-4.m4s\n'
        '#EXT-X-ENDLIST\n';
    // Start at 8 s: segments 1 and 2 cover 0-8, so segment 3 is first needed.
    final out = MediaProxy.trimToStart(playlist, const Duration(seconds: 8));
    expect(out, isNot(contains('seg-1.m4s')));
    expect(out, isNot(contains('seg-2.m4s')));
    expect(out, contains('seg-3.m4s'));
    expect(out, contains('seg-4.m4s'));
    expect(out, contains('#EXT-X-MAP:URI="init.mp4"'));
    expect(out, contains('#EXT-X-MEDIA-SEQUENCE:3'));
    expect(out, contains('#EXT-X-ENDLIST'));
    // Start before any segment: return all.
    final all = MediaProxy.trimToStart(playlist, Duration.zero);
    expect(all, equals(playlist));
    // Start mid-first segment: keep all.
    final first = MediaProxy.trimToStart(playlist, const Duration(seconds: 1));
    expect(first, contains('seg-1.m4s'));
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
}
