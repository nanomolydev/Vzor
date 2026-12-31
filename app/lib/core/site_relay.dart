import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'account.dart' show Supabase;
import 'diag.dart';
import 'library.dart' show DiskStore;
import 'loopback.dart';

/// The film site through a server of ours outside Russia, when the site can't be reached straight.
///
/// In Russia the site's name is cut off on the way: a TLS handshake naming it ends in a forged
/// "protocol version" alert, in Chrome too (Emil's mobile internet, 19.12). The video players are
/// not cut, and turn foreign addresses away besides. So only the site's own connections go through
/// the relay, over TLS to it (a plain CONNECT naming the site is cut off as well), and everything
/// else stays straight. The relay (tools/site-relay) passes only the site and Cloudflare's check.
///
/// A small proxy on 127.0.0.1 does the tunnelling: the web views and HttpClients send their CONNECT
/// to it, and it tunnels the site's hosts and connects the rest itself.
class SiteRelay {
  SiteRelay._();
  static final shared = SiteRelay._();

  static const _relayHost = '82.40.58.150';
  static const _relayPort = 8120;

  /// The relay's own certificate (made for it, ten years): checked byte for byte instead of a CA.
  static const _cert = '''-----BEGIN CERTIFICATE-----
MIIBfzCCASWgAwIBAgIUFoZdgJN1CrvxwpZdL8zfWqsZHi4wCgYIKoZIzj0EAwIw
FTETMBEGA1UEAwwKdnpvci1yZWxheTAeFw0yNjEyMTkxMTI0NTNaFw0zNjEyMTYx
MTI0NTNaMBUxEzARBgNVBAMMCnZ6b3ItcmVsYXkwWTATBgcqhkjOPQIBBggqhkjO
PQMBBwNCAARSD1klZUYp0qOM5gOIOOl78nV88fC+wpTP8v9+oCh7EugwSrYEaY6I
nu7pvp7yLJ7rX42hs1lz88Z4ooFhUphEo1MwUTAdBgNVHQ4EFgQUQL1yF/Szzn/l
tcEjhLtFoMWW/38wHwYDVR0jBBgwFoAUQL1yF/Szzn/ltcEjhLtFoMWW/38wDwYD
VR0TAQH/BAUwAwEB/zAKBggqhkjOPQQDAgNIADBFAiEA0R0dd6cb57f2NTc26VXb
dLo44hHU1n9pxEDDhqNlzH8CIETTbvwIVnEM0eWAKL8Fl4hcJCEYTthWbQD5F4Gb
r8+L
-----END CERTIFICATE-----''';

  /// The app's key for the relay (it closes anything without it: scanners get nothing).
  static const _key = 'An3eRMgMg9gLC1Iq7swyvYq519KrKcBP';

  static const domains = ['kinogo-films.vip', 'challenges.cloudflare.com'];

  /// Supabase (accounts, reports, comments, watch parties) is cut off in Russia as well (19.12:
  /// no report could be sent, the party didn't join); checked and relayed on its own.
  static const cloud = ['supabase.co'];
  static const _cloudProbe = 'fpzaiysqbblkdtryqzle.supabase.co';

  /// What the checks download straight: more than the first 16 KB. In Russia a connection to a
  /// site behind Cloudflare may open and then stop after about 16 KB (Supabase on 19.12: the
  /// handshake went, the sync and the party didn't), so a handshake alone proved nothing.
  static const _siteProbe = 'https://kinogo-films.vip/uploads/posts/2023-02/1675962033-553231959-vsya-pravda-o-medvedyah.webp';
  static const _cloudProbeUrl = 'https://$_cloudProbe/rest/v1/rpc/relay_probe';

