import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'diag.dart';
import 'library.dart';
import 'models.dart';
import 'net.dart';
import 'site.dart';

/// One title of someone's AniNet list. A season there is a title of its own.
class AninetTitle {
  AninetTitle({required this.name, this.original = '', this.year = 0, this.episodes = 0, this.kind = 1, required this.status, this.rating = 0});
  final String name, original;
  final int year, episodes, kind;
  final WatchStatus status;

  /// 1 to 10, 0: none.
  final int rating;

  bool get isFilm => kind == 2;

  /// A song's video: nothing to look for on a film site.
  bool get isClip => kind == 6;

  static AninetTitle? fromJson(Object? j, WatchStatus status) {
    if (j is! Map) return null;
    final ru = '${j['russianName'] ?? ''}'.trim(), en = '${j['name'] ?? ''}'.trim();
    if (ru.isEmpty && en.isEmpty) return null;
    int n(String k) => (j[k] as num?)?.toInt() ?? 0;
    return AninetTitle(
      name: ru.isEmpty ? en : ru,
      original: en,
      year: DateTime.tryParse('${j['date'] ?? ''}')?.year ?? 0,
      episodes: n('episodes') > 0 ? n('episodes') : n('currentEpisodes'),
      kind: n('kind'),
      status: status,
      rating: n('userRating').clamp(0, 10),
    );
  }

  static String norm(String s) => s
      .toLowerCase()
      .replaceAll('ё', 'е')
      .replaceAll(RegExp(r'[^a-zа-я0-9]+'), ' ')
      .trim();

  static final _number = RegExp(r'^(.*\S)\s+(\d{1,2})$');
  static final _mark = RegExp(r'[\s,.(\[]*(?:тв|tv)[\s-]?(\d{1,2})[)\]]*$|[\s,.(\[]*(\d{1,2})[\s-]?й?\s+сезон[)\]]*$', caseSensitive: false);

  /// "Добро пожаловать в класс 4: Второй год": the show "Добро пожаловать в класс", season 4. A name
  /// with a subtitle and no number ("Атака титанов: Финал") says no season: null.
  late final ({String base, int? season}) show = () {
    final colon = name.indexOf(': ');
    // "Охотник х Охотник (2011)": the year is not a part of the name.
    var base = (colon > 2 ? name.substring(0, colon) : name).replaceFirst(RegExp(r'\s*\((?:19|20)\d\d\)$'), '').trim();
    int? season = colon > 2 ? null : 1;
    final mark = _mark.firstMatch(base);
    if (mark != null) {
      season = int.parse(mark[1] ?? mark[2]!);
      base = base.substring(0, mark.start).trim();
    } else {
      final m = _number.firstMatch(base);
      final n = m == null ? 0 : int.parse(m[2]!);
      if (n >= 2 && n <= 20) {
        season = n;
        base = m![1]!;
      } else if (m != null && m[2] == '0') {
        season = null;
        base = m[1]!;
      }
    }
    return (base: base, season: season);
  }();
}

/// A person found on AniNet by nick.
class AninetUser {
  const AninetUser(this.id, this.name, this.image);
  final int id;
  final String name, image;
}

/// Where the viewer's AniNet titles went: one page of the site, for all their seasons there.
class AninetMatch {
  AninetMatch(this.media);
  final MediaItem media;
  final titles = <AninetTitle>[];
  bool on = true;

  /// A show with some seasons seen and others planned is being watched.
  WatchStatus get status {
    final all = {for (final t in titles) t.status};
    if (all.length == 1) return all.first;
    if (all.contains(WatchStatus.completed)) return all.contains(WatchStatus.planned) ? WatchStatus.watching : WatchStatus.completed;
    return WatchStatus.planned;
  }

  int get stars {
    final r = [for (final t in titles) if (t.rating > 0) t.rating];
    return r.isEmpty ? 0 : (r.reduce((a, b) => a + b) / r.length).round();
  }
}

/// Carries an AniNet list over to "Моё": the lists AniNet shows to anyone on a person's profile
/// (watched, planned, dropped, with the marks), each title looked up on the site by name.
class AninetImport extends ChangeNotifier {
  AninetImport._();
  static final shared = AninetImport._();

  static const _hosts = ['api.gagl.art', 'api.aninetapi.com'];
  static const _states = {
    'completed': WatchStatus.completed,
    'plantowatch': WatchStatus.planned,
    'banned': WatchStatus.dropped,
  };

