import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'diag.dart';
import 'loopback.dart';
import 'models.dart';
import 'net.dart';

/// KINOGO's video, read over connections that are held on to.
///
/// From some networks (a VPN's exit in Sweden, 25.12) its storage takes about one connection in
/// six: the rest are never answered. One that is taken opens within a second and then gives
/// 4 MB/s for as long as it is kept. The player opened a new connection for every request and
/// waited 20 s for each, so KINOGO "didn't work" while the site, luckier once, played it. Here
/// short tries follow one another until one is taken; it is then kept, and the player and the
/// downloads read through it piece by piece from this small server on the device.
class KinotonLine {
  KinotonLine._();
  static final shared = KinotonLine._();

  /// How long the storage is tried before it counts as out of reach.
  static const patience = Duration(seconds: 45);

  static const _firstPiece = 512 << 10;
  static const _piece = 2 << 20;

  /// The next reads logged with their timings (after each start and jump).
  int _trace = 0;

  HttpServer? _server;
  bool _watching = false;
  Future<void>? _reviving;
  final _hosts = <String, _Host>{};
  final _files = <String, _File>{};

  @visibleForTesting
  Future<Socket> Function(String host, int port, bool tls)? dialer;

  Future<void> ensure() async {
    if (_reviving != null) await _reviving;
    _server ??= await _start();
  }

  Future<HttpServer> _start([int port = 0]) async {
    final s = await Loopback.bind(port);
    s.listen(_handle, onError: (Object e) => Diag.log('kinoton', 'server-error', {'error': '$e'}));
    if (!_watching) {
      _watching = true;
      Loopback.onResume(_revive);
    }
    return s;
  }

  Future<void> _revive() => _reviving ??= () async {
        final s = _server;
        if (s == null) return;
        try {
          _server = await Loopback.revived(s, 'kinoton', _start) ?? s;
        } catch (e) {
          _server = null;
          Diag.log('kinoton', 'server-failed', {'error': '$e'});
        }
      }()
          .whenComplete(() => _reviving = null);

  /// The address of [url] on this device.
  Future<String> wrap(String url) async {
    await ensure();
    return 'http://127.0.0.1:${_server!.port}/k/${base64Url.encode(utf8.encode(url))}/film.mp4';
  }

  /// [wrap] once the file has begun to come. [token] and [height] get the real file of that
  /// quality: the page gives 720.mp4 under "1080p", the 1080 one is only in its download list.
  Future<String> open(String url, {String? token, int? height, bool Function()? gone}) async {
    final began = DateTime.now();
    if (token != null && height != null && !url.endsWith('/$height.mp4')) {
      url = await _listed(token, height) ?? url;
    }
    final f = _file(url);
    if (f.head == null) {
      final (bytes, total) = await _read(f, 0, _firstPiece - 1, gone);
      f
        ..head = bytes
        ..total = total;
    }
    Diag.log('kinoton', 'line-open', {'file': Uri.parse(url).pathSegments.last, 'mb': f.total >> 20, 'host': f.at?.host, 'ms': Diag.ms(began)});
    return wrap(url);
  }

  /// The link of [height] in the player's own download list.
  Future<String?> _listed(String token, int height) async {
    final c = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..connectionFactory = Dns.connectV4;
    try {
      final req = await c.postUrl(Uri.parse('https://player.kinoton.cc/api/download')).timeout(const Duration(seconds: 8));
      Net.headers(Provider.kinoton).forEach(req.headers.set);
      req.headers.contentType = ContentType.json;
      req.headers.set('Origin', 'https://player.kinoton.cc');
      req.write(jsonEncode({'file': token}));
      final r = await req.close().timeout(const Duration(seconds: 8));
      final body = await r.transform(utf8.decoder).join().timeout(const Duration(seconds: 8));
      return listed(body, height);
    } catch (e) {
      Diag.log('kinoton', 'list-failed', {'error': '$e'});
      return null;
    } finally {
      c.close(force: true);
    }
  }

  @visibleForTesting
  static String? listed(String body, int height) {
    final j = jsonDecode(body);
    if (j is! List) return null;
    for (final x in j) {
      if (x is Map && '${x['quality']}' == '${height}p' && x['url'] is String) return x['url'] as String;
    }
    return null;
  }

  _File _file(String url) {
    final f = _files.remove(url) ?? _File(url);
    _files[url] = f; // the latest last; the old ones let go of their beginnings
    if (_files.length > 6) _files.remove(_files.keys.first);
    return f;
  }

