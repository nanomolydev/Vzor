import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/torrents.dart';

void main() {
  test('a slow line gets a film it keeps up with first', () {
    TorrentRelease r(String t, int gb10, int q) =>
        TorrentRelease.fromJson({'magnet': 'magnet:?xt=urn:btih:$t', 'title': t, 'size': gb10 * 100000000, 'quality': q, 'sid': 1});
    final all = [r('big', 94, 1080), r('mid', 22, 720), r('small', 14, 480)];
    List<String> at(int line) => [for (final x in TorrentAuto.lightFirst(all, line)) x.title];
    expect(at(3000000), ['mid', 'small', 'big']);
    expect(at(2000000), ['small', 'big', 'mid']);
    expect(at(500000), ['small', 'mid', 'big']);
  });
}