  AninetUser? user;
  List<AninetTitle> titles = [];
  List<AninetMatch> matches = [];
  List<AninetTitle> missing = [];
  int done = 0;
  bool searching = false;
  int _run = 0;

  int get total => titles.length;
  bool get finished => titles.isNotEmpty && !searching && done >= titles.length;

  static Future<List> _get(String path, Map<String, String> query) async {
    Object? last;
    // Twice each: a VPN drops a connection now and then, the next one gets through.
    for (final h in [..._hosts, ..._hosts]) {
      try {
        final r = await Net.get('${Uri.https(h, '/api/$path', query)}', timeout: const Duration(seconds: 15));
        if (r.status == 200) return jsonDecode(r.body) as List;
        last = SiteError('AniNet ответил ${r.status}');
      } catch (e) {
        last = e;
      }
    }
    throw last!;
  }

  /// The number in a profile's or a list's link (web.aninet.app/profile/123), null for a nick.
  static int? idIn(String text) {
    final m = RegExp(r'aninet\.app/\S*?(?:profile|myAnimeList)/(\d+)', caseSensitive: false).firstMatch(text);
    return m == null ? null : int.parse(m[1]!);
  }

  static Future<List<AninetUser>> find(String nick) async => [
        for (final u in await _get('UserByName', {'name': nick, 'userId': '0', 'count': '30', 'skip': '0'}))
          if (u is Map && u['userId'] is num) AninetUser((u['userId'] as num).toInt(), '${u['name'] ?? ''}', '${u['imageUrl'] ?? ''}')
      ];

  Future<void> loadLists(AninetUser u) async {
    reset();
    final run = _run;
    final got = <AninetTitle>[];
    for (final s in _states.entries) {
      for (var skip = 0; skip < 10000;) {
        final page = await _get('ListAnime', {
          'userId': '${u.id}', 'otherUserId': '0', 'count': '200', 'skip': '$skip', //
          'userState': s.key, 'userOrder': 'date', 'sort': '',
        });
        if (run != _run) return;
        got.addAll([for (final j in page) ?AninetTitle.fromJson(j, s.value)]);
        if (page.isEmpty) break;
        skip += page.length;
      }
    }
    user = u;
    titles = got.where((t) => !t.isClip).toList();
    Diag.log('aninet', 'lists', {for (final s in _states.values) s.name: titles.where((t) => t.status == s).length});
    notifyListeners();
  }

  void reset() {
    _run++;
    user = null;
    titles = [];
    matches = [];
    missing = [];
    done = 0;
    searching = false;
    notifyListeners();
  }

  /// Looks every title up on the site, one after another (it goes on with the screen closed).
  Future<void> search() async {
    if (searching || titles.isEmpty) return;
    final run = ++_run;
    searching = true;
    notifyListeners();
    final started = DateTime.now();
    var failures = 0;
    while (done < titles.length) {
      final t = titles[done];
      try {
        final m = await locate(t);
        if (run != _run) return;
        failures = 0;
        if (m == null) {
          missing.add(t);
        } else {
          var to = matches.where((x) => x.media.url == m.url).firstOrNull;
          if (to == null) matches.add(to = AninetMatch(m));
          to.titles.add(t);
        }
      } catch (e) {
        if (run != _run) return;
        // The site doesn't answer: tried again a little later, then left where it stopped.
        if (++failures >= 4) break;
        await Future.delayed(Duration(seconds: 3 * failures));
        if (run != _run) return;
        continue;
      }
      done++;
      notifyListeners();
    }
    searching = false;
    Diag.log('aninet', 'searched', {
      'done': done, 'of': titles.length, 'pages': matches.length, 'missing': missing.length, 'ms': Diag.ms(started), //
      'names': missing.take(15).map((t) => t.name).join(' | '),
    });
    notifyListeners();
  }

  void stop() {
    _run++;
    searching = false;
    notifyListeners();
  }

  final _asked = <String, List<MediaItem>>{};

  Future<List<MediaItem>> _cards(String query) async =>
      _asked[query] ??= (await SiteClient.shared.search(query, 1)).cards;

  Future<MediaItem?> locate(AninetTitle t) async {
    final seen = <String>{};
    // The site finds a phrase as it is written: without the season's number and the subtitle, then
    // without the marks ("Судьба/Начало"), then by the original name.
    for (final q in [if (t.isFilm) t.name, t.show.base, t.name, norm(t.name)]) {
      if (norm(q).length < 3 || !seen.add(q.toLowerCase())) continue;
      final m = pick(t, await _cards(q));
      if (m != null) return m;
    }
    if (norm(t.original).length < 4 || t.year == 0) return null;
    // Nothing to compare the name with: only a single one of the same year and kind will do.
    final same = (await _cards(t.original)).where((m) => _drawn(m) && _year(m) == t.year && m.isSeries != t.isFilm).toList();
    return same.length == 1 ? same.single : null;
  }

