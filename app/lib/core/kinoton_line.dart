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
import 'site_relay.dart';
import 'tizen.dart';

/// KINOGO's video, read over connections that are held on to.
///
/// From some networks (a VPN's exit in Sweden, 25.12) its storage takes about one connection in
/// six: the rest are never answered. One that is taken opens within a second and then gives
/// 4 MB/s for as long as it is kept. The player opened a new connection for every request and
/// waited 20 s for each, so KINOGO "didn't work" while the site, luckier once, played it. Here
/// short tries follow one another until one is taken; it is then kept, and the player and the
/// downloads read through it piece by piece from this small server on the device.
class KinotonLine {
  /// The best quality a line of [bits] a second keeps up with (its films are about this heavy);
  /// the lowest when none does.
  static StreamVariant? fitting(List<StreamVariant> all, int bits) {
    if (all.isEmpty) return null;
    int need(int h) => h >= 1080 ? 6000000 : h >= 720 ? 3000000 : h >= 480 ? 1500000 : h >= 360 ? 700000 : 400000;
    final sorted = List.of(all)..sort((a, b) => b.height.compareTo(a.height));
    return sorted.firstWhere((v) => need(v.height) <= bits, orElse: () => sorted.last);
  }

  KinotonLine._();
  static final shared = KinotonLine._();

  /// How long the storage is tried before it counts as out of reach.
  static const patience = Duration(seconds: 45);

  /// How long the first connection of a film is waited for: where the storage answers at all it does
  /// within 3 s, on a slow VPN within 7. Less when it kept quiet a moment ago.
  static const _firstContact = Duration(seconds: 12), _again = Duration(seconds: 5);
  DateTime? _quietAt;

  static const _firstPiece = 512 << 10;
  static const _piece = 2 << 20;

  /// The next reads logged with their timings (after each start and jump).
  int _trace = 0;

  /// Bytes that came since the start, to tell a slow line from a silent storage.
  int received = 0;

  HttpServer? _server;
  bool _watching = false;
  Future<void>? _reviving;
  final _hosts = <String, _Host>{};

  /// Servers of the storage that kept quiet lately: a film's qualities lie on different ones, and
  /// from a VPN some are out of reach while others answer (26.12: 1080p's silent, 480p's not).
  final _silent = <String, DateTime>{};
  bool _isSilent(String host) {
    final at = _silent[host];
    return at != null && DateTime.now().difference(at) < const Duration(minutes: 5);
  }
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

  /// The film as a list of pieces ([hls]), once the list has come: for watching. The plain file
  /// has 20-30 MB of index before its first picture, the list is 60 KB (26.12).
  Future<String> openList(String hls, {String? token, int? height, bool Function()? gone}) async {
    final began = DateTime.now();
    final tries = [hls];
    if (token != null && height != null && !hls.contains('/$height.mp4')) {
      final own = await _listed(token, height);
      if (own != null) tries.insert(0, listAt(own));
    }
    for (final u in tries) {
      try {
        final f = _file(u);
        if (f.head == null) {
          final (bytes, _) = await _read(f, 0, null, gone);
          if (!utf8.decode(bytes, allowMalformed: true).trimLeft().startsWith('#EXTM3U')) throw const HttpException('no list');
          f.head = bytes;
        }
        Diag.log('kinoton', 'list-open', {'file': Uri.parse(u).pathSegments.last, 'host': f.at?.host, 'ms': Diag.ms(began)});
        _trace = 6;
        await ensure();
        return _pieceAddress(u, 'film.m3u8');
      } on _Refused catch (e) {
        Diag.log('kinoton', 'list-refused', {'file': Uri.parse(u).pathSegments.last, 'status': e.status});
        if (u == tries.last) rethrow;
      }
    }
    throw const HttpException('no list');
  }

  static Stream<List<int>> _stalling(Stream<List<int>> s, int Function() seconds) async* {
    final it = StreamIterator(s);
    try {
      while (await it.moveNext().timeout(Duration(seconds: seconds()))) {
        yield it.current;
      }
    } finally {
      it.cancel().ignore();
    }
  }

  /// The heights of [all] whose servers give their film: each quality lies on a server of its own,
  /// and a VPN may reach one of five. Their lists stay in memory, so opening one is quick then.
  Future<Set<int>> reachable(List<StreamVariant> all, {String? token, bool Function()? gone}) async {
    final ok = <int>{};
    await Future.wait([
      for (final v in all)
        if (v.hls.contains('.m3u8'))
          openList(v.hls, token: token, height: v.height, gone: gone)
              .timeout(const Duration(seconds: 15))
              .then((_) => ok.add(v.height), onError: (Object _) => false),
    ]);
    Diag.log('kinoton', 'reachable', {'of': [for (final v in all) v.height], 'ok': ok.toList()});
    return ok;
  }

