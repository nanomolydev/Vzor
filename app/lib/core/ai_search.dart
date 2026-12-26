import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'ai_memory.dart';
import 'diag.dart';
import 'library.dart';
import 'models.dart';
import 'net.dart';
import 'search.dart';
import 'settings.dart';
import 'site.dart';

/// A title the neural network named, and its card on the site (null: not there).
class AiFilm {
  AiFilm({required this.ru, required this.orig, required this.year, required this.why});
  String ru;
  final String orig;
  final int? year;
  final String why;
  MediaItem? item;

  /// Known to Wikidata, so not made up by the network.
  bool real = false;

  String get name => ru.isNotEmpty ? ru : orig;
}

/// The network answers a stranger once in 45 seconds: when to ask again.
class AiBusy implements Exception {
  AiBusy(this.seconds);
  final int seconds;
}

/// The chosen provider needs an API key that has not been set yet.
class AiNoKey implements Exception {
  const AiNoKey(this.provider);
  final String provider;
}

/// Finds titles by a vague description, or ones like those the viewer liked. One talk: what turned
/// out wrong is told with the next question. A dozen titles come with one answer, so "not it" shows
/// the next ones at once (the free network answers once in 45 s).
class AiSearch {
  AiSearch.describe(this.wish) : liked = const [], _skip = const {};
  AiSearch.like(this.liked, this._skip) : wish = '';

  final String wish;

  /// Titles the viewer liked ("Начало (2010)"), for "something alike".
  final List<String> liked;

  /// Pages not to offer (seen already).
  final Set<String> _skip;
  final _notes = <String>[];
  final _named = <String>[];
  final _seen = <String>{};
  final _queue = <AiFilm>[];

  /// Named by the network but not on the site.
  final absent = <String>[];

  /// The request in English and its numbers: what it is remembered by (see [AiMemory]).
  String _english = '';
  List<double>? _vec;
  final _learned = <AiFilm>{};

  bool get similar => liked.isNotEmpty;

  static const _providers = {
    'pollinations': ('https://text.pollinations.ai/openai', 'openai'),
    'groq': ('https://api.groq.com/openai/v1/chat/completions', 'llama-3.3-70b-versatile'),
    'gemini': ('https://generativelanguage.googleapis.com/v1beta/openai/chat/completions', 'models/gemini-3.5-flash-lite'),
    'openai': ('https://api.openai.com/v1/chat/completions', 'gpt-4o-mini'),
  };

  static const _system = 'You are a film expert who identifies films, series, cartoons and anime from vague descriptions '
      'written in Russian, and recommends titles. Only real, existing titles. '
      'The described element must be a CENTRAL theme, main character or key plot point, not a minor detail. '
      'Little-known, old and non-Japanese or non-Hollywood titles count as much as famous ones. '
      'Use only Latin or Cyrillic characters in titles. '
      'Answer ONLY with JSON: {"en":"the whole request as one short plain English phrase, 3 to 12 words, no titles of yours",'
      '"words":["2-5 short Russian phrases of 1-2 words, nominative, that may stand in the Russian title itself"],'
      '"films":[{"orig":"original title in English or transliterated","ru":"official Russian release title","year":1998,'
      '"why":"по-русски, до 12 слов, почему именно этот"}]}. '
      'Example of words for "про девочку лисицу": ["девочка-лисичка","девочка-лиса","лисичка","лисица"]; '
      '[] when the title can not be guessed from the description. Always give 12 different titles, the most likely first.';

  static final _drawn = RegExp('аниме|манга|манхва|мульт|anime|manga|cartoon', caseSensitive: false);

  /// Everything the person said, in order.
  String get _said => [wish, ..._notes].join(' ');

  @visibleForTesting
  String question() => [
        if (similar)
          'The person liked, best marks first: ${liked.join('; ')}. Recommend 12 titles alike in mood, plot and genre, well rated, none of the listed.'
        else
          'What film/series is it? The person describes it in Russian: $wish',
        if (_drawn.hasMatch(_said)) 'The person wants animation (anime or a cartoon of any country).',
        if (_named.isNotEmpty) 'Already named and WRONG, never repeat: ${_named.join('; ')}.',
        for (final n in _notes) 'The person adds: $n',
        if (_notes.isNotEmpty) 'When the last addition is plainly a new request, answer it alone.',
      ].join('\n');

  /// What the person adds ("старее", "там был пёс"): the titles in hand no longer fit it.
  void note(String text) {
    if (text.trim().isEmpty) return;
    _notes.add(text.trim());
    _queue.clear();
  }

