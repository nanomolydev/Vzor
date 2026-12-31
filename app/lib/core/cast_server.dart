import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'diag.dart';
import 'fmp4_ts.dart';

enum CastFormat {
  hls('application/x-mpegurl', 'm3u8'),
  dash('application/dash+xml', 'mpd'),
  mp4('video/mp4', 'mp4'),
  mkv('video/x-matroska', 'mkv'),
  ts('video/mpeg', 'ts');

  const CastFormat(this.mime, this.ext);
  final String mime, ext;
}

/// The film for a TV in the home network. The player's own servers answer on 127.0.0.1 only; this one
/// answers on the network address, to the chosen TV alone, by addresses with a secret in them, and
/// passes on nothing but what it was given and what its lists point at. Up only while a TV plays.
class CastServer {
  CastServer._(this._server, this.own, this.tv) : _secret = _random();

  final HttpServer _server;
  final InternetAddress own, tv;
  final String _secret;
  final _ports = <int>{};
  final _files = <String, File>{};
  final _client = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..autoUncompress = false
    ..maxConnectionsPerHost = 12;

  /// The TV asked for something.
  bool asked = false;

  static String _random() {
    final r = Random.secure();
    return [for (var i = 0; i < 16; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
  }

  static Future<CastServer> start(InternetAddress own, InternetAddress tv) async {
    final s = CastServer._(await HttpServer.bind(own, 0), own, tv);
    s._server.listen((r) => unawaited(s._handle(r)), onError: (Object _) {});
    return s;
  }

  Future<void> close() async {
    _client.close(force: true);
    await _server.close(force: true);
  }

  String get _root => 'http://${own.address}:${_server.port}/$_secret';

  /// The address for the TV of [source]: one of the app's own servers' or a file on this device.
  /// The path ends with the format's usual ending: some TVs go by it.
  String share(String source, CastFormat format) {
    final u = Uri.tryParse(source);
    if (u != null && u.scheme == 'http' && u.host == '127.0.0.1') {
      _ports.add(u.port);
      return _out(source);
    }
    final id = '${_files.length}';
    _files[id] = File(source.startsWith('file:') ? Uri.parse(source).toFilePath() : source);
    return '$_root/f/$id/film.${format.ext}';
  }

  /// [list]'s pieces as one endless file from [from] on, for TVs that know no lists.
  String shareJoined(String list, Duration from) {
    _ports.add(Uri.parse(list).port);
    return '$_root/t/${base64Url.encode(utf8.encode(list))}/${from.inMilliseconds}/film.ts';
  }

  String _out(String loopback) {
    final u = Uri.parse(loopback);
    return '$_root/l/${u.port}${loopback.substring('${u.scheme}://${u.authority}'.length)}';
  }

  /// The links to the app's own servers in a list, made to come through here.
  @visibleForTesting
  String rewrite(String text) => text.replaceAllMapped(RegExp(r'http://127\.0\.0\.1:(\d+)'), (m) {
        final port = int.parse(m.group(1)!);
        _ports.add(port);
        return '$_root/l/$port';
      });

  static void _open(HttpHeaders h) => h
    ..set('Access-Control-Allow-Origin', '*')
    ..set('Access-Control-Allow-Headers', 'Content-Type, Accept-Encoding, Range')
    ..set('Access-Control-Expose-Headers', 'Content-Length, Content-Range');

  /// What DLNA sets ask about: whether jumps by bytes work.
  static String dlna({required bool seek}) =>
      'DLNA.ORG_OP=${seek ? '01' : '00'};DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000';

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      final seg = req.uri.pathSegments;
      if (req.connectionInfo?.remoteAddress.address != tv.address || seg.length < 3 || seg[0] != _secret) {
        res.statusCode = HttpStatus.forbidden;
        return await res.close();
      }
      asked = true;
      _open(res.headers);
      if (req.method == 'OPTIONS') return await res.close();
      if (req.method != 'GET' && req.method != 'HEAD') {
        res.statusCode = HttpStatus.methodNotAllowed;
        return await res.close();
      }
      switch (seg[1]) {
        case 'f':
          await _file(req, _files[seg[2]]);
        case 'l':
          final port = int.tryParse(seg[2]);
          if (port == null || !_ports.contains(port)) {
            res.statusCode = HttpStatus.notFound;
            return await res.close();
          }
          final path = '${req.uri}'.substring('/$_secret/l/$port'.length);
          await _relay(req, Uri.parse('http://127.0.0.1:$port$path'));
        case 't':
          await _joined(req, utf8.decode(base64Url.decode(seg[2])), Duration(milliseconds: int.parse(seg[3])));
        default:
          res.statusCode = HttpStatus.notFound;
          await res.close();
      }
    } catch (e) {
      Diag.log('cast', 'serve-failed', {'error': '$e'.split('\n').first});
      try {
        res.statusCode = HttpStatus.badGateway;
      } catch (_) {}
      await res.close().catchError((Object _) {});
    }
  }

