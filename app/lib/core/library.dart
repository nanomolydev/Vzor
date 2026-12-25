import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'dart:convert';
import 'dart:io';
import 'dart:math' show max;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'models.dart';

/// Swift's Date encodes as seconds since 2001-01-01; the cloud copy is shared with the iOS app, so we keep that clock.
double nowRef() => DateTime.now().microsecondsSinceEpoch / 1e6 - 978307200;
DateTime refToDate(double v) => DateTime.fromMicrosecondsSinceEpoch(((v + 978307200) * 1e6).round());
double ms(double? v) => ((v ?? -1e12) * 1000).roundToDouble();

class DiskStore {
  static Directory? _dir;

  static Future<void> init() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/Vzor');
    // Up to 2.9.16 the data (library, history, downloads) was in "KinoGo", the app's old name:
    // moved over once, in one step, so nothing is lost or left behind.
    final old = Directory('${base.path}/KinoGo');
    if (!dir.existsSync() && old.existsSync()) {
      try {
        old.renameSync(dir.path);
      } catch (_) {
        _dir = old;
        return;
      }
    }
    _dir = dir..createSync(recursive: true);
  }

  static Directory get dir => _dir!;

  static dynamic load(String name) {
    try {
      final f = File('${dir.path}/$name.json');
      if (!f.existsSync()) return null;
      return jsonDecode(f.readAsStringSync());
    } catch (_) {
      return null;
    }
  }

  static void save(String name, Object value) {
    try {
      final f = File('${dir.path}/$name.json.tmp');
      f.writeAsStringSync(jsonEncode(value));
      f.renameSync('${dir.path}/$name.json');
    } catch (_) {}
  }
}

enum WatchStatus {
  watching('Смотрю', CupertinoIcons.play_circle_fill, Color(0xFFFF5A36)),
  planned('Буду смотреть', CupertinoIcons.bookmark_fill, Colors.blue),
  completed('Просмотрено', CupertinoIcons.checkmark_circle_fill, Colors.green),
  dropped('Брошено', CupertinoIcons.xmark_circle_fill, Colors.grey);

  const WatchStatus(this.title, this.icon, this.color);
  final String title;
  final IconData icon;
  final Color color;

  static WatchStatus? parse(String? s) => WatchStatus.values.where((v) => v.name == s).firstOrNull;
}

enum MediaKind {
  movie('Фильмы'),
  series('Сериалы'),
  anime('Аниме'),
  cartoon('Мультфильмы'),
  documentary('Документальные');

  const MediaKind(this.title);
  final String title;

  static MediaKind parse(String? s) => MediaKind.values.where((v) => v.name == s).firstOrNull ?? MediaKind.movie;

  static MediaKind of(MediaItem m) {
    final g = m.genre.toLowerCase();
    if (g.contains('аниме')) return MediaKind.anime;
    if (g.contains('мульт')) return MediaKind.cartoon;
    if (g.contains('документ')) return MediaKind.documentary;
    return m.isSeries ? MediaKind.series : MediaKind.movie;
  }
}

class LibraryEntry {
  LibraryEntry({
    required this.media,
    required this.status,
    required this.kind,
    required this.added,
    required this.updated,
    this.totalEpisodes,
    this.stars,
  });

  MediaItem media;
  WatchStatus status;
  MediaKind kind;
  double added;
  double updated;
  int? totalEpisodes;

  /// The viewer's own mark, 1 to 10; 0 when taken back, null when never given (or saved by an
  /// older version, which leaves it out: see SyncPayload.merge).
  int? stars;

  LibraryEntry withStars(int? s) => LibraryEntry(
      media: media, status: status, kind: kind, added: added, updated: updated, totalEpisodes: totalEpisodes, stars: s);

  Map<String, dynamic> toJson() => {
        'media': media.toJson(),
        'status': status.name,
        'kind': kind.name,
        'added': added,
        'updated': updated,
        if (totalEpisodes != null) 'totalEpisodes': totalEpisodes,
        if (stars != null) 'stars': stars,
      };

