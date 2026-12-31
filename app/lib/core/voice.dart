import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'package:path_provider/path_provider.dart';

import 'autotest.dart';
import 'build_info.dart';
import 'chime.dart';
import 'diag.dart';
import 'feedback.dart';
import 'party.dart';
import 'settings.dart';
import 'site_relay.dart' show SiteRelay;
import 'tizen.dart';

/// Voice in a watch-together room: audio goes straight between devices (WebRTC), the room channel
/// only introduces them. Everyone with voice on connects to everyone else (fine for 2 to 4 people).
class Voice extends ChangeNotifier {
  Voice._() {
    party.onSignal = (event, from, p) {
      // One peer's messages in order: an offer is answered before the candidates after it.
      final next = (_queue[from] ?? Future<void>.value())
          .then((_) => _signal(event, from, p))
          .catchError((Object e) {
        Diag.log('voice', 'signal-failed', {'event': event, 'error': '$e'});
      });
      _queue[from] = next;
      next.whenComplete(() {
        if (_queue[from] == next) _queue.remove(from);
      });
    };
    party.onJoined = (_) => _announce();
    party.onLeft = _close;
    party.addListener(() {
      if (!party.active && on) stop();
      // Just got into a room: voice first, the video can load while you talk.
      if (party.active && !_wasActive && Settings.shared.voiceOnJoin && Platform.environment['VZOR_AUTOTEST'] == null) start();
      _wasActive = party.active;
    });
  }
  static final shared = Voice._();

  /// False in the TV build (Vzor-android-tv.apk): it comes without WebRTC, any call to it would crash.
  static bool available = true;

  static Future<void> detect() async {
    if (Tizen.on) available = false; // no WebRTC in the Samsung build
    if (!Platform.isAndroid) return;
    try {
      available = await const MethodChannel('vzor/app').invokeMethod<bool>('hasVoice') ?? true;
    } catch (_) {
      // An older app without that answer has it.
    }
    if (!available) Diag.log('voice', 'not-in-this-build');
  }

  bool _wasActive = false;
  final _queue = <String, Future<void>>{};

  static final party = WatchParty.shared;

  /// The ways to the other side: STUN, and the TURN server on Emil's server (coturn,
  /// tools/turn) for when the two can't reach each other directly (a phone's mobile network, a VPN,
  /// a strict router): voice goes through it then. Its pass comes from the relay, good for a day.
  static ({String user, String pass, DateTime until})? _turn;
  static Future<({String user, String pass, DateTime until})?>? _turnAsking;
  static DateTime _turnFailed = DateTime(2000);

  static Future<Map<String, dynamic>> _iceConfig() async {
    var t = _turn;
    // Not asked again for a minute after it failed: each try may take its 8 s.
    if ((t == null || DateTime.now().isAfter(t.until)) && DateTime.now().difference(_turnFailed) > const Duration(minutes: 1)) {
      final asking = _turnAsking ??= SiteRelay.turnPass().then((v) {
        if (v == null) {
          _turnFailed = DateTime.now();
        } else {
          _turn = v;
          Diag.log('voice', 'turn-pass');
        }
        return v;
      }).whenComplete(() => _turnAsking = null);
      // A link waits for the pass 3 s at most, then goes on with what it has (direct ways); the
      // pass, when it comes, is there for the next link and a reconnect.
      t = await asking.timeout(const Duration(seconds: 3), onTimeout: () => null) ?? t;
    }
    return {
      ..._config,
      'iceServers': [
        ...(_config['iceServers'] as List),
        if (t != null)
          {
            'urls': ['turn:82.40.58.150:3478?transport=udp', 'turn:82.40.58.150:3478?transport=tcp'],
            'username': t.user,
            'credential': t.pass,
          },
      ],
    };
  }

  static const _config = {
    'iceServers': [
      {
        'urls': ['stun:stun.l.google.com:19302', 'stun:stun1.l.google.com:19302', 'stun:stun.cloudflare.com:3478']
      },
    ],
    'sdpSemantics': 'unified-plan',
  };

  bool on = false;
  bool muted = false;
  bool starting = false;
  String? error;

  MediaStream? _mic;
  final _peers = <String, RTCPeerConnection>{};
  final _pending = <String, List<RTCIceCandidate>>{};
  final _remoteSet = <String>{};

  /// Last voice state heard from each member, to chime on changes (not on the periodic repeats).
  final _heard = <String, ({bool on, bool muted})>{};

  final _paths = <String, Map<String, int>>{};
  final _theirPaths = <String, Map<String, int>>{};

