import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'models.dart';
import 'torrents.dart';

/// The torrent engine checked without a window: VZOR_TORRENTTEST holds JSON like
/// {"magnet":"magnet:?xt=urn:btih:…","title":"…"}. The app adds the release, waits for its file
/// list, opens the biggest video through the stream server, reads its start and a part from the
/// middle (as a jump would), writes each step to torrent-test.txt in its folder, removes the
/// release with what it downloaded, and quits. Normal starts never see this.
class TorrentSelfCheck {
  static Future<void> run(String raw) async {
    final out = File('${(await getApplicationSupportDirectory()).path}/torrent-test.txt');
    final t0 = DateTime.now();
    out.writeAsStringSync('');
    void say(String s) {
      final line = '${(DateTime.now().difference(t0).inMilliseconds / 1000).toStringAsFixed(1)}s $s';
      // Each line at once: one waiting on the network is still seen.
      out.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
      stdout.writeln(line);
    }

    String? hash;
    try {
      final cfg = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (cfg['magnet'] == null) {
        // As the player does it: {"title":"Пацаны","year":"2019","season":5,"episode":"1"}.
        final media = MediaItem(url: 'test:${cfg['title']}', title: '${cfg['title']}', year: '${cfg['year'] ?? ''}');
        final t = await TorrentAuto.open(media, cfg['season'] as int? ?? 0, '${cfg['episode'] ?? ''}');
        say('auto: ${t.url}');
        await _read(t.url, t.stream, say);
        TorrentAuto.close(t);
        hash = t.hash;
        return;
      }
      final r = TorrentRelease.fromJson({'magnet': cfg['magnet'], 'title': cfg['title'] ?? 'test', 'sid': '1'});
      hash = r.hash;
      if (!await Torrents.shared.start()) {
        say('engine FAILED: ${Torrents.shared.startError}');
        return;
      }
      say('engine started');
      final files = await Torrents.shared.open(r, timeout: const Duration(seconds: 120));
      final videos = files.where((f) => Torrents.isVideo(f.path)).toList()..sort((a, b) => b.size.compareTo(a.size));
      say('metadata: ${files.length} files, ${videos.length} videos, biggest ${videos.isEmpty ? '-' : '${videos.first.path} ${videos.first.size ~/ 1000000} MB'}');
      if (videos.isEmpty) return;
      final f = videos.first;
      final s = Torrents.shared.watch(r.hash, f.index);
      say('stream ${s.url}');
      await _read(s.url, s.id, say, size: f.size);
      Torrents.shared.stopWatching(s, r.hash);
    } catch (e) {
      say('FAILED: $e');
    } finally {
      if (hash != null) Torrents.shared.remove(hash);
      say('done');
    }
  }

  static Future<void> _get(String url, int id, void Function(String) say, int from, int len, String what) async {
    final c = HttpClient();
    final start = DateTime.now();
    try {
      final req = await c.getUrl(Uri.parse(url));
      req.headers.set('Range', 'bytes=$from-${from + len - 1}');
      final res = await req.close().timeout(const Duration(seconds: 120));
      var got = 0;
      int? first;
      await for (final chunk in res.timeout(const Duration(seconds: 120))) {
        first ??= DateTime.now().difference(start).inMilliseconds;
        got += chunk.length;
        if (got >= len) break;
      }
      final ms = DateTime.now().difference(start).inMilliseconds;
      final info = Torrents.shared.streamInfo(id);
      say('$what: HTTP ${res.statusCode}, ${got ~/ 1024} KB, first byte ${first ?? -1} ms, all ${ms} ms '
          '(${(got / 1048576 / (ms / 1000)).toStringAsFixed(2)} MB/s), peers ${info?.activePeers}, '
          'engine ${(info?.downloadRate ?? 0) ~/ 1024} KB/s');
    } catch (e) {
      say('$what FAILED after ${DateTime.now().difference(start).inMilliseconds} ms: $e');
    } finally {
      c.close(force: true);
    }
  }

  static Future<void> _read(String url, int id, void Function(String) say, {int? size}) async {
    var total = size;
    if (total == null) {
      final c = HttpClient();
      try {
        final res = await (await c.headUrl(Uri.parse(url))).close().timeout(const Duration(seconds: 60));
        total = res.contentLength;
        say('size ${total ~/ 1000000} MB');
      } finally {
        c.close(force: true);
      }
    }
    await _get(url, id, say, 0, 8 << 20, 'start 8 MB');
    await _get(url, id, say, total ~/ 2, 4 << 20, 'middle 4 MB (a jump)');
    await _get(url, id, say, total ~/ 2 + (4 << 20), 16 << 20, 'next 16 MB');
  }
}
