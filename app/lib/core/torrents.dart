import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show DynamicLibrary;
import 'dart:io';
import 'dart:math' show max, min;

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'diag.dart';
import 'models.dart';
import 'torrent/engine.dart';
import 'torrent/models.dart';
import 'tizen.dart';

export 'torrent/models.dart' show FileInfo, TorrentInfo, StreamInfo, TorrentState, StreamState;

/// One release found on the trackers (through the jacred search, which looks over rutracker,
/// kinozal, rutor, nnmclub and others without an account).
class TorrentRelease {
  TorrentRelease.fromJson(Map<String, dynamic> j)
      : title = _unescape('${j['title'] ?? ''}'),
        name = _unescape('${j['name'] ?? ''}'),
        originalName = _unescape('${j['originalname'] ?? ''}'),
        tracker = '${j['tracker'] ?? ''}',
        page = '${j['url'] ?? ''}',
        magnet = '${j['magnet'] ?? ''}',
        size = int.tryParse('${j['size']}') ?? 0,
        seeds = int.tryParse('${j['sid']}') ?? 0,
        peers = int.tryParse('${j['pir']}') ?? 0,
        quality = int.tryParse('${j['quality']}') ?? 0,
        year = '${j['relased'] ?? ''}',
        voices = _list(j['voices']),
        seasons = _list(j['seasons']).map(int.tryParse).whereType<int>().toList(),
        types = _list(j['types']);

  final String title, name, originalName, tracker, page, magnet, year;
  final int size, seeds, peers, quality;
  final List<String> voices, types;
  final List<int> seasons;

  /// The same release with [magnet] instead (its trackers and those of its copies elsewhere).
  TorrentRelease._withMagnet(TorrentRelease r, this.magnet)
      : title = r.title, name = r.name, originalName = r.originalName, tracker = r.tracker, page = r.page,
        size = r.size, seeds = r.seeds, peers = r.peers, quality = r.quality, year = r.year,
        voices = r.voices, seasons = r.seasons, types = r.types;

  /// Seeds as far as they can be trusted: rutracker counts live ones (and its retrackers answer
  /// best), korsars and selezen give numbers far above what ever connects.
  double get weight => seeds * switch (tracker) { 'rutracker' => 2.0, 'korsars' || 'selezen' => 0.2, _ => 1.0 };

  /// The dubs in it: the search's list, or the names in the title after its last "]" or "|"
  /// ("DVO (Кубик в Кубе) + 4 x MVO (LostFilm, AlexFilm)", "WEB-DL 1080p | Кубик в кубе").
  late final List<String> dubs = () {
    final out = <String>[];
    void add(String n) {
      n = n.trim().replaceAll(RegExp(r'\s+'), ' ');
      if (n.length < 2 || !RegExp(r'[A-Za-zА-Яа-яЁё]').hasMatch(n)) return;
      if (RegExp(r'^(\d+\s*x\s*)?(DVO|MVO|AVO|VO|Dub|Sub|Original|Eng|Rus)$', caseSensitive: false).hasMatch(n)) return;
      if (!out.any((x) => x.toLowerCase() == n.toLowerCase())) out.add(n);
    }
    for (final v in voices) {
      add(v);
    }
    if (out.isNotEmpty) return out;
    final cut = [title.lastIndexOf(']'), title.lastIndexOf('|')].reduce(max);
    if (cut < 0) return out;
    final tail = title.substring(cut + 1);
    final inBrackets = RegExp(r'\(([^)]*)\)').allMatches(tail).map((m) => m.group(1)!).toList();
    for (final part in inBrackets.isEmpty ? [tail] : inBrackets) {
      for (final n in part.split(RegExp(r'[,/]'))) {
        add(n.replaceAll(RegExp(r'\b(WEB-DL|WEBRip|BDRip|HDTV|\d{3,4}p)\b', caseSensitive: false), ''));
      }
    }
    return out;
  }();

  bool hasDub(String name) {
    final n = name.toLowerCase();
    return dubs.any((d) => d.toLowerCase().contains(n) || n.contains(d.toLowerCase()));
  }

  /// The info hash, lower case (the same release from two trackers has the same one).
  String get hash => RegExp(r'btih:([0-9a-zA-Z]+)').firstMatch(magnet)?.group(1)?.toLowerCase() ?? '';

  bool get isSeries => types.any((t) => t.contains('serial')) || allSeasons.isNotEmpty;

  /// The seasons from jacred, and from the title where it left them out ("[04x01-08 из 08]",
  /// "[S01-03]", "2 сезон", "Сезон: 1-4").
  late final Set<int> allSeasons = () {
    final out = {...seasons};
    void range(String a, String? b) {
      final x = int.parse(a), y = b == null ? x : int.parse(b);
      if (x > 0 && y >= x && y - x < 40) out.addAll([for (var i = x; i <= y; i++) i]);
    }
    for (final m in RegExp(r'\[S(\d{1,2})(?:-S?(\d{1,2}))?\]', caseSensitive: false).allMatches(title)) {
      range(m.group(1)!, m.group(2));
    }
    for (final m in RegExp(r'\[(\d{1,2})x\d').allMatches(title)) {
      range(m.group(1)!, null);
    }
    for (final m in RegExp(r'Сезон:? (\d{1,2})(?:-(\d{1,2}))?').allMatches(title)) {
      range(m.group(1)!, m.group(2));
    }
    for (final m in RegExp(r'(\d{1,2})(?:-(\d{1,2}))? сезон').allMatches(title)) {
      range(m.group(1)!, m.group(2));
    }
    return out;
  }();

  /// The original name without what trackers add to it ("The Boys [S05]" → "The Boys").
  String get originalBase => originalName.replaceAll(RegExp(r'\s*[\[(].*$'), '').trim();

  // jacred writes lists as text like "['a', 'b']" or as real lists.
  static List<String> _list(Object? v) {
    if (v is List) return [for (final x in v) '$x'];
    final s = '${v ?? ''}'.trim();
    if (s.length < 3) return const [];
    return [
      for (final m in RegExp(r"'([^']*)'|" r'"([^"]*)"').allMatches(s))
        if ((m.group(1) ?? m.group(2) ?? '').trim().isNotEmpty) (m.group(1) ?? m.group(2))!.trim()
    ];
  }

  static String _unescape(String s) => s
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');
}

/// What the app keeps of a release it downloads, to go on after a restart.
class TorrentJob {
  TorrentJob({required this.magnet, required this.title, required this.files});
  final String magnet, title;

  /// The files chosen for download (indexes in the release); empty: only watched, not kept.
  final Set<int> files;