  Future<HttpClientResponse> _get(Uri u, [String? range]) async {
    final r = await _client.getUrl(u);
    if (range != null) r.headers.set(HttpHeaders.rangeHeader, range);
    return r.close();
  }

  static bool _isList(String type, Uri u) =>
      type.contains('mpegurl') || type.contains('dash+xml') || u.path.endsWith('.m3u8') || u.path.endsWith('.mpd');

  Future<void> _relay(HttpRequest req, Uri u) async {
    final res = req.response;
    final up = await _get(u, req.headers.value(HttpHeaders.rangeHeader));
    res.statusCode = up.statusCode;
    final type = up.headers.value(HttpHeaders.contentTypeHeader) ?? 'application/octet-stream';
    if (up.statusCode == 200 && _isList(type, u)) {
      final body = utf8.encode(rewrite(await utf8.decodeStream(up)));
      res.headers
        ..set(HttpHeaders.contentTypeHeader, type.contains('dash') || u.path.endsWith('.mpd') ? CastFormat.dash.mime : CastFormat.hls.mime)
        ..contentLength = body.length;
      if (req.method == 'GET') res.add(body);
      return res.close();
    }
    res.headers.set(HttpHeaders.contentTypeHeader, type);
    for (final h in const [HttpHeaders.contentRangeHeader, HttpHeaders.acceptRangesHeader]) {
      final v = up.headers.value(h);
      if (v != null) res.headers.set(h, v);
    }
    res.headers
      ..set('transferMode.dlna.org', 'Streaming')
      ..set('contentFeatures.dlna.org', dlna(seek: true));
    if (up.contentLength >= 0) res.headers.contentLength = up.contentLength;
    if (req.method == 'HEAD') {
      up.listen((_) {}).cancel().ignore();
      // Headers only: closing by [HttpResponse.close] is right for HEAD, whatever the length says.
      return res.close();
    }
    await res.addStream(up);
    await res.close();
  }

  Future<void> _file(HttpRequest req, File? f) async {
    final res = req.response;
    if (f == null || !await f.exists()) {
      res.statusCode = HttpStatus.notFound;
      return res.close();
    }
    final size = await f.length();
    final m = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(req.headers.value(HttpHeaders.rangeHeader) ?? '');
    var from = 0, to = size - 1;
    if (m != null) {
      final a = int.tryParse(m.group(1)!), b = int.tryParse(m.group(2)!);
      if (a == null) {
        from = max(0, size - (b ?? 0));
      } else {
        from = a;
        to = min(b ?? to, to);
      }
      if (from > to) {
        res
          ..statusCode = HttpStatus.requestedRangeNotSatisfiable
          ..headers.set(HttpHeaders.contentRangeHeader, 'bytes */$size');
        return res.close();
      }
      res
        ..statusCode = HttpStatus.partialContent
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes $from-$to/$size');
    }
    final ext = req.uri.path.split('.').last;
    res.headers
      ..set(HttpHeaders.contentTypeHeader, CastFormat.values.firstWhere((x) => x.ext == ext, orElse: () => CastFormat.mp4).mime)
      ..set(HttpHeaders.acceptRangesHeader, 'bytes')
      ..set('transferMode.dlna.org', 'Streaming')
      ..set('contentFeatures.dlna.org', dlna(seek: true))
      ..contentLength = to - from + 1;
    if (req.method == 'GET') await res.addStream(f.openRead(from, to + 1));
    await res.close();
  }

  Future<void> _joined(HttpRequest req, String list, Duration from) async {
    final res = req.response;
    res.headers
      ..set(HttpHeaders.contentTypeHeader, CastFormat.ts.mime)
      ..set('transferMode.dlna.org', 'Streaming')
      ..set('contentFeatures.dlna.org', dlna(seek: false));
    if (req.method == 'HEAD') return res.close();
    final pieces = await joinable(list);
    if (pieces == null) throw const FormatException('not joinable');
    final head = _heads[list];
    // A new one for every answer: it counts its packets from the first.
    final made = head == null ? null : Fmp4Ts.of(head);
    var t = Duration.zero;
    for (final (len, url) in pieces) {
      t += len;
      if (t <= from) continue;
      if (made != null) {
        res.add(made.piece(await _whole(url)));
        await res.flush(); // no further ahead than the TV takes
        continue;
      }
      final up = await _get(Uri.parse(url));
      if (up.statusCode != 200) throw HttpException('${up.statusCode}');
      await res.addStream(up);
    }
    await res.close();
  }

