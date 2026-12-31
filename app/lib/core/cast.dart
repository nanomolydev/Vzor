import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import 'cast_server.dart';
import 'diag.dart';

/// A TV found in the home network.
class CastDevice {
  CastDevice({required this.name, required this.address, required this.own, this.av, this.volume, this.port = 8009});
  final String name;
  final InternetAddress address;

  /// This device's address in the same network.
  final InternetAddress own;

  /// DLNA: where the player and the volume are told what to do; null for a Chromecast.
  final Uri? av, volume;
  final int port;

  bool get chromecast => av == null;
  String get kind => chromecast ? 'Chromecast' : 'DLNA';
}

/// What to show: [url] is one of the app's own servers' or a file; [file]: the same film as a plain
/// file, for sets that know no lists.
class CastFilm {
  const CastFilm({required this.url, this.file, required this.title, this.poster = '', this.duration = Duration.zero});
  final String url;
  final String? file;
  final String title, poster;
  final Duration duration;
}

class CastError implements Exception {
  const CastError(this.text);
  final String text;
  @override
  String toString() => text;
}

/// Looks for TVs: DLNA sets answer a call to everybody (and one to each address, as iPhones are not
/// let call everybody), Chromecasts listen on a port of theirs.
class CastFinder {
  static final _tunnel = RegExp(r'^(utun|tun|tap|ppp|wg|ipsec|lo|awdl|llw|bridge|docker|veth|vmnet)', caseSensitive: false);

