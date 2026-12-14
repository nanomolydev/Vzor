import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'dart:convert';
import 'dart:io';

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
  });

  MediaItem media;
  WatchStatus status;
  MediaKind kind;
  double added;
  double updated;
  int? totalEpisodes;

  Map<String, dynamic> toJson() => {
        'media': media.toJson(),
        'status': status.name,
        'kind': kind.name,
        'added': added,
        'updated': updated,
        if (totalEpisodes != null) 'totalEpisodes': totalEpisodes,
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
  EpisodeProgress({required this.position, required this.duration, this.updated, this.resume});
  final double position;
  final double duration;
  final double? updated;

  /// Where the viewer really was before marking the episode watched by hand, so unmarking restores it.
  final double? resume;

  double get fraction => duration > 0 ? (position / duration).clamp(0, 1).toDouble() : 0;
  bool get watched => duration > 0 && position / duration > 0.92;

  Map<String, dynamic> toJson() =>
      {'position': position, 'duration': duration, if (updated != null) 'updated': updated, if (resume != null) 'resume': resume};

  static EpisodeProgress? fromJson(Object? j) {
    if (j is! Map) return null;
    return EpisodeProgress(
      position: (j['position'] as num?)?.toDouble() ?? 0,
      duration: (j['duration'] as num?)?.toDouble() ?? 0,
      updated: (j['updated'] as num?)?.toDouble(),
      resume: (j['resume'] as num?)?.toDouble(),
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
    progress[key(media.url, episode.id)] = EpisodeProgress(position: position, duration: duration, updated: now);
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

  WatchEntry? entry(String mediaUrl) => entries.where((e) => e.media.url == mediaUrl).firstOrNull;

  void setWatched(MediaItem media, List<Episode> episodes, bool watched) {
    for (final ep in episodes) {
      final k = key(media.url, ep.id);
      final old = progress[k];
      if (watched) {
        if (old?.watched ?? false) continue;
        final d = (old?.duration ?? 0) > 1 ? old!.duration : (ep.duration > 0 ? ep.duration : 1.0);
        final at = old != null && old.position > 10 ? old.position : null;
        progress[k] = EpisodeProgress(position: d, duration: d, updated: nowRef(), resume: at);
      } else if (old?.resume != null && old!.duration > 1) {
        // Unmarked by hand: back to where playback really stopped.
        progress[k] = EpisodeProgress(position: old.resume!, duration: old.duration, updated: nowRef());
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
      .fold(0.0, (a, e) => a + (e.value.duration > 1 ? e.value.position.clamp(0, e.value.duration) : 0));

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
