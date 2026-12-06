import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/media_proxy.dart';

/// A source that breaks off the first answer halfway (once by closing, once by going quiet) and
/// answers the rest from the asked byte: the player through the proxy still gets the whole file.
void main() {
  final body = List<int>.generate(3 * 1024 * 1024, (i) => i * 7 % 251);

  for (final mode in ['close', 'stall']) {
    test('a piece broken off ($mode) goes on from the same byte', () async {
      var first = true;
      final ranges = <String?>[];
      // A raw socket server, to break a connection off for real.
      final src = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      src.listen((sock) async {
        final head = StringBuffer();
        await for (final c in sock) {
          head.write(String.fromCharCodes(c));
          if (head.toString().contains('\r\n\r\n')) break;
        }
        final m = RegExp(r'[Rr]ange: bytes=(\d+)-').firstMatch(head.toString());
        ranges.add(m == null ? null : 'bytes=${m.group(1)}-');
        final from = m == null ? 0 : int.parse(m.group(1)!);
        sock.write('HTTP/1.1 ${m == null ? '200 OK' : '206 Partial Content'}\r\n'
            'Content-Type: video/mp2t\r\nContent-Length: ${body.length - from}\r\n'
            '${m == null ? '' : 'Content-Range: bytes $from-${body.length - 1}/${body.length}\r\n'}'
            'Connection: close\r\n\r\n');
        if (first) {
          first = false;
          sock.add(body.sublist(from, from + 1024 * 1024));
          await sock.flush();
          if (mode == 'stall') await Future.delayed(const Duration(seconds: 20));
          sock.destroy();
          return;
        }
        sock.add(body.sublist(from));
        await sock.flush();
        await sock.close();
      });
      final url = await MediaProxy.shared.wrap('http://127.0.0.1:${src.port}/seg-1.ts', const {'X-Test': '1'});
      final client = HttpClient();
      final resp = await (await client.getUrl(Uri.parse(url))).close();
      final got = <int>[];
      await for (final c in resp) {
        got.addAll(c);
      }
      expect(got.length, body.length);
      expect(got, body);
      expect(ranges.length, 2);
      expect(ranges.last, 'bytes=${1024 * 1024}-');
      client.close(force: true);
      await src.close();
    }, timeout: const Timeout(Duration(seconds: 60)));
  }
}