  /// This device's addresses in home networks. Not the VPN's: it answers for every address there is.
  static Future<List<InternetAddress>> ownAddresses() async => [
        for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4))
          if (!_tunnel.hasMatch(i.name))
            for (final a in i.addresses)
              if (isHome(a.address)) a,
      ];

  @visibleForTesting
  static bool isHome(String ip) {
    final p = ip.split('.').map(int.parse).toList();
    return p[0] == 10 || p[0] == 192 && p[1] == 168 || p[0] == 172 && p[1] >= 16 && p[1] < 32;
  }

  /// Calls [found] for each TV; ends in about 8 s.
  static Future<void> run(void Function(CastDevice) found) async {
    final own = await ownAddresses();
    Diag.log('cast', 'look', {'networks': own.length});
    final seen = <String>{};
    void add(CastDevice d) {
      if (seen.add('${d.address.address}|${d.kind}')) {
        Diag.log('cast', 'found', {'kind': d.kind, 'name': d.name});
        found(d);
      }
    }

    await Future.wait([for (final a in own) ...[_dlna(a, add), _chromecasts(a, add)]]);
  }

  static List<InternetAddress> _neighbours(InternetAddress own) {
    final net = own.address.substring(0, own.address.lastIndexOf('.'));
    return [for (var i = 1; i < 255; i++) if ('$net.$i' != own.address) InternetAddress('$net.$i')];
  }

  static Future<void> _dlna(InternetAddress own, void Function(CastDevice) found) async {
    RawDatagramSocket? s;
    try {
      s = await RawDatagramSocket.bind(own, 0);
      final asked = <String>{};
      final reading = <Future<void>>[];
      s.listen((e) {
        if (e != RawSocketEvent.read) return;
        final d = s?.receive();
        if (d == null) return;
        final link = RegExp(r'^location:\s*(\S+)', caseSensitive: false, multiLine: true).firstMatch(latin1.decode(d.data))?.group(1);
        final u = link == null ? null : Uri.tryParse(link);
        // Only the answerer's own page is read.
        if (u == null || u.scheme != 'http' || u.host != d.address.address || !asked.add(link!)) return;
        reading.add(describe(u, own).then((x) {
          if (x != null) found(x);
        }));
      }, onError: (Object _) {});
      List<int> call(String target) => ascii.encode('M-SEARCH * HTTP/1.1\r\nHOST: 239.255.255.250:1900\r\n'
          'MAN: "ssdp:discover"\r\nMX: 2\r\nST: $target\r\n\r\n');
      const player = 'urn:schemas-upnp-org:device:MediaRenderer:1', transport = 'urn:schemas-upnp-org:service:AVTransport:1';
      for (var turn = 0; turn < 2; turn++) {
        for (final t in [player, transport]) {
          try {
            s.send(call(t), InternetAddress('239.255.255.250'), 1900);
          } catch (_) {}
        }
        for (final (i, n) in _neighbours(own).indexed) {
          try {
            s.send(call(player), n, 1900);
          } catch (_) {}
          // Not all at once: the system drops what does not fit its queue.
          if (i % 32 == 31) await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        await Future<void>.delayed(const Duration(milliseconds: 2500));
      }
      await Future.wait(List.of(reading));
    } catch (e) {
      Diag.log('cast', 'dlna-look-failed', {'error': '$e'});
    } finally {
      s?.close();
    }
  }

  static Future<CastDevice?> describe(Uri page, InternetAddress own) async {
    final c = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(seconds: 3);
    try {
      final r = await (await c.getUrl(page)).close().timeout(const Duration(seconds: 4));
      final x = await utf8.decoder.bind(r).join().timeout(const Duration(seconds: 4));
      final (name, av, volume) = read(x, page);
      return av == null ? null : CastDevice(name: name ?? 'Телевизор', address: InternetAddress(page.host), own: own, av: av, volume: volume);
    } catch (_) {
      return null;
    } finally {
      c.close(force: true);
    }
  }

  /// The set's name and its control links, from its own description.
  @visibleForTesting
  static (String?, Uri?, Uri?) read(String xml, Uri page) {
    String? tag(String s, String t) => unescape(RegExp('<$t>\\s*([^<]*?)\\s*</$t>').firstMatch(s)?.group(1));
    final base = Uri.tryParse(tag(xml, 'URLBase') ?? '');
    Uri? control(String service) {
      for (final m in RegExp(r'<service>.*?</service>', dotAll: true).allMatches(xml)) {
        final s = m.group(0)!;
        if (!(tag(s, 'serviceType') ?? '').contains(':$service:')) continue;
        final link = tag(s, 'controlURL');
        final u = link == null ? null : (base != null && base.hasScheme ? base : page).resolve(link);
        if (u != null && u.host == page.host) return u;
      }
      return null;
    }

    return (tag(xml, 'friendlyName'), control('AVTransport'), control('RenderingControl'));
  }

  static String? unescape(String? s) => s
      ?.replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');

  static Future<void> _chromecasts(InternetAddress own, void Function(CastDevice) found) async {
    final left = _neighbours(own);
    Future<void> worker() async {
      while (left.isNotEmpty) {
        final a = left.removeLast();
        SecureSocket? s;
        try {
          final raw = await Socket.connect(a, 8009, sourceAddress: own, timeout: const Duration(milliseconds: 900));
          // A port that only opens (a VPN answers so) is not a Chromecast: it speaks TLS.
          try {
            s = await SecureSocket.secure(raw, onBadCertificate: (_) => true).timeout(const Duration(seconds: 2));
          } catch (_) {
            raw.destroy();
            continue;
          }
          found(CastDevice(name: await _nameOf(a) ?? 'Chromecast ${a.address}', address: a, own: own));
        } catch (_) {
        } finally {
          s?.destroy();
        }
      }
    }

    await Future.wait([for (var i = 0; i < 48; i++) worker()]);
  }

  static Future<String?> _nameOf(InternetAddress a) async {
    final c = HttpClient()
      ..findProxy = ((_) => 'DIRECT')
      ..connectionTimeout = const Duration(seconds: 2);
    try {
      final r = await (await c.getUrl(Uri.parse('http://${a.address}:8008/setup/eureka_info?params=name'))).close().timeout(const Duration(seconds: 3));
      final name = (jsonDecode(await utf8.decoder.bind(r).join()) as Map)['name'];
      return name is String && name.isNotEmpty ? name : null;
    } catch (_) {
      return null;
    } finally {
      c.close(force: true);
    }
  }
}