  Map<String, dynamic> toJson() => {'magnet': magnet, 'title': title, 'files': files.toList()};
  factory TorrentJob.fromJson(Map<String, dynamic> j) => TorrentJob(
      magnet: '${j['magnet']}', title: '${j['title'] ?? ''}', files: {for (final f in j['files'] as List? ?? const []) (f as num).toInt()});
}

/// Watching and downloading from torrents: libtorrent (app/native/torrent) through FFI.
class Torrents extends ChangeNotifier {
  Torrents._();
  static final shared = Torrents._();

  static const _hosts = ['https://jr.maxvol.pro', 'https://jac-red.ru'];
  static final _videoRe = RegExp(r'\.(mkv|mp4|m4v|avi|mov|ts|m2ts|webm|wmv|mpg)$', caseSensitive: false);

  LibtorrentFlutter? _engine;
  String? startError;
  late String _dir;

  /// Release hash → engine id, and the jobs by hash.
  final _ids = <String, int>{};
  final _jobs = <String, TorrentJob>{};
  StreamSubscription? _updates;

  Map<int, TorrentInfo> get torrents => _engine?.torrents ?? const {};

  /// Peers connected now for a release.
  /// What the release is doing now, for the journal.
  Map<String, Object?> stateOf(String hash) {
    final id = _ids[hash];
    final t = id == null ? null : _engine?.torrents[id];
    if (t == null) return {'hash': hash, 'gone': true};
    return {'hash': hash, 'state': t.state.name, 'peers': t.numPeers, 'seeds': t.numSeeds, 'kbs': t.downloadRate ~/ 1024,
      'done': t.totalDone, 'paused': t.isPaused, if (t.errorMsg.isNotEmpty) 'error': t.errorMsg};
  }

  /// Seeds connected now: peers are mostly others downloading, only seeds have the whole file.
  int seedsOf(String hash) {
    final id = _ids[hash];
    return id == null ? 0 : _engine?.torrents[id]?.numSeeds ?? 0;
  }

  int peersOf(String hash) {
    final id = _ids[hash];
    return id == null ? 0 : _engine?.torrents[id]?.numPeers ?? 0;
  }
  Map<String, TorrentJob> get jobs => Map.unmodifiable(_jobs);
  int? idOf(String hash) => _ids[hash];
  String get folder => _dir;

  static bool isVideo(String path) => _videoRe.hasMatch(path);

  /// This build has the engine (app/native/torrent: every system Vzor runs on).
  /// Tests: as if this build had the engine.
  static set supportedInTest(bool v) => _supported = v;
  static bool get supported => _supported ??= () {
        if (Tizen.on) return false;
        try {
          final exe = File(Platform.resolvedExecutable).parent.path;
          if (Platform.isMacOS) return File('${File(exe).parent.path}/Frameworks/libvzortorrent.dylib').existsSync();
          if (Platform.isIOS) return File('$exe/Frameworks/libvzortorrent.dylib').existsSync();
          if (Platform.isLinux) return File('$exe/lib/libvzortorrent.so').existsSync();
          if (Platform.isWindows) return File('$exe\\vzortorrent.dll').existsSync();
          if (Platform.isAndroid) {
            // In the APK's own libraries (native/torrent/build-android.sh): only opening tells.
            DynamicLibrary.open('libvzortorrent.so');
            return true;
          }
          return false;
        } catch (_) {
          return false;
        }
      }();
  static bool? _supported;

  /// Starts the engine once; false (with [startError]) when this build has no engine.
  /// Started once; a second call while the first runs waits for it.
  /// Phones: the engine listens and goes out on the address the system itself goes out by. On
  /// every address (Wi-Fi's too, past the VPN) the iPhone's peers never answered: trackers did
  /// only through the VPN's, 82 UDP ones timed out, 0 peers in 45 s (14.12).
  ///
  /// Dart's Socket.address is the address connected TO (1.1.1.1), not this side's: the engine was
  /// told to listen on 1.1.1.1, failed, and then listened nowhere, so no peers at all (19.12). The
  /// way out is the interfaces themselves: a VPN's tunnel when there is one (it takes all traffic),
  /// else Wi-Fi or the cable, else whatever is up.
  Future<void> _bindOut() async {
    try {
      final all = await NetworkInterface.list(type: InternetAddressType.IPv4);
      int rank(NetworkInterface i) {
        final n = i.name.toLowerCase();
        if (RegExp(r'^(tun|utun|ppp|ipsec|wg|tap)').hasMatch(n)) return 0;
        if (RegExp(r'^(wlan|en|eth|wifi)').hasMatch(n)) return 1;
        return 2;
      }
      final up = all.where((i) => i.addresses.any((a) => !a.isLoopback && !a.isLinkLocal)).toList()
        ..sort((a, b) => rank(a).compareTo(rank(b)));
      if (up.isEmpty) {
        Diag.log('torrent', 'bind-skipped', {'why': 'no address'});
        return;
      }
      final ip = up.first.addresses.firstWhere((a) => !a.isLoopback && !a.isLinkLocal);
      final at = ip.type == InternetAddressType.IPv6 ? '[${ip.address}]:0' : '${ip.address}:0';
      _engine?.setListen(at);
      Diag.log('torrent', 'bound', {'at': at, 'via': up.first.name});
    } catch (e) {
      Diag.log('torrent', 'bind-failed', {'error': '$e'});
    }
  }

  Future<bool>? _starting;
  Future<bool> start() => _starting ??= _start().then((ok) {
        if (!ok) _starting = null;
        return ok;
      });

  Future<bool> _start() async {
    if (_engine != null) return true;
    try {
      _dir = '${(await getApplicationSupportDirectory()).path}/torrents';
      // A cache for what is watched now: what's left from before goes, so nothing downloads on
      // unseen. Unless downloads are going on: they go on from where they were.
      final d = Directory(_dir);
      if (await d.exists() && !await _jobsFile.exists()) await d.delete(recursive: true);
      await d.create(recursive: true);
      // On the address the system goes out by. Left to itself, the engine sent from the network
      // card's address even when a VPN takes all traffic, and nothing came back: every tracker
      // "timed out", no peers.
      await LibtorrentFlutter.init(defaultSavePath: _dir);
      _engine = LibtorrentFlutter.instance;
      Diag.log('torrent', 'engine', {'version': _engine!.libraryVersion});
      if (Platform.isIOS || Platform.isAndroid) unawaited(_bindOut());
      await _loadJobs();
      unawaited(_dhtByIp());
      _updates = _engine!.torrentUpdates.listen((_) => notifyListeners());
      return true;
    } catch (e) {
      startError = '$e';
      Diag.log('torrent', 'engine-failed', {'error': '$e'});
      return false;
    }
  }

