import 'dart:convert';

import 'diag.dart';
import 'library.dart';
import 'net.dart';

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