  static void _countPath(Map<String, int> into, String candidate) {
    final m = RegExp(r' typ (\w+)').firstMatch(candidate);
    if (m != null) into[m.group(1)!] = (into[m.group(1)!] ?? 0) + 1;
  }

  /// Peers with an open audio link, for the little indicators.
  final connected = <String>{};

  /// Test builds on Android: the call's first five minutes recorded at four points of the microphone's
  /// way (raw, the film out, after WebRTC's processing, sent) and the film's own sound, into the app's folder on the shared
  /// storage, to hear where the voice suffers (fetched over adb).
  Future<void> _dumpTest() async {
    if (!Platform.isAndroid || kBuild.isEmpty) return;
    try {
      final dir = await getExternalStorageDirectory();
      if (dir == null) return;
      await WebRTC.invokeMethod<void, dynamic>('vzorFilm', {'op': 'dump', 'dir': dir.path, 'seconds': 300});
      Diag.log('voice', 'dump', {'dir': dir.path});
    } catch (e) {
      Diag.log('voice', 'dump-failed', {'error': '$e'});
    }
  }

  /// The voice's self-check with nobody else in the room: a call from this device to itself, not
  /// heard, so the microphone goes the whole way it does in a real one.
  Future<void> _loopTest() async {
    try {
      final a = await createPeerConnection({}), b = await createPeerConnection({});
      // Kept until both sides know each other: one given too early is refused.
      final early = <Future<void> Function()>[];
      var ready = false;
      void give(RTCPeerConnection to, RTCIceCandidate c) => ready ? to.addCandidate(c) : early.add(() => to.addCandidate(c));
      a.onIceCandidate = (c) => give(b, c);
      b.onIceCandidate = (c) => give(a, c);
      a.onConnectionState = (s) => Diag.log('voice', 'loop-state', {'state': s.name});
      b.onTrack = (e) => e.track.enabled = false;
      for (final t in _mic!.getAudioTracks()) {
        await a.addTrack(t, _mic!);
      }
      final offer = await a.createOffer();
      await a.setLocalDescription(offer);
      // Under the same track id the far end's silence below would be this microphone's.
      var sdp = offer.sdp ?? '';
      for (final t in _mic!.getAudioTracks()) {
        if (t.id != null) sdp = sdp.replaceAll(t.id!, 'vzor-loop-test');
      }
      await b.setRemoteDescription(RTCSessionDescription(sdp, offer.type));
      final answer = await b.createAnswer();
      await b.setLocalDescription(answer);
      await a.setRemoteDescription(answer);
      ready = true;
      for (final f in early) {
        await f();
      }
      Diag.log('voice', 'loop-test', {'early': early.length});
    } catch (e) {
      Diag.log('voice', 'loop-test-failed', {'error': '$e'});
    }
  }

  /// Who is speaking right now (member ids, [WatchParty.me] for this device), from audio levels.
  final _talk = <String, _Talk>{};
  Timer? _levels;

  Iterable<String> get talking => _talk.entries.where((e) => e.value.talking).map((e) => e.key);
  bool get anyoneTalking => talking.isNotEmpty;

  /// The longest unbroken speech right now (short breaths between phrases don't break it).
  ({String id, Duration length})? get longestTalk {
    ({String id, Duration length})? best;
    for (final e in _talk.entries) {
      final l = e.value.length;
      if (l > Duration.zero && (best == null || l > best.length)) best = (id: e.key, length: l);
    }
    return best;
  }

  String nameOf(String id) => id == party.me ? 'ты' : (party.members[id]?.name ?? 'Друг');

  /// Microphones the system offers (empty labels until the mic was allowed once).
  Future<List<MediaDeviceInfo>> inputs() async {
    if (!available) return const [];
    try {
      await _init();
      return (await navigator.mediaDevices.enumerateDevices()).where((d) => d.kind == 'audioinput').toList();
    } catch (e) {
      Diag.log('voice', 'devices-failed', {'error': '$e'});
      return const [];
    }
  }

  static bool _inited = false;

  /// Android: WebRTC's own echo and noise processing instead of the phone's, which on many phones
  /// is weak on the speaker and can't be switched; must run before any other WebRTC call.
  static Future<void> _init() async {
    if (_inited) return;
    _inited = true;
    await WebRTC.initialize(options: {'androidUseHardwareAudioProcessing': false});
  }

