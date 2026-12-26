import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/ai_memory.dart';
import 'package:vzor/core/ai_search.dart';
import 'package:vzor/core/library.dart';
import 'package:vzor/core/models.dart';

MediaItem card(String title, String year) => MediaItem(url: 'u/$title/$year', title: title, year: year);

void main() {
  String answer(String content) => jsonEncode({'choices': [{'message': {'content': content}}]});

  test('the titles of an answer, those that came whole when it was cut', () {
    final f = AiSearch.parse(answer('{"films":[{"orig":"Up","ru":"Вверх","year":2009,"why":"шарики"},{"orig":"Big Fi'));
    expect(f.map((x) => (x.ru, x.orig, x.year)), [('Вверх', 'Up', 2009)]);
    expect(AiSearch.parse('oops'), isEmpty);
  });

  test('the card: the name and year agree, not a namesake of another year', () {
    final cards = [card('Вверх', '1995'), card('Вверх', '2009'), card('Вверх и вниз', '2009')];
    expect(AiSearch.pick(cards, ['Вверх', 'Up'], 2009)?.year, '2009');
    expect(AiSearch.pick([card('Вверх', '1995')], ['Вверх'], 2009), null);
    expect(AiSearch.pick([card('Мой маленький пони', '2010')], ['Вверх'], 2010), null);
  });

  test('the Russian name comes from a film in Wikidata, not from an album', () {
    final body = jsonEncode({'search': [
      {'label': 'Memento', 'description': 'album by Dead Can Dance'},
      {'label': 'сувенир', 'description': 'предмет'},
      {'label': 'Помни', 'description': 'фильм Кристофера Нолана'},
    ]});
    expect(AiSearch.russianIn(body, 2000), 'Помни');
  });

  test('a remark goes into the next question', () {
    final s = AiSearch.describe('старик и дом')..note('там был пёс')..note(' ');
    expect(s.question(), contains('там был пёс'));
    expect('The person adds'.allMatches(s.question()).length, 1);
  });

  test('liked: the best marks first, low ones never', () {
    LibraryEntry e(String t, int? stars) => LibraryEntry(
        media: card(t, '2000'), status: WatchStatus.completed, kind: MediaKind.of(card(t, '2000')), added: 0, updated: 0, stars: stars);
    expect(AiSearch.favourites([e('a', 7), e('b', 3), e('c', 10), e('d', null)]).map((x) => x.media.title), ['c', 'a', 'd']);
  });

  test('the request in English and the catalogue words, also of an answer cut short', () {
    final (en, words) = AiSearch.brief(answer('{"en":"Anime about a \\"fox\\" girl","words":["девочка-лисичка","лисица"],"films":[{"orig":"Up'));
    expect(en, 'anime about a "fox" girl');
    expect(words, ['девочка-лисичка', 'лисица']);
    expect(AiSearch.brief(answer('sorry')).$2, isEmpty);
  });

  test('a title made of the words, one with a word of them, a stranger', () {
    const words = ['девочка-лиса', 'лисица'];
    expect(AiSearch.overlap('Девочка-лисичка', words), 2);
    expect(AiSearch.overlap('Лисица и пёс', words), 1);
    expect(AiSearch.overlap('Реальный вымысел', ['реалити-шоу', 'вымысел']), 1);
    expect(AiSearch.overlap('Девочки не плачут', ['лисица']), 0);
    expect(AiSearch.overlap('Кошка', ['кофе']), 0);
  });

  test('what people chose goes first, what they turned down last', () {
    AiFilm f(String ru, int y) => AiFilm(ru: ru, orig: '', year: y, why: '');
    final out = AiSearch.order(
      [f('Инуяша', 2000), f('Сэнко', 2019)],
      const [AiHint(ru: 'Девочка-лисичка', orig: '', year: 2007, score: 3), AiHint(ru: 'Инуяша', orig: '', year: 2000, score: -2)],
      const [], [f('Лиса', 2010)],
    );
    expect(out.map((x) => x.ru), ['Девочка-лисичка', 'Сэнко', 'Лиса', 'Инуяша']);
  });

  test('a like name of the same year is not the film', () {
    expect(AiSearch.pick([card('Последний большой побег', '2009')], ['Большой побег из школы последний'], 2009), null);
  });

  test('asked for anime, only the liked anime counts; all of them when there is none', () {
    LibraryEntry e(String t, MediaKind k, int stars) =>
        LibraryEntry(media: card(t, '2000'), status: WatchStatus.completed, kind: k, added: 0, updated: 0, stars: stars);
    final all = [e('Коралина', MediaKind.cartoon, 9), e('Твоё имя', MediaKind.anime, 10), e('Дюна', MediaKind.movie, 8)];
    final s = AiSearch.like(all);
    expect(s.liked.map((x) => x.media.title), ['Твоё имя', 'Коралина', 'Дюна']);
    s.note('если аниме');
    expect(s.liked.map((x) => x.media.title), ['Твоё имя']);
    expect(s.question(), allOf(contains('1. Твоё имя (2000, аниме) 10/10'), isNot(contains('Коралина'))));
    expect((AiSearch.like([all.first])..note('аниме')).liked.length, 1);
  });

  test('what the network went by', () {
    final (taste, from) = AiSearch.basis(answer('{"mode":"taste","from":[3, 1, 3],"en":"x"}'));
    expect((taste, from.join(',')), (true, '3,1'));
    expect(AiSearch.basis(answer('{"mode":"find","from":[]}')).$1, false);
  });
}
