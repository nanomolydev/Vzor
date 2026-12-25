import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/aninet.dart';
import 'package:vzor/core/library.dart';
import 'package:vzor/core/models.dart';

AninetTitle t(String name, {int year = 0, int kind = 1, WatchStatus status = WatchStatus.completed, int rating = 0, int episodes = 12}) =>
    AninetTitle(name: name, year: year, kind: kind, status: status, rating: rating, episodes: episodes);

MediaItem card(String title, String year, {bool series = true, String genre = 'аниме, фэнтези'}) =>
    MediaItem(url: '$title$year', title: title, year: year, genre: genre, info: series ? '1 сезон 1-12 серия' : '');

void main() {
  test('the show and the season in a name', () {
    ({String base, int? season}) s(String n) => t(n).show;
    expect(s('Монолог фармацевта 2'), (base: 'Монолог фармацевта', season: 2));
    expect(s('Дандадан'), (base: 'Дандадан', season: 1));
    expect(s('Добро пожаловать в класс превосходства 4: Второй год'), (base: 'Добро пожаловать в класс превосходства', season: 4));
    expect(s('Атака титанов: Финал. Часть 2'), (base: 'Атака титанов', season: null));
    expect(s('Наруто (ТВ-2)'), (base: 'Наруто', season: 2));
    expect(s('Охотник х Охотник (2011)'), (base: 'Охотник х Охотник', season: 1));
    expect(s('Моб Психо 100'), (base: 'Моб Психо 100', season: 1));
    expect(s('Re:Zero. Жизнь с нуля в альтернативном мире 3'), (base: 'Re:Zero. Жизнь с нуля в альтернативном мире', season: 3));
  });

  test('a link to a profile', () {
    expect(AninetImport.idIn('https://web.aninet.app/profile/123'), 123);
    expect(AninetImport.idIn('https://web.aninet.app/#/myAnimeList/77'), 77);
    expect(AninetImport.idIn('ник123'), isNull);
  });

  test('the right card', () {
    final titans = card('Атака титанов', '2013'), live = card('Атака титанов', '2015', series: false, genre: 'фантастика, боевик');
    expect(AninetImport.pick(t('Атака титанов 3', year: 2018), [live, titans]), titans);
    expect(AninetImport.pick(t('Атака титанов: Финал', year: 2020), [live, titans]), titans);
    final film = card('Форма голоса', '2016', series: false);
    expect(AninetImport.pick(t('Форма голоса', year: 2016, kind: 2), [film]), film);
    expect(AninetImport.pick(t('Форма голоса', year: 1999, kind: 2), [film]), isNull);
    expect(AninetImport.pick(t('Клеймор', year: 2007), [card('Клеймор', '2021')]), isNull);
    final zero = card('Врата Штейна: Ноль', '2018');
    expect(AninetImport.pick(t('Врата Штейна 0', year: 2018), [card('Врата Штейна', '2011'), zero]), zero);
    final storm = card('Триган - Буря в Пустыне', '2010', series: false);
    expect(AninetImport.pick(t('Триган: Переполох в пустошах', year: 2010, kind: 2), [card('Триган', '1998'), storm]), storm);
    // A film of a show is not the show.
    expect(AninetImport.pick(t('Атака титанов: Хроники', year: 2020, kind: 2), [titans]), isNull);
  });

  test('seasons of one show come together', () {
    final m = AninetMatch(card('Атака титанов', '2013'))..titles.addAll([t('Атака титанов', rating: 10), t('Атака титанов 2', rating: 7)]);
    expect((m.status, m.stars), (WatchStatus.completed, 9));
    m.titles.add(t('Атака титанов 3', status: WatchStatus.planned));
    expect(m.status, WatchStatus.watching);
  });

  test('episodes seen', () {
    final all = [for (final s in [1, 2]) for (var i = 1; i <= 12; i++) Episode(season: s, number: '$i', title: '', sources: const [])];
    expect(AninetImport.seen({'seasons': [2], 'episodes': 12}, all).map((e) => e.season).toSet(), {2});
    expect(AninetImport.seen({'seasons': [1], 'episodes': 24}, all).length, 24);
    expect(AninetImport.seen({'seasons': [], 'episodes': 12}, all), isEmpty);
  });
}