  Map<String, dynamic> _constraints() {
    final st = Settings.shared;
    final clean = st.noise != NoiseMode.off ? 'true' : 'false';
    return {
      'audio': {
        'mandatory': {
          'echoCancellation': 'true',
          'googEchoCancellation': 'true',
          'autoGainControl': 'true',
          'googAutoGainControl': 'true',
          'noiseSuppression': clean,
          'googNoiseSuppression': clean,
          'googHighpassFilter': clean,
        },
        'optional': [
          if (st.mic.isNotEmpty) {'sourceId': st.mic},
        ],
        if (st.mic.isNotEmpty) 'deviceId': st.mic,
      },
      'video': false,
    };
  }

  Future<MediaStream> _openMic() async {
    // Chosen explicitly on every system: the library ignores the id in getUserMedia on macOS (its
    // "not an iPhone" check is always false) and on phones the route is set separately anyway.
    var id = Settings.shared.mic;
    if (id.isEmpty && _pickedOnce) {
      // Back to the system one after a pick: the first input the system lists is its default.
      id = (await inputs()).firstOrNull?.deviceId ?? '';
    }
    if (id.isNotEmpty) {
      _pickedOnce = true;
      try {
        await Helper.selectAudioInput(id);
      } catch (e) {
        Diag.log('voice', 'select-mic-failed', {'error': '$e'});
      }
    }
    return navigator.mediaDevices.getUserMedia(_constraints());
  }

  bool _pickedOnce = false;

  /// Noise setting changed. "Обычное" ↔ "Нейросеть" only switches RNNoise (no new microphone);
  /// to or from "Выкл." WebRTC's own processing changes, which needs the microphone opened again.
  Future<void> noiseChanged(NoiseMode before) async {
    if (!available) return;
    await _applyNoiseFilter();
    if ((before == NoiseMode.off) != (Settings.shared.noise == NoiseMode.off)) reopenMic();
  }

  Timer? _reopen;

  /// Another microphone, or WebRTC processing on or off, while talking. Voice is restarted whole
  /// (as after a phone call), muted state kept: swapping the track under open links stopped the
  /// capture on macOS some seconds later (log 2026-12-02: sent bytes froze after a switch).
  /// Quick picks in a row restart once.
  void reopenMic() {
    if (!on && !_recovering && !starting) return;
    _reopen?.cancel();
    _reopen = Timer(const Duration(milliseconds: 500), () async {
      if (_recovering || starting) return reopenMic(); // busy reconnecting: right after it
      if (!on) return;
      _recovering = true;
      final wasMuted = muted;
      Diag.log('voice', 'reopen', {'mic': Settings.shared.mic.isEmpty ? 'system' : Settings.shared.mic});
      try {
        await stop(quiet: true);
        if (_wanted) await start(quiet: true);
        if (wasMuted && on && !muted) toggleMute(quiet: true);
      } catch (e) {
        Diag.log('voice', 'reopen-failed', {'error': '$e'});
        error = 'Не получилось переключить микрофон.';
        notifyListeners();
      } finally {
        _recovering = false;
      }
    });
  }

  void _applyEnabled() {
    final send = !muted;
    for (final t in _mic?.getAudioTracks() ?? const <MediaStreamTrack>[]) {
      if (t.enabled != send) t.enabled = send;
    }
  }

  /// Audio levels several times a second: who is talking (for ducking and pause on talk).
  Future<void> _poll() async {
    final now = DateTime.now();
    var changed = false;
    double? mine;
    // Every few seconds the call's audio goes to the log: what the mic picks up, what leaves and
    // what arrives, to tell a silent mic from a link that carries nothing.
    final diag = _lastDiag == null || now.difference(_lastDiag!) > const Duration(seconds: 5);
    if (diag) _lastDiag = now;
    for (final e in _peers.entries.toList()) {
      List<StatsReport> stats;
      try {
        stats = await e.value.getStats();
      } catch (_) {
        continue;
      }
      if (diag) _logStats(e.key, stats);
      for (final r in stats) {
        final v = r.values;
        final level = v['audioLevel'];
        if (level is! num || (v['kind'] ?? v['mediaType']) != 'audio') continue;
        if (r.type == 'media-source') {
          mine = level.toDouble();
        } else if (r.type == 'inbound-rtp') {
          final t = _talk[e.key] ??= _Talk();
          // Friends on 2.9+ say when they speak (speech, not noise); the level says how clear.
          changed |= t.update(level.toDouble(), now);
        }
      }
    }
    final me = _talk[party.me] ??= _Talk();
    final was = me.talking;
    final voice = await _voiceProbability();
    if (voice != null) {
      changed |= me.updateVoice(muted ? 0 : voice, mine, now);
    } else if (mine != null) {
      changed |= me.update(muted ? 0 : mine, now);
    }
    // Said on every change and every few seconds: a friend who never hears it takes this device
    // for one that can't tell speech from noise and judges by loudness alone (a knock = speech).
    if (voice != null && (me.talking != was || now.difference(_talkSent) > const Duration(seconds: 3))) {
      _talkSent = now;
      party.send('talk', {'on': me.talking});
    }
    if (me.talking != was) {
      Diag.log('voice', 'talk', {'who': 'me', 'on': me.talking, 'voice': voice == null ? null : _r(me.voiceAvg), 'level': _r(me.lastLevel)});
    }
    for (final e in _talk.entries) {
      final t = e.value;
      if (e.key == party.me || t.talking == t.logged) continue;
      t.logged = t.talking;
      Diag.log('voice', 'talk', {'who': e.key.length > 8 ? e.key.substring(0, 8) : e.key, 'on': t.talking, 'reported': t.reported ? t.reportedOn : null, 'level': _r(t.lastLevel)});
    }
    _talk.removeWhere((id, _) => id != party.me && !_peers.containsKey(id));
    if (changed) notifyListeners();
  }