/// The film playing on a TV now.
class Cast extends ChangeNotifier {
  Cast._(this.device, this.film, this._server);

  static Cast? now;

  final CastDevice device;
  final CastFilm film;
  final CastServer _server;
  late final _Remote _tv;
  Timer? _poll;
  bool _asking = false, _closed = false, _began = false;
  int _misses = 0;

  Duration position = Duration.zero;
  late Duration duration = film.duration;
  bool playing = false, waiting = true, ended = false;
  double? volume;
  String? error;

  static Future<Cast> start(CastDevice d, CastFilm film, Duration at) async {
    await now?.stop();
    final server = await CastServer.start(d.own, d.address);
    final c = Cast._(d, film, server)..position = at;
    now = c;
    Diag.log('cast', 'start', {'kind': d.kind, 'name': d.name, 'at': at.inSeconds});
    try {
      c._tv = d.chromecast ? _Chromecast(c) : _Dlna(c);
      await c._tv.open(at).timeout(const Duration(seconds: 40));
    } catch (e) {
      Diag.log('cast', 'start-failed', {'error': '$e'});
      await c.stop();
      throw e is CastError ? e : CastError('${d.name} не отвечает. Проверь, что телевизор включён и в той же сети Wi-Fi.');
    }
    c._poll = Timer.periodic(const Duration(seconds: 1), (_) => unawaited(c._ask()));
    return c;
  }

  Future<void> _ask() async {
    if (_asking || _closed) return;
    _asking = true;
    try {
      await _tv.ask().timeout(const Duration(seconds: 6));
      _misses = 0;
    } catch (_) {
      if (++_misses == 5) error = 'Связь с телевизором пропала';
    } finally {
      _asking = false;
    }
    if (playing && !_began) {
      _began = true;
      Diag.log('cast', 'plays', {'kind': device.kind, 'at': position.inSeconds});
    }
    if (!_closed) notifyListeners();
  }

  Future<void> _do(Future<void> Function() what) async {
    try {
      await what().timeout(const Duration(seconds: 15));
    } catch (e) {
      Diag.log('cast', 'command-failed', {'error': '$e'});
      if (!_closed) error = 'Телевизор не ответил на команду';
    }
    if (!_closed) notifyListeners();
  }

  Future<void> toggle() => _do(() async {
        final on = !playing;
        await (on ? _tv.play() : _tv.pause());
        playing = on;
      });

  Future<void> seek(Duration to) => _do(() async {
        final d = to < Duration.zero ? Duration.zero : duration > Duration.zero && to > duration ? duration : to;
        waiting = true;
        await _tv.seek(d);
        position = d;
      });

  Future<void> setVolume(double v) => _do(() async {
        volume = v.clamp(0, 1);
        await _tv.setVolume(volume!);
      });

  Future<void> stop() async {
    if (_closed) return;
    _closed = true;
    _poll?.cancel();
    if (now == this) now = null;
    try {
      await _tv.close().timeout(const Duration(seconds: 4));
    } catch (_) {}
    await _server.close();
    Diag.log('cast', 'stop', {'at': position.inSeconds, 'asked': _server.asked, 'error': error});
  }
}

abstract class _Remote {
  _Remote(this.c);
  final Cast c;
  Future<void> open(Duration at);
  Future<void> ask();
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration to);
  Future<void> setVolume(double v);
  Future<void> close();
}

/// A DLNA (UPnP AV) set: most Samsung, LG, Sony, Philips and Android TVs.
class _Dlna extends _Remote {
  _Dlna(super.c);

  final _http = HttpClient()
    ..findProxy = ((_) => 'DIRECT')
    ..connectionTimeout = const Duration(seconds: 5);

