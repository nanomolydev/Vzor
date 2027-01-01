import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener, Size;
import 'package:media_kit/media_kit.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart' as tv;

import 'diag.dart';
import 'subtitle_lines.dart';

/// Samsung TVs: the TV's own player behind media_kit's [Player], so the player screen stays one for
/// all systems. mpv isn't built for Tizen; mpv's own settings (NativePlayer) are skipped by whoever
/// asks for them, since this is not one.
class TizenPlayer extends PlatformPlayer {
  TizenPlayer({required super.configuration}) {
    _life = AppLifecycleListener(onHide: _hide, onShow: _show);
    completer.complete();
  }

  tv.VideoPlayerPlatform get _tv => tv.VideoPlayerPlatform.instance;
  static Future<void>? _init;

  /// A TV has one hardware decoder to give: the last player lets go of it before the next takes it.
  static Future<void> _turn = Future.value();
  static Future<T> _inTurn<T>(Future<T> Function() f) {
    final r = _turn.then((_) => f());
    _turn = r.then((_) {}, onError: (_) {});
    return r;
  }

  /// The picture to draw ([FilmView]); null while nothing is open.
  final view = ValueNotifier<int?>(null);

  late final AppLifecycleListener _life;

  /// Another app is in front (the Home button). The TV takes the decoder away then; asked for it
  /// again from behind, it froze the whole app for over a minute, and it did not open (Tizen 10,
  /// 01.01.2027). So the film is let go of first and opened again, paused, on coming back.
  bool _hidden = false, _asleep = false;
  Media? _media;
  (AudioTrack, VideoTrack)? _picked;
  int? _id;
  int _opens = 0;
  bool _ready = false, _gone = false;
  StreamSubscription<tv.VideoEvent>? _events;
  Timer? _clock;
  bool _asking = false;
  Duration? _startAt;
  SubtitleLines? _subs;
  Map<String, tv.VideoTrack> _pictures = const {};

  // ---- telling the app

  void _tell<T>(StreamController<T> c, T v) {
    if (!c.isClosed) c.add(v);
  }

  void _playing(bool v) {
    state = state.copyWith(playing: v);
    _tell(playingController, v);
  }

  void _buffering(bool v) {
    state = state.copyWith(buffering: v);
    _tell(bufferingController, v);
  }

  void _completed(bool v) {
    state = state.copyWith(completed: v);
    _tell(completedController, v);
  }

  void _position(Duration p) {
    state = state.copyWith(position: p);
    _tell(positionController, p);
    final lines = ['', _subs?.at(p) ?? ''];
    if (listEquals(lines, state.subtitle)) return;
    state = state.copyWith(subtitle: lines);
    _tell(subtitleController, lines);
  }

  void _fail(Object e) {
    final why = e is PlatformException ? '${e.code}: ${e.message ?? ''}' : '$e';
    Diag.log('tizen', 'player-failed', {'error': why, 'ready': _ready});
    _buffering(false);
    _tell(errorController, 'Tizen: $why');
  }

  /// A call to the TV's player that may be refused without the film being lost.
  Future<void> _try(String what, Future<void> Function() f) async {
    try {
      await f();
    } catch (e) {
      Diag.log('tizen', 'refused', {'what': what, 'error': '$e'});
    }
  }

  // ---- opening

  @override
  Future<void> open(Playable playable, {bool play = true}) async {
    if (_gone) return;
    final media = switch (playable) {
      Media m => m,
      Playlist p => p.medias[p.index],
      _ => throw ArgumentError('$playable'),
    };
    final mine = ++_opens;
    _media = media;
    _picked = null;
    _openedToJump = false;
    _startAt = media.start != null && media.start! > Duration.zero ? media.start : null;
    _subs = null;
    _pictures = const {};
    _position(Duration.zero);
    _completed(false);
    state = state.copyWith(duration: Duration.zero, buffer: Duration.zero, track: const Track(), tracks: const Tracks());
    _tell(durationController, Duration.zero);
    _tell(bufferController, Duration.zero);
    _tell(trackController, state.track);
    _tell(tracksController, state.tracks);
    _tell(playlistController, Playlist([media]));
    _playing(play);
    _buffering(true);
    if (_hidden) {
      _asleep = true;
      return;
    }
    await _load(media, mine);
  }

