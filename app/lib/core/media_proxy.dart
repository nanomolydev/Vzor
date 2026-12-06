import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'diag.dart';

/// The player's requests for some sources go through the app: the player's own HTTPS (ffmpeg with
/// mbedtls) hangs on CCDN's servers that curl and the app open fine, and VEON's server answers 500
/// now and then. Here each request is made by the app with the source's headers, answers 500-503
/// are tried again, and playlists are rewritten so every link in them comes back here too.
class MediaProxy {
  MediaProxy._();
  static final shared = MediaProxy._();

  HttpServer? _server;
  final _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..autoUncompress = false;

  /// The first requests after a start, logged with their timings; see [trace].
  int _traceLeft = 0;
  DateTime _traceFrom = DateTime(2000);

  /// Logs the next requests (what the player asks for to start, and how long each takes).
  void trace(String what) {
    _traceLeft = 30;
    _traceFrom = DateTime.now();
    Diag.log('proxy', 'trace', {'what': what});
  }

  /// Headers per source, by a short key in the address (an address may not carry them itself).
  final _headers = <String, Map<String, String>>{};

  Future<void> ensure() async {
    _server ??= await _start();
  }

  /// The address the player opens instead of [url], or [url] when the server isn't up.
  Future<String> wrap(String url, Map<String, String> headers) async {
    try {
      await ensure();
    } catch (e) {
      Diag.log('proxy', 'start-failed', {'error': '$e'});
      return url;
    }
    final key = _keyOf(headers);
    return _address(key, url);
  }

  String _keyOf(Map<String, String> headers) {
    final key = (jsonEncode(headers).hashCode & 0x7fffffff).toRadixString(36);
    _headers[key] = Map.of(headers);
    return key;
  }

  String _address(String key, String url) {
    final name = Uri.tryParse(url)?.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? 'media';
    return 'http://127.0.0.1:${_server!.port}/m/$key/${base64Url.encode(utf8.encode(url))}/${Uri.encodeComponent(name)}';
  }

  Future<HttpServer> _start() async {
    final s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    s.listen(_handle, onError: (Object e) => Diag.log('proxy', 'server-error', {'error': '$e'}));
    Diag.log('proxy', 'server', {'port': s.port});
    return s;
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    final seg = req.uri.pathSegments;
    String? url;
    Map<String, String>? headers;
    if (seg.length >= 3 && seg[0] == 'm') {
      headers = _headers[seg[1]];
      try {
        url = utf8.decode(base64Url.decode(seg[2]));
      } catch (_) {}
    }
    if (url == null || headers == null) {
      res.statusCode = HttpStatus.notFound;
      return res.close();
    }
    HttpClientResponse? up;
    final traced = _traceLeft > 0;
    if (traced) _traceLeft--;
    final began = DateTime.now();
    var headMs = -1, bytes = 0;
    void note([Object? error]) {
      if (!traced) return;
      final u = Uri.tryParse(url!);
      final name = u?.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? '';
      Diag.log('proxy', 'req', {
        'at': began.difference(_traceFrom).inMilliseconds,
        'host': u?.host,
        'file': name.length > 40 ? '…${name.substring(name.length - 40)}' : name,
        'range': req.headers.value(HttpHeaders.rangeHeader),
        'status': up?.statusCode,
        'head': headMs,
        'ms': Diag.ms(began),
        'bytes': bytes,
        'error': ?error?.toString(),
      });
    }
    try {
      up = await _fetch(url, headers, req.headers.value(HttpHeaders.rangeHeader), head: req.method == 'HEAD');
      headMs = Diag.ms(began);
      final finalUrl = up.redirects.isEmpty ? Uri.parse(url) : up.redirects.last.location.isAbsolute
          ? up.redirects.last.location
          : Uri.parse(url).resolveUri(up.redirects.last.location);
      final type = up.headers.contentType?.mimeType ?? '';
      final isPlaylist = type.contains('mpegurl') || finalUrl.path.endsWith('.m3u8');
      if (isPlaylist && up.statusCode == 200) {
        final text = await utf8.decodeStream(up);
        final body = utf8.encode(rewrite(text, finalUrl, (u) => _address(seg[1], u)));
        res.statusCode = 200;
        res.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
        res.headers.contentLength = body.length;
        res.add(body);
        bytes = body.length;
        await res.close();
        note();
        return;
      }
      res.statusCode = up.statusCode;
      for (final h in [
        HttpHeaders.contentTypeHeader,
        HttpHeaders.contentLengthHeader,
        HttpHeaders.contentRangeHeader,
        HttpHeaders.acceptRangesHeader,
        HttpHeaders.contentEncodingHeader,
      ]) {
        final v = up.headers.value(h);
        if (v != null) res.headers.set(h, v);
      }
      if (req.method == 'HEAD') {
        await up.drain<void>();
        return await res.close();
      }
      bytes = await _pipe(up, res, url, headers, req.headers.value(HttpHeaders.rangeHeader));
      await res.close();
      note();
    } catch (e) {
      note(e);
      // The player closing a connection mid-file lands here too; only real failures matter.
      if (e is! SocketException && e is! HttpException && e is! _PlayerGone) {
        Diag.log('proxy', 'failed', {'host': Uri.tryParse(url)?.host, 'error': '$e'});
      }
      try {
        if (up == null) {
          res.statusCode = HttpStatus.badGateway;
          await res.close();
        } else {
          await res.close();
        }
      } catch (_) {}
    }
  }