  /// Where a joined stream begins in the film: the set counts from its own zero.
  Duration _from = Duration.zero;
  String? _list;
  DateTime _loaded = DateTime.now();
  static const _stuck = 'Телевизор долго не начинает видео. Попробуй другой плеер.';

  Future<String> _call(String service, String action, [Map<String, String> args = const {}]) async {
    final to = service == 'AVTransport' ? c.device.av! : c.device.volume!;
    final type = 'urn:schemas-upnp-org:service:$service:1';
    final body = utf8.encode('<?xml version="1.0" encoding="utf-8"?>'
        '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" s:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/"><s:Body>'
        '<u:$action xmlns:u="$type"><InstanceID>0</InstanceID>'
        '${[for (final a in args.entries) '<${a.key}>${_xml(a.value)}</${a.key}>'].join()}'
        '</u:$action></s:Body></s:Envelope>');
    final r = await _http.postUrl(to);
    r.headers
      ..set(HttpHeaders.contentTypeHeader, 'text/xml; charset="utf-8"')
      ..set('SOAPAction', '"$type#$action"', preserveHeaderCase: true)
      ..contentLength = body.length;
    r.add(body);
    final res = await r.close();
    final text = await utf8.decodeStream(res);
    if (res.statusCode != 200) {
      final code = RegExp(r'<errorCode>(\d+)').firstMatch(text)?.group(1);
      Diag.log('cast', 'refused', {'action': action, 'status': res.statusCode, 'code': code});
      throw HttpException('$action ${res.statusCode} $code');
    }
    return text;
  }

  static String _xml(String s) =>
      s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;').replaceAll('"', '&quot;');

  static String? _tag(String s, String t) => CastFinder.unescape(RegExp('<$t[^>]*>([^<]*)</$t>').firstMatch(s)?.group(1));

  Future<void> _load(String url, CastFormat f, {required bool seek}) async {
    final about = '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/"><item id="0" parentID="-1" restricted="1">'
        '<dc:title>${_xml(c.film.title)}</dc:title><upnp:class>object.item.videoItem.movie</upnp:class>'
        '<res protocolInfo="http-get:*:${f.mime}:${CastServer.dlna(seek: seek)}">${_xml(url)}</res></item></DIDL-Lite>';
    _loaded = DateTime.now();
    // Some sets take no new film while one plays.
    await _call('AVTransport', 'Stop').then((_) {}, onError: (Object _) {});
    await _call('AVTransport', 'SetAVTransportURI', {'CurrentURI': url, 'CurrentURIMetaData': about});
    await _call('AVTransport', 'Play', {'Speed': '1'});
  }

  @override
  Future<void> open(Duration at) async {
    final film = c.film;
    final source = film.file ?? film.url;
    final f = await c._server.formatOf(source);
    Diag.log('cast', 'format', {'format': f?.name});
    if (f == null) throw const CastError('Этот плеер телевизору не передать. Выбери другой и попробуй снова.');
    if (f == CastFormat.hls && await c._server.joinable(source) != null) {
      _list = source;
      _from = at;
      return _load(c._server.shareJoined(source, at), CastFormat.ts, seek: false);
    }
    try {
      await _load(c._server.share(source, f), f, seek: f != CastFormat.hls && f != CastFormat.dash);
    } on HttpException {
      throw CastError('${c.device.name} не принимает видео этого плеера. Выбери KINOGO или TORRENT и попробуй снова.');
    }
    if (at > const Duration(seconds: 3)) {
      // A jump is taken only once the film plays.
      for (var i = 0; i < 20; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        if (_tag(await _call('AVTransport', 'GetTransportInfo'), 'CurrentTransportState') == 'PLAYING') break;
      }
      await seek(at).then((_) {}, onError: (Object _) {});
    }
  }

