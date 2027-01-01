import 'dart:async';
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:flutter/widgets.dart';

import 'diag.dart';
import 'party.dart';
import 'tizen.dart';

/// Invite links: https://nanomolydev.github.io/Vzor/join/?c=CODE (a page that opens the app) and
/// vzor://join/CODE (the app itself). Opening one joins the room.
class Links {
  static const site = 'https://nanomolydev.github.io/Vzor/join/';

  static String invite(String code) => '$site?c=$code';

  /// Called with a room code from a link; set by the UI once it can open the room.
  static void Function(String code)? onJoin;
  static String? _pending;

  static Future<void> init(List<String> args) async {
    if (Tizen.on) return; // nothing on a TV opens links; a room is joined by its code
    if (Platform.isWindows || Platform.isLinux) {
      // Desktop: the system starts the app with the link as an argument (registered below).
      for (final a in args) {
        _handle(a);
      }
      _register();
      return;
    }
    try {
      final links = AppLinks();
      links.uriLinkStream.listen((u) => _handle('$u'), onError: (_) {});
      final first = await links.getInitialLink();
      if (first != null) _handle('$first');
    } catch (e) {
      Diag.log('links', 'init-failed', {'error': '$e'});
    }
  }

  /// The UI is ready: a link that came before is opened now.
  static void ready(void Function(String code) join) {
    onJoin = join;
    final p = _pending;
    _pending = null;
    if (p != null) WidgetsBinding.instance.addPostFrameCallback((_) => join(p));
  }

  static String? codeOf(String link) {
    final u = Uri.tryParse(link.trim());
    if (u == null) return null;
    String? raw;
    if (u.scheme == 'vzor' && u.host == 'join') {
      raw = u.pathSegments.firstOrNull;
    } else if (u.scheme == 'https' && u.path.contains('/join')) {
      raw = u.queryParameters['c'];
    }
    return raw == null ? null : WatchParty.normalize(raw);
  }

  static void _handle(String link) {
    final code = codeOf(link);
    if (code == null) return;
    Diag.log('links', 'join', {'code': code});
    final p = WatchParty.shared;
    if (p.active && p.code == code) return;
    final join = onJoin;
    if (join == null) {
      _pending = code;
    } else {
      join(code);
    }
  }

  /// Windows and Linux: tell the system that vzor:// links open this app.
  static Future<void> _register() async {
    try {
      final exe = Platform.resolvedExecutable;
      if (Platform.isWindows) {
        const key = r'HKCU\Software\Classes\vzor';
        Future<void> reg(List<String> a) => Process.run('reg', ['add', ...a, '/f']);
        await reg([key, '/ve', '/d', 'URL:Vzor']);
        await reg([key, '/v', 'URL Protocol', '/d', '']);
        await reg(['$key\\shell\\open\\command', '/ve', '/d', '"$exe" "%1"']);
      } else {
        final home = Platform.environment['HOME'];
        if (home == null) return;
        final dir = Directory('$home/.local/share/applications');
        await dir.create(recursive: true);
        await File('${dir.path}/vzor-link.desktop').writeAsString('''[Desktop Entry]
Type=Application
Name=Vzor
Exec="$exe" %u
NoDisplay=true
MimeType=x-scheme-handler/vzor;
''');
        await Process.run('xdg-mime', ['default', 'vzor-link.desktop', 'x-scheme-handler/vzor']);
      }
    } catch (e) {
      Diag.log('links', 'register-failed', {'error': '$e'});
    }
  }
}
