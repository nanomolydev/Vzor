import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'diag.dart';
import 'party.dart';

/// Voice in a watch-together room: audio goes straight between devices (WebRTC), the room channel
/// only introduces them. Everyone with voice on connects to everyone else (fine for 2 to 4 people).
class Voice extends ChangeNotifier {
  Voice._() {
    party.onSignal = _signal;
    party.onJoined = (_) => _announce();
    party.onLeft = _close;
    party.addListener(() {
      if (!party.active && on) stop();
    });
  }
  static final shared = Voice._();

  static final party = WatchParty.shared;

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

  /// Peers with an open audio link, for the little indicators.
  final connected = <String>{};

  Future<void> start() async {
    if (on || starting || !party.active) return;
    starting = true;
    error = null;
    notifyListeners();
    try {
      await _audioSession(true);
      _mic = await navigator.mediaDevices.getUserMedia({
        'audio': {'echoCancellation': true, 'noiseSuppression': true, 'autoGainControl': true},
        'video': false,
      });
      on = true;
      muted = false;
      Diag.log('voice', 'on');
      _announce();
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

  Future<void> stop() async {
    if (!on) return;
    on = false;
    Diag.log('voice', 'off');
    _announce();
    for (final id in _peers.keys.toList()) {
      await _close(id);
    }
    for (final t in _mic?.getTracks() ?? const <MediaStreamTrack>[]) {
      await t.stop();
    }
    await _mic?.dispose();
    _mic = null;
    await _audioSession(false);
    notifyListeners();
  }

  void toggleMute() {
    if (!on) return;
    muted = !muted;
    for (final t in _mic?.getAudioTracks() ?? const <MediaStreamTrack>[]) {
      t.enabled = !muted;
    }
    _announce();
    notifyListeners();
  }

  void _announce() {
    if (party.active) party.send('voice', {'on': on, 'muted': muted});
  }

  /// Phone audio: voice and the film both through the speaker (or headphones), with echo cancelling.
  Future<void> _audioSession(bool voice) async {
    try {
      if (Platform.isIOS) {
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
    final pc = await createPeerConnection(_config);
    _peers[id] = pc;
    for (final t in _mic?.getAudioTracks() ?? const <MediaStreamTrack>[]) {
      await pc.addTrack(t, _mic!);
    }
    pc.onIceCandidate = (c) {
      if (c.candidate == null) return;
      party.send('rtc', {'to': id, 'type': 'ice', 'candidate': c.candidate, 'mid': c.sdpMid, 'index': c.sdpMLineIndex});
    };
    pc.onConnectionState = (s) {
      Diag.log('voice', 'link', {'state': s.name});
      if (s == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        connected.add(id);
      } else if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
          s == RTCPeerConnectionState.RTCPeerConnectionStateClosed ||
          s == RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
        connected.remove(id);
        if (s == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
          error = 'Не удалось соединить голос напрямую. Попробуй другую сеть или выключи VPN.';
        }
      }
      notifyListeners();
    };
    return pc;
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
    connected.remove(id);
    _remoteSet.remove(id);
    _pending.remove(id);
    final pc = _peers.remove(id);
    try {
      await pc?.close();
    } catch (_) {}
    notifyListeners();
  }

  Future<void> _signal(String event, String from, Map p) async {
    notifyListeners();
    if (event == 'voice') {
      final theirs = p['on'] == true;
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
          final pc = await _peer(from);
          await pc.setRemoteDescription(RTCSessionDescription('${p['sdp']}', 'offer'));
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
