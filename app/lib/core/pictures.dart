import 'dart:async';
import 'dart:convert';

import 'diag.dart';
import 'library.dart';
import 'models.dart';
import 'net.dart';

/// One picture of a title: [thumb] for the strip, [full] for the whole screen.
class Shot {
  const Shot(this.thumb, this.full);
  final String thumb, full;
}

/// Pictures of a title from open catalogues. The site has only a 420×630 poster: stretched over
/// the top of a title's page it was blurry and cut (25.12).
/// The title's IMDb number comes from IMDb's search suggestions (they know the Russian names); by it
/// Metahub gives a wide 1920×1080 picture and TVmaze a series' pictures; Shikimori has an anime's
/// stills, YouTube the frames of the trailer the site links.
class Pictures {
  const Pictures({this.wide, this.shots = const []});

  /// A picture to put across the top of the page.
  final String? wide;
  final List<Shot> shots;

  static const _max = 30;
  static final _known = <String, Pictures>{};
  static Map<String, dynamic>? _saved;
  static const _version = 1;

  static Map<String, dynamic> get _disk {
    if (_saved != null) return _saved!;
    final j = DiskStore.load('pictures');
    return _saved = j is Map && j['v'] == _version ? Map<String, dynamic>.from(j['p'] as Map) : {};
  }

  /// The pictures found before, at once.
  static Pictures? known(String url) {
    if (_known[url] != null) return _known[url];
    final j = _disk[url];
    if (j is! Map) return null;
    return _known[url] = Pictures(wide: j['w'] as String?, shots: [
      for (final s in (j['s'] as List? ?? const [])) if (s is List && s.length == 2) Shot('${s[0]}', '${s[1]}'),
    ]);
  }

  static Future<Pictures> find(String url, MediaDetail d) async {
    final had = known(url);
    if (had != null) return had;
    var whole = true; // no source failed: worth keeping
    Future<T?> from<T>(String name, Future<T?> Function() ask) async {
      try {
        return await ask();
      } catch (e) {
        whole = false;
        Diag.log('pictures', 'failed', {'from': name, 'error': '$e'.split('\n').first});
        return null;
      }
    }

    final anime = d.genre.toLowerCase().contains('аниме');
    final stills = anime ? from('shikimori', () => _shikimori(d.title, d.year)) : Future<List<Shot>?>.value();
    final id = await from('imdb', () => _imdb(d.title, d.year));
    final show = id != null && id.series ? await from('tvmaze', () => _tvmaze(id.id)) : null;
    final frames = await stills;
    final wide = id == null ? null : 'https://images.metahub.space/background/large/${id.id}/img';
    final poster = id?.poster;
    final out = Pictures(
      wide: wide,
      shots: [
        if (wide != null) Shot('https://images.metahub.space/background/medium/${id!.id}/img', wide),
        ...trailer(d.players),
        ...?spread(frames, 14),
        ...?show?.take(12),
        if (poster != null) Shot(sized(poster, 500), sized(poster, 1600)),
        if (d.poster.isNotEmpty) Shot(d.poster, d.poster),
      ].take(_max).toList(),
    );
    Diag.log('pictures', 'found', {'imdb': id?.id, 'anime': frames?.length, 'show': show?.length, 'shots': out.shots.length, 'whole': whole});
    if (whole) {
      _known[url] = out;
      final p = _disk;
      p.remove(url);
      p[url] = {'w': out.wide, 's': [for (final s in out.shots) [s.thumb, s.full]]};
      while (p.length > 300) {
        p.remove(p.keys.first);
      }
      DiskStore.save('pictures', {'v': _version, 'p': p});
    }
    return out;
  }

  /// The answer of an open catalogue, asked twice (a VPN drops a connection now and then); null
  /// when it does not know.
  static Future<Object?> _json(String url) async {
    for (var n = 0;; n++) {
      try {
        final r = await Net.get(url, headers: const {'User-Agent': 'Mozilla/5.0'}, timeout: const Duration(seconds: 8));
        if (r.status == 404) return null;
        if (r.status != 200) throw 'HTTP ${r.status}';
        return jsonDecode(r.body);
      } catch (_) {
        if (n > 0) rethrow;
        await Future<void>.delayed(const Duration(seconds: 1));
      }
    }
  }