  /// Bytes [a]..[b] of [f] (fewer at its end) and its whole size.
  Future<(Uint8List, int)> _read(_File f, int a, int b, [bool Function()? gone]) async {
    final until = DateTime.now().add(patience);
    Object last = TimeoutException('KINOGO');
    var hops = 0;
    final began = DateTime.now();
    while (DateTime.now().isBefore(until)) {
      if (gone?.call() ?? false) throw const HttpException('left');
      final u = f.at ?? Uri.parse(f.url);
      final host = _hosts.putIfAbsent('${u.scheme}://${u.host}:${u.port}', () => _Host(u, () => dialer));
      final _Line line;
      try {
        final soon = DateTime.now().add(const Duration(seconds: 20));
        line = await host.take(f.at != null && soon.isBefore(until) ? soon : until, gone);
      } on TimeoutException catch (e) {
        // The server the storage named keeps quiet: it may name another.
        if (f.at != null) f.at = null;
        last = e;
        continue;
      }
      var good = false;
      final got = DateTime.now();
      try {
        final req = await line.client.getUrl(u).timeout(const Duration(seconds: 8));
        req.followRedirects = false;
        Net.headers(Provider.kinoton).forEach(req.headers.set);
        req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=$a-$b');
        final r = await req.close().timeout(const Duration(seconds: 12));
        if (r.isRedirect) {
          final to = r.headers.value(HttpHeaders.locationHeader);
          await r.drain<void>().timeout(const Duration(seconds: 8));
          good = true;
          if (to == null || ++hops > 5) throw const _Refused(502);
          f.at = u.resolve(to);
          continue;
        }
        if (r.statusCode != HttpStatus.partialContent) {
          // Not a server's bad moment but its answer: the link is old, or from another address.
          if (r.statusCode < 500) throw _Refused(r.statusCode);
          throw HttpException('HTTP ${r.statusCode}');
        }
        final total = int.tryParse('${r.headers.value(HttpHeaders.contentRangeHeader)}'.split('/').last) ?? 0;
        final out = BytesBuilder(copy: false);
        await for (final x in r.timeout(const Duration(seconds: 10))) {
          out.add(x);
        }
        if (total <= 0 || out.length != min(b + 1, total) - a) throw const HttpException('cut short');
        good = true;
        if (_trace > 0) {
          _trace--;
          Diag.log('kinoton', 'read', {'at': a >> 10, 'kb': out.length >> 10, 'line': Diag.ms(began) - Diag.ms(got), 'ms': Diag.ms(got)});
        }
        return (out.takeBytes(), total);
      } on _Refused {
        rethrow;
      } catch (e) {
        last = e;
        await Future<void>.delayed(const Duration(milliseconds: 300));
      } finally {
        host.give(line, good);
      }
    }
    throw last;
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    var begun = false;
    var left = false;
    Socket? out;
    try {
      final seg = req.uri.pathSegments;
      if (seg.length < 2 || seg.first != 'k') {
        res.statusCode = HttpStatus.notFound;
        return await res.close();
      }
      final url = utf8.decode(base64Url.decode(seg[1]));
      final f = _file(url);
      final m = RegExp(r'bytes=(\d+)-(\d*)').firstMatch(req.headers.value(HttpHeaders.rangeHeader) ?? '');
      var pos = m == null ? 0 : int.parse(m.group(1)!);
      if (f.head == null) {
        final (bytes, total) = await _read(f, 0, _firstPiece - 1, () => left);
        f
          ..head = bytes
          ..total = total;
      }
      final total = f.total;
      final end = m == null || m.group(2)!.isEmpty ? total - 1 : min(int.parse(m.group(2)!), total - 1);
      if (pos >= total || end < pos) {
        res.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        res.headers.set(HttpHeaders.contentRangeHeader, 'bytes */$total');
        return await res.close();
      }
      res.statusCode = m == null ? HttpStatus.ok : HttpStatus.partialContent;
      res.headers.contentType = ContentType('video', 'mp4');
      res.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
      res.headers.contentLength = end - pos + 1;
      if (m != null) res.headers.set(HttpHeaders.contentRangeHeader, 'bytes $pos-$end/$total');
      begun = true;
      _trace = 6;
      Diag.log('kinoton', 'asked', {'at': pos >> 10, 'to': end >> 10});
      if (req.method == 'HEAD') return await res.close();
      // The connection itself from here on: HttpResponse doesn't tell when the player has gone, and
      // after every jump the old place was read on and on, taking the lines from the new one.
      res.persistentConnection = false;
      final sock = out = await res.detachSocket();
      void closed() => left = true;
      sock.listen((_) {}, onError: (Object _) => closed(), onDone: closed, cancelOnError: true);
      sock.done.then((_) => closed(), onError: (Object _) => closed()).ignore();
      final head = f.head!;
      if (pos < head.length) {
        final to = min(end + 1, head.length);
        await sock.addStream(Stream.value(Uint8List.sublistView(head, pos, to)));
        pos = to;
      }
      // Small at first, so a jump shows its picture soon.
      var size = _firstPiece;
      Future<(Uint8List, int)>? next;
      while (pos <= end && !left) {
        final to = min(pos + size - 1, end);
        final (bytes, _) = await (next ?? _read(f, pos, to, () => left));
        pos += bytes.length;
        size = min(_piece, size * 2);
        // The piece after it comes while this one is being taken.
        next = pos > end ? null : _read(f, pos, min(pos + size - 1, end), () => left);
        next?.ignore();
        await sock.addStream(Stream.value(bytes));
      }
      await sock.flush();
      await sock.close();
      sock.destroy();
    } catch (e) {
      if (!left) Diag.log('kinoton', 'line-failed', {'error': '$e', 'begun': begun});
      try {
        // Begun, it is cut short (fewer bytes than promised): the reader sees the rest is missing.
        if (out != null) return out.destroy();
        if (!begun) res.statusCode = e is _Refused ? e.status : HttpStatus.gatewayTimeout;
        await res.close();
      } catch (_) {}
    }
  }
}

