import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinogo/core/parser.dart';
import 'package:kinogo/core/streams.dart';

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

  test('series detail', () {
    final d = SiteParser.parse(fx('t_series.html'), 'https://kinogo-films.vip/43440-mentalist.html').detail!;
    print('series ${d.title} players=${d.players.map((e) => e.source).join(',')}');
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
