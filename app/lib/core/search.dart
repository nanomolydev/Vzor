import 'package:flutter/foundation.dart';

import 'diag.dart';
import 'models.dart';
import 'site.dart';

/// What to look for, picked under the search field or typed into it ("аниме наруто").
enum SearchKind {
  all('Всё'),
  film('Фильмы'),
  series('Сериалы'),
  cartoon('Мультфильмы'),
  anime('Аниме');

  const SearchKind(this.title);
  final String title;

  /// By the card's genre and seasons: anime is also tagged "мультфильм" on the site, so each
  /// title lands in exactly one kind.
  bool matches(MediaItem m) {
    final g = m.genre.toLowerCase();
    final isAnime = g.contains('аниме');
    final isCartoon = !isAnime && g.contains('мульт');
    return switch (this) {
      SearchKind.all => true,
      SearchKind.anime => isAnime,
      SearchKind.cartoon => isCartoon,
      SearchKind.series => !isAnime && !isCartoon && m.isSeries,
      SearchKind.film => !isAnime && !isCartoon && !m.isSeries,
    };
  }

  static const _words = {
    'аниме': anime,
    'мультфильм': cartoon, 'мультфильмы': cartoon, 'мульт': cartoon, 'мульты': cartoon, 'мультик': cartoon, 'мультики': cartoon,
    'сериал': series, 'сериалы': series,
    'фильм': film, 'фильмы': film, 'кино': film,
  };

  /// A kind named as the first or last word of a query, and the query without it. A query that is
  /// only that word stays as it is.
  static (SearchKind?, String) fromQuery(String query) {
    final words = query.trim().split(RegExp(r'\s+'));
    if (words.length < 2) return (null, query.trim());
    for (final i in [0, words.length - 1]) {
      final k = _words[words[i].toLowerCase().replaceAll('ё', 'е')];
      if (k != null) return (k, ([...words]..removeAt(i)).join(' '));
    }
    return (null, query.trim());
  }
}

/// Search that forgives typing: the site matches whole words exactly ("плетенный муж" finds
/// nothing, "плетеный муж" finds the show), so when a query finds nothing the app tries fixed
/// versions of it, one after another, and keeps the first that finds something. Words with a
/// near meaning ("другая" and "иная") are searched too, and with a [kind] only those titles show.
class SmartSearch {
  SmartSearch(String typed, {SearchKind kind = SearchKind.all})
      : query = SearchKind.fromQuery(typed).$2,
        kind = SearchKind.fromQuery(typed).$1 ?? kind;
  final String query;
  final SearchKind kind;

  /// The version of the query that found the results, when it isn't the typed one.
  final corrected = ValueNotifier<String?>(null);
  String? _used;

  /// The next page of the site's results to read, and whether there is one.
  int _site = 1;
  bool _more = true;

  static const _maxTries = 14;

  /// At most this many site pages are read for one page here (a kind can leave a page empty).
  static const _pagesPerLoad = 4;

  Future<PageData> load(int n) async {
    if (n == 1) {
      _site = 1;
      _more = true;
      final v = await _pick();
      if (v == null) return PageData(cards: const [], carousel: const [], next: false);
      _used = v;
      final main = await _collect(v);
      // The same query with near words in it: their first results after the typed ones.
      final extra = <MediaItem>[];
      final near = {...nearVariants(v), ...synonymVariants(v).reversed}.where((s) => s != v).take(5);
      final found = await Future.wait([
        for (final s in near) SiteClient.shared.search(s, 1).then((r) => r.cards).catchError((_) => <MediaItem>[]),
      ]);
      for (final cards in found) {
        extra.addAll(cards.where(kind.matches));
      }
      final seen = main.cards.map((c) => c.url).toSet();
      final more = [for (final c in extra) if (seen.add(c.url)) c];
      if (more.isNotEmpty) Diag.log('search', 'synonyms', {'query': v, 'added': more.length});
      return PageData(cards: [...main.cards, ...more], carousel: const [], next: main.next);
    }
    final used = _used;
    if (used == null || !_more) return PageData(cards: const [], carousel: const [], next: false);
    return _collect(used);
  }

  /// The first version of the query the site finds anything for (any kind: a kind is picked from
  /// the results). Null when none does.
  Future<String?> _pick() async {
    var tries = 0;
    for (final v in [query.trim(), ...nearVariants(query), ...variants(query).skip(1)]) {
      final r = await SiteClient.shared.search(v, 1);
      if (r.cards.isNotEmpty) {
        if (v != query.trim()) {
          corrected.value = v;
          Diag.log('search', 'corrected', {'from': query, 'to': v});
        }
        return v;
      }
      if (++tries >= _maxTries) break;
    }
    return null;
  }

  /// The site's next pages for [v], kept to [kind], until some show up or the pages end.
  Future<PageData> _collect(String v) async {
    final out = <MediaItem>[];
    for (var i = 0; i < _pagesPerLoad && _more; i++) {
      final r = await SiteClient.shared.search(v, _site);
      _site++;
      _more = r.next;
      out.addAll(r.cards.where(kind.matches));
      if (out.isNotEmpty) break;
    }
    return PageData(cards: out, carousel: const [], next: _more);
  }

  static const _lat = "qwertyuiop[]asdfghjkl;'zxcvbnm,.`";
  static const _cyr = 'йцукенгшщзхъфывапролджэячсмитьбюё';