  /// [url] answers straight within a few seconds, all of it (a 200 of at least 20 KB, or any other
  /// answer when the file is gone).
  static Future<bool> _downloads(String url, {Map<String, String> headers = const {}}) async {
    final c = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionFactory = null // never the relay: this asks whether the straight way is open
      ..connectionTimeout = const Duration(seconds: 4);
    // 5 s for all of it: a stopped connection is not waited for long (the check took 9 s).
    final until = DateTime.now().add(const Duration(seconds: 5));
    Duration left() {
      final d = until.difference(DateTime.now());
      return d.isNegative ? Duration.zero : d;
    }

    try {
      final req = await c.getUrl(Uri.parse(url)).timeout(left());
      headers.forEach(req.headers.set);
      req.headers.set('User-Agent', 'Mozilla/5.0');
      final resp = await req.close().timeout(left());
      var n = 0;
      await resp.forEach((b) => n += b.length).timeout(left());
      return resp.statusCode != 200 || n >= 20000;
    } catch (_) {
      return false;
    } finally {
      c.close(force: true);
    }
  }

  static bool _in(List<String> list, String host) {
    final h = host.toLowerCase();
    return list.any((d) => h == d || h.endsWith('.$d'));
  }

  /// [host] goes through the relay now.
  bool routes(String host) =>
      (_active && _in(domains, host)) || (_cloudActive && _in(cloud, host)) || (_in(own, host) && _ownKey != null && !_ownDown);

  /// The KINOGO player's hosts, on the owner's devices only: the relay opens them for a key kept in
  /// relay-own.json next to the app's data, never in the code. Most of its video servers don't
  /// answer from some networks (31.12: only 360p did), and its links work only from the address
  /// that took the page, so the page and the video go the same way.
  static const own = ['kinoton.cc'];
  static final String? _ownKey = () {
    try {
      final j = DiskStore.load('relay-own');
      return j is Map && j['key'] is String ? j['key'] as String : null;
    } catch (_) {
      return null; // tests: no data folder
    }
  }();
  DateTime? _ownFailed;
  bool get _ownDown => _ownFailed != null && DateTime.now().difference(_ownFailed!) < const Duration(minutes: 5);

  /// The site goes through the relay now.
  bool get active => _active;
  bool _active = false;
  bool _cloudActive = false;

  int? _port;
  ServerSocket? _server;
  Future<void>? _checking;
  DateTime _checked = DateTime(2000);

  /// Waits for the first check (at most a few seconds): the first page then goes the right way.
  Future<void> ready() async {
    _watch ??= Timer.periodic(const Duration(minutes: 3), (_) => recheck());
    if (_checking == null) {
      // The way that worked last time, at once; the check runs alongside (waiting for it first
      // made the home page a second slower with a VPN, 19.12). Only the very first start waits.
      final last = DiskStore.load('relay');
      _checking = _check();
      if (last is Map) {
        _cloudActive = last['cloud'] == true;
        if (_cloudActive || last['site'] == true) await _listen();
        await _set(last['site'] == true);
        return;
      }
    }
    await _checking!.timeout(const Duration(seconds: 12), onTimeout: () {});
  }

  /// A check a minute (one handshake): turning a VPN on or off is followed within a minute, not
  /// only after a page has failed (the first one after turning it off waited 40 s, 19.12).
  Timer? _watch;

  /// Tests: the relay on or off without the check.
  Future<void> force(bool on, {bool cloud = false}) async {
    _cloudActive = cloud;
    if (cloud) await _listen();
    await _set(on);
  }

  /// Supabase's live connection opened straight and never answered (a watch party's join): it
  /// goes through the relay from now on, for half an hour at least, whatever the downloads say
  /// (on 19.12 they went straight while the live connection didn't, and the first join failed).
  Future<void> cloudStalled() async {
    _stalled = DateTime.now();
    if (_cloudActive) return;
    if (!await _reaches(() => _relay().timeout(const Duration(seconds: 8)))) return;
    await _listen();
    _cloudActive = true;
    Diag.log('relay', 'cloud-stalled', {});
    DiskStore.save('relay', {'site': _active, 'cloud': true});
  }

  DateTime? _stalled;
  bool get _stalledLately => _stalled != null && DateTime.now().difference(_stalled!) < const Duration(minutes: 30);

