import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'models.dart';
import 'diag.dart';
import 'site_relay.dart';

class Net {
  static const ua =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1';

  static Map<String, String> headers(Provider p) => {
        'User-Agent': ua,
        'Referer': p.referer,
        // CCDN's video servers answer 400 to a Referer without an Origin (a browser's player sends both).
        if (p == Provider.collaps) 'Origin': p.referer.substring(0, p.referer.length - 1),
      };

  static HttpClient _client = _make(false);

  /// Same as [_client] but never uses IPv6: kinoton's IPv6 hosts often hang.
  static HttpClient _v4 = _make(true);

  static HttpClient _make(bool v4) => HttpClient()
    ..userAgent = ua
    ..connectionTimeout = const Duration(seconds: 12)
    // The site's relay is done in the connection itself (Dns._connect), not by a proxy.
    ..findProxy = _direct
    ..connectionFactory = v4 ? Dns.connectV4 : Dns.connect;

  /// Timeouts in a row per host. A client whose host timed out twice in a row is made anew: after
  /// a network change (VPN off and on, 19.12) every request to kinoton timed out for hours in the
  /// running app while a fresh one got its answer in 0.4 s.
  static final _stuck = <String, int>{};

  static void _timedOut(String host, bool v4) {
    final n = (_stuck[host] ?? 0) + 1;
    _stuck[host] = n;
    if (n < 2) return;
    _stuck.remove(host);
    Diag.log('http', 'client-renewed', {'host': host, 'v4': v4});
    if (v4) {
      final old = _v4;
      _v4 = _make(true);
      old.close(force: true);
    } else {
      final old = _client;
      _client = _make(false);
      old.close(force: true);
    }
  }

  static String _direct(Uri _) => 'DIRECT';

  static Future<({int status, String body, Uri url})> get(
    String url, {
    Map<String, String> headers = const {},
    Duration timeout = const Duration(seconds: 15),
    bool ipv4 = false,
  }) async {
    final uri = Uri.parse(url);
    final started = DateTime.now();
    try {
      final req = await (ipv4 ? _v4 : _client).getUrl(uri).timeout(timeout);
      headers.forEach(req.headers.set);
      final resp = await req.close().timeout(timeout);
      final body = await resp.transform(const Utf8Decoder(allowMalformed: true)).join().timeout(timeout);
      _stuck.remove(uri.host);
      Diag.log('http', 'get', {'host': uri.host, 'status': resp.statusCode, 'bytes': body.length, 'ms': Diag.ms(started), 'v4': ipv4});
      return (status: resp.statusCode, body: body, url: resp.redirects.isEmpty ? uri : resp.redirects.last.location);
    } on TimeoutException {
      Diag.log('http', 'timeout', {'host': uri.host, 'ms': Diag.ms(started)});
      _timedOut(uri.host, ipv4);
      throw SiteError.timeout;
    } catch (e) {
      Diag.log('http', 'error', {'host': uri.host, 'error': '$e', 'ms': Diag.ms(started)});
      rethrow;
    }
  }

  /// A form POST (the new CCDN player asks for its playlists this way).
  static Future<({int status, String body})> post(String url,
      {Map<String, String> headers = const {}, String body = '', Duration timeout = const Duration(seconds: 15)}) async {
    final uri = Uri.parse(url);
    final started = DateTime.now();
    try {
      final req = await _client.postUrl(uri).timeout(timeout);
      req.headers.set('Content-Type', 'application/x-www-form-urlencoded');
      headers.forEach(req.headers.set);
      req.add(utf8.encode(body));
      final resp = await req.close().timeout(timeout);
      final text = await resp.transform(const Utf8Decoder(allowMalformed: true)).join().timeout(timeout);
      _stuck.remove(uri.host);
      Diag.log('http', 'post', {'host': uri.host, 'status': resp.statusCode, 'bytes': text.length, 'ms': Diag.ms(started)});
      return (status: resp.statusCode, body: text);
    } on TimeoutException {
      Diag.log('http', 'timeout', {'host': uri.host, 'ms': Diag.ms(started)});
      _timedOut(uri.host, false);
      throw SiteError.timeout;
    }
  }

  static Future<String> html(String url, {String referer = 'https://kinogo-films.vip/', bool ipv4 = false}) async {
    final r = await get(url, headers: {'Referer': referer}, ipv4: ipv4);
    if (r.status != 200) throw SiteError.blocked;
    return r.body;
  }
}

/// Host names the device's own DNS does not know, asked over DNS-over-HTTPS instead: on a Linux
/// Mint ACDN's video servers gave "Failed host lookup" while the same name's neighbours worked,
/// and ACDN did not play at all (10.12). A plain HTTPS request to 1.1.1.1 or 8.8.8.8 gets past a
/// provider's or router's DNS.
class Dns {
  static final _known = <String, (List<InternetAddress>, DateTime)>{};
  static final _doh = HttpClient()..connectionTimeout = const Duration(seconds: 6);