class _Refused implements Exception {
  const _Refused(this.status);
  final int status;
  @override
  String toString() => 'HTTP $status';
}

class _File {
  _File(this.url);
  final String url;

  /// The server the storage sent us to for this file.
  Uri? at;
  Uint8List? head;
  int total = 0;
}

/// One open connection, in an HttpClient of its own.
class _Line {
  _Line(Socket s) {
    var used = false;
    client
      ..autoUncompress = false
      ..maxConnectionsPerHost = 1
      ..idleTimeout = const Duration(seconds: 55)
      ..connectionFactory = (_, _, _) async {
        // Its connection was closed: this line is over (a new one is dialled in short tries).
        if (used) throw const SocketException('line closed');
        used = true;
        return ConnectionTask.fromSocket(Future.value(s), s.destroy);
      };
  }
  final client = HttpClient();
}

/// The connections to one server: two at most, dialled in short tries.
class _Host {
  _Host(this.uri, this.dialer);
  final Uri uri;
  final Future<Socket> Function(String host, int port, bool tls)? Function() dialer;

  static const _most = 2;
  final _free = <_Line>[];
  final _waiting = <Completer<_Line>>[];
  var _open = 0;
  bool _dialing = false;

  /// A line to read by: a free one, or the first to be freed or opened before [until].
  Future<_Line> take(DateTime until, bool Function()? gone) async {
    if (_free.isNotEmpty) return _free.removeLast();
    final c = Completer<_Line>();
    _waiting.add(c);
    unawaited(_dial());
    while (!c.isCompleted) {
      if (DateTime.now().isAfter(until) || (gone?.call() ?? false)) {
        _waiting.remove(c);
        throw TimeoutException('${uri.host} не отвечает');
      }
      await Future.any([c.future, Future<void>.delayed(const Duration(milliseconds: 500))]);
      if (!c.isCompleted) unawaited(_dial());
    }
    return c.future;
  }

  void give(_Line l, bool good) {
    if (!good) {
      _open--;
      l.client.close(force: true);
      return;
    }
    _hand(l);
  }

  void _hand(_Line l) {
    if (_waiting.isNotEmpty) {
      _waiting.removeLast().complete(l); // the latest asked: a jump goes before reading ahead
    } else {
      _free.add(l);
    }
  }

  /// A try every 0.35 s, 4 s each: a connection that is going to be taken is taken within one.
  Future<void> _dial() async {
    if (_dialing || _open >= _most) return;
    _dialing = true;
    final began = DateTime.now();
    var tries = 0;
    var won = false;
    try {
      while (!won && _waiting.isNotEmpty) {
        tries++;
        unawaited(_connect().then((s) {
          if (_open >= _most) return s.destroy();
          _open++;
          if (!won) Diag.log('kinoton', 'line', {'host': uri.host, 'tries': tries, 'ms': Diag.ms(began)});
          won = true;
          _hand(_Line(s));
        }, onError: (Object _) {}));
        for (var i = 0; i < 7 && !won; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    } finally {
      _dialing = false;
    }
  }

  Future<Socket> _connect() async {
    final tls = uri.scheme == 'https';
    final own = dialer();
    if (own != null) return own(uri.host, uri.port, tls);
    final to = (await Dns.lookup(uri.host, v4: true)).first;
    final s = await Socket.connect(to, uri.port, timeout: const Duration(seconds: 4));
    if (!tls) return s;
    return SecureSocket.secure(s, host: uri.host).timeout(const Duration(seconds: 4), onTimeout: () {
      s.destroy();
      throw const SocketException('TLS timed out');
    });
  }
}
