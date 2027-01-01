import 'dart:async';
import 'dart:io';

import 'package:flutter_webrtc/flutter_webrtc.dart' show WebRTC;
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'aligner.dart' show AlignSource;
import 'diag.dart';
import 'tizen.dart';

/// The film taken out of the microphone in a call: friends heard the film from this device's
/// speakers along with the voice (19.12). A hidden player decodes the same film's sound into a file
/// (no picture, nothing played; the lowest quality), a few seconds ahead of the visible one; the
/// echo canceller next to RNNoise (vzor_echo.c) takes that sound as its reference, as a call does
/// with a friend's voice from the speaker, and subtracts what of it the microphone hears.
///
/// The player tells [follow] where the film is several times a second while the call is on.
class FilmTap {
  FilmTap._();
  static final shared = FilmTap._();

  static const _rate = 48000;

  /// Ahead of the visible player: paused past [_ahead], on again under [_behind].
  static const _ahead = 12.0, _behind = 5.0;

  /// A new file this often (the old one is dropped once the new one is ahead): an hour in one file
  /// would be 350 MB.
  static const _turn = Duration(minutes: 3);

  _Tap? _tap, _next;
  String? _key;
  Timer? _report;

  bool get running => _tap != null;

  /// The visible player now: its stream (null: nothing to follow), the film's moment, speed,
  /// whether it plays, and its volume (0..100, mpv's: cubic).
  void follow(AlignSource? src, double moment, double speed, bool playing, double volume) {
    final key = src == null ? null : '${src.url}|${src.audio}';
    if (key == null) return stop();
    final tap = _tap;
    final behind = tap != null && key == _key && moment >= tap.start - 0.5 && moment <= tap.position + 20 && !tap.covers(moment);
    // A tap that fell behind starts anew at most every 30 s (a slow source would restart it endlessly),
    // one that wrote next to nothing after 12 s: on Android (20.12) the first one at a call's start
    // stood at 1.7 s of sound while the network was slow and nothing was taken out for half a minute.
    final stuck = (tap?.writtenSeconds() ?? 0) < 3;
    // One that stopped writing (a piece that never came: 3.2 s of sound, then nothing for 30 s with the
    // film whole in the microphone, 23.12): anew after 5 s without a new sound, 10 s after its start.
    final halted = tap != null && tap.halted;
    final wait = Duration(seconds: halted ? 10 : stuck ? 12 : 30);
    if (tap == null || key != _key || ((!tap.covers(moment) || (halted && moment > tap.position)) && (!(behind || halted) || DateTime.now().difference(tap.began) > wait))) {
      if (behind) Diag.log('film-tap', 'behind', {'by': (moment - tap.position).round()});
      _start(src!, key, moment);
      return;
    }
    _clock(moment, speed, playing, volume);
    tap.pace(moment);
    final next = _next;
    if (next != null) {
      next.pace(moment);
      // The new file takes over once it is ahead of the film.
      if (next.covers(moment) && next.position >= moment + 1) {
        _next = null;
        _tap = next;
        // The old file closed only after the canceller reads the new one (Windows can't delete an
        // open file).
        unawaited(_use(next).whenComplete(tap.close));
      } else if (DateTime.now().difference(next.began) > const Duration(seconds: 40)) {
        _next = null;
        unawaited(next.close());
      }
    } else if (DateTime.now().difference(tap.began) > _turn) {
      _next = _Tap.open(src!, moment);
    }
  }

  void stop() {
    if (_tap == null && _next == null) return;
    Diag.log('film-tap', 'stop');
    _report?.cancel();
    _report = null;
    unawaited(_native({'op': 'open', 'path': null, 'rate': _rate}));
    final a = _tap, b = _next;
    _tap = _next = null;
    _key = null;
    if (a != null) unawaited(a.close());
    if (b != null) unawaited(b.close());
  }

