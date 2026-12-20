import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

/// The app's small servers on 127.0.0.1 (the player's proxy, watching while downloading).
/// iOS takes a suspended app's listening sockets away: after six minutes in the background
/// (20.12) the proxy's port refused every connection, the Dart server never heard of it, and
/// ACDN, CCDN and KINOGO all failed at once while the site played them fine.
class Loopback {
  Loopback._();

  /// Something still answers on [port] of this device.
  static Future<bool> alive(int port) async {
    try {
      final s = await Socket.connect(InternetAddress.loopbackIPv4, port, timeout: const Duration(seconds: 1));
      s.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// A server on [port] if it is free (the player's addresses stay good), else on any port.
  static Future<HttpServer> bind([int port = 0]) async {
    if (port != 0) {
      try {
        return await HttpServer.bind(InternetAddress.loopbackIPv4, port);
      } catch (_) {}
    }
    return HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  }

  /// [check] each time the app comes back (iPhone and iPad only, where sockets are taken).
  static void onResume(Future<void> Function() check) {
    if (!Platform.isIOS) return;
    AppLifecycleListener(onResume: () => unawaited(check()));
  }
}
