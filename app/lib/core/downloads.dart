import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'diag.dart';
import 'library.dart';
import 'models.dart';
import 'net.dart';
import 'progressive.dart';
import 'streams.dart';

enum DownloadState { queued, downloading, paused, done, failed }

class DownloadItem {
  DownloadItem({
    required this.id,
    required this.media,
    required this.episode,
    required this.provider,
    required this.embed,
    this.dubName,
    this.height,
    this.state = DownloadState.queued,
    this.written = 0,
    this.total = 0,
    required this.fileName,
    this.error,
    required this.added,
    this.transferURL,
  });

  final String id;
  final MediaItem media;
  final EpisodeRef episode;
  final Provider provider;
  final String embed;
  final String? dubName;
  final int? height;
  DownloadState state;
  int written;
  int total;
  final String fileName;
  String? error;
  final double added;

  /// Set when the file comes from another Vzor device in the local network.
  String? transferURL;

  /// The link the file downloads from, while it runs (for watching while it downloads).
  String? source;

  double get progress => total > 0 ? min(written / total, 1) : 0;
  String get label => [episode.isMovie ? 'Фильм' : episode.longLabel, provider.title, if (height != null) '${height}p', ?dubName]
      .join(' · ');

  Map<String, dynamic> toJson() => {
        'id': id,
        'media': media.toJson(),
        'episode': episode.toJson(),
        'provider': provider.name,
        'embed': embed,
        'dubName': dubName,
        'height': height,
        'state': state.name,
        'written': written,
        'total': total,
        'fileName': fileName,
        'error': error,
        'added': added,
        'transferURL': transferURL,
      };

  static DownloadItem? fromJson(Object? j) {
    if (j is! Map || j['media'] is! Map) return null;
    final ep = EpisodeRef.fromJson(j['episode']);
    if (ep == null) return null;
    return DownloadItem(
      id: j['id'],
      media: MediaItem.fromJson((j['media'] as Map).cast<String, dynamic>()),
      episode: ep,
      provider: Provider.values.where((p) => p.name == j['provider']).firstOrNull ?? Provider.collaps,
      embed: j['embed'] ?? '',
      dubName: j['dubName'],
      height: (j['height'] as num?)?.toInt(),
      state: DownloadState.values.where((s) => s.name == j['state']).firstOrNull ?? DownloadState.failed,
      written: (j['written'] as num?)?.toInt() ?? 0,
      total: (j['total'] as num?)?.toInt() ?? 0,
      fileName: j['fileName'],
      error: j['error'],
      added: (j['added'] as num?)?.toDouble() ?? 0,
      transferURL: j['transferURL'],
    );
  }
}

class DownloadCenter extends ChangeNotifier {
  DownloadCenter._();
  static final shared = DownloadCenter._();
  static const maxParallel = 2;

  List<DownloadItem> items = [];
  final _running = <String, _Job>{};
  late Directory folder;
  DateTime _lastSave = DateTime(2000);

  Future<void> load() async {
    folder = Directory('${DiskStore.dir.path}/Downloads')..createSync(recursive: true);
    final j = DiskStore.load('downloads');
    if (j is List) items = j.map(DownloadItem.fromJson).whereType<DownloadItem>().toList();
    for (final i in items) {
      if (i.state == DownloadState.downloading) i.state = DownloadState.queued;
      if (i.state != DownloadState.done) i.written = _partSize(i);
    }
    _pump();
  }

  int get activeCount => items.where((i) => i.state == DownloadState.downloading || i.state == DownloadState.queued).length;

  int get usedBytes => items.where((i) => i.state == DownloadState.done).fold(0, (a, i) => a + i.total);

  static String makeID(String mediaUrl, String episodeId) => '$mediaUrl#$episodeId';

  DownloadItem? item(String mediaUrl, String episodeId) =>
      items.where((i) => i.id == makeID(mediaUrl, episodeId)).firstOrNull;

  File file(DownloadItem i) => File('${folder.path}/${i.fileName}');
  File _part(DownloadItem i) => File('${folder.path}/${i.fileName}.part');
  int _partSize(DownloadItem i) => _part(i).existsSync() ? _part(i).lengthSync() : 0;

  /// What of the file is on disk now: the finished file, or the part still being written.
  File? diskFile(DownloadItem i) {
    for (final f in [file(i), _part(i)]) {
      if (f.existsSync()) return f;
    }
    return null;
  }

  /// The finished file for an episode, for offline playback.
  File? localFile(String mediaUrl, String episodeId) {
    final i = item(mediaUrl, episodeId);
    if (i == null || i.state != DownloadState.done) return null;
    final f = file(i);
    return f.existsSync() ? f : null;
  }

