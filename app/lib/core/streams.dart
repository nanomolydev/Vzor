import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:math';

import 'alloha.dart';
import 'diag.dart';
import 'torrents.dart';
import 'models.dart';
import 'net.dart';

/// The subtitles players name beside a video.
class SubsList {
  /// CCDN: `[{"url": "…vtt", "name": "Рус. полные"}, …]`.
  static List<Subs> ccdn(Object? list) => _named([
        if (list is List)
          for (final x in list)
            if (x is Map && '${x['url'] ?? ''}'.startsWith('http')) (name: '${x['name'] ?? ''}'.trim(), url: '${x['url']}'),
      ]);

  /// KINOGO: `[rus]https://…srt,[eng]https://…srt`.
  static List<Subs> tagged(Object? text) => _named([
        if (text is String)
          for (final m in RegExp(r'\[([^\]]+)\](https?://[^,\s]+)').allMatches(text))
            (name: _languages[m.group(1)!.toLowerCase()] ?? m.group(1)!.trim(), url: m.group(2)!),
      ]);

  static const _languages = {
    'rus': 'Русские', 'ru': 'Русские', 'eng': 'Английские', 'en': 'Английские', 'ukr': 'Украинские', 'uk': 'Украинские',
    'kaz': 'Казахские', 'jpn': 'Японские', 'kor': 'Корейские', 'ger': 'Немецкие', 'deu': 'Немецкие',
    'fre': 'Французские', 'fra': 'Французские', 'spa': 'Испанские', 'ita': 'Итальянские', 'chi': 'Китайские', 'tur': 'Турецкие',
  };

  /// Same names get a number, so each can be picked.
  static List<Subs> _named(List<Subs> all) {
    final seen = <String, int>{};
    return [
      for (final s in all)
        () {
          final name = s.name.isEmpty ? 'Субтитры' : s.name;
          final n = seen[name] = (seen[name] ?? 0) + 1;
          return (name: n > 1 ? '$name $n' : name, url: s.url);
        }(),
    ];
  }
}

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

/// The player the site's CCDN tab shows since 17.12 (HDVB, PlayerJS): the page names a playlist
/// and a key; asked by POST with that key, the playlist is either the stream's address (a film) or
/// the seasons with each episode's dubs, every dub a token asked for its own stream in turn. A
/// stream is a master m3u8 with 360p to 1080p in it; one dub each, so a dub is picked by link.
class HdvbClient {
  static bool isIt(String page) => page.contains('playerConfigs') || page.contains('p2aCon');

  static Map<String, dynamic>? _config(String page) {
    final m = RegExp(r'(?:playerConfigs|p2aCon)\s*=\s*(\{.*?\});', dotAll: true).firstMatch(page);
    if (m == null) return null;
    try {
      return (jsonDecode(m.group(1)!) as Map).cast<String, dynamic>();
    } catch (_) {
      return null;
    }
  }

  /// A dub's stream, as the menu keeps it until it plays: the playlist token and how to ask.
  static String _ref(String file, Map<String, dynamic> c, String origin) =>
      'hdvb:${base64Url.encode(utf8.encode(jsonEncode({'f': file, 'k': c['key'], 'h': c['href'], 'o': origin})))}';

  static bool isRef(String url) => url.startsWith('hdvb:');

  static Future<String> _playlist(String file, String key, String? href, String origin) async {
    final path = file.startsWith('~') || file.startsWith('#') ? '/playlist/${file.substring(1)}.txt' : file;
    final host = href == null || href.isEmpty ? origin : 'https://vid11.$href';
    final r = await Net.post('$host$path', headers: {
      'User-Agent': Net.ua,
      'X-CSRF-TOKEN': key,
      'Referer': '$origin/',
      'Origin': origin,
    });
    if (r.status != 200 || r.body.trim().isEmpty) throw SiteError.blocked;
    return r.body.trim();
  }