  DateTime? _lastDiag;
  DateTime _talkSent = DateTime(2000);

  static double _r(double v) => (v * 1000).round() / 1000;

  void _logStats(String peer, List<StatsReport> stats) {
    final out = <String, Object?>{'peer': peer.length > 8 ? peer.substring(0, 8) : peer, 'muted': muted};
    for (final r in stats) {
      final v = r.values;
      // The link itself: the ping in seconds of the pair in use.
      if (r.type == 'candidate-pair' && v['nominated'] == true && v['currentRoundTripTime'] != null) out['rtt'] = v['currentRoundTripTime'];
      if ((v['kind'] ?? v['mediaType']) != 'audio') continue;
      switch (r.type) {
        case 'media-source':
          out['micLevel'] = v['audioLevel'];
          out['micEnergy'] = v['totalAudioEnergy'];
        case 'outbound-rtp':
          out['sentBytes'] = v['bytesSent'];
          out['sentPackets'] = v['packetsSent'];
        case 'inbound-rtp':
          out['gotBytes'] = v['bytesReceived'];
          out['gotLevel'] = v['audioLevel'];
          out['gotEnergy'] = v['totalAudioEnergy'];
          out['lost'] = v['packetsLost'];
          out['jitter'] = v['jitter'];
          out['concealed'] = v['concealedSamples'];
      }
    }
    out['tracks'] = [for (final t in _mic?.getAudioTracks() ?? const <MediaStreamTrack>[]) t.enabled];
    Diag.log('voice', 'stats', out);
    _checkSilence(peer, out);
  }

  /// Per friend: packets sent and audio energy received at the previous check, and how many checks
  /// in a row nothing moved although the link is up.
  final _silence = <String, ({num sent, num energy, num got, int dead})>{};
  bool _reported = false;

  /// A call where for ~15 s nothing leaves this device, or what arrives plays as silence, sends its
  /// log to the developer by itself (once per app run), so nobody has to dig for it.
  void _checkSilence(String peer, Map<String, Object?> s) {
    if (!connected.contains(peer)) return;
    final sent = (s['sentPackets'] as num?) ?? 0, energy = (s['gotEnergy'] as num?) ?? 0;
    final got = (s['gotBytes'] as num?) ?? 0;
    final prev = _silence[peer];
    // Silence arriving counts only while real audio arrives (2 KB/s and more): a friend who muted
    // sends only comfort noise (about 150 B/s), and that sent a "no sound in the call" report by
    // itself (19.12).
    final stuck = prev != null &&
        ((!muted && sent == prev.sent) || (got - prev.got > 5000 && energy == prev.energy));
    final dead = stuck ? (prev.dead + 1) : 0;
    _silence[peer] = (sent: sent, energy: energy, got: got, dead: dead);
    if (dead == 1) _logAudioState();
    if (dead >= 3 && !_reported) {
      _reported = true;
      Diag.log('voice', 'silent-call', {'peer': s['peer']});
      FeedbackSender.send(
        kind: FeedbackKind.bug,
        message: 'Авто: в звонке нет звука (${Platform.operatingSystem})',
        attachDiagnostics: true,
      ).catchError((Object e) => Diag.log('voice', 'auto-report-failed', {'error': '$e'}));
    }
  }

  /// iPhone/Mac: the audio session and the WebRTC audio engine as the system sees them.
  Future<void> _logAudioState() async {
    try {
      final st = await WebRTC.invokeMethod<dynamic, dynamic>('vzorAudioState');
      Diag.log('voice', 'audio-state', {'state': st});
    } catch (_) {}
  }