  /// Releases for a title, the best seeded first. [year] narrows to that year (±1) when given.
  /// Real addresses of hosts, found over HTTPS (DNS over HTTPS). A VPN that answers names with
  /// its own addresses (fake IP: 198.18.x.x) lets TCP through to them but not UDP, so the DHT's
  /// start nodes and UDP trackers given by name never answered: no peers at all. By IP they do
  /// (a season 2 release: 45 peers in 2 s, files in 5 s, against none in 70 s).
  static final _ips = <String, String>{};

  /// Addresses found on 2026-12-14, for when DNS over HTTPS doesn't answer and none is saved.
  static const _fallbackIps = {
    'router.bittorrent.com': '52.72.53.129',
    'router.utorrent.com': '52.72.45.48',
    'dht.transmissionbt.com': '87.98.162.88',
    'dht.libtorrent.org': '185.157.221.247',
    'dht.aelitis.com': '54.156.25.148',
    'tracker.opentrackr.org': '93.158.213.92',
    'open.tracker.cl': '138.186.10.167',
    'open.stealth.si': '151.242.104.187',
    'tracker.torrent.eu.org': '89.234.156.205',
  };

  File get _ipsFile => File('$_dir/../torrent-ips.json');

  Future<void> _loadIps() async {
    try {
      final j = jsonDecode(await _ipsFile.readAsString()) as Map;
      j.forEach((k, v) => _ips.putIfAbsent('$k', () => '$v'));
    } catch (_) {}
  }

  static Timer? _saveIps;

  static Future<String?> ipOf(String host) async {
    if (InternetAddress.tryParse(host) != null) return host;
    final known = _ips[host];
    if (known != null) return known;
    final found = await _doh(host);
    if (found != null) {
      _ips[host] = found;
      _saveIps?.cancel();
      _saveIps = Timer(const Duration(seconds: 2), () {
        shared._ipsFile.writeAsString(jsonEncode(_ips)).ignore();
      });
      return found;
    }
    return _fallbackIps[host];
  }

  static Future<String?> _doh(String host) async {
    for (final url in ['https://cloudflare-dns.com/dns-query', 'https://dns.google/resolve']) {
      final c = HttpClient()..connectionTimeout = const Duration(seconds: 4);
      try {
        final req = await c.getUrl(Uri.parse(url).replace(queryParameters: {'name': host, 'type': 'A'}));
        req.headers.set('accept', 'application/dns-json');
        final res = await req.close().timeout(const Duration(seconds: 6));
        final j = jsonDecode(await res.transform(utf8.decoder).join()) as Map;
        for (final a in (j['Answer'] as List? ?? const [])) {
          if (a is Map && a['type'] == 1 && InternetAddress.tryParse('${a['data']}') != null) return '${a['data']}';
        }
        return null;
      } catch (_) {
      } finally {
        c.close(force: true);
      }
    }
    return null;
  }

  static const _dhtRouters = [
    ('router.bittorrent.com', 6881),
    ('dht.transmissionbt.com', 6881),
    ('router.utorrent.com', 6881),
    ('dht.libtorrent.org', 25401),
    ('dht.aelitis.com', 6881),
  ];

  bool _dhtSet = false;

  Future<void> _dhtByIp() async {
    if (_dhtSet) return;
    await _loadIps();
    final got = await Future.wait([for (final (h, p) in _dhtRouters) ipOf(h).then((ip) => ip == null ? null : '$ip:$p')]);
    final nodes = got.whereType<String>().toSet().join(',');
    Diag.log('torrent', 'dht-nodes', {'nodes': nodes});
    if (nodes.isNotEmpty) {
      _engine?.setDhtNodes(nodes);
      _dhtSet = true;
    }
    // The built-in trackers' addresses too, so a release is added without waiting for them.
    await Future.wait([
      for (final t in TrackerManager.builtIn.where((t) => t.startsWith('udp://')))
        if (Uri.tryParse(t)?.host case final h? when h.isNotEmpty) ipOf(h),
    ]);
  }

  /// Trackers that answer over HTTP too: TCP passes such a VPN always, UDP only at times (the
  /// same tracker answered by UDP one minute and not the next; by HTTP at once, 12 peers).
  static const _byName = [
    'http://bt2.t-ru.org/ann?magnet',
    'http://bt3.t-ru.org/ann?magnet',
    'http://bt4.t-ru.org/ann?magnet',
  ];

  static const _httpTrackers = [
    'http://tracker.opentrackr.org:1337/announce',
    'http://open.tracker.cl:1337/announce',
    'http://tracker.bt4g.com:2095/announce',
  ];

  /// [magnet] with its UDP trackers, the built-in ones and [_httpTrackers] given by IP too (see [ipOf]).
  static Future<String> withIps(String magnet) async {
    // The built-in ones first: the first is known to answer, and a VPN may judge the engine's whole
    // UDP socket by the first address written to (see guard_run in torrent_bridge.cpp).
    final trackers = <String>{
      ...TrackerManager.builtIn,
      for (final m in RegExp(r'[?&]tr=([^&]+)').allMatches(magnet)) Uri.decodeComponent(m.group(1)!),
    }.where((t) => t.startsWith('udp://')).followedBy(_httpTrackers).toList();
    final byIp = await Future.wait([
      for (final t in trackers)
        () async {
          final u = Uri.tryParse(t);
          if (u == null || u.host.isEmpty || InternetAddress.tryParse(u.host) != null) return null;
          final ip = await ipOf(u.host).timeout(const Duration(seconds: 8), onTimeout: () => null);
          return ip == null ? null : u.replace(host: ip).toString();
        }(),
    ]);
    // By name too: over TCP a name answers even through such a VPN. rutracker's retrackers know
    // the peers of its releases (30 and 21 peers where others gave a few).
    final add = {..._byName, ..._httpTrackers, ...byIp.whereType<String>()}
        .where((t) => !magnet.contains(Uri.encodeComponent(t)) && !magnet.contains(t));
    return magnet + add.map((t) => '&tr=${Uri.encodeComponent(t)}').join();
  }

  /// Answers of the last half hour: the next episode doesn't search again.
  final _found = <String, (DateTime, List<TorrentRelease>)>{};

  Future<List<TorrentRelease>> search(String title, {String year = ''}) async {
    final key = '$title|$year';
    final hit = _found[key];
    if (hit != null && DateTime.now().difference(hit.$1) < const Duration(minutes: 30)) return hit.$2;
    // Found within 6 hours: taken from disk at once (the search takes 5-20 s).
    try {
      final f = _savedSearch(title);
      if (f.existsSync() && DateTime.now().difference(f.lastModifiedSync()) < const Duration(hours: 6)) {
        final out = _parse(await f.readAsString(), year);
        _found[key] = (DateTime.now(), out);
        return out;
      }
    } catch (_) {}
    final out = await _search(title, year: year);
    _found[key] = (DateTime.now(), out);
    return out;
  }

