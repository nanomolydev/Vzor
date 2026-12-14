import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'diag.dart';
import 'torrent/engine.dart';
import 'torrent/models.dart';

export 'torrent/models.dart' show FileInfo, TorrentInfo, StreamInfo, TorrentState, StreamState;

/// One release found on the trackers (through the jacred search, which looks over rutracker,
/// kinozal, rutor, nnmclub and others without an account).
class TorrentRelease {
  TorrentRelease.fromJson(Map<String, dynamic> j)
      : title = _unescape('${j['title'] ?? ''}'),
        tracker = '${j['tracker'] ?? ''}',
        page = '${j['url'] ?? ''}',
        magnet = '${j['magnet'] ?? ''}',
        size = int.tryParse('${j['size']}') ?? 0,
        seeds = int.tryParse('${j['sid']}') ?? 0,
        peers = int.tryParse('${j['pir']}') ?? 0,
        quality = int.tryParse('${j['quality']}') ?? 0,
        year = '${j['relased'] ?? ''}',
        voices = _list(j['voices']),
        seasons = _list(j['seasons']).map(int.tryParse).whereType<int>().toList(),
        types = _list(j['types']);

  final String title, tracker, page, magnet, year;
  final int size, seeds, peers, quality;
  final List<String> voices, types;
  final List<int> seasons;

  /// The info hash, lower case (the same release from two trackers has the same one).
  String get hash => RegExp(r'btih:([0-9a-zA-Z]+)').firstMatch(magnet)?.group(1)?.toLowerCase() ?? '';

  bool get isSeries => types.any((t) => t.contains('serial')) || seasons.isNotEmpty;

  // jacred writes lists as text like "['a', 'b']" or as real lists.
  static List<String> _list(Object? v) {
    if (v is List) return [for (final x in v) '$x'];
    final s = '${v ?? ''}'.trim();
    if (s.length < 3) return const [];
    return [
      for (final m in RegExp(r"'([^']*)'|" r'"([^"]*)"').allMatches(s))
        if ((m.group(1) ?? m.group(2) ?? '').trim().isNotEmpty) (m.group(1) ?? m.group(2))!.trim()
    ];
  }

  static String _unescape(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');
}

/// What the app keeps of a release it downloads, to go on after a restart.
class TorrentJob {
  TorrentJob({required this.magnet, required this.title, required this.files});
  final String magnet, title;

  /// The files chosen for download (indexes in the release); empty: only watched, not kept.
  final Set<int> files;

  Map<String, dynamic> toJson() => {'magnet': magnet, 'title': title, 'files': files.toList()};
  factory TorrentJob.fromJson(Map<String, dynamic> j) => TorrentJob(
      magnet: '${j['magnet']}', title: '${j['title'] ?? ''}', files: {for (final f in j['files'] as List? ?? const []) (f as num).toInt()});
}

/// Watching and downloading from torrents: libtorrent (app/native/torrent) through FFI.
class Torrents extends ChangeNotifier {
  Torrents._();
  static final shared = Torrents._();

  static const _hosts = ['https://jr.maxvol.pro', 'https://jac-red.ru'];
  static final _videoRe = RegExp(r'\.(mkv|mp4|m4v|avi|mov|ts|m2ts|webm|wmv|mpg)$', caseSensitive: false);

  LibtorrentFlutter? _engine;
  String? startError;
  late String _dir;

  /// Release hash → engine id, and the jobs by hash.
  final _ids = <String, int>{};
  final _jobs = <String, TorrentJob>{};
  StreamSubscription? _updates;

  Map<int, TorrentInfo> get torrents => _engine?.torrents ?? const {};
  Map<String, TorrentJob> get jobs => Map.unmodifiable(_jobs);
  int? idOf(String hash) => _ids[hash];
  String get folder => _dir;

  static bool isVideo(String path) => _videoRe.hasMatch(path);

  /// Starts the engine once; false (with [startError]) when this build has no engine.
  Future<bool> start() async {
    if (_engine != null) return true;
    try {
      _dir = '${(await getApplicationSupportDirectory()).path}/torrents';
      await Directory(_dir).create(recursive: true);
      await LibtorrentFlutter.init(defaultSavePath: _dir);
      _engine = LibtorrentFlutter.instance;
      Diag.log('torrent', 'engine', {'version': _engine!.libraryVersion});
      _updates = _engine!.torrentUpdates.listen((_) => notifyListeners());
      await _loadJobs();
      return true;
    } catch (e) {
      startError = '$e';
      Diag.log('torrent', 'engine-failed', {'error': '$e'});
      return false;
    }
  }

  /// Releases for a title, the best seeded first. [year] narrows to that year (±1) when given.
  Future<List<TorrentRelease>> search(String title, {String year = ''}) async {
    Object? last;
    for (final host in _hosts) {
      try {
        final uri = Uri.parse('$host/api/v1.0/torrents').replace(queryParameters: {'search': title, 'apikey': 'null'});
        final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
        try {
          final req = await c.getUrl(uri);
          final res = await req.close().timeout(const Duration(seconds: 25));
          if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
          final body = await res.transform(utf8.decoder).join();
          final list = jsonDecode(body) as List;
          final y = int.tryParse(year);
          final all = [for (final j in list) TorrentRelease.fromJson(Map<String, dynamic>.from(j as Map))]
              .where((r) => r.magnet.startsWith('magnet:') && r.seeds > 0)
              .where((r) => y == null || int.tryParse(r.year) == null || (int.parse(r.year) - y).abs() <= 1)
              .toList();
          // The same release on several trackers: keep the best seeded one.
          final byHash = <String, TorrentRelease>{};
          for (final r in all) {
            final o = byHash[r.hash];
            if (o == null || r.seeds > o.seeds) byHash[r.hash] = r;
          }
          final out = byHash.values.toList()..sort((a, b) => b.seeds.compareTo(a.seeds));
          Diag.log('torrent', 'search', {'host': host, 'found': list.length, 'kept': out.length});
          return out;
        } finally {
          c.close(force: true);
        }
      } catch (e) {
        last = e;
        Diag.log('torrent', 'search-failed', {'host': host, 'error': '$e'});
      }
    }
    throw Exception('Поиск раздач не ответил: $last');
  }