  void _start(AlignSource src, String key, double moment) {
    final old = _tap, oldNext = _next;
    _key = key;
    _next = null;
    final tap = _tap = _Tap.open(src, moment);
    Diag.log('film-tap', old == null ? 'start' : 'restart', {'at': moment.round(), 'host': Uri.tryParse(src.url)?.host});
    if (old != null) unawaited(old.close());
    if (oldNext != null) unawaited(oldNext.close());
    unawaited(tap.ready.then((ok) async {
      if (ok && identical(_tap, tap)) await _use(tap);
    }));
    _report ??= Timer.periodic(const Duration(seconds: 15), (_) async {
      try {
        final taken = await WebRTC.invokeMethod<double, dynamic>('vzorFilm', {'op': 'taken'});
        final t = _tap;
        Diag.log('film-tap', 'taken', {
          'db': taken == null ? null : (taken * 10).round() / 10,
          'ahead': t == null ? null : (t.position - _lastMoment).round(),
          // What the canceller works with (20.12: Android showed 0.0 dB for minutes, no way to tell why).
          ...await _stats(),
          if (t != null) 'tap': {'start': t.start.round(), 'pos': t.position.round(), 'paused': t._paused, 'file': t.writtenSeconds()},
        });
      } catch (_) {}
    });
  }

  static double _r(Object? v, [int d = 1]) {
    final x = v is num ? v.toDouble() : 0.0;
    final m = d == 0 ? 1 : (d == 1 ? 10 : 100);
    return (x * m).round() / m;
  }

  /// The native side's numbers (vzor_film_stats); empty on a build without them.
  static Future<Map<String, Object?>> _stats() async {
    try {
      final v = await WebRTC.invokeMethod<List<dynamic>, dynamic>('vzorFilm', {'op': 'stats'});
      if (v == null || v.length < 14) return const {};
      return {
        'native': {
          'file': v[0] == 1,
          'written': _r(v[1]),
          'mapStart': _r(v[2]),
          'refAt': _r(v[3]),
          'clock': _r(v[4]),
          'clockAge': _r(v[5], 2),
          'playing': v[6] == 1,
          'gain': _r(v[7], 2),
          'frames': (v[8] as num).round(),
          'withFile': (v[9] as num).round(),
          'refRms': _r(v[10], 0),
          'micRms': _r(v[11], 0),
          'rate': (v[12] as num).round(),
          'perFrame': (v[13] as num).round(),
          if (v.length > 15) 'shiftMs': (v[14] as num).round(),
          if (v.length > 15) 'delayConf': _r(v[15], 2),
          if (v.length > 16) 'clipPct': _r(v[16], 2),
          // The microphone's sound the phone lost (TECNO, 23.12: 2..7 ms about once a second).
          if (v.length > 17) 'lostMs': _r(v[17], 0),
        },
      };
    } catch (e) {
      return {'native': '$e'};
    }
  }

  Future<void> _use(_Tap t) async {
    final path = t.path;
    if (path == null) return;
    await _native({'op': 'open', 'path': path, 'rate': _rate});
    await _native({'op': 'map', 'start': t.start});
  }

  double _lastMoment = 0;

  void _clock(double moment, double speed, bool playing, double volume) {
    _lastMoment = moment;
    final v = (volume / 100).clamp(0.0, 1.5);
    unawaited(_native({'op': 'clock', 'moment': moment, 'speed': speed, 'playing': playing, 'gain': v * v * v}));
  }

  static bool _missing = false;

  static Future<void> _native(Map<String, Object?> args) async {
    if (_missing) return;
    try {
      await WebRTC.invokeMethod<void, dynamic>('vzorFilm', args);
    } catch (e) {
      // A build without it (an old native part): nothing to do, said once.
      _missing = true;
      Diag.log('film-tap', 'native-missing', {'error': '$e'});
    }
  }
}

/// One hidden player writing the film's sound from [start] on into its file.
class _Tap {
  _Tap._(this.start);

  final double start;
  final began = DateTime.now();
  Player? _player;
  String? path;
  bool _paused = false;
  bool _closed = false;
  final _ready = Completer<bool>();
  Future<bool> get ready => _ready.future;

  /// The film's moment it has written up to.
  double get position {
    final p = _player;
    if (p == null) return start;
    final s = p.state.position.inMilliseconds / 1000;
    return s > start ? s : start;
  }