  bool _noVad = false;

  /// RNNoise's speech probability for the mic (0..1), null where the native part is missing.
  Future<double?> _voiceProbability() async {
    if (_noVad) return null;
    try {
      final v = await WebRTC.invokeMethod<double, dynamic>('vzorVoice');
      if (v == null) _noVad = true;
      // Negative: RNNoise is switched off completely (noise setting off), the level decides.
      return _noVad || v == null || v < 0 ? null : v;
    } catch (_) {
      _noVad = true;
      return null;
    }
  }

  /// RNNoise noise removal on or off, as the noise setting says.
  Future<void> _applyNoiseFilter() async {
    try {
      await WebRTC.invokeMethod<void, dynamic>('vzorNoiseFilter', {
        'enabled': Settings.shared.noise == NoiseMode.strong,
        // Off: RNNoise doesn't touch the microphone at all (not even for speech detection).
        'bypass': Settings.shared.noise == NoiseMode.off,
      });
    } catch (e) {
      Diag.log('voice', 'noise-filter-failed', {'error': '$e'});
    }
  }

  Timer? _recover;
  bool _recovering = false;

  /// The viewer's own word: off after "Выйти из голоса" until they turn it on. A reconnect (stop,
  /// then start) running when they pressed it turned voice back on.
  bool _wanted = false;

  /// iPhone: the video player switches the phone's audio to playback-only whenever its sound starts
  /// (a new video, another episode), and that silences the microphone. Reconnect voice right after.
  void recoverSoon() {
    // With the audio guard the player can't take the audio away, so there is nothing to recover.
    if (!Platform.isIOS || !on || _guarded) return;
    _recover?.cancel();
    _recover = Timer(const Duration(milliseconds: 700), () async {
      if (!on || _recovering) return;
      _recovering = true;
      final wasMuted = muted;
      Diag.log('voice', 'recover');
      await stop(quiet: true);
      if (_wanted) await start(quiet: true);
      if (wasMuted && on && !muted) toggleMute(quiet: true);
      _recovering = false;
    });
  }

  Future<void> start({bool quiet = false}) async {
    if (!available) return;
    if (!quiet) _wanted = true;
    if (on || starting || !party.active) return;
    starting = true;
    error = null;
    notifyListeners();
    // The server's pass asked while the microphone opens, so the first link needn't wait for it.
    unawaited(_iceConfig());
    try {
      await _init();
      await _applyNoiseFilter();
      await _audioSession(true);
      _mic = await _openMic();
      on = true;
      muted = false;
      if (!quiet) Chime.joined.play();
      _applyEnabled();
      _levels?.cancel();
      _levels = Timer.periodic(const Duration(milliseconds: 120), (_) => _poll());
      Diag.log('voice', 'on');
      _dumpTest();
      if (AutoTest.voice) unawaited(_loopTest());
      _silence.clear();
      Future.delayed(const Duration(seconds: 3), _logAudioState);
      _announce(quiet: quiet);
      for (final m in party.members.values.where((m) => m.voice)) {
        if (party.me.compareTo(m.id) < 0) _call(m.id);
      }
    } catch (e) {
      Diag.log('voice', 'mic-failed', {'error': '$e'});
      error = 'Нет доступа к микрофону. Разреши его в настройках телефона.';
      await _audioSession(false);
    } finally {
      starting = false;
      notifyListeners();
    }
  }

  Future<void> stop({bool quiet = false}) async {
    if (!quiet) {
      _wanted = false;
      _recover?.cancel();
      _reopen?.cancel();
    }
    if (!on) return;
    on = false;
    _levels?.cancel();
    _talk.clear();
    Diag.log('voice', 'off');
    _announce(quiet: quiet);
    // Off on the screen at once: the button waited for every link and the microphone to close,
    // and when one of them hung on the iPhone, "Выйти из голоса" stayed as if not pressed.
    notifyListeners();
    Future<void> step(String what, Future<void> Function() f) async {
      try {
        await f().timeout(const Duration(seconds: 3));
      } catch (e) {
        Diag.log('voice', 'off-step-failed', {'step': what, 'error': '$e'});
      }
    }

    for (final id in _peers.keys.toList()) {
      await step('link', () => _close(id));
    }
    final mic = _mic;
    _mic = null;
    for (final t in mic?.getTracks() ?? const <MediaStreamTrack>[]) {
      await step('track', () => t.stop());
    }
    await step('mic', () async => mic?.dispose());
    await step('session', () => _audioSession(false));
    notifyListeners();
  }

