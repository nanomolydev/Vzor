import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/media_proxy.dart';

void main() {
  test('an fMP4 HLS list becomes an mpv EDL of its pieces with the init piece', () {
    const list = '#EXTM3U\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MAP:URI="http://127.0.0.1:1/m/k/aW5pdA==/init.mp4"\n'
        '#EXTINF:4.000,\nhttp://127.0.0.1:1/m/k/czE=/seg-1.m4s\n#EXTINF:6.620,\nhttp://127.0.0.1:1/m/k/czI=/seg-2.m4s\n#EXT-X-ENDLIST\n';
    final out = MediaProxy.edlOf(list)!;
    expect(out.split('\n'), [
      '# mpv EDL v0',
      '!mp4_dash,init=%40%http://127.0.0.1:1/m/k/aW5pdA==/init.mp4',
      '%37%http://127.0.0.1:1/m/k/czE=/seg-1.m4s,length=4.000',
      '%37%http://127.0.0.1:1/m/k/czI=/seg-2.m4s,length=6.620',
      '',
    ]);
  });

  test('a list without an init piece is left to HLS', () {
    expect(MediaProxy.edlOf('#EXTM3U\n#EXTINF:4,\na.ts\n'), isNull);
  });
}
