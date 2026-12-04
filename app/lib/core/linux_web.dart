import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'diag.dart';
import 'models.dart';

/// Linux: the site's pages through vzor-web, a small WebKitGTK browser next to the app
/// (linux/web/vzor_web.cc). It lets the site's Cloudflare check through like any browser, and
/// when the check wants a click it shows its window. Without it (no WebKitGTK on the system)
/// pages are requested directly, which the check stops.
class LinuxWeb {
  LinuxWeb._();
  static final shared = LinuxWeb._();

  static const _tabs = 3; // as many as vzor-web keeps

  Process? _p;
  Future<bool>? _starting;
  String? userAgent;

  /// Why vzor-web isn't running (shown to the user when the site wants the check).
  String? failure;

  int _next = 0;
  final _replies = <int, Completer<String>>{};
  final _closed = <int, Completer<void>>{};
  int _free = _tabs;
  final _queue = Queue<Completer<void>>();

  /// Starts vzor-web once (again after it died); false when it can't run here.
  Future<bool> ready() {
    if (_p != null) return Future.value(true);
    return _starting ??= _start().whenComplete(() => _starting = null);
  }

  Future<bool> _start() async {
    final exe = '${File(Platform.resolvedExecutable).parent.path}/vzor-web';
    if (!File(exe).existsSync()) {
      failure = 'нет vzor-web';
      return false;
    }
    final dir = '${(await getApplicationSupportDirectory()).path}/web';
    // Its own clean library path: the system's WebKit with the system's libraries, never the
    // ones bundled with the app.
    final env = Map.of(Platform.environment)..remove('LD_LIBRARY_PATH');
    final Process p;
    try {
      p = await Process.start(exe, [dir], environment: env, includeParentEnvironment: false);
    } catch (e) {
      failure = '$e';
      Diag.log('linuxweb', 'start-failed', {'error': failure});
      return false;
    }
    final ready = Completer<bool>();
    final err = <String>[];
    p.stderr.transform(utf8.decoder).transform(const LineSplitter()).listen((l) {
      if (err.length > 20) err.removeAt(0);
      err.add(l);
    });
    p.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen((line) {
      final f = line.split('\t');
      switch (f.first) {
        case 'ready':
          userAgent = f.length > 1 ? f[1] : null;
          if (!ready.isCompleted) ready.complete(true);
        case 'html' when f.length > 2:
          _replies.remove(int.tryParse(f[1]))?.complete(utf8.decode(base64Decode(f[2]), allowMalformed: true));
        case 'error' when f.length > 1:
          _replies.remove(int.tryParse(f[1]))?.completeError(SiteError(f.length > 2 ? f[2] : 'error'));
        case 'closed' when f.length > 1:
          final c = _closed[int.tryParse(f[1])];
          if (c != null && !c.isCompleted) c.complete();
        case 'fatal':
          failure = f.length > 1 ? f[1] : 'fatal';
      }
    });
    unawaited(p.exitCode.then((code) {
      // "error while loading shared libraries: libwebkit2gtk-4.1.so.0" when WebKitGTK is missing.
      failure ??= err.isNotEmpty ? err.last : 'exit $code';
      Diag.log('linuxweb', 'exit', {'code': code, 'stderr': err.take(5).join(' | ')});
      if (identical(_p, p)) _p = null;
      for (final c in _replies.values) {
        if (!c.isCompleted) c.completeError(SiteError.timeout);
      }
      _replies.clear();
      for (final c in _closed.values) {
        if (!c.isCompleted) c.complete();
      }
      if (!ready.isCompleted) ready.complete(false);
    }));
    _p = p;
    final ok = await ready.future.timeout(const Duration(seconds: 20), onTimeout: () => false);
    if (ok) {
      failure = null;
      Diag.log('linuxweb', 'ready', {'ua': userAgent});
    } else {
      if (identical(_p, p)) _p = null;
      p.kill();
    }
    return ok;
  }

  void _send(String line) {
    try {
      _p?.stdin.writeln(line);
    } catch (_) {}
  }

  Future<String> _ask(int id, String line, Duration timeout) {
    final c = Completer<String>();
    _replies[id] = c;
    _send(line);
    return c.future.timeout(timeout, onTimeout: () {
      _replies.remove(id);
      throw SiteError.timeout;
    });
  }

  /// A tab for one request (at most [_tabs] at a time; the rest wait their turn).
  Future<int> open() async {
    if (_free == 0) {
      final w = Completer<void>();
      _queue.add(w);
      await w.future;
    } else {
      _free--;
    }
    return ++_next;
  }

  /// The tab back, its window hidden.
  void close(int id) {
    _send('done\t$id');
    _closed.remove(id);
    if (_queue.isNotEmpty) {
      _queue.removeFirst().complete();
    } else {
      _free++;
    }
  }

  Future<String> load(int id, String url) => _ask(id, 'load\t$id\t$url', const Duration(seconds: 40));

  Future<String> html(int id) => _ask(id, 'html\t$id', const Duration(seconds: 15));

  /// Shows the tab's window; the future completes when the user closes it.
  Future<void> show(int id) {
    final c = _closed[id] ??= Completer<void>();
    _send('show\t$id');
    return c.future;
  }
}
