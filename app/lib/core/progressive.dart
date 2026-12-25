import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'diag.dart';
import 'loopback.dart';
import 'downloads.dart';
import 'net.dart';

/// Watching an episode while it downloads. The player opens it through this small server on the
/// device: the part already on disk comes from the file, the rest straight from the same link the
/// download uses, so a jump past the downloaded part just streams while the download goes on.
class ProgressiveServer {
  ProgressiveServer._();
  static final shared = ProgressiveServer._();

  HttpServer? _server;

  /// Started with the first download, so the player can get an address without waiting.
  Future<void> ensure() async {
    if (_reviving != null) await _reviving;
    _server ??= await _start();
  }

  /// The address the player opens for a downloading item, or null when it can't be served yet (the
  /// file's link or size isn't known, or the server isn't up).
  String? urlFor(DownloadItem i) {
    final s = _server;
    if (s == null || i.source == null || i.total <= 0) return null;
    return 'http://127.0.0.1:${s.port}/p/${Uri.encodeComponent(i.id)}';
  }

  Future<HttpServer> _start([int port = 0]) async {
    final s = await Loopback.bind(port);
    s.listen(_handle, onError: (Object e) => Diag.log('progressive', 'server-error', {'error': '$e'}));
    Diag.log('progressive', 'server', {'port': s.port});
    if (!_watching) {
      _watching = true;
      Loopback.onResume(_revive);
    }
    return s;
  }

  bool _watching = false;
  Future<void>? _reviving;

  /// Back from the background on an iPhone: the server again when iOS took its socket (see
  /// [Loopback]), on the same port, so the player's open address works again.
  Future<void> _revive() => _reviving ??= () async {
        final s = _server;
        if (s == null) return;
        try {
          _server = await Loopback.revived(s, 'progressive', _start) ?? s;
        } catch (e) {
          // None now: the next [ensure] starts one.
          _server = null;
          Diag.log('progressive', 'server-failed', {'error': '$e'});
        }
      }()
          .whenComplete(() => _reviving = null);

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      final seg = req.uri.pathSegments;
      final id = seg.length == 2 && seg.first == 'p' ? Uri.decodeComponent(seg[1]) : null;
      final i = id == null ? null : DownloadCenter.shared.items.where((x) => x.id == id).firstOrNull;
      if (i == null || i.total <= 0) {
        res.statusCode = HttpStatus.notFound;
        return await res.close();
      }
      final total = i.total;
      // "bytes=a-" or "bytes=a-b"; none means the whole file.
      final m = RegExp(r'bytes=(\d*)-(\d*)').firstMatch(req.headers.value(HttpHeaders.rangeHeader) ?? '');
      final a = m == null || m.group(1)!.isEmpty ? 0 : int.parse(m.group(1)!);
      final b = m == null || m.group(2)!.isEmpty ? total - 1 : min(int.parse(m.group(2)!), total - 1);
      if (a >= total || b < a) {
        res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
        return await res.close();
      }
      res.statusCode = m == null ? HttpStatus.ok : HttpStatus.partialContent;
      res.headers.contentType = ContentType('video', 'mp4');
      res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      res.headers.contentLength = b - a + 1;
      if (m != null) res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $a-$b/$total');
      if (req.method == 'HEAD') return await res.close();

      // From disk: what is written to the file right now (the download keeps appending).
      final f = DownloadCenter.shared.diskFile(i);
      final onDisk = f == null ? 0 : f.lengthSync();
      var pos = a;
      if (f != null && pos < onDisk) {
        final end = min(b + 1, onDisk);
        await res.addStream(f.openRead(pos, end));
        pos = end;
      }
      // The rest from the internet.
      if (pos <= b) {
        final src = i.source;
        if (src == null) throw const HttpException('no link');
        final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
        try {
          final up = await client.getUrl(Uri.parse(src));
          if (i.transferURL == null) Net.headers(i.provider).forEach(up.headers.set);
          up.headers.set(HttpHeaders.rangeHeader, 'bytes=$pos-$b');
          final r = await up.close();
          if (r.statusCode != HttpStatus.partialContent) {
            await r.drain<void>();
            throw HttpException('upstream ${r.statusCode}');
          }
          await res.addStream(r);
        } finally {
          client.close(force: true);
        }
      }
      await res.close();
    } catch (e) {
      // The player closes connections on every seek; only real failures are worth a line.
      if (e is! SocketException && e is! HttpException) Diag.log('progressive', 'failed', {'error': '$e'});
      try {
        await res.close();
      } catch (_) {}
    }
  }
}
