import 'package:flutter/foundation.dart';

import 'dart:convert';

import 'diag.dart';
import 'library.dart';
import 'net.dart';
import 'site.dart' show SiteClient;

class SoundtrackTrack {
  SoundtrackTrack({required this.title, required this.artist, required this.seconds, this.preview, this.link});
  final String title, artist;
  final int seconds;

  /// Deezer's 30-second piece (an MP3 link), free to play.
  final String? preview;
  final String? link;

  Map<String, dynamic> toJson() => {'t': title, 'a': artist, 's': seconds, 'p': preview, 'l': link};
  factory SoundtrackTrack.fromJson(Map j) => SoundtrackTrack(
      title: '${j['t']}', artist: '${j['a']}', seconds: (j['s'] as num?)?.toInt() ?? 0, preview: j['p'] as String?, link: j['l'] as String?);
}

class Soundtrack {
  Soundtrack({required this.album, required this.cover, required this.link, required this.tracks});
  final String album, cover, link;
  final List<SoundtrackTrack> tracks;

  Map<String, dynamic> toJson() => {'album': album, 'cover': cover, 'link': link, 'tracks': tracks.map((t) => t.toJson()).toList()};
  factory Soundtrack.fromJson(Map j) => Soundtrack(
      album: '${j['album']}',
      cover: '${j['cover']}',
      link: '${j['link']}',
      tracks: [for (final t in (j['tracks'] as List? ?? const []).whereType<Map>()) SoundtrackTrack.fromJson(t)]);

  /// The film's soundtrack album: its original title from Wikidata (by the Russian one and the
  /// year), then that album on Deezer. Music sites know films by their original titles only (the
  /// Russian ones found nothing), and the per-episode song lists (TuneFind, WhatSong) sit behind a
  /// check. Kept on disk, "none" too, for a week.
  static Future<Soundtrack?> find(String url, String title, String year) async {
    final cache = (DiskStore.load('soundtracks') as Map?)?.cast<String, dynamic>() ?? {};
    final hit = cache[url];
    if (hit is Map && DateTime.now().millisecondsSinceEpoch - ((hit['at'] as num?) ?? 0) < const Duration(days: 7).inMilliseconds) {
      return hit['s'] is Map ? Soundtrack.fromJson(hit['s'] as Map) : null;
    }
    Soundtrack? found;
    try {
      final original = await _original(title, RegExp(r'(19|20)\d\d').firstMatch(year)?.group(0));
      if (original != null) found = await _deezer(original);
      Diag.log('soundtrack', 'found', {'title': title, 'original': original, 'album': found?.album, 'tracks': found?.tracks.length});
    } catch (e) {
      Diag.log('soundtrack', 'failed', {'title': title, 'error': '$e'});
      return null; // not cached: tried again next time
    }
    cache[url] = {'at': DateTime.now().millisecondsSinceEpoch, 's': found?.toJson()};
    DiskStore.save('soundtracks', cache);
    return found;
  }

  static const _ua = {'User-Agent': 'VzorApp/2 (soundtracks)'};

  static Future<dynamic> _json(String url) async {
    final r = await Net.get(url, headers: _ua);
    if (r.status != 200) throw Exception('${Uri.parse(url).host}: ${r.status}');
    return jsonDecode(r.body);
  }

  /// Films, series, animated ones, miniseries (Wikidata's "instance of").
  static const _kinds = {'Q11424', 'Q5398426', 'Q202866', 'Q581714', 'Q1259759', 'Q24856', 'Q117467246', 'Q526877', 'Q24862'};

