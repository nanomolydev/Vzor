import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/models.dart';
import 'package:vzor/core/streams.dart';
import 'package:vzor/core/torrents.dart';

MediaDetail _detail() => MediaDetail(
      title: 'A', year: '2020', poster: '', country: '', genre: '', director: '', actors: '', quality: '', imdb: '', kp: '',
      summary: '', related: const [],
      players: [PlayerTab(name: 'CCDN', source: 'collapse', url: 'http://127.0.0.1:1/embed/movie/1')],
    );

void main() {
  test('no player answers: a film still has TORRENT, first', () async {
    Torrents.supportedInTest = true;
    final c = await StreamResolver.load(_detail(), film: true);
    expect(c.movie!.id, '0-1');
    expect(c.movie!.sources.first.provider, Provider.torrent);
    expect(c.movie!.sources.where((s) => s.provider == Provider.collaps).single.failed, isTrue);
  });

  test('no player answers: a series says so', () async {
    await expectLater(StreamResolver.load(_detail()), throwsA(isA<SiteError>()));
  });
}