  static LibraryEntry? fromJson(Object? j) {
    if (j is! Map) return null;
    final s = WatchStatus.parse(j['status'] as String?);
    if (s == null || j['media'] is! Map) return null;
    return LibraryEntry(
      media: MediaItem.fromJson((j['media'] as Map).cast<String, dynamic>()),
      status: s,
      kind: MediaKind.parse(j['kind'] as String?),
      added: (j['added'] as num?)?.toDouble() ?? 0,
      updated: (j['updated'] as num?)?.toDouble() ?? 0,
      totalEpisodes: (j['totalEpisodes'] as num?)?.toInt(),
      stars: (j['stars'] as num?)?.toInt(),
    );
  }
}

/// Tombstones remember deletions so another device's old copy doesn't bring an item back.
class Tombstones {
  static Map<String, double> all = {};

  static void load() {
    final j = DiskStore.load('tombstones');
    if (j is Map) all = {for (final e in j.entries) '${e.key}': (e.value as num).toDouble()};
  }

  static void mark(String key) {
    all[key] = nowRef();
    DiskStore.save('tombstones', all);
  }

  static void replace(Map<String, double> v) {
    all = Map.of(v);
    DiskStore.save('tombstones', all);
  }
}

class Library extends ChangeNotifier {
  Library._();
  static final shared = Library._();

  Map<String, LibraryEntry> entries = {};
  VoidCallback? onChange;

  void load() {
    final j = DiskStore.load('library');
    if (j is Map) {
      entries = {
        for (final e in j.entries)
          if (LibraryEntry.fromJson(e.value) case final v?) '${e.key}': v
      };
    }
  }

  WatchStatus? status(String url) => entries[url]?.status;

  void set(MediaItem media, WatchStatus? status) {
    if (status == null) {
      entries.remove(media.url);
      Tombstones.mark('l:${media.url}');
      _save();
      return;
    }
    final now = nowRef();
    final e = entries[media.url] ??
        LibraryEntry(media: media, status: status, kind: MediaKind.of(media), added: now, updated: now);
    e.status = status;
    e.updated = now;
    _merge(e, media);
    entries[media.url] = e;
    _save();
  }

  /// The viewer's own mark of a title, 1 to 10; 0: none.
  int stars(String url) => entries[url]?.stars ?? 0;

  /// Marks a title (0 takes the mark back). One not in the list yet goes there as watched.
  void rate(MediaItem media, int stars) {
    final e = entries[media.url];
    if (e == null && stars == 0) return;
    if (e == null) {
      final now = nowRef();
      entries[media.url] = LibraryEntry(
          media: media, status: WatchStatus.completed, kind: MediaKind.of(media), added: now, updated: now, stars: stars);
    } else {
      e.stars = stars;
      e.updated = nowRef();
    }
    _save();
  }

  /// Titles brought from another app, saved at once. What is here already keeps its status and mark
  /// (only "planned" gives way to a newer one). New ones go after what the viewer touched here, not
  /// above it. Returns how many were new.
  int takeIn(List<({MediaItem media, WatchStatus status, int stars})> list) {
    var added = 0;
    final now = nowRef();
    var at = entries.values.fold(now, (double a, e) => e.updated < a ? e.updated : a);
    for (final x in list) {
      final e = entries[x.media.url];
      if (e == null) {
        added++;
        at -= 1;
        // Removed here once: older than that removal, it would be taken away again by the sync.
        final when = Tombstones.all.containsKey('l:${x.media.url}') ? now : at;
        entries[x.media.url] = LibraryEntry(
            media: x.media, status: x.status, kind: MediaKind.of(x.media), added: when, updated: when, stars: x.stars > 0 ? x.stars : null);
        continue;
      }
      final status = e.status == WatchStatus.planned ? x.status : e.status;
      final stars = e.stars ?? (x.stars > 0 ? x.stars : null);
      if (status == e.status && stars == e.stars) continue;
      e.status = status;
      e.stars = stars;
      e.updated = now;
    }
    _save();
    return added;
  }

  void startedWatching(MediaItem media) {
    final s = entries[media.url]?.status;
    if (s == WatchStatus.completed || s == WatchStatus.watching) {
      entries[media.url]!.updated = nowRef();
      _save();
      return;
    }
    set(media, WatchStatus.watching);
  }