  void toggleMute({bool quiet = false}) {
    if (!on) return;
    muted = !muted;
    _applyEnabled();
    if (!quiet) (muted ? Chime.micOff : Chime.micOn).play();
    _announce(quiet: quiet);
    notifyListeners();
  }

  /// [quiet]: a reconnect, not a real change, so friends hear no sound for it.
  void _announce({bool quiet = false}) {
    if (party.active) party.send('voice', {'on': on, 'muted': muted, if (quiet) 'quiet': true});
  }

  /// Phone audio: voice and the film both through the speaker (or headphones), with echo cancelling.
  /// iPhone: true while the native guard keeps the video player from switching the audio session to
  /// playback-only (which silences the call); false on builds without it.
  bool _guarded = false;

  Future<void> _audioGuard(bool on) async {
    try {
      await WebRTC.invokeMethod<void, dynamic>('vzorAudioGuard', {'enabled': on});
      _guarded = on;
    } catch (e) {
      _guarded = false;
      if (on) Diag.log('voice', 'audio-guard-missing', {'error': '$e'});
    }
  }

  Future<void> _audioSession(bool voice) async {
    try {
      if (Platform.isIOS) {
        if (!voice) await _audioGuard(false);
        await Helper.setAppleAudioConfiguration(voice
            ? AppleAudioConfiguration(
                appleAudioCategory: AppleAudioCategory.playAndRecord,
                appleAudioCategoryOptions: {
                  AppleAudioCategoryOption.defaultToSpeaker,
                  AppleAudioCategoryOption.allowBluetooth,
                  AppleAudioCategoryOption.allowBluetoothA2DP,
                  AppleAudioCategoryOption.mixWithOthers,
                },
                appleAudioMode: AppleAudioMode.videoChat,
              )
            : AppleAudioConfiguration(
                appleAudioCategory: AppleAudioCategory.playback,
                appleAudioCategoryOptions: {AppleAudioCategoryOption.mixWithOthers},
                appleAudioMode: AppleAudioMode.moviePlayback,
              ));
        if (voice) await _audioGuard(true);
      } else if (Platform.isAndroid) {
        await Helper.setAndroidAudioConfiguration(voice ? AndroidAudioConfiguration.communication : AndroidAudioConfiguration.media);
        if (voice) await Helper.setSpeakerphoneOnButPreferBluetooth();
      }
    } catch (e) {
      Diag.log('voice', 'audio-session-failed', {'error': '$e'});
    }
  }