  /// Again after a failed or slow page, at most every 6 s (the network may have changed).
  void recheck() {
    if (DateTime.now().difference(_checked) < const Duration(seconds: 6)) return;
    _checking = _check();
  }

  Future<void> _check() async {
    _checked = DateTime.now();
    final started = DateTime.now();
    final both = await Future.wait([_downloads(_siteProbe), _downloads(_cloudProbeUrl, headers: {'apikey': Supabase.defaultKey})]);
    final direct = both[0], cloudDirect = both[1];
    var relay = false;
    if (!direct || !cloudDirect || _stalledLately) {
      relay = await _reaches(() => _relay().timeout(const Duration(seconds: 8)));
    }
    // Where the site is cut off, Supabase goes through the relay as well even when a download
    // from it went straight: its live connection (watch parties, sync) opened and then never got
    // an answer there (19.12), and through the relay it does.
    final use = !direct && relay, cloudUse = (!cloudDirect || !direct || _stalledLately) && relay;
    if (use != _active || cloudUse != _cloudActive || _proxied == null) {
      Diag.log('relay', 'check', {
        'direct': direct,
        'cloudDirect': cloudDirect,
        'relay': relay,
        'ms': DateTime.now().difference(started).inMilliseconds,
      });
    }
    if (cloudUse) await _listen();
    _cloudActive = cloudUse;
    await _set(use);
    DiskStore.save('relay', {'site': use, 'cloud': cloudUse});
  }

  static Future<bool> _reaches(Future<Socket> Function() open) async {
    try {
      final s = await open();
      s.destroy();
      return true;
    } catch (e) {
      return false;
    }
  }

  /// A pass for room voice's TURN server (coturn on the relay's server, tools/turn), good for a
  /// day: the relay makes it from a secret only the server has. Null when the relay can't be reached.
  static Future<({String user, String pass, DateTime until})?> turnPass() =>
      // The whole of it: the connect's own timeout ends with the TCP connection, and a handshake
      // that hung (the server out of reach for a while) held every voice link 2 min (20.12).
      _turnPass().timeout(const Duration(seconds: 15), onTimeout: () {
        Diag.log('voice', 'turn-pass-failed', {'error': 'no answer in 15 s'});
        return null;
      });

  static Future<({String user, String pass, DateTime until})?> _turnPass() async {
    SecureSocket? s;
    try {
      s = await _relay();
      s.write('GET /turn HTTP/1.1\r\nHost: $_relayHost\r\nX-Vzor: $_key\r\n\r\n');
      await s.flush();
      // Read by its length: the server's closing never reaches Dart as the end of the stream (its TLS
      // waits for ours), so every pass was thrown away after 8 s and no call had the TURN way (23.12).
      final text = await _answer(s).timeout(const Duration(seconds: 8));
      final j = jsonDecode(text.substring(text.indexOf('\r\n\r\n') + 4)) as Map;
      final ttl = (j['ttl'] as num).toInt();
      return (user: j['username'] as String, pass: j['credential'] as String, until: DateTime.now().add(Duration(seconds: ttl - 3600)));
    } catch (e) {
      Diag.log('voice', 'turn-pass-failed', {'error': '$e'});
      return null;
    } finally {
      s?.destroy();
    }
  }

  static Future<String> _answer(Stream<List<int>> s) async {
    final bytes = <int>[];
    await for (final part in s) {
      bytes.addAll(part);
      final text = latin1.decode(bytes);
      final head = text.indexOf('\r\n\r\n');
      if (head < 0) continue;
      final n = RegExp(r'content-length: *(\d+)', caseSensitive: false).firstMatch(text.substring(0, head));
      if (n != null && bytes.length >= head + 4 + int.parse(n.group(1)!)) break;
    }
    return utf8.decode(bytes);
  }