  /// The next titles found on the site, up to [count]; empty when the network has no more.
  Future<List<AiFilm>> next(int count) async {
    final out = <AiFilm>[];
    for (var asked = 0; out.length < count;) {
      if (_queue.isEmpty) {
        // Asked twice at most for one press: then what there is.
        if (asked == 2 || (asked > 0 && out.length >= 2)) break;
        asked++;
        try {
          _queue.addAll(await _ask());
        } on AiBusy {
          if (out.isNotEmpty || absent.isNotEmpty && asked > 1) break;
          rethrow;
        }
        if (_queue.isEmpty) break;
      }
      final batch = _queue.take(4).toList();
      _queue.removeRange(0, batch.length);
      await Future.wait([for (final f in batch) if (f.item == null) _find(f)]);
      for (final f in batch) {
        final m = f.item;
        if (m == null) {
          // The network makes titles up: only real ones are named as missing.
          if (!f.real) continue;
          final label = f.year == null ? f.name : '${f.name} (${f.year})';
          // Skip garbled titles mixing writing systems (e.g. Latin+CJK).
          if (!RegExp(r'[\u3000-\u9fff\uff00-\uffef]').hasMatch(label)) absent.add(label);
        } else if (!_skip.contains(m.url) && _seen.add(m.url)) {
          out.add(f);
        }
      }
    }
    return out;
  }

  Future<List<AiFilm>> _ask() async {
    final prov = Settings.shared.aiProvider;
    final (url, defaultModel) = _providers[prov] ?? _providers['pollinations']!;
    final model = Settings.shared.aiModel.isNotEmpty ? Settings.shared.aiModel : defaultModel;
    final key = Settings.shared.aiKey;
    final isPollinations = prov == 'pollinations';
    if (!isPollinations && key.isEmpty) throw AiNoKey(prov);
    final headers = <String, String>{'Content-Type': 'application/json; charset=utf-8'};
    if (key.isNotEmpty) headers['Authorization'] = 'Bearer $key';

    final body = <String, Object?>{
      'model': model,
      'messages': [
        {'role': 'system', 'content': _system},
        {'role': 'user', 'content': question()},
      ],
      'response_format': {'type': 'json_object'},
    };
    if (isPollinations) body['reasoning'] = true;
    Settings.shared.countAiCall();
    final r = await Net.post(url,
        headers: headers,
        body: jsonEncode(body),
        timeout: const Duration(seconds: 40));
    if (r.status == 402 || r.status == 429 || r.status == 503) {
      final s = int.tryParse(RegExp(r'Retry after (\d+)').firstMatch(r.body)?.group(1) ?? '');
      Diag.log('ai', 'busy', {'status': r.status, 'seconds': s});
      // An overloaded server is free again in seconds, a limit is not.
      throw AiBusy(s != null ? s + 1 : r.status == 503 ? 8 : 46);
    }
    if (r.status == 400 || r.status == 401 || r.status == 403) {
      Diag.log('ai', 'no-key', {'status': r.status, 'prov': prov, 'hint': r.body.length > 100 ? r.body.substring(0, 100) : r.body});
      throw AiNoKey(prov);
    }
    if (r.status != 200) {
      Diag.log('ai', 'failed', {'status': r.status, 'body': r.body.length > 200 ? r.body.substring(0, 200) : r.body});
      throw Exception('HTTP ${r.status}');
    }
    final known = _named.toSet();
    final films = [
      for (final f in parse(r.body))
        if (known.add('${f.orig.isEmpty ? f.ru : f.orig} (${f.year ?? '?'})')) f
    ];
    _named
      ..clear()
      ..addAll(known);
    final (en, words) = brief(r.body);
    Diag.log('ai', 'named', {'similar': similar, 'en': en, 'words': words, 'films': [for (final f in films) '${f.orig}|${f.ru}|${f.year}']});
    _english = en.isEmpty ? '' : similar ? 'something similar to: $en' : en;
    _vec = null;
    final (hints, (sure, maybe)) = await (_remembered(), _byWords(similar ? const [] : words)).wait;
    return order(films, hints, sure, maybe);
  }

  Future<List<AiHint>> _remembered() async {
    if (_english.isEmpty) return const [];
    final vec = _vec = await AiMemory.embed(_english);
    if (vec == null) return const [];
    final hints = await AiMemory.near(vec);
    if (hints.isNotEmpty) Diag.log('ai_mem', 'near', {'q': _english, 'films': [for (final h in hints) '${h.ru}|${h.score}']});
    return hints;
  }

