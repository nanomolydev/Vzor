import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/models.dart';
import 'package:vzor/core/pictures.dart';

void main() {
  Map<String, dynamic> t(String id, int y, String q) => {'id': id, 'y': y, 'qid': q, 'i': {'imageUrl': 'https://m.media-amazon.com/images/M/a._V1_.jpg'}};

  test('the film of the year is picked, not the first one found', () {
    final scary = [t('tt32093575', 2026, 'movie'), t('tt0175142', 2000, 'movie'), t('tt0257106', 2001, 'movie')];
    expect(Pictures.pick(scary, '2000')?.id, 'tt0175142');
    expect(Pictures.pick(scary, '2002')?.id, 'tt0257106');
    expect(Pictures.pick(scary, '1990'), null);
  });

  test('a series listed by its seasons is the first series', () {
    final bears = [t('tt10474606', 2020, 'tvMovie'), t('tt4839610', 2014, 'tvSeries')];
    expect(Pictures.pick(bears, '1-4 сезон')?.id, 'tt4839610');
    expect(Pictures.pick(bears, ''), null);
    expect(Pictures.pick([{'id': 'nm0001', 'l': 'a person'}], '2000'), null);
  });

  test('links', () {
    expect(Pictures.sized('https://m.media-amazon.com/images/M/a._V1_.jpg', 500), 'https://m.media-amazon.com/images/M/a._V1_UX500_.jpg');
    final y = Pictures.trailer([PlayerTab(name: 'Трейлер', source: 'trailer', url: 'https://www.youtube.com/embed/2nooGR8ZxWY')]);
    expect(y.first.full, 'https://i.ytimg.com/vi/2nooGR8ZxWY/maxres1.jpg');
    expect(Pictures.spread([for (var i = 0; i < 40; i++) i], 4), [0, 10, 20, 30]);
  });
}