  /// With the TLS handshake counted too: [SecureSocket.connect]'s timeout stops at TCP.
  static Future<SecureSocket> _relay() => SecureSocket.connect(_relayHost, _relayPort,
          timeout: const Duration(seconds: 8), onBadCertificate: (c) => c.pem.trim() == _cert.trim())
      .timeout(const Duration(seconds: 12), onTimeout: () => throw const SocketException('relay: no TLS answer in 12 s'));

  /// Connections to the relay being opened now: a page's posters opened some 20 at once, and the
  /// burst was reset on the way (19.12), so a few at a time, each tried again once.
  static int _opening = 0;
  static final _waiting = <Completer<void>>[];

  static Future<SecureSocket> _relayPaced() async {
    while (_opening >= 3) {
      final c = Completer<void>();
      _waiting.add(c);
      await c.future;
    }
    _opening++;
    try {
      try {
        return await _relay();
      } on SocketException {
        await Future.delayed(const Duration(milliseconds: 400));
        return await _relay();
      }
    } finally {
      _opening--;
      if (_waiting.isNotEmpty) _waiting.removeAt(0).complete();
    }
  }

  Future<void> _set(bool on) async {
    if (on) await _listen();
    if (on == _active && _proxied == on) return;
    final turned = on != _active;
    _active = on;
    await _webViews(on);
    if (turned) turns++;
  }

  bool? _proxied;

  /// How many times the site's way has changed: a page being loaded the old way starts again.
  int turns = 0;

  /// After a failed page: checks the way again and says whether it has changed since [was].
  Future<bool> turnedSince(int was) async {
    recheck();
    try {
      await _checking?.timeout(const Duration(seconds: 13));
    } catch (_) {}
    return turns != was;
  }

  /// The site needs the relay, and this device's web view is too old to take a proxy.
  bool get webViewTooOld => _active && _noProxy;
  bool _noProxy = false;

  /// The web views' proxy: only the site's domains, to the local proxy.
  Future<void> _webViews(bool on) async {
    if (!(Platform.isAndroid || Platform.isIOS || Platform.isMacOS)) return;
    try {
      final c = ProxyController.instance();
      if (!on) {
        if (_proxied == true) await c.clearProxyOverride();
        _proxied = false;
        return;
      }
      final url = 'http://127.0.0.1:$_port';
      if (Platform.isAndroid) {
        // An old web view (before 72, TV boxes) takes no proxy, and the plugin doesn't say so.
        _noProxy = !await WebViewFeature.isFeatureSupported(WebViewFeature.PROXY_OVERRIDE);
        if (_noProxy) {
          if (_proxied != false) Diag.log('relay', 'web-view-too-old', {});
          _proxied = false;
          return;
        }
        // Reverse bypass: the listed hosts are the only ones proxied. Without it everything goes to
        // the local proxy, which connects the rest straight itself.
        final reverse = await WebViewFeature.isFeatureSupported(WebViewFeature.PROXY_OVERRIDE_REVERSE_BYPASS);
        await c.setProxyOverride(
            settings: ProxySettings(
          proxyRules: [ProxyRule(url: url)],
          bypassRules: reverse ? [for (final d in domains) ...[d, '*.$d']] : const [],
          reverseBypassEnabled: reverse,
        ));
      } else {
        await c.setProxyOverride(settings: ProxySettings(proxyRules: [ProxyRule(url: url, matchDomains: domains)]));
      }
      _proxied = true;
      Diag.log('relay', 'web-views', {'on': true});
    } catch (e) {
      Diag.log('relay', 'web-views-failed', {'error': '$e'});
    }
  }

  /// For HttpClient.findProxy: the site's hosts through the local proxy while active.
  String findProxy(Uri uri) => _port != null && routes(uri.host) ? 'PROXY 127.0.0.1:$_port' : 'DIRECT';

  /// For a connectionFactory: a socket already tunnelled to [host]:[port] (TLS still to be put on
  /// it by the caller, with the site's own name).
  Future<Socket> connect(String host, int port) async {
    final (from, to) = await _tunnel(host, port);
    // The tunnel as a plain Socket the caller can put TLS on: a local pair, one end piped to it.
    return _pair(from, to);
  }