  Future<List<TorrentRelease>> _search(String title, {String year = ''}) async {
    Object? last;
    for (final host in _hosts) {
      try {
        final uri = Uri.parse('$host/api/v1.0/torrents').replace(queryParameters: {'search': title, 'apikey': 'null'});
        final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
        try {
          final req = await c.getUrl(uri);
          final res = await req.close().timeout(const Duration(seconds: 25));
          if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');
          final body = await res.transform(utf8.decoder).join();
          final out = _parse(body, year);
          // Kept: when the search doesn't answer next time, the releases found before are used.
          _savedSearch(title).writeAsString(body).ignore();
          Diag.log('torrent', 'search', {'host': host, 'kept': out.length});
          return out;
        } finally {
          c.close(force: true);
        }
      } catch (e) {
        last = e;
        Diag.log('torrent', 'search-failed', {'host': host, 'error': '$e'});
      }
    }
    try {
      final out = _parse(await _savedSearch(title).readAsString(), year);
      Diag.log('torrent', 'search-saved', {'kept': out.length});
      return out;
    } catch (_) {}
    throw Exception(last is SocketException || last is TimeoutException
        ? 'сервер поиска раздач не ответил (нет связи, возможно мешает VPN)'
        : 'поиск раздач не удался');
  }

  File _savedSearch(String title) {
    final d = Directory('$_dir/../torrent-search')..createSync(recursive: true);
    return File('${d.path}/${base64Url.encode(utf8.encode(title.toLowerCase())).replaceAll('=', '')}.json');
  }

  static List<TorrentRelease> _parse(String body, String year) {
    final list = jsonDecode(body) as List;
    final y = int.tryParse(year);
    final all = [for (final j in list) TorrentRelease.fromJson(Map<String, dynamic>.from(j as Map))]
        .where((r) => r.magnet.startsWith('magnet:') && r.seeds > 0)
        .where((r) => y == null || int.tryParse(r.year) == null || (int.parse(r.year) - y).abs() <= 1)
        .toList();
    // The same release on several trackers: the most trusted copy, with the trackers of all of
    // them (each tracker knows its own peers).
    final byHash = <String, List<TorrentRelease>>{};
    for (final r in all) {
      (byHash[r.hash] ??= []).add(r);
    }
    final out = <TorrentRelease>[];
    for (final copies in byHash.values) {
      copies.sort((a, b) => b.weight.compareTo(a.weight));
      final best = copies.first;
      final have = {for (final m in RegExp(r'[?&]tr=([^&]+)').allMatches(best.magnet)) Uri.decodeComponent(m.group(1)!).toLowerCase()};
      var magnet = best.magnet;
      for (final c in copies.skip(1)) {
        for (final m in RegExp(r'[?&]tr=([^&]+)').allMatches(c.magnet)) {
          final t = Uri.decodeComponent(m.group(1)!);
          if (have.add(t.toLowerCase())) magnet += '&tr=${Uri.encodeComponent(t)}';
        }
      }
      out.add(magnet == best.magnet ? best : TorrentRelease._withMagnet(best, magnet));
    }
    return out..sort((a, b) => b.weight.compareTo(a.weight));
  }