  static Future<String?> _original(String title, String? year) async {
    final name = title.split(RegExp(r'\s*/\s*')).first.trim();
    final s = await _json('https://www.wikidata.org/w/api.php?action=wbsearchentities&format=json&language=ru&uselang=ru'
        '&type=item&limit=7&search=${Uri.encodeQueryComponent(name)}');
    final ids = [for (final x in (s['search'] as List? ?? const [])) '${x['id']}'];
    if (ids.isEmpty) return null;
    final e = await _json('https://www.wikidata.org/w/api.php?action=wbgetentities&format=json&props=labels|claims'
        '&languages=en&ids=${ids.join('|')}');
    for (final id in ids) {
      final ent = e['entities']?[id];
      if (ent is! Map) continue;
      final claims = (ent['claims'] as Map?) ?? const {};
      String? value(Map c, String k) => (c['mainsnak']?['datavalue']?['value'] as Map?)?[k]?.toString();
      final kinds = {for (final c in (claims['P31'] as List? ?? const []).whereType<Map>()) value(c, 'id')};
      if (kinds.intersection(_kinds).isEmpty) continue;
      final years = [for (final c in (claims['P577'] as List? ?? const []).whereType<Map>()) (value(c, 'time') ?? '').padRight(5).substring(1, 5)];
      if (year != null && years.isNotEmpty && !years.contains(year)) continue;
      final en = ent['labels']?['en']?['value'] as String?;
      if (en != null && en.isNotEmpty) return en;
    }
    return null;
  }

  static Future<Soundtrack?> _deezer(String name) async {
    final want = name.toLowerCase();
    bool fits(String album) {
      final t = album.toLowerCase();
      final at = t.indexOf(want);
      if (at < 0 || (at > 0 && RegExp(r'[a-z0-9]').hasMatch(t[at - 1]))) return false;
      // "Ted (Original…)" is Ted's; "Ted Lasso: Season 1" is not: after the title comes a bracket,
      // a colon, a comma, a dash or the album's own words, never another word of a name.
      final rest = t.substring(at + want.length).trimLeft();
      if (rest.isNotEmpty && !RegExp(r'^([(\[:,\-\u2013\u2014]|soundtrack|original|score|music|ost\b|vol)').hasMatch(rest)) {
        return false;
      }
      return RegExp(r'soundtrack|score|music from|motion picture|original series').hasMatch(t);
    }

    for (final q in ['$name soundtrack', '$name original score']) {
      final r = await _json('https://api.deezer.com/search/album?limit=15&q=${Uri.encodeQueryComponent(q)}');
      final albums = [for (final a in (r['data'] as List? ?? const []).whereType<Map>()) if (fits('${a['title']}')) a];
      if (albums.isEmpty) continue;
      // The fullest one (the score with most tracks, not a one-song single).
      albums.sort((a, b) => ((b['nb_tracks'] as num?) ?? 0).compareTo((a['nb_tracks'] as num?) ?? 0));
      final a = albums.first;
      final t = await _json('https://api.deezer.com/album/${a['id']}/tracks?limit=100');
      final tracks = [
        for (final x in (t['data'] as List? ?? const []).whereType<Map>())
          SoundtrackTrack(
            title: '${x['title']}',
            artist: '${x['artist']?['name'] ?? ''}',
            seconds: (x['duration'] as num?)?.toInt() ?? 0,
            preview: (x['preview'] as String?)?.isEmpty ?? true ? null : x['preview'] as String,
            link: x['link'] as String?,
          )
      ];
      if (tracks.isEmpty) continue;
      return Soundtrack(album: '${a['title']}', cover: '${a['cover_medium'] ?? a['cover'] ?? ''}', link: '${a['link'] ?? ''}', tracks: tracks);
    }
    return null;
  }
}

/// Tracks khinsider album slug found for a Soundtrack, cached so the UI can skip re-searching.
class KhinsiderResult {
  KhinsiderResult({required this.slug, required this.tracks});
  final String slug;
  final List<KhTrack> tracks;
}

class KhTrack {
  const KhTrack({required this.path, required this.title});
  final String path, title;
}

/// Full MP3 tracks from khinsider.com (game and some film and anime soundtracks), its pages read
/// through the app's web views as a browser reads them.
class KhinsiderClient {
  static const _base = 'https://downloads.khinsider.com';