  /// How long the source may send nothing in the middle of a file before the connection counts as
  /// stuck (the player itself would wait minutes).
  static const _stall = Duration(seconds: 12);

  /// The source's body to the player. When the source's connection breaks or gets stuck mid-file, the
  /// rest is asked for from the same byte on and goes on in the same answer: the player sees no break
  /// (its own reconnect lands at the wrong place and gives broken pictures).
  Future<int> _pipe(HttpClientResponse up, HttpResponse res, String url, Map<String, String> headers, String? range) async {
    final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(range ?? '');
    final start = m == null ? 0 : int.parse(m.group(1)!);
    final end = m == null || m.group(2)!.isEmpty ? null : int.parse(m.group(2)!);
    final expected = up.contentLength;
    var sent = 0, unflushed = 0, resumes = 0;
    var from = up;
    while (true) {
      try {
        await for (final chunk in from.timeout(_stall)) {
          try {
            res.add(chunk);
          } catch (e) {
            throw _PlayerGone(e);
          }
          sent += chunk.length;
          unflushed += chunk.length;
          // Not faster than the player takes it.
          if (unflushed > 512 * 1024) {
            unflushed = 0;
            await res.flush().catchError((Object e) => throw _PlayerGone(e));
          }
        }
        if (expected < 0 || sent >= expected) return sent;
        throw const HttpException('short body');
      } on _PlayerGone {
        rethrow;
      } catch (e) {
        if (expected < 0 || resumes >= 4) rethrow;
        resumes++;
        Diag.log('proxy', 'resume', {'host': Uri.tryParse(url)?.host, 'at': sent, 'of': expected, 'n': resumes, 'error': '$e'});
        final r = await _fetch(url, headers, 'bytes=${start + sent}-${end ?? ''}');
        if (r.statusCode != HttpStatus.partialContent) {
          await r.drain<void>();
          throw HttpException('resume: status ${r.statusCode}');
        }
        from = r;
      }
    }
  }

  /// The source's answer, a few times over when its server says 500-503 or the connection drops.
  Future<HttpClientResponse> _fetch(String url, Map<String, String> headers, String? range, {bool head = false}) async {
    Object? last;
    for (var attempt = 0; attempt < 4; attempt++) {
      if (attempt > 0) await Future.delayed(Duration(milliseconds: 500 * attempt));
      try {
        final req = head ? await _client.headUrl(Uri.parse(url)) : await _client.getUrl(Uri.parse(url));
        headers.forEach(req.headers.set);
        req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        if (range != null) req.headers.set(HttpHeaders.rangeHeader, range);
        final r = await req.close().timeout(const Duration(seconds: 20));
        if (r.statusCode >= 500 && r.statusCode <= 503 && attempt < 3) {
          await r.drain<void>();
          last = 'status ${r.statusCode}';
          continue;
        }
        if (attempt > 0) Diag.log('proxy', 'retried', {'host': Uri.parse(url).host, 'attempts': attempt + 1, 'status': r.statusCode});
        return r;
      } on TimeoutException catch (e) {
        last = e;
      } on SocketException catch (e) {
        last = e;
      } on HttpException catch (e) {
        last = e;
      }
    }
    Diag.log('proxy', 'gave-up', {'host': Uri.parse(url).host, 'error': '$last'});
    throw HttpException('$last');
  }

  /// A playlist with every link made absolute and passed through [wrap]. CCDN's failover copies
  /// (the same streams on a second server) go: the player would open both sets.
  @visibleForTesting
  static String rewrite(String text, Uri base, String Function(String) wrap) {
    final out = <String>[];
    final lines = const LineSplitter().convert(text);
    var skipNext = false;
    for (final line in lines) {
      if (skipNext) {
        skipNext = false;
        if (!line.startsWith('#')) continue;
      }
      final hasFailover = line.contains('GROUP-ID="failover') || line.contains('AUDIO="failover');
      if (line.startsWith('#EXT-X-STREAM-INF') && hasFailover) {
        skipNext = true;
        continue;
      }
      if (line.startsWith('#EXT-X-MEDIA') && hasFailover) continue;
      if (line.isEmpty) {
        out.add(line);
      } else if (line.startsWith('#')) {
        out.add(line.replaceAllMapped(RegExp(r'URI="([^"]+)"'), (m) => 'URI="${wrap(base.resolve(m.group(1)!).toString())}"'));
      } else {
        out.add(wrap(base.resolve(line.trim()).toString()));
      }
    }
    return '${out.join('\n')}\n';
  }
}

/// The player closed its connection: nothing to resume.
class _PlayerGone implements Exception {
  _PlayerGone(this.cause);
  final Object cause;
  @override
  String toString() => 'player gone: $cause';
}