  /// The master m3u8 of a dub's stream; with [height], that quality's own playlist (downloads).
  static Future<String> resolve(String ref, {int? height, void Function(int height)? got}) async {
    final j = jsonDecode(utf8.decode(base64Url.decode(ref.substring(5)))) as Map;
    final url = await _playlist('${j['f']}', '${j['k']}', j['h'] as String?, '${j['o']}');
    if (!url.startsWith('http')) throw SiteError.noStream;
    if (height == null) return url;
    final r = await Net.get(url, headers: {'User-Agent': Net.ua, 'Referer': '${j['o']}/', 'Origin': '${j['o']}'});
    if (r.status != 200) throw SiteError.blocked;
    String? best;
    var bestH = 0;
    final lines = r.body.split('\n');
    for (var i = 0; i + 1 < lines.length; i++) {
      final m = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(lines[i]);
      if (m == null) continue;
      final h = HLS.nominalHeight(int.parse(m.group(1)!), int.parse(m.group(2)!));
      if (h <= height && h > bestH) {
        bestH = h;
        best = Uri.parse(url).resolve(lines[i + 1].trim()).toString();
      }
    }
    if (bestH > 0) got?.call(bestH);
    return best ?? url;
  }

  static const heights = [1080, 720, 480, 360];

  static Future<List<Episode>> load(String page, String embed) async {
    final c = _config(page);
    final file = c?['file'] as String?;
    if (c == null || file == null || file.isEmpty) throw SiteError.noStream;
    final origin = RegExp(r'^https?://[^/]+').firstMatch(embed)!.group(0)!;
    Dub dub(String name, String f) =>
        Dub(name: name, variants: [for (final h in heights) StreamVariant(height: h, hls: _ref(f, c, origin))]);
    // A film: the page's own token is its stream.
    if (file.startsWith('~') || file.startsWith('#')) {
      final title = '${c['title'] ?? ''}'.trim();
      return [
        Episode(season: 0, number: '1', title: '', sources: [
          EpisodeSource(provider: Provider.collaps, embed: embed, dubs: [dub(title.isEmpty ? 'CCDN' : title, file)]),
        ])
      ];
    }
    final body = await _playlist(file, '${c['key']}', c['href'] as String?, origin);
    final List seasons;
    try {
      seasons = jsonDecode(body) as List;
    } catch (_) {
      throw SiteError.noStream;
    }
    final eps = <Episode>[];
    for (final s in seasons.whereType<Map>()) {
      final season = int.tryParse('${s['id']}') ?? int.tryParse(RegExp(r'\d+').firstMatch('${s['title']}')?.group(0) ?? '') ?? 1;
      for (final e in (s['folder'] as List? ?? const []).whereType<Map>()) {
        final number = '${e['episode'] ?? ''}'.trim();
        if (number.isEmpty) continue;
        final dubs = <Dub>[
          for (final t in (e['folder'] as List? ?? const []).whereType<Map>())
            if ('${t['file'] ?? ''}'.isNotEmpty) dub('${t['title'] ?? 'Озвучка'}'.trim(), '${t['file']}'),
        ];
        if (dubs.isEmpty) continue;
        eps.add(Episode(season: season, number: number, title: '$number серия', sources: [
          EpisodeSource(provider: Provider.collaps, embed: embed, dubs: dubs),
        ]));
      }
    }
    if (eps.isEmpty) throw SiteError.noStream;
    return eps;
  }
}