  static Future<({String id, String? poster, bool series})?> _imdb(String title, String year) async {
    final j = await _json('https://v3.sg.media-imdb.com/suggestion/x/${Uri.encodeComponent(title.toLowerCase())}.json');
    return j is Map ? pick(j['d'] as List? ?? const [], year) : null;
  }

  /// The one of IMDb's suggestions that is the title of [year]: a film by its year (a year aside
  /// at most, premieres differ), a series listed by its seasons ("1-5 сезон") as the first series.
  static ({String id, String? poster, bool series})? pick(List<dynamic> found, String year) {
    const shows = {'tvSeries', 'tvMiniSeries'};
    const films = {'movie', 'tvMovie', 'tvSpecial', 'short', 'video'};
    final all = [
      for (final m in found.whereType<Map>())
        if ('${m['id']}'.startsWith('tt') && (shows.contains(m['qid']) || films.contains(m['qid']))) m,
    ];
    final y = int.tryParse(year.trim());
    Map? best;
    if (y == null) {
      if (year.contains('сезон')) best = all.where((m) => shows.contains(m['qid'])).firstOrNull;
    } else {
      int off(Map m) => m['y'] is num ? ((m['y'] as num).toInt() - y).abs() : 99;
      best = all.where((m) => off(m) == 0).firstOrNull ?? all.where((m) => off(m) == 1).firstOrNull;
    }
    if (best == null) return null;
    final i = best['i'];
    return (id: '${best['id']}', poster: i is Map ? i['imageUrl'] as String? : null, series: shows.contains(best['qid']));
  }

  /// Amazon's picture server scales by the name: "….V1_.jpg" → "….V1_UX500_.jpg".
  static String sized(String url, int width) => url.replaceFirst(RegExp(r'\._V1_.*\.jpg$'), '._V1_UX${width}_.jpg');

  static String _plain(String s) => s.toLowerCase().replaceAll('ё', 'е').replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();

  static Future<List<Shot>?> _shikimori(String title, String year) async {
    const host = 'https://shikimori.io';
    final j = await _json('$host/api/animes?limit=5&search=${Uri.encodeQueryComponent(title)}');
    if (j is! List) return null;
    final y = int.tryParse(year.trim());
    final a = j.whereType<Map>().where((a) {
      final aired = int.tryParse('${a['aired_on']}'.split('-').first);
      return _plain('${a['russian']}') == _plain(title) && (y == null || aired == null || (aired - y).abs() <= 1);
    }).firstOrNull;
    if (a == null) return null;
    final s = await _json('$host/api/animes/${a['id']}/screenshots');
    return s is! List ? null : [for (final x in s.whereType<Map>()) Shot('$host${x['preview']}', '$host${x['original']}')];
  }

  static Future<List<Shot>?> _tvmaze(String imdb) async {
    final show = await _json('https://api.tvmaze.com/lookup/shows?imdb=$imdb');
    if (show is! Map) return null;
    final j = await _json('https://api.tvmaze.com/shows/${show['id']}/images');
    if (j is! List) return null;
    String? link(Map m, String size) => ((m['resolutions'] as Map?)?[size] as Map?)?['url'] as String?;
    final of = {for (final t in ['background', 'poster']) t: <Shot>[]};
    for (final m in j.whereType<Map>()) {
      final full = link(m, 'original');
      if (full != null) of[m['type']]?.add(Shot(link(m, 'medium') ?? full, full));
    }
    return [...of['background']!.take(8), ...of['poster']!.take(4)];
  }

  /// The frames YouTube took from the trailer.
  static List<Shot> trailer(List<PlayerTab> players) {
    for (final p in players) {
      final id = RegExp(r'youtube(?:-nocookie)?\.com/embed/([\w-]{11})').firstMatch(p.url)?.group(1);
      if (id == null) continue;
      return [for (final n in ['1', '2', '3']) Shot('https://i.ytimg.com/vi/$id/maxres$n.jpg', 'https://i.ytimg.com/vi/$id/maxres$n.jpg')];
    }
    return const [];
  }

  /// [n] of [all], evenly through the film.
  static List<T>? spread<T>(List<T>? all, int n) =>
      all == null || all.length <= n ? all : [for (var i = 0; i < n; i++) all[i * all.length ~/ n]];
}
