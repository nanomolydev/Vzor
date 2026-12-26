import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/models.dart';
import 'package:vzor/core/parser.dart';
import 'package:vzor/core/search.dart';

void main() {
  test('kind typed into the query', () {
    expect(SearchKind.fromQuery('аниме наруто'), (SearchKind.anime, 'наруто'));
    expect(SearchKind.fromQuery('атака титанов аниме'), (SearchKind.anime, 'атака титанов'));
    expect(SearchKind.fromQuery('Мультфильмы шрек'), (SearchKind.cartoon, 'шрек'));
    expect(SearchKind.fromQuery('аниме'), (null, 'аниме'));
    expect(SearchKind.fromQuery('другая жизнь'), (null, 'другая жизнь'));
  });

  test('kinds by genre and seasons', () {
    final anime = MediaItem(url: 'a', title: 'Наруто', genre: 'аниме, мультфильм, фэнтези', info: '1-5 сезон 1-220 серия');
    final cartoon = MediaItem(url: 'b', title: 'Шрек', genre: 'мультфильм, комедия');
    final series = MediaItem(url: 'c', title: 'Сваты', genre: 'комедия', info: '1-7 сезон');
    final film = MediaItem(url: 'd', title: 'Приятель', genre: 'драма');
    for (final (k, m) in [(SearchKind.anime, anime), (SearchKind.cartoon, cartoon), (SearchKind.series, series), (SearchKind.film, film)]) {
      expect(SearchKind.values.where((x) => x != SearchKind.all && x.matches(m)), [k], reason: m.title);
    }
  });

  test('near words', () {
    expect(SmartSearch.synonymVariants('Другая жизнь'), contains('иная жизнь'));
    expect(SmartSearch.synonymVariants('страшная тайна'), containsAll(['ужасная тайна', 'страшная секрет']));
    expect(SmartSearch.synonymVariants('матрица'), isEmpty);
  });

  test('kinopoisk votes on list cards', () {
    const page = '<div id="dle-content"><article class="short"><h2><a href="/1-x.html">Наруто <span>(2002)</span></a></h2>'
        '<div class="st-line"><span>КиноПоиск:</span> 7.8 (144177)</div></article></div>';
    final c = SiteParser.parse(page, 'https://kinogo-films.vip/anime/').cards.single;
    expect((c.kp, c.kpVotes), ('7.8', 144177));
  });

  test('people on a title page link to their pages', () {
    const page = '<div class="f-cols"><h1>Унесённые призраками <span>(2001)</span></h1>'
        '<div class="st-line"><span>Режиссер:</span> <span><a href="https://kinogo-films.vip/xfsearch/director/%D1%85%D0%B0%D1%8F%D0%BE/">Хаяо Миядзаки</a></span></div>'
        '<div class="st-line"><span>Актеры:</span> <span><a href="https://kinogo-films.vip/xfsearch/actors/%D1%80%D1%83%D0%BC%D0%B8/">Руми Хиираги</a>, '
        '<a href="/xfsearch/actors/%D0%BC%D0%B8%D1%8E">Мию Ирино</a></span></div></div>';
    final d = SiteParser.parse(page, 'https://kinogo-films.vip/930-unesennye-prizrakami.html').detail;
    expect(d, isNotNull);
    expect(d!.directors.map((p) => (p.name, p.path)), [('Хаяо Миядзаки', '/xfsearch/director/%D1%85%D0%B0%D1%8F%D0%BE/')]);
    expect(d.cast.map((p) => p.path), ['/xfsearch/actors/%D1%80%D1%83%D0%BC%D0%B8/', '/xfsearch/actors/%D0%BC%D0%B8%D1%8E/']);
  });

  test('two words are tried with a hyphen and with near words', () {
    expect(SmartSearch.nearVariants('девочка лисица'), containsAll(['девочка-лисица', 'девочка-лисичка', 'девочка лисичка']));
    expect(SmartSearch.nearVariants('матрица'), isEmpty);
  });
}