  /// The address of the list [hls] on this device, not asked for yet.
  Future<String> wrapList(String hls) async {
    await ensure();
    return _pieceAddress(hls, 'film.m3u8');
  }

  /// The list of pieces the storage makes of a plain file.
  @visibleForTesting
  static String listAt(String mp4) {
    final q = mp4.indexOf('?');
    return q < 0 ? '$mp4:hls:manifest.m3u8' : '${mp4.substring(0, q)}:hls:manifest.m3u8${mp4.substring(q)}';
  }

  String _pieceAddress(String url, String name, [String of = '']) =>
      'http://127.0.0.1:${_server!.port}/h/${base64Url.encode(utf8.encode(url))}/$name${of.isEmpty ? '' : '?of=${of.hashCode}'}';

  /// The pieces of each list opened, in their order, by its link.
  final _pieces = <String, List<String>>{};

  /// Pieces on their way or just come, and which ones are read ahead for each list.
  final _coming = <String, _Piece>{};
  final _next = <String, List<String>>{};
  bool _isNext(String url) => _next.values.any((l) => l.contains(url));

  /// How many pieces are kept ready ahead, read one by one: a TV's own player keeps little in
  /// reserve, and the storage now and then lets a piece wait. Several at once came no faster on a
  /// TV, and the one waited for came later (1.1). mpv has a reserve of its own.
  @visibleForTesting
  static int ahead = Tizen.on ? 5 : 1;

  /// The pieces after the one the player is at, nearest first.
  void _fill(String of) {
    final l = _next[of] ?? const <String>[];
    if (l.any((u) => _coming[u]?.done == false)) return;
    for (final u in l) {
      if (_coming.containsKey(u)) continue;
      // One that failed is asked for again by the player itself.
      _pieceFor(u).bytes.then((_) => _fill(of), onError: (Object _) {}).ignore();
      return;
    }
  }

  _Piece _pieceFor(String url, {bool wait = false}) {
    final had = _coming[url];
    if (had != null) return had..waiting += wait ? 1 : 0;
    final p = _coming[url] = _Piece()..waiting = wait ? 1 : 0;
        // Let go when nobody waits for it and it is no longer the next one (the player jumped).
        p.bytes = _read(_File(url), 0, null, () => p.waiting == 0 && !_isNext(url)).then((x) => x.$1);
        p.bytes.then((_) => p.done = true, onError: (Object _) {
          if (identical(_coming[url], p)) _coming.remove(url);
          return true;
        }).ignore();
    return p;
  }

