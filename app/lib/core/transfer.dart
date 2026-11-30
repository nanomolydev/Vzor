import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'account.dart';
import 'diag.dart';
import 'downloads.dart';

class Peer {
  Peer({required this.device, required this.name, required this.host, required this.port, required this.seen});
  final String device, name, host;
  final int port;
  final DateTime seen;
  String get base => 'http://$host:$port';
}

/// Incoming offer from someone else's device; offers from our own account are taken without asking.
class Offer {
  Offer({required this.sender, required this.base, required this.pin, required this.files, this.account});
  final String sender, base, pin;
  final List<Map<String, dynamic>> files;
  final String? account;
  int get totalBytes => files.fold(0, (a, f) => a + ((f['size'] as num?)?.toInt() ?? 0));
}

class Outgoing {
  Outgoing(this.peer, this.total, this.startBytes);
  final String peer;
  int total;
  final int startBytes;
  int sent = 0;
  double speed = 0;
  DateTime lastActivity = DateTime.now();
  DateTime? finished;
  double get fraction => total > 0 ? min(sent / total, 1) : 0;
}

class TransferServer extends ChangeNotifier {
  TransferServer._();
  static final shared = TransferServer._();

  HttpServer? _server;
  String pin = '';
  String name = '';
  int sentBytes = 0;
  final peers = <String, Peer>{};
  Offer? incoming;
  Offer? autoReceived;
  Outgoing? outgoing;
  Timer? _ticker;
  int _lastSent = 0;