  /// Adds the release (or finds it, when already added) and waits for its file list.
  Future<List<FileInfo>> open(TorrentRelease r, {Duration timeout = const Duration(seconds: 90)}) async {
    final e = _engine!;
    var id = _ids[r.hash];
    if (id == null) {
      final magnet = await withIps(r.magnet);
      if (_ids[r.hash] != null) {
        id = _ids[r.hash]!;
      } else {
        // Not "stream only": the engine would remove it as soon as its stream stops (a quality
        // switch, the episode opened again) while Vzor still counts on it; [remove] lets it go.
        id = e.addMagnet(magnet, _dir, false);
      }
      _ids[r.hash] = id;
      Diag.log('torrent', 'added', {'hash': r.hash, 'title': r.title});
    }
    e.resumeTorrent(id); // paused by [_hush]
    final until = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(until)) {
      if (_ids[r.hash] != id) throw const NoPeers(); // let go meanwhile
      final files = e.getFiles(id);
      if (files.isNotEmpty) {
        // Nothing is downloaded but what is watched or chosen.
        final job = _jobs[r.hash];
        e.setFilePriorities(id, [for (final f in files) job != null && job.files.contains(f.index) ? 4 : 0]);
        Diag.log('torrent', 'metadata', {'hash': r.hash, 'files': files.length, 'peers': e.torrents[id]?.numPeers});
        return files;
      }
      await Future.delayed(const Duration(milliseconds: 500));
      final n = e.torrents[id]?.numPeers ?? 0;
      if (n > 0 && !TorrentAuto._stuck) TorrentAuto.status.value = 'Пиров: $n, получаю список файлов…';
      // Not one peer in 45 s: nothing more comes (the DHT gives peers in 20-45 s from a cold start).
      if (DateTime.now().isAfter(until.subtract(timeout - const Duration(seconds: 45))) && (e.torrents[id]?.numPeers ?? 0) == 0) break;
    }
    Diag.log('torrent', 'no-metadata', {'hash': r.hash, 'peers': e.torrents[id]?.numPeers});
    final peers = e.torrents[id]?.numPeers ?? 0;
    // Left looking for peers a while (the next try then finds its files at once); then let go,
    // unless watched or kept by then.
    Timer(const Duration(minutes: 5), () {
      if (!_jobs.containsKey(r.hash) && !TorrentAuto._users.containsKey(r.hash)) remove(r.hash);
    });
    if (peers == 0) throw const NoPeers();
    throw TimeoutException('Раздача не ответила: никто не раздаёт или сеть не пускает');
  }

  /// A local address the player opens; the engine fetches the parts around what is played first.
  StreamInfo watch(String hash, int file) {
    final id = _ids[hash]!;
    _engine!.resumeTorrent(id); // paused by [_hush]
    final s = _engine!.startStream(id, fileIndex: file);
    Diag.log('torrent', 'stream', {'hash': hash, 'file': file, 'url': s.url});
    return s;
  }

  /// Stopping a stream gives every file of the release back its usual priority (the whole
  /// season would download): back to only what is kept.
  void stopWatching(StreamInfo s, String hash) {
    final e = _engine;
    if (e == null) return;
    e.stopStream(s.id);
    final id = _ids[hash];
    if (id == null) return;
    final job = _jobs[hash];
    final files = e.getFiles(id);
    if (files.isNotEmpty) e.setFilePriorities(id, [for (final f in files) job != null && job.files.contains(f.index) ? 4 : 0]);
  }

  StreamInfo? streamInfo(int streamId) => _engine?.getStreamInfo(streamId);

  /// Keeps [files] of the release on this device (downloads them fully).
  void download(TorrentRelease r, Set<int> files) {
    final e = _engine!;
    final id = _ids[r.hash];
    if (id == null) return;
    final job = _jobs[r.hash] ?? TorrentJob(magnet: r.magnet, title: r.title, files: {});
    job.files.addAll(files);
    _jobs[r.hash] = job;
    final all = e.getFiles(id);
    e.setFilePriorities(id, [for (final f in all) job.files.contains(f.index) ? 4 : 0]);
    e.resumeTorrent(id);
    _saveJobs();
    Diag.log('torrent', 'download', {'hash': r.hash, 'files': job.files.length});
    notifyListeners();
  }

  /// The releases neither watched ([users]) nor kept fall silent; how many there were.
  int _hush(Map<String, int> users) {
    final e = _engine;
    if (e == null) return 0;
    var n = 0;
    for (final MapEntry(key: hash, value: id) in _ids.entries.toList()) {
      if (_jobs.containsKey(hash) || (users[hash] ?? 0) > 0) continue;
      n++;
      if (e.getFiles(id).isEmpty) {
        remove(hash);
      } else {
        e.pauseTorrent(id);
      }
    }
    return n;
  }

  /// Stops keeping the release and deletes what was downloaded.
  void remove(String hash) {
    final id = _ids.remove(hash);
    if (id != null) _engine?.removeTorrent(id, deleteFiles: true);
    // Its file list too: with it kept, the next try took the release for an open one and failed.
    TorrentAuto._files.remove(hash);
    _jobs.remove(hash);
    _saveJobs();
    notifyListeners();
  }

  /// The file on disk when the release finished downloading it.
  String? localFile(String hash, FileInfo f) {
    final id = _ids[hash];
    final t = id == null ? null : _engine?.torrents[id];
    if (t == null || !t.isFinished || !(_jobs[hash]?.files.contains(f.index) ?? false)) return null;
    final p = '${t.savePath}/${f.path}';
    return File(p).existsSync() ? p : null;
  }

  File get _jobsFile => File('$_dir/../torrent-jobs.json');

  /// Bytes of [file] of the release downloaded (-1: unknown) and the release's speed and peers.
  ({int done, int rate, int peers}) progressOf(String hash, int file) {
    final id = _ids[hash];
    final e = _engine;
    if (id == null || e == null) return (done: -1, rate: 0, peers: 0);
    final t = e.torrents[id];
    return (done: e.fileDone(id, file), rate: t?.downloadRate ?? 0, peers: t?.numPeers ?? 0);
  }

  List<FileInfo> filesOf(String hash) {
    final id = _ids[hash];
    return id == null ? const [] : _engine!.getFiles(id);
  }

  /// Where [file] of the release is on disk.
  String? pathOf(String hash, int file) {
    final id = _ids[hash];
    if (id == null) return null;
    final f = _engine!.getFiles(id).where((f) => f.index == file).firstOrNull;
    return f == null ? null : '$_dir/${f.path}';
  }

  /// The file is no longer kept (moved to Downloads or the download cancelled); the release goes
  /// when nothing of it is kept.
  void letGo(String hash, int file) {
    final job = _jobs[hash];
    if (job == null) return;
    job.files.remove(file);
    if (job.files.isEmpty && !TorrentAuto._users.containsKey(hash)) {
      remove(hash);
      return;
    }
    if (job.files.isEmpty) _jobs.remove(hash);
    final id = _ids[hash];
    if (id != null) {
      final files = _engine!.getFiles(id);
      if (files.isNotEmpty) _engine!.setFilePriorities(id, [for (final f in files) job.files.contains(f.index) ? 4 : 0]);
    }
    _saveJobs();
  }

  Future<void> _loadJobs() async {
    try {
      if (!await _jobsFile.exists()) return;
      final list = jsonDecode(await _jobsFile.readAsString()) as List;
      for (final j in list) {
        final job = TorrentJob.fromJson(Map<String, dynamic>.from(j as Map));
        final hash = RegExp(r'btih:([0-9a-zA-Z]+)').firstMatch(job.magnet)?.group(1)?.toLowerCase();
        if (hash == null) continue;
        _jobs[hash] = job;
        _ids[hash] = _engine!.addMagnet(job.magnet, _dir, false);
      }
      // Priorities once the file lists are back.
      unawaited(Future(() async {
        for (var i = 0; i < 120 && _jobs.keys.any((h) => _engine!.getFiles(_ids[h]!).isEmpty); i++) {
          await Future.delayed(const Duration(seconds: 1));
        }
        for (final h in _jobs.keys) {
          final files = _engine!.getFiles(_ids[h]!);
          if (files.isEmpty) continue;
          _engine!.setFilePriorities(_ids[h]!, [for (final f in files) _jobs[h]!.files.contains(f.index) ? 4 : 0]);
        }
      }));
      Diag.log('torrent', 'jobs', {'count': _jobs.length});
    } catch (e) {
      Diag.log('torrent', 'jobs-failed', {'error': '$e'});
    }
  }

  Future<void> _saveJobs() async {
    try {
      // No file when nothing is kept: the next start then clears what was only watched.
      if (_jobs.isEmpty) {
        if (await _jobsFile.exists()) await _jobsFile.delete();
        return;
      }
      await _jobsFile.writeAsString(jsonEncode([for (final j in _jobs.values) j.toJson()]));
    } catch (_) {}
  }

  @override
  void dispose() {
    _updates?.cancel();
    super.dispose();
  }
}


/// Not one peer came for a release: the network (often a VPN) doesn't let torrents through.
class NoPeers implements Exception {
  const NoPeers();

  @override
  String toString() => 'ни одного пира';
}

/// The torrent as one more player: finds the release of this very title (by its name, the year
/// for a film, the season for a series), picks the file of the episode in it, and gives the
/// engine's local address for it. Nothing to search by hand.
class TorrentAuto {
  /// The release that worked, per title and season, so the next episode doesn't search again.
  static final _picked = <String, TorrentRelease>{};
  static final _files = <String, List<FileInfo>>{};

  /// Streams open per release; a release nobody watches is let go after a while.
  static final _users = <String, int>{};

  static String _norm(String s) =>
      s.toLowerCase().replaceAll('ё', 'е').replaceAll(RegExp(r'[^a-zа-я0-9]+'), '');

  /// 1080p first, then 720p, then 4K (heavy), then the rest.
  static int _qualityRank(int q) => switch (q) { 1080 => 0, 720 => 1, 2160 => 2, 480 => 3, _ => 4 };

