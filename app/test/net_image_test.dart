import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/ui/widgets.dart';

void main() {
  test('a broken connection is tried again, a missing picture is not', () {
    expect(NetImage.again(const SocketException('x'), 0), const Duration(seconds: 3));
    expect(NetImage.again(const SocketException('x'), 9), const Duration(seconds: 45));
    expect(NetImage.again(const SocketException('x'), 20), null);
    expect(NetImage.again(NetworkImageLoadException(statusCode: 404, uri: Uri()), 0), null);
    expect(NetImage.again(NetworkImageLoadException(statusCode: 502, uri: Uri()), 0), isNotNull);
  });

  testWidgets('a picture that failed comes by itself once the server answers', (t) async {
    final png = base64Decode('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==');
    var asked = 0;
    late HttpServer server;
    await t.runAsync(() => HttpOverrides.runWithHttpOverrides(() async {
          server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
          server.listen((r) {
            asked++;
            if (asked == 1) {
              r.response.statusCode = 502;
            } else {
              r.response.add(png);
            }
            r.response.close();
          });
        }, _Real()));
    debugNetworkImageHttpClientProvider = () => _Real().createHttpClient(null);
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await t.runAsync(() => Future.delayed(const Duration(milliseconds: 40)));
        await t.pump();
      }
    }

    await t.pumpWidget(MaterialApp(home: SizedBox(width: 50, height: 50, child: NetImage('http://127.0.0.1:${server.port}/a.png'))));
    await settle();
    expect(asked, 1);
    expect(t.widgetList<RawImage>(find.byType(RawImage)).where((i) => i.image != null), isEmpty);
    await t.pump(const Duration(seconds: 4));
    await settle();
    expect(asked, 2);
    expect(t.widgetList<RawImage>(find.byType(RawImage)).where((i) => i.image != null), hasLength(1));
    await t.pump(const Duration(seconds: 16)); // the kept-alive connections run out
    debugNetworkImageHttpClientProvider = null;
    await t.runAsync(() => server.close(force: true));
  });
}

class _Real extends HttpOverrides {}