  /// Words of a name for comparing: lower case, letters and digits only, without the words every
  /// soundtrack album has.
  @visibleForTesting
  static Set<String> words(String s) {
    const common = {'the', 'a', 'of', 'and', 'original', 'motion', 'picture', 'soundtrack', 'music', 'from',
        'score', 'ost', 'series', 'television', 'tv', 'inspired', 'by', 'album', 'mp3', 'flac', 'vol', 'deluxe', 'edition'};
    return {
      for (final w in s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9а-яё]+'), ' ').split(' '))
        if (w.isNotEmpty && !common.contains(w)) w
    };
  }

  /// How alike two names are (0..1): the shared words over the longer name's, so one word in
  /// common is not enough ("The Boys" is not the game "Boys Be...").
  @visibleForTesting
  static double likeness(String want, String got) {
    final w = words(want), g = words(got);
    if (w.isEmpty || g.isEmpty) return 0;
    return w.where(g.contains).length / (w.length > g.length ? w.length : g.length);
  }

  /// The album on khinsider for [albumName] (its English name from Deezer); null when khinsider
  /// has none like it: the first result of a search is often another film's (it took that one and
  /// saved its first track under the name asked for).
  static Future<KhinsiderResult?> find(String albumName) async {
    if (!SiteClient.hasWebView) return null;
    final query = words(albumName).join(' ');
    if (query.isEmpty) return null;
    final html = await SiteClient.shared.fetch('$_base/search?search=${Uri.encodeQueryComponent(query)}').timeout(const Duration(seconds: 45));
    final slug = albumSlug(html, albumName);
    if (slug == null) {
      Diag.log('soundtrack', 'kh-none', {'album': albumName, 'query': query});
      return null;
    }
    final albumHtml = await SiteClient.shared.fetch('$_base/$slug').timeout(const Duration(seconds: 45));
    final tracks = parseTracks(albumHtml);
    Diag.log('soundtrack', 'kh-found', {'album': albumName, 'slug': slug, 'tracks': tracks.length});
    return tracks.isEmpty ? null : KhinsiderResult(slug: slug, tracks: tracks);
  }

  /// The direct link of a track's MP3, from its page.
  static Future<String?> trackUrl(String path) async {
    if (!SiteClient.hasWebView) return null;
    final html = await SiteClient.shared.fetch('$_base$path').timeout(const Duration(seconds: 45));
    return _parseCdnUrl(html);
  }

  /// The search result most like [want] (by the words of its name), when like enough.
  @visibleForTesting
  static String? albumSlug(String html, String want) {
    final re = RegExp(r'href="/((?:[a-z-]+)-soundtracks/album/[^"]+)"');
    String? best;
    var bestScore = 0.0;
    for (final m in re.allMatches(html)) {
      final slug = m.group(1)!;
      final score = likeness(want, slug.split('/').last.replaceAll('-', ' '));
      if (score > bestScore) {
        best = slug;
        bestScore = score;
      }
    }
    return bestScore >= 0.6 ? best : null;
  }

  /// The album's tracks, each once (its page names each by two links: the number and the title).
  @visibleForTesting
  static List<KhTrack> parseTracks(String html) {
    final re = RegExp(r'href="(/[a-z-]+-soundtracks/album/[^"]+\.mp3)"[^>]*>\s*([^<]+?)\s*</a>');
    final seen = <String, KhTrack>{};
    for (final m in re.allMatches(html)) {
      final title = _unescape(m.group(2)!);
      // The first link of a track is its number ("1."), the second its title.
      if (RegExp(r'^\d+\.?$').hasMatch(title) || RegExp(r'^\d+:\d\d$').hasMatch(title)) continue;
      seen.putIfAbsent(m.group(1)!, () => KhTrack(path: m.group(1)!, title: title));
    }
    return seen.values.toList();
  }

  /// The track of [kh] that is [title]; null when none is (not some other track instead).
  static KhTrack? trackFor(List<KhTrack> tracks, String title) {
    KhTrack? best;
    var bestScore = 0.0;
    for (final k in tracks) {
      final score = likeness(title, k.title);
      if (score > bestScore) {
        best = k;
        bestScore = score;
      }
    }
    return bestScore >= 0.6 ? best : null;
  }

  static String? _parseCdnUrl(String html) {
    final re = RegExp(r'href="(https://[^"]+\.mp3[^"]*)"');
    return re.firstMatch(html)?.group(1);
  }