  void refresh(MediaItem media, {int? totalEpisodes}) {
    final e = entries[media.url];
    if (e == null) return;
    _merge(e, media);
    if (totalEpisodes != null) e.totalEpisodes = totalEpisodes;
    _save();
  }

  void _merge(LibraryEntry e, MediaItem m) {
    final old = e.media;
    e.media = MediaItem(
      url: old.url,
      title: m.title.isNotEmpty ? m.title : old.title,
      year: m.year.isNotEmpty ? m.year : old.year,
      poster: m.poster.isNotEmpty ? m.poster : old.poster,
      thumb: m.thumb.isNotEmpty ? m.thumb : old.thumb,
      info: m.info.isNotEmpty ? m.info : old.info,
      genre: m.genre.isNotEmpty ? m.genre : old.genre,
      kp: m.kp.isNotEmpty ? m.kp : old.kp,
      summary: m.summary.isNotEmpty ? m.summary : old.summary,
    );
    e.kind = MediaKind.of(e.media);
  }

  void replace(Map<String, LibraryEntry> v) {
    entries = v;
    DiskStore.save('library', entries.map((k, e) => MapEntry(k, e.toJson())));
    notifyListeners();
  }

  void _save() {
    DiskStore.save('library', entries.map((k, e) => MapEntry(k, e.toJson())));
    notifyListeners();
    onChange?.call();
  }
}

class EpisodeRef {
  EpisodeRef({required this.season, required this.number, required this.title, this.duration = 0, this.poster});
  final int season;
  final String number;
  final String title;
  final double duration;
  final String? poster;

  factory EpisodeRef.of(Episode e) =>
      EpisodeRef(season: e.season, number: e.number, title: e.title, duration: e.duration, poster: e.poster);

  String get id => '$season-$number';
  bool get isMovie => season == 0;
  String get shortLabel => isMovie ? 'Фильм' : 'S$season E$number';
  String get longLabel => isMovie ? title : '$season сезон, $number серия';

  Map<String, dynamic> toJson() => {
        'season': season,
        'number': number,
        'title': title,
        'duration': duration,
        if (poster != null) 'poster': poster,
        'sources': const [],
      };

  static EpisodeRef? fromJson(Object? j) {
    if (j is! Map) return null;
    return EpisodeRef(
      season: (j['season'] as num?)?.toInt() ?? 0,
      number: '${j['number'] ?? '1'}',
      title: '${j['title'] ?? ''}',
      duration: (j['duration'] as num?)?.toDouble() ?? 0,
      poster: j['poster'] as String?,
    );
  }
}

class WatchEntry {
  WatchEntry({required this.media, required this.episode, required this.position, required this.duration, required this.updated});
  final MediaItem media;
  final EpisodeRef episode;
  final double position;
  final double duration;
  final double updated;

  String get id => media.url;
  double get progress => duration > 0 ? (position / duration).clamp(0, 1).toDouble() : 0;

  Map<String, dynamic> toJson() => {
        'media': media.toJson(),
        'episode': episode.toJson(),
        'position': position,
        'duration': duration,
        'updated': updated,
      };

  static WatchEntry? fromJson(Object? j) {
    if (j is! Map || j['media'] is! Map) return null;
    final ep = EpisodeRef.fromJson(j['episode']);
    if (ep == null) return null;
    return WatchEntry(
      media: MediaItem.fromJson((j['media'] as Map).cast<String, dynamic>()),
      episode: ep,
      position: (j['position'] as num?)?.toDouble() ?? 0,
      duration: (j['duration'] as num?)?.toDouble() ?? 0,
      updated: (j['updated'] as num?)?.toDouble() ?? 0,
    );
  }
}

class EpisodeProgress {
  EpisodeProgress({required this.position, required this.duration, this.updated, this.resume, this.times, this.parts});
  final double position;
  final double duration;
  final double? updated;

  /// Where the viewer really was before marking the episode watched by hand, so unmarking restores it.
  final double? resume;

  /// How many times it was watched whole, and which parts of it ([_split]ths, a bit each) were
  /// played since the last of them. Null when saved by a version that didn't count.
  final int? times, parts;

  static const _split = 40;
  static const _end = 0.92;