  /// Releases of this title (not of one with a similar name), the likeliest first.
  static Future<List<TorrentRelease>> candidates(String title, String year, int season) async {
    final y = season == 0 ? year : '';
    final found = await Torrents.shared.search(title, year: y);
    // Older releases are often named by the original title only: search by it too, taken from
    // the releases of exactly this title.
    final want = _norm(title);
    final originals = <String, int>{};
    for (final r in found) {
      if (_norm(r.name) == want && r.originalBase.isNotEmpty && _norm(r.originalBase) != want) {
        originals.update(r.originalBase, (n) => n + 1, ifAbsent: () => 1);
      }
    }
    final original = originals.isEmpty ? '' : (originals.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).first.key;
    var all = found;
    if (original.isNotEmpty) {
      try {
        final more = await Torrents.shared.search(original, year: y);
        final seen = {for (final r in found) r.hash};
        all = [...found, ...more.where((r) => seen.add(r.hash))];
      } catch (_) {}
    }
    final out = pick(all, title, season, original: original);
    Diag.log('torrent', 'candidates', {'title': title, 'original': original, 'season': season, 'found': all.length, 'kept': out.length});
    return out;
  }

  /// Of [found], the releases of exactly this title (and season), the likeliest first: a release
  /// of just this season before a pack of many, then 1080p / 720p / 4K / the rest, then seeds.
  static List<TorrentRelease> pick(List<TorrentRelease> found, String title, int season, {String original = ''}) {
    final movie = season == 0;
    final want = _norm(title), orig = _norm(original);
    return found.where((r) {
      final byName = [r.name, r.title.split(RegExp(r' [/(\[]')).first].any((n) => _norm(n) == want);
      final byOriginal = orig.isNotEmpty && _norm(r.originalBase) == orig && (_norm(r.name) == want || r.name.isEmpty);
      if (!byName && !byOriginal) return false;
      if (movie) return r.allSeasons.isEmpty && !r.types.any((t) => t.contains('serial'));
      return r.allSeasons.contains(season) || (r.allSeasons.isEmpty && r.isSeries);
    }).where((r) => r.seeds >= 2).toList()
      ..sort((a, b) {
        final pa = a.allSeasons.length == 1 ? 0 : 1, pb = b.allSeasons.length == 1 ? 0 : 1;
        if (pa != pb) return pa.compareTo(pb);
        final qa = _qualityRank(a.quality), qb = _qualityRank(b.quality);
        if (qa != qb) return qa.compareTo(qb);
        return b.weight.compareTo(a.weight);
      });
  }

  /// The file of episode [number] of [season] among a release's files; for a film the biggest video.
  static FileInfo? fileFor(List<FileInfo> files, int season, String number, {bool seasonPack = false}) {
    final videos = files.where((f) => Torrents.isVideo(f.path)).toList()..sort((a, b) => a.path.compareTo(b.path));
    if (videos.isEmpty) return null;
    if (season == 0) return (List.of(videos)..sort((a, b) => b.size.compareTo(a.size))).first;
    final ep = int.tryParse(RegExp(r'\d+').firstMatch(number)?.group(0) ?? '');
    if (ep == null) return null;
    (int?, int?) parse(String path) {
      final n = path.split('/').last;
      final full = RegExp(r'[Ss](\d{1,2})[ ._-]?[EeЕе](\d{1,3})').firstMatch(n) ??
          RegExp(r'(?<![0-9])(\d{1,2})[xх](\d{1,3})(?![0-9])').firstMatch(n);
      if (full != null) return (int.parse(full.group(1)!), int.parse(full.group(2)!));
      final only = RegExp(r'(?:[EeЕе]|[Ss]erie|[Ee]p|[Сс]ерия)[ ._-]?(\d{1,3})(?![0-9])').firstMatch(n) ??
          RegExp(r'^(\d{1,3})(?![0-9])').firstMatch(n);
      return (null, only == null ? null : int.parse(only.group(1)!));
    }
    // Season from the folder when the name has none ("Season 5/03.mkv").
    int? folderSeason(String path) {
      final parts = path.split('/');
      for (final p in parts.take(parts.length - 1).toList().reversed) {
        final m = RegExp(r'(?:[Ss]eason|[Сс]езон|^[Ss])[ ._-]?(\d{1,2})').firstMatch(p);
        if (m != null) return int.parse(m.group(1)!);
      }
      return null;
    }

    for (final f in videos) {
      final (s, e) = parse(f.path);
      final fs = s ?? folderSeason(f.path);
      if (e == ep && (fs == season || (fs == null && seasonPack))) return f;
    }
    // A pack of one season with names that say nothing: by order.
    if (seasonPack && videos.length >= ep && videos.every((f) => parse(f.path).$2 == null)) return videos[ep - 1];
    return null;
  }

  /// A local address that plays episode [number] of [season] ([season] 0: the film).
  /// What finding the video is doing now, for the player to show.
  static final status = ValueNotifier<String>('');

  /// Nobody gave a file list for 20 s: said so, instead of counting peers. A VPN that drops torrents
  /// still "connects" to every address, so the count grew while nothing could come (30.12).
  static bool _stuck = false;

  /// The releases found per title and season (for the quality menu).
  static final _lists = <String, List<TorrentRelease>>{};

  static final _streamFile = <int, int>{};
  static final _releases = <String, TorrentRelease>{};

  /// The file a stream plays and its release (a download keeps that file).
  static int? fileOf(int stream) => _streamFile[stream];
  static TorrentRelease? releaseOf(String hash) => _releases[hash];

  /// The quality of the release a stream plays, by its hash.
  static final qualityOf = <String, int>{};

  /// Finds the releases of this title and season and gives their qualities (the download sheet).
  static Future<List<int>> findQualities(MediaItem media, int season) async {
    final all = await candidates(media.title, media.year, season);
    _lists['${media.url}|$season'] = all;
    for (final r in all) {
      qualityOf[r.hash] = r.quality;
    }
    return qualities(media, season);
  }

  static final _warmed = <String>{};

  /// A film plays from the site's players: releases found ahead must not take the line. A dozen of
  /// them called hundreds of peers at once, and through a VPN of 115 KB/s no player could start
  /// (26.12). Those without a list of files yet are let go; those with one wait paused.
  static bool _away = false;
  static void stepAside() {
    _away = true;
    final n = Torrents.shared._hush(_users);
    if (n > 0) Diag.log('torrent', 'aside', {'releases': n});
  }

  /// No film plays, or TORRENT was picked.
  static void comeBack() => _away = false;

  /// How many releases are asked at once.
  static final _width = Platform.isIOS || Platform.isAndroid ? 4 : 8;

