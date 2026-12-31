import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'alloha.dart';
import 'torrents.dart';
import 'diag.dart';
import 'ts_join.dart';
import 'library.dart';
import 'models.dart';
import 'kinoton_line.dart';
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
  int? height;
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

  /// Those downloading at this moment.
  List<DownloadItem> get running => [for (final i in items) if (_running.containsKey(i.id)) i];

  int get usedBytes => items.where((i) => i.state == DownloadState.done).fold(0, (a, i) => a + i.total);

  static String makeID(String mediaUrl, String episodeId) => '$mediaUrl#$episodeId';

  DownloadItem? item(String mediaUrl, String episodeId) =>
      items.where((i) => i.id == makeID(mediaUrl, episodeId)).firstOrNull;

  File file(DownloadItem i) => File('${folder.path}/${i.fileName}');
  File _part(DownloadItem i) => File('${folder.path}/${i.fileName}.part');
  int _partSize(DownloadItem i) => _part(i).existsSync() ? _part(i).lengthSync() : 0;

  /// A stream in pieces (ACDN): how many pieces of it are in the part file so far.
  File _segs(DownloadItem i) => File('${folder.path}/${i.fileName}.segs');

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

  /// Queues [episodes]; returns how many were added. One already in the downloads stays as it is,
  /// unless it failed or this asks for another player, voice or quality (then it starts anew); a
  /// paused one goes on.
  int enqueue(MediaItem media, List<Episode> episodes, {required Provider provider, String? dubName, int? height}) {
    var added = 0;
    for (final e in episodes) {
      final src = e.sources.where((s) => s.provider == provider).firstOrNull;
      if (src == null) continue;
      final id = makeID(media.url, e.id);
      final existing = item(media.url, e.id);
      if (existing != null && existing.state != DownloadState.failed) {
        final same = existing.provider == provider && existing.dubName == dubName && existing.height == height;
        if (same || existing.state == DownloadState.done) {
          if (existing.state == DownloadState.paused) resume(existing.id);
          continue;
        }
      }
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
    Diag.log('download', 'enqueue', {'media': media.title, 'count': added, 'provider': provider.name, 'height': height, 'dub': dubName});
    _save(force: true);
    _pump();
    return added;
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
    for (final f in [file(i), _part(i), _segs(i)]) {
      try {
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
  }

  /// Set by the player while ACDN plays. An ACDN download then waits: it took the player's ACDN
  /// session for its own link and read pieces fast, ACDN answered 403 and refused the app for a
  /// while, the playing episode too.
  static bool acdnPlaying = false;

  /// The player stopped ACDN: queued ACDN downloads may start.
  void acdnFree() {
    acdnPlaying = false;
    _pump();
  }

  /// One ACDN download at a time: its player holds one session.
  bool get _acdnRunning => items.any((i) => i.provider == Provider.alloha && _running.containsKey(i.id));

  void _pump() {
    // Two self-check copies (AutoTest) share these downloads: neither starts any.
    if (Platform.environment['VZOR_AUTOTEST'] != null) return;
    for (final i in items) {
      if (_running.length >= maxParallel) break;
      if (i.state != DownloadState.queued || _running.containsKey(i.id)) continue;
      if (i.provider == Provider.alloha && (acdnPlaying || _acdnRunning)) continue;
      i.state = DownloadState.downloading;
      final job = _Job();
      _running[i.id] = job;
      _run(i, job);
    }
    notifyListeners();
  }

  /// Torrent streams downloads read from, by download id; let go when the download ends.
  final _torrents = <String, ({String url, int stream, String hash})>{};

  Future<_Link?> _resolve(DownloadItem i) async {
    if (i.transferURL != null) return _Link(i.transferURL!, const {});
    if (i.provider == Provider.torrent) {
      // The engine's local address for this episode's file; reading it through downloads it.
      try {
        final t = await TorrentAuto.open(i.media, i.episode.season, i.episode.number);
        _torrents[i.id] = t;
        return _Link(t.url, const {});
      } catch (e) {
        Diag.log('download', 'resolve-failed', {'provider': 'torrent', 'error': '$e'});
        return null;
      }
    }
    try {
      final eps = await StreamResolver.loader(i.provider, i.embed)().timeout(const Duration(seconds: 60));
      final ep = eps.where((e) => e.id == i.episode.id).firstOrNull ?? (eps.length == 1 ? eps.first : null);
      final s = ep?.sources.where((s) => s.provider == i.provider).firstOrNull;
      if (ep == null || s == null) return null;
      final headers = Net.headers(i.provider);
      if (s.provider == Provider.collaps && s.dubs.isEmpty) {
        // The picked quality and voice, put together from CCDN's own streams. Its ready file (720p,
        // every voice) is missing for most films, so they could not be downloaded at all.
        if (i.dubName == null && i.height == null && s.download != null) return _Link(s.download!, headers);
        final named = i.dubName == null ? 0 : s.audioNames.indexOf(i.dubName!);
        if (named < 0) {
          Diag.log('download', 'dub-missing', {'want': i.dubName, 'has': s.audioNames});
          i.error = 'В CCDN у этой серии нет озвучки «${i.dubName}»';
          return null;
        }
        if (s.hls != null) {
          final r = await Net.get(s.hls!, headers: headers);
          final got = r.status == 200 ? HLS.pick(r.body, r.url, i.height ?? 1080, named) : null;
          Diag.log('download', 'ccdn-streams', {'status': r.status, 'height': got?.height, 'voice': named, 'of': s.audioNames.length});
          if (got != null) {
            i.height = got.height;
            return _Link(got.video, headers, pieces: true, audio: got.audio);
          }
        }
        // Only when no voice was picked: the ready file has them all.
        return s.download == null || i.dubName != null ? null : _Link(s.download!, headers);
      }
      if (s.provider == Provider.collaps) {
        // The new CCDN: the picked dub's stream in the picked quality (or the next below), in pieces.
        final dub = s.dubs.where((d) => d.name == i.dubName).firstOrNull ?? (i.dubName == null ? s.dubs.first : null);
        if (dub == null) {
          Diag.log('download', 'dub-missing', {'want': i.dubName, 'has': s.dubs.map((d) => d.name).toList()});
          return null;
        }
        final url = await HdvbClient.resolve(dub.variants.first.hls, height: i.height ?? 1080, got: (h) => i.height = h)
            .timeout(const Duration(seconds: 30));
        Diag.log('download', 'ccdn-link', {'height': i.height, 'dub': dub.name});
        return _Link(url, const {}, pieces: true);
      }
      if (s.provider == Provider.veon) {
        final u = (i.height == null ? null : await VeonClient.pick(s.files, i.height!)) ?? await _firstAlive(s.files);
        if (u != null && (VeonClient.info(u)?.quality ?? 0) > 0) i.height = VeonClient.info(u)!.quality;
        return u == null ? null : _Link(u, headers);
      }
      // The voice by name; an episode may name it a little otherwise (its quality), so by the voice alone next.
      final voice = i.dubName?.split(' · ').first;
      // Never another voice instead: new links for the rest of the pieces (they expire, or the app
      // was closed) once came in the first voice, and the film changed voice every few minutes, the
      // player's track menu could do nothing about it (19.12). Without the picked voice: try later.
      final dub = s.dubs.where((d) => d.name == i.dubName).firstOrNull ??
          s.dubs.where((d) => d.name.split(' · ').first == voice).firstOrNull ??
          (i.dubName == null ? s.dubs.firstOrNull : null);
      if (dub == null) {
        Diag.log('download', 'dub-missing', {'want': i.dubName, 'has': s.dubs.map((d) => d.name).toList()});
        i.error = 'В ${i.provider.title} у этой серии нет озвучки «${i.dubName}»';
        return null;
      }
      if (s.provider == Provider.alloha) {
        // ACDN: the stream (in pieces) for this voice, the quality asked or the next below.
        final links = await AllohaClient.resolve(i.embed, ep, dub, fresh: true).timeout(const Duration(seconds: 60));
        final hs = links.keys.toList()..sort((a, b) => b.compareTo(a));
        final h = hs.firstWhere((h) => h <= (i.height ?? 1080), orElse: () => hs.last);
        final (url, h2) = await AllohaClient.working(links[h]!, i.embed);
        // What it really is: the quality asked may not exist here.
        i.height = h;
        Diag.log('download', 'acdn-link', {'height': h, 'dub': dub.name});
        // ACDN gives pieces only to its own player, while that says it is watching and where: got
        // by the app itself they were refused from the third one on (403, 24.12).
        final job = _running[i.id];
        AllohaClient.height = '$h';
        AllohaClient.position = () => Duration(seconds: job?.seconds ?? 0);
        AllohaClient.startReports();
        job?.acdn = AllohaClient.session;
        return _Link(url, h2, pieces: true, viaAcdn: true);
      }
      final vs = dub.variants.where((v) => v.mp4 != null).toList();
      if (vs.isEmpty) return null;
      final target = i.height ?? vs.first.height;
      final v = vs.where((v) => v.height <= target).firstOrNull ?? vs.last;
      i.height = v.height;
      // Over the held connections; its own server on the device needs no headers.
      final url = await KinotonLine.shared.open(v.mp4!, token: dub.key, height: v.height, gone: () => _running[i.id]?.cancelled ?? false);
      return _Link(url, const {});
    } catch (e) {
      Diag.log('download', 'resolve-failed', {'provider': i.provider.name, 'error': '$e'});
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

  /// How long a download may get no data before the connection counts as stuck and is made anew.
  static const _stall = Duration(seconds: 30);

  Future<void> _run(DownloadItem i, _Job job) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    job.client = client;
    try {
      job.note = i.provider == Provider.torrent ? 'Ищу раздачу…' : 'Получаю ссылку…';
      notifyListeners();
      if (i.provider == Provider.torrent && i.transferURL == null) {
        // The engine downloads the file itself, from every peer at once; read through the
        // player's stream it went piece by piece and stalled for 30 s at a time.
        if (!await _runTorrent(i, job)) return;
        i.state = DownloadState.done;
        i.total = file(i).lengthSync();
        i.written = i.total;
        Diag.log('download', 'done', {'provider': i.provider.name, 'bytes': i.total});
        return;
      }
      i.error = null;
      var link = await _resolve(i);
      for (var n = 0; link == null && i.provider == Provider.alloha && !acdnPlaying && !job.cancelled && n < _acdnRests.length; n++) {
        await _acdnRest(i, job, n);
        if (!job.cancelled && !acdnPlaying) link = await _resolve(i);
      }
      if (job.cancelled) return;
      if (link == null) {
        if (_yield(i)) return;
        return _fail(i, i.error ?? 'Не удалось получить ссылку на файл');
      }
      job.note = null;
      final ok = link.pieces ? await _runPieces(i, job, client, link) : await _runFile(i, job, client, link);
      if (job.cancelled || !ok) return;
      final segs = _segs(i);
      if (segs.existsSync()) segs.deleteSync();
      _part(i).renameSync(file(i).path);
      i.state = DownloadState.done;
      i.total = file(i).lengthSync();
      i.written = i.total;
      Diag.log('download', 'done', {'provider': i.provider.name, 'bytes': i.total});
    } catch (e) {
      if (!job.cancelled && !_yield(i)) _fail(i, 'Не скачалось: ${_say(e)}');
    } finally {
      client.close(force: true);
      unawaited(AllohaClient.closeSession(job.acdn));
      final t = _torrents.remove(i.id);
      if (t != null) TorrentAuto.close(t);
      if (_running[i.id] == job) _running.remove(i.id);
      if (!job.cancelled) {
        _save(force: true);
        _pump();
      }
    }
  }

  /// ACDN closes a session that reads faster than the film plays, and its other films with it for a
  /// while, the player's own watching included (25.12): 18 times faster it lasted a minute, 4 times
  /// faster two and a half. So a download from it goes at the speed of watching, piece by piece; a
  /// refusal is waited out for these minutes (half an hour after one it still refused).
  static const _acdnRests = [30, 45, 60];

  Future<void> _acdnRest(DownloadItem i, _Job job, int n) async {
    job.speed = 0;
    job.note = 'ACDN просит подождать, продолжу сам через ${_acdnRests[n]} мин';
    notifyListeners();
    Diag.log('download', 'acdn-rest', {'bytes': i.written, 'min': _acdnRests[n]});
    for (var s = 0; s < _acdnRests[n] * 60 && !job.cancelled && !acdnPlaying; s++) {
      await Future<void>.delayed(const Duration(seconds: 1));
    }
  }

  /// The player took ACDN's session: the download goes back to the queue and on from where it
  /// stopped once ACDN is free.
  bool _yield(DownloadItem i) {
    if (!acdnPlaying || i.provider != Provider.alloha) return false;
    i.state = DownloadState.queued;
    Diag.log('download', 'waits-for-player', {'bytes': i.written});
    return true;
  }

  /// A torrent download: the release and file the player would take (the quality asked first),
  /// kept by the engine until whole, then moved to its place.
  /// A release whose people give nothing for a minute is changed for the next one: "Твоё имя"
  /// stood at 0 of 2.5 GB, not one peer, with 34 more releases found (25.12).
  Future<bool> _runTorrent(DownloadItem i, _Job job) async {
    final asked = i.height;
    final silent = <String>{};
    var rounds = 0;
    while (!job.cancelled) {
      try {
        final done = await _torrentRelease(i, job, asked, silent);
        if (done != null) return done;
      } catch (e) {
        Diag.log('download', 'resolve-failed', {'provider': 'torrent', 'error': '$e', 'silent': silent.length});
        // Every release was silent: likely the network, so once more from the first.
        if (silent.isEmpty || ++rounds >= 3) {
          _fail(i, silent.isEmpty ? 'Торрент: $e'.replaceAll('Exception: ', '') : 'Торрент: раздачи есть, но никто не отдаёт. Попробуй позже или другой плеер.');
          return false;
        }
        silent.clear();
      }
    }
    return false;
  }

  /// One release: true when its file is whole, false when cancelled or failed, null when it is
  /// silent (put into [silent] then). Throws when no release opens.
  Future<bool?> _torrentRelease(DownloadItem i, _Job job, int? asked, Set<String> silent) async {
    if (silent.isNotEmpty) job.note = 'Эта раздача молчит, пробую другую…';
    notifyListeners();
    final t = await TorrentAuto.open(i.media, i.episode.season, i.episode.number, quality: asked, dub: i.dubName, not: silent);
    if (job.cancelled) {
      TorrentAuto.close(t);
      return false;
    }
    final r = TorrentAuto.releaseOf(t.hash);
    final index = TorrentAuto.fileOf(t.stream);
    if (r == null || index == null) {
      TorrentAuto.close(t);
      _fail(i, 'Торрент: не нашёлся файл серии');
      return false;
    }
    // The quality asked didn't answer: the download says what it really is.
    if (asked != null && r.quality > 0 && r.quality != asked) {
      Diag.log('download', 'torrent-quality', {'asked': asked, 'got': r.quality});
    }
    if (asked != null && r.quality > 0) i.height = r.quality;
    Torrents.shared.download(r, {index});
    TorrentAuto.close(t);
    final size = Torrents.shared.filesOf(t.hash).where((f) => f.index == index).firstOrNull?.size ?? 0;
    i.total = size;
    i.source = r.title;
    i.written = 0;
    Diag.log('download', 'torrent', {'release': r.title, 'file': index, 'bytes': size});
    final meter = _Meter(0);
    final still = Stopwatch()..start();
    while (!job.cancelled) {
      final p = Torrents.shared.progressOf(t.hash, index);
      if (p.done > i.written) still.reset();
      if (p.done >= 0) i.written = p.done;
      job.note = p.done > 0 ? null : p.peers == 0 ? 'Ищу, кто раздаёт…' : 'Подключаюсь к раздаче, людей: ${p.peers}…';
      if (meter.tick(i.written, job)) _save();
      if (DateTime.now().second % 30 == 0) {
        Diag.log('download', 'torrent-progress', {'done': p.done, 'of': size, 'kbs': p.rate ~/ 1024, 'peers': p.peers});
      }
      job.speed = p.rate.toDouble();
      notifyListeners();
      if (size > 0 && p.done >= size) break;
      // Much of it here already: worth waiting for its people to come back.
      if (still.elapsed.inSeconds >= 60 && i.written < 50000000) {
        Diag.log('download', 'torrent-silent', {'release': r.title, 'done': p.done, 'peers': p.peers});
        silent.add(t.hash);
        Torrents.shared.letGo(t.hash, index);
        i.written = 0;
        return null;
      }
      await Future.delayed(const Duration(seconds: 1));
    }
    if (job.cancelled) {
      Torrents.shared.letGo(t.hash, index);
      return false;
    }
    final from = Torrents.shared.pathOf(t.hash, index);
    if (from == null || !File(from).existsSync()) {
      _fail(i, 'Торрент: скачанный файл не нашёлся');
      return false;
    }
    final to = file(i);
    to.parent.createSync(recursive: true);
    try {
      File(from).renameSync(to.path);
    } catch (_) {
      File(from).copySync(to.path);
    }
    Torrents.shared.letGo(t.hash, index);
    return true;
  }

  /// One file by its link, going on from the part already on disk. A connection that gets stuck is
  /// made anew; it gives up after several tries in a row that brought nothing.
  Future<bool> _runFile(DownloadItem i, _Job job, HttpClient client, _Link link) async {
    i.source = link.url;
    await ProgressiveServer.shared.ensure();
    var retries = 0;
    while (!job.cancelled) {
      final part = _part(i);
      final offset = part.existsSync() ? part.lengthSync() : 0;
      final before = offset;
      try {
        final req = await client.getUrl(Uri.parse(link.url));
        link.headers.forEach(req.headers.set);
        if (offset > 0) req.headers.set('Range', 'bytes=$offset-');
        final resp = await req.close().timeout(_stall);
        if (resp.statusCode == 416 && offset > 0) return true;
        if (resp.statusCode != 200 && resp.statusCode != 206) {
          await resp.drain<void>();
          throw HttpException('HTTP ${resp.statusCode}');
        }
        final fromStart = resp.statusCode == 200;
        final len = resp.contentLength;
        final int whole = fromStart ? len : offset + max(len, 0);
        if (!fromStart && i.provider == Provider.kinoton && i.total > 0 && whole != i.total) {
          // Another file than the part on disk (KINOGO's "1080p" was its 720 one before 25.12).
          Diag.log('download', 'another-file', {'was': i.total, 'now': whole});
          await resp.listen((_) {}, onError: (Object _) {}).cancel();
          part.deleteSync();
          i.total = 0;
          continue;
        }
        i.total = whole;
        final sink = part.openWrite(mode: fromStart ? FileMode.write : FileMode.append);
        i.written = fromStart ? 0 : offset;
        job.note = null;
        final meter = _Meter(i.written);
        try {
          await for (final chunk in resp.timeout(_stall)) {
            if (job.cancelled) break;
            sink.add(chunk);
            i.written += chunk.length;
            if (meter.tick(i.written, job)) {
              notifyListeners();
              _save();
            }
          }
        } finally {
          await sink.close();
        }
        if (job.cancelled) return false;
        if (i.total > 0 && i.written < i.total) throw const HttpException('обрыв связи');
        return true;
      } catch (e) {
        if (job.cancelled) return false;
        // Something came this time: the count starts over.
        if (i.written > before) retries = 0;
        retries++;
        job.speed = 0;
        job.note = e is TimeoutException ? 'Нет ответа, пробую снова ($retries)' : 'Связь прервалась, пробую снова ($retries)';
        notifyListeners();
        Diag.log('download', 'retry', {'provider': i.provider.name, 'error': '$e', 'n': retries});
        if (retries > 8) {
          _fail(i, 'Загрузка прервалась: ${_say(e)}');
          return false;
        }
        await Future.delayed(Duration(seconds: min(30, 2 * retries)));
      }
    }
    return false;
  }

  /// A stream in pieces (HLS, as ACDN gives it): its pieces one after another into one file, a few
  /// fetched at once. How many are in the file is kept next to it, so a stopped download goes on
  /// from there. The links expire, so after a few failures they are asked for anew.
  Future<bool> _runPieces(DownloadItem i, _Job job, HttpClient client, _Link first) async {
    var link = first;
    var list = await _Hls.load(link);
    final part = _part(i);
    final segs = _segs(i);
    // Where the last run stopped, if it was the same stream.
    var done = 0, bytes = 0;
    try {
      final saved = jsonDecode(segs.readAsStringSync()) as Map;
      if (saved['count'] == list.pieces.length && part.existsSync() && part.lengthSync() >= (saved['bytes'] as num)) {
        done = (saved['done'] as num).toInt();
        bytes = done == 0 ? 0 : (saved['bytes'] as num).toInt();
      }
    } catch (_) {}
    final raf = part.openSync(mode: done > 0 ? FileMode.append : FileMode.write);
    try {
      raf.truncateSync(bytes);
      raf.setPositionSync(bytes);
      if (done == 0 && list.init != null) {
        raf.writeFromSync(await _piece(client, list.init!, link));
        bytes = raf.positionSync();
      }
      final total = list.pieces.length;
      final seconds = list.pieces.fold<double>(0, (a, p) => a + p.seconds);
      double secondsDone() => list.pieces.take(done).fold<double>(0, (a, p) => a + p.seconds);
      i.written = bytes;
      final meter = _Meter(bytes);
      var failures = 0;
      Diag.log('download', 'pieces', {'count': total, 'from': done, 'init': list.init != null, 'seconds': seconds.round()});
      while (done < total && !job.cancelled) {
        job.seconds = secondsDone().round();
        if (_yield(i)) return false;
        final began = DateTime.now();
        // A few pieces at once; written in order.
        final many = link.viaAcdn ? 1 : 4;
        final batch = [for (var k = done; k < min(done + many, total); k++) _piece(client, list.pieces[k], link)];
        // A later piece failing while an earlier one is awaited is not an unhandled error.
        for (final f in batch) {
          unawaited(f.then((_) {}, onError: (_) {}));
        }
        try {
          for (final f in batch) {
            final data = await f;
            if (job.cancelled) return false;
            raf.writeFromSync(data);
            // The voice before this moment is written: let go of.
            for (final s in list.pieces[done].sounds ?? const <_Piece>[]) {
              if (done + 1 >= total || !(list.pieces[done + 1].sounds ?? const []).contains(s)) s.bytes = null;
            }
            done++;
            bytes += data.length;
            i.written = bytes;
            failures = 0;
            job.note = null;
            // The size of the whole from the part done so far.
            final sd = secondsDone();
            i.total = sd > 0 && seconds > 0 ? max(bytes, (bytes * seconds / sd).round()) : 0;
            if (meter.tick(bytes, job)) {
              segs.writeAsStringSync(jsonEncode({'count': total, 'done': done, 'bytes': bytes}));
              notifyListeners();
              _save();
            }
          }
          if (link.viaAcdn) {
            job.left = Duration(seconds: (seconds - secondsDone()).round());
            final until = began.add(Duration(milliseconds: (list.pieces[done - 1].seconds * 1000).round()));
            while (!job.cancelled && !acdnPlaying && DateTime.now().isBefore(until)) {
              await Future<void>.delayed(const Duration(milliseconds: 200));
            }
          }
        } catch (e) {
          if (job.cancelled) return false;
          raf.flushSync();
          segs.writeAsStringSync(jsonEncode({'count': total, 'done': done, 'bytes': bytes}));
          failures++;
          job.speed = 0;
          job.note = e is TimeoutException ? 'Нет ответа, пробую снова ($failures)' : 'Связь прервалась, пробую снова ($failures)';
          notifyListeners();
          Diag.log('download', 'retry', {'provider': i.provider.name, 'error': '$e', 'n': failures, 'piece': done, 'of': total});
          if (failures > 8) {
            _fail(i, 'Загрузка прервалась: ${_say(e)}');
            return false;
          }
          final refused = link.viaAcdn && '$e'.contains('HTTP 403');
          if (refused) {
            await _acdnRest(i, job, min(failures, _acdnRests.length) - 1);
          } else {
            await Future.delayed(Duration(seconds: min(30, 2 * failures)));
          }
          if (job.cancelled) return false;
          if (_yield(i)) return false;
          if (refused || failures % 3 == 0) {
            // The links may have expired: new ones, the same stream.
            job.note = 'Получаю ссылку заново…';
            notifyListeners();
            try {
              final fresh = await _resolve(i);
              if (fresh == null || !fresh.pieces) continue;
              final again = await _Hls.load(fresh);
              if (again.pieces.length != total) {
                Diag.log('download', 'pieces-changed', {'was': total, 'now': again.pieces.length});
                continue;
              }
              link = fresh;
              list = again;
            } catch (e) {
              Diag.log('download', 'relink-failed', {'error': '$e'});
            }
          }
        }
      }
      raf.flushSync();
      return !job.cancelled;
    } finally {
      raf.closeSync();
    }
  }

  /// One piece of a stream, whole; a piece that stops coming counts as failed.
  static Future<List<int>> _piece(HttpClient client, _Piece p, _Link link) async {
    final sounds = p.sounds;
    final headers = link.headers;
    if (sounds == null) return link.viaAcdn && p.length == null ? _viaAcdn(p.url) : _fetch(client, p, headers);
    Future<List<int>> sound(_Piece s) {
      final had = s.bytes;
      if (had != null) return had;
      final f = s.bytes = _fetch(client, s, headers);
      f.then((_) {}, onError: (_) => s.bytes = null);
      return f;
    }
    final got = await Future.wait([_fetch(client, p, headers), for (final s in sounds) sound(s)]);
    return TsJoin.merge(got.first, got.sublist(1), p.from, p.to);
  }

  static Future<List<int>> _viaAcdn(Uri url) async {
    final r = await AllohaClient.fetchPiece('$url');
    if (r == null) throw const HttpException('плеер ACDN не ответил');
    if (r.status != 200 || r.bytes.isEmpty) throw HttpException('HTTP ${r.status}');
    return r.bytes;
  }

  static Future<List<int>> _fetch(HttpClient client, _Piece p, Map<String, String> headers) async {
    final req = await client.getUrl(p.url);
    headers.forEach(req.headers.set);
    if (p.length != null) req.headers.set('Range', 'bytes=${p.offset}-${p.offset + p.length! - 1}');
    final resp = await req.close().timeout(_stall);
    if (resp.statusCode != 200 && resp.statusCode != 206) {
      await resp.drain<void>();
      throw HttpException('HTTP ${resp.statusCode}');
    }
    final out = BytesBuilder(copy: false);
    await for (final chunk in resp.timeout(_stall)) {
      out.add(chunk);
    }
    if (resp.contentLength > 0 && out.length < resp.contentLength) throw const HttpException('обрыв связи');
    return out.takeBytes();
  }

  static String _say(Object e) => switch (e) {
        TimeoutException() => 'сервер перестал отвечать',
        HttpException(:final message) => message,
        FormatException(:final message) => message,
        SocketException(:final message) => message.isEmpty ? 'нет связи' : message,
        _ => '$e',
      };

  void _fail(DownloadItem i, String text) {
    i.state = DownloadState.failed;
    i.error = text;
    Diag.log('download', 'failed', {'provider': i.provider.name, 'error': text});
  }

  double speed(String id) => _running[id]?.speed ?? 0;

  /// About how long [i] still takes, null while not known.
  Duration? left(DownloadItem i) {
    final job = _running[i.id];
    if (job == null || i.total <= i.written) return null;
    return job.left ?? (job.speed > 0 ? Duration(seconds: ((i.total - i.written) / job.speed).round()) : null);
  }

  /// "осталось 1 ч 46 мин".
  static String leftText(Duration d) {
    if (d.inSeconds < 60) return 'осталось меньше минуты';
    final m = (d.inSeconds / 60).round();
    return 'осталось ${[if (m >= 60) '${m ~/ 60} ч', if (m % 60 > 0) '${m % 60} мин'].join(' ')}';
  }

  /// What a running download is doing besides downloading (getting the link, trying again).
  String? note(String id) => _running[id]?.note;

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
  String? note;

  /// The time still to go where the speed is set by the film's length (ACDN), not by the network.
  Duration? left;

  /// How far into the film the download is, for the reports to ACDN; and ACDN's session it opened.
  int seconds = 0;
  Object? acdn;

  void cancel() {
    cancelled = true;
    client?.close(force: true);
  }
}

/// Where a download comes from: a file, or a stream in pieces ([pieces], HLS).
class _Link {
  _Link(this.url, this.headers, {this.pieces = false, this.audio, this.viaAcdn = false});

  /// The lists and pieces come through ACDN's own player ([AllohaClient.fetchPiece]).
  final bool viaAcdn;
  final String url;
  final Map<String, String> headers;
  final bool pieces;

  /// The voice's own stream, when the picture's has no sound (CCDN).
  final String? audio;
}

/// Download speed, measured about every 0.7 s.
class _Meter {
  _Meter(this._bytes);
  DateTime _at = DateTime.now();
  int _bytes;

  /// True when a new speed was measured (time to show and save the progress).
  bool tick(int bytes, _Job job) {
    final now = DateTime.now();
    final dt = now.difference(_at).inMilliseconds;
    if (dt <= 700) return false;
    job.speed = (bytes - _bytes) * 1000 / dt;
    _at = now;
    _bytes = bytes;
    return true;
  }
}

class _Piece {
  _Piece(this.url, this.seconds, {this.offset = 0, this.length, this.sounds, this.from = 0, this.to = 0});
  final Uri url;
  final double seconds;
  final int offset;
  final int? length;

  /// The voice's pieces to put into this one, for the time [from] to [to] (see [TsJoin.merge]).
  final List<_Piece>? sounds;
  final double from, to;

  /// This piece's bytes: a voice's piece lies over two or three of the picture's, asked for once.
  Future<List<int>>? bytes;
}

/// The list of pieces of an HLS stream.
class _Hls {
  _Hls(this.pieces, this.init);
  final List<_Piece> pieces;

  /// fMP4 streams: the header piece that goes before all others.
  final _Piece? init;

  /// The picture's pieces, each with the voice's pieces over its time (see [TsJoin.merge]).
  static Future<_Hls> load(_Link link) async {
    if (link.audio == null) return _load(link);
    final v = await _load(link), a = await _load(_Link(link.audio!, link.headers, pieces: true));
    if (v.init != null || a.init != null) throw const HttpException('звук идёт отдельно от видео, такое скачать пока нельзя');
    final out = <_Piece>[];
    var from = 0.0;
    for (final (n, p) in v.pieces.indexed) {
      final to = from + p.seconds;
      final sounds = <_Piece>[];
      var at = 0.0;
      for (final (k, s) in a.pieces.indexed) {
        // A second over on both sides: the clocks start a little apart.
        if (at < to + 1 && at + s.seconds > from - 1 || n == v.pieces.length - 1 && at >= to || k == a.pieces.length - 1 && at + s.seconds > from - 1) {
          sounds.add(s);
        }
        at += s.seconds;
      }
      out.add(_Piece(p.url, p.seconds,
          offset: p.offset,
          length: p.length,
          sounds: sounds,
          from: n == 0 ? double.negativeInfinity : from,
          to: n == v.pieces.length - 1 ? double.infinity : to));
      from = to;
    }
    return _Hls(out, null);
  }

  static Future<_Hls> _load(_Link link) async {
    Future<({int status, String body, Uri url})> get(String u) async {
      if (link.viaAcdn) {
        final r = await AllohaClient.fetchPiece(u);
        return (status: r?.status ?? 0, body: utf8.decode(r?.bytes ?? const [], allowMalformed: true), url: Uri.parse(u));
      }
      final r = await Net.get(u, headers: link.headers);
      return (status: r.status, body: r.body, url: r.url);
    }

    var r = await get(link.url);
    if (r.status != 200 || !r.body.contains('#EXTM3U')) throw HttpException('список частей: HTTP ${r.status}');
    var base = r.url;
    // A master list: the best of its versions (ACDN gives one per quality).
    if (r.body.contains('#EXT-X-STREAM-INF')) {
      final lines = r.body.split('\n').map((l) => l.trim()).toList();
      String? best;
      var bw = -1;
      for (var k = 0; k < lines.length; k++) {
        if (!lines[k].startsWith('#EXT-X-STREAM-INF')) continue;
        final b = int.tryParse(RegExp(r'BANDWIDTH=(\d+)').firstMatch(lines[k])?.group(1) ?? '') ?? 0;
        final next = lines.skip(k + 1).firstWhere((l) => l.isNotEmpty && !l.startsWith('#'), orElse: () => '');
        if (next.isNotEmpty && b > bw) {
          bw = b;
          best = next;
        }
      }
      // Sound as a separate stream can't be put into one file here.
      if (RegExp(r'#EXT-X-MEDIA:[^\n]*TYPE=AUDIO[^\n]*URI=').hasMatch(r.body)) {
        Diag.log('download', 'hls-separate-audio', {'head': r.body.substring(0, min(600, r.body.length))});
        throw const HttpException('звук идёт отдельно от видео, такое скачать пока нельзя');
      }
      if (best == null) throw const HttpException('пустой список частей');
      final u = base.resolve(best).toString();
      r = await get(u);
      if (r.status != 200 || !r.body.contains('#EXTM3U')) throw HttpException('список частей: HTTP ${r.status}');
      base = r.url;
    }
    final pieces = <_Piece>[];
    _Piece? init;
    double? seconds;
    int? length, offset;
    var end = 0;
    for (final raw in r.body.split('\n')) {
      final l = raw.trim();
      if (l.isEmpty) continue;
      if (l.startsWith('#EXT-X-KEY')) {
        if (!l.contains('METHOD=NONE')) {
          Diag.log('download', 'hls-encrypted', {'line': l.length > 200 ? l.substring(0, 200) : l});
          throw const HttpException('видео зашифровано, такое скачать пока нельзя');
        }
      } else if (l.startsWith('#EXT-X-MAP')) {
        final uri = RegExp(r'URI="([^"]+)"').firstMatch(l)?.group(1);
        final br = RegExp(r'BYTERANGE="(\d+)(?:@(\d+))?"').firstMatch(l);
        if (uri != null) {
          init = _Piece(base.resolve(uri), 0,
              length: br == null ? null : int.parse(br.group(1)!), offset: br?.group(2) == null ? 0 : int.parse(br!.group(2)!));
        }
      } else if (l.startsWith('#EXTINF:')) {
        seconds = double.tryParse(l.substring(8).split(',').first) ?? 0;
      } else if (l.startsWith('#EXT-X-BYTERANGE:')) {
        final m = RegExp(r'(\d+)(?:@(\d+))?').firstMatch(l.substring(17));
        if (m != null) {
          length = int.parse(m.group(1)!);
          offset = m.group(2) == null ? end : int.parse(m.group(2)!);
        }
      } else if (!l.startsWith('#')) {
        pieces.add(_Piece(base.resolve(l), seconds ?? 0, offset: offset ?? 0, length: length));
        if (length != null) end = (offset ?? 0) + length;
        seconds = null;
        length = null;
        offset = null;
      }
    }
    if (pieces.isEmpty) throw const HttpException('пустой список частей');
    final first = pieces.first.url.path;
    Diag.log('download', 'hls', {
      'pieces': pieces.length,
      'init': init != null,
      'ext': first.contains('.') ? first.substring(first.lastIndexOf('.')) : '',
      'host': pieces.first.url.host,
    });
    return _Hls(pieces, init);
  }
}