  static String _unescape(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#039;', "'");
}

/// Searches archive.org for a track MP3 when khinsider has none.
/// Uses plain HTTP (no Cloudflare) so works on all platforms.
/// Finds a full MP3 on musify.club for tracks khinsider does not have.
/// Uses SiteClient (WebView) because musify blocks plain HTTP requests.
/// Finds a track stream on SoundCloud via the web search page (WebView).
/// SoundCloud embeds track data as JSON in the page's hydration script.
class MusifyClient {
  static const _base = 'https://musify.club';

  /// Direct CDN download URL, or null when not found.
  static Future<String?> trackUrl(String title, String artist) async {
    if (!SiteClient.hasWebView) return null;
    try {
      final q = Uri.encodeQueryComponent([if (artist.isNotEmpty) artist, title].join(' '));
      final html = await SiteClient.shared.fetch('$_base/search?searchText=$q');
      return _parseDownloadLink(html, title);
    } catch (_) {
      return null;
    }
  }

  static String? _parseDownloadLink(String html, String title) {
    // musify.club: <a href="/dl/music/NNN.mp3"> inside each search result row
    final dlRe = RegExp(r'href="(/dl/[^"]+\.mp3)"');
    final links = dlRe.allMatches(html).map((m) => m.group(1)!).toList();
    if (links.isEmpty) return null;
    final want = KhinsiderClient.words(title).toSet();
    int bestIdx = 0;
    int bestScore = -1;
    for (int i = 0; i < links.length; i++) {
      final pos = html.indexOf(links[i]);
      final ctx = html.substring((pos - 400).clamp(0, html.length), pos + 10);
      final score = KhinsiderClient.words(ctx).where(want.contains).length;
      if (score > bestScore) { bestScore = score; bestIdx = i; }
    }
    return '$_base' + links[bestIdx];
  }
}

class ArchiveClient {
  static const _search = 'https://archive.org/advancedsearch.php';
  static const _meta   = 'https://archive.org/metadata';
  static const _dl     = 'https://archive.org/download';

  /// Direct MP3 URL for [artist] + [title], or null when not found.
  static Future<String?> trackUrl(String title, String artist) async {
    final q = [if (artist.isNotEmpty) artist, title].join(' ');
    final uri = Uri.parse(_search).replace(queryParameters: {
      'q': q,
      'fl[]': 'identifier',
      'rows': '8',
      'output': 'json',
      'mediatype': 'audio',
    });
    try {
      final r = await Net.get(uri.toString());
      if (r.status != 200) return null;
      final ids = RegExp(r'"identifier"s*:s*"([^"]+)"').allMatches(r.body).map((m) => m.group(1)!).toList();
      for (final id in ids) {
        final url = await _mp3For(id, title);
        if (url != null) return url;
      }
    } catch (_) {}
    return null;
  }

  static Future<String?> _mp3For(String id, String title) async {
    try {
      final r = await Net.get('$_meta/$id/files');
      if (r.status != 200) return null;
      final re = RegExp(r'"name"s*:s*"([^"]+.mp3)"');
      final files = re.allMatches(r.body).map((m) => m.group(1)!).toList();
      if (files.isEmpty) return null;
      final want = KhinsiderClient.words(title).toSet();
      files.sort((a, b) {
        final sa = KhinsiderClient.words(a).where(want.contains).length;
        final sb = KhinsiderClient.words(b).where(want.contains).length;
        return sb.compareTo(sa);
      });
      return '$_dl/$id/' + Uri.encodeComponent(files.first);
    } catch (_) {
      return null;
    }
  }
}

/// Global notifier for the currently playing soundtrack preview track.
/// Updated by the soundtrack sheet; read by the player to show a track chip.
class SoundtrackPlayer extends ChangeNotifier {
  SoundtrackPlayer._();
  static final shared = SoundtrackPlayer._();

  SoundtrackTrack? _current;
  SoundtrackTrack? get current => _current;

  void set(SoundtrackTrack? t) {
    if (_current == t) return;
    _current = t;
    notifyListeners();
  }
}