  /// While a title's page is looked at: its releases for [season] found and the best few given
  /// their file lists ahead (nothing downloads: no file is wanted yet). Pressing play then skips
  /// the 20-85 s of search and metadata, and the release with the most seeds wins instead of the
  /// one that answered first (a 6-seed one played while the 550-seed one came 85 s late, 15.12).
  static Future<void> warm(MediaItem media, int season) async {
    if (!Torrents.supported || _away || !_warmed.add('${media.url}|$season')) return;
    try {
      if (!await Torrents.shared.start()) return;
      final all = await candidates(media.title, media.year, season);
      _lists['${media.url}|$season'] = all;
      for (final r in all) {
        qualityOf[r.hash] = r.quality;
      }
      // What a tracker claims says little: its people often can't be reached (25.12: the four with
      // the most, up to 123, were silent while a tenth one answered in 3 s). So more are asked in
      // turns, until a few have answered.
      final top = ([...all]..sort((a, b) => b.weight.compareTo(a.weight))).take(_width * 3).toList();
      Diag.log('torrent', 'warm', {'title': media.title, 'season': season, 'found': all.length, 'top': top.map((r) => r.seeds).toList()});
      var answered = 0;
      for (var at = 0; at < top.length && answered < 3 && !_away; at += _width) {
        for (final r in top.skip(at).take(_width)) {
          unawaited(Torrents.shared.open(r).then((files) {
            answered++;
            _files[r.hash] = files;
            // Not played within 10 minutes: let go.
            Timer(const Duration(minutes: 10), () {
              if (!Torrents.shared._jobs.containsKey(r.hash) && !_users.containsKey(r.hash)) Torrents.shared.remove(r.hash);
            });
          }, onError: (Object _) {}));
        }
        for (var s = 0; s < 12 && answered < 3 && !_away; s++) {
          await Future.delayed(const Duration(seconds: 1));
        }
      }
    } catch (e) {
      _warmed.remove('${media.url}|$season');
      Diag.log('torrent', 'warm-failed', {'error': '$e'});
    }
  }

  /// The dubs the found releases of this title and season have, the most common first.
  static List<String> dubs(MediaItem media, int season) {
    final l = _lists['${media.url}|$season'] ?? const <TorrentRelease>[];
    final count = <String, int>{}, shown = <String, String>{};
    for (final r in l) {
      for (final d in r.dubs) {
        final k = d.toLowerCase();
        count[k] = (count[k] ?? 0) + 1;
        shown.putIfAbsent(k, () => d);
      }
    }
    final keys = count.keys.toList()..sort((a, b) => count[b]!.compareTo(count[a]!));
    return [for (final k in keys) shown[k]!];
  }

  /// The qualities the found releases of this title and season come in, best first.
  static List<int> qualities(MediaItem media, int season) {
    final l = _lists['${media.url}|$season'] ?? const [];
    return (l.map((r) => r.quality).where((q) => q > 0).toSet().toList()..sort((a, b) => b.compareTo(a)));
  }

  /// Films [line] bits a second keeps up with go first (taken as 100 minutes long); when none does,
  /// the lightest. A 9.4 GB one was given to a line of 2 Mbit/s and never started (27.12).
  static List<TorrentRelease> lightFirst(List<TorrentRelease> all, int line) {
    bool sized(TorrentRelease r) => r.size > 0 && r.quality >= 480;
    final fit = [for (final r in all) if (sized(r) && r.size * 8 / 6000 <= line) r];
    if (fit.isNotEmpty) return [...fit, ...all.where((r) => !fit.contains(r))];
    final known = all.where(sized).toList()..sort((a, b) => a.size.compareTo(b.size));
    return [...known, ...all.where((r) => !known.contains(r))];
  }