  int get port => _server?.port ?? 0;

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    name = prefs.getString('transfer.name') ?? '';
    if (name.isEmpty) {
      final host = Platform.localHostname.split('.').first;
      final kind = Platform.isIOS
          ? 'iPhone'
          : Platform.isAndroid
              ? 'Android'
              : Platform.isMacOS
                  ? 'Mac'
                  : Platform.isWindows
                      ? 'Windows'
                      : 'Linux';
      name = '${host.isEmpty || host == 'localhost' ? kind : host} · ${Random().nextInt(90) + 10}';
      prefs.setString('transfer.name', name);
    }
    pin = (Random.secure().nextInt(9000) + 1000).toString();
    Realtime.shared.deviceInfo = () => (name, _localIPs.firstOrNull ?? '', port, _localIPs);
    Realtime.shared.onDevice = (device, n, hosts, p) {
      if (p <= 0 || hosts.isEmpty) return;
      _learn(device, n, hosts, p);
    };
  }

  /// The well-known port, so devices can find each other by scanning the local network.
  static const lanPort = 47810;

  /// Every address this device has on a local network, best first: Wi-Fi, then a hotspot it
  /// shares itself (iPhone bridge100, Android ap0/swlan0), then cable and the rest. Cellular and VPN
  /// interfaces are skipped: nobody nearby can reach them.
  List<String> _localIPs = [];

  static final _skip = RegExp(r'^(lo|pdp_ip|rmnet|ccmni|clat|v4-|utun|ipsec|tun|ppp|awdl|llw|gif|stf|anpi|docker|veth|br-|virbr|vmnet|vboxnet|zt|tailscale|wg)');

  static bool _private(String ip) {
    if (ip.startsWith('192.168.') || ip.startsWith('10.') || ip.startsWith('169.254.')) return true;
    if (ip.startsWith('172.')) {
      final b = int.tryParse(ip.split('.')[1]) ?? 0;
      return b >= 16 && b <= 31;
    }
    return false;
  }

  Future<void> _refreshIP() async {
    try {
      final list = await NetworkInterface.list(type: InternetAddressType.IPv4);
      final ranked = <(int, String)>[];
      for (final iface in list) {
        final n = iface.name.toLowerCase();
        if (_skip.hasMatch(n)) continue;
        for (final a in iface.addresses) {
          final ip = a.address;
          if (!_private(ip)) continue;
          final r = ip.startsWith('169.254.')
              ? 5
              : n == 'en0' || n.startsWith('wlan0') || n.contains('wi-fi') || n.contains('wireless')
                  ? 0
                  : n.startsWith('bridge') || n.startsWith('ap') || n.startsWith('swlan') || n.startsWith('wlan') || n.contains('hotspot')
                      ? 1
                      : n.startsWith('en') || n.startsWith('eth') || n.contains('ethernet')
                          ? 2
                          : 3;
          ranked.add((r, ip));
        }
      }
      ranked.sort((a, b) => a.$1.compareTo(b.$1));
      final ips = [for (final x in ranked) x.$2];
      if (ips.join(',') != _localIPs.join(',')) {
        _localIPs = ips;
        Diag.log('transfer', 'addresses', {'ips': ips});
        Realtime.shared.announce();
      }
    } catch (_) {}
  }

  /// Another device told us its addresses: keep the first one we can actually reach.
  Future<void> _learn(String device, String n, List<String> hosts, int p) async {
    var host = hosts.first;
    if (hosts.length > 1) {
      final reached = await Future.wait(hosts.map((h) => _hello(h, p).then((ok) => ok == null ? null : h)));
      host = reached.whereType<String>().firstOrNull ?? host;
    }
    final old = peers[device];
    if (old == null || old.host != host || old.port != p) {
      Diag.log('transfer', 'peer', {'name': n, 'host': host, 'port': p, 'offered': hosts.length});
    }
    peers[device] = Peer(device: device, name: n, host: host, port: p, seen: DateTime.now());
    notifyListeners();
  }

  static Future<Map?> _hello(String host, int port, [Duration timeout = const Duration(milliseconds: 1500)]) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final req = await client.getUrl(Uri.parse('http://$host:$port/hello')).timeout(timeout);
      final resp = await req.close().timeout(timeout);
      if (resp.statusCode != 200) return null;
      final j = jsonDecode(await utf8.decoder.bind(resp).join());
      return j is Map && j['app'] == 'vzor' ? j : null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  bool scanning = false;

  /// Finds Vzor on the same local network without the cloud: works on a hotspot without internet,
  /// a home router, a cable, whatever connects the devices. Probes every address of each local /24.
  Future<void> scan() async {
    if (scanning) return;
    scanning = true;
    notifyListeners();
    try {
      await start();
      await _refreshIP();
      final mine = _localIPs.where((ip) => !ip.startsWith('169.254.')).toSet();
      final targets = <String>{};
      for (final ip in mine) {
        final pre = ip.substring(0, ip.lastIndexOf('.') + 1);
        for (var i = 1; i < 255; i++) {
          final t = '$pre$i';
          if (!mine.contains(t)) targets.add(t);
        }
      }
      final list = targets.toList();
      var next = 0;
      Future<void> worker() async {
        while (next < list.length) {
          final h = list[next++];
          final j = await _hello(h, lanPort, const Duration(milliseconds: 800));
          if (j == null || j['device'] == Realtime.shared.deviceID) continue;
          final p = (j['port'] as num?)?.toInt() ?? lanPort;
          peers['${j['device']}'] = Peer(device: '${j['device']}', name: '${j['name'] ?? h}', host: h, port: p, seen: DateTime.now());
          Diag.log('transfer', 'scan-found', {'host': h, 'name': j['name']});
          notifyListeners();
        }
      }

      await Future.wait(List.generate(48, (_) => worker()));
    } finally {
      scanning = false;
      notifyListeners();
    }
  }

  List<Peer> get visiblePeers {
    final fresh = DateTime.now().subtract(const Duration(minutes: 2));
    return peers.values.where((p) => p.seen.isAfter(fresh)).toList()..sort((a, b) => a.name.compareTo(b.name));
  }

  Future<void> start() async {
    if (_server != null) return;
    await _refreshIP();
    try {
      try {
        _server = await HttpServer.bind(InternetAddress.anyIPv4, lanPort, shared: false);
      } catch (_) {
        _server = await HttpServer.bind(InternetAddress.anyIPv4, 0, shared: false);
      }
      _server!.listen(_handle, onError: (_) {});
      Diag.log('transfer', 'server', {'port': port, 'ips': _localIPs});
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
      Realtime.shared.announce(ask: true);
    } catch (e) {
      Diag.log('transfer', 'server-failed', {'error': '$e'});
    }
    notifyListeners();
  }

  Future<void> stop() async {
    _ticker?.cancel();
    _ticker = null;
    await _server?.close(force: true);
    _server = null;
  }

  List<Map<String, dynamic>> _catalog() {
    final out = <Map<String, dynamic>>[];
    final list = DownloadCenter.shared.items;
    for (var i = 0; i < list.length; i++) {
      final it = list[i];
      if (it.state != DownloadState.done) continue;
      final f = DownloadCenter.shared.file(it);
      if (!f.existsSync()) continue;
      out.add({'index': i, 'item': it.toJson(), 'size': f.lengthSync()});
    }
    return out;
  }

  Future<void> _handle(HttpRequest req) async {
    final r = req.response;
    try {
      final path = req.uri.path;
      if (path == '/hello') {
        r.headers.contentType = ContentType.json;
        r.write(jsonEncode({'app': 'vzor', 'device': Realtime.shared.deviceID, 'name': name, 'port': port}));
        return;
      }
      if (req.method == 'POST' && path == '/offer') {
        final body = jsonDecode(await utf8.decoder.bind(req).join()) as Map;
        final host = req.connectionInfo?.remoteAddress.address ?? '';
        final offer = Offer(
          sender: '${body['sender'] ?? 'Устройство'}',
          base: 'http://$host:${body['port']}',
          pin: '${body['pin']}',
          files: (body['files'] as List).cast<Map>().map((m) => m.cast<String, dynamic>()).toList(),
          account: body['account'] as String?,
        );
        _received(offer);
        r.write('ok');
        return;
      }
      if (path == '/diag') {
        final key = Account.shared.session?.userID;
        if (key == null || req.uri.queryParameters['key'] != key) {
          r.statusCode = 401;
          return;
        }
        r.headers.contentType = ContentType.text;
        r.write(await Diag.export());
        return;
      }
      if (req.uri.queryParameters['pin'] != pin) {
        r.statusCode = 401;
        r.write('wrong pin');
        return;
      }
      if (path == '/catalog') {
        r.headers.contentType = ContentType.json;
        r.write(jsonEncode(_catalog()));
        return;
      }
      final m = RegExp(r'^/file/(\d+)$').firstMatch(path);
      if (m != null) {
        final idx = int.parse(m.group(1)!);
        final list = DownloadCenter.shared.items;
        if (idx >= list.length) {
          r.statusCode = 404;
          return;
        }
        final f = DownloadCenter.shared.file(list[idx]);
        final size = f.lengthSync();
        var start = 0, end = size - 1;
        final range = req.headers.value('range');
        if (range != null && range.startsWith('bytes=')) {
          final spec = range.substring(6).split('-');
          start = int.tryParse(spec[0]) ?? 0;
          if (spec.length > 1 && spec[1].isNotEmpty) end = min(int.parse(spec[1]), size - 1);
          if (start >= size) {
            r.statusCode = 416;
            r.headers.set('Content-Range', 'bytes */$size');
            return;
          }
          r.statusCode = 206;
          r.headers.set('Content-Range', 'bytes $start-$end/$size');
        }
        r.headers.contentType = ContentType('video', 'mp4');
        r.headers.set('Accept-Ranges', 'bytes');
        r.contentLength = end - start + 1;
        await r.addStream(f.openRead(start, end + 1).map((chunk) {
          sentBytes += chunk.length;
          return chunk;
        }));
        return;
      }
      r.statusCode = 404;
    } catch (e) {
      r.statusCode = 500;
    } finally {
      try {
        await r.close();
      } catch (_) {}
    }
  }

  void _received(Offer offer) {
    final mine = offer.account != null && offer.account == Account.shared.session?.userID;
    Diag.log('transfer', 'offer-received', {'files': offer.files.length, 'from': offer.sender, 'auto': mine});
    if (mine) {
      DownloadCenter.shared.enqueueTransfer(offer.files, offer.base, offer.pin);
      autoReceived = offer;
    } else {
      incoming ??= offer;
    }
    notifyListeners();
  }

  void accept() {
    final o = incoming;
    if (o != null) DownloadCenter.shared.enqueueTransfer(o.files, o.base, o.pin);
    incoming = null;
    notifyListeners();
  }

  void decline() {
    incoming = null;
    notifyListeners();
  }

  /// Offers finished downloads to [peer]; it starts pulling them right away.
  Future<void> send(List<DownloadItem> items, Peer peer) async {
    await start();
    final ids = items.map((i) => i.id).toSet();
    final files = _catalog().where((f) => ids.contains((f['item'] as Map)['id'])).toList();
    if (files.isEmpty) throw Exception('Нечего отправлять: выбери скачанные файлы');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.postUrl(Uri.parse('${peer.base}/offer'));
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode({
        'sender': name,
        'port': port,
        'pin': pin,
        'files': files,
        'account': Account.shared.session?.userID,
      })));
      final resp = await req.close().timeout(const Duration(seconds: 10));
      await resp.drain<void>();
      if (resp.statusCode != 200) throw Exception('Другое устройство не приняло запрос. Открой на нём Vzor.');
    } finally {
      client.close();
    }
    final total = files.fold<int>(0, (a, f) => a + (f['size'] as int));
    if (outgoing != null && outgoing!.finished == null) {
      outgoing!.total += total;
    } else {
      outgoing = Outgoing(peer.name, total, sentBytes);
    }
    Diag.log('transfer', 'offer-sent', {'files': files.length, 'to': peer.name});
    notifyListeners();
  }

  int _ticks = 0;

  void _tick() {
    if (++_ticks % 15 == 0) _refreshIP();
    final o = outgoing;
    final delta = sentBytes - _lastSent;
    _lastSent = sentBytes;
    if (o == null) return;
    o.speed = o.speed == 0 ? delta.toDouble() : o.speed * 0.6 + delta * 0.4;
    o.sent = min(o.total, sentBytes - o.startBytes);
    if (delta > 0) o.lastActivity = DateTime.now();
    if (o.sent >= o.total) o.finished ??= DateTime.now();
    final f = o.finished;
    if ((f != null && DateTime.now().difference(f).inSeconds > 4) ||
        (f == null && DateTime.now().difference(o.lastActivity).inSeconds > 90)) {
      outgoing = null;
    }
    notifyListeners();
  }
}