  /// What people chose for the same goes first, then titles made of the request's own words, then the
  /// network's; those turned down go to the end.
  @visibleForTesting
  static List<AiFilm> order(List<AiFilm> named, List<AiHint> hints, List<AiFilm> sure, List<AiFilm> maybe) {
    bool same(AiHint h, AiFilm f) =>
        (_bare(h.ru) == _bare(f.item?.title ?? f.ru) || h.orig.isNotEmpty && _bare(h.orig) == _bare(f.orig)) &&
        (h.year == null || f.year == null || (h.year! - f.year!).abs() <= 1);
    final chosen = [
      for (final h in hints)
        if (h.score > 0)
          named.where((f) => same(h, f)).firstOrNull ??
              AiFilm(ru: h.ru, orig: h.orig, year: h.year, why: 'Это выбирали те, кто искал похожее'),
    ];
    bool bad(AiFilm f) => hints.any((h) => h.score < 0 && same(h, f));
    final rest = [for (final f in [...sure, ...named, ...maybe]) if (!chosen.contains(f)) f];
    return [...chosen, ...rest.where((f) => !bad(f)), ...rest.where(bad)];
  }

  /// Titles of the catalogue itself by the words the network gave: it does not know every one there
  /// is. First those whose whole name is made of the words, then those with one of them.
  Future<(List<AiFilm>, List<AiFilm>)> _byWords(List<String> words) async {
    if (words.isEmpty) return (const <AiFilm>[], const <AiFilm>[]);
    final single = [for (final w in words) if (!w.contains(RegExp(r'[\s-]'))) w];
    final asked = {if (single.length > 1) '${single[0]}-${single[1]}', ...words}.take(6);
    final lists = await Future.wait([
      for (final w in asked)
        SiteClient.shared.search(w, 1).then((p) => p.cards).catchError((Object e) {
          Diag.log('ai', 'site-failed', {'name': w, 'error': '$e'});
          return <MediaItem>[];
        }),
    ]);
    final cards = {for (final l in lists) for (final m in l) m.url: m}.values;
    final drawn = _drawn.hasMatch(_said);
    final sure = <AiFilm>[], maybe = <AiFilm>[];
    for (final m in cards) {
      if (drawn && !SearchKind.anime.matches(m) && !SearchKind.cartoon.matches(m)) continue;
      final n = overlap(m.title, words);
      if (n == 0) continue;
      final f = AiFilm(ru: m.title, orig: '', year: int.tryParse(RegExp(r'(19|20)\d\d').firstMatch(m.year)?.group(0) ?? ''),
          why: 'Нашёл в каталоге по словам из описания')
        ..item = m;
      (n >= 2 ? sure : maybe).add(f);
    }
    Diag.log('ai', 'by-words', {'sure': [for (final f in sure) f.ru], 'maybe': maybe.length});
    return (sure.take(3).toList(), maybe.take(4).toList());
  }

  /// 2: [title] is made of [phrases]' words only, two at least; 1: has one of them; 0: none.
  @visibleForTesting
  static int overlap(String title, Iterable<String> phrases) {
    final have = {for (final p in phrases) ..._bare(p).split(' ')}..removeWhere((w) => w.length < 3);
    final own = _bare(title).split(' ').where((w) => w.length >= 3).toList();
    final hit = own.where((w) => have.any((h) => _akin(w, h))).length;
    return hit >= 2 && hit == own.length ? 2 : hit > 0 ? 1 : 0;
  }

  /// Forms of one word: "лисица", "лисичка", "лисы".
  static bool _akin(String a, String b) {
    if (a == b) return true;
    final short = a.length < b.length ? a.length : b.length;
    var same = 0;
    while (same < short && a[same] == b[same]) {
      same++;
    }
    return same >= 4 || same == 3 && short <= 4 && (a.length - b.length).abs() <= 1;
  }

  /// The viewer opened [f] among the answers.
  void chose(AiFilm f) => _teach([f], true);

  /// The viewer turned [shown] down; those opened are not counted.
  void refused(List<AiFilm> shown) => _teach(shown, false);

  void _teach(List<AiFilm> films, bool liked) {
    final vec = _vec;
    final fresh = [for (final f in films) if (_learned.add(f)) f];
    if (vec == null || fresh.isEmpty) return;
    AiMemory.learn(_english, vec, liked: liked, films: [
      for (final f in fresh) AiHint(ru: f.item?.title ?? f.name, orig: f.orig, year: f.year, score: 0),
    ]);
  }

  static String _content(String body) {
    try {
      return '${(((jsonDecode(body) as Map)['choices'] as List).first as Map)['message']['content']}';
    } catch (_) {
      return '';
    }
  }

