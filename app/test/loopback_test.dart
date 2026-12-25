import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/loopback.dart';

void main() {
  test('a server whose socket is gone is started again, a living one is left', () async {
    final s = await Loopback.bind();
    final port = s.port;
    expect(await Loopback.revived(s, 'test', Loopback.bind), isNull);
    // Closed under it, as iOS does: the port can't even be read any more.
    await s.close(force: true);
    final n = await Loopback.revived(s, 'test', Loopback.bind);
    expect(n, isNotNull);
    n!.listen((r) => r.response
      ..write('ok')
      ..close());
    expect(await Loopback.alive(n.port), isTrue);
    await n.close(force: true);
    expect(port, greaterThan(0));
  });
  test('a server that still knows its port gets the same one', () async {
    final s = _Lost(await _freePort());
    final n = await Loopback.revived(s, 'test', Loopback.bind);
    expect(n!.port, s.number);
    expect(s.closed, isTrue);
    await n.close(force: true);
  });
}

Future<int> _freePort() async {
  final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final p = s.port;
  await s.close();
  return p;
}

/// The Dart server that never heard its socket was taken; once closed it has no port to tell.
class _Lost implements HttpServer {
  _Lost(this.number);
  final int number;
  bool closed = false;

  @override
  int get port => closed ? throw const HttpException('HttpServer is not bound to a socket') : number;

  @override
  Future<void> close({bool force = false}) async => closed = true;

  @override
  dynamic noSuchMethod(Invocation i) => null;
}