class CollapsClient {
  static Future<List<Episode>> load(String embed) async {
    final page = await Net.html(embed);
    if (HdvbClient.isIt(page)) {
      final eps = await HdvbClient.load(page, embed);
      Diag.log('collaps', 'parsed', {'episodes': eps.length, 'movie': eps.firstOrNull?.isMovie, 'hdvb': true, 'dubs': eps.firstOrNull?.sources.first.dubs.length});
      return eps;
    }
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
                  subs: SubsList.ccdn(e['cc']),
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
    Object? cc;
    try {
      cc = jsonDecode(Text2.block(src, 'cc:', '[', ']') ?? '[]');
    } catch (_) {}
    return [
      Episode(season: 0, number: '1', title: title == null ? '' : Text2.unescapeJSON(title), sources: [
        EpisodeSource(
          provider: Provider.collaps,
          embed: embed,
          hls: _withToken(Text2.unescapeJSON(hls), token),
          dash: dash == null ? null : _withToken(Text2.unescapeJSON(dash), token),
          download: Text2.first(r'download:\s*"([^"]+)"', page).let((d) => downloadWithToken(Text2.unescapeJSON(d), token)),
          audioNames: audio,
          subs: SubsList.ccdn(cc),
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

  /// What the start of each file says: its picture height and length. A file is read once; null
  /// means it doesn't answer. The catalog names none of this (the site's own player shows its
  /// copies as "Default", "Default (2)"…), and copies of one episode differ in length.
  static final _probed = <String, VeonFile?>{};
  static final _probing = <String, Future<void>>{};

  /// Changes when more files have been read, for the player's menu.
  static final probed = ValueNotifier<int>(0);

  static bool isProbed(String url) => _probed.containsKey(url);
  static VeonFile? info(String url) => _probed[url];

  /// The living copy in the quality asked, or the next below, else the lowest known.
  static Future<String?> pick(List<String> urls, int height) async {
    await probeAll(urls);
    final known = [for (final u in urls) if ((_probed[u]?.quality ?? 0) > 0) (u, _probed[u]!.quality)]
      ..sort((a, b) => b.$2.compareTo(a.$2));
    return (known.where((x) => x.$2 <= height).firstOrNull ?? known.lastOrNull)?.$1;
  }

  /// The qualities of the living copies, best first.
  static List<int> qualities(List<String> urls) =>
      ({for (final u in urls) _probed[u]?.quality ?? 0}..remove(0)).toList()..sort((a, b) => b.compareTo(a));

  /// One file after another: VEON's server answers 500 to several requests at once.
  static Future<void> probeAll(List<String> urls) async {
    var any = false;
    for (final u in urls) {
      if (_probed.containsKey(u)) continue;
      await (_probing[u] ??= _probe(u));
      any = true;
    }
    if (!any) return;
    probed.value++;
    Diag.log('veon', 'probed', {
      'files': [for (final u in urls) _probed[u] == null ? 'dead' : '${_probed[u]!.height}p/${_probed[u]!.seconds}s'],
    });
  }

  static Future<void> _probe(String url) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      HttpClientResponse? resp;
      for (var attempt = 0; attempt < 3; attempt++) {
        if (attempt > 0) await Future.delayed(Duration(milliseconds: 800 * attempt));
        final req = await client.getUrl(Uri.parse(url));
        Net.headers(Provider.veon).forEach(req.headers.set);
        req.headers.set('Range', 'bytes=0-262143');
        final r = await req.close().timeout(const Duration(seconds: 10));
        if (r.statusCode >= 500 && attempt < 2) {
          await r.drain<void>();
          continue;
        }
        resp = r;
        break;
      }
      if (resp == null || (resp.statusCode != 200 && resp.statusCode != 206)) {
        await resp?.drain<void>();
        _probed[url] = null;
        return;
      }
      final b = BytesBuilder(copy: false);
      await for (final chunk in resp.timeout(const Duration(seconds: 10))) {
        b.add(chunk);
        if (b.length >= 262144) break;
      }
      _probed[url] = parseHead(b.takeBytes());
    } catch (_) {
      _probed[url] = null;
    } finally {
      _probing.remove(url);
      client.close(force: true);
    }
  }

  /// The movie header (length) and the video track header (picture size) from an MP4's start;
  /// zeros when the index sits at the end of the file.
  @visibleForTesting
  static VeonFile parseHead(Uint8List b) {
    final d = ByteData.sublistView(b);
    int find(String tag, int from) {
      final t = tag.codeUnits;
      outer:
      for (var i = from; i + 4 <= b.length; i++) {
        for (var k = 0; k < 4; k++) {
          if (b[i + k] != t[k]) continue outer;
        }
        return i;
      }
      return -1;
    }

    var seconds = 0;
    final m = find('mvhd', 0);
    if (m >= 0 && m + 40 <= b.length) {
      final v1 = b[m + 4] == 1;
      final scale = d.getUint32(m + 8 + (v1 ? 16 : 8));
      final len = v1 ? d.getUint64(m + 8 + 20) : d.getUint32(m + 8 + 12);
      if (scale > 0) seconds = len ~/ scale;
    }
    var width = 0, height = 0;
    for (var i = find('tkhd', 0); i >= 0; i = find('tkhd', i + 4)) {
      final at = i + 8 + (b[i + 4] == 1 ? 32 : 20) + 8 + 8 + 36;
      if (at + 8 > b.length) break;
      final w = d.getUint32(at) >> 16, h = d.getUint32(at + 4) >> 16;
      if (w > 0 && h > 0) {
        width = w;
        height = h;
        break;
      }
    }
    return VeonFile(width: width, height: height, seconds: seconds);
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

class VeonFile {
  const VeonFile({required this.width, required this.height, required this.seconds});
  final int width;
  final int height;
  final int seconds;

  /// Named the way players name it (720×404 is 480p, 1280×536 is 720p); 0 when not known.
  int get quality => width == 0 ? 0 : HLS.nominalHeight(width, height);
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
      if (variants.isNotEmpty) out.add(Dub(name: name, variants: variants, key: item['download'] is String ? item['download'] as String : null, subs: SubsList.tagged(item['subtitle'])));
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
  /// One quality and one voice of a master playlist that keeps the sound apart (CCDN): the picture's
  /// own list and the voice's. The quality asked, or the next below, else the lowest.
  static ({String video, String? audio, int height})? pick(String text, Uri base, int height, int voice) {
    final lines = [for (final l in const LineSplitter().convert(text)) l.trim()];
    final all = <({String url, String? group, int height})>[];
    for (var i = 0; i < lines.length; i++) {
      if (!lines[i].startsWith('#EXT-X-STREAM-INF')) continue;
      final res = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(lines[i]);
      final next = lines.skip(i + 1).where((l) => l.isNotEmpty && !l.startsWith('#')).firstOrNull;
      if (res == null || next == null) continue;
      all.add((
        url: base.resolve(next).toString(),
        group: Text2.first(r'AUDIO="([^"]+)"', lines[i]),
        height: nominalHeight(int.parse(res.group(1)!), int.parse(res.group(2)!)),
      ));
    }
    if (all.isEmpty) return null;
    all.sort((a, b) => b.height.compareTo(a.height));
    final v = all.where((x) => x.height <= height).firstOrNull ?? all.last;
    final voices = [
      for (final l in lines)
        if (l.startsWith('#EXT-X-MEDIA') && l.contains('TYPE=AUDIO') && l.contains('GROUP-ID="${v.group}"'))
          ?Text2.first(r'URI="([^"]+)"', l)
    ];
    if (voices.isEmpty) return (video: v.url, audio: null, height: v.height);
    if (voice >= voices.length) return null;
    return (video: v.url, audio: base.resolve(voices[voice]).toString(), height: v.height);
  }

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
              // 720 wide is DVD's width: 480p, whatever the height after cropping.
              : w >= 700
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
        // Not loaded with the page: every episode has it, found when picked (TorrentAuto).
        Provider.torrent => () async => const <Episode>[],
      };

  /// One player's episodes again (it failed before), with its links merged into [episodes].
  /// Returns how many episodes got its links.
  static Future<int> retry(Provider p, String embed, List<Episode> episodes) async {
    final more = await loader(p, embed)();
    return _join(p, more, {for (final e in episodes) e.id: e});
  }

  /// [p]'s links loaded again, in place of the ones the episodes have (KINOGO's are good only
  /// from the address that took them and for an hour: after the connection changed they answered
  /// 404 while the site played). The number of episodes that got new ones.
  static Future<int> refresh(Provider p, String embed, List<Episode> episodes) async {
    final more = {for (final e in await loader(p, embed)()) e.id: e};
    var n = 0;
    for (final ex in episodes) {
      final fresh = more[ex.id]?.sources.where((x) => x.provider == p).toList();
      if (fresh == null || fresh.isEmpty) continue;
      final i = ex.sources.indexWhere((x) => x.provider == p);
      ex.sources.removeWhere((x) => x.provider == p);
      ex.sources.insertAll(i < 0 ? ex.sources.length : i, fresh);
      n++;
    }
    return n;
  }

  /// [l] has [p]'s own links. The site's ACDN tab may show CCDN's player for a while (17.12):
  /// then the list has only CCDN's, and ACDN counts as not loaded (tried again), not as having no
  /// such episode: a series' 2-1 was "ACDN: нет этой серии" while the site played it (20.12).
  static bool _has(Provider p, List<Episode>? l) => l != null && l.any((e) => e.sources.any((x) => x.provider == p));

  static int _join(Provider p, List<Episode> more, Map<String, Episode> into) {
    more = [for (final e in more) if (e.sources.any((x) => x.provider == p)) e];
    var added = 0;
    for (final ep in more) {
      final ex = into[ep.id];
      if (ex == null) continue;
      if (ex.sources.any((x) => x.provider == p && !x.placeholder)) continue;
      final at = ex.sources.indexWhere((x) => x.provider == p && x.placeholder);
      ex.sources.removeWhere((x) => x.provider == p && x.placeholder);
      // In the place the placeholder had: the menu keeps its order.
      ex.sources.insertAll(at < 0 ? ex.sources.length : at, ep.sources.where((x) => x.provider == p));
      added++;
    }
    // It loaded: an episode it hasn't is "no such episode" now, not "didn't load".
    if (more.isNotEmpty) {
      for (final ex in into.values) {
        for (var i = 0; i < ex.sources.length; i++) {
          final x = ex.sources[i];
          if (x.provider == p && x.failed) ex.sources[i] = EpisodeSource(provider: p, embed: x.embed, missing: true);
        }
      }
    }
    return added;
  }

  /// [film]: a film, not a series: with every player out of reach it still gets TORRENT.
  static Future<StreamContent> load(MediaDetail d, {bool film = false}) async {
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
    // "Ищу видео" waits for the players only a little past the first that found something: one
    // that doesn't answer (kinoton without a VPN: three tries of 16 s) held the page some 45 s
    // while CCDN and ACDN had answered in 1.5 (19.12). A late one joins the menu when it comes.
    final running = [for (final p in players) safe(loader(p.$1, p.$2))];
    final results = List<List<Episode>?>.filled(players.length, null);
    final finished = List<bool>.filled(players.length, false);
    final first = Completer<void>();
    for (var i = 0; i < running.length; i++) {
      running[i].then((r) {
        results[i] = r;
        finished[i] = true;
        if (r != null && r.isNotEmpty && !first.isCompleted) first.complete();
      });
    }
    await Future.any([
      Future.wait(running),
      first.future.then((_) => Future.delayed(const Duration(milliseconds: 1500))),
    ]);
    final pending = <Provider, Future<List<Episode>?>>{
      for (var i = 0; i < players.length; i++)
        if (!finished[i]) players[i].$1: running[i]
    };
    if (pending.isNotEmpty) Diag.log('source', 'not-waited', {'providers': [for (final p in pending.keys) p.name]});
    final lists = results.whereType<List<Episode>>().where((l) => l.isNotEmpty).toList();
    // A player that answers with a refusal: usually it doesn't let in the address of a VPN.
    final onlyTorrent = lists.isEmpty && film && players.isNotEmpty && Torrents.supported;
    if (onlyTorrent) {
      Diag.log('source', 'only-torrent', {'refused': refused});
      lists.add([Episode(season: 0, number: '1', title: '', sources: [])]);
    }
    if (lists.isEmpty) throw refused ? SiteError.refused : SiteError.noStream;
    final failed = [
      for (var i = 0; i < players.length; i++)
        if (!_has(players[i].$1, results[i])) players[i]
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
    // Every player stays in every episode's menu: one that loaded but hasn't this episode is
    // there as "no such episode", and the menu keeps the site's order of players.
    for (final (p, embed) in players) {
      for (final ep in all) {
        if (!ep.sources.any((x) => x.provider == p)) ep.sources.add(EpisodeSource(provider: p, embed: embed, missing: true));
      }
    }
    // The same players in the same order for every title and on every device: one the site has
    // no player of for this title is there too, as missing (empty embed), and so is TORRENT where
    // this build has no engine yet. A menu that changed from film to film hid players.
    const order = [Provider.collaps, Provider.alloha, Provider.kinoton, Provider.veon];
    for (final ep in all) {
      for (final p in order) {
        if (!ep.sources.any((x) => x.provider == p)) ep.sources.add(EpisodeSource(provider: p, embed: '', missing: true));
      }
      ep.sources.sort((a, b) => order.indexOf(a.provider).compareTo(order.indexOf(b.provider)));
      // The trackers, last: the release and the file of this episode are found when it's picked.
      // First when it is all there is: the others would each be tried again before it.
      ep.sources.insert(onlyTorrent ? 0 : ep.sources.length,
          EpisodeSource(provider: Provider.torrent, embed: '', missing: !Torrents.supported));
    }
    if (failed.isNotEmpty) {
      () async {
        for (final (p, embed) in failed) {
          // Still loading: its own answer first.
          final still = pending[p];
          if (still != null) {
            final more = await still;
            if (_has(p, more)) {
              final added = _join(p, more!, merged);
              Diag.log('source', 'late', {'provider': p.name, 'added': added});
              if (added > 0) late.value++;
              continue;
            }
          }
          for (final wait in const [3, 10, 30, 90]) {
            await Future.delayed(Duration(seconds: wait));
            if (!all.any((e) => e.sources.any((x) => x.provider == p && x.failed))) break;
            final more = await safe(loader(p, embed));
            if (!_has(p, more)) continue;
            final added = _join(p, more!, merged);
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