  static String norm(String s) => AninetTitle.norm(s);

  static int _year(MediaItem m) => int.tryParse(RegExp(r'\d{4}').firstMatch(m.year)?[0] ?? '') ?? 0;

  static bool _drawn(MediaItem m) => m.genre.isEmpty || RegExp('аниме|мульт', caseSensitive: false).hasMatch(m.genre);

  /// The card that is this title: the same name (whole, or the show's), of the same kind; a film
  /// of its own year too, so that a remake or a namesake is not taken.
  static MediaItem? pick(AninetTitle t, List<MediaItem> cards) {
    bool named(MediaItem m, String want) => m.title.split(RegExp(r'\s*/\s*')).followedBy([m.title]).any((n) => norm(n) == norm(want));
    bool near(MediaItem m, int by) => t.year == 0 || _year(m) == 0 || (_year(m) - t.year).abs() <= by;
    final whole = cards.where((m) => _drawn(m) && named(m, t.name)).toList();
    final exact = whole.where((m) => near(m, 1)).firstOrNull;
    if (exact != null) return exact;
    // Another translation of the subtitle: "Врата Штейна 0" is "Врата Штейна: Ноль" here, of the same year.
    if (t.show.season == null || t.isFilm) {
      final base = '${norm(t.show.base)} ';
      final near = cards.where((m) => _drawn(m) && _year(m) == t.year && m.isSeries != t.isFilm && norm(m.title).startsWith(base)).toList();
      if (near.length == 1) return near.single;
    }
    if (t.isFilm) return null;
    final series = [...whole, ...cards.where((m) => _drawn(m) && named(m, t.show.base))].where((m) => m.isSeries).toList();
    // Of namesakes, the one begun last before this season: a show's page has its first year.
    series.removeWhere((m) => t.year > 0 && _year(m) > t.year + 1);
    if (t.show.season == 1 && t.year > 0) series.removeWhere((m) => _year(m) > 0 && _year(m) < t.year - 1);
    series.sort((a, b) => _year(b).compareTo(_year(a)));
    return series.firstOrNull;
  }

  /// Puts the chosen ones into "Моё". What the viewer set here stays theirs. Returns how many went in.
  int apply() {
    final chosen = matches.where((m) => m.on).toList();
    final n = Library.shared.takeIn([for (final m in chosen) (media: m.media, status: m.status, stars: m.stars)]);
    final waiting = _waiting();
    for (final m in chosen) {
      final seen = m.titles.where((t) => t.status == WatchStatus.completed).toList();
      if (seen.isEmpty) continue;
      waiting[m.media.url] = {
        'seasons': [for (final t in seen) ?t.show.season],
        'episodes': seen.fold(0, (a, t) => a + t.episodes),
        'whole': m.titles.length == 1 && seen.single.isFilm,
      };
    }
    DiskStore.save(_file, waiting);
    Diag.log('aninet', 'applied', {'chosen': chosen.length, 'new': n, 'episodes-later': waiting.length});
    return n;
  }

  static const _file = 'aninet';
  static Map<String, dynamic> _waiting() => switch (DiskStore.load(_file)) {
        final Map m => m.cast<String, dynamic>(),
        _ => {},
      };

  /// The episodes of what came from AniNet are marked when its page is opened: only then are they known.
  static void settle(MediaItem media, StreamContent c) {
    final waiting = _waiting();
    final w = waiting[media.url];
    if (w is! Map) return;
    final movie = c.movie;
    final eps = movie != null ? [movie] : seen(w, c.episodes);
    if (eps.isNotEmpty) WatchHistory.shared.setWatched(media, eps, true);
    Diag.log('aninet', 'episodes', {'marked': eps.length, 'of': c.episodes.length});
    waiting.remove(media.url);
    DiskStore.save(_file, waiting);
  }

  /// Which of a page's episodes were seen: all when as many were, else those of the seasons named.
  static List<Episode> seen(Map w, List<Episode> all) {
    final n = (w['episodes'] as num?)?.toInt() ?? 0;
    if (w['whole'] == true || n >= all.length) return all;
    final seasons = {for (final s in w['seasons'] as List? ?? const []) (s as num).toInt()};
    return [for (final e in all) if (seasons.contains(e.season)) e];
  }
}