  /// [quality]: the one picked in the menu; its releases go first (the others after, if none answers).
  /// [dub]: the one picked for a download; releases that have it go first.
  /// [not]: releases found silent before, not to be given again.
  /// [line]: bits a second a slow line carries; a film that fits it goes first.
  static Future<({String url, int stream, String hash})> open(MediaItem media, int season, String number, {int? quality, String? dub, Set<String> not = const {}, int? line, bool Function()? gone}) async {
    comeBack();
    if (!await Torrents.shared.start()) throw Exception('Торрент на этом устройстве пока не работает');
    await Torrents.shared._dhtByIp();
    // The network may have changed since (the VPN on or off).
    if (Platform.isIOS || Platform.isAndroid) await Torrents.shared._bindOut();
    final light = line != null && season == 0 && quality == null && dub == null;
    final key = '${media.url}|$season|${quality ?? ''}|${dub ?? ''}${light ? '|light' : ''}';
    final tried = <String>{...not};
    Future<({String url, int stream, String hash})?> tryRelease(TorrentRelease r) async {
      tried.add(r.hash);
      try {
        final files = _files[r.hash] ?? await Torrents.shared.open(r, timeout: const Duration(seconds: 100));
        _files[r.hash] = files;
        final f = fileFor(files, season, number, seasonPack: r.allSeasons.length == 1);
        if (f == null) {
          Diag.log('torrent', 'no-file', {'release': r.title, 'season': season, 'episode': number});
          return null;
        }
        final s = Torrents.shared.watch(r.hash, f.index);
        _streamFile[s.id] = f.index;
        _releases[r.hash] = r;
        _users[r.hash] = (_users[r.hash] ?? 0) + 1;
        Diag.log('torrent', 'picked', {'release': r.title, 'file': f.path, 'seeds': r.seeds});
        return (url: s.url, stream: s.id, hash: r.hash);
      } catch (e) {
        Diag.log('torrent', 'release-failed', {'release': r.title, 'error': '$e'});
        return null;
      }
    }

    final known = _picked[key];
    if (known != null && !not.contains(known.hash) && (quality == null || known.quality == quality)) {
      final got = await tryRelease(known);
      if (got != null) return got;
    }
    _stuck = false;
    status.value = 'Ищу раздачи…';
    final all = await candidates(media.title, media.year, season);
    if (all.isNotEmpty) status.value = 'Нашлось раздач: ${all.length}, жду пиров…';
    _lists['${media.url}|$season'] = all;
    for (final r in all) {
      qualityOf[r.hash] = r.quality;
    }
    final byQuality = quality == null ? (light ? lightFirst(all, line) : all) : [...all.where((r) => r.quality == quality), ...all.where((r) => r.quality != quality)];
    final ordered = dub == null ? byQuality : [...byQuality.where((r) => r.hasDub(dub)), ...byQuality.where((r) => !r.hasDub(dub))];
    if (dub != null) Diag.log('torrent', 'dub', {'asked': dub, 'with': all.where((r) => r.hasDub(dub)).length});
    final list = ordered.where((r) => !tried.contains(r.hash)).take(_width * 3).toList();
    // A few at once. The quality picked in the menu is tried on its own first: mixed with others
    // a 4K release with 2 peers lost to a 1080p one with 38.
    final groups = <List<TorrentRelease>>[];
    void chunk(List<TorrentRelease> l) {
      for (var i = 0; i < l.length; i += _width) {
        groups.add(l.skip(i).take(_width).toList());
      }
    }
    if (quality != null || dub != null) {
      // The quality and dub asked for, on their own first.
      final picked = ordered
          .where((r) => !tried.contains(r.hash) && (quality == null || r.quality == quality) && (dub == null || r.hasDub(dub)))
          .take(_width)
          .toList();
      chunk(picked);
      chunk(list.where((r) => !picked.contains(r)).toList());
    } else {
      chunk(list);
    }
    // The groups join one after another while nobody has answered; the earlier ones go on trying.
    // Waiting out each silent release (45 s) before the next ones made a minute and more of nothing.
    final running = <TorrentRelease>[];
    final results = <String, ({String url, int stream, String hash})?>{};
    String? decided;
    var next = 0;
    final joined = Stopwatch()..start();
    final began = Stopwatch()..start();
    final open = Stopwatch();
    int peersOf(({String url, int stream, String hash}) g) => Torrents.shared.peersOf(g.hash);
    List<({String url, int stream, String hash})> answered() => [for (final g in results.values) if (g != null) g];
    while (true) {
      if (gone?.call() ?? false) {
        decided = '';
        answered().forEach(close);
        throw Exception('ушли');
      }
      final got = answered();
      if (got.isNotEmpty && !open.isRunning) open.start();
      if (got.isEmpty && !_stuck && list.isNotEmpty && began.elapsed.inSeconds >= 20) {
        _stuck = true;
        Diag.log('torrent', 'stuck', {'asked': running.length});
        status.value = 'Раздачи не отвечают: сеть или VPN не пропускает торрент. Жду ещё, но быстрее будет другой плеер';
      }
      // One that has its files but nobody connected is waited for a little: others may be alive.
      if (got.any((g) => peersOf(g) > 0) || open.elapsed.inSeconds >= 10) break;
      final silent = results.length == running.length;
      if (next == groups.length && silent) break;
      // The quality or dub asked for has longer to itself.
      final alone = Duration(seconds: next == 1 && (quality != null || dub != null) ? 25 : 12);
      if (next < groups.length && (next == 0 || silent || joined.elapsed >= alone)) {
        for (final r in groups[next++]) {
          running.add(r);
          unawaited(tryRelease(r).then((got) {
            // Answered after the choice: let go, or it downloaded its start beside the one playing
            // (a release with 550 seeds came 50 s late and took bandwidth, 15.12).
            if (decided != null) {
              if (got != null && got.hash != decided) close(got);
              return;
            }
            results[r.hash] = got;
          }));
        }
        joined.reset();
      }
      await Future.delayed(const Duration(milliseconds: 300));
    }
    // The first that answered may have few peers while another is a moment behind with many: a few
    // seconds for the rest (at 5 one with 550 seeds came 3 s late and one with 6 peers played, 14.12).
    if (answered().isNotEmpty) {
      final until = DateTime.now().add(const Duration(seconds: 8));
      while (results.length < running.length && DateTime.now().isBefore(until)) {
        await Future.delayed(const Duration(milliseconds: 300));
      }
    }
    TorrentRelease releaseFor(({String url, int stream, String hash}) g) => running.firstWhere((r) => r.hash == g.hash);
    // What really comes counts: the speed so far and the seeds connected; the tracker's number only
    // between equals. The quality wanted (the first in order) goes before others while it is alive.
    // A Remux (30+ GB, 30 Mbit/s and more) only when nothing lighter has a few peers: at
    // 100-300 KB/s it took 80 s to start and stalled after.
    final wanted = quality ?? (ordered.isEmpty ? 0 : ordered.first.quality);
    int score(({String url, int stream, String hash}) g) {
      final r = releaseFor(g);
      final kbs = (Torrents.shared.stateOf(g.hash)['kbs'] as int?) ?? 0;
      var n = kbs ~/ 5 + Torrents.shared.seedsOf(g.hash) * 20 + peersOf(g) * 2;
      if (light) {
        // The lighter, the better: its place in the order.
        n = n * 10 ~/ (1 + ordered.indexOf(r));
      } else if (r.quality == wanted) {
        n *= 3;
      }
      if (dub != null && r.hasDub(dub)) n *= 3;
      if (r.title.toLowerCase().contains('remux')) n ~/= 5;
      return n * 100 + min(r.seeds, 99);
    }
    final alive = answered()..sort((a, b) => score(b).compareTo(score(a)));
    final win = alive.firstOrNull;
    decided = win?.hash ?? '';
    if (win != null) {
      Diag.log('torrent', 'chosen', {...Torrents.shared.stateOf(win.hash), 'of': alive.length, 'asked': running.length});
      for (final g in alive.skip(1)) {
        close(g);
      }
      // Remembered for this quality only when it is that quality: a 1080p release kept under
      // "4K" was then given at once for every 4K ask.
      final r = releaseFor(win);
      if (quality == null || r.quality == quality) _picked[key] = r;
      if (quality != null && r.quality != quality) {
        Diag.log('torrent', 'quality-fallback', {'asked': quality, 'got': r.quality});
      }
      return win;
    }
    throw Exception(list.isEmpty ? 'раздачи этого ${season == 0 ? 'фильма' : 'сезона'} не нашлось'
        : 'ни одного пира у раздач: сеть не пускает торрент (часто это VPN режет трекеры, попробуй без него)');
  }

  /// The stream is no longer needed; the release goes some minutes after its last stream.
  static void close(({String url, int stream, String hash}) s) {
    Torrents.shared.stopWatching(StreamInfo(
        id: s.stream, torrentId: 0, fileIndex: 0, url: s.url, fileSize: 0, readHead: 0,
        streamState: StreamState.idle, bufferSeconds: 0, bufferPieces: 0, readaheadWindow: 0, activePeers: 0, downloadRate: 0), s.hash);
    final n = (_users[s.hash] ?? 1) - 1;
    _users[s.hash] = n;
    if (n > 0) return;
    Timer(const Duration(minutes: 10), () {
      if ((_users[s.hash] ?? 0) > 0 || Torrents.shared.jobs.containsKey(s.hash)) return;
      _users.remove(s.hash);
      _files.remove(s.hash);
      Torrents.shared.remove(s.hash);
    });
  }
}
