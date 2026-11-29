import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'diag.dart';
import 'models.dart';
import 'net.dart';
import 'parser.dart';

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

  /// Web views exist on all targets except Linux; there pages are fetched directly.
  static bool get hasWebView => !kIsWeb && !Platform.isLinux;

  final verification = ValueNotifier<Verification?>(null);
  String userAgent = Platform.isAndroid || Platform.isIOS
      ? Net.ua
      : 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15';
  String cookieHeader = '';

  final _cache = <String, (DateTime, PageData)>{};
  final _queue = Queue<Completer<void>>();
  HeadlessInAppWebView? _headless;
  InAppWebViewController? _web;
  Completer<void>? _ready;
  Completer<void>? _loaded;
  int _busy = 0;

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

  Future<void> _start() async {
    if (_ready != null) return _ready!.future;
    _ready = Completer();
    _headless = HeadlessInAppWebView(
      initialSettings: InAppWebViewSettings(
        contentBlockers: Platform.isWindows ? null : blockers,
        mediaPlaybackRequiresUserGesture: true,
      ),
      onWebViewCreated: (c) async {
        _web = c;
        try {
          final ua = await c.evaluateJavascript(source: 'navigator.userAgent');
          if (ua is String && ua.isNotEmpty) userAgent = ua;
        } catch (_) {}
        if (!_ready!.isCompleted) _ready!.complete();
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
    await _headless!.run();
    return _ready!.future.timeout(const Duration(seconds: 20));
  }

  Future<T> _exclusive<T>(Future<T> Function() f) async {
    if (_busy > 0) {
      final c = Completer<void>();
      _queue.add(c);
      await c.future;
    }
    _busy++;
    try {
      return await f();
    } finally {
      _busy--;
      if (_queue.isNotEmpty) _queue.removeFirst().complete();
    }
  }

  Future<String> _viaWebView(String url) => _exclusive(() async {
        await _start();
        final web = _web!;
        _loaded = Completer();
        await web.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
        await _loaded!.future.timeout(const Duration(seconds: 40), onTimeout: () => throw SiteError.timeout);
        var page = await _html(web);
        // Cloudflare usually lets a real browser through by itself after a few seconds.
        for (var i = 0; i < 8 && SiteParser.isChallenge(page); i++) {
          await Future.delayed(const Duration(seconds: 1));
          page = await _html(web);
        }
        if (SiteParser.isChallenge(page)) {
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
      });

  Future<String> _html(InAppWebViewController web) async {
    final r = await web.evaluateJavascript(source: 'document.documentElement.outerHTML');
    return r is String ? r : '';
  }

  Future<void> _updateCookies() async {
    try {
      final cookies = await CookieManager.instance().getCookies(url: WebUri('$base/'));
      cookieHeader = cookies.map((c) => '${c.name}=${c.value}').join('; ');
    } catch (_) {}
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

  Future<PageData> page(String url, {Duration maxAge = const Duration(minutes: 15)}) async {
    final hit = _cache[url];
    if (hit != null && DateTime.now().difference(hit.$1) < maxAge) return hit.$2;
    final started = DateTime.now();
    try {
      final text = hasWebView ? await _viaWebView(url) : await _direct(url);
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

  Future<MediaDetail> detail(String url) async {
    final d = (await page(url)).detail;
    if (d == null) throw SiteError.blocked;
    return d;
  }
}