  @override
  Future<void> ask() async {
    final state = _tag(await _call('AVTransport', 'GetTransportInfo'), 'CurrentTransportState') ?? '';
    final where = await _call('AVTransport', 'GetPositionInfo');
    final pos = _parse(_tag(where, 'RelTime')), len = _parse(_tag(where, 'TrackDuration'));
    final stopped = state == 'STOPPED' || state == 'NO_MEDIA_PRESENT';
    if (stopped && c._began && c.duration > Duration.zero && c.position > c.duration - const Duration(seconds: 60)) c.ended = true;
    // Some sets never say they can't play a film: they go on "loading" it.
    if (c._began) {
      if (c.error == _stuck) c.error = null;
    } else if (state == 'TRANSITIONING' && DateTime.now().difference(_loaded) > const Duration(seconds: 45)) {
      c.error = _stuck;
    }
    if (stopped && !c._began && !c._server.asked) c.error = 'Телевизор не взял видео. Выбери другой плеер и попробуй снова.';
    c
      ..playing = state == 'PLAYING'
      ..waiting = state == 'TRANSITIONING';
    if (pos != null && !stopped && (pos > Duration.zero || c._began)) c.position = _from + pos;
    if (_list == null && len != null && len > Duration.zero) c.duration = len;
    if (c.volume == null && c.device.volume != null) {
      try {
        final v = double.tryParse(_tag(await _call('RenderingControl', 'GetVolume', {'Channel': 'Master'}), 'CurrentVolume') ?? '');
        c.volume = v == null ? null : (v / 100).clamp(0, 1);
      } catch (_) {
        c.volume = 0.3;
      }
    }
  }

  static Duration? _parse(String? s) {
    final m = RegExp(r'^(\d+):(\d+):(\d+)').firstMatch(s ?? '');
    return m == null ? null : Duration(hours: int.parse(m.group(1)!), minutes: int.parse(m.group(2)!), seconds: int.parse(m.group(3)!));
  }

  @override
  Future<void> play() => _call('AVTransport', 'Play', {'Speed': '1'});
  @override
  Future<void> pause() => _call('AVTransport', 'Pause');

  @override
  Future<void> seek(Duration to) async {
    final list = _list;
    if (list != null) {
      _from = to;
      return _load(c._server.shareJoined(list, to), CastFormat.ts, seek: false);
    }
    String two(int n) => '${n % 60}'.padLeft(2, '0');
    await _call('AVTransport', 'Seek', {'Unit': 'REL_TIME', 'Target': '${'${to.inHours}'.padLeft(2, '0')}:${two(to.inMinutes)}:${two(to.inSeconds)}'});
  }

  @override
  Future<void> setVolume(double v) async {
    if (c.device.volume == null) return;
    await _call('RenderingControl', 'SetVolume', {'Channel': 'Master', 'DesiredVolume': '${(v * 100).round()}'});
  }

  @override
  Future<void> close() async {
    try {
      await _call('AVTransport', 'Stop');
    } finally {
      _http.close(force: true);
    }
  }
}

/// A Chromecast or a TV with one inside: JSON in protobuf frames over TLS, the usual player on it.
class _Chromecast extends _Remote {
  _Chromecast(super.c);

  static const _connection = 'urn:x-cast:com.google.cast.tp.connection',
      _heartbeat = 'urn:x-cast:com.google.cast.tp.heartbeat',
      _receiver = 'urn:x-cast:com.google.cast.receiver',
      _media = 'urn:x-cast:com.google.cast.media';

  SecureSocket? _socket;
  Timer? _beat;
  int _id = 0;
  String? _app, _session;
  int? _playing;
  final _waits = <int, Completer<Map>>{};
  final _in = BytesBuilder(copy: false);
  DateTime _heard = DateTime.now();

  void _send(String to, String ns, Map<String, Object?> m) => _socket!.add(CastFrame.encode('vzor-0', to, ns, jsonEncode(m)));

  Future<Map> _request(String to, String ns, Map<String, Object?> m) {
    final id = ++_id;
    final w = _waits[id] = Completer<Map>();
    _send(to, ns, {...m, 'requestId': id});
    return w.future.timeout(const Duration(seconds: 20)).whenComplete(() => _waits.remove(id));
  }

