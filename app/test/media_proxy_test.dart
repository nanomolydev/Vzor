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
}