  Future<RTCPeerConnection> _peer(String id) async {
    final existing = _peers[id];
    if (existing != null) return existing;
    final pc = await createPeerConnection(await _iceConfig());
    _peers[id] = pc;
    for (final t in _mic?.getAudioTracks() ?? const <MediaStreamTrack>[]) {
      await pc.addTrack(t, _mic!);
    }
    final mine = _paths[id] = {};
    pc.onIceCandidate = (c) {
      if (c.candidate == null) return;
      _countPath(mine, c.candidate!);
      party.send('rtc', {'to': id, 'type': 'ice', 'candidate': c.candidate, 'mid': c.sdpMid, 'index': c.sdpMLineIndex});
    };
    pc.onConnectionState = (s) {
      if (_peers[id] != pc) return;
      // The ways found on each side (host: same network, srflx: through a router, relay: through
      // the TURN server): a failed link with no relay on one side means that side can't reach it.
      Diag.log('voice', 'link', {'state': s.name, 'mine': {...mine}, 'theirs': {...?_theirPaths[id]}});
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        connected.add(id);
        _retry.remove(id)?.cancel();
        if (_restarts.remove(id) != null) {
          Diag.log('voice', 'reconnected', {'peer': id});
          error = null;
        }
      } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
          s == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        connected.remove(id);
        _scheduleRestart(id, failed: s == RTCPeerConnectionState.RTCPeerConnectionStateFailed);
      } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
        connected.remove(id);
      }
      notifyListeners();
    };
    return pc;
  }

  /// A link that dropped (the network changed, a VPN went on) is brought back: the same connection
  /// looks for a new path (an ICE restart, which older app versions answer as any offer). The side
  /// that calls first in this pair starts it; the other one too after a while, in case the first is
  /// an older version that doesn't. After a few tries the connection is made anew.
  final _retry = <String, Timer>{};
  final _restarts = <String, int>{};

  /// [again]: after a try of ours. It gets its time: the next one came a second later and broke it off,
  /// seven in seven seconds, and then none ever again (23.12).
  void _scheduleRestart(String id, {required bool failed, bool again = false}) {
    if (!on || _retry.containsKey(id)) return;
    final first = party.me.compareTo(id) < 0;
    final wait = Duration(seconds: (again ? ((_restarts[id] ?? 0) > 6 ? 30 : 12) : failed ? 1 : 4) + (first ? 0 : 6));
    _retry[id] = Timer(wait, () async {
      _retry.remove(id);
      final pc = _peers[id];
      if (!on || pc == null || connected.contains(id)) return;
      final n = (_restarts[id] ?? 0) + 1;
      _restarts[id] = n;
      Diag.log('voice', 'restart', {'peer': id, 'try': n});
      if (n > 3) {
        error = 'Голос не соединяется. Попробуй другую сеть или выключи VPN.';
        notifyListeners();
        // Made anew: the old connection may be stuck in a state a restart can't leave.
        await _close(id);
        _restarts[id] = n;
        if (first) {
          await _call(id);
        } else {
          _announce(quiet: true); // the other side calls when it has no link to this one
        }
        _scheduleRestart(id, failed: true, again: true);
        return;
      }
      try {
        // With the TURN pass, if it came after the link was made.
        await pc.setConfiguration(await _iceConfig());
        final offer = await pc.createOffer({'offerToReceiveAudio': true, 'iceRestart': true});
        await pc.setLocalDescription(offer);
        party.send('rtc', {'to': id, 'type': 'offer', 'sdp': offer.sdp});
      } catch (e) {
        Diag.log('voice', 'restart-failed', {'error': '$e'});
      }
      // Not back in a while: try again.
      _scheduleRestart(id, failed: true, again: true);
    });
  }

  Future<void> _call(String id) async {
    try {
      final pc = await _peer(id);
      final offer = await pc.createOffer({'offerToReceiveAudio': true});
      await pc.setLocalDescription(offer);
      party.send('rtc', {'to': id, 'type': 'offer', 'sdp': offer.sdp});
    } catch (e) {
      Diag.log('voice', 'call-failed', {'error': '$e'});
    }
  }

  Future<void> _close(String id) async {
    _retry.remove(id)?.cancel();
    _restarts.remove(id);
    connected.remove(id);
    _talk.remove(id);
    _remoteSet.remove(id);
    _pending.remove(id);
    _paths.remove(id);
    _theirPaths.remove(id);
    final pc = _peers.remove(id);
    try {
      await pc?.close();
    } catch (_) {}
    notifyListeners();
  }

  Future<void> _signal(String event, String from, Map p) async {
    notifyListeners();
    if (event == 'talk') {
      if ((_talk[from] ??= _Talk()).report(p['on'] == true, DateTime.now())) notifyListeners();
      return;
    }
    if (event == 'voice') {
      final theirs = p['on'] == true, mutedNow = p['muted'] == true;
      final before = _heard[from] ?? (on: false, muted: false);
      _heard[from] = (on: theirs, muted: mutedNow);
      if (on && p['quiet'] != true) {
        if (before.on && !theirs) {
          Chime.left.play();
        } else if (!before.on && theirs) {
          Chime.joined.play();
        } else if (theirs && before.muted != mutedNow) {
          (mutedNow ? Chime.micOff : Chime.micOn).play();
        }
      }
      if (!theirs) {
        await _close(from);
      } else if (on && !_peers.containsKey(from) && party.me.compareTo(from) < 0) {
        await _call(from);
      }
      return;
    }
    if (p['to'] != party.me || !on) return;
    try {
      switch (p['type']) {
        case 'offer':
          var pc = await _peer(from);
          // Both sides restarted at once: the one that calls first in this pair keeps its own offer.
          final state = pc.signalingState;
          if (state == RTCSignalingState.RTCSignalingStateHaveLocalOffer) {
            if (party.me.compareTo(from) < 0) return;
            await pc.setLocalDescription(RTCSessionDescription('', 'rollback'));
          }
          try {
            await pc.setRemoteDescription(RTCSessionDescription('${p['sdp']}', 'offer'));
          } catch (e) {
            // The other side made its connection anew while this one still holds the old one:
            // the new offer doesn't fit it, so this side starts anew too.
            if (connected.contains(from)) rethrow;
            Diag.log('voice', 'offer-anew', {'error': '$e'});
            final n = _restarts[from];
            await _close(from);
            if (n != null) _restarts[from] = n;
            pc = await _peer(from);
            await pc.setRemoteDescription(RTCSessionDescription('${p['sdp']}', 'offer'));
          }
          _remoteSet.add(from);
          await _flush(from, pc);
          final answer = await pc.createAnswer();
          await pc.setLocalDescription(answer);
          party.send('rtc', {'to': from, 'type': 'answer', 'sdp': answer.sdp});
        case 'answer':
          final pc = _peers[from];
          if (pc == null) return;
          await pc.setRemoteDescription(RTCSessionDescription('${p['sdp']}', 'answer'));
          _remoteSet.add(from);
          await _flush(from, pc);
        case 'ice':
          final c = RTCIceCandidate('${p['candidate']}', p['mid'] as String?, (p['index'] as num?)?.toInt());
          _countPath(_theirPaths[from] ??= {}, '${p['candidate']}');
          final pc = _peers[from];
          if (pc == null || !_remoteSet.contains(from)) {
            (_pending[from] ??= []).add(c);
          } else {
            await pc.addCandidate(c);
          }
      }
    } catch (e) {
      Diag.log('voice', 'signal-failed', {'type': p['type'], 'error': '$e'});
    }
  }

  Future<void> _flush(String id, RTCPeerConnection pc) async {
    for (final c in _pending.remove(id) ?? const <RTCIceCandidate>[]) {
      await pc.addCandidate(c);
    }
  }
}

