import 'dart:async';
import 'dart:convert';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'detail_cache.dart';
import 'diag.dart';
import 'linux_web.dart';
import 'models.dart';
import 'net.dart';
import 'site_relay.dart';
import 'parser.dart';
import 'posters.dart';
import 'tizen.dart';
import 'tizen_tabs.dart';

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
  /// pages go through vzor-web ([LinuxWeb]). Samsung TVs have them too, but only on the screen
  /// ([TizenTabs]).
  static bool get hasWebView => !kIsWeb && (Tizen.on || !Platform.isLinux);

  /// A web view with no place on the screen (ACDN lives in one).
  static bool get hasHiddenWebView => hasWebView && !Tizen.on;

  /// The site sorts by a cookie, and a Samsung TV's web view lets the app set none.
  static bool get canSort => hasWebView && !Tizen.on;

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
  static final _poolSize = Tizen.on ? 2 : 3;

  /// Loads of the title a person has just opened: they go before the home screen's rows and
  /// covers. In one line with those a title waited for up to 15 of them, half a minute on a weak
  /// TV box (27.12).
  final _urgentWaiters = Queue<Completer<_Loader>>();
  int _urgent = 0;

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
        // The site's counters: Yandex Metrica with Webvisor records every change of the page and
        // kept the hidden tabs busy (a weak TV box felt it everywhere). Nothing here needs them; the
        // Cloudflare check is on challenges.cloudflare.com and stays. One rule each: WebKit's
        // filters take no "a|b".
        for (final host in const [
          r'mc\.yandex\.',
          r'mc\.webvisor\.',
          r'counter\.yadro\.ru',
          r'static\.cloudflareinsights\.com',
          r'googletagmanager\.com',
          r'google-analytics\.com',
        ])
          ContentBlocker(
            trigger: ContentBlockerTrigger(urlFilter: '^https?://[^/]*$host'),
            action: ContentBlockerAction(type: ContentBlockerActionType.BLOCK),
          ),
      ];

  Future<_Loader> _acquire({bool urgent = false}) async {
    if (_idle.isNotEmpty) return _idle.removeLast();
    // One tab more for an opened title when the others are all busy.
    if (_created < _poolSize + (urgent ? 1 : 0)) {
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
    (urgent ? _urgentWaiters : _waiters).add(c);
    return c.future;
  }

  void _release(_Loader l) {
    if (_urgentWaiters.isNotEmpty) {
      _urgentWaiters.removeFirst().complete(l);
    } else if (_waiters.isNotEmpty) {
      _waiters.removeFirst().complete(l);
    } else {
      _idle.add(l);
    }
  }

  Future<String> _viaWebView(String url, {bool quiet = false, bool urgent = false}) async {
    final l = await _acquire(urgent: urgent);
    try {
      var page = await l.load(url);
      // Cloudflare usually lets a real browser through by itself after a few seconds; a weak TV
      // box behind a VPN can take far longer, and the window asked for it again and again (18.12).
      for (var i = 0; i < 25 && SiteParser.isChallenge(page); i++) {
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
      unawaited(l.rest().whenComplete(() => _release(l)));
    }
  }

  Future<void> _updateCookies() async {
    try {
      final cookies = await CookieManager.instance().getCookies(url: WebUri('$base/'));
      cookieHeader = cookies.map((c) => '${c.name}=${c.value}').join('; ');
    } catch (_) {}
  }

  /// Any page through the web views, as a browser opens it (for other sites than kinogo: music).
  /// [quiet]: a "not a robot" check fails it (the check's window waits for kinogo's own page).
  Future<String> fetch(String url, {bool quiet = true}) => _viaWebView(url, quiet: quiet);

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
  /// showing up. [urgent]: a title opened by hand, before everything else.
  Future<PageData> page(String url, {Duration maxAge = const Duration(minutes: 15), bool quiet = false, bool urgent = false}) async {
    final hit = _cache[url];
    if (hit != null && DateTime.now().difference(hit.$1) < maxAge) return hit.$2;
    // While a sorted section loads, its cookie would sort this page too.
    // A title's own page has nothing to sort.
    while (_sorting != null && !urgent) {
      await _sorting;
    }
    // Covers and the like wait until the opened title has come (not for ever).
    for (var i = 0; i < 60 && quiet && !urgent && _urgent > 0; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    // The page may have come meanwhile (the opened title was this very one).
    final now = _cache[url];
    if (now != null && DateTime.now().difference(now.$1) < maxAge) return now.$2;
    _running++;
    if (urgent) _urgent++;
    try {
      return await _load(url, url, quiet: quiet, urgent: urgent);
    } finally {
      if (urgent) _urgent--;
      if (--_running == 0) {
        for (final c in _drained) {
          c.complete();
        }
        _drained.clear();
      }
    }
  }

  /// Page loads running now, and a sorted load waiting for them to end.
  int _running = 0;
  final _drained = <Completer<void>>[];
  Future<void>? _sorting;

  Future<PageData> _load(String url, String key, {bool quiet = false, bool urgent = false}) async {
    final started = DateTime.now();
    // Straight or through the relay: decided before the first page (and its web views).
    await SiteRelay.shared.ready();
    // A page taking long may mean the network changed under it: checked again meanwhile.
    final slow = Timer(const Duration(seconds: 8), SiteRelay.shared.recheck);
    try {
      Future<String> get() => hasWebView ? _viaWebView(url, quiet: quiet, urgent: urgent) : _viaLinux(url, quiet: quiet);
      final turn = SiteRelay.shared.turns;
      String text;
      try {
        text = await get();
      } catch (e) {
        // Failed because the way was wrong: once more the other way, instead of an error.
        if (identical(e, SiteError.challenge) || !await SiteRelay.shared.turnedSince(turn)) rethrow;
        Diag.log('site', 'page-again', {'path': Uri.parse(url).path, 'error': '$e'});
        text = await get();
      }
      final data = SiteParser.parse(text, url);
      Diag.log('site', 'page', {'path': Uri.parse(url).path, 'cards': data.cards.length, if (urgent) 'urgent': true, 'ms': Diag.ms(started)});
      // An empty page (the site under load, a page cut short) is not kept: it stood for 15 min.
      if (data.cards.isNotEmpty || data.detail != null) _cache[key] = (DateTime.now(), data);
      return data;
    } catch (e) {
      Diag.log('site', 'page-failed', {'path': Uri.parse(url).path, 'error': '$e', 'ms': Diag.ms(started)});
      SiteRelay.shared.recheck();
      if (SiteRelay.shared.webViewTooOld) throw SiteError.oldWebView;
      rethrow;
    } finally {
      slow.cancel();
    }
  }

  Future<PageData> home() => page('$base/');

  /// A section's page [n] in [sort] order. The rating orders leave out titles fewer than a
  /// thousand rated on KinoPoisk ([SectionPages] reads on when that leaves little).
  Future<PageData> category(String path, int n, {SiteSort sort = SiteSort.date}) async {
    final url = '$base$path${n > 1 ? 'page/$n/' : ''}';
    if (sort == SiteSort.date || !canSort) return page(url);
    final r = await _sorted(url, sort);
    if (!sort.byRating) return r;
    return PageData(cards: [for (final c in r.cards) if (c.kpVotes >= 1000) c], carousel: const [], next: r.next);
  }

  /// The site sorts by an "efs" cookie (its sort menu sets it), and on every page while it's set:
  /// so it's set only for this load, with no other page loading meanwhile.
  Future<PageData> _sorted(String url, SiteSort sort) async {
    final key = '$url#${sort.id}';
    final hit = _cache[key];
    if (hit != null && DateTime.now().difference(hit.$1) < const Duration(minutes: 15)) return hit.$2;
    while (_sorting != null) {
      await _sorting;
    }
    final mine = Completer<void>();
    _sorting = mine.future;
    final cookies = CookieManager.instance();
    try {
      while (_running > 0) {
        final c = Completer<void>();
        _drained.add(c);
        await c.future;
      }
      final value = base64.encode(utf8.encode(jsonEncode({'page': 'cat1', 'sort': sort.id, 'filter': {}})));
      await cookies.setCookie(url: WebUri('$base/'), name: 'efs', value: value, path: '/');
      final data = await _load(url, key);
      Diag.log('site', 'sorted', {'path': Uri.parse(url).path, 'sort': sort.id});
      return data;
    } finally {
      try {
        await cookies.deleteCookie(url: WebUri('$base/'), name: 'efs', path: '/');
      } catch (_) {}
      _sorting = null;
      mine.complete();
    }
  }

  Future<PageData> search(String query, int n) => page(
      '$base/index.php?do=search&subaction=search&search_start=$n&full_search=0&result_from=${(n - 1) * 10 + 1}&story=${Uri.encodeQueryComponent(query)}');

  Future<MediaDetail> detail(String url, {bool quiet = false, bool urgent = false}) async {
    final d = (await page(url, quiet: quiet, urgent: urgent)).detail;
    if (d == null) throw SiteError.blocked;
    Posters.remember(d.thumbPoster, d.poster);
    DetailCache.put(url, d);
    return d;
  }
}

/// One hidden browser tab.
class _Loader {
  HeadlessInAppWebView? _view;
  InAppWebViewController? _web;

  /// A script's answer. A TV's view with no page yet may never give one.
  Future<dynamic> _js(String source) {
    final r = _web!.evaluateJavascript(source: source);
    return Tizen.on ? r.timeout(const Duration(seconds: 6)) : r;
  }
  Completer<void>? _loaded;
  String? userAgent;

  Future<void> start() async {
    final ready = Completer<void>();
    if (Tizen.on) {
      TizenTabs.open(
        onCreated: (c) async {
          _web = c;
          if (!ready.isCompleted) ready.complete();
          try {
            final ua = await InAppWebViewController.getDefaultUserAgent();
            if (ua.isNotEmpty) userAgent = SiteClient.shared.userAgent = ua;
          } catch (_) {}
        },
        onLoadStop: _stopped,
        onError: _failed,
      );
      return ready.future.timeout(const Duration(seconds: 20));
    }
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
      onLoadStop: _stopped,
      onReceivedError: _failed,
    );
    await _view!.run();
    await ready.future.timeout(const Duration(seconds: 20));
  }

  void _stopped(InAppWebViewController c, WebUri? url) {
    // The end of the page before (a tab is reused at once) is not the end of this one: it
    // gave the last page's text for a film's page ("no video for this film").
    final was = _before, now = url?.toString();
    if (was != null && now != null && _sameUrl(now, was) && !_sameUrl(now, _asked ?? '')) return;
    final l = _loaded;
    if (l != null && !l.isCompleted) l.complete();
  }

  void _failed(InAppWebViewController c, WebResourceRequest req, WebResourceError err) {
    if (req.isForMainFrame != true) return;
    // A load called off by the next one (-999): the next one goes on.
    if (err.type == WebResourceErrorType.CANCELLED || err.description.contains('-999')) return;
    final l = _loaded;
    if (l != null && !l.isCompleted) l.completeError(SiteError(err.description));
  }

  String? _asked, _before;

  /// A small page of the site the tab rests on (Samsung TVs). From it a page's text is asked for
  /// alone: opened whole, each page ran its scripts and ads inside the app (the TV's browser lives
  /// in the app's own process) and held all four cores for 10 s on the home screen (01.01.2027).
  static const _rest = '${SiteClient.base}/robots.txt';
  bool _resting = false;
  int _texts = 0;

  Future<String> load(String url) async {
    if (!Tizen.on) return _open(url);
    if (url.startsWith('${SiteClient.base}/')) {
      try {
        await rest();
        final page = _resting ? await _text(url) : null;
        if (page != null) return page;
      } catch (e) {
        Diag.log('site', 'text-failed', {'path': Uri.parse(url).path, 'error': '$e'});
      }
    }
    _resting = false;
    return _open(url);
  }

  /// After a page opened whole the tab goes back to the small one: nothing runs on behind the app.
  Future<void> rest() async {
    if (!Tizen.on || _resting) return;
    try {
      // A check here passes by itself or not at all; the page asked for, opened whole, shows it.
      _resting = !SiteParser.isChallenge(await _open(_rest));
    } catch (_) {}
  }

  /// The text of the site's page [url], asked for by the tab itself, with its cookies; null when the
  /// site answers with anything but the page (a "not a robot" check: that one has to be opened).
  Future<String?> _text(String url) async {
    final n = ++_texts;
    await _js('window.__vzorText = null;'
        'fetch(${jsonEncode(url)}, {credentials: "include"})'
        '.then(function (r) { return r.text().then(function (t) { window.__vzorText = {n: $n, ok: r.ok, t: t}; }); })'
        '.catch(function (e) { window.__vzorText = {n: $n, ok: false, t: ""}; }); 0');
    final until = DateTime.now().add(const Duration(seconds: 20));
    while (DateTime.now().isBefore(until)) {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final r = await _js('(function () { var v = window.__vzorText; if (!v || v.n !== $n) return "";'
          ' window.__vzorText = null; return (v.ok ? "+" : "-") + v.t; })()');
      if (r is! String || r.isEmpty) continue;
      final page = r.substring(1);
      return r[0] == '+' && page.isNotEmpty && !SiteParser.isChallenge(page) ? page : null;
    }
    return null;
  }

  /// Opens [url] in the tab, as a browser does.
  Future<String> _open(String url) async {
    _before = _asked;
    _asked = url;
    // A TV's view answers no script before its first page: each one was 6 s waited for nothing.
    final mute = Tizen.on && _before == null;
    // Marked: two searches differ only in the query, and the one before was taken for this one.
    try {
      if (!mute) await _js('window.__vzorOld = 1');
    } catch (_) {}
    _loaded = Completer();
    var loaded = _loaded!;
    var turn = SiteRelay.shared.turns;
    await _web!.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
    // The page's text is all that is read: once it is in (the document is no longer "loading"),
    // it is taken without waiting for the rest. A slow picture or player inside the page held
    // "load finished" back past 40 s while the page itself was long there.
    var until = DateTime.now().add(const Duration(seconds: 40));
    var ready = false;
    while (!loaded.isCompleted && !ready) {
      if (DateTime.now().isAfter(until)) throw SiteError.timeout;
      // The way to the site changed (straight or the relay): this load would hang to its end.
      if (SiteRelay.shared.turns != turn) {
        turn = SiteRelay.shared.turns;
        until = DateTime.now().add(const Duration(seconds: 40));
        await _web!.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
      }
      await Future.any([loaded.future.catchError((_) {}), Future.delayed(const Duration(milliseconds: 200))]);
      if (loaded.isCompleted) {
        await loaded.future; // a failed load throws here
        if (!await _old()) break;
        loaded = _loaded = Completer();
        continue;
      }
      if (mute) continue; // its end is told by the view
      try {
        final state = await _js('(window.__vzorOld ? "loading" : document.readyState) + "|" + location.href');
        final parts = '$state'.split('|');
        ready = parts.first != 'loading' && parts.length > 1 && parts[1] != 'about:blank' && _sameUrl(parts[1], url);
      } catch (_) {}
    }
    await loaded.future.timeout(Duration.zero, onTimeout: () {});
    return html();
  }

  /// The view still holds the page before the one asked for.
  Future<bool> _old() async {
    try {
      return await _js('window.__vzorOld ? "old" : "new"') == 'old';
    } catch (_) {
      return false;
    }
  }

  /// The address the view shows is the one asked for (not still the page before).
  static bool _sameUrl(String now, String asked) {
    String norm(String u) => u.replaceFirst(RegExp(r'#.*$'), '').replaceFirst(RegExp(r'/$'), '');
    return norm(now) == norm(asked) || Uri.tryParse(now)?.path == Uri.tryParse(asked)?.path;
  }

  Future<String> html() async {
    final r = await _js('document.documentElement.outerHTML');
    return r is String ? r : '';
  }
}

/// A section's pages for a grid, in one order: reads the site's pages on until there are a few
/// titles to show (the rating orders drop the barely rated ones).
class SectionPages {
  SectionPages(this.path, this.sort);
  final String path;
  final SiteSort sort;
  int _site = 1;
  bool _more = true;

  Future<PageData> load(int n) async {
    if (n == 1) {
      _site = 1;
      _more = true;
    }
    final out = <MediaItem>[];
    for (var i = 0; i < 4 && _more && out.length < 6; i++) {
      final r = await SiteClient.shared.category(path, _site++, sort: sort);
      _more = r.next;
      out.addAll(r.cards);
    }
    return PageData(cards: out, carousel: const [], next: _more);
  }
}