  /// For a connectionFactory: an https connection to [uri]'s host through the relay. A cancelled one
  /// is closed even when it opens only later.
  ConnectionTask<Socket> open(Uri uri) {
    var dropped = false;
    Socket? s;
    Future<Socket> go() async {
      final raw = s = await connect(uri.host, uri.port == 0 ? 443 : uri.port);
      if (dropped) raw.destroy();
      return SecureSocket.secure(raw, host: uri.host).timeout(const Duration(seconds: 10), onTimeout: () {
        raw.destroy();
        throw SocketException('TLS handshake timed out: ${uri.host}');
      });
    }

    return ConnectionTask.fromSocket(go(), () {
      dropped = true;
      s?.destroy();
    });
  }

  /// A tunnel to [host]:[port] through the relay: what comes from it, and the socket to write into.
  Future<(Stream<List<int>>, Socket)> _tunnel(String host, int port) async {
    final mine = _in(own, host);
    final SecureSocket r;
    try {
      r = await _relayPaced();
    } catch (e) {
      if (mine) {
        _ownFailed = DateTime.now(); // straight for a while
        Diag.log('relay', 'own-failed', {'host': host, 'error': '$e'});
      }
      rethrow;
    }
    _quiet(r);
    final done = Completer<void>();
    final head = <int>[];
    final rest = StreamController<List<int>>();
    late StreamSubscription<List<int>> sub;
    sub = r.listen((data) {
      if (done.isCompleted) {
        rest.add(data);
        return;
      }
      head.addAll(data);
      final text = latin1.decode(head, allowInvalid: true);
      final end = text.indexOf('\r\n\r\n');
      if (end < 0) return;
      if (!text.startsWith(RegExp(r'HTTP/1\.[01] 200'))) {
        done.completeError(SocketException('relay: ${text.split('\r\n').first}'));
        return;
      }
      done.complete();
      if (head.length > end + 4) rest.add(head.sublist(end + 4));
    }, onError: (Object e) {
      if (!done.isCompleted) done.completeError(e);
      rest.addError(e);
    }, onDone: () {
      if (!done.isCompleted) done.completeError(const SocketException('relay closed'));
      rest.close();
    });
    r.write('CONNECT $host:$port HTTP/1.1\r\nHost: $host:$port\r\nX-Vzor: ${mine ? _ownKey : _key}\r\n\r\n');
    try {
      await done.future.timeout(const Duration(seconds: 10));
    } catch (_) {
      await sub.cancel();
      r.destroy();
      rethrow;
    }
    return (rest.stream, r);
  }