/// Speech detection on one audio level stream: only clear speech counts (it ducks the film and
/// pauses it on long talks). Clear means loud (a voice at the mic, not people talking quietly in
/// the background) and lasting (about a third of a second; a key click or a clink is shorter).
/// The noise floor follows the room (and film sound leaking into the mic); speech must also rise
/// clearly above it.
class _Talk {
  double floor = 0.01;
  DateTime? lastLoud, start;
  bool talking = false;

  /// [talking] as last written to the log.
  bool logged = false;

  /// WebRTC's audioLevel (0..1, peak based) of a voice at the mic is about 0.05–0.4; quiet talk in
  /// the room and the film leaking into the mic stay under this.
  static const clearLevel = 0.035;

  /// Loud samples (every 120 ms) in a row, give or take one dip, before it counts as speech.
  static const _needed = 3;
  int _run = 0;

  static const hangover = Duration(milliseconds: 700);

  /// Gaps shorter than this between phrases still count as one speech.
  static const breath = Duration(milliseconds: 1500);

  /// How long this speech has gone on, zero when quiet.
  Duration get length {
    final s = start, l = lastLoud;
    if (s == null || l == null) return Duration.zero;
    if (!talking && DateTime.now().difference(l) > breath) return Duration.zero;
    return DateTime.now().difference(s);
  }

  bool _loud(double level) {
    final loud = level >= clearLevel && level > (floor * 2.5 + 0.012).clamp(0.02, 0.35);
    // Down fast, up slowly: speech barely lifts the floor, a steady noise does within seconds.
    floor = level < floor ? floor + (level - floor) * 0.3 : floor + (level - floor) * (loud ? 0.002 : 0.03);
    return loud;
  }

  /// From the audio level alone. For a friend who says when they speak ([reported]), their word
  /// must agree as well. Returns true when [talking] flipped.
  bool update(double level, DateTime now) {
    lastLevel = level;
    final loud = _loud(level);
    return _step(loud && (!reported || reportedOn), now);
  }

  /// The native side's last readings of held voice (0..1: RNNoise hears a voice that holds its
  /// loudness for a while, as vowels do; a knock dies away at once, see vzor_denoise.c).
  final _voice = <double>[];
  double get voiceAvg => _voice.isEmpty ? 0 : _voice.reduce((a, b) => a + b) / _voice.length;
  double lastLevel = 0;

  /// This device: held voice averaged over about half a second (speech, not knocks or noise; 0.5
  /// is 120 ms of voice holding its loudness) and the mic level.
  bool updateVoice(double p, double? level, DateTime now) {
    _voice.add(p);
    if (_voice.length > 5) _voice.removeAt(0);
    lastLevel = level ?? 0;
    final loud = level == null ? true : _loud(level);
    return _step(voiceAvg >= 0.5 && loud, now);
  }

  /// What a friend's device reported about its own speech; the level then decides how clear.
  bool reported = false;
  bool reportedOn = false;
  bool report(bool on, DateTime now) {
    reported = true;
    reportedOn = on;
    return false;
  }

  bool _step(bool loud, DateTime now) {
    _run = loud ? _run + 1 : (_run > 0 ? _run - 1 : 0);
    // Not yet speech: a short loud blip. Already talking: every loud sample keeps it going.
    if (loud && (talking || _run >= _needed)) {
      if (lastLoud == null || now.difference(lastLoud!) > breath) start = now;
      lastLoud = now;
    }
    final was = talking;
    talking = lastLoud != null && now.difference(lastLoud!) < hangover;
    return was != talking;
  }
}