  void _hide() {
    _hidden = true;
    if (_gone || _media == null) return;
    Diag.log('tizen', 'hidden', {'at': state.position.inSeconds, 'ready': _ready});
    _asleep = true;
    if (_ready) {
      _startAt = state.completed ? null : _want ?? state.position;
      _picked = (state.track.audio, state.track.video);
    }
    _opens++;
    _playing(false);
    unawaited(_inTurn(_letGo));
  }

  void _show() {
    _hidden = false;
    final media = _media;
    if (_gone || !_asleep || media == null) return;
    _asleep = false;
    _buffering(true);
    unawaited(_load(media, ++_opens));
  }

  Future<void> _load(Media media, int mine) async {
    await _inTurn(() async {
      await _letGo();
      if (_gone || mine != _opens) return;
      try {
        await (_init ??= _tv.init());
        final file = !media.uri.contains('://') || media.uri.startsWith('file://');
        // ignore: deprecated_member_use
        final id = await _tv.create(tv.DataSource(
          sourceType: file ? tv.DataSourceType.file : tv.DataSourceType.network,
          uri: file && !media.uri.startsWith('file://') ? Uri.file(media.uri).toString() : media.uri,
          // The TV takes only these two; sources that want more go through MediaProxy.
          httpHeaders: {
            for (final h in (media.httpHeaders ?? const <String, String>{}).entries)
              if (const ['user-agent', 'cookie'].contains(h.key.toLowerCase())) h.key: h.value
          },
        ));
        if (id == null) throw StateError('no player');
        _id = id;
        _events = _tv.videoEventsFor(id).listen((e) {
          if (mine == _opens && !_gone) unawaited(_event(e));
        }, onError: (Object e) {
          if (mine == _opens && !_gone) _fail(e);
        });
      } catch (e) {
        _init = null;
        if (mine == _opens && !_gone) _fail(e);
      }
    });
  }

  Future<void> _event(tv.VideoEvent e) async {
    switch (e.eventType) {
      case tv.VideoEventType.initialized:
        if (_ready) return;
        await _begin(e.duration ?? Duration.zero, e.size ?? Size.zero);
      case tv.VideoEventType.completed:
        _clock?.cancel();
        _position(state.duration);
        _playing(false);
        _buffering(false);
        _completed(true);
      case tv.VideoEventType.bufferingStart:
        _buffering(true);
      case tv.VideoEventType.bufferingEnd:
        _buffering(false);
      case tv.VideoEventType.bufferingUpdate:
        final held = e.buffered;
        if (held == null || held.isEmpty) return;
        state = state.copyWith(buffer: held.last.end);
        _tell(bufferController, held.last.end);
      default:
        break;
    }
  }

  /// The film is open: from its place, at the volume and speed set, with its voices known.
  Future<void> _begin(Duration duration, Size size) async {
    final id = _id, mine = _opens;
    if (id == null) return;
    bool other() => _gone || mine != _opens;
    _ready = true;
    final w = size.width.round(), h = size.height.round();
    state = state.copyWith(duration: duration, width: w, height: h);
    _tell(durationController, duration);
    _tell(widthController, w);
    _tell(heightController, h);
    view.value = id;
    await _try('volume', () => _tv.setVolume(id, state.volume / 100));
    await _try('awake', () => _tv.setPreventsDisplaySleepDuringVideoPlayback(id, true));
    if (other()) return;
    await _readTracks(id);
    if (other()) return;
    final was = _picked;
    _picked = null;
    if (was != null) {
      if (was.$1.id != state.track.audio.id) await setAudioTrack(was.$1);
      if (was.$2.id != 'auto') await setVideoTrack(was.$2);
      if (other()) return;
    }
    final at = _startAt;
    _startAt = null;
    if (at != null) await seek(at);
    if (other()) return;
    if (state.playing) await _try('play', () => _tv.play(id));
    if (other()) return;
    if (state.rate != 1) await _try('rate', () => _tv.setPlaybackSpeed(id, state.rate));
    if (other()) return;
    _buffering(false);
    _tick();
  }