  /// Seconds of sound in its file so far (null: no file yet).
  double? writtenSeconds() {
    final f = path;
    if (f == null) return null;
    try {
      return ((File(f).lengthSync() / 2 / FilmTap._rate) * 10).round() / 10;
    } catch (_) {
      return null;
    }
  }

  /// Its file holds [moment] (or will in a moment): not a jump back before its start nor far ahead.
  /// Behind the film it has nothing for the canceller (20.12, Android: 5..17 s behind for minutes,
  /// 0.0 dB taken): after its first 15 s, more than 2 s behind counts as not covering, and a new
  /// one starts where the film is (at most every 30 s, see [FilmTap.follow]).
  bool covers(double moment) =>
      moment >= start - 0.5 &&
      moment <= position + 20 &&
      (moment <= position + 2 || DateTime.now().difference(began) < const Duration(seconds: 15));

  double _seen = -1;
  DateTime _moved = DateTime.now();

  /// Not paused by [pace], yet its position has stood still for 5 s.
  bool get halted {
    final now = DateTime.now();
    if (_paused || position != _seen) {
      _seen = position;
      _moved = now;
    }
    return now.difference(_moved) > const Duration(seconds: 5);
  }

  static _Tap open(AlignSource src, double moment) {
    final t = _Tap._(moment < 0 ? 0 : moment);
    unawaited(t._open(src));
    return t;
  }

  Future<void> _open(AlignSource src) async {
    if (Tizen.on) return _ready.complete(false); // needs mpv
    try {
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}/vzor-film-${DateTime.now().microsecondsSinceEpoch}.pcm');
      final p = _player = Player(configuration: const PlayerConfiguration(title: 'Vzor film tap'));
      final np = p.platform;
      if (np is! NativePlayer || _closed) {
        _ready.complete(false);
        return;
      }
      for (final (k, v) in [
        ('vid', 'no'),
        ('ao', 'pcm'),
        ('ao-pcm-file', f.path),
        ('ao-pcm-waveheader', 'no'),
        ('audio-samplerate', '${FilmTap._rate}'),
        ('audio-channels', 'mono'),
        ('audio-format', 's16'),
        ('hls-bitrate', 'min'),
        // Read only a little ahead: it is paused most of the time and must not download meanwhile.
        ('cache', 'no'),
        ('demuxer-readahead-secs', '5'),
        ('hr-seek', 'yes'),
        if (src.audio != null) ('aid', src.audio!),
      ]) {
        await np.setProperty(k, v);
      }
      path = f.path;
      await p.open(Media(src.url, httpHeaders: src.headers, start: Duration(milliseconds: (start * 1000).round())));
      // Ready once it writes (the file exists). A minute: on Android (20.12) CCDN took longer than
      // the 10 s this waited, the tap then wrote 3 minutes of sound the canceller never opened.
      for (var i = 0; i < 600 && !_closed; i++) {
        if (f.existsSync() && f.lengthSync() > FilmTap._rate) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      if (!_ready.isCompleted) _ready.complete(!_closed && f.existsSync());
    } catch (e) {
      Diag.log('film-tap', 'open-failed', {'error': '$e'});
      if (!_ready.isCompleted) _ready.complete(false);
    }
  }

  /// Kept [FilmTap._behind]..[FilmTap._ahead] s ahead of the film.
  void pace(double moment) {
    final p = _player;
    if (p == null || _closed) return;
    final lead = position - moment;
    if (!_paused && lead > FilmTap._ahead) {
      _paused = true;
      unawaited(p.pause());
    } else if (_paused && lead < FilmTap._behind) {
      _paused = false;
      unawaited(p.play());
    }
  }

  Future<void> close() async {
    _closed = true;
    if (!_ready.isCompleted) _ready.complete(false);
    final p = _player;
    _player = null;
    try {
      await p?.dispose().timeout(const Duration(seconds: 5), onTimeout: () {});
    } catch (_) {}
    final f = path;
    if (f != null) {
      try {
        File(f).deleteSync();
      } catch (_) {}
    }
  }
}
