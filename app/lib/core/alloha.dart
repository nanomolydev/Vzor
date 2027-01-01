import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'line_meter.dart';
import 'diag.dart';
import 'models.dart';
import 'net.dart';
import 'site.dart';
import 'streams.dart' show CollapsClient, HdvbClient;

/// ACDN (the site's "aloha" tab, an Alloha player). Its page lists every season, episode and
/// dub; the stream links come only from the player's own request, signed by its obfuscated script,
/// so they are taken from the player running in a hidden web view, the way the site embeds it.
class AllohaClient {
  /// Episodes and dubs from the player page: one plain request, no web view.
  static Future<List<Episode>> load(String embed) async {
    return parse(await Net.html(embed), embed);
  }

  /// An object's entries, or a list's by index (PHP writes an array counted from 0 as a list).
  static Iterable<MapEntry<Object?, Object?>> _numbered(Object? v) =>
      v is Map ? v.entries : v is List ? v.asMap().entries : const [];

  static FutureOr<List<Episode>> parse(String page, String embed) {
    final m = RegExp(r"const fileList = JSON\.parse\('(.*?)'\);", dotAll: true).firstMatch(page);
    if (m == null) {
      // Since 17.12 the site's ACDN tab may show another player (CCDN's old one, on datavex, or
      // the new one): played by what the page is, not by the tab's name.
      if (HdvbClient.isIt(page)) return HdvbClient.load(page, embed);
      if (page.contains('makePlayer(')) {
        Diag.log('alloha', 'is-ccdn', {});
        return CollapsClient.parse(page, embed);
      }
      throw SiteError.noStream;
    }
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
    } else {
      // {"1": {"1": {"t34": {...}, "t85": {...}}}}, and a season counted from episode 0 comes as a
      // list ([{...}, {...}]): the whole first season was left out (22.12, "Вся правда о медведях").
      for (final s in _numbered(all)) {
        final season = int.tryParse('${s.key}');
        if (season == null) continue;
        for (final e in _numbered(s.value)) {
          if (e.value is! Map) continue;
          final dubs = [for (final d in (e.value as Map).values.whereType<Map>()) _dub(d)];
          if (dubs.isEmpty) continue;
          eps.add(Episode(season: season, number: '${e.key}', title: '', sources: [
            EpisodeSource(provider: Provider.alloha, embed: embed, dubs: dubs),
          ]));
        }
      }
    }
    // Per season, how many episodes and from which to which (a missing one is seen at once).
    final bySeason = <int, List<int>>{};
    for (final e in eps) {
      bySeason.putIfAbsent(e.season, () => []).add(int.tryParse(e.number) ?? -1);
    }
    Diag.log('alloha', 'parsed', {
      'episodes': eps.length,
      'movie': eps.firstOrNull?.isMovie,
      'seasons': {for (final s in bySeason.entries) '${s.key}': '${s.value.length}: ${s.value.reduce(min)}-${s.value.reduce(max)}'},
    });
    return eps;
  }

  static Dub _dub(Map e, {bool cut = false}) {
    final name = '${e['translation'] ?? 'Озвучка'}';
    final q = '${e['quality'] ?? ''}';
    return Dub(
      name: [name, if (q.isNotEmpty) q, if (cut) 'режиссёрская'].join(' · '),
      variants: const [],
      key: '${e['id_translation'] ?? ''}',
      uhd: '${e['uhd'] ?? 0}' == '1' || e['uhd'] == true,
    );
  }

  static final _cache = <String, (DateTime, Map<int, List<String>>, List<String>, int, List<(int, int)>, String?)>{};

  /// The address the open session was made for, when, and its player's answer.
  static (String, DateTime, String)? _live;

  /// The last [resolve] took its links from the open session.
  static bool wasHeld = false;

  /// ACDN's own player for one episode and dub.
  static String playerUrl(String embed, Episode ep, Dub dub) => Uri.parse(embed).replace(queryParameters: {
        ...Uri.parse(embed).queryParameters,
        if (dub.key != null && dub.key!.isNotEmpty) 'translation': dub.key!,
        if (!ep.isMovie) 'season': '${ep.season}',
        if (!ep.isMovie) 'episode': ep.number,
      }).toString();

  /// Stream links (height → master playlist mirrors) for one episode and dub, from the player itself.
  static Future<Map<int, List<String>>> resolve(String embed, Episode ep, Dub dub, {bool fresh = false, bool held = false, String? saved}) async {
    final url = playerUrl(embed, ep, dub);
    // Several dubs of one stream share the address: each is kept under its own name.
    final kept = '$url|${dub.name}|${saved ?? ''}';
    final hit = _cache[kept];
    // [held]: another quality or dub of what plays now. Its page is still open and its answer
    // has the links of them all.
    final live = _live;
    wasHeld = held && _liveController != null && live != null && live.$1 == url &&
        DateTime.now().difference(live.$2) < const Duration(minutes: 40);
    if (!wasHeld && !fresh && hit != null && DateTime.now().difference(hit.$1) < const Duration(minutes: 2)) {
      heard = hit.$3;
      heardPick = hit.$4;
      skipRanges = hit.$5;
      track = hit.$6;
      return hit.$2;
    }
    final started = DateTime.now();
    final json = wasHeld ? live!.$3 : await _fromPlayer(url);
    if (!wasHeld) _live = (url, DateTime.now(), json);
    final data = jsonDecode(json) as Map;
    final sources = (data['hlsSource'] as List? ?? const []).whereType<Map>().toList();
    if (sources.isEmpty) throw SiteError.noStream;
    final pick = (saved == null ? null : named(sources, saved)) ?? pickSource(sources, dub.name);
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
    heard = [for (final s in sources) '${s['label'] ?? ''}'.trim()];
    heardPick = sources.indexOf(pick);
    skipRanges = _ranges('${data['skipTime'] ?? ''}');
    track = pick['audioId'] == null ? null : '${pick['audioId']}';
    if (out.isEmpty) throw SiteError.noStream;
    final asked = Uri.parse(url).queryParameters;
    Diag.log('alloha', 'resolved', {
      'heights': out.keys.toList(),
      'ms': Diag.ms(started),
      'held': wasHeld,
      'ads': data['hasEmbeddedAds'],
      'asked': {for (final k in ['season', 'episode', 'translation']) k: asked[k]},
      'labels': [for (final s in sources) '${s['label']}'],
      'picked': '${pick['label']}',
      'at': heardPick,
      'audio': [for (final s in sources) '${s['audioId']}'],
      'skip': '${data['skipTime']}',
      'path': Uri.parse(out.values.first.first).pathSegments.firstOrNull,
      'url': url,
    });
    _cache[kept] = (DateTime.now(), out, heard, heardPick, skipRanges, track);
    return out;
  }

  /// The "skip intro" marks of the last resolved video, in seconds ("0-40,274-305"): opening titles,
  /// recaps, end credits. Not ads: those it only flags (hasEmbeddedAds).
  static List<(int, int)> skipRanges = const [];

  /// The last stream's own dubs, as its player's menu lists them ("(Russian) Дубляж RUSCICO"),
  /// and which of them plays. The page's list may name one dub ("Ozz") for a stream that has
  /// several: the menu showed one name where the site's player offered them all (20.12).
  static List<String> heard = const [];
  static int heardPick = 0;

  /// The names of a stream's dubs for the menu. Two of one name are numbered: both were
  /// "(rus) Дубляж", and picking either played the first (27.12).
  static List<String> dubNames(List<String> labels) {
    final names = [for (final h in labels) h.trim().replaceFirst(RegExp(r'^\((Russian|Русский|rus)\)\s*', caseSensitive: false), '')];
    final seen = <String, int>{};
    return [
      for (final n in names)
        if (names.where((x) => x == n).length < 2) n else '$n (${seen[n] = (seen[n] ?? 0) + 1})',
    ];
  }

  /// The stream whose menu name is exactly [name].
  static Map? named(List<Map> sources, String name) {
    final i = dubNames([for (final s in sources) '${s['label'] ?? ''}']).indexOf(name);
    return i < 0 ? null : sources[i];
  }

  /// [asked]'s menu made the stream's own dubs (same translation key, picked by name), when the
  /// page named fewer; the picked one at [at], where the menu has it. Null: nothing to change.
  static List<Dub>? dubsHeard(List<Dub> page, int at) {
    final names = dubNames(heard);
    if (page.length != 1 || names.length < 2 || names.any((n) => n.isEmpty) || heardPick < 0) return null;
    final key = page[at].key;
    final out = [for (final n in names) Dub(name: n, variants: const [], key: key)];
    if (heardPick != at && at < out.length) {
      final t = out[at];
      out[at] = out[heardPick];
      out[heardPick] = t;
    }
    return out;
  }

  /// The stream of the dub asked for. Every answer lists all the dubs of the episode; the one asked
  /// for by its id is marked "default". The names differ from the page's ("AniLiberty" there,
  /// "(Russian) AniLibriaTV" here): by the name alone another dub played (22.12, Dream Cast).
  static Map pickSource(List<Map> sources, String name) {
    String bare(Map s) => '${s['label']}'.replaceFirst(RegExp(r'^\([^)]*\)\s*'), '').trim().toLowerCase();
    final exact = named(sources, name);
    if (exact != null) return exact;
    final want = name.split(' · ').first.trim().toLowerCase();
    return sources.where((s) => bare(s) == want || '${s['label']}'.toLowerCase() == want).firstOrNull ??
        sources.where((s) => '${s['default'] ?? 0}' == '1' || s['default'] == true).firstOrNull ??
        sources.where((s) => '${s['label']}'.toLowerCase().contains(want)).firstOrNull ??
        sources.where((s) => RegExp('russian|рус', caseSensitive: false).hasMatch('${s['label']}')).firstOrNull ??
        sources.first;
  }

  static List<(int, int)> _ranges(String s) => [
        for (final m in RegExp(r'(\d+)-(\d+)').allMatches(s))
          if (int.parse(m.group(2)!) > int.parse(m.group(1)!)) (int.parse(m.group(1)!), int.parse(m.group(2)!))
      ];

  /// The first mirror the stream server accepts, with the headers to play it with.
  ///
  /// Tries a single request through the live WebView first: same network path as the ACDN iframe
  /// so it succeeds where Dart's HttpClient may get 403.  Falls back to Dart HTTP (works fine
  /// without a VPN, or on Mac Simulator where there is no WebView).
  static Future<(String, Map<String, String>)> working(List<String> mirrors, String embed) async {
    // ACDN serves its links while its player says it is being watched: the session starts first
    // (its key comes back over the socket), then its player checks the copies one by one.
    if (_liveController != null && mirrors.isNotEmpty) {
      _report('playback_start');
      // The socket opens some 2.2 s after the links (22.12, measured): with a wait of 2 s the
      // links were asked for without the key and every copy answered 403, while the site played.
      final asked = DateTime.now();
      final c = _liveController;
      // No session offered with the links (ACDN closed the film for a while after something was
      // read too fast, 25.12): no key will come, the 12 s were waited for nothing.
      while (!_edge && _offered && identical(c, _liveController) && Diag.ms(asked) < 12000) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      Diag.log('alloha', 'key-wait', {'ms': Diag.ms(asked), 'key': _edge, 'offered': _offered});
      final tried = <String>[];
      for (final m in mirrors) {
        final r = await fetchViaPlayer(m);
        tried.add('${r?.status ?? 'x'}');
        if (r != null && r.status == 200 && utf8.decode(r.bytes, allowMalformed: true).contains('#EXTM3U')) {
          Diag.log('alloha', 'mirror-wv', {'tried': tried, 'host': Uri.parse(m).host, 'key': _edge});
          return (m, headers(embed));
        }
      }
      Diag.log('alloha', 'mirror-wv-failed', {'tried': tried, 'key': _edge});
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
    // 403 from every mirror and browser name: the server refuses this address (a VPN, as a rule);
    // with no session offered ACDN has closed the film for a while, no VPN needed for that.
    if (!tried.every((t) => t == '403')) throw SiteError.noStream;
    throw _offered ? SiteError.refused : SiteError.filmClosed;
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

  /// Live WebView kept open after resolve() so MediaProxy can route ACDN playlist requests
  /// through it (same network path/cookies as the player iframe, avoids Dart-vs-WKWebView
  /// routing differences that cause 403 on some setups).
  static HeadlessInAppWebView? _liveView;

  /// Whether the links came with the address of a session (pnr).
  static var _offered = true;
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

  static final _fetches = <int, Completer<({int status, String type, Uint8List bytes})>>{};
  static var _fetchId = 0;

  /// [url] fetched by ACDN's own player in the hidden WebView: ACDN answers a program (the app's
  /// HTTP, curl) for some 20 s and then refuses it, a browser it serves. Null when the WebView is
  /// gone or did not answer.
  static Future<({int status, String type, Uint8List bytes})?> fetchViaPlayer(String url, [_Pull? pull]) async {
    // Now and then one request hangs for some 12 s while the next ones take 1-2 s: when nothing of
    // the first has come in 4 s the same piece is asked for again. The one that begins to come is
    // kept and the other let go: on a slow line both came at half the speed, and neither in time.
    final p = pull ?? _Pull(url);
    final done = Completer<({int status, String type, Uint8List bytes})?>();
    var asked = 1, failed = 0;
    void got(({int status, String type, Uint8List bytes})? r) {
      if (done.isCompleted) return;
      if (r != null) return done.complete(r);
      if (++failed == asked) done.complete(null);
    }
    var moving = false;
    void moved(int id) {
      if (moving) return;
      moving = true;
      for (final other in p.ids.toList()) {
        if (other != id) _stopFetch(other, 0);
      }
    }
    final timer = Timer(const Duration(seconds: 4), () {
      if (done.isCompleted || moving || p.dropped) return;
      Diag.log('alloha', 'slow', {'file': Uri.parse(url).pathSegments.lastOrNull});
      asked++;
      _fetchOnce(url, p, moved).then(got);
    });
    _fetchOnce(url, p, moved).then(got);
    return done.future.whenComplete(timer.cancel);
  }

  /// [fetchViaPlayer] for the film's pieces. ACDN changes the session's key now and then and refuses
  /// the old one (403); the new one comes some 0.15 s after a report. Given to the player, a refusal
  /// had the film opened anew ("связь пропала", a flicker) with 20 s of it still in hand.
  static Future<({int status, String type, Uint8List bytes})?> fetchPiece(String url) {
    final c = _liveController;
    final p = _Pull(url);
    _pulls.add(p);
    return retried(() => fetchViaPlayer(url, p), _renewKey,
            live: () => !p.dropped && c != null && identical(c, _liveController),
            name: Uri.parse(url).pathSegments.lastOrNull)
        .whenComplete(() => _pulls.remove(p));
  }

  static final _pulls = <_Pull>{};

  /// How fast the pieces come (see [LineMeter]).
  static final meter = LineMeter();

  /// The line keeps up with the quality playing, with room to spare. A piece is 4 s of film.
  static bool get roomy {
    final r = meter.rate(), s = meter.piece;
    return r == null || s == null || r > s / 4 * 1.5;
  }

  /// Lets go of pieces no one waits for any more ([url], or all): on a slow line they took the
  /// speed from the ones that are waited for. Answered with 499.
  static void drop([String? url]) {
    for (final p in _pulls.toList()) {
      if (url != null && p.url != url) continue;
      p.dropped = true;
      for (final id in p.ids.toList()) {
        _stopFetch(id, 499);
      }
    }
  }

  static void _stopFetch(int id, int status) {
    _fetches.remove(id)?.complete((status: status, type: '', bytes: Uint8List(0)));
    _liveController
        ?.evaluateJavascript(
          source: "(function(){var f=document.querySelector('iframe');"
              "if(f&&f.contentWindow)f.contentWindow.postMessage({vzorStop:$id},'*');})()",
        )
        .catchError((_) => null);
  }

  /// [fetch] again after a refusal or a lost answer, each time after [renew]: three times at most,
  /// and not after 15 s (then the player's own recovery is quicker).
  @visibleForTesting
  static Future<({int status, String type, Uint8List bytes})?> retried(
    Future<({int status, String type, Uint8List bytes})?> Function() fetch,
    Future<void> Function() renew, {
    required bool Function() live,
    String? name,
  }) async {
    final began = DateTime.now();
    for (var n = 1;; n++) {
      final r = await fetch();
      final ok = r != null && r.status < 400;
      if (n > 1) Diag.log('alloha', 'retried', {'file': name, 'n': n, 'status': r?.status, 'ms': Diag.ms(began)});
      if (ok || n > 3 || !live() || Diag.ms(began) > 15000) return r;
      await renew();
      if (!live()) return r;
    }
  }

  static Future<void>? _renewing;

  /// Asks for a new key by a report and waits for it, 5 s at most. Once for all the pieces refused
  /// together.
  static Future<void> _renewKey() => _renewing ??= () async {
        final was = live['Accepts-Controls'];
        final asked = DateTime.now();
        _report('playing');
        // No key in a second: through a new socket (after the network was gone for a minute the old
        // one gave none, and every piece was refused for good, 23.12).
        var fresh = false;
        do {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          if (!fresh && live['Accepts-Controls'] == was && Diag.ms(asked) > 1000) {
            fresh = true;
            _report('playing', fresh: true);
          }
        } while (live['Accepts-Controls'] == was && Diag.ms(asked) < 5000);
        Diag.log('alloha', 'key-renew', {'ms': Diag.ms(asked), 'new': live['Accepts-Controls'] != was, 'socket': fresh});
      }()
          .whenComplete(() => _renewing = null);

  static Future<({int status, String type, Uint8List bytes})?> _fetchOnce(
      String url, _Pull pull, void Function(int id) moved) async {
    final c = _liveController;
    if (c == null) return null;
    final id = ++_fetchId;
    final w = Completer<({int status, String type, Uint8List bytes})>();
    _fetches[id] = w;
    pull.ids.add(id);
    // Given up when nothing comes for a while, not after a set time: a 2.5 MB piece on a slow line
    // was thrown away at 30 s nearly whole and begun again, for ever (25.12, a VPN of 100 KB/s).
    Timer? idle;
    void wait(int seconds) {
      idle?.cancel();
      idle = Timer(Duration(seconds: seconds), () => _stopFetch(id, 0));
    }
    wait(30);
    var had = 0;
    final piece = url.contains('/seg-');
    _progress[id] = (got, total) {
      if (got > had) {
        if (piece) {
          if (had == 0 && total > 0) meter.size(total);
          meter.add(got - had);
        }
        had = got;
        wait(15);
        moved(id);
      }
    };
    if (piece) meter.begin();
    try {
      await c.evaluateJavascript(
        source: "(function(){var f=document.querySelector('iframe');"
            "if(f&&f.contentWindow)f.contentWindow.postMessage({vzorFetch:{id:$id,url:${jsonEncode(url)}}},'*');})()",
      );
      final r = await w.future;
      return r.status == 0 ? null : r;
    } catch (_) {
      return null;
    } finally {
      idle?.cancel();
      _fetches.remove(id);
      _progress.remove(id);
      pull.ids.remove(id);
      if (piece) meter.end();
    }
  }

  static final _progress = <int, void Function(int got, int total)>{};

  /// The headers ACDN's own player puts into its stream requests (see the hook in [_fromPlayer]).
  static final live = <String, String>{};

  /// The socket's key came (the session is on).
  static var _edge = false;

  /// The picked dub's audio track and the played height, for the reports to ACDN.
  static String? track, height;

  /// Where the app's player is, for the reports to ACDN.
  static Duration Function()? position;
  static Timer? _beat;

  /// Tells ACDN, through its player's socket, that the video is being watched and where: as its
  /// own player does ("resumed" now, then "playing" every 30 s). Without it ACDN refuses the
  /// stream after a few pieces.
  static void startReports() {
    _beat?.cancel();
    _report('resumed');
    _beat = Timer.periodic(const Duration(seconds: 30), (_) => _report('playing'));
  }

  static void _report(String type, {bool fresh = false}) {
    final c = _liveController;
    if (c == null) return;
    final t = position?.call().inSeconds ?? 0;
    final m = jsonEncode({'type': type, 't': t, 'res': ?height, 'track': ?track, if (fresh) 'fresh': true});
    c
        .evaluateJavascript(
          source: "(function(){var f=document.querySelector('iframe');"
              "if(f&&f.contentWindow)f.contentWindow.postMessage({vzorWs:$m},'*');})()",
        )
        .catchError((_) => null);
    Diag.log('alloha', 'report', {'type': type, 'sec': t, 'key': live.containsKey('Accepts-Controls')});
  }

  /// ACDN's player open now (null: none), to tell whose it is.
  static Object? get session => _liveController;

  /// Closes the session [s] unless another one was opened since.
  static Future<void> closeSession(Object? s) async {
    if (s != null && identical(s, _liveController)) await closeWebView();
  }

  /// Disposes the live WebView (called when ACDN is no longer playing or the player closes).
  static Future<void> closeWebView() async {
    _beat?.cancel();
    _beat = null;
    position = null;
    drop();
    live.clear();
    _edge = false;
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
    if (!SiteClient.hasHiddenWebView) throw SiteError.noStream;
    while (_busy != null) {
      await _busy;
    }
    final done = Completer<void>();
    _busy = done.future;
    // Any live view of before is closed (after the wait: the load waited for leaves one too).
    await closeWebView();
    final gotJson = Completer<String>();
    InAppWebViewController? capturedController;
    HeadlessInAppWebView? view;
    try {
      // Only intercept the /bnsi/ response to get the stream links.
      // No mass-prefetch of all mirror URLs: fetching dozens of .m3u8 at once triggers an IP
      // block on ACDN. Instead working() makes one on-demand fetch through the live WebView.
      const hook = r'''
(function () {
  if (window.__vzorHook) return;
  window.__vzorHook = 1;
  function send(t) { try { window.flutter_inappwebview.callHandler('vzorAcdn', t); } catch (e) {} }
  var open = XMLHttpRequest.prototype.open, sendX = XMLHttpRequest.prototype.send;
  XMLHttpRequest.prototype.open = function (m, u) { this.__vzorUrl = String(u); return open.apply(this, arguments); };
  XMLHttpRequest.prototype.send = function () {
    var x = this;
    if (x.__vzorUrl && x.__vzorUrl.indexOf('/bnsi/') >= 0) {
      x.addEventListener('load', function () {
        if (x.status !== 200) return;
        try { window.__vzorBnsi = JSON.parse(x.responseText); } catch (e) {}
        send(x.responseText);
      });
    }
    return sendX.apply(this, arguments);
  };
  // ACDN gives its links only while its player tells the server it is watching: over a WebSocket
  // ("playback_start", "resumed", then "playing" with the second every 30 s). The server answers
  // with a key (edge_hash) the player puts into every stream request (Accepts-Controls, with a
  // fixed Authorizations). The app's player sends its own place through this socket (see
  // AllohaClient.report) and the same headers (see AllohaClient.live).
  window.__vzorH = window.__vzorH || {};
  function hdr(n, v) {
    var l = String(n).toLowerCase();
    // The socket's key goes to the stream pieces; a request's own one only until it is known.
    if (l === 'authorizations') window.__vzorH.au = String(v);
    else if (window.__vzorEdge) window.__vzorH.ac = window.__vzorEdge;
    else window.__vzorH.ac = String(v);
    try { window.flutter_inappwebview.callHandler('vzorAcdnHdr', String(n), String(v)); } catch (e) {}
  }
  var setH = XMLHttpRequest.prototype.setRequestHeader;
  XMLHttpRequest.prototype.setRequestHeader = function (n, v) {
    var l = String(n).toLowerCase();
    if (l === 'authorizations' || l === 'accepts-controls') hdr(n, v);
    return setH.apply(this, arguments);
  };
  var WS = window.WebSocket;
  if (WS) {
    var Wrapped = function (u, p) {
      var ws = p === undefined ? new WS(u) : new WS(u, p);
      if (String(u).indexOf('/ws/') >= 0) {
        window.__vzorWs = ws;
        var sendW = ws.send;
        function say(what, d) { try { window.flutter_inappwebview.callHandler('vzorAcdnWs', what, String(d).slice(0, 300)); } catch (e) {} }
        ws.send = function (d) {
          try { var o = JSON.parse(d); if (o && o.type) window.__vzorWsLast = o; } catch (e) {}
          say('sent', d);
          return sendW.apply(ws, arguments);
        };
        ws.addEventListener('open', function () { say('open', ''); });
        ws.addEventListener('close', function (e) { say('close', e.code + ' ' + e.reason); });
        ws.addEventListener('error', function () { say('error', ''); });
        ws.addEventListener('message', function (e) {
          say('got', e.data);
          try {
            var o = JSON.parse(e.data);
            if (o && o.edge_hash) {
              window.__vzorEdge = o.edge_hash;
              window.__vzorH.ac = o.edge_hash;
              try { window.flutter_inappwebview.callHandler('vzorAcdnHdr', 'Accepts-Controls', o.edge_hash, 'edge'); } catch (er2) {}
            }
          } catch (er) {}
        });
      }
      return ws;
    };
    Wrapped.prototype = WS.prototype;
    Wrapped.CONNECTING = 0; Wrapped.OPEN = 1; Wrapped.CLOSING = 2; Wrapped.CLOSED = 3;
    window.WebSocket = Wrapped;
  }
  // ACDN gives a stream piece only to a browser: the app's player gets them through this one
  // (see AllohaClient.fetchViaPlayer), with the headers ACDN's own player uses.
  var pulls = {};
  window.addEventListener('message', function (e) {
    var stop = e.data && e.data.vzorStop;
    if (stop) { if (pulls[stop]) { pulls[stop].abort(); delete pulls[stop]; } return; }
    var q = e.data && e.data.vzorFetch;
    if (!q) return;
    var ab = pulls[q.id] = new AbortController();
    var h = {};
    if (window.__vzorH.ac) h['Accepts-Controls'] = window.__vzorH.ac;
    if (window.__vzorH.au) h['Authorizations'] = window.__vzorH.au;
    function back(status, type, b64) {
      delete pulls[q.id];
      try { window.flutter_inappwebview.callHandler('vzorAcdnBody', q.id, status, type, b64); } catch (er) {}
    }
    // The body as it comes, telling how much is here.
    function body(r) {
      if (!r.body || !r.body.getReader) return r.arrayBuffer().then(function (b) { return new Uint8Array(b); });
      var rd = r.body.getReader(), got = [], n = 0, told = 0, total = +(r.headers.get('content-length') || 0);
      function step() {
        return rd.read().then(function (x) {
          if (!x.done) { got.push(x.value); n += x.value.length; }
          var t = Date.now();
          if (x.done || t - told > 300) {
            told = t;
            try { window.flutter_inappwebview.callHandler('vzorAcdnGot', q.id, n, total); } catch (er) {}
          }
          if (!x.done) return step();
          var u = new Uint8Array(n), at = 0;
          got.forEach(function (c) { u.set(c, at); at += c.length; });
          return u;
        });
      }
      return step();
    }
    fetch(q.url, {headers: h, credentials: 'omit', signal: ab.signal}).then(function (r) {
      var type = r.headers.get('content-type') || '';
      return body(r).then(function (u) {
        var parts = [];
        for (var i = 0; i < u.length; i += 0x8000) parts.push(String.fromCharCode.apply(null, u.subarray(i, i + 0x8000)));
        back(r.status, type, btoa(parts.join('')));
      });
    }).catch(function () { back(0, '', ''); });
  });
  // In a Mac or iPhone web view ACDN's player plays HLS by itself and opens no socket: then the
  // socket is opened here, with the address and key its links answer carries (pnr, pnk).
  function frame(m, type) {
    var b = window.__vzorWsLast || {};
    return JSON.stringify({type: type || m.type, current_time: m.t, resolution: m.res || b.resolution || '1080',
      track_id: m.track || b.track_id || '1', speed: 1, subtitle: b.subtitle === undefined ? -1 : b.subtitle, ts: Date.now()});
  }
  window.addEventListener('message', function (e) {
    var m = e.data && e.data.vzorWs;
    if (!m) return;
    var ws = window.__vzorWs;
    // Asked for a new one: after the network was gone the old socket stays "open" and says nothing.
    if (m.fresh && ws) { try { ws.close(); } catch (er) {} ws = window.__vzorWs = null; }
    if (ws && ws.readyState === 1) { ws.send(frame(m)); return; }
    if (ws && ws.readyState === 0) { ws.addEventListener('open', function () { ws.send(frame(m)); }); return; }
    var b = window.__vzorBnsi;
    if (!b || !b.pnr || !b.pnk) return;
    ws = new window.WebSocket(b.pnr + (b.pnr.indexOf('?') >= 0 ? '&' : '?') + 'sid=' + encodeURIComponent(b.pnk));
    ws.addEventListener('open', function () {
      ws.send(frame(m, 'playback_start'));
      if (m.type !== 'playback_start') ws.send(frame(m));
    });
  });
  if (window.fetch) {
    var f = window.fetch;
    window.fetch = function (i) {
      var u = String((i && i.url) || i), p = f.apply(this, arguments);
      if (u.indexOf('/bnsi/') >= 0) p.then(function (r) {
        if (r.ok) r.clone().text().then(function (t) { try { window.__vzorBnsi = JSON.parse(t); } catch (e) {} send(t); });
      });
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
            handlerName: 'vzorAcdnWs',
            callback: (args) {
              Diag.log('alloha', 'ws', {'what': args.isEmpty ? null : args[0], 'data': args.length > 1 ? args[1] : null});
              return null;
            },
          );
          c.addJavaScriptHandler(
            handlerName: 'vzorAcdnGot',
            callback: (args) {
              if (args.length >= 3 && args.every((a) => a is num)) {
                _progress[(args[0] as num).toInt()]?.call((args[1] as num).toInt(), (args[2] as num).toInt());
              }
              return null;
            },
          );
          c.addJavaScriptHandler(
            handlerName: 'vzorAcdnBody',
            callback: (args) {
              if (args.length >= 4 && args[0] is num) {
                final w = _fetches.remove((args[0] as num).toInt());
                if (w != null && !w.isCompleted) {
                  final b64 = args[3] is String ? args[3] as String : '';
                  w.complete((
                    status: (args[1] as num?)?.toInt() ?? 0,
                    type: args[2] is String ? args[2] as String : '',
                    bytes: b64.isEmpty ? Uint8List(0) : base64.decode(b64),
                  ));
                }
              }
              return null;
            },
          );
          c.addJavaScriptHandler(
            handlerName: 'vzorAcdnHdr',
            callback: (args) {
              if (args.length >= 2 && args[0] is String && args[1] is String) {
                final name = (args[0] as String).toLowerCase() == 'authorizations' ? 'Authorizations' : 'Accepts-Controls';
                if (args.length > 2 && args[2] == 'edge') _edge = true;
                if (live[name] != args[1]) {
                  live[name] = args[1] as String;
                  Diag.log('alloha', 'key', {'name': name});
                }
              }
              return null;
            },
          );
          c.addJavaScriptHandler(
            handlerName: 'vzorAcdn',
            callback: (args) {
              final t = args.isEmpty ? null : args.first;
              if (t is String && t.contains('hlsSource') && !gotJson.isCompleted) gotJson.complete(t);
              return null;
            },
          );
        },
      );
      await view.run();
      final json = await gotJson.future.timeout(const Duration(seconds: 25), onTimeout: () => throw SiteError.timeout);
      // Keep the WebView alive for on-demand playlist fetches via fetchPlaylistViaWebView.
      // working() makes a single request through it, same network path as the ACDN iframe.
      _liveView = view;
      _liveController = capturedController;
      _offered = json.contains('"pnr"');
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

/// One piece asked for: its requests under way, and whether it's still wanted.
class _Pull {
  _Pull(this.url);
  final String url;
  final ids = <int>{};
  var dropped = false;
}
