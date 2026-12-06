import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'alloha.dart';
import 'diag.dart';
import 'models.dart';
import 'net.dart';

class Text2 {
  /// The balanced `{...}` / `[...]` that follows [key], skipping brackets inside double-quoted strings.
  static String? block(String s, String key, String open, String close) {
    final k = s.indexOf(key);
    if (k < 0) return null;
    final start = s.indexOf(open, k + key.length);
    if (start < 0) return null;
    var depth = 0;
    var inQuote = false;
    var escaped = false;
    for (var i = start; i < s.length; i++) {
      final c = s[i];
      if (inQuote) {
        if (escaped) {
          escaped = false;
        } else if (c == '\\') {
          escaped = true;
        } else if (c == '"') {
          inQuote = false;
        }
      } else if (c == '"') {
        inQuote = true;
      } else if (c == open) {
        depth++;
      } else if (c == close) {
        depth--;
        if (depth == 0) return s.substring(start, i + 1);
      }
    }
    return null;
  }

  static String? first(String pattern, String s) => RegExp(pattern).firstMatch(s)?.group(1);

  static String unescapeJSON(String s) {
    try {
      return jsonDecode('"$s"') as String;
    } catch (_) {
      return s;
    }
  }

  static String stripTags(String s) =>
      s.replaceAll(RegExp(r'<[^>]+>'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
}

class CollapsClient {
  static Future<List<Episode>> load(String embed) async {
    final page = await Net.html(embed);
    final eps = parse(page, embed);
    Diag.log('collaps', 'parsed', {'episodes': eps.length, 'movie': eps.firstOrNull?.isMovie, 'dash': eps.firstOrNull?.sources.first.dash != null});
    return eps;
  }

  static List<Episode> parse(String page, String embed) {
    final token = _token(page);
    final at = page.indexOf('makePlayer({');
    final call = at >= 0 ? page.substring(at) : page;

    final arr = Text2.block(call, 'seasons:', '[', ']');
    if (arr != null) {
      try {
        final raw = jsonDecode(arr) as List;
        final eps = <Episode>[];
        for (final s in raw.cast<Map>()) {
          final season = s['season'] is int ? s['season'] as int : int.tryParse('${s['season']}') ?? 1;
          for (final e in (s['episodes'] as List? ?? const []).cast<Map>()) {
            final hls = e['hls'] as String?;
            final epNum = e['episode']?.toString();
            if (hls == null || epNum == null) continue;
            final audio = (e['audio'] is Map ? (e['audio']['names'] as List?) : null)?.map((x) => '$x').toList() ?? [];
            eps.add(Episode(
              season: season,
              number: int.tryParse(epNum)?.toString() ?? epNum,
              title: '$epNum серия',
              duration: (e['duration'] as num?)?.toDouble() ?? 0,
              // Some episodes have a 1×1 "data:" placeholder instead of a picture.
              poster: '${e['poster'] ?? ''}'.startsWith('http') ? e['poster'] as String : null,
              sources: [
                EpisodeSource(
                  provider: Provider.collaps,
                  embed: embed,
                  hls: _withToken(hls, token),
                  dash: (e['dash'] as String?).let((d) => _withToken(d, token)),
                  download: (e['download'] as String?).let((d) => downloadWithToken(d, token)),
                  audioNames: audio,
                )
              ],
            ));
          }
        }
        if (eps.isNotEmpty) return eps;
      } catch (_) {}
    }

    final src = Text2.block(call, 'source:', '{', '}');
    final hls = src == null ? null : Text2.first(r'hls:\s*"([^"]+)"', src);
    if (src == null || hls == null) throw SiteError.noStream;
    final dash = Text2.first(r'dash:\s*"([^"]+)"', src);
    var audio = <String>[];
    final a = Text2.block(src, 'audio:', '{', '}');
    if (a != null) {
      try {
        audio = ((jsonDecode(a) as Map)['names'] as List).map((x) => '$x').toList();
      } catch (_) {}
    }
    final title = Text2.first(r'title:\s*"([^"]*)"', call);
    return [
      Episode(season: 0, number: '1', title: title == null ? '' : Text2.unescapeJSON(title), sources: [
        EpisodeSource(
          provider: Provider.collaps,
          embed: embed,
          hls: _withToken(Text2.unescapeJSON(hls), token),
          dash: dash == null ? null : _withToken(Text2.unescapeJSON(dash), token),
          download: Text2.first(r'download:\s*"([^"]+)"', page).let((d) => downloadWithToken(Text2.unescapeJSON(d), token)),
          audioNames: audio,
        )
      ])
    ];
  }

  static String _withToken(String url, String? token) => token == null ? url : '$url&$token';

  /// The download link carries its real URL in `m`; the token goes inside it, percent-encoded.
  static String downloadWithToken(String url, String? token) {
    if (token == null) return url;
    final q = url.indexOf('?');
    if (q < 0) return url;
    final parts = url.substring(q + 1).split('&');
    for (var i = 0; i < parts.length; i++) {
      if (parts[i].startsWith('m=')) {
        parts[i] = '${parts[i]}%26$token';
        return '${url.substring(0, q)}?${parts.join('&')}';
      }
    }
    return url;
  }

  static String? _token(String page) {
    final name = Text2.first(r"o\[k\]\+='&'\+(\w+)", page);
    if (name == null) return null;
    final ms = RegExp('${RegExp.escape(name)}\\s*=\\s*"([^"]+)"').allMatches(page);
    return ms.isEmpty ? null : ms.last.group(1);
  }
}

extension _Let<T> on T? {
  R? let<R>(R Function(T) f) => this == null ? null : f(this as T);
}

/// VEON (player.shortener2.link): its catalog gives every episode with plain MP4 files, no
/// signing; the embed link carries the title's movie_id.
class VeonClient {
  static const api = 'https://player.shortener2.link/balancer-api/proxy/playlists/catalog-api';

  static Future<List<Episode>> load(String embed) async {
    final id = Uri.parse(embed).queryParameters['movie_id'];
    if (id == null || id.isEmpty) throw SiteError.noStream;
    final r = await Net.get('$api/episodes?content-id=$id', headers: Net.headers(Provider.veon));
    if (r.status != 200) throw SiteError.blocked;
    final eps = parse(r.body, embed);
    Diag.log('veon', 'parsed', {'episodes': eps.length, 'movie': eps.firstOrNull?.isMovie});
    return eps;
  }

  static List<Episode> parse(String body, String embed) {
    final list = (jsonDecode(body) as List).cast<Map>();
    final seasons = {for (final e in list) (e['season'] as Map?)?['order']}..remove(null);
    final movie = seasons.isEmpty && list.length == 1;
    final out = <Episode>[];
    for (final e in list) {
      final vs = ((e['episodeVariants'] as List?) ?? const []).cast<Map>();
      // Copies that know their length first: the ones without it are often dead.
      final known = [...vs.where((v) => ((v['duration'] as num?) ?? 0) > 0), ...vs.where((v) => ((v['duration'] as num?) ?? 0) <= 0)];
      final files = <String>[
        if (e['m3u8MasterFilePath'] is String && (e['m3u8MasterFilePath'] as String).isNotEmpty) e['m3u8MasterFilePath'] as String,
        for (final v in known)
          if (v['filepath'] is String && (v['filepath'] as String).isNotEmpty) v['filepath'] as String,
      ];
      if (files.isEmpty) continue;
      final duration = vs.map((v) => ((v['duration'] as num?) ?? 0).toDouble()).fold<double>(0, (a, b) => b > a ? b : a);
      final poster = vs.map((v) => v['previewImageFilepath']).whereType<String>().where((p) => p.isNotEmpty).firstOrNull;
      final number = '${e['order'] ?? out.length + 1}';
      final season = movie ? 0 : ((e['season'] as Map?)?['order'] as num?)?.toInt() ?? 1;
      out.add(Episode(
        season: season,
        number: movie ? '1' : number,
        title: movie ? '' : '$number серия',
        duration: duration,
        poster: poster,
        sources: [EpisodeSource(provider: Provider.veon, embed: embed, files: files)],
      ));
    }
    return out;
  }
}

class KinotonClient {
  static Future<List<Episode>> load(String embed) async {
    String page;
    try {
      page = await Net.html(embed, ipv4: true);
      if (!page.contains('window.options')) throw SiteError.blocked;
    } catch (_) {
      page = await Net.html(embed);
    }
    final eps = parseHtml(page, embed);
    Diag.log('kinoton', 'parsed', {'episodes': eps.length, 'movie': eps.firstOrNull?.isMovie});
    return eps;
  }

  static List<Episode> parseHtml(String page, String embed) {
    final opts = Text2.block(page, 'window.options =', '{', '}');
    if (opts == null) throw SiteError.noStream;
    final file = (jsonDecode(opts) as Map)['file'] as String?;
    if (file == null) throw SiteError.noStream;
    final raw = base64.decode(file);
    if (raw.length <= 40) throw SiteError.noStream;
    final key = raw.sublist(0, 40);
    final body = [for (var i = 40; i < raw.length; i++) raw[i] ^ key[(i - 40) % 40]];
    final list = (jsonDecode(utf8.decode(body)) as List).cast<Map>();

    final firstFolder = list.firstOrNull?['folder'];
    final isSeries = firstFolder is List && firstFolder.isNotEmpty && (firstFolder.first as Map)['folder'] != null;
    if (!isSeries) {
      final dubs = _dubs(list);
      if (dubs.isEmpty) throw SiteError.noStream;
      final duration = list.map((e) => (e['duration'] as num?)?.toDouble()).whereType<double>().firstOrNull ?? 0;
      return [
        Episode(season: 0, number: '1', title: '', duration: duration, sources: [
          EpisodeSource(provider: Provider.kinoton, embed: embed, dubs: dubs),
        ])
      ];
    }
    final out = <Episode>[];
    for (var si = 0; si < list.length; si++) {
      final season = list[si];
      final sNum = _number(season['title']) ?? si + 1;
      final eps = (season['folder'] as List? ?? const []).cast<Map>();
      for (var ei = 0; ei < eps.length; ei++) {
        final ep = eps[ei];
        final eNum = _number(ep['title']) ?? ei + 1;
        final folder = (ep['folder'] as List? ?? const []).cast<Map>();
        final dubs = _dubs(folder);
        if (dubs.isEmpty) continue;
        final duration = folder.map((e) => (e['duration'] as num?)?.toDouble()).whereType<double>().firstOrNull ?? 0;
        out.add(Episode(season: sNum, number: '$eNum', title: '$eNum серия', duration: duration, sources: [
          EpisodeSource(provider: Provider.kinoton, embed: embed, dubs: dubs),
        ]));
      }
    }
    return out;
  }

  static int? _number(Object? title) => title == null ? null : int.tryParse(Text2.first(r'(\d+)', '$title') ?? '');

  static List<Dub> _dubs(List<Map> items) {
    final seen = <String, int>{};
    final out = <Dub>[];
    for (final item in items) {
      final file = item['file'];
      if (file is! String) continue;
      var name = Text2.stripTags('${item['title'] ?? 'Озвучка'}');
      if (name.isEmpty) name = 'Озвучка';
      seen[name] = (seen[name] ?? 0) + 1;
      if (seen[name]! > 1) name = '$name ${seen[name]}';
      final variants = <StreamVariant>[];
      for (final m in RegExp(r'\[([^\]]+)\]([^,\[]+)').allMatches(file)) {
        final h = int.tryParse(Text2.first(r'(\d{3,4})', m.group(1)!) ?? '');
        if (h == null) continue;
        final urls = m.group(2)!.split(' or ').map((u) => u.trim()).toList();
        final hls = urls.firstWhere((u) => u.contains('.m3u8'), orElse: () => urls.first);
        variants.add(StreamVariant(height: h, hls: hls, mp4: urls.where((u) => !u.contains('.m3u8')).firstOrNull));
      }
      variants.sort((a, b) => b.height.compareTo(a.height));
      if (variants.isNotEmpty) out.add(Dub(name: name, variants: variants));
    }
    return out;
  }
}

class StreamQuality {
  const StreamQuality(this.height, this.bandwidth);
  final int height;
  final int bandwidth;
  String get label => '${height}p';
}

class HLS {
  /// Qualities in an HLS master playlist, named by width the way players do (1272x530 is 720p).
  static Future<List<StreamQuality>> qualities(String master, Provider p) async {
    try {
      final r = await Net.get(master, headers: Net.headers(p), timeout: const Duration(seconds: 8));
      if (r.status != 200) return [];
      return parseMaster(r.body);
    } catch (_) {
      return [];
    }
  }

  static List<StreamQuality> parseMaster(String text) {
    final best = <int, int>{};
    for (final line in const LineSplitter().convert(text)) {
      if (!line.startsWith('#EXT-X-STREAM-INF')) continue;
      final res = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(line);
      if (res == null) continue;
      final w = int.parse(res.group(1)!), raw = int.parse(res.group(2)!);
      final h = nominalHeight(w, raw);
      final bw = int.tryParse(Text2.first(r'BANDWIDTH=(\d+)', line) ?? '') ?? 0;
      best[h] = max(best[h] ?? 0, bw);
    }
    final out = [for (final e in best.entries) StreamQuality(e.key, e.value)];
    out.sort((a, b) => b.height.compareTo(a.height));
    return out;
  }

  static int nominalHeight(int w, int raw) => w >= 3000
      ? 2160
      : w >= 1800
          ? 1080
          : w >= 1200
              ? 720
              : w >= 800
                  ? 480
                  : w >= 600
                      ? 360
                      : raw;
}

class StreamResolver {
  /// Bumped when a source that failed at first arrived later and was added to the episodes.
  static final late = ValueNotifier<int>(0);

  static Future<List<Episode>> Function() loader(Provider p, String embed) => switch (p) {
        Provider.collaps => () => CollapsClient.load(embed),
        Provider.kinoton => () => KinotonClient.load(embed),
        Provider.alloha => () => AllohaClient.load(embed),
        Provider.veon => () => VeonClient.load(embed),
      };

  /// One player's episodes again (it failed before), with its links merged into [episodes].
  /// Returns how many episodes got its links.
  static Future<int> retry(Provider p, String embed, List<Episode> episodes) async {
    final more = await loader(p, embed)();
    return _join(p, more, {for (final e in episodes) e.id: e});
  }

  static int _join(Provider p, List<Episode> more, Map<String, Episode> into) {
    var added = 0;
    for (final ep in more) {
      final ex = into[ep.id];
      if (ex == null) continue;
      if (ex.sources.any((x) => x.provider == p && !x.failed)) continue;
      ex.sources.removeWhere((x) => x.provider == p && x.failed);
      ex.sources.addAll(ep.sources.where((x) => x.provider == p));
      added++;
    }
    return added;
  }

  static Future<StreamContent> load(MediaDetail d) async {
    var refused = false;
    Future<List<Episode>?> safe(Future<List<Episode>> Function() f) async {
      try {
        return await f();
      } catch (e) {
        if (e == SiteError.blocked) refused = true;
        Diag.log('source', 'load-failed', {'error': '$e'});
        return null;
      }
    }

    // Every player the site has for this title, in the order the menu shows them.
    final players = <(Provider, String)>[
      if (d.collapsURL != null) (Provider.collaps, d.collapsURL!),
      if (d.allohaURL != null) (Provider.alloha, d.allohaURL!),
      if (d.kinotonURL != null) (Provider.kinoton, d.kinotonURL!),
      if (d.veonURL != null) (Provider.veon, d.veonURL!),
    ];
    final results = await Future.wait([for (final p in players) safe(loader(p.$1, p.$2))]);
    final lists = results.whereType<List<Episode>>().where((l) => l.isNotEmpty).toList();
    // A player that answers with a refusal: usually it doesn't let in the address of a VPN.
    if (lists.isEmpty) throw refused ? SiteError.refused : SiteError.noStream;
    final failed = [
      for (var i = 0; i < players.length; i++)
        if (results[i] == null || results[i]!.isEmpty) players[i]
    ];

    final merged = <String, Episode>{};
    for (final list in lists) {
      for (final ep in list) {
        final ex = merged[ep.id];
        if (ex == null) {
          merged[ep.id] = ep;
        } else {
          ex.sources.addAll(ep.sources);
          if (ex.duration == 0) ex.duration = ep.duration;
          ex.poster ??= ep.poster;
          if (ex.title.isEmpty) ex.title = ep.title;
        }
      }
    }
    final all = merged.values.toList()..sort((a, b) => a.sortKey.compareTo(b.sortKey));
    // A player that didn't load stays in the menu (picking it loads it again), and gets a few more
    // tries in the background; when it comes, its links replace the placeholder.
    for (final (p, embed) in failed) {
      for (final ep in all) {
        ep.sources.add(EpisodeSource(provider: p, embed: embed, failed: true));
      }
    }
    if (failed.isNotEmpty) {
      () async {
        for (final (p, embed) in failed) {
          for (final wait in const [3, 10, 30, 90]) {
            await Future.delayed(Duration(seconds: wait));
            if (!all.any((e) => e.sources.any((x) => x.provider == p && x.failed))) break;
            final more = await safe(loader(p, embed));
            if (more == null || more.isEmpty) continue;
            final added = _join(p, more, merged);
            Diag.log('source', 'late', {'provider': p.name, 'added': added});
            if (added > 0) late.value++;
            break;
          }
        }
      }();
    }
    if (all.length == 1 && all.first.isMovie) return StreamContent.movie(all.first);
    final bySeason = <int, List<Episode>>{};
    for (final e in all.where((e) => !e.isMovie)) {
      bySeason.putIfAbsent(e.season, () => []).add(e);
    }
    if (bySeason.isEmpty) return StreamContent.movie(all.first);
    final seasons = [for (final k in bySeason.keys.toList()..sort()) Season(k, bySeason[k]!)];
    return StreamContent.series(seasons);
  }
}
