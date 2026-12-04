import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'diag.dart';
import 'linux_web.dart';
import 'models.dart';
import 'net.dart';
import 'parser.dart';
import 'posters.dart';

/// A Cloudflare check the user has to pass in a visible browser.
class Verification {
  Verification(this.url);
  final String url;
  final _done = Completer<String?>();

  /// Called by the verification screen with the page once it got through (or null if closed).
  void finish(String? page) {
    if (!_done.isCompleted) _done.complete(page);
  }

  Future<String?> get result => _done.future;
}

class SiteClient {
  SiteClient._();
  static final shared = SiteClient._();
  static const base = 'https://kinogo-films.vip';

  /// In-app web views (flutter_inappwebview) exist on all targets except Linux; there the site's
  /// pages go through vzor-web ([LinuxWeb]).
  static bool get hasWebView => !kIsWeb && !Platform.isLinux;

  final verification = ValueNotifier<Verification?>(null);

  /// Linux: vzor-web's window with the "not a robot" check is open.
  final linuxCheck = ValueNotifier<bool>(false);
  Future<bool>? _linuxCheck;
  String userAgent = Platform.isAndroid || Platform.isIOS
      ? Net.ua
      : 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15';
  String cookieHeader = '';

  final _cache = <String, (DateTime, PageData)>{};
  final _idle = <_Loader>[];
  final _waiters = Queue<Completer<_Loader>>();
  int _created = 0;
  static const _poolSize = 3;

  Map<String, String> get imageHeaders => {
        'User-Agent': userAgent,
        'Referer': '$base/',
        if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
      };

  static List<ContentBlocker> get blockers => [
        ContentBlocker(
          trigger: ContentBlockerTrigger(urlFilter: '.*', resourceType: [
            ContentBlockerTriggerResourceType.IMAGE,
            ContentBlockerTriggerResourceType.MEDIA,
            ContentBlockerTriggerResourceType.FONT,
            ContentBlockerTriggerResourceType.STYLE_SHEET,
          ]),
          action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
        ),
      ];

  Future<_Loader> _acquire() async {
    if (_idle.isNotEmpty) return _idle.removeLast();
    if (_created < _poolSize) {
      _created++;
      try {
        final l = _Loader();
        await l.start();
        if (l.userAgent != null) userAgent = l.userAgent!;
        return l;
      } catch (e) {
        _created--;
        rethrow;
      }
    }
    final c = Completer<_Loader>();
    _waiters.add(c);
    return c.future;
  }

  void _release(_Loader l) {
    if (_waiters.isNotEmpty) {
      _waiters.removeFirst().complete(l);
    } else {
      _idle.add(l);
    }
  }

  Future<String> _viaWebView(String url, {bool quiet = false}) async {
    final l = await _acquire();
    try {
      var page = await l.load(url);
      // Cloudflare usually lets a real browser through by itself after a few seconds.
      for (var i = 0; i < 8 && SiteParser.isChallenge(page); i++) {
        await Future.delayed(const Duration(seconds: 1));
        page = await l.html();
      }
      if (SiteParser.isChallenge(page)) {
        if (quiet) throw SiteError.challenge;
        Diag.log('site', 'challenge', {'url': url});
        final v = Verification(url);
        verification.value = v;
        final passed = await v.result;
        if (verification.value == v) verification.value = null;
        if (passed == null) throw SiteError.challenge;
        page = passed;
      }
      await _updateCookies();
      return page;
    } finally {
      _release(l);
    }
  }

  Future<void> _updateCookies() async {
    try {
      final cookies = await CookieManager.instance().getCookies(url: WebUri('$base/'));
      cookieHeader = cookies.map((c) => '${c.name}=${c.value}').join('; ');
    } catch (_) {}
  }

