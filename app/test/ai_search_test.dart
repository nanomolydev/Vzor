import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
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
}
