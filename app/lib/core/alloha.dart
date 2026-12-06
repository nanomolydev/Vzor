import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'diag.dart';
import 'models.dart';
import 'net.dart';
import 'site.dart';

/// ACDN (the site's "aloha" tab, an Alloha player). Its page lists every season, episode and
/// dub; the stream links come only from the player's own request, signed by its obfuscated script,
/// so they are taken from the player running in a hidden web view, the way the site embeds it.
class AllohaClient {
  /// Episodes and dubs from the player page: one plain request, no web view.
  static Future<List<Episode>> load(String embed) async {
    final page = await Net.html(embed);
    final m = RegExp(r"const fileList = JSON\.parse\('(.*?)'\);", dotAll: true).firstMatch(page);
    if (m == null) throw SiteError.noStream;
    final list = jsonDecode(m.group(1)!.replaceAll(r"\'", "'")) as Map;
    final all = list['all'];
    final eps = <Episode>[];
    if (list['type'] == 'movie' || list['type'] == 'anime') {
      // {"theatrical": {"t337": {"TS": {...}}}, "directors": {...}}
      final dubs = <Dub>[];
      if (all is Map) {
        for (final kind in ['theatrical', 'directors']) {
          final group = all[kind];
          if (group is! Map) continue;
          for (final byQuality in group.values.whereType<Map>()) {
            final e = byQuality.values.whereType<Map>().firstOrNull;
            if (e == null) continue;
            dubs.add(_dub(e, cut: kind == 'directors'));
          }
        }
      }
      if (dubs.isEmpty) throw SiteError.noStream;
      eps.add(Episode(season: 0, number: '1', title: '', sources: [
        EpisodeSource(provider: Provider.alloha, embed: embed, dubs: dubs),
      ]));
    } else if (all is Map) {
      // {"1": {"1": {"t34": {...}, "t85": {...}}}}
      for (final s in all.entries) {
        final season = int.tryParse('${s.key}');
        if (season == null || s.value is! Map) continue;
        for (final e in (s.value as Map).entries) {
          if (e.value is! Map) continue;
          final dubs = [for (final d in (e.value as Map).values.whereType<Map>()) _dub(d)];
          if (dubs.isEmpty) continue;
          eps.add(Episode(season: season, number: '${e.key}', title: '', sources: [
            EpisodeSource(provider: Provider.alloha, embed: embed, dubs: dubs),
          ]));
        }
      }
    }
    Diag.log('alloha', 'parsed', {'episodes': eps.length, 'movie': eps.firstOrNull?.isMovie});
    return eps;
  }

  static Dub _dub(Map e, {bool cut = false}) {
    final name = '${e['translation'] ?? 'Озвучка'}';
    final q = '${e['quality'] ?? ''}';
    return Dub(
      name: [name, if (q.isNotEmpty) q, if (cut) 'режиссёрская'].join(' · '),
      variants: const [],
      key: '${e['id_translation'] ?? ''}',
    );
  }

  static final _cache = <String, (DateTime, Map<int, List<String>>)>{};

  /// ACDN's own player for one episode and dub.
  static String playerUrl(String embed, Episode ep, Dub dub) => Uri.parse(embed).replace(queryParameters: {
        ...Uri.parse(embed).queryParameters,
        if (dub.key != null && dub.key!.isNotEmpty) 'translation': dub.key!,
        if (!ep.isMovie) 'season': '${ep.season}',
        if (!ep.isMovie) 'episode': ep.number,
      }).toString();