  /// A connected local socket whose other end reads [from] and writes into [to].
  Future<Socket> _pair(Stream<List<int>> from, Socket to) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final accepted = server.first;
    final client = await Socket.connect(InternetAddress.loopbackIPv4, server.port);
    final other = await accepted;
    await server.close();
    _quiet(client);
    _quiet(other);
    from.listen(other.add, onDone: () => other.destroy(), onError: (_) => other.destroy());
    other.listen(to.add, onDone: () => to.destroy(), onError: (_) => to.destroy());
    return client;
  }

  /// A socket whose write errors are nobody's business: the other side resetting the connection
  /// otherwise came up as an uncaught error (each tunnel ends so when a page or player is left).
  static void _quiet(Socket s) => s.done.then<void>((_) {}, onError: (Object _) {});

  Future<void> _listen() async {
    if (_server != null) return;
    ServerSocket s;
    try {
      // The port it had before, if any: the web views and open clients know that one.
      s = await ServerSocket.bind(InternetAddress.loopbackIPv4, _port ?? 0);
    } on SocketException {
      s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    }
    _server = s;
    _port = s.port;
    s.listen(_serve, onError: (Object e) => Diag.log('relay', 'server-error', {'error': '$e'}));
    Diag.log('relay', 'listening', {'port': _port});
    if (!_watching) {
      _watching = true;
      Loopback.onResume(revive);
    }
  }

  bool _watching = false;

  /// Back from the background on an iPhone: listening again when iOS took the socket (see
  /// [Loopback]); on another port the web views are told the new one.
  Future<void> revive() async {
    final s = _server, was = _port;
    if (s == null || was == null || await Loopback.alive(was) || !identical(s, _server)) return;
    Diag.log('relay', 'server-lost', {'port': was});
    _server = null;
    try {
      await s.close();
    } catch (_) {}
    try {
      await _listen();
      if (_port != was && _proxied == true) await _webViews(true);
    } catch (e) {
      Diag.log('relay', 'server-failed', {'error': '$e'});
    }
  }

  /// One client of the local proxy: its CONNECT line, then a tunnel (the site) or a straight
  /// connection (anything else).
  void _serve(Socket client) {
    _quiet(client);
    final head = <int>[];
    late StreamSubscription<List<int>> sub;
    var started = false;
    sub = client.listen((data) async {
      if (started) return;
      head.addAll(data);
      final text = latin1.decode(head, allowInvalid: true);
      final end = text.indexOf('\r\n\r\n');
      if (end < 0) {
        if (head.length > 16384) client.destroy();
        return;
      }
      started = true;
      sub.pause();
      final m = RegExp(r'^CONNECT ([^\s:]+):(\d+) HTTP/1\.[01]').firstMatch(text);
      if (m == null) {
        client.write('HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\nConnection: close\r\n\r\n');
        await client.flush().catchError((Object _) {});
        client.destroy();
        return;
      }
      final host = m.group(1)!, port = int.parse(m.group(2)!);
      final extra = head.length > end + 4 ? head.sublist(end + 4) : const <int>[];
      final Stream<List<int>> from;
      final Socket up;
      try {
        if (routes(host)) {
          // Not [connect]: its local pair is two more open files for every tunnel.
          (from, up) = await _tunnel(host, port);
        } else {
          up = await Socket.connect(host, port, timeout: const Duration(seconds: 12));
          from = up;
        }
      } catch (e) {
        Diag.log('relay', 'tunnel-failed', {'host': host, 'error': '$e'.split('\n').first});
        // The relay itself out of reach: is the straight way open? Not only at the next check, 3 min on.
        if (routes(host)) recheck();
        client.write('HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n');
        await client.flush().catchError((Object _) {});
        client.destroy();
        return;
      }
      _quiet(up);
      client.write('HTTP/1.1 200 Connection established\r\n\r\n');
      if (extra.isNotEmpty) up.add(extra);
      from.listen(client.add, onDone: () => client.destroy(), onError: (_) => client.destroy());
      sub.onData(up.add);
      sub.onDone(() => up.destroy());
      sub.onError((_) => up.destroy());
      sub.resume();
    }, onError: (_) => client.destroy());
  }
}

/// Every HttpClient made after start (images included) goes to the site through [SiteRelay].
class RelayHttpOverrides extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final c = super.createHttpClient(context);
    // Not by findProxy: Dart never lets the requests waiting for a free connection go on through a
    // proxy, so every picture past the sixth hung for good (01.01.2027).
    c.findProxy = (_) => 'DIRECT';
    c.connectionFactory = (uri, _, _) async {
      // A WebSocket's address comes here with port 0.
      if (uri.scheme != 'https') return Socket.startConnect(uri.host, uri.port == 0 ? 80 : uri.port);
      if (SiteRelay.shared.routes(uri.host)) return SiteRelay.shared.open(uri);
      return SecureSocket.startConnect(uri.host, uri.port == 0 ? 443 : uri.port, context: context);
    };
    // Kept-alive connections instead of one per image (each a tunnel while the relay is on).
    c.maxConnectionsPerHost = 6;
    // The system waits 75 s for a connection that hangs; six such held every picture (25.12).
    c.connectionTimeout = const Duration(seconds: 12);
    return c;
  }
}