  void _got(Uint8List b) {
    _heard = DateTime.now();
    _in.add(b);
    var all = _in.takeBytes();
    while (all.length >= 4) {
      final n = ByteData.sublistView(all).getUint32(0);
      if (n > 1 << 20) return _socket?.destroy();
      if (all.length < 4 + n) break;
      try {
        final (from, ns, text) = CastFrame.decode(Uint8List.sublistView(all, 4, 4 + n));
        _message(from, ns, jsonDecode(text) as Map);
      } catch (_) {}
      all = Uint8List.sublistView(all, 4 + n);
    }
    _in.add(all);
  }

  void _message(String from, String ns, Map m) {
    final type = m['type'];
    if (ns == _heartbeat && type == 'PING') return _send(from, _heartbeat, {'type': 'PONG'});
    if (type == 'MEDIA_STATUS') _status(m);
    if (type == 'RECEIVER_STATUS') {
      final level = ((m['status'] as Map?)?['volume'] as Map?)?['level'];
      if (level is num) c.volume = level.toDouble();
    }
    if (ns == _connection && type == 'CLOSE' && from == _app) c.error = 'На телевизоре включили другое';
    _waits[m['requestId']]?.complete(m);
  }

  void _status(Map m) {
    final s = (m['status'] as List?)?.whereType<Map>().firstOrNull;
    if (s == null) return;
    _playing = (s['mediaSessionId'] as num?)?.toInt() ?? _playing;
    final state = s['playerState'];
    c
      ..playing = state == 'PLAYING'
      ..waiting = state == 'BUFFERING' || state == 'LOADING';
    if (state == 'IDLE') {
      if (s['idleReason'] == 'FINISHED') c.ended = true;
      if (s['idleReason'] == 'ERROR') c.error = 'Телевизор не смог показать это видео. Выбери другой плеер и попробуй снова.';
    } else if (s['currentTime'] is num) {
      c.position = Duration(milliseconds: ((s['currentTime'] as num) * 1000).round());
    }
    final len = (s['media'] as Map?)?['duration'];
    if (len is num && len > 0) c.duration = Duration(milliseconds: (len * 1000).round());
  }

  @override
  Future<void> open(Duration at) async {
    final film = c.film;
    var source = film.url;
    var f = await c._server.formatOf(source);
    if (f == null && film.file != null) f = await c._server.formatOf(source = film.file!);
    Diag.log('cast', 'format', {'format': f?.name});
    if (f == null) throw const CastError('Этот плеер телевизору не передать. Выбери другой и попробуй снова.');
    final d = c.device;
    final raw = await Socket.connect(d.address, d.port, sourceAddress: d.own, timeout: const Duration(seconds: 6));
    // A Chromecast signs its certificate itself.
    final s = _socket = await SecureSocket.secure(raw, onBadCertificate: (_) => true);
    s.listen(_got, onError: (Object _) {}, onDone: () {
      if (!c._closed) c.error = 'Связь с телевизором пропала';
    });
    s.done.ignore();
    _send('receiver-0', _connection, {'type': 'CONNECT', 'origin': <String, Object>{}});
    _beat = Timer.periodic(const Duration(seconds: 5), (_) => _send('receiver-0', _heartbeat, {'type': 'PING'}));
    await _launch();
    final fmp4 = f == CastFormat.hls && await c._server.joinable(source).then((x) => x == null, onError: (Object _) => false);
    final r = await _request(_app!, _media, {
      'type': 'LOAD',
      'sessionId': _session,
      'autoplay': true,
      'currentTime': at.inMilliseconds / 1000,
      'media': {
        'contentId': c._server.share(source, f),
        'contentType': f.mime,
        'streamType': 'BUFFERED',
        if (fmp4) ...{'hlsSegmentFormat': 'fmp4', 'hlsVideoSegmentFormat': 'fmp4'},
        'metadata': {
          'metadataType': 0,
          'title': film.title,
          if (film.poster.startsWith('http')) 'images': [{'url': film.poster}],
        },
      },
    });
    if (r['type'] != 'MEDIA_STATUS') {
      throw CastError('${d.name} не смог открыть видео этого плеера. Выбери другой и попробуй снова.');
    }
  }