  /// Stream links (height → master playlist mirrors) for one episode and dub, from the player itself.
  static Future<Map<int, List<String>>> resolve(String embed, Episode ep, Dub dub, {bool fresh = false}) async {
    final url = playerUrl(embed, ep, dub);
    final hit = _cache[url];
    if (!fresh && hit != null && DateTime.now().difference(hit.$1) < const Duration(minutes: 2)) return hit.$2;
    final started = DateTime.now();
    final json = await _fromPlayer(url);
    final data = jsonDecode(json) as Map;
    final sources = (data['hlsSource'] as List? ?? const []).whereType<Map>().toList();
    if (sources.isEmpty) throw SiteError.noStream;
    // Series list every dub of the episode ("(Russian) LostFilm"); a film lists its audio versions.
    // The picked dub by name, else Russian, else the first.
    final dubName = dub.name.split(' · ').first.toLowerCase();
    final pick = sources.where((s) => '${s['label']}'.toLowerCase().contains(dubName)).firstOrNull ??
        sources.firstWhere((s) => RegExp('russian|рус', caseSensitive: false).hasMatch('${s['label']}'),
            orElse: () => sources.first);
    final out = <int, List<String>>{};
    final q = pick['quality'];
    if (q is Map) {
      for (final e in q.entries) {
        final h = int.tryParse('${e.key}');
        // "first or second": two mirrors of the same stream.
        final links = '${e.value}'.split(' or ').map((x) => x.trim()).where((x) => x.startsWith('http')).toList();
        if (h != null && links.isNotEmpty) out[h] = links;
      }
    }
    skipRanges = _ranges('${data['skipTime'] ?? ''}');
    if (out.isEmpty) throw SiteError.noStream;
    final asked = Uri.parse(url).queryParameters;
    Diag.log('alloha', 'resolved', {
      'heights': out.keys.toList(),
      'ms': Diag.ms(started),
      'ads': data['hasEmbeddedAds'],
      'asked': {for (final k in ['season', 'episode', 'translation']) k: asked[k]},
      'labels': [for (final s in sources) '${s['label']}'],
      'picked': '${pick['label']}',
      'skip': '${data['skipTime']}',
      'path': Uri.parse(out.values.first.first).pathSegments.firstOrNull,
      'url': url,
    });
    _cache[url] = (DateTime.now(), out);
    return out;
  }

  /// The "skip intro" marks of the last resolved video, in seconds ("0-40,274-305"): opening titles,
  /// recaps, end credits. Not ads: those it only flags (hasEmbeddedAds).
  static List<(int, int)> skipRanges = const [];

  static List<(int, int)> _ranges(String s) => [
        for (final m in RegExp(r'(\d+)-(\d+)').allMatches(s))
          if (int.parse(m.group(2)!) > int.parse(m.group(1)!)) (int.parse(m.group(1)!), int.parse(m.group(2)!))
      ];

  /// The first mirror the stream server accepts, with the headers to play it with.
  ///
  /// First checks whether the WebView-fetched playlist from the most-recent resolve() covers one
  /// of the mirrors: that fetch ran in the same session as the ACDN iframe (same TLS fingerprint,
  /// same cookies) so it succeeds where a plain Dart request may get 403.  Falls back to a Dart
  /// HTTP check when no prefetched result is available (e.g. Mac simulator, no WebView).
  static Future<(String, Map<String, String>)> working(List<String> mirrors, String embed) async {
    // Consume the prefetched playlists from the most-recent _fromPlayer call (WebView context).
    final pf = _lastPrefetched;
    _lastPrefetched = {};
    for (final m in mirrors) {
      if (pf.containsKey(m)) {
        Diag.log('alloha', 'mirror-wv', {'host': Uri.parse(m).host});
        return (m, headers(embed));
      }
    }
    // Fallback: Dart HTTP (works when there is no session/fingerprint restriction, e.g. no VPN).
    final tried = <String>[];
    String? refusal;
    // Only the name the links were asked with: ACDN binds them to it, and every refused request
    // counts against the address.
    for (final ua in [playerUa]) {
      // Copies of the same playlist are independent; check them together to avoid serial waits.
      final checks = await Future.wait([
        for (final m in mirrors)
          Net.get(m, headers: headers(embed, ua: ua), timeout: const Duration(seconds: 5)).then(
            (r) => (url: m, headers: headers(embed, ua: ua), status: r.status, body: r.body),
            onError: (_) => (url: m, headers: headers(embed, ua: ua), status: 0, body: ''),
          ),
      ]);
      for (final c in checks) {
        tried.add(c.status == 0 ? 'x' : '${c.status}');
        if (c.status != 200 && c.body.isNotEmpty) refusal ??= c.body.length > 400 ? c.body.substring(0, 400) : c.body;
        if (c.status == 200 && c.body.contains('#EXTM3U')) {
          Diag.log('alloha', 'mirror', {'tried': tried, 'host': Uri.parse(c.url).host, 'ua': ua.substring(0, 30)});
          return (c.url, c.headers);
        }
      }
    }
    Diag.log('alloha', 'mirror-failed', {
      'tried': tried,
      'hosts': [for (final m in mirrors) Uri.parse(m).host],
      // What the server says with its refusal (the why of a 403: address, token, country).
      'said': refusal,
      // The link refused (short-lived): tried by hand from elsewhere it tells an address ban from a bad link.
      'url': mirrors.firstOrNull,
    });
    // 403 from every mirror and browser name: the server refuses this address (a VPN, as a rule).
    throw tried.every((t) => t == '403') ? SiteError.refused : SiteError.noStream;
  }