  void _tick() {
    _clock?.cancel();
    _clock = Timer.periodic(const Duration(milliseconds: 250), (_) => unawaited(_ask()));
  }

  Future<void> _ask() async {
    final id = _id, mine = _opens;
    if (id == null || !_ready || _asking || _jumping != null || !state.playing) return;
    _asking = true;
    try {
      final p = await _tv.getPosition(id);
      // Asked before a jump, answered after it: that is the old place.
      if (mine == _opens && !_gone && _jumping == null && state.playing) _position(p);
    } catch (_) {
      // Between states the player has no place to tell.
    } finally {
      _asking = false;
    }
  }

  Future<void> _letGo() async {
    _want = null;
    _jumping = null;
    _clock?.cancel();
    _clock = null;
    _ready = false;
    final id = _id;
    _id = null;
    if (!_gone) view.value = null;
    await _events?.cancel();
    _events = null;
    if (id != null) await _try('dispose', () => _tv.dispose(id));
  }

  // ---- the remote

  @override
  Future<void> play() async {
    if (_gone) return;
    final again = state.completed;
    _completed(false);
    _playing(true);
    final id = _id;
    if (id == null || !_ready) return;
    if (again) {
      await seek(Duration.zero);
      _tick();
    }
    await _try('play', () => _tv.play(id));
  }

  @override
  Future<void> pause() async {
    if (_gone) return;
    _playing(false);
    final id = _id;
    if (id != null && _ready) await _try('pause', () => _tv.pause(id));
  }

  @override
  Future<void> playOrPause() => state.playing ? pause() : play();

  @override
  Future<void> stop() async {
    if (_gone) return;
    _opens++;
    _media = null;
    _asleep = false;
    _playing(false);
    _buffering(false);
    await _inTurn(_letGo);
  }

  @override
  Future<void> seek(Duration duration) async {
    if (_gone) return;
    final id = _id, mine = _opens;
    if (id == null || !_ready) {
      _startAt = duration;
      return;
    }
    if (state.completed) {
      _completed(false);
      _tick();
    }
    _position(duration);
    _want = duration;
    final now = _jumping;
    if (now != null) return now;
    late final Future<void> mineOwn;
    mineOwn = _jump(id, mine).whenComplete(() {
      if (identical(_jumping, mineOwn)) _jumping = null;
    });
    return _jumping = mineOwn;
  }

  Duration? _want;
  bool _openedToJump = false;

  /// After this long a newer jump is not kept waiting, and after that one the TV has lost it. A
  /// place of a 1080p film took 15-20 s to come (1.1): opened again at 12 s, it began to load anew.
  @visibleForTesting
  static Duration jumpYields = const Duration(seconds: 12), jumpLost = const Duration(seconds: 45);

  Future<void> _jumpTo(int id, Duration to) async {
    final end = DateTime.now().add(jumpLost);
    final jump = _tv.seekTo(id, to);
    for (;;) {
      try {
        return await jump.timeout(jumpYields);
      } on TimeoutException {
        if (_want != null || id != _id || DateTime.now().isAfter(end)) rethrow;
      }
    }
  }

  Future<void>? _jumping;

  /// The TV takes one jump at a time: a second one is refused, and with it the plugin forgets the
  /// first, whose end is then never told (the arrows pressed fast stopped the film's line for 20 s,
  /// 01.01.2027). So they go one by one, and of those asked for meanwhile only the last.
  Future<void> _jump(int id, int mine) async {
    bool other() => _gone || mine != _opens;
    var refused = 0;
    _buffering(true); // the jump takes seconds on a slow source, and the TV tells nothing of it
    // The TV jumps only at the usual speed.
    if (state.rate != 1) await _try('rate', () => _tv.setPlaybackSpeed(id, 1));
    while (_want != null && !other()) {
      final to = _want!;
      _want = null;
      try {
        await _jumpTo(id, to);
        refused = 0;
        _openedToJump = false;
      } catch (e) {
        if (other()) break;
        Diag.log('tizen', 'refused', {'what': 'seek', 'to': to.inSeconds, 'error': '$e'});
        _want ??= to;
        // Not ready for it yet, as a rule: a moment later it is. If not, the film is opened there.
        if (e is! TimeoutException && ++refused < 6) {
          await Future<void>.delayed(const Duration(milliseconds: 400));
          continue;
        }
        // Opened for it already, and refused again: played from where it is.
        if (_openedToJump) {
          _want = null;
          break;
        }
        _openedToJump = true;
        _startAt = _want;
        _want = null;
        Diag.log('tizen', 'opened-to-jump', {'to': _startAt!.inSeconds});
        _picked = (state.track.audio, state.track.video);
        _buffering(true);
        unawaited(_load(_media!, ++_opens));
        return;
      }
    }
    if (other()) return;
    _buffering(false);
    if (state.rate != 1) await _try('rate', () => _tv.setPlaybackSpeed(id, state.rate));
  }

