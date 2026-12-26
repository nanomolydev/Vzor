import 'dart:async';
import 'dart:math';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'diag.dart';
import 'loopback.dart';
import 'net.dart';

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
    ..autoUncompress = false
    ..connectionFactory = Dns.connect;

  /// The requests of the player open now.
  var _turn = _Turn();

  /// Another player or episode opens: whatever was still being fetched for the last one stops. It
  /// went on for a minute (four tries of 20 s for each piece) and on a slow line kept the next
  /// player from starting (26.12).
  ///
  /// [same]: the same stream again in a lighter picture; its lists still coming go on, they are
  /// needed again (on a slow line they are a third of the wait).
  void newTurn({bool same = false}) {
    if (same) {
      _turn.wave++;
      _ahead.removeWhere((u, _) => !_isList(u));
      for (final w in List.of(_turn.queue)) {
        w.complete();
      }
      _turn.queue.clear();
      for (final e in _turn.live.entries.toList()) {
        if (_isList('${e.value.uri}')) continue;
        e.value.abort();
        _turn.live.remove(e.key);
      }
      return;
    }
    final old = _turn;
    _turn = _Turn();
    _ahead.clear();
    for (final w in old.queue) {
      w.complete();
    }
    // Connections doing nothing stay open: on a slow line a new one takes seconds.
    for (final r in old.live.values.toList()) {
      r.abort();
    }
    old.live.clear();
  }

  static bool _isList(String url) {
    final p = Uri.tryParse(url)?.path ?? '';
    return p.endsWith('.m3u8') || p.endsWith('.mpd');
  }

  /// Lists of whole films (never ACDN's) as the source gave them, for ten minutes: the player asks
  /// for some twice, and opened again in a lighter picture it read all of them again (26.12).
  final _lists = <String, ({DateTime at, _Whole list})>{};

  _Whole? _listOf(String url) {
    _lists.removeWhere((_, v) => DateTime.now().difference(v.at) > const Duration(minutes: 10));
    return _lists[url]?.list;
  }

  void _keepList(String url, _Whole w) {
    _lists[url] = (at: DateTime.now(), list: w);
    if (_lists.length > 24) _lists.remove(_lists.keys.first);
  }

  /// Requests waiting for their answer to begin, a few at a time: on a slow line a dozen
  /// connections opened at once each took longer than it was given, and none came.
  static const _atOnce = 4;

  /// The most a film may take, bits a second, when the line is slow: qualities above it are left out
  /// of CCDN's lists (the lightest always stays). Null: no limit.
  int? cap;

  /// The film opens at its beginning, not in the middle.
  bool fromStart = true;

  /// How many first pieces of each list are worth fetching ahead: opened in the middle, a film's
  /// second piece is not read at all, and on a slow line three megabytes of them held up the ones
  /// that were (26.12).
  int get _first => cap != null ? 0 : fromStart ? 2 : 1;

  /// The last list had nothing lighter to give than it did.
  bool lightest = false;

  /// The heaviest quality of the last CCDN list as the player got it, bits a second; 0: not known.
  int heaviest = 0;

  /// [text] (a master playlist or a DASH manifest) without the video qualities above [cap].
  @visibleForTesting
  static ({String text, bool lightest}) capped(String text, int cap) {
    if (text.contains('#EXT-X-STREAM-INF')) {
      int rate(String l) => int.tryParse(RegExp(r'[:,]BANDWIDTH=(\d+)').firstMatch(l)?.group(1) ?? '') ?? 0;
      final lines = const LineSplitter().convert(text);
      final rates = [for (final l in lines) if (l.startsWith('#EXT-X-STREAM-INF')) rate(l)]..sort();
      final top = rates.lastWhere((r) => r <= cap, orElse: () => rates.first);
      final out = <String>[];
      var skip = false;
      for (final l in lines) {
        if (l.startsWith('#EXT-X-STREAM-INF')) skip = rate(l) > top;
        if (!skip) out.add(l);
        if (skip && l.isNotEmpty && !l.startsWith('#')) skip = false;
      }
      return (text: '${out.join('\n')}\n', lightest: top == rates.first);
    }
    var lightest = true;
    final done = text.replaceAllMapped(RegExp(r'<AdaptationSet\b[\s\S]*?</AdaptationSet>'), (set) {
      final all = RegExp(r'<Representation\b[^>]*?(?:/>|>[\s\S]*?</Representation>)').allMatches(set.group(0)!).map((m) => m.group(0)!).toList();
      int rate(String r) => int.tryParse(RegExp(r'\bbandwidth="(\d+)"').firstMatch(r)?.group(1) ?? '') ?? 0;
      final video = all.where((r) => RegExp(r'\bheight="').hasMatch(r.split('>').first)).toList();
      if (video.length < 2) return set.group(0)!;
      final rates = video.map(rate).toList()..sort();
      final top = rates.lastWhere((r) => r <= cap, orElse: () => rates.first);
      if (top != rates.first) lightest = false;
      var out = set.group(0)!;
      for (final r in video) {
        if (rate(r) > top) out = out.replaceFirst(r, '');
      }
      return out;
    });
    return (text: done, lightest: lightest);
  }

  String _cap(String text) {
    if (!(text.contains('#EXT-X-STREAM-INF') || text.contains('<Representation'))) return text;
    final c = cap;
    if (c != null) {
      final r = capped(text, c);
      lightest = r.lightest;
      text = r.text;
    }
    heaviest = RegExp(r'[:, ]BANDWIDTH="?(\d+)', caseSensitive: false).allMatches(text).fold(0, (a, m) => max(a, int.parse(m.group(1)!)));
    return text;
  }

  /// Bytes received from the sources since the start, to tell a slow line from a silent source.
  int received = 0;

  /// The same over IPv4 only, for KINOGO's (kinoton) servers: their IPv6 addresses often hang.
  final _v4 = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..autoUncompress = false
    ..connectionFactory = Dns.connectV4;

  /// The first requests after a start, logged with their timings; see [trace].
  int _traceLeft = 0;
  DateTime _traceFrom = DateTime(2000);

  /// Logs the next requests (what the player asks for to start, and how long each takes).
  void trace(String what) {
    _traceLeft = 30;
    _traceFrom = DateTime.now();
    Diag.log('proxy', 'trace', {'what': what});
  }

  /// When set, playlist (.m3u8) requests for gentle (ACDN) sources go through this callback
  /// instead of Dart's HttpClient.  Avoids 403 when the app's network path differs from the
  /// WKWebView's (e.g. a VPN that tunnels Dart traffic but not the browser engine).
  Future<String?> Function(String url)? acdnPlaylistFetch;

  /// Where the playlists of a key say to begin.

  /// Keys of [wrap]'s gentle sources.
  final _gentle = <String>{};

  /// Per host, the requests a gentle source may still make at once, and when that was counted.
  final _tokens = <String, double>{};
  final _filled = <String, DateTime>{};

  /// A gentle source's requests, whatever the player does: five at once, then one every 3 s (a
  /// piece of ACDN is 4 s of film, so playing never waits). The player itself read 23-28 pieces a
  /// minute when it jumped or ignored its limits, and ACDN refused the app for a while each time.
  Future<void> _pace(String host) async {
    while (true) {
      final now = DateTime.now();
      final last = _filled[host] ?? now;
      final t = min(5.0, (_tokens[host] ?? 5.0) + now.difference(last).inMilliseconds / 3000);
      _filled[host] = now;
      if (t >= 1) {
        _tokens[host] = t - 1;
        return;
      }
      _tokens[host] = t;
      await Future<void>.delayed(Duration(milliseconds: ((1 - t) * 3000).ceil()));
    }
  }

  /// Headers per source, by a short key in the address (an address may not carry them itself).
  final _headers = <String, Map<String, String>>{};

  /// When set, gentle (ACDN) requests are made by its own player in the hidden WebView: ACDN
  /// serves a program for some 20 s and then refuses it, a browser it serves.
  Future<({int status, String type, Uint8List bytes})?> Function(String url)? acdnFetch;

  /// Pieces asked of ACDN's player ahead of the player (see [_readAhead]), by link.
  final _viaAhead = <String, Future<({int status, String type, Uint8List bytes})?>>{};
  /// Pieces being fetched now: a second request for one (the hidden player that writes the film's
  /// sound for the film removal, beside the visible one) waits for it instead of fetching it again.
  /// On a phone through a VPN both fetched each 2.5 MB piece of ACDN at once and the hidden player
  /// wrote 1.2 s of sound in a minute (20.12): the film stayed in the microphone.
  final _fetching = <String, Future<({int status, String type, Uint8List bytes})?>>{};

  /// Through ACDN's player one piece takes about as long as it plays (the bytes cross the web
  /// view's bridge): the next [_viaAheadCount] pieces are asked for at once, so the player is
  /// never waiting for one.
  static const _viaAheadCount = 5;

  /// Whether the line has speed to spare (null: taken so). Without it only one piece is asked for
  /// ahead, and those of a place the player left are let go through [acdnDrop].
  bool Function()? acdnRoomy;
  void Function(String url)? acdnDrop;

  static int? _pieceNo(String url) => int.tryParse(RegExp(r'/seg-(\d+)-').firstMatch(url)?.group(1) ?? '');

  /// The player asks for [url]: on a slow line the pieces of elsewhere are let go.
  void _dropElsewhere(String url) {
    final n = _pieceNo(url);
    if (n == null || (acdnRoomy?.call() ?? true)) return;
    for (final u in _viaAhead.keys.toList()) {
      final k = _pieceNo(u);
      if (k != null && k >= n && k <= n + _viaAheadCount) continue;
      _viaAhead.remove(u);
      acdnDrop?.call(u);
    }
  }

  void _readAhead(String url, Future<({int status, String type, Uint8List bytes})?> Function(String) fetch) {
    final m = RegExp(r'/seg-(\d+)-([^/?]*)').firstMatch(url);
    if (m == null) return;
    final n = int.parse(m.group(1)!);
    if (_viaAhead.length > 12) _viaAhead.clear();
    final count = acdnRoomy?.call() ?? true ? _viaAheadCount : 1;
    for (var i = 1; i <= count; i++) {
      final next = url.replaceRange(m.start, m.end, '/seg-${n + i}-${m.group(2)}');
      if (_viaAhead.containsKey(next) || _kept.containsKey(next)) continue;
      _viaAhead[next] = fetch(next);
    }
  }

  /// Headers added to gentle (ACDN) requests as they are at the moment: its player's keys.
  Map<String, String> Function()? gentleExtra;

  Future<void> ensure() async {
    if (_reviving != null) await _reviving;
    _server ??= await _start();
  }

  Future<void>? _reviving;
  bool _watching = false;

  /// Back from the background on an iPhone: the server again when iOS took its socket (see
  /// [Loopback]), on the same port, so the player's open addresses work again.
  Future<void> _revive() => _reviving ??= () async {
        final s = _server;
        if (s == null) return;
        try {
          _server = await Loopback.revived(s, 'proxy', _start) ?? s;
        } catch (e) {
          // None now: the next [ensure] starts one.
          _server = null;
          Diag.log('proxy', 'server-failed', {'error': '$e'});
        }
      }()
          .whenComplete(() => _reviving = null);

  /// The address the player opens instead of [url], or [url] when the server isn't up.
  /// [gentle]: a source that punishes many requests at once (ACDN refuses the address and browser
  /// name for a while): requests spaced out, nothing fetched ahead.
  Future<String> wrap(String url, Map<String, String> headers, {bool gentle = false}) async {
    try {
      await ensure();
    } catch (e) {
      Diag.log('proxy', 'start-failed', {'error': '$e'});
      return url;
    }
    final key = _keyOf(headers);
    if (gentle) _gentle.add(key);
    // A DASH manifest by a path that keeps the source's own: its pieces' links are relative to it
    // or templates ("…/seg-$Number$.m4s") that only work as paths.
    if (Uri.tryParse(url)?.path.endsWith('.mpd') ?? false) return _pathAddress(key, url);
    return _address(key, url);
  }

  /// [url] by a path that keeps the source's path as it is: /b/key/origin/path?query.
  String _pathAddress(String key, String url) {
    final u = Uri.parse(url);
    final origin = base64Url.encode(utf8.encode('${u.scheme}://${u.authority}'));
    return 'http://127.0.0.1:${_server!.port}/b/$key/$origin${u.path}${u.hasQuery ? '?${u.query}' : ''}';
  }

  /// A DASH manifest with every full link in it made a path through here ([_pathAddress]).
  @visibleForTesting
  static String rewriteDash(String text, String Function(String) toPath) =>
      text.replaceAllMapped(RegExp(r'''https?://[^\s"'<>]+'''), (m) => toPath(m.group(0)!.replaceAll('&amp;', '&')).replaceAll('&', '&amp;'));

  String _keyOf(Map<String, String> headers) {
    final key = (jsonEncode(headers).hashCode & 0x7fffffff).toRadixString(36);
    _headers[key] = Map.of(headers);
    return key;
  }

  String _address(String key, String url) {
    final name = Uri.tryParse(url)?.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? 'media';
    return 'http://127.0.0.1:${_server!.port}/m/$key/${base64Url.encode(utf8.encode(url))}/${Uri.encodeComponent(name)}';
  }

  Future<HttpServer> _start([int port = 0]) async {
    final s = await Loopback.bind(port);
    s.listen(_handle, onError: (Object e) => Diag.log('proxy', 'server-error', {'error': '$e'}));
    Diag.log('proxy', 'server', {'port': s.port});
    if (!_watching) {
      _watching = true;
      Loopback.onResume(_revive);
    }
    return s;
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    // A short name (see [_shorten]) for one of this server's addresses.
    final alias = req.uri.pathSegments.length >= 2 && req.uri.pathSegments[0] == 's' ? _aliases[req.uri.pathSegments[1]] : null;
    final seg = alias != null ? Uri.parse(alias).pathSegments : req.uri.pathSegments;
    String? url;
    Map<String, String>? headers;
    if (seg.length >= 3 && seg[0] == 'm') {
      headers = _headers[seg[1]];
      try {
        url = utf8.decode(base64Url.decode(seg[2]));
      } catch (_) {}
    } else if (seg.length >= 3 && seg[0] == 'b') {
      // /b/key/origin/path?query: the path as the source has it (see [_pathAddress]).
      headers = _headers[seg[1]];
      try {
        final origin = utf8.decode(base64Url.decode(seg[2]));
        final raw = req.uri.path;
        final prefix = '/b/${seg[1]}/${seg[2]}';
        url = '$origin${raw.substring(prefix.length)}${req.uri.hasQuery ? '?${req.uri.query}' : ''}';
      } catch (_) {}
    }
    if (url == null || headers == null) {
      res.statusCode = HttpStatus.notFound;
      return res.close();
    }
    HttpClientResponse? up;
    var early = false;
    final gentle = _gentle.contains(seg[1]);
    final extra = gentle ? gentleExtra?.call() : null;
    if (extra != null && extra.isNotEmpty) headers = {...headers, ...extra};
    final whole = req.method == 'GET' && (req.headers.value(HttpHeaders.rangeHeader) ?? 'bytes=0-') == 'bytes=0-';
    // Already read for the visible player: the hidden one that measures the sound reads it from
    // here, so lining up a room costs ACDN no requests.
    // A new list (the stream opened again elsewhere): pieces fetched ahead for the old place
    // would only hold the bridge up.
    if (gentle && url.contains('.m3u8')) _viaAhead.clear();
    final kept = gentle && whole ? _kept[url] : null;
    if (kept != null) {
      try {
        final isList = kept.type.contains('mpegurl');
        final body = isList ? _playlist(_text(kept.bytes), kept.url, seg[1], headers, gentle: true) : kept.bytes;
        res.statusCode = 200;
        res.headers.set(HttpHeaders.contentTypeHeader, isList ? 'application/vnd.apple.mpegurl' : kept.type);
        res.headers.contentLength = body.length;
        res.add(body);
        await res.close();
      } catch (_) {}
      return;
    }
    // Through ACDN's own player there is no pacing: it is the browser's session, the site's player
    // itself reads several pieces at once.
    if (gentle && acdnFetch == null) await _pace(Uri.tryParse(url)?.host ?? '');
    var traced = _traceLeft > 0;
    if (traced) _traceLeft--;
    final began = DateTime.now();
    var headMs = -1, bytes = 0;
    int? viaPlayer;
    void note([Object? error]) {
      if (!traced) return;
      final u = Uri.tryParse(url!);
      final name = u?.pathSegments.where((s) => s.isNotEmpty).lastOrNull ?? '';
      Diag.log('proxy', 'req', {
        'at': began.difference(_traceFrom).inMilliseconds,
        'host': u?.host,
        'file': name.length > 40 ? '…${name.substring(name.length - 40)}' : name,
        'range': req.headers.value(HttpHeaders.rangeHeader),
        'status': up?.statusCode ?? viaPlayer,
        if (viaPlayer != null) 'via': 'player',
        'head': headMs,
        'ms': Diag.ms(began),
        'bytes': bytes,
        if (early) 'early': true,
        'error': ?error?.toString(),
      });
    }
    try {
      // Fetched ahead (see [_fetchAhead]): answered from memory.
      final range = req.headers.value(HttpHeaders.rangeHeader);
      final ahead = req.method == 'GET' && (range == null || range == 'bytes=0-') ? _ahead[url] : null;
      final got = (!gentle && whole ? _listOf(url) : null) ?? (ahead == null ? null : await ahead.body);
      if (got != null) {
        early = true;
        headMs = Diag.ms(began);
        final isList = got.type.contains('mpegurl') || got.url.path.endsWith('.m3u8');
        final body = isList ? _playlist(_text(got.bytes), got.url, seg[1], headers, gentle: gentle) : got.bytes;
        res.statusCode = 200;
        res.headers.set(HttpHeaders.contentTypeHeader, isList ? 'application/vnd.apple.mpegurl' : got.type);
        res.headers.contentLength = body.length;
        res.add(body);
        bytes = body.length;
        await res.close();
        note();
        return;
      }
      final viaFetch = acdnFetch;
      if (gentle && whole && viaFetch != null) {
        var pending = _fetching[url];
        if (pending == null) {
          _dropElsewhere(url);
          final f = pending = _viaAhead.remove(url) ?? viaFetch(url);
          _fetching[url] = f;
          f.whenComplete(() {
            if (identical(_fetching[url], f)) _fetching.remove(url);
          }).ignore();
        }
        final r = await pending;
        _readAhead(url, viaFetch);
        if (r != null) {
          headMs = Diag.ms(began);
          viaPlayer = r.status;
          // ACDN's requests all go to the log (where a stop or a jump goes wrong).
          traced = true;
          if (r.status == 200 || r.status == 206) {
            final isList = r.type.contains('mpegurl') || Uri.parse(url).path.endsWith('.m3u8');
            _keep(url, _Whole(Uri.parse(url), isList ? 'application/vnd.apple.mpegurl' : r.type, r.bytes));
            final body = isList ? _playlist(_text(r.bytes), Uri.parse(url), seg[1], headers, gentle: true) : r.bytes;
            res.statusCode = 200;
            res.headers.set(HttpHeaders.contentTypeHeader, isList ? 'application/vnd.apple.mpegurl' : (r.type.isEmpty ? 'application/octet-stream' : r.type));
            res.headers.contentLength = body.length;
            res.add(body);
            bytes = body.length;
          } else {
            res.statusCode = r.status;
          }
          await res.close();
          note();
          return;
        }
      }
      // For gentle (ACDN) playlist requests, try the WebView path first: it uses the same
      // network route and credentials as the ACDN iframe, where Dart's HttpClient may get 403.
      if (gentle && req.method != 'HEAD' && url.contains('.m3u8') && acdnPlaylistFetch != null) {
        final wvText = await acdnPlaylistFetch!(url).catchError((_) => null as String?);
        if (wvText != null) {
          _keep(url, _Whole(Uri.parse(url), 'application/vnd.apple.mpegurl', utf8.encode(wvText)));
          final body = _playlist(wvText, Uri.parse(url), seg[1], headers, gentle: true);
          res.statusCode = 200;
          res.headers.contentType = ContentType('application', 'vnd.apple.mpegurl');
          res.headers.contentLength = body.length;
          res.add(body);
          bytes = body.length;
          await res.close();
          note();
          return;
        }
      }
      up = await _fetch(url, headers, range, head: req.method == 'HEAD');
      headMs = Diag.ms(began);
      final finalUrl = up.redirects.isEmpty ? Uri.parse(url) : up.redirects.last.location.isAbsolute
          ? up.redirects.last.location
          : Uri.parse(url).resolveUri(up.redirects.last.location);
      final type = up.headers.contentType?.mimeType ?? '';
      final isPlaylist = type.contains('mpegurl') || finalUrl.path.endsWith('.m3u8');
      // CCDN's 1080p is DASH: its manifest names the pieces by full links, which the player
      // would open by itself without the source's headers (410 Gone). Through here instead.
      final isDash = type.contains('dash+xml') || finalUrl.path.endsWith('.mpd');
      if (isDash && (up.statusCode == 200 || up.statusCode == 206)) {
        final text = _text(await _bytes(up));
        if (traced) Diag.log('proxy', 'mpd', {'tracks': [for (final m in RegExp(r'<Representation [^>]*>').allMatches(text)) m.group(0)!].take(12).toList()});
        _learnMirrors(text);
        final body = utf8.encode(rewriteDash(_cap(text), (u) => _pathAddress(seg[1], u)));
        res.statusCode = 200;
        res.headers.contentType = ContentType('application', 'dash+xml');
        res.headers.contentLength = body.length;
        res.add(body);
        bytes = body.length;
        await res.close();
        note();
        return;
      }
      // ACDN answers a playlist asked "from byte 0" with 206: the whole of it all the same.
      if (isPlaylist && (up.statusCode == 200 || up.statusCode == 206)) {
        final raw = Uint8List.fromList(await _bytes(up));
        received += raw.length;
        final text = _text(raw);
        if (!gentle && whole) _keepList(url, _Whole(finalUrl, 'application/vnd.apple.mpegurl', raw));
        if (gentle && whole) _keep(url, _Whole(finalUrl, 'application/vnd.apple.mpegurl', utf8.encode(text)));
        final body = _playlist(text, finalUrl, seg[1], headers, gentle: gentle);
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
        await res.close();
        note();
        return;
      }
      final file = finalUrl.pathSegments.lastOrNull ?? '';
      final peek = _inspected < 4 && (file.endsWith('.m4s') || file.endsWith('.mp4')) ? (List<int> head) {
        _inspected++;
        Diag.log('proxy', 'boxes', {'file': file, 'boxes': describeBoxes(head)});
      } : null;
      final keep = gentle && whole && _complete(up) ? BytesBuilder(copy: false) : null;
      bytes = await _pipe(up, res, url, headers, req.headers.value(HttpHeaders.rangeHeader), peek: peek, keep: keep);
      if (keep != null && keep.length == bytes) {
        _keep(url, _Whole(finalUrl, up.headers.contentType?.toString() ?? 'application/octet-stream', keep.takeBytes()));
      }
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
    } finally {
      _turn.live.remove(up);
    }
  }

  /// A playlist for the player, its links through here, and what the player will ask for next
  /// fetched ahead.
  Uint8List _playlist(String text, Uri base, String key, Map<String, String> headers, {bool gentle = false}) {
    if (!gentle) _learnMirrors(text);
    if (text.contains('#EXT-X-STREAM-INF')) {
      Diag.log('proxy', 'variants', {'host': base.host, 'of': [for (final m in RegExp(r'#EXT-X-STREAM-INF:([^\n]*)').allMatches(text)) m.group(1)!].take(8).toList()});
    }
    if (!gentle) text = _cap(text);
    if (!gentle) _fetchAhead(ahead(text, base, _first), headers);
    // How a list of pieces is made (several header pieces, breaks): starting mid-episode depends on it.
    if (text.contains('#EXTINF') && _described.add(base.path)) {
      final maps = RegExp(r'#EXT-X-MAP:[^\n]*').allMatches(text).map((m) => m.group(0)!).toList();
      final lines = const LineSplitter().convert(text);
      Diag.log('proxy', 'list', {
        'host': base.host,
        'pieces': '#EXTINF'.allMatches(text).length,
        'maps': maps.length,
        'mapNames': {for (final m in maps) RegExp(r'URI="([^"?]*)').firstMatch(m)?.group(1)?.split('/').last}.take(6).toList(),
        'breaks': '#EXT-X-DISCONTINUITY'.allMatches(text).length,
        'head': lines.take(8).map((l) => l.length > 120 ? '${l.substring(0, 120)}…' : l).toList(),
        'tags': {for (final l in lines) if (l.startsWith('#')) l.split(':').first}.toList(),
      });
    }
    // A list of pieces without its end mark counts as a live stream, where the player can't jump.
    // All sources here are whole films and episodes.
    if (text.contains('#EXTINF') && !text.contains('#EXT-X-ENDLIST')) {
      text = '${text.trimRight()}\n#EXT-X-ENDLIST\n';
      Diag.log('proxy', 'endlist-added', {'host': base.host, 'file': base.pathSegments.lastOrNull});
    }
    return utf8.encode(rewrite(text, base, (u) => _address(key, u)));
  }

  /// ACDN for mpv as an EDL list of its pieces ("!mp4_dash"), written to a file; null when the
  /// lists can't be read (the player then opens [address], the HLS list, as before).
  ///
  /// mpv opens each piece by itself with the init piece in front, as it does for YouTube's DASH.
  /// Through ffmpeg's HLS a jump inside ACDN's pieces read them with the earlier pieces' layout
  /// ("Invalid NAL unit size") and found no picture; from a list each jump just opens that piece,
  /// in the same file: no restart, the bar and the picture stay.
  Future<String?> edl(String address, String dir) async {
    try {
      var list = await _get(address);
      final variant = RegExp(r'#EXT-X-STREAM-INF[^\n]*\n\s*(\S+)').firstMatch(list)?.group(1);
      if (variant != null) list = await _get(variant);
      final text = edlOf(list, _shorten);
      if (text == null) return null;
      _acdnPieces = _piecesOf(list);
      final f = File('$dir/acdn-${address.hashCode & 0x7fffffff}.edl');
      await f.writeAsString(text);
      return f.path;
    } catch (e) {
      Diag.log('proxy', 'edl-failed', {'error': '$e'});
      return null;
    }
  }

  /// The pieces of the ACDN stream playing: where each begins and ends, and its source link (the
  /// key of [_kept]).
  List<(double, double, String)> _acdnPieces = const [];

  List<(double, double, String)> _piecesOf(String list) {
    final out = <(double, double, String)>[];
    var t = 0.0;
    double? len;
    for (final l in const LineSplitter().convert(list)) {
      final x = l.trim();
      if (x.startsWith('#EXTINF:')) {
        len = double.tryParse(x.substring(8).split(',').first.trim());
      } else if (x.isNotEmpty && !x.startsWith('#') && len != null) {
        final seg = Uri.tryParse(x)?.pathSegments ?? const [];
        String? up;
        if (seg.length >= 3 && seg[0] == 'm') {
          try {
            up = utf8.decode(base64Url.decode(seg[2]));
          } catch (_) {}
        }
        out.add((t, t + len, up ?? x));
        t += len;
        len = null;
      }
    }
    return out;
  }

  /// A moment of the playing ACDN stream whose [half] seconds on both sides are all held here
  /// already, so the hidden measuring player reads them without asking ACDN for anything (it
  /// gives the app only pieces near where its player is). The latest one, pieces its player took
  /// ahead counted (up to a minute past [pos]), not earlier than [notBefore]; null when none.
  double? keptMoment(double pos, double half, double notBefore) {
    bool held(double from, double to) {
      var any = false;
      for (final p in _acdnPieces) {
        if (p.$2 <= from || p.$1 >= to) continue;
        if (!_kept.containsKey(p.$3)) return false;
        any = true;
      }
      return any;
    }

    for (var c = pos + half; c >= notBefore && c > pos - 600; c -= 2) {
      if (held(c - half, c + half)) return c;
    }
    return null;
  }

  /// Short names for this server's addresses: ACDN's links are about 2.7 KB each, and an EDL of
  /// a thousand of them is past the 1 MB mpv reads of one ("Failed to recognize file format").
  final _aliases = <String, String>{};
  int _aliasNext = 0;

  String _shorten(String address) {
    if (!address.startsWith('http://127.0.0.1:')) return address;
    if (_aliases.length > 20000) _aliases.clear();
    final id = (_aliasNext++).toRadixString(36);
    _aliases[id] = address;
    final name = Uri.tryParse(address)?.pathSegments.lastOrNull ?? 'p';
    return 'http://127.0.0.1:${_server!.port}/s/$id/$name';
  }

  Future<String> _get(String url) async {
    final c = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final r = await (await c.getUrl(Uri.parse(url))).close().timeout(const Duration(seconds: 40));
      if (r.statusCode != 200) throw HttpException('${r.statusCode}', uri: Uri.parse(url));
      return await r.transform(utf8.decoder).join();
    } finally {
      c.close();
    }
  }

  /// An HLS list of fMP4 pieces (its links already this server's) as an mpv EDL; null when it
  /// isn't one (no init piece, a piece without its length).
  @visibleForTesting
  static String? edlOf(String list, [String Function(String)? shorten]) {
    String esc(String u) {
      final s = shorten == null ? u : shorten(u);
      return '%${utf8.encode(s).length}%$s';
    }

    final init = RegExp(r'#EXT-X-MAP:[^\n]*URI="([^"]+)"').firstMatch(list)?.group(1);
    if (init == null) return null;
    final out = ['# mpv EDL v0', '!mp4_dash,init=${esc(init)}'];
    String? len;
    for (final l in const LineSplitter().convert(list)) {
      final t = l.trim();
      if (t.startsWith('#EXTINF:')) {
        len = t.substring(8).split(',').first.trim();
      } else if (t.isNotEmpty && !t.startsWith('#')) {
        if (len == null || double.tryParse(len) == null) return null;
        out.add('${esc(t)},length=$len');
        len = null;
      }
    }
    return out.length > 2 ? '${out.join('\n')}\n' : null;
  }

  int _inspected = 0;

  /// The boxes at the start of an MP4 piece, with the fields that place its samples (for the log).
  @visibleForTesting
  static List<String> describeBoxes(List<int> b, [int from = 0, int to = -1, int depth = 0]) {
    final out = <String>[];
    final end = to < 0 ? b.length : to;
    int u32(int i) => i + 4 <= b.length ? (b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3] : -1;
    int u64(int i) => i + 8 <= b.length ? (u32(i) << 32) | u32(i + 4) : -1;
    var i = from;
    while (i + 8 <= end && out.length < 30) {
      final size = u32(i);
      final type = String.fromCharCodes(b.sublist(i + 4, i + 8));
      if (size < 8) break;
      var info = '${'  ' * depth}$type $size @$i';
      if (type == 'tfhd') {
        final flags = u32(i + 8) & 0xffffff;
        info += ' flags=0x${flags.toRadixString(16)}';
        if (flags & 1 != 0) info += ' base=${u64(i + 16)}';
      } else if (type == 'trun') {
        final flags = u32(i + 8) & 0xffffff;
        info += ' flags=0x${flags.toRadixString(16)} n=${u32(i + 12)}';
        if (flags & 1 != 0) info += ' off=${u32(i + 16).toSigned(32)}';
      } else if (type == 'tfdt') {
        info += ' t=${b[i + 8] == 1 ? u64(i + 12) : u32(i + 12)}';
      } else if (type == 'mfhd') {
        info += ' seq=${u32(i + 12)}';
      } else if (type == 'sidx') {
        info += ' v=${b[i + 8]}';
      }
      out.add(info);
      if (const {'moof', 'traf', 'moov', 'mvex', 'trak', 'mdia'}.contains(type)) {
        out.addAll(describeBoxes(b, i + 8, min(i + size, b.length), depth + 1));
      }
      i += size;
    }
    return out;
  }

  /// Lists already described in the log.
  final _described = <String>{};

  /// Gentle sources' answers as the visible player got them, newest last: about two minutes of
  /// ACDN around where it plays (see the use in [_handle]).
  final _kept = <String, _Whole>{};
  int _keptBytes = 0;
  static const _keptMax = 64 << 20;

  void _keep(String url, _Whole w) {
    if (w.bytes.length > 12 << 20) return;
    final old = _kept.remove(url);
    if (old != null) _keptBytes -= old.bytes.length;
    _kept[url] = w;
    _keptBytes += w.bytes.length;
    while (_keptBytes > _keptMax && _kept.isNotEmpty) {
      final first = _kept.keys.first;
      _keptBytes -= _kept.remove(first)!.bytes.length;
    }
  }

  /// A whole file in the answer: 200, or 206 from its first byte to its last.
  static bool _complete(HttpClientResponse r) {
    if (r.statusCode == 200) return r.contentLength > 0;
    if (r.statusCode != 206) return false;
    final m = RegExp(r'bytes 0-(\d+)/(\d+)').firstMatch(r.headers.value(HttpHeaders.contentRangeHeader) ?? '');
    return m != null && int.parse(m.group(1)!) + 1 == int.parse(m.group(2)!);
  }

  /// Answers fetched ahead, by link, kept a minute.
  final _ahead = <String, ({DateTime at, Future<_Whole?> body})>{};

  /// To start, the player reads every list a playlist names (each dub of CCDN is a list of its
  /// own, seven in a series) and then the first two pieces of each, one request after another:
  /// over 200 ms per request through a VPN, eight seconds before the picture. Asked for here all
  /// at once, they are in memory when the player gets to them.
  void _fetchAhead(List<String> urls, Map<String, String> headers) {
    final now = DateTime.now();
    _ahead.removeWhere((_, v) => now.difference(v.at) > const Duration(minutes: 1));
    final todo = [for (final u in urls) if (!_ahead.containsKey(u)) u];
    if (todo.isEmpty) return;
    // Not all at once: a few connections, as a browser opens.
    final queue = List.of(todo);
    final slots = <Completer<void>>[];
    Future<_Whole?> next(String u) async {
      while (slots.length >= 3) {
        await slots.first.future;
      }
      final slot = Completer<void>();
      slots.add(slot);
      try {
        return await _whole(u, headers);
      } finally {
        slots.remove(slot);
        slot.complete();
      }
    }
    for (final u in queue) {
      _ahead[u] = (at: now, body: next(u));
    }
  }

  /// One whole answer in memory; null when it fails (the player then asks the source itself).
  Future<_Whole?> _whole(String url, Map<String, String> headers) async {
    try {
      final r = await _fetch(url, headers, null);
      if (r.statusCode != 200) {
        await r.drain<void>();
        return null;
      }
      final finalUrl = r.redirects.isEmpty
          ? Uri.parse(url)
          : r.redirects.last.location.isAbsolute
              ? r.redirects.last.location
              : Uri.parse(url).resolveUri(r.redirects.last.location);
      final b = BytesBuilder(copy: false);
      await for (final c in r.timeout(_stall)) {
        received += c.length;
        b.add(c);
      }
      _turn.live.remove(r);
      if (r.contentLength >= 0 && b.length < r.contentLength) return null;
      // A list: its own pieces next, without waiting for the player to ask for the list.
      final type = r.headers.contentType?.mimeType ?? '';
      if (type.contains('mpegurl') || finalUrl.path.endsWith('.m3u8')) {
        _fetchAhead(ahead(_cap(_text(b.toBytes())), finalUrl, _first), headers);
        final list = _Whole(finalUrl, 'application/vnd.apple.mpegurl', b.takeBytes());
        _keepList(url, list);
        return list;
      }
      return _Whole(finalUrl, r.headers.contentType?.toString() ?? 'application/octet-stream', b.takeBytes());
    } catch (_) {
      return null;
    }
  }

  /// What the player reads next after [text]: from a master list every list it names; from a
  /// media list its header piece and first two pieces.
  @visibleForTesting
  static List<String> ahead(String text, Uri base, [int first = 2]) {
    final lines = const LineSplitter().convert(text).map((l) => l.trim()).where((l) => l.isNotEmpty).toList();
    final master = lines.any((l) => l.startsWith('#EXT-X-STREAM-INF'));
    final out = <String>[];
    var pieces = 0;
    var skipNext = false;
    for (final l in lines) {
      // CCDN's failover copies: the player doesn't read them (see [rewrite]).
      if (l.startsWith('#EXT-X-STREAM-INF') && (l.contains('GROUP-ID="failover') || l.contains('AUDIO="failover'))) {
        skipNext = true;
        continue;
      }
      if (skipNext && !l.startsWith('#')) {
        skipNext = false;
        continue;
      }
      if (l.startsWith('#')) {
        final uri = RegExp(r'URI="([^"]+)"').firstMatch(l)?.group(1);
        final wanted = master ? l.startsWith('#EXT-X-MEDIA') : l.startsWith('#EXT-X-MAP');
        if (uri != null && wanted && !l.contains('failover')) out.add(base.resolve(uri).toString());
      } else if (master || pieces < first) {
        out.add(base.resolve(l).toString());
        if (!master) pieces++;
      }
    }
    return out;
  }

  /// How long the source may send nothing in the middle of a file before the connection counts as
  /// stuck (the player itself would wait minutes).
  static const _stall = Duration(seconds: 12);

  /// The source's body to the player. When the source's connection breaks or gets stuck mid-file, the
  /// rest is asked for from the same byte on and goes on in the same answer: the player sees no break
  /// (its own reconnect lands at the wrong place and gives broken pictures).
  Future<int> _pipe(HttpClientResponse up, HttpResponse res, String url, Map<String, String> headers, String? range,
      {void Function(List<int> head)? peek, BytesBuilder? keep}) async {
    final head = <int>[];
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
          received += chunk.length;
          unflushed += chunk.length;
          keep?.add(chunk);
          if (peek != null && head.length < 4096) {
            head.addAll(chunk.take(4096 - head.length));
            if (head.length >= 4096) {
              peek(head);
              peek = null;
            }
          }
          // Not faster than the player takes it.
          if (unflushed > 512 * 1024) {
            unflushed = 0;
            await res.flush().catchError((Object e) => throw _PlayerGone(e));
          }
        }
        if (peek != null && head.isNotEmpty) peek(head);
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

  /// Servers that hold the same files, by origin ("https://host"): CCDN's manifest names two
  /// (two BaseURLs) and its playlists a failover copy. The player reads only the first, and when
  /// that one sent nothing the film waited 20 s and moved to another player.
  final _mirrors = <String, Set<String>>{};

  /// Per group of mirrors, its servers fastest first (see [_race]); the first is asked first.
  final _rank = <String, List<String>>{};

  /// Groups being raced now: other requests wait for the winner instead of guessing.
  final _ranking = <String, Future<void>>{};

  /// Origins in [text] that serve the same path: every full link's path (without its query)
  /// that appears under more than one origin makes those origins mirrors of each other.
  @visibleForTesting
  static Map<String, Set<String>> mirrorsIn(String text) {
    final byPath = <String, Set<String>>{};
    for (final m in RegExp(r'''https?://[^\s"'<>]+''').allMatches(text)) {
      final u = Uri.tryParse(m.group(0)!.replaceAll('&amp;', '&'));
      if (u == null || u.host.isEmpty || u.path.length < 2) continue;
      byPath.putIfAbsent(u.path, () => {}).add('${u.scheme}://${u.authority}');
    }
    final out = <String, Set<String>>{};
    for (final origins in byPath.values) {
      if (origins.length < 2) continue;
      for (final o in origins) {
        out.putIfAbsent(o, () => {}).addAll(origins.where((x) => x != o));
      }
    }
    return out;
  }

  void _learnMirrors(String text) {
    final found = mirrorsIn(text);
    found.forEach((o, others) {
      final had = _mirrors[o]?.length ?? 0;
      (_mirrors[o] ??= {}).addAll(others);
      if (_mirrors[o]!.length > had) Diag.log('proxy', 'mirrors', {'host': Uri.parse(o).host, 'also': [for (final x in others) Uri.parse(x).host]});
    });
  }

  static Future<List<int>> _bytes(Stream<List<int>> s) async {
    final b = BytesBuilder(copy: false);
    await for (final c in s) {
      b.add(c);
    }
    return b.takeBytes();
  }

  /// A playlist's text. CCDN's new servers (HDVB, sevstar…) send it gzipped though asked for it
  /// plain: read as UTF-8 it failed at byte 1 (gzip's 1f 8b) and CCDN didn't play (20.12).
  @visibleForTesting
  static String text(List<int> b) {
    if (b.length > 2 && b[0] == 0x1f && b[1] == 0x8b) {
      try {
        b = gzip.decode(b);
      } catch (_) {}
    }
    return utf8.decode(b, allowMalformed: true);
  }

  static String _text(List<int> b) {
    final t = text(b);
    // Neither gzip nor a playlist: what it starts with, to see what the server sends.
    if (b.isNotEmpty && !t.trimLeft().startsWith('#') && !t.trimLeft().startsWith('<')) {
      Diag.log('proxy', 'odd-list', {'head': [for (final x in b.take(8)) x.toRadixString(16).padLeft(2, '0')].join(' ')});
    }
    return t;
  }

  /// One request to [u]: the connection and then the answer's head each within [wait].
  Future<HttpClientResponse> _ask(Uri u, Map<String, String> headers, String? range, bool head, Duration wait) async {
    var stage = 'connect';
    final turn = _turn, wave = turn.wave;
    // Lists come packed (see [text]): CCDN's are 250 KB each and a film has a dozen of them.
    final list = _isList('$u');
    bool left() => turn != _turn || !list && wave != turn.wave;
    while (turn.asking >= _atOnce) {
      final w = Completer<void>();
      turn.queue.add(w);
      await w.future;
      if (left()) throw const _Left();
    }
    turn.asking++;
    try {
      final c = u.host.endsWith('kinoton.cc') ? _v4 : _client;
      final opening = head ? c.headUrl(u) : c.getUrl(u);
      final req = await opening.timeout(wait, onTimeout: () {
        // Opened after all, it is let go: nobody waits for it any more.
        opening.then((r) => r.abort(), onError: (Object _) {}).ignore();
        throw TimeoutException('connect', wait);
      });
      if (left()) {
        req.abort();
        throw const _Left();
      }
      headers.forEach(req.headers.set);
      req.headers.set(HttpHeaders.acceptEncodingHeader, list ? 'gzip' : 'identity');
      if (range != null && !(list && range == 'bytes=0-')) req.headers.set(HttpHeaders.rangeHeader, range);
      stage = 'answer';
      final r = await req.close().timeout(wait, onTimeout: () {
        req.abort();
        throw TimeoutException('answer', wait);
      });
      if (left()) {
        req.abort();
        throw const _Left();
      }
      turn.live[r] = req;
      return r;
    } on TimeoutException {
      Diag.log('proxy', 'slow', {'host': u.host, 'stage': stage, 'after': wait.inSeconds});
      rethrow;
    } finally {
      turn.asking--;
      if (turn.queue.isNotEmpty) turn.queue.removeAt(0).complete();
    }
  }

  static void _discard(HttpClientResponse r) {
    r.listen((_) {}, onError: (Object _) {}).cancel().catchError((Object _) {});
  }

  /// The first request of a group of mirrors goes to all of them at once: the one whose film
  /// comes first is used, the others are dropped, and the group is ranked by how fast each
  /// answered (one that failed or kept quiet last). A ping says little here: the server that
  /// held the film up answered the manifest at once and sent no piece.
  Future<HttpClientResponse?> _race(String group, List<String> origins, String url, String origin,
      Map<String, String> headers, String? range, bool head, Completer<void> first) {
    final win = Completer<HttpClientResponse?>();
    final took = <String, int>{};
    final began = DateTime.now();
    var left = origins.length;
    void finish() {
      if (--left > 0) return;
      final ranked = List.of(origins)..sort((a, b) => (took[a] ?? 1 << 30).compareTo(took[b] ?? 1 << 30));
      _rank[group] = ranked;
      _ranking.remove(group);
      Diag.log('proxy', 'mirrors-ranked', {
        'order': [for (final o in ranked) '${Uri.parse(o).host} ${took[o] == null ? 'no' : '${took[o]} ms'}'],
      });
      if (!first.isCompleted) first.complete();
      if (!win.isCompleted) win.complete(null);
    }
    for (final o in origins) {
      final u = Uri.parse(o == origin ? url : '$o${url.substring(origin.length)}');
      _ask(u, headers, range, head, const Duration(seconds: 12)).then((r) {
        final ok = r.statusCode < 400;
        if (ok) took[o] = Diag.ms(began);
        if (ok && !win.isCompleted) {
          // Ranked for now by who came first; the rest when they have all answered.
          _rank[group] = [o, for (final x in origins) if (x != o) x];
          if (!first.isCompleted) first.complete();
          win.complete(r);
        } else {
          _discard(r);
        }
      }, onError: (Object _) {}).whenComplete(finish);
    }
    return win.future;
  }

  /// The source's answer, a few times over when its server says 500-503 or the connection drops.
  /// With mirrors ([_mirrors]) the fastest is asked first ([_race]); one that keeps quiet 6 s
  /// gives way to the next.
  Future<HttpClientResponse> _fetch(String url, Map<String, String> headers, String? range, {bool head = false}) async {
    Object? last;
    final turn = _turn, wave = turn.wave;
    final u0 = Uri.parse(url);
    final origin = '${u0.scheme}://${u0.authority}';
    final mirrors = _mirrors[origin] ?? const <String>{};
    var order = [origin];
    String? group;
    if (mirrors.isNotEmpty) {
      final g = group = ([origin, ...mirrors]..sort()).join(' ');
      if (!_rank.containsKey(g) && !_ranking.containsKey(g)) {
        final first = Completer<void>();
        _ranking[g] = first.future;
        final r = await _race(g, [origin, ...mirrors], url, origin, headers, range, head, first);
        if (r != null) return r;
      } else if (!_rank.containsKey(g)) {
        await _ranking[g]!.timeout(const Duration(seconds: 13), onTimeout: () {});
      }
      order = List.of(_rank[g] ?? [origin, ...mirrors]);
    }
    for (var attempt = 0; attempt < 4; attempt++) {
      if (attempt > 0) await Future.delayed(Duration(milliseconds: (order.length > 1 ? 150 : 500) * attempt));
      if (turn != _turn || wave != turn.wave && !_isList(url)) throw const _Left();
      final at = order[attempt % order.length];
      final u = at == origin ? u0 : Uri.parse('$at${url.substring(origin.length)}');
      // Waiting long only when there is nowhere else to ask, or on the second round.
      final wait = Duration(seconds: order.length > 1 && attempt < order.length ? 10 : 20);
      try {
        final r = await _ask(u, headers, range, head, wait);
        // A mirror that refuses (its own token, say): the next one, or the source itself again.
        final refused = at != origin && r.statusCode >= 400;
        if ((r.statusCode >= 500 && r.statusCode <= 503 || refused) && attempt < 3) {
          await r.drain<void>();
          last = 'status ${r.statusCode}';
          continue;
        }
        if (attempt > 0) Diag.log('proxy', 'retried', {'host': u.host, 'attempts': attempt + 1, 'status': r.statusCode});
        // Another server answered where the first kept quiet: it goes first from now on.
        final ranked = group == null ? null : _rank[group];
        if (ranked != null && ranked.first != at && r.statusCode < 400) {
          _rank[group!] = [at, for (final x in ranked) if (x != at) x];
          Diag.log('proxy', 'mirror-used', {'host': Uri.parse(ranked.first).host, 'now': u.host});
        }
        return r;
      } on _Left {
        rethrow;
      } on TimeoutException catch (e) {
        last = e;
      } on SocketException catch (e) {
        last = e;
      } on HttpException catch (e) {
        last = e;
      }
    }
    Diag.log('proxy', 'gave-up', {'host': u0.host, 'error': '$last'});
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

/// What is being fetched for one player.
class _Turn {
  /// Requests waiting for their answer to begin, and those waiting for their turn.
  int asking = 0;

  /// Goes up when the same stream is opened again: pieces asked for before that are let go.
  int wave = 0;
  final queue = <Completer<void>>[];

  /// Answers still coming.
  final live = <HttpClientResponse, HttpClientRequest>{};
}

/// Asked for a player that is no longer open (see [MediaProxy.newTurn]).
class _Left implements HttpException {
  const _Left();
  @override
  String get message => 'left';
  @override
  Uri? get uri => null;
  @override
  String toString() => 'left';
}

/// The player closed its connection: nothing to resume.
class _PlayerGone implements Exception {
  _PlayerGone(this.cause);
  final Object cause;
  @override
  String toString() => 'player gone: $cause';
}

class _Whole {
  _Whole(this.url, this.type, this.bytes);
  final Uri url;
  final String type;
  final Uint8List bytes;
}