  /// A piece as a whole; a failed one is asked for again, as the TV can't.
  Future<Uint8List> _whole(String url) async {
    for (var tries = 1;; tries++) {
      try {
        final r = await _get(Uri.parse(url)).timeout(const Duration(seconds: 20));
        if (r.statusCode != 200) throw HttpException('${r.statusCode}');
        final out = BytesBuilder(copy: false);
        await r.timeout(const Duration(seconds: 20)).forEach(out.add);
        return out.takeBytes();
      } catch (_) {
        if (tries == 4) rethrow;
        await Future<void>.delayed(Duration(seconds: tries));
      }
    }
  }

  /// The header pieces of the lists whose pieces are MP4 (see [Fmp4Ts]).
  final _heads = <String, Uint8List>{};

  /// The pieces of [list] when they make one file put together (MPEG-TS with the sound inside, or MP4
  /// that is made into it), of its best quality; null when they don't.
  Future<List<(Duration, String)>?> joinable(String list) async {
    var at = Uri.parse(list);
    Future<String> read() async {
      final r = await _get(at);
      if (r.statusCode != 200) throw HttpException('${r.statusCode}', uri: at);
      return utf8.decodeStream(r);
    }

    var text = await read();
    final best = bestVariant(text);
    if (text.contains('#EXT-X-STREAM-INF')) {
      if (best == null) return null;
      at = at.resolve(best);
      text = await read();
    }
    final head = RegExp(r'#EXT-X-MAP:[^\n]*URI="([^"]+)"').allMatches(text).map((m) => m.group(1)!).toSet();
    if (head.length == 1 && !text.contains('BYTERANGE')) {
      final init = _heads[list] ??= await _whole('${at.resolve(head.first)}');
      if (Fmp4Ts.of(init) == null) return null;
      text = text.replaceAll(RegExp(r'#EXT-X-MAP:[^\n]*'), '');
    }
    return piecesOf(text, at);
  }

  /// The heaviest stream of a list of streams; null when the sound comes apart from the picture.
  @visibleForTesting
  static String? bestVariant(String master) {
    if (RegExp(r'#EXT-X-MEDIA:[^\n]*TYPE=AUDIO[^\n]*URI=').hasMatch(master)) return null;
    String? best;
    var most = -1;
    for (final m in RegExp(r'#EXT-X-STREAM-INF:([^\n]*)\n\s*([^#\s]\S*)').allMatches(master)) {
      final bits = int.tryParse(RegExp(r'BANDWIDTH=(\d+)').firstMatch(m.group(1)!)?.group(1) ?? '') ?? 0;
      if (bits > most) {
        most = bits;
        best = m.group(2);
      }
    }
    return best;
  }

  @visibleForTesting
  static List<(Duration, String)>? piecesOf(String text, Uri base) {
    if (text.contains('#EXT-X-MAP') || RegExp(r'#EXT-X-KEY:(?!METHOD=NONE)').hasMatch(text)) return null;
    final out = <(Duration, String)>[];
    var len = 0.0;
    for (final l in const LineSplitter().convert(text)) {
      final x = l.trim();
      if (x.startsWith('#EXTINF:')) {
        len = double.tryParse(x.substring(8).split(',').first.trim()) ?? 0;
      } else if (x.isNotEmpty && !x.startsWith('#')) {
        out.add((Duration(milliseconds: (len * 1000).round()), '${base.resolve(x)}'));
      }
    }
    return out.isEmpty ? null : out;
  }

  /// What [source] is, by its first bytes: names lie.
  Future<CastFormat?> formatOf(String source) async {
    List<int> head;
    if (source.startsWith('http://127.0.0.1:')) {
      final r = await _get(Uri.parse(source), 'bytes=0-1023').timeout(const Duration(seconds: 25));
      if (r.statusCode >= 400) throw HttpException('${r.statusCode}');
      final got = <int>[];
      await for (final b in r.timeout(const Duration(seconds: 25))) {
        got.addAll(b);
        if (got.length >= 512) break;
      }
      head = got;
    } else {
      final f = File(source.startsWith('file:') ? Uri.parse(source).toFilePath() : source);
      head = await f.openRead(0, 1024).expand((b) => b).toList();
    }
    return formatIn(head);
  }

  @visibleForTesting
  static CastFormat? formatIn(List<int> b) {
    final text = latin1.decode(b.take(1024).toList(), allowInvalid: true);
    if (text.trimLeft().startsWith('#EXTM3U') || text.contains('#EXTM3U')) return CastFormat.hls;
    if (text.contains('<MPD')) return CastFormat.dash;
    if (b.length > 8 && text.substring(4, 8) == 'ftyp') return CastFormat.mp4;
    if (b.length > 4 && b[0] == 0x1A && b[1] == 0x45 && b[2] == 0xDF && b[3] == 0xA3) return CastFormat.mkv;
    if (b.length > 188 && b[0] == 0x47 && b[188] == 0x47) return CastFormat.ts;
    return null;
  }
}
