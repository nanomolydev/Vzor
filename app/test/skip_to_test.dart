import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/media_proxy.dart';

void main() {
  const list = '#EXTM3U\n#EXT-X-TARGETDURATION:7\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXT-X-MEDIA-SEQUENCE:1\n'
      '#EXT-X-MAP:URI="init.mp4"\n#EXTINF:4.000,\nseg-1.m4s\n#EXTINF:4.000,\nseg-2.m4s\n'
      '#EXTINF:4.000,\nseg-3.m4s\n#EXTINF:6.620,\nseg-4.m4s\n#EXT-X-ENDLIST\n';

  test('starts at the piece holding the second, the rest stands in as one entry', () {
    final out = MediaProxy.skipTo(list, const Duration(milliseconds: 9500));
    expect(out, contains('#EXT-X-MAP:URI="init.mp4"\n#EXTINF:8.000,\n${MediaProxy.gapName}\n#EXTINF:4.000,\nseg-3.m4s'));
    expect(out, isNot(contains('seg-1.m4s')));
    expect(out, isNot(contains('seg-2.m4s')));
    expect(out.trim().endsWith('#EXT-X-ENDLIST'), isTrue);
  });

  test('a start in the first piece leaves the list as it is', () {
    expect(MediaProxy.skipTo(list, const Duration(seconds: 2)), list);
  });

  test('a start past the end keeps the last piece', () {
    final out = MediaProxy.skipTo(list, const Duration(seconds: 100));
    expect(out, contains('#EXTINF:12.000,\n${MediaProxy.gapName}\n#EXTINF:6.620,\nseg-4.m4s'));
  });
}
