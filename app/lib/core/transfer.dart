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
    Realtime.shared.deviceInfo = () => (name, _localIP ?? '', port);
    Realtime.shared.onDevice = (device, n, host, p) {
      if (p <= 0 || host.isEmpty) return;
      final old = peers[device];
      if (old == null || old.host != host || old.port != p) Diag.log('transfer', 'account-peer', {'name': n, 'host': host, 'port': p});
      peers[device] = Peer(device: device, name: n, host: host, port: p, seen: DateTime.now());
      notifyListeners();
    };
  }

  String? _localIP;

  Future<void> _refreshIP() async {
    try {
      final list = await NetworkInterface.list(type: InternetAddressType.IPv4);
      String? best;
      var rank = 9;
      for (final iface in list) {
        for (final a in iface.addresses) {
          final ip = a.address;
          if (!(ip.startsWith('192.168.') || ip.startsWith('10.') || ip.startsWith('172.'))) continue;
          final n = iface.name.toLowerCase();
          final r = n == 'en0' || n.startsWith('wlan') || n.contains('wi-fi') ? 0 : n.startsWith('en') || n.startsWith('eth') ? 1 : 2;
          if (r < rank) {
            rank = r;
            best = ip;
          }
        }
      }
      _localIP = best;
    } catch (_) {}
  }

  List<Peer> get visiblePeers {
    final fresh = DateTime.now().subtract(const Duration(minutes: 2));
    return peers.values.where((p) => p.seen.isAfter(fresh)).toList()..sort((a, b) => a.name.compareTo(b.name));
  }

  Future<void> start() async {
    if (_server != null) return;
    await _refreshIP();
    try {
      _server = await HttpServer.bind(InternetAddress.anyIPv4, 0, shared: false);
      _server!.listen(_handle, onError: (_) {});
      Diag.log('transfer', 'server', {'port': port, 'ip': _localIP});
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
      if (resp.statusCode != 200) throw Exception('Другое устройство не приняло запрос. Открой на нём KinoGo.');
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

  void _tick() {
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
