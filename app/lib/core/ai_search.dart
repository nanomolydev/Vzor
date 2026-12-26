import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'ai_memory.dart';
import 'diag.dart';
import 'library.dart';
import 'models.dart';
import 'net.dart';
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

  bool get similar => liked.isNotEmpty;

  static const _providers = {
    'pollinations': ('https://text.pollinations.ai/openai', 'openai'),
    'groq': ('https://api.groq.com/openai/v1/chat/completions', 'llama-3.3-70b-versatile'),
    'gemini': ('https://generativelanguage.googleapis.com/v1beta/openai/chat/completions', 'models/gemini-3.5-flash-lite'),
    'openai': ('https://api.openai.com/v1/chat/completions', 'gpt-4o-mini'),
  };

  static const _system = 'You are a film expert who identifies films, series, cartoons and anime from vague descriptions '
      'written in Russian, and recommends titles. Only real, existing titles. '
      'IMPORTANT: include only films where the described element is a CENTRAL theme, main character or key plot point, '
      'not films where it appears briefly, as background or as a minor detail. '
      'Use only Latin or Cyrillic characters in titles, never mix scripts. '
      'The "orig" field must be the original release title in English (or transliterated). '
      'Answer ONLY with JSON: {"films":[{"orig":"original title in English","ru":"official Russian release title","year":1998,'
      '"why":"по-русски, до 12 слов, почему именно этот"}]}. Always give 12 different titles, the most likely first.';

  /// Whether the description mentions anime/cartoon/manhwa explicitly.
  static bool _isAnime(String s) => RegExp(r'аниме|манга|манхва|мультик|мультфильм|anime|manga', caseSensitive: false).hasMatch(s);

  @visibleForTesting
  String question() => [
        if (similar)
          'The person liked: ${liked.join('; ')}. Recommend 12 titles alike in mood, plot and genre, well rated, none of the listed.'
        else ...[
          if (_isAnime(wish)) 'The viewer is looking for a specific ANIME (Japanese animated series or film). Identify it precisely.',
          'What film/series is it? The viewer describes it in Russian: $wish',
        ],
        if (_named.isNotEmpty) 'Already named and WRONG, never repeat: ${_named.join('; ')}.',
        for (final n in _notes) 'The person adds: $n',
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
      await Future.wait([for (final f in batch) _find(f)]);
      for (final f in batch) {
        final m = f.item;
        if (m == null) {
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

    // Fetch community hints from vector DB (fire in parallel, ignore failures).
    final (:good, :bad) = await AiMemory.similar(question())
        .catchError((_) => (good: <AiHint>[], bad: <AiHint>[]));
    final goodLine = good.isEmpty ? '' :
        '\nCommunity data: users with similar requests chose these films - prioritise if they fit: '
        '${good.map((h) => '${h.filmRu}${h.filmYear != null ? " (${h.filmYear})" : ""}').join(', ')}.';
    final badLine = bad.isEmpty ? '' :
        '\nCommunity data: users found these WRONG for similar requests - avoid suggesting: '
        '${bad.map((h) => h.filmRu).join(', ')}.';
    final hintLine = goodLine + badLine;

    final body = <String, Object?>{
      'model': model,
      'messages': [
        {'role': 'system', 'content': _system + hintLine},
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
      throw AiBusy((s ?? 45) + 1);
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
    Diag.log('ai', 'named', {'similar': similar, 'films': [for (final f in films) '${f.orig}|${f.ru}|${f.year}']});
    return films;
  }

  /// The titles in the network's answer; an answer cut short gives those that came whole.
  @visibleForTesting
  static List<AiFilm> parse(String body) {
    String text;
    try {
      text = '${(((jsonDecode(body) as Map)['choices'] as List).first as Map)['message']['content']}';
    } catch (_) {
      return [];
    }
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
    if (real != null) f.ru = real;
    // Keep all fetched cards for a final soft-match pass.
    final allCards = <MediaItem>[];
    for (final n in names) {
      try {
        final cards = (await SiteClient.shared.search(n, 1)).cards;
        allCards.addAll(cards);
        f.item = pick(cards, names, f.year);
        if (f.item != null) return;
      } catch (e) {
        Diag.log('ai', 'site-failed', {'name': n, 'error': '$e'});
      }
    }
    // Last resort: search with the longest Russian word (useful for anime with translated names).
    if (f.item == null && f.ru.isNotEmpty) {
      final key = _words(_bare(f.ru)).fold('', (a, b) => b.length > a.length ? b : a);
      if (key.length >= 4 && !names.any((n) => _bare(n) == key)) {
        try {
          final cards = (await SiteClient.shared.search(key, 1)).cards;
          allCards.addAll(cards);
          f.item = pick(cards, names, f.year);
        } catch (_) {}
      }
    }
    // Final soft-match pass over everything we fetched.
    if (f.item == null && allCards.isNotEmpty) {
      f.item = pick(allCards, names, f.year);
    }
  }

  static String _bare(String s) => s.toLowerCase().replaceAll('ё', 'е').replaceAll(RegExp(r'[^a-zа-я0-9]+'), ' ').trim();

  /// Words longer than 3 chars from a bare string.
  static Set<String> _words(String bare) => bare.split(' ').where((w) => w.length > 3).toSet();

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
    // Soft match: most significant words from any name appear in the card title + year close.
    final wantWords = {for (final w in want) ..._words(w)};
    if (wantWords.length >= 2) {
      for (final m in cards) {
        final t = _bare(m.title);
        final tWords = _words(t);
        final common = wantWords.intersection(tWords);
        if (common.length >= 2 && (off(m) ?? 9) <= 2) return m;
      }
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
