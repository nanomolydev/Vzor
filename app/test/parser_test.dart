import 'dart:typed_data';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/models.dart';
import 'package:vzor/core/parser.dart';
import 'package:vzor/core/streams.dart';

String fx(String name) => File('${Platform.environment['KG_FIXTURES'] ?? '../fixtures'}/$name').readAsStringSync();

void main() {
  test('home', () {
    final p = SiteParser.parse(fx('home.html'), 'https://kinogo-films.vip/');
    print('home cards=${p.cards.length} carousel=${p.carousel.length} next=${p.next}');
    print('  ${p.cards.first.title} | ${p.cards.first.year} | ${p.cards.first.poster}');
    expect(p.cards, isNotEmpty);
  });

  test('search', () {
    final p = SiteParser.parse(fx('search.html'),
        'https://kinogo-films.vip/index.php?do=search&subaction=search&search_start=1&story=x');
    print('search cards=${p.cards.length} next=${p.next} first=${p.cards.firstOrNull?.title}');
    expect(p.cards, isNotEmpty);
  });

  test('movie detail', () {
    final p = SiteParser.parse(fx('movie.html'), 'https://kinogo-films.vip/89814-odisseja.html');
    final d = p.detail!;
    print('detail ${d.title} (${d.year}) kp=${d.kp} genre=${d.genre}');
    for (final pl in d.players) {
      print('  player ${pl.name} ${pl.source} ${pl.url}');
    }
    expect(d.collapsURL, isNotNull);
  });

  test('players without data-kinogo-source (Сваты)', () {
    const page = '<html><body><h1>Сваты (2008)</h1><div class="f-player tabs-box"><ul class="js-player-tabs player-tabs">'
        '<li data-src="https://polygamist.stravers.live/?token_movie=a&amp;token=b" data-provider="1" class="current">ACDN</li>'
        '<li data-src="https://player.shortener2.link/balancer-api/iframe?movie_id=1" data-provider="7">VEON</li>'
        '<li data-src="https://player.kinoton.cc/embed/x" data-provider="8">KINOGO</li>'
        '<li data-src="https://polygamist.stravers.live/t/?token_movie=a&amp;token=b" data-provider="6">Трейлер</li>'
        '</ul></div></body></html>';
    final d = SiteParser.parse(page, 'https://kinogo-films.vip/48296-svaty.html').detail!;
    expect(d.allohaURL, 'https://polygamist.stravers.live/?token_movie=a&token=b');
    expect(d.kinotonURL, 'https://player.kinoton.cc/embed/x');
    expect(d.veonURL, 'https://player.shortener2.link/balancer-api/iframe?movie_id=1');
    expect(d.collapsURL, isNull);
    expect(d.players.map((p) => p.source), ['aloha', 'veon', 'kinoton', 'trailer']);
  });

  test('veon file head', () {
    final b = BytesBuilder();
    void u32(int v) => b.add([(v >> 24) & 255, (v >> 16) & 255, (v >> 8) & 255, v & 255]);
    b.add('....ftypisom'.codeUnits);
    u32(0); b.add('mvhd'.codeUnits); u32(0); u32(0); u32(0); u32(1000); u32(3419000);
    // Sound track first (no picture), then video 720x404.
    for (final (w, h) in [(0, 0), (720, 404)]) {
      u32(0); b.add('tkhd'.codeUnits); u32(0);
      for (var i = 0; i < 5; i++) { u32(0); }
      for (var i = 0; i < 4; i++) { u32(0); }
      for (var i = 0; i < 9; i++) { u32(0); }
      u32(w << 16); u32(h << 16);
    }
    final v = VeonClient.parseHead(b.takeBytes());
    expect((v.width, v.height, v.seconds, v.quality), (720, 404, 3419, 480));
  });

  test('veon episodes', () {
    const body = '[{"id":1,"order":1,"season":{"id":9,"order":1},"m3u8MasterFilePath":null,"episodeVariants":['
        '{"duration":0,"filepath":"https://x/dead.mp4","previewImageFilepath":""},'
        '{"duration":3419,"filepath":"https://x/a.mp4","previewImageFilepath":"https://x/p.jpg"}]},'
        '{"id":2,"order":2,"season":{"id":9,"order":1},"episodeVariants":[]},'
        '{"id":3,"order":1,"season":{"id":10,"order":2},"episodeVariants":[{"duration":100,"filepath":"https://x/b.mp4"}]}]';
    final eps = VeonClient.parse(body, 'https://player.shortener2.link/balancer-api/iframe?movie_id=1');
    expect(eps.map((e) => e.id), ['1-1', '2-1']);
    expect(eps.first.sources.first.files, ['https://x/a.mp4', 'https://x/dead.mp4']);
    expect(eps.first.duration, 3419);
    expect(eps.first.poster, 'https://x/p.jpg');
    final movie = VeonClient.parse('[{"order":1,"season":null,"episodeVariants":[{"duration":5,"filepath":"https://x/m.mp4"}]}]', '');
    expect(movie.single.isMovie, isTrue);
  });

  test('a title page saved and read back is the same', () {
    final d = MediaDetail(
      title: 'Менталист', year: '2008', poster: 'https://x/p.webp', country: 'США', genre: 'драма',
      director: 'Б. Хеллер', actors: 'С. Бейкер', quality: 'HD', imdb: '8.1', kp: '8.4', summary: 'Текст.',
      players: [PlayerTab(name: 'Плеер 1', source: 'collapse', url: 'https://p/1')],
      related: [MediaItem(url: 'https://k/2.html', title: 'Касл', year: '2009', poster: 'https://x/2.jpg')],
      thumbPoster: 'https://x/t.jpg',
      directors: const [Person('Б. Хеллер', '/xfsearch/director/x/')],
      cast: const [Person('С. Бейкер', '/xfsearch/actors/y/')],
    );
    final back = MediaDetail.fromJson(jsonDecode(jsonEncode(d.toJson())) as Map<String, dynamic>);
    expect(jsonEncode(back.toJson()), jsonEncode(d.toJson()));
    expect(back.players.length, d.players.length);
    expect(back.related.length, d.related.length);
    expect(back.cast.length, d.cast.length);
  });

  test('series detail', () {
    final d = SiteParser.parse(fx('t_series.html'), 'https://kinogo-films.vip/43440-mentalist.html').detail!;
    print('series ${d.title} players=${d.players.map((e) => e.source).join(',')}');
    expect(d.age, 18); // the page says "Возраст: 18+"
  });

  test('collaps series', () {
    final eps = CollapsClient.parse(fx('collaps.html'), 'https://api.datavex.ws/embed/x');
    print('collaps episodes=${eps.length} first=${eps.first.id} hls=${eps.first.sources.first.hls?.substring(0, 60)}');
    print('  dash=${eps.first.sources.first.dash != null} audio=${eps.first.sources.first.audioNames}');
    expect(eps, isNotEmpty);
  });

  test('collaps movie', () {
    final eps = CollapsClient.parse(fx('collaps_movie.html'), 'https://api.datavex.ws/embed/movie/1');
    final s = eps.first.sources.first;
    print('collaps movie ${eps.length} movie=${eps.first.isMovie} dash=${s.dash != null} audio=${s.audioNames}');
    expect(eps.first.isMovie, isTrue);
  });

  test('kinoton', () {
    final eps = KinotonClient.parseHtml(fx('kinoton.html'), 'https://player.kinoton.cc/embed/x');
    final s = eps.first.sources.first;
    print('kinoton eps=${eps.length} movie=${eps.first.isMovie} dubs=${s.dubs.map((d) => d.name).take(3)} '
        'heights=${s.dubs.first.variants.map((v) => v.height)}');
    expect(eps, isNotEmpty);
  });
}
