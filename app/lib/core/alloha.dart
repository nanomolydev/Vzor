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

  /// Stream links (height → master playlist mirrors) for one episode and dub, from the player itself.
  static Future<Map<int, List<String>>> resolve(String embed, Episode ep, Dub dub, {bool fresh = false}) async {
    final url = Uri.parse(embed).replace(queryParameters: {
      ...Uri.parse(embed).queryParameters,
      if (dub.key != null && dub.key!.isNotEmpty) 'translation': dub.key!,
      if (!ep.isMovie) 'season': '${ep.season}',
      if (!ep.isMovie) 'episode': ep.number,
    }).toString();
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

  /// The first mirror and browser name the stream server lets in (it answers 403 to some names
  /// from an address at times, so several are tried), with the headers to play it with.
  static Future<(String, Map<String, String>)> working(List<String> mirrors, String embed) async {
    final tried = <String>[];
    String? refusal;
    // The name the links were asked with first: ACDN gives links for the browser name that asked.
    for (final ua in [playerUa, ..._uas.where((u) => u != playerUa)]) {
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

  /// The browser name of the hidden player, always a whole one. It took the site's, which turns
  /// into the bare name of the macOS web view after the site's first load in a web view (no
  /// "Safari" in it): ACDN then gave links for that name and refused them, even to its own player.
  /// So ACDN played for a while after each start of the app and then stopped.
  static String get playerUa => Platform.isMacOS ? _uas.first : Net.ua;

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

  /// Opens the player in an iframe of a page on the site's address (it plays only framed there)
  /// and returns the body of its links request.
  static Future<String> _fromPlayer(String url) async {
    if (!SiteClient.hasWebView) throw SiteError.noStream;
    while (_busy != null) {
      await _busy;
    }
    final done = Completer<void>();
    _busy = done.future;
    final got = Completer<String>();
    // The player's own requests after its links: its first playlist request seems to be what makes
    // the links valid (closed right after the links came, every mirror answered 403, even from
    // elsewhere; when the player had a moment longer, they played).
    final seen = <String>[];
    final listAsked = Completer<void>();
    HeadlessInAppWebView? view;
    try {
      const hook = r'''
(function () {
  if (window.__vzorHook) return;
  window.__vzorHook = 1;
  function send(t) { try { window.flutter_inappwebview.callHandler('vzorAcdn', t); } catch (e) {} }
  function log(u, s) { try { window.flutter_inappwebview.callHandler('vzorAcdnLog', String(u).slice(0, 160), s); } catch (e) {} }
  var open = XMLHttpRequest.prototype.open, sendX = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function (m, u) { this.__vzorUrl = String(u); return open.apply(this, arguments); };
  XMLHttpRequest.prototype.send = function () {
    var x = this;
    if (x.__vzorUrl && x.__vzorUrl.indexOf('/bnsi/') >= 0) {
      x.addEventListener('load', function () { if (x.status === 200) send(x.responseText); });
    }
    x.addEventListener('loadend', function () { log(x.__vzorUrl, x.status); });
    return sendX.apply(this, arguments);
  };
  if (window.fetch) {
    var f = window.fetch;
    window.fetch = function (i) {
      var u = String((i && i.url) || i), p = f.apply(this, arguments);
      if (u.indexOf('/bnsi/') >= 0) p.then(function (r) { if (r.ok) r.clone().text().then(send); });
      p.then(function (r) { log(u, r.status); }, function () { log(u, 0); });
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
          c.addJavaScriptHandler(
            handlerName: 'vzorAcdnLog',
            callback: (args) {
              final u = args.isEmpty ? '' : '${args.first}';
              if (got.isCompleted && seen.length < 12) seen.add('${args.length > 1 ? args[1] : '?'} ${Uri.tryParse(u)?.host ?? ''}${Uri.tryParse(u)?.path ?? u}');
              if (got.isCompleted && u.contains('.m3u8') && !listAsked.isCompleted) listAsked.complete();
              return null;
            },
          );
          c.addJavaScriptHandler(
            handlerName: 'vzorAcdn',
            callback: (args) {
              final t = args.isEmpty ? null : args.first;
              if (t is String && t.contains('hlsSource') && !got.isCompleted) got.complete(t);
              return null;
            },
          );
        },
      );
      await view.run();
      final json = await got.future.timeout(const Duration(seconds: 25), onTimeout: () => throw SiteError.timeout);
      final waited = DateTime.now();
      await Future.any([listAsked.future, Future<void>.delayed(const Duration(seconds: 3))]);
      Diag.log('alloha', 'player-after', {'ms': Diag.ms(waited), 'list': listAsked.isCompleted, 'seen': seen});
      return json;
    } finally {
      try {
        await view?.dispose();
      } catch (_) {}
      _busy = null;
      done.complete();
    }
  }
}