  /// The browser name ACDN sees, the same for the hidden player that asks for the links and for
  /// the requests that play them: ACDN binds its links to the name that asked.
  static String get playerUa => Platform.isMacOS ? _macUa : Net.ua;

  /// A whole Safari name on a Mac, fixed. ACDN refuses an address and browser name for a while
  /// after it was read faster than a film plays; that is prevented by reading it gently (see
  /// MediaProxy.wrap), not by changing the name.
  static const _macUa =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.5 Safari/605.1.15';

  static const _uas = [
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15',
    'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1',
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/140.0.0.0 Safari/537.36',
  ];

  /// A whole browser name: the stream servers answer 403 to the bare one macOS web views send
  /// ("…AppleWebKit/605.1.15 (KHTML, like Gecko)" with no "Safari" at the end).
  /// Headers the stream servers want: the player's origin (403 without it), as its own requests carry.
  static Map<String, String> headers(String embed, {String? ua}) {
    final u = Uri.parse(embed);
    final origin = '${u.scheme}://${u.host}';
    return {'User-Agent': ua ?? _uas.first, 'Origin': origin, 'Referer': '$origin/'};
  }

  static Future<void>? _busy;

  /// Playlists fetched via the WebView for the most-recent resolve() call, consumed by working().
  /// Map from mirror URL to m3u8 body.
  static Map<String, String> _lastPrefetched = {};

  /// Live WebView kept open after resolve() so MediaProxy can route ACDN playlist requests
  /// through it (same network path/cookies as the player iframe, avoids Dart-vs-WKWebView
  /// routing differences that cause 403 on some setups).
  static HeadlessInAppWebView? _liveView;
  static InAppWebViewController? _liveController;

  /// Fetches an HLS playlist URL through the live WebView (if one is open), so the request
  /// travels the same network path as the ACDN iframe rather than through Dart's HttpClient.
  /// Returns the m3u8 text, or null if the WebView is gone or the fetch failed.
  static Future<String?> fetchPlaylistViaWebView(String url) async {
    final c = _liveController;
    if (c == null) return null;
    try {
      final res = await c.callAsyncJavaScript(
        functionBody: 'const r = await fetch(url); return r.ok ? await r.text() : null;',
        arguments: {'url': url},
      ).timeout(const Duration(seconds: 8));
      final text = res?.value;
      Diag.log('alloha', 'wv-fetch', {'host': Uri.parse(url).host, 'ok': text is String && text.contains('#EXTM3U')});
      return text is String && text.contains('#EXTM3U') ? text : null;
    } catch (e) {
      Diag.log('alloha', 'wv-fetch-err', {'host': Uri.parse(url).host, 'error': '$e'});
      return null;
    }
  }

  /// Disposes the live WebView (called when ACDN is no longer playing or the player closes).
  static Future<void> closeWebView() async {
    final v = _liveView;
    _liveView = null;
    _liveController = null;
    if (v != null) {
      try { await v.dispose(); } catch (_) {}
    }
  }