  /// The list for the player, or one of its pieces; the piece after it is fetched meanwhile.
  Future<void> _serveList(HttpRequest req, String url, String of) async {
    final res = req.response;
    if (Uri.parse(url).path.endsWith('.m3u8')) {
      final f = _file(url);
      f.head ??= (await _read(f, 0, null)).$1;
      final base = f.at ?? Uri.parse(url);
      final pieces = <String>[];
      final body = utf8.encode([
        for (final l in const LineSplitter().convert(utf8.decode(f.head!, allowMalformed: true)))
          if (l.trim().isEmpty || l.startsWith('#')) l else () {
            // "./1080.mp4:hls:seg-1…": a colon in it, so not to be read as a link of its own.
            final u = '${base.resolve(l.trim().startsWith('http') || l.contains('/') ? l.trim() : './${l.trim()}')}';
            pieces.add(u);
            return _pieceAddress(u, 'piece.ts', url);
          }(),
      ].join('\n'));
      _pieces[url] = pieces;
      if (_pieces.length > 4) _pieces.remove(_pieces.keys.first);
      res.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
      res.headers.contentLength = body.length;
      res.add(body);
      return res.close();
    }
    final all = _pieces.entries.where((e) => '${e.key.hashCode}' == of).firstOrNull?.value ?? const <String>[];
    final i = all.indexOf(url);
    final next = i < 0 ? const <String>[] : all.skip(i + 1).take(ahead).toList();
    if (next.isEmpty) {
      _next.remove(of);
    } else {
      _next[of] = next;
    }
    final p = _pieceFor(url, wait: true);
    void onward() {
      if (identical(_next[of], next)) _fill(of);
    }
    // Its own connection from here on, to know when the player has gone (it jumped).
    // ffmpeg asks "from byte 0", and after a break from where it stood.
    final from = int.tryParse(RegExp(r'bytes=(\d+)-').firstMatch(req.headers.value(HttpHeaders.rangeHeader) ?? '')?.group(1) ?? '') ?? 0;
    var waits = true;
    void done() {
      if (waits) p.waiting--;
      waits = false;
    }
    try {
      res.persistentConnection = false;
      final sock = await res.detachSocket(writeHeaders: false);
      sock.listen((_) {}, onError: (Object _) => done(), onDone: done, cancelOnError: true);
      sock.done.then((_) => done(), onError: (Object _) => done()).ignore();
      try {
        final bytes = await p.bytes;
        onward();
        final part = from > 0 && from < bytes.length ? Uint8List.sublistView(bytes, from) : bytes;
        final head = part.length == bytes.length
            ? 'HTTP/1.1 200 OK\r\n'
            : 'HTTP/1.1 206 Partial Content\r\nContent-Range: bytes $from-${bytes.length - 1}/${bytes.length}\r\n';
        sock.add(utf8.encode('${head}Content-Type: video/mp2t\r\nContent-Length: ${part.length}\r\nConnection: close\r\n\r\n'));
        await sock.addStream(Stream.value(part));
        await sock.flush();
        await sock.close();
      } catch (e) {
        if (waits) {
          Diag.log('kinoton', 'piece-failed', {'n': i, 'error': '$e'});
          sock.add(utf8.encode('HTTP/1.1 504 Gateway Timeout\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'));
          await sock.flush().catchError((Object _) {});
        }
        sock.destroy();
      }
    } finally {
      done();
      // Only what is waited for and what comes next stays in memory.
      _coming.removeWhere((u, x) => x.done && x.waiting == 0 && u != url && !_isNext(u));
    }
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

  /// Bytes [a]..[b] of [f] (fewer at its end) and its whole size; all of it when [b] is null.
  Future<(Uint8List, int)> _read(_File f, int a, int? b, [bool Function()? gone]) async {
    final quiet = _quietAt != null && DateTime.now().difference(_quietAt!) < const Duration(minutes: 5);
    var until = DateTime.now().add(f.head != null || dialer != null ? patience : quiet ? _again : _firstContact);
    Object last = TimeoutException('KINOGO');
    var hops = 0;
    // What came before a connection got stuck is kept: the rest is asked for from there.
    final out = BytesBuilder();
    final began = DateTime.now();
    while (DateTime.now().isBefore(until)) {
      if (gone?.call() ?? false) throw const HttpException('left');
      final u = f.at ?? Uri.parse(f.url);
      final host = _hosts.putIfAbsent('${u.scheme}://${u.host}:${u.port}', () => _Host(u, () => dialer));
      final _Line line;
      try {
        // Nothing of the file yet: another quality may lie on a server that answers.
        if (f.at != null && f.head == null && _isSilent(u.host)) throw KinotonAway(u.host);
        final soon = DateTime.now().add(Duration(seconds: f.head == null ? 13 : 20));
        line = await host.take(f.at != null && soon.isBefore(until) ? soon : until, gone);
      } on TimeoutException catch (e) {
        // The server the storage named keeps quiet: it may name another.
        if (f.at != null) {
          _silent[u.host] = DateTime.now();
          f.at = null;
          if (f.head == null) throw KinotonAway(u.host);
        } else if (f.head == null && !(gone?.call() ?? false)) {
          _quietAt = DateTime.now();
        }
        last = e;
        continue;
      }
      _quietAt = null;
      until = began.add(patience);
      var good = false;
      int? onLine;
      final got = DateTime.now();
      try {
        final req = await line.client.getUrl(u).timeout(const Duration(seconds: 8));
        req.followRedirects = false;
        Net.headers(Provider.kinoton).forEach(req.headers.set);
        req.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        final from = a + out.length;
        final ranged = b != null || out.isNotEmpty;
        if (ranged) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$from-${b ?? ''}');
        final r = await req.close().timeout(const Duration(seconds: 12));
        if (r.isRedirect) {
          final to = r.headers.value(HttpHeaders.locationHeader);
          await r.drain<void>().timeout(const Duration(seconds: 8));
          good = true;
          if (to == null || ++hops > 5) throw const _Refused(502);
          f.at = u.resolve(to);
          Diag.log('kinoton', 'sent-on', {'from': u.host, 'to': f.at!.host, 'ms': Diag.ms(got)});
          continue;
        }
        if (b == null && ranged && r.statusCode == HttpStatus.ok) out.clear(); // it gives no parts
        if (r.statusCode != HttpStatus.partialContent && !(b == null && r.statusCode == HttpStatus.ok)) {
          // Not a server's bad moment but its answer: the link is old, or from another address.
          if (r.statusCode < 500) throw _Refused(r.statusCode);
          throw HttpException('HTTP ${r.statusCode}');
        }
        final total = int.tryParse('${r.headers.value(HttpHeaders.contentRangeHeader)}'.split('/').last) ?? 0;
        final due = r.contentLength < 0 ? -1 : out.length + r.contentLength;
        // Every connection standing still after exactly 16 KB: something on the way (some VPNs')
        // lets no more through to this server, however often it is tried (26.12).
        onLine = 0;
        await for (final x in _stalling(r, () => onLine! < 20000 ? 4 : 6)) {
          onLine = onLine! + x.length;
          out.add(x);
          received += x.length;
        }
        if (b == null ? out.isEmpty || due >= 0 && out.length != due : total <= 0 || out.length != min(b + 1, total) - a) throw const HttpException('cut short');
        good = true;
        _silent.remove(u.host);
        if (_trace > 0) {
          _trace--;
          Diag.log('kinoton', 'read', {'at': a >> 10, 'kb': out.length >> 10, 'line': Diag.ms(began) - Diag.ms(got), 'ms': Diag.ms(got)});
        }
        return (out.takeBytes(), total);
      } on _Refused {
        rethrow;
      } catch (e) {
        last = e;
        Diag.log('kinoton', 'line-lost', {'host': u.host, 'at': a >> 10, 'kb': out.length >> 10, 'ms': Diag.ms(got), 'error': '$e'});
        if (e is TimeoutException && onLine != null && onLine > 12000 && onLine < 20000 && f.at != null && f.head == null) {
          _silent[u.host] = DateTime.now();
          throw KinotonAway(u.host);
        }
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
      if (seg.length > 1 && seg.first == 'h') {
        return await _serveList(req, utf8.decode(base64Url.decode(seg[1])), req.uri.queryParameters['of'] ?? '');
      }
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

/// The server this file lies on is out of reach; another quality may lie on another one.
class KinotonAway implements Exception {
  const KinotonAway(this.host);
  final String host;
  @override
  String toString() => '$host не отвечает';
}

class _Refused implements Exception {
  const _Refused(this.status);
  final int status;
  @override
  String toString() => 'HTTP $status';
}

class _Piece {
  late final Future<Uint8List> bytes;
  int waiting = 0;
  bool done = false;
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

  /// Short tries one after another: a connection that is going to be taken is taken within a second.
  /// On a slow line (a VPN of 115 KB/s, 26.12) the tries themselves fill it: a dozen at once needed
  /// 5-7 s each, all were cut off at 4 s and KINOGO never opened. So few at a time, and every other
  /// one has long enough for such a line.
  Future<void> _dial() async {
    if (_dialing || _open >= _most) return;
    _dialing = true;
    final began = DateTime.now();
    var tries = 0;
    var won = false;
    var flying = 0;
    try {
      while (!won && _waiting.isNotEmpty) {
        if (flying >= 4) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          continue;
        }
        tries++;
        flying++;
        unawaited(_connect(Duration(seconds: tries.isOdd ? 12 : 4)).then((s) {
          if (_open >= _most) return s.destroy();
          _open++;
          if (!won) Diag.log('kinoton', 'line', {'host': uri.host, 'tries': tries, 'ms': Diag.ms(began)});
          won = true;
          _hand(_Line(s));
        }, onError: (Object _) {}).whenComplete(() => flying--));
        for (var i = 0; i < 7 && !won; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      }
    } finally {
      _dialing = false;
    }
  }

  Future<Socket> _connect(Duration limit) async {
    final tls = uri.scheme == 'https';
    final own = dialer();
    if (own != null) return own(uri.host, uri.port, tls);
    final Socket s;
    if (tls && SiteRelay.shared.routes(uri.host)) {
      s = await SiteRelay.shared.connect(uri.host, uri.port);
    } else {
      s = await Socket.connect((await Dns.lookup(uri.host, v4: true)).first, uri.port, timeout: limit);
    }
    if (!tls) return s;
    return SecureSocket.secure(s, host: uri.host).timeout(limit, onTimeout: () {
      s.destroy();
      throw const SocketException('TLS timed out');
    });
  }
}