  /// The typed query first, then fixes: keyboard layout, doubled letters, ё, single words.
  @visibleForTesting
  static List<String> variants(String query) {
    final q = query.trim().replaceAll(RegExp(r'\s+'), ' ');
    final out = <String>[q];
    void add(String v) {
      v = v.trim();
      if (v.length >= 2 && !out.contains(v)) out.add(v);
    }

    // Typed with the English layout on: "gktntysq" → "плетеный".
    final letters = q.replaceAll(RegExp(r'[^A-Za-zА-Яа-яЁё]'), '');
    if (letters.isNotEmpty && RegExp(r'^[A-Za-z]+$').hasMatch(letters)) {
      add(String.fromCharCodes(q.toLowerCase().runes.map((c) {
        final i = _lat.indexOf(String.fromCharCode(c));
        return i < 0 ? c : _cyr.codeUnitAt(i);
      })));
    }
    final base = [...out];
    for (final b in base) {
      final lower = b.toLowerCase().replaceAll('ё', 'е');
      // Doubled letters, the usual slip: "плетенный" → "плетеный", "класный" stays.
      add(lower.replaceAllMapped(RegExp(r'([а-яa-z])\1', unicode: true), (m) => m.group(1)!));
      add(lower);
    }
    // Each word on its own, longest first (a wrong or extra word kills the whole query).
    final words = out.last.split(' ').where((w) => w.length >= 4).toList()..sort((a, b) => b.length.compareTo(a.length));
    if (words.length > 1) {
      for (final w in words.take(2)) {
        add(w);
      }
    }
    return out;
  }

  /// Words that mean nearly the same in titles, in matching forms ("другая" → "иная").
  static const _synonyms = [
    ['лисица', 'лисичка', 'лиса'], ['волчица', 'волк'], ['кошка', 'кот', 'котенок'], ['собака', 'пес', 'щенок'],
    ['другой', 'иной'], ['другая', 'иная'], ['другое', 'иное'], ['другие', 'иные'], ['другого', 'иного'], ['другую', 'иную'], ['другом', 'ином'],
    ['большой', 'огромный', 'великий'], ['большая', 'огромная', 'великая'], ['большое', 'огромное', 'великое'], ['большие', 'огромные', 'великие'],
    ['маленький', 'малый', 'крошечный'], ['маленькая', 'малая', 'крошечная'], ['маленькие', 'малые'],
    ['последний', 'крайний'], ['последняя', 'крайняя'], ['последние', 'крайние'],
    ['страшный', 'ужасный', 'жуткий'], ['страшная', 'ужасная', 'жуткая'], ['страшное', 'ужасное', 'жуткое'], ['страшные', 'ужасные', 'жуткие'],
    ['темный', 'мрачный'], ['темная', 'мрачная'], ['темное', 'мрачное'], ['темные', 'мрачные'],
    ['красивый', 'прекрасный'], ['красивая', 'прекрасная'], ['красивое', 'прекрасное'],
    ['быстрый', 'скорый'], ['быстрые', 'скорые'],
    ['тайный', 'секретный'], ['тайная', 'секретная'], ['тайное', 'секретное'],
    ['мальчик', 'парень', 'пацан'], ['девочка', 'девушка', 'девчонка'], ['мужчина', 'мужик'], ['женщина', 'баба'],
    ['друг', 'приятель', 'товарищ'], ['друзья', 'приятели', 'товарищи'], ['враг', 'противник'], ['враги', 'противники'],
    ['тайна', 'секрет', 'загадка'], ['тайны', 'секреты', 'загадки'],
    ['война', 'битва', 'сражение'], ['бой', 'схватка', 'битва'],
    ['месть', 'возмездие', 'расплата'], ['смерть', 'гибель'], ['побег', 'бегство'],
    ['история', 'рассказ', 'повесть'], ['легенда', 'сказание', 'предание'], ['сказка', 'история'],
    ['мир', 'вселенная', 'свет'], ['путь', 'дорога'], ['дом', 'жилище'],
    ['король', 'царь', 'правитель'], ['королева', 'царица'], ['убийца', 'киллер'],
    ['волшебник', 'маг', 'чародей'], ['ведьма', 'колдунья'], ['демон', 'дьявол', 'бес'], ['призрак', 'привидение', 'дух'],
    ['корабль', 'судно'], ['конец', 'финал'], ['начало', 'старт'], ['возвращение', 'возврат'],
    ['вор', 'грабитель'], ['воры', 'грабители'], ['доктор', 'врач'], ['полицейский', 'коп'], ['полицейские', 'копы'],
    ['ребенок', 'малыш', 'дитя'], ['дети', 'малыши'], ['отец', 'папа'], ['мать', 'мама'],
  ];

  static final Map<String, List<String>> _near = () {
    final m = <String, List<String>>{};
    for (final g in _synonyms) {
      for (final w in g) {
        (m[w] ??= []).addAll(g.where((x) => x != w));
      }
    }
    return m;
  }();

  /// A short query written the other way: the site finds a phrase only as its title has it
  /// ("девочка лисица" is "Девочка-лисичка" there).
  @visibleForTesting
  static List<String> nearVariants(String query) {
    final q = query.trim().toLowerCase().replaceAll('ё', 'е').replaceAll(RegExp(r'[\s-]+'), ' ');
    if (q.split(' ').length != 2) return const [];
    // The last word's near ones first: it names the subject.
    final all = [q, ...synonymVariants(q).reversed];
    return [
      for (final v in all.take(4)) ...[v.replaceAll(' ', '-'), v],
    ]..removeWhere((v) => v == query.trim());
  }

  /// The query with one word swapped for a near one, for each word that has some.
  @visibleForTesting
  static List<String> synonymVariants(String query) {
    final words = query.trim().toLowerCase().replaceAll('ё', 'е').split(RegExp(r'\s+'));
    final out = <String>[];
    for (var i = 0; i < words.length; i++) {
      for (final n in _near[words[i]] ?? const <String>[]) {
        final v = ([...words]..[i] = n).join(' ');
        if (!out.contains(v)) out.add(v);
      }
    }
    return out;
  }
}