  void enqueue(MediaItem media, List<Episode> episodes, {required Provider provider, String? dubName, int? height}) {
    var added = 0;
    for (final e in episodes) {
      final src = e.sources.where((s) => s.provider == provider).firstOrNull;
      if (src == null) continue;
      final id = makeID(media.url, e.id);
      final existing = item(media.url, e.id);
      if (existing != null && existing.state != DownloadState.failed) continue;
      if (existing != null) _remove(existing);
      items.add(DownloadItem(
        id: id,
        media: media,
        episode: EpisodeRef.of(e),
        provider: provider,
        embed: src.embed,
        dubName: dubName,
        height: height,
        fileName: '${_rand()}.mp4',
        added: nowRef(),
      ));
      added++;
    }
    Diag.log('download', 'enqueue', {'media': media.title, 'count': added, 'provider': provider.name, 'height': height});
    _save(force: true);
    _pump();
  }

  /// Files offered by another Vzor device: downloaded straight from it.
  void enqueueTransfer(List<Map<String, dynamic>> files, String base, String pin) {
    for (final f in files) {
      final src = DownloadItem.fromJson(f['item']);
      if (src == null) continue;
      final existing = items.where((i) => i.id == src.id).firstOrNull;
      if (existing?.state == DownloadState.done) continue;
      if (existing != null) _remove(existing);
      items.add(DownloadItem(
        id: src.id,
        media: src.media,
        episode: src.episode,
        provider: src.provider,
        embed: src.embed,
        dubName: src.dubName,
        height: src.height,
        fileName: '${_rand()}.mp4',
        total: (f['size'] as num?)?.toInt() ?? 0,
        added: nowRef(),
        transferURL: '$base/file/${f['index']}?pin=$pin',
      ));
    }
    Diag.log('transfer', 'receive-enqueue', {'count': files.length});
    _save(force: true);
    _pump();
  }

  /// Adds a video file from disk (a file sent from another app).
  Future<bool> importFile(String path) async {
    try {
      final name = path.split(Platform.pathSeparator).last;
      final title = name.replaceAll(RegExp(r'\.(mp4|m4v|mov|mkv)$', caseSensitive: false), '');
      final fileName = '${_rand()}.mp4';
      await File(path).copy('${folder.path}/$fileName');
      final size = File('${folder.path}/$fileName').lengthSync();
      items.add(DownloadItem(
        id: 'import:${_rand()}',
        media: MediaItem(url: 'file:$title', title: title),
        episode: EpisodeRef(season: 0, number: '1', title: title),
        provider: Provider.collaps,
        embed: '',
        state: DownloadState.done,
        written: size,
        total: size,
        fileName: fileName,
        added: nowRef(),
      ));
      _save(force: true);
      return true;
    } catch (e) {
      Diag.log('download', 'import-failed', {'error': '$e'});
      return false;
    }
  }

  void pause(String id) {
    final i = items.where((x) => x.id == id).firstOrNull;
    if (i == null || (i.state != DownloadState.downloading && i.state != DownloadState.queued)) return;
    _running.remove(id)?.cancel();
    i.state = DownloadState.paused;
    _save(force: true);
    _pump();
  }

  void resume(String id) {
    final i = items.where((x) => x.id == id).firstOrNull;
    if (i == null || i.state == DownloadState.done || i.state == DownloadState.downloading) return;
    i.state = DownloadState.queued;
    i.error = null;
    _save(force: true);
    _pump();
  }

  void delete(String id) {
    final i = items.where((x) => x.id == id).firstOrNull;
    if (i == null) return;
    _remove(i);
    _save(force: true);
    _pump();
  }

  void deleteAll(String mediaUrl) {
    for (final i in items.where((x) => x.media.url == mediaUrl).toList()) {
      _remove(i);
    }
    _save(force: true);
    _pump();
  }