  /// Adds the release (or finds it, when already added) and waits for its file list.
  Future<List<FileInfo>> open(TorrentRelease r, {Duration timeout = const Duration(seconds: 90)}) async {
    final e = _engine!;
    var id = _ids[r.hash];
    if (id == null) {
      id = e.addMagnet(r.magnet, _dir, !_jobs.containsKey(r.hash));
      _ids[r.hash] = id;
      Diag.log('torrent', 'added', {'hash': r.hash, 'title': r.title});
    }
    final until = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(until)) {
      final files = e.getFiles(id);
      if (files.isNotEmpty) {
        // Nothing is downloaded but what is watched or chosen.
        final job = _jobs[r.hash];
        e.setFilePriorities(id, [for (final f in files) job != null && job.files.contains(f.index) ? 4 : 0]);
        Diag.log('torrent', 'metadata', {'hash': r.hash, 'files': files.length, 'peers': e.torrents[id]?.numPeers});
        return files;
      }
      await Future.delayed(const Duration(milliseconds: 500));
    }
    Diag.log('torrent', 'no-metadata', {'hash': r.hash, 'peers': e.torrents[id]?.numPeers});
    throw TimeoutException('Раздача не ответила: никто не раздаёт или сеть не пускает');
  }

  /// A local address the player opens; the engine fetches the parts around what is played first.
  StreamInfo watch(String hash, int file) {
    final id = _ids[hash]!;
    final s = _engine!.startStream(id, fileIndex: file);
    Diag.log('torrent', 'stream', {'hash': hash, 'file': file, 'url': s.url});
    return s;
  }

  void stopWatching(StreamInfo s) => _engine?.stopStream(s.id);

  StreamInfo? streamInfo(int streamId) => _engine?.getStreamInfo(streamId);

  /// Keeps [files] of the release on this device (downloads them fully).
  void download(TorrentRelease r, Set<int> files) {
    final e = _engine!;
    final id = _ids[r.hash];
    if (id == null) return;
    final job = _jobs[r.hash] ?? TorrentJob(magnet: r.magnet, title: r.title, files: {});
    job.files.addAll(files);
    _jobs[r.hash] = job;
    final all = e.getFiles(id);
    e.setFilePriorities(id, [for (final f in all) job.files.contains(f.index) ? 4 : 0]);
    e.resumeTorrent(id);
    _saveJobs();
    Diag.log('torrent', 'download', {'hash': r.hash, 'files': job.files.length});
    notifyListeners();
  }

  /// Stops keeping the release and deletes what was downloaded.
  void remove(String hash) {
    final id = _ids.remove(hash);
    if (id != null) _engine?.removeTorrent(id, deleteFiles: true);
    _jobs.remove(hash);
    _saveJobs();
    notifyListeners();
  }

  /// The file on disk when the release finished downloading it.
  String? localFile(String hash, FileInfo f) {
    final id = _ids[hash];
    final t = id == null ? null : _engine?.torrents[id];
    if (t == null || !t.isFinished || !(_jobs[hash]?.files.contains(f.index) ?? false)) return null;
    final p = '${t.savePath}/${f.path}';
    return File(p).existsSync() ? p : null;
  }

  File get _jobsFile => File('$_dir/jobs.json');

  Future<void> _loadJobs() async {
    try {
      if (!await _jobsFile.exists()) return;
      final list = jsonDecode(await _jobsFile.readAsString()) as List;
      for (final j in list) {
        final job = TorrentJob.fromJson(Map<String, dynamic>.from(j as Map));
        final hash = RegExp(r'btih:([0-9a-zA-Z]+)').firstMatch(job.magnet)?.group(1)?.toLowerCase();
        if (hash == null) continue;
        _jobs[hash] = job;
        _ids[hash] = _engine!.addMagnet(job.magnet, _dir, false);
      }
      // Priorities once the file lists are back.
      unawaited(Future(() async {
        for (var i = 0; i < 120 && _jobs.keys.any((h) => _engine!.getFiles(_ids[h]!).isEmpty); i++) {
          await Future.delayed(const Duration(seconds: 1));
        }
        for (final h in _jobs.keys) {
          final files = _engine!.getFiles(_ids[h]!);
          if (files.isEmpty) continue;
          _engine!.setFilePriorities(_ids[h]!, [for (final f in files) _jobs[h]!.files.contains(f.index) ? 4 : 0]);
        }
      }));
      Diag.log('torrent', 'jobs', {'count': _jobs.length});
    } catch (e) {
      Diag.log('torrent', 'jobs-failed', {'error': '$e'});
    }
  }

  Future<void> _saveJobs() async {
    try {
      await _jobsFile.writeAsString(jsonEncode([for (final j in _jobs.values) j.toJson()]));
    } catch (_) {}
  }

  @override
  void dispose() {
    _updates?.cancel();
    super.dispose();
  }
}