  Future<void> _launch() async {
    var r = await _request('receiver-0', _receiver, {'type': 'LAUNCH', 'appId': 'CC1AD845'});
    for (var i = 0; i < 10; i++) {
      final apps = (r['status'] as Map?)?['applications'];
      final app = apps is List ? apps.whereType<Map>().where((a) => a['appId'] == 'CC1AD845').firstOrNull : null;
      if (app != null && app['transportId'] != null) {
        _app = '${app['transportId']}';
        _session = '${app['sessionId']}';
        return _send(_app!, _connection, {'type': 'CONNECT', 'origin': <String, Object>{}});
      }
      if (r['type'] == 'LAUNCH_ERROR') break;
      await Future<void>.delayed(const Duration(milliseconds: 700));
      r = await _request('receiver-0', _receiver, {'type': 'GET_STATUS'});
    }
    throw const CastError('Chromecast не запустил плеер. Попробуй ещё раз.');
  }

  @override
  Future<void> ask() async {
    if (DateTime.now().difference(_heard) > const Duration(seconds: 20)) throw const SocketException('silent');
    await _request(_app!, _media, {'type': 'GET_STATUS'});
  }

  Future<void> _order(String type, [Map<String, Object?> more = const {}]) =>
      _request(_app!, _media, {'type': type, 'mediaSessionId': _playing, ...more});

  @override
  Future<void> play() => _order('PLAY');
  @override
  Future<void> pause() => _order('PAUSE');
  @override
  Future<void> seek(Duration to) => _order('SEEK', {'currentTime': to.inMilliseconds / 1000});
  @override
  Future<void> setVolume(double v) => _request('receiver-0', _receiver, {'type': 'SET_VOLUME', 'volume': {'level': v}});

  @override
  Future<void> close() async {
    _beat?.cancel();
    final s = _socket;
    if (s == null) return;
    try {
      if (_session != null) await _request('receiver-0', _receiver, {'type': 'STOP', 'sessionId': _session});
    } finally {
      s.destroy();
    }
  }
}

/// Chromecast's one protobuf message, of text only.
@visibleForTesting
class CastFrame {
  static Uint8List encode(String from, String to, String ns, String text) {
    final b = BytesBuilder();
    void number(int n) {
      while (n > 127) {
        b.addByte(n & 127 | 128);
        n >>= 7;
      }
      b.addByte(n);
    }

    void field(int no, String s) {
      final x = utf8.encode(s);
      b.addByte(no << 3 | 2);
      number(x.length);
      b.add(x);
    }

    b.add([1 << 3, 0]);
    field(2, from);
    field(3, to);
    field(4, ns);
    b.add([5 << 3, 0]);
    field(6, text);
    final body = b.takeBytes();
    return (BytesBuilder()
          ..add((ByteData(4)..setUint32(0, body.length)).buffer.asUint8List())
          ..add(body))
        .takeBytes();
  }

  /// Who sent it, its namespace and text.
  static (String, String, String) decode(Uint8List b) {
    var i = 0;
    int number() {
      var n = 0, shift = 0;
      while (true) {
        final x = b[i++];
        n |= (x & 127) << shift;
        if (x < 128) return n;
        shift += 7;
      }
    }

    final got = <int, String>{};
    while (i < b.length) {
      final tag = number();
      if (tag & 7 == 0) {
        number();
      } else {
        final n = number();
        got[tag >> 3] = utf8.decode(b.sublist(i, min(i + n, b.length)), allowMalformed: true);
        i += n;
      }
    }
    return (got[2] ?? '', got[4] ?? '', got[6] ?? '{}');
  }
}