  @override
  Future<void> setVolume(double volume) async {
    if (_gone) return;
    final v = volume.clamp(0.0, 100.0);
    state = state.copyWith(volume: v);
    _tell(volumeController, v);
    final id = _id;
    if (id != null && _ready) await _try('volume', () => _tv.setVolume(id, v / 100));
  }

  @override
  Future<void> setRate(double rate) async {
    if (_gone || rate <= 0) return;
    final was = state.rate;
    state = state.copyWith(rate: rate);
    _tell(rateController, rate);
    final id = _id;
    if (id != null && _ready && was != rate && _jumping == null) {
      await _try('rate', () => _tv.setPlaybackSpeed(id, rate));
    }
  }

  // ---- voices, qualities, subtitles

  Future<void> _readTracks(int id) async {
    var audio = const <tv.VideoAudioTrack>[];
    var video = const <tv.VideoTrack>[];
    await _try('audio-tracks', () async => audio = await _tv.getAudioTracks(id));
    await _try('video-tracks', () async => video = await _tv.getVideoTracks(id));
    if (_gone || id != _id) return;
    _pictures = {for (final v in video) v.id: v};
    state = state.copyWith(
      tracks: Tracks(
        audio: [AudioTrack.auto(), AudioTrack.no(), for (final a in audio) AudioTrack(_mpvId(a.id), a.label, a.language)],
        video: [
          VideoTrack.auto(),
          VideoTrack.no(),
          for (final v in video) VideoTrack(v.id, v.label, null, w: v.width, h: v.height, bitrate: v.bitrate),
        ],
      ),
    );
    _tell(tracksController, state.tracks);
    final on = audio.where((a) => a.isSelected).firstOrNull;
    if (on != null) _chosen(state.track.copyWith(audio: AudioTrack(_mpvId(on.id), on.label, on.language)));
  }

  /// mpv counts tracks from 1, the TV from 0; the app reads mpv's numbers.
  static String _mpvId(String tvId) => '${int.parse(tvId) + 1}';

  void _chosen(Track t) {
    state = state.copyWith(track: t);
    _tell(trackController, t);
  }

  @override
  Future<void> setAudioTrack(AudioTrack track) async {
    final id = _id, n = int.tryParse(track.id);
    if (_gone || id == null || !_ready || n == null) return;
    await _try('audio', () async {
      await _tv.selectAudioTrack(id, '${n - 1}');
      if (!_gone && id == _id) _chosen(state.track.copyWith(audio: track));
    });
  }

  @override
  Future<void> setVideoTrack(VideoTrack track) async {
    final id = _id, want = _pictures[track.id];
    if (_gone || id == null || !_ready || (want == null && track.id != 'auto')) return;
    await _try('video', () async {
      await _tv.selectVideoTrack(id, want);
      if (!_gone && id == _id) _chosen(state.track.copyWith(video: track));
    });
  }

  /// Only subtitles given as text; the ones inside a file the TV's player doesn't hand out.
  @override
  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    if (_gone) return;
    _subs = track.data ? SubtitleLines.parse(track.id) : null;
    _chosen(state.track.copyWith(subtitle: track));
    _position(state.position);
  }

  @override
  Future<Uint8List?> screenshot({String? format = 'image/jpeg', bool includeLibassSubtitles = false}) async => null;

  @override
  Future<void> dispose() async {
    if (_gone) return;
    _gone = true;
    _opens++;
    _life.dispose();
    await _inTurn(_letGo);
    await super.dispose();
    view.dispose();
  }
}