  /// Watched whole this many times. An old "watched" counts as once.
  int get viewings => times ?? (watched ? 1 : 0);

  /// The parts played so far; those of an old version are taken as played up to where it stopped.
  int get _played => parts ?? (watched ? 0 : _bits(0, fraction));

  static int _bits(double from, double to) {
    var m = 0;
    for (var i = (from * _split).floor(); i <= (to * _split).floor() && i < _split; i++) {
      m |= 1 << i;
    }
    return m;
  }

  /// This place, then [position]: what was played between them is kept (a jump plays nothing). At
  /// the end credits a viewing is counted when nearly all before them was played: another look at
  /// the last scenes, or the film clicked through, is not one.
  static EpisodeProgress next(EpisodeProgress? was, double position, double duration, double now) {
    final at = (position / duration).clamp(0, 1).toDouble();
    var played = was?._played ?? 0, times = was?.viewings ?? 0;
    if (at <= _end) {
      final from = (was?.position ?? 0).clamp(0, position).toDouble();
      played |= _bits(was != null && was.position <= position && position - from <= 30 ? from / duration : at, at);
    } else {
      const before = 36; // the parts before the end credits
      var n = 0;
      for (var i = 0; i < before; i++) {
        n += played >> i & 1;
      }
      if (n >= before * 0.8) times++;
      played = 0;
    }
    return EpisodeProgress(position: position, duration: duration, updated: now, times: times, parts: played);
  }

  EpisodeProgress withViewings(EpisodeProgress older) => EpisodeProgress(
      position: position, duration: duration, updated: updated, resume: resume, times: older.times, parts: older.parts);

  double get fraction => duration > 0 ? (position / duration).clamp(0, 1).toDouble() : 0;
  bool get watched => duration > 0 && position / duration > _end;

  Map<String, dynamic> toJson() => {
        'position': position,
        'duration': duration,
        if (updated != null) 'updated': updated,
        if (resume != null) 'resume': resume,
        if (times != null) 'times': times,
        if (parts != null) 'parts': parts,
      };

  static EpisodeProgress? fromJson(Object? j) {
    if (j is! Map) return null;
    return EpisodeProgress(
      position: (j['position'] as num?)?.toDouble() ?? 0,
      duration: (j['duration'] as num?)?.toDouble() ?? 0,
      updated: (j['updated'] as num?)?.toDouble(),
      resume: (j['resume'] as num?)?.toDouble(),
      times: (j['times'] as num?)?.toInt(),
      parts: (j['parts'] as num?)?.toInt(),
    );
  }
}

class WatchHistory extends ChangeNotifier {
  WatchHistory._();
  static final shared = WatchHistory._();

  List<WatchEntry> entries = [];
  Map<String, EpisodeProgress> progress = {};
  DateTime _lastSave = DateTime(2000);
  VoidCallback? onChange;

  void load() {
    final h = DiskStore.load('history2');
    if (h is List) entries = h.map(WatchEntry.fromJson).whereType<WatchEntry>().toList();
    final p = DiskStore.load('progress2');
    if (p is Map) {
      progress = {
        for (final e in p.entries)
          if (EpisodeProgress.fromJson(e.value) case final v?) '${e.key}': v
      };
    }
  }

  static String key(String mediaUrl, String episodeId) => '$mediaUrl#$episodeId';

  void record(MediaItem media, Episode episode, double position, double duration, {bool force = false}) {
    if (duration <= 30 || !position.isFinite || position <= 3) return;
    final now = nowRef();
    final k = key(media.url, episode.id);
    progress[k] = EpisodeProgress.next(progress[k], position, duration, now);
    entries.removeWhere((e) => e.media.url == media.url);
    entries.insert(0, WatchEntry(media: media, episode: EpisodeRef.of(episode), position: position, duration: duration, updated: now));
    if (entries.length > 300) entries = entries.sublist(0, 300);
    notifyListeners();
    // Saved on the device every 15 s; to the account every 2 minutes and when the player closes.
    if (force || DateTime.now().difference(_lastSave).inSeconds > 15) {
      save(share: force || DateTime.now().difference(_lastShared).inMinutes >= 2);
    }
  }