  void _remove(DownloadItem i) {
    _running.remove(i.id)?.cancel();
    items.remove(i);
    for (final f in [file(i), _part(i)]) {
      try {
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
  }

  void _pump() {
    for (final i in items) {
      if (_running.length >= maxParallel) break;
      if (i.state != DownloadState.queued || _running.containsKey(i.id)) continue;
      i.state = DownloadState.downloading;
      final job = _Job();
      _running[i.id] = job;
      _run(i, job);
    }
    notifyListeners();
  }

  Future<String?> _resolve(DownloadItem i) async {
    if (i.transferURL != null) return i.transferURL;
    try {
      final eps = await StreamResolver.loader(i.provider, i.embed)();
      final ep = eps.where((e) => e.id == i.episode.id).firstOrNull ?? (eps.length == 1 ? eps.first : null);
      final s = ep?.sources.where((s) => s.provider == i.provider).firstOrNull;
      if (s == null) return null;
      if (s.provider == Provider.collaps) return s.download;
      if (s.provider == Provider.veon) return await _firstAlive(s.files);
      final dub = s.dubs.where((d) => d.name == i.dubName).firstOrNull ?? s.dubs.firstOrNull;
      final vs = dub?.variants.where((v) => v.mp4 != null).toList() ?? [];
      if (vs.isEmpty) return null;
      final target = i.height ?? vs.first.height;
      return (vs.where((v) => v.height <= target).firstOrNull ?? vs.last).mp4;
    } catch (e) {
      Diag.log('download', 'resolve-failed', {'error': '$e'});
      return null;
    }
  }

  /// The first of [urls] that answers (VEON has dead copies of a file).
  static Future<String?> _firstAlive(List<String> urls) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      for (final u in urls) {
        try {
          final req = await client.getUrl(Uri.parse(u));
          req.headers.set('Range', 'bytes=0-0');
          Net.headers(Provider.veon).forEach(req.headers.set);
          final resp = await req.close().timeout(const Duration(seconds: 12));
          await resp.drain<void>();
          if (resp.statusCode == 200 || resp.statusCode == 206) return u;
        } catch (_) {}
      }
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _run(DownloadItem i, _Job job) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    job.client = client;
    var retries = 0;
    try {
      final url = await _resolve(i);
      if (job.cancelled) return;
      if (url == null) return _fail(i, 'Не удалось получить ссылку на файл');
      i.source = url;
      await ProgressiveServer.shared.ensure();
      while (!job.cancelled) {
        final part = _part(i);
        final offset = part.existsSync() ? part.lengthSync() : 0;
        try {
          final req = await client.getUrl(Uri.parse(url));
          if (i.transferURL == null) Net.headers(i.provider).forEach(req.headers.set);
          if (offset > 0) req.headers.set('Range', 'bytes=$offset-');
          final resp = await req.close();
          if (resp.statusCode == 416 && offset > 0) break;
          if (resp.statusCode != 200 && resp.statusCode != 206) {
            await resp.drain<void>();
            throw HttpException('HTTP ${resp.statusCode}');
          }
          final fromStart = resp.statusCode == 200;
          final len = resp.contentLength;
          i.total = fromStart ? len : (offset + max(len, 0));
          final sink = part.openWrite(mode: fromStart ? FileMode.write : FileMode.append);
          i.written = fromStart ? 0 : offset;
          var lastTick = DateTime.now();
          var lastBytes = i.written;
          try {
            await for (final chunk in resp) {
              if (job.cancelled) break;
              sink.add(chunk);
              i.written += chunk.length;
              final now = DateTime.now();
              final dt = now.difference(lastTick).inMilliseconds;
              if (dt > 700) {
                job.speed = (i.written - lastBytes) * 1000 / dt;
                lastTick = now;
                lastBytes = i.written;
                notifyListeners();
                _save();
              }
            }
          } finally {
            await sink.close();
          }
          if (job.cancelled) return;
          if (i.total > 0 && i.written < i.total) throw const HttpException('обрыв связи');
          break;
        } catch (e) {
          if (job.cancelled) return;
          retries++;
          Diag.log('download', 'retry', {'provider': i.provider.name, 'error': '$e', 'n': retries});
          if (retries > 6) return _fail(i, 'Загрузка прервалась: $e');
          await Future.delayed(Duration(seconds: min(30, 2 * retries)));
        }
      }
      if (job.cancelled) return;
      _part(i).renameSync(file(i).path);
      i.state = DownloadState.done;
      i.total = file(i).lengthSync();
      i.written = i.total;
      Diag.log('download', 'done', {'provider': i.provider.name, 'bytes': i.total});
    } finally {
      client.close(force: true);
      if (_running[i.id] == job) _running.remove(i.id);
      if (!job.cancelled) {
        _save(force: true);
        _pump();
      }
    }
  }

  void _fail(DownloadItem i, String text) {
    i.state = DownloadState.failed;
    i.error = text;
    Diag.log('download', 'failed', {'provider': i.provider.name, 'error': text});
  }

  double speed(String id) => _running[id]?.speed ?? 0;

  void _save({bool force = false}) {
    if (!force && DateTime.now().difference(_lastSave).inSeconds < 3) return;
    _lastSave = DateTime.now();
    DiskStore.save('downloads', items.map((i) => i.toJson()).toList());
    notifyListeners();
  }

  static String _rand() {
    final r = Random.secure();
    return List.generate(12, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }
}

class _Job {
  bool cancelled = false;
  HttpClient? client;
  double speed = 0;

  void cancel() {
    cancelled = true;
    client?.close(force: true);
  }
}