  /// Linux: through vzor-web; when it can't run here, straight requests (the check stops those).
  Future<String> _viaLinux(String url, {bool quiet = false}) async {
    final w = LinuxWeb.shared;
    if (!await w.ready()) {
      try {
        return await _direct(url);
      } on SiteError catch (e) {
        if (identical(e, SiteError.challenge)) {
          Diag.log('site', 'challenge-no-webkit', {'why': w.failure});
          throw SiteError.needWebKit;
        }
        rethrow;
      }
    }
    if (w.userAgent != null) userAgent = w.userAgent!;
    final id = await w.open();
    try {
      var page = await w.load(id, url);
      // Cloudflare usually lets a real browser through by itself after a few seconds.
      for (var i = 0; i < 8 && SiteParser.isChallenge(page); i++) {
        await Future.delayed(const Duration(seconds: 1));
        page = await w.html(id);
      }
      if (!SiteParser.isChallenge(page)) return page;
      if (quiet) throw SiteError.challenge;
      // One check for all: requests that run into it meanwhile wait for it, then load again.
      final running = _linuxCheck;
      if (running != null) {
        if (!await running) throw SiteError.challenge;
        page = await w.load(id, url);
        if (!SiteParser.isChallenge(page)) return page;
      }
      final done = Completer<bool>();
      _linuxCheck = done.future;
      Diag.log('site', 'challenge', {'url': url, 'linux': true});
      linuxCheck.value = true;
      try {
        var closed = false;
        unawaited(w.show(id).then((_) => closed = true));
        final until = DateTime.now().add(const Duration(minutes: 5));
        while (SiteParser.isChallenge(page)) {
          if (closed || DateTime.now().isAfter(until)) throw SiteError.challenge;
          await Future.delayed(const Duration(seconds: 1));
          try {
            page = await w.html(id);
          } catch (_) {}
        }
        done.complete(true);
        Diag.log('site', 'challenge-passed', {'linux': true});
        return page;
      } finally {
        if (!done.isCompleted) done.complete(false);
        _linuxCheck = null;
        linuxCheck.value = false;
      }
    } finally {
      w.close(id);
    }
  }

  Future<String> _direct(String url) async {
    final r = await Net.get(url, headers: {
      'User-Agent': userAgent,
      'Accept': 'text/html,application/xhtml+xml',
      'Accept-Language': 'ru-RU,ru;q=0.9',
      if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
    });
    if (SiteParser.isChallenge(r.body)) throw SiteError.challenge;
    if (r.status != 200) throw SiteError.blocked;
    return r.body;
  }

  /// [quiet]: for loads the user didn't ask for; a "not a robot" check fails it instead of
  /// showing up.
  Future<PageData> page(String url, {Duration maxAge = const Duration(minutes: 15), bool quiet = false}) async {
    final hit = _cache[url];
    if (hit != null && DateTime.now().difference(hit.$1) < maxAge) return hit.$2;
    final started = DateTime.now();
    try {
      final text = hasWebView ? await _viaWebView(url, quiet: quiet) : await _viaLinux(url, quiet: quiet);
      final data = SiteParser.parse(text, url);
      Diag.log('site', 'page', {'path': Uri.parse(url).path, 'cards': data.cards.length, 'ms': Diag.ms(started)});
      _cache[url] = (DateTime.now(), data);
      return data;
    } catch (e) {
      Diag.log('site', 'page-failed', {'path': Uri.parse(url).path, 'error': '$e', 'ms': Diag.ms(started)});
      rethrow;
    }
  }

  Future<PageData> home() => page('$base/');

  Future<PageData> category(String path, int n) => page('$base$path${n > 1 ? 'page/$n/' : ''}');

  Future<PageData> search(String query, int n) => page(
      '$base/index.php?do=search&subaction=search&search_start=$n&full_search=0&result_from=${(n - 1) * 10 + 1}&story=${Uri.encodeQueryComponent(query)}');

  Future<MediaDetail> detail(String url, {bool quiet = false}) async {
    final d = (await page(url, quiet: quiet)).detail;
    if (d == null) throw SiteError.blocked;
    Posters.remember(d.thumbPoster, d.poster);
    return d;
  }
}

/// One hidden browser tab.
class _Loader {
  HeadlessInAppWebView? _view;
  InAppWebViewController? _web;
  Completer<void>? _loaded;
  String? userAgent;

  Future<void> start() async {
    final ready = Completer<void>();
    _view = HeadlessInAppWebView(
      initialSettings: InAppWebViewSettings(
        contentBlockers: Platform.isWindows ? null : SiteClient.blockers,
        mediaPlaybackRequiresUserGesture: true,
      ),
      onWebViewCreated: (c) async {
        _web = c;
        try {
          final ua = await c.evaluateJavascript(source: 'navigator.userAgent');
          if (ua is String && ua.isNotEmpty) userAgent = ua;
        } catch (_) {}
        if (!ready.isCompleted) ready.complete();
      },
      onLoadStop: (c, url) {
        final l = _loaded;
        if (l != null && !l.isCompleted) l.complete();
      },
      onReceivedError: (c, req, err) {
        if (req.isForMainFrame != true) return;
        final l = _loaded;
        if (l != null && !l.isCompleted) l.completeError(SiteError(err.description));
      },
    );
    await _view!.run();
    await ready.future.timeout(const Duration(seconds: 20));
  }

  Future<String> load(String url) async {
    _loaded = Completer();
    await _web!.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
    await _loaded!.future.timeout(const Duration(seconds: 40), onTimeout: () => throw SiteError.timeout);
    return html();
  }

  Future<String> html() async {
    final r = await _web!.evaluateJavascript(source: 'document.documentElement.outerHTML');
    return r is String ? r : '';
  }
}