  EpisodeProgress? of(String mediaUrl, String episodeId) => progress[key(mediaUrl, episodeId)];

  /// Where to resume, or null when the episode is new or finished.
  double? resume(String mediaUrl, String episodeId) {
    final p = of(mediaUrl, episodeId);
    if (p == null || p.watched || p.position < 10) return null;
    return p.position;
  }

  bool watched(String mediaUrl, String episodeId) => of(mediaUrl, episodeId)?.watched ?? false;

  /// How many times the title was watched whole: the film, or every one of its [total] episodes.
  int viewings(String mediaUrl, int total) {
    final n = [
      for (final e in progress.entries)
        if (e.key.startsWith('$mediaUrl#') && e.value.viewings > 0) e.value.viewings
    ]..sort((a, b) => b.compareTo(a));
    return total > 0 && n.length >= total ? n[total - 1] : 0;
  }

  WatchEntry? entry(String mediaUrl) => entries.where((e) => e.media.url == mediaUrl).firstOrNull;

  void setWatched(MediaItem media, List<Episode> episodes, bool watched) {
    for (final ep in episodes) {
      final k = key(media.url, ep.id);
      final old = progress[k];
      if (watched) {
        if (old?.watched ?? false) continue;
        final d = (old?.duration ?? 0) > 1 ? old!.duration : (ep.duration > 0 ? ep.duration : 1.0);
        final at = old != null && old.position > 10 ? old.position : null;
        // The first time counts as watched once; a mark over a viewing begun again adds none.
        progress[k] =
            EpisodeProgress(position: d, duration: d, updated: nowRef(), resume: at, times: max(old?.viewings ?? 0, 1), parts: 0);
      } else if (old?.resume != null && old!.duration > 1) {
        // Unmarked by hand: back to where playback really stopped.
        progress[k] =
            EpisodeProgress(position: old.resume!, duration: old.duration, updated: nowRef(), times: max(old.viewings - 1, 0));
      } else if (old != null && old.viewings - (old.watched ? 1 : 0) > 0) {
        // Watched before too: only this time is taken back (or begun again), not the count.
        progress[k] = EpisodeProgress(
            position: 0, duration: old.duration, updated: nowRef(), times: old.viewings - (old.watched ? 1 : 0), parts: 0);
      } else {
        progress.remove(k);
        Tombstones.mark('p:$k');
      }
    }
    save();
  }

  int watchedCount(String mediaUrl) =>
      progress.entries.where((e) => e.key.startsWith('$mediaUrl#') && e.value.watched).length;

  double watchedSeconds([String? mediaUrl]) => progress.entries
      .where((e) => mediaUrl == null || e.key.startsWith('$mediaUrl#'))
      .fold(0.0, (a, e) {
        final v = e.value;
        if (v.duration <= 1) return a;
        // Every whole viewing, and the one under way.
        return a + v.viewings * v.duration + (v.watched && v.viewings > 0 ? 0 : v.position.clamp(0, v.duration));
      });

  void remove(WatchEntry entry) {
    entries.removeWhere((e) => e.id == entry.id);
    Tombstones.mark('h:${entry.id}');
    for (final k in progress.keys.where((k) => k.startsWith('${entry.media.url}#')).toList()) {
      Tombstones.mark('p:$k');
      progress.remove(k);
    }
    save();
  }

  void clear() {
    for (final e in entries) {
      Tombstones.mark('h:${e.id}');
    }
    for (final k in progress.keys) {
      Tombstones.mark('p:$k');
    }
    entries = [];
    progress = {};
    save();
  }

  void replace(List<WatchEntry> e, Map<String, EpisodeProgress> p) {
    entries = e;
    progress = p;
    _write();
    notifyListeners();
  }

  void _write() {
    DiskStore.save('history2', entries.map((e) => e.toJson()).toList());
    DiskStore.save('progress2', progress.map((k, v) => MapEntry(k, v.toJson())));
  }

  DateTime _lastShared = DateTime(2000);

  void save({bool share = true}) {
    _lastSave = DateTime.now();
    _write();
    notifyListeners();
    if (!share) return;
    _lastShared = DateTime.now();
    onChange?.call();
  }
}