  /// Opens the player in an iframe of a page on the site's address (it plays only framed there),
  /// returns the body of its links request and keeps the WebView alive for MediaProxy to use.
  static Future<String> _fromPlayer(String url) async {
    if (!SiteClient.hasWebView) throw SiteError.noStream;
    // Close any previously-open live view before creating a new one.
    await closeWebView();
    while (_busy != null) {
      await _busy;
    }
    final done = Completer<void>();
    _busy = done.future;
    final gotJson = Completer<String>();
    final plMap = <String, String>{}; // mirrorUrl -> m3u8Body, filled as fetches complete
    final gotPl = Completer<Map<String, String>>();
    InAppWebViewController? capturedController;
    HeadlessInAppWebView? view;
    try {
      // After intercepting the /bnsi/ response, also fetch every mirror URL from this frame so
      // the prefetched playlists arrive via the same network path and credentials as the player.
      const hook = r'''
(function () {
  if (window.__vzorHook) return;
  window.__vzorHook = 1;
  function send(t) { try { window.flutter_inappwebview.callHandler('vzorAcdn', t); } catch (e) {} }
  function sendPl(u, b) { try { window.flutter_inappwebview.callHandler('vzorAcdnPl', u, b); } catch (e) {} }
  var open = XMLHttpRequest.prototype.open, sendX = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function (m, u) { this.__vzorUrl = String(u); return open.apply(this, arguments); };
  XMLHttpRequest.prototype.send = function () {
    var x = this;
    if (x.__vzorUrl && x.__vzorUrl.indexOf('/bnsi/') >= 0) {
      x.addEventListener('load', function () {
        if (x.status !== 200) return;
        send(x.responseText);
        try {
          var d = JSON.parse(x.responseText), sources = d.hlsSource || [];
          var urls = [];
          for (var si = 0; si < sources.length; si++) {
            var q = sources[si].quality || {};
            Object.values(q).forEach(function(v) {
              String(v).split(' or ').forEach(function(mu) {
                mu = mu.trim();
                if (mu.startsWith('http')) urls.push(mu);
              });
            });
          }
          if (!urls.length) { sendPl('', ''); return; }
          var pending = urls.length;
          function done() { if (--pending === 0) sendPl('__done__', ''); }
          urls.forEach(function(mu) {
            fetch(mu).then(function(r) {
              if (r.ok) r.text().then(function(t) { sendPl(mu, t); done(); }).catch(done);
              else { sendPl('__err_' + r.status, ''); done(); }
            }).catch(function(e) { sendPl('__exc_' + String(e).substring(0, 60), ''); done(); });
          });
        } catch(e) { sendPl('', ''); }
      });
    }
    return sendX.apply(this, arguments);
  };
  if (window.fetch) {
    var f = window.fetch;
    window.fetch = function (i) {
      var u = String((i && i.url) || i), p = f.apply(this, arguments);
      if (u.indexOf('/bnsi/') >= 0) p.then(function (r) { if (r.ok) r.clone().text().then(send); });
      return p;
    };
  }
})();
''';
      view = HeadlessInAppWebView(
        initialData: InAppWebViewInitialData(
          data: '<!doctype html><html><body style="margin:0;background:#000">'
              '<iframe src="${const HtmlEscape().convert(url)}" style="border:0;width:960px;height:540px" '
              'allow="autoplay; fullscreen"></iframe></body></html>',
          baseUrl: WebUri('${SiteClient.base}/'),
          mimeType: 'text/html',
          encoding: 'utf-8',
        ),
        initialUserScripts: UnmodifiableListView([
          UserScript(source: hook, injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START, forMainFrameOnly: false),
        ]),
        initialSettings: InAppWebViewSettings(
          mediaPlaybackRequiresUserGesture: true,
          userAgent: playerUa,
        ),
        onWebViewCreated: (c) {
          capturedController = c;
          c.addJavaScriptHandler(
            handlerName: 'vzorAcdn',
            callback: (args) {
              final t = args.isEmpty ? null : args.first;
              if (t is String && t.contains('hlsSource') && !gotJson.isCompleted) gotJson.complete(t);
              return null;
            },
          );
          c.addJavaScriptHandler(
            handlerName: 'vzorAcdnPl',
            callback: (args) {
              final u = args.length > 0 ? '${args[0]}' : '';
              final b = args.length > 1 ? '${args[1]}' : '';
              if (u.startsWith('__')) {
                Diag.log('alloha', 'prefetch-err', {'msg': u.length > 60 ? u.substring(0, 60) : u});
                // __done__ with no successes yet: nothing fetched
                if (u == '__done__' && !gotPl.isCompleted) gotPl.complete(plMap);
              } else if (u.isEmpty) {
                if (!gotPl.isCompleted) gotPl.complete(plMap);
              } else if (b.contains('#EXTM3U')) {
                plMap[u] = b;
                // Complete on first success so _fromPlayer doesn't wait for all mirrors.
                // Remaining fetches keep adding to plMap through the live WebView handler.
                if (!gotPl.isCompleted) gotPl.complete(plMap);
              }
              return null;
            },
          );
        },
      );
      await view.run();
      final json = await gotJson.future.timeout(const Duration(seconds: 25), onTimeout: () => throw SiteError.timeout);
      // plMap fills up gradually; wait only for the first success (or 4s timeout).
      // The live WebView handler keeps adding mirrors to plMap after _fromPlayer returns.
      try {
        _lastPrefetched = await gotPl.future.timeout(const Duration(seconds: 4));
      } catch (_) {
        _lastPrefetched = plMap;
      }
      Diag.log('alloha', 'prefetch', {'count': _lastPrefetched.length});
      // Keep the WebView alive: MediaProxy will use it to fetch ACDN playlists via the same
      // network path (avoids 403 when Dart's HttpClient takes a different route than WKWebView).
      _liveView = view;
      _liveController = capturedController;
      view = null; // don't dispose in finally
      return json;
    } finally {
      // Dispose only if we didn't save it (error before the save above).
      try { await view?.dispose(); } catch (_) {}
      _busy = null;
      done.complete();
    }
  }
}