  /// The request in English and the words to look for in the catalogue.
  @visibleForTesting
  static (String, List<String>) brief(String body) {
    final text = _content(body);
    Object? part(String name, String value) {
      try {
        return jsonDecode(RegExp('"$name"\\s*:\\s*($value)').firstMatch(text)!.group(1)!);
      } catch (_) {
        return null;
      }
    }

    final en = '${part('en', r'"(?:[^"\\]|\\.)*"') ?? ''}'.trim().toLowerCase();
    final words = part('words', r'\[[^\[\]]*\]');
    return (
      en.length > 200 ? en.substring(0, 200) : en,
      [if (words is List) for (final w in words) if ('$w'.trim().length >= 3) '$w'.trim()],
    );
  }

  /// The titles in the network's answer; an answer cut short gives those that came whole.
  @visibleForTesting
  static List<AiFilm> parse(String body) {
    final text = _content(body);
    final out = <AiFilm>[];
    for (final m in RegExp(r'\{[^{}]*\}').allMatches(text)) {
      try {
        final j = jsonDecode(m.group(0)!) as Map;
        final ru = '${j['ru'] ?? ''}'.trim(), orig = '${j['orig'] ?? ''}'.trim();
        if (ru.isEmpty && orig.isEmpty) continue;
        out.add(AiFilm(ru: ru, orig: orig, year: int.tryParse('${j['year']}'), why: '${j['why'] ?? ''}'.trim()));
      } catch (_) {}
    }
    return out;
  }

  /// The title's card on the site. The network is good at original names and invents Russian ones
  /// ("Трюмен: Пока до ума"): the Russian name is taken from Wikidata first.
  static Future<void> _find(AiFilm f) async {
    final real = await _russian(f);
    final names = {?real, if (f.ru.isNotEmpty) f.ru, if (f.orig.isNotEmpty) f.orig};
    if (real != null) {
      f
        ..ru = real
        ..real = true;
    }
    for (final n in names) {
      try {
        f.item = pick((await SiteClient.shared.search(n, 1)).cards, names, f.year);
        if (f.item != null) return;
      } catch (e) {
        Diag.log('ai', 'site-failed', {'name': n, 'error': '$e'});
      }
    }
  }

  static String _bare(String s) => s.toLowerCase().replaceAll('ё', 'е').replaceAll(RegExp(r'[^a-zа-я0-9]+'), ' ').trim();

  /// The card with one of [names] and the year [year] (a year off at most: releases differ);
  /// a name with something added ("Вверх (мультфильм)") only with the year.
  @visibleForTesting
  static MediaItem? pick(List<MediaItem> cards, Iterable<String> names, int? year) {
    final want = {for (final n in names) _bare(n)}..remove('');
    int? off(MediaItem m) {
      final y = int.tryParse(RegExp(r'(19|20)\d\d').firstMatch(m.year)?.group(0) ?? '');
      return y == null || year == null ? null : (y - year).abs();
    }

    final same = [for (final m in cards) if (want.contains(_bare(m.title))) m]
      ..sort((a, b) => (off(a) ?? 1).compareTo(off(b) ?? 1));
    // A series is dated by its latest season on some pages: any year does for the same name.
    for (final m in same) {
      if ((off(m) ?? 0) <= 1 || m.isSeries) return m;
    }
    for (final m in cards) {
      final t = _bare(m.title);
      if ((off(m) ?? 9) <= 1 && want.any((w) => t.startsWith('$w ') || t.endsWith(' $w'))) return m;
    }
    return null;
  }

  static final _kinds = RegExp('фильм|сериал|аниме|мульт|комеди|драма|триллер|film|movie|series|anime|manga|манга', caseSensitive: false);

  static Future<String?> _russian(AiFilm f) async {
    if (f.orig.isEmpty) return null;
    try {
      final r = await Net.get(
          Uri.https('www.wikidata.org', '/w/api.php', {
            'action': 'wbsearchentities', 'search': f.orig, 'language': 'en', 'uselang': 'ru', 'type': 'item', 'limit': '10', 'format': 'json',
          }).toString(),
          timeout: const Duration(seconds: 8));
      return russianIn(r.body, f.year);
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static String? russianIn(String body, int? year) {
    final found = ((jsonDecode(body) as Map)['search'] as List? ?? const []).whereType<Map>().where((x) =>
        _kinds.hasMatch('${x['description'] ?? ''}') && RegExp('[а-яё]', caseSensitive: false).hasMatch('${x['label'] ?? ''}'));
    final hit = found.where((x) => year != null && '${x['description']}'.contains('$year')).firstOrNull ?? found.firstOrNull;
    return hit == null ? null : '${hit['label']}'.replaceFirst(RegExp(r'\s*\([^)]*\)$'), '');
  }

  /// What the viewer liked, best marks first: 7 stars and up; without enough of those, what was
  /// watched to the end and not marked low.
  static List<LibraryEntry> favourites(Iterable<LibraryEntry> all) {
    final marked = [for (final e in all) if ((e.stars ?? 0) >= 7) e]..sort((a, b) => b.stars!.compareTo(a.stars!));
    final seen = [for (final e in all) if (e.status == WatchStatus.completed && (e.stars ?? 0) == 0) e]
      ..sort((a, b) => b.updated.compareTo(a.updated));
    return [...marked.take(20), if (marked.length < 8) ...seen.take(12 - marked.length)];
  }
}