  /// The addresses of [host]: the system's, else DNS-over-HTTPS's (kept for their lifetime).
  static Future<List<InternetAddress>> lookup(String host, {bool v4 = false}) async {
    final type = v4 ? InternetAddressType.IPv4 : InternetAddressType.any;
    try {
      final a = await InternetAddress.lookup(host, type: type);
      if (a.isNotEmpty) return a;
    } on SocketException {
      // Below.
    }
    final kept = _known[host];
    if (kept != null && kept.$2.isAfter(DateTime.now())) return kept.$1;
    final got = await overHttps(host);
    if (got.isEmpty) throw SocketException('Failed host lookup: $host (also over HTTPS)');
    return got;
  }

  static Future<List<InternetAddress>> overHttps(String host) async {
    for (final base in ['https://1.1.1.1/dns-query', 'https://8.8.8.8/resolve']) {
      final started = DateTime.now();
      try {
        final req = await _doh.getUrl(Uri.parse('$base?name=${Uri.encodeQueryComponent(host)}&type=A'))
            .timeout(const Duration(seconds: 6));
        req.headers.set('Accept', 'application/dns-json');
        final resp = await req.close().timeout(const Duration(seconds: 6));
        final j = jsonDecode(await resp.transform(utf8.decoder).join().timeout(const Duration(seconds: 6)));
        final out = <InternetAddress>[];
        var ttl = 300;
        for (final a in (j is Map ? j['Answer'] as List? : null) ?? const []) {
          if (a is Map && a['type'] == 1 && a['data'] is String) {
            final ip = InternetAddress.tryParse(a['data']);
            if (ip != null) out.add(ip);
            if (a['TTL'] is int) ttl = (a['TTL'] as int).clamp(60, 3600);
          }
        }
        Diag.log('dns', 'over-https', {'host': host, 'via': Uri.parse(base).host, 'got': out.length, 'ms': Diag.ms(started)});
        if (out.isNotEmpty) {
          _known[host] = (out, DateTime.now().add(Duration(seconds: ttl)));
          return out;
        }
      } catch (e) {
        Diag.log('dns', 'over-https-failed', {'host': host, 'via': Uri.parse(base).host, 'error': '$e'});
      }
    }
    return const [];
  }

  /// An HttpClient's connectionFactory: the usual connection when the system knows the host,
  /// else to the address DNS-over-HTTPS gave (TLS still checked against the host name).
  static Future<ConnectionTask<Socket>> connect(Uri uri, String? proxyHost, int? proxyPort) =>
      _connect(uri, v4: false);

  /// The same over IPv4 only.
  static Future<ConnectionTask<Socket>> connectV4(Uri uri, String? proxyHost, int? proxyPort) =>
      _connect(uri, v4: true);

  static Future<ConnectionTask<Socket>> _connect(Uri uri, {required bool v4}) async {
    final port = uri.port == 0 ? (uri.scheme == 'https' ? 443 : 80) : uri.port;
    if (uri.scheme == 'https' && SiteRelay.shared.routes(uri.host)) {
      final tunnel = SiteRelay.shared.connect(uri.host, port);
      return ConnectionTask.fromSocket(tunnel.then((s) => _tls(s, uri.host)), () {});
    }
    final Object to;
    if (InternetAddress.tryParse(uri.host) != null) {
      to = uri.host;
    } else if (v4) {
      to = (await lookup(uri.host, v4: true)).first;
    } else {
      // The system's lookup first (all its addresses tried in turn by startConnect).
      var system = false;
      try {
        system = (await InternetAddress.lookup(uri.host)).isNotEmpty;
      } on SocketException {
        system = false;
      }
      to = system ? uri.host : (await lookup(uri.host)).first;
    }
    final task = await Socket.startConnect(to, port);
    // Let go also while TLS is being set up: under a VPN the connection itself "opens" at once (its
    // own end answers) and all the waiting is in TLS, which cancelling the connection left going on.
    Socket? open;
    void drop() {
      task.cancel();
      open?.destroy();
    }
    // Each step with its own time limit: with a connection factory the client's own timeout does
    // not apply, and a connection that never opened (or a TLS handshake that stopped) hung for good.
    final guard = Timer(const Duration(seconds: 10), task.cancel);
    final socket = task.socket.whenComplete(guard.cancel);
    if (uri.scheme != 'https') return ConnectionTask.fromSocket(socket, drop);
    // TLS on top, with the real host name for SNI and the certificate check.
    return ConnectionTask.fromSocket(socket.then((s) => _tls(open = s, uri.host)), drop);
  }

  static Future<Socket> _tls(Socket s, String host) => SecureSocket.secure(s, host: host).timeout(
        const Duration(seconds: 10),
        onTimeout: () {
          s.destroy();
          throw SocketException('TLS handshake timed out: $host');
        },
      );
}
