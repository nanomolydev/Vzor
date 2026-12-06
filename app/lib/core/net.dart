import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'models.dart';
import 'diag.dart';

class Net {
  static const ua =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1';

  static Map<String, String> headers(Provider p) => {
        'User-Agent': ua,
        'Referer': p.referer,
        // CCDN's video servers answer 400 to a Referer without an Origin (a browser's player sends both).
        if (p == Provider.collaps) 'Origin': p.referer.substring(0, p.referer.length - 1),
      };

  static final HttpClient _client = HttpClient()
    ..userAgent = ua
    ..connectionTimeout = const Duration(seconds: 12);

  /// Same as [_client] but never uses IPv6: kinoton's IPv6 hosts often hang.
  static final HttpClient _v4 = HttpClient()
    ..userAgent = ua
    ..connectionTimeout = const Duration(seconds: 12)
    ..connectionFactory = (uri, proxyHost, proxyPort) async {
      final addrs = await InternetAddress.lookup(uri.host, type: InternetAddressType.IPv4);
      if (addrs.isEmpty) throw const SocketException('no IPv4 address');
      final port = uri.port == 0 ? (uri.scheme == 'https' ? 443 : 80) : uri.port;
      final task = await Socket.startConnect(addrs.first, port);
      if (uri.scheme != 'https') return task;
      // TLS on top of the IPv4 socket, with the real host name for SNI and the certificate check.
      return ConnectionTask.fromSocket(
          task.socket.then((s) => SecureSocket.secure(s, host: uri.host)), task.cancel);
    };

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
      Diag.log('http', 'get', {'host': uri.host, 'status': resp.statusCode, 'bytes': body.length, 'ms': Diag.ms(started), 'v4': ipv4});
      return (status: resp.statusCode, body: body, url: resp.redirects.isEmpty ? uri : resp.redirects.last.location);
    } on TimeoutException {
      Diag.log('http', 'timeout', {'host': uri.host, 'ms': Diag.ms(started)});
      throw SiteError.timeout;
    } catch (e) {
      Diag.log('http', 'error', {'host': uri.host, 'error': '$e', 'ms': Diag.ms(started)});
      rethrow;
    }
  }

  static Future<String> html(String url, {String referer = 'https://kinogo-films.vip/', bool ipv4 = false}) async {
    final r = await get(url, headers: {'Referer': referer}, ipv4: ipv4);
    if (r.status != 200) throw SiteError.blocked;
    return r.body;
  }
}
