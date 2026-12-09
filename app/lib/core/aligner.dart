import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'align_math.dart';
import 'diag.dart';

/// One stream to compare: its link and the headers it plays with.
class AlignSource {
  const AlignSource(this.url, this.headers, {this.audio});
  final String url;
  final Map<String, String> headers;

  /// mpv's id of the audio track to listen to (a dub among several in one stream); null: default.
  final String? audio;
}

/// Finds how far apart the same scene is in two versions of a video (another player, another
/// cut, ads or an intro sewn in). A piece of each is decoded in hidden players at the lowest
/// quality; the loudness of their sound (ffmpeg's ebur128, every 0.1 s) is
/// compared. The sound of a film is the same in every version, so its loudness line matches
/// where the scenes match, whatever the picture quality, logo or ad.
///
/// No real playback: no picture, the sound goes to a file instead of the speakers.
class Aligner {
  static const _bin = 0.1; // seconds per loudness value
  // The known stream: this much on both sides of the moment. 60 s, not 40: on the real lines of two
  // dubs the right place stood out as much, unrelated sound far less (0.04-0.18 instead of 0.17-0.25).
  static const _aHalf = 30.0;
  static double get half => _aHalf;

  /// The first measure of a pair not before this moment: the very start (logos, silence, an intro
  /// one version has and the other hasn't) matched nothing on the real lines.
  static const firstAt = 50.0;
  static const _search = 75.0; // the other one may be off by up to this much either way

  static double knownFrom(double at) => max(0.0, at - _aHalf);
  static double searchFrom(double at) => max(0.0, at - _aHalf - _search);

  /// The loudness line of 60 s of [a] around [at] (to compare here or to send to a friend).
  static Future<List<double>> known(AlignSource a, double at) => _loudness(a, knownFrom(at), 2 * _aHalf);

  /// The loudness line of [b] wide around [at], to look for the known piece in.
  static Future<List<double>> search(AlignSource b, double at) => _loudness(b, searchFrom(at), 2 * _aHalf + 2 * _search);

  /// Where the scene of [a] near [aAt] is in [b], looked for around [bAt] (default: the same
  /// moment; when an earlier measure says where it should be, there).
  static Future<Fit?> offset(AlignSource a, AlignSource b, double aAt, {double? bAt, List<double>? speeds}) async {
    final res = await Future.wait([known(a, aAt), search(b, bAt ?? aAt)]);
    return measure(res[0], aAt, res[1], bAt ?? aAt, speeds: speeds);
  }

  /// The same from two loudness lines: [la] made by [known] around [aAt], [lb] by [search] around
  /// [bAt]. [speeds]: only these (once a pair's speed is known); null when a line is too short.
  /// [aFrom], [bFrom]: where the lines begin when a friend's app says so (another version may cut
  /// them otherwise).
  static Fit? measure(List<double> la, double aAt, List<double> lb, double bAt,
      {List<double>? speeds, double? aFrom, double? bFrom}) {
    aFrom ??= knownFrom(aAt);
    bFrom ??= searchFrom(bAt);
    if (la.length < 150 || lb.length < la.length * 1.05) {
      Diag.log('align', 'short', {'a': la.length, 'b': lb.length});
      return null;
    }
    final m = AlignMath.matchSpeeds(la, lb, only: speeds ?? AlignMath.speeds);
    final fit = Fit(aFrom, bFrom + m.lag * _bin, m.speed, m.r, m.next);
    Diag.log('align', 'result', {
      'at': aAt.round(),
      'b-at': bAt.round(),
      'offset': (fit.shiftAt(aAt) * 10).round() / 10,
      'speed': (m.speed * 10000).round() / 10000,
      'r': (m.r * 100).round() / 100,
      'next': (m.next * 100).round() / 100,
    });
    // Not clear: both lines go to the log (dB, whole numbers), to see why (silence, another cut).
    if (!fit.clear) {
      Diag.log('align', 'lines', {
        'at': aAt.round(),
        'a': [for (final x in la) x.round()].join(','),
        'b': [for (final x in lb) x.round()].join(','),
      });
    }
    return fit;
  }

  /// Loudness every 0.1 s from [from] for [secs] seconds of the stream. A hidden player writes the
  /// sound to a file (8 kHz mono, no picture; the file writer doesn't wait for the clock, so it goes
  /// as fast as the stream downloads) and the loudness is counted here. Not from ffmpeg's log: mpv
  /// gives ffmpeg's messages to the first player of the app only, never to these.
  static Future<List<double>> _loudness(AlignSource s, double from, double secs) async {
    final p = Player(configuration: const PlayerConfiguration(title: 'Vzor align'));
    final dir = await getTemporaryDirectory();
    final file = File('${dir.path}/vzor-align-${DateTime.now().microsecondsSinceEpoch}-${_n++}.wav');
    final done = Completer<void>();
    final began = DateTime.now();
    var timedOut = false;
    final errors = <String>[];
    _active.add(done);
    StreamSubscription<bool>? sub;
    try {
      final np = p.platform;
      if (np is! NativePlayer) return const [];
      for (final (k, v) in [
        ('vid', 'no'),
        ('ao', 'pcm'),
        ('ao-pcm-file', file.path),
        ('audio-samplerate', '8000'),
        ('audio-channels', 'mono'),
        ('audio-format', 's16'),
        ('hls-bitrate', 'min'),
        ('demuxer-lavf-o', 'http_persistent=0'),
        ('hr-seek', 'yes'),
        ('end', (from + secs).toStringAsFixed(1)),
        if (s.audio != null) ('aid', s.audio!),
      ]) {
        await np.setProperty(k, v);
      }
      lastError = null;
      p.stream.error.listen((e) {
        lastError = e;
        if (errors.length < 4) errors.add(e.length > 120 ? e.substring(0, 120) : e);
      });
      sub = p.stream.completed.listen((c) {
        if (c && !done.isCompleted) done.complete();
      });
      await p.open(Media(s.url, httpHeaders: s.headers, start: Duration(milliseconds: (from * 1000).round())));
      await done.future.timeout(const Duration(seconds: 45), onTimeout: () => timedOut = true);
    } catch (e) {
      lastError = '$e';
      Diag.log('align', 'probe-failed', {'error': '$e'});
    } finally {
      _active.remove(done);
      await sub?.cancel();
      // Closing the player closes the file (a hung close must not hang the measuring).
      await p.dispose().timeout(const Duration(seconds: 5), onTimeout: () {});
    }
    try {
      if (!file.existsSync()) {
        Diag.log('align', 'probe', {'from': from.round(), 'secs': secs.round(), 'got': 0, 'ms': Diag.ms(began), 'nofile': true, if (timedOut) 'timeout': true, if (errors.isNotEmpty) 'errors': errors});
        lastError = 'файл звука не создан';
        return const [];
      }
      final bytes = file.readAsBytesSync();
      final line = AlignMath.fromWav(bytes);
      Diag.log('align', 'probe', {
        'host': Uri.tryParse(s.url)?.host,
        'file': Uri.tryParse(s.url)?.pathSegments.lastOrNull,
        'from': from.round(),
        'secs': secs.round(),
        'got': line.length / 10,
        'ms': Diag.ms(began),
        if (timedOut) 'timeout': true,
        if (errors.isNotEmpty) 'errors': errors,
      });
      return line;
    } catch (e) {
      Diag.log('align', 'read-failed', {'error': '$e'});
      return const [];
    } finally {
      try {
        file.deleteSync();
      } catch (_) {}
    }
  }

  static int _n = 0;

  /// The hidden players measuring now: [stopAll] ends them (what they heard so far is kept).
  static final _active = <Completer<void>>{};

  /// Another episode or film: measuring the old one only takes the network (ACDN's link for the
  /// new one waited 25 s behind it and the player gave up on ACDN).
  static void stopAll() {
    for (final c in _active.toList()) {
      if (!c.isCompleted) c.complete();
    }
  }

  /// What went wrong in the last probe (said to friends who asked for a sound line).
  static String? lastError;
}

/// One measure of where a scene of version A is in version B: A's [x] is B's [y], and B plays
/// [speed] seconds for each second of A (copies at 25 frames a second run 4% faster than 24 ones:
/// the shift between them grows by 2.4 s a minute). Holds until an ad or a cut in one of them;
/// past one, a new measure gives a new fit.
class Fit {
  const Fit(this.x, this.y, this.speed, [this.r = 1, this.next = 0]);
  final double x, y, speed, r, next;

  double map(double at) => y + (at - x) * speed;
  double shiftAt(double at) => map(at) - at;
  Fit get inverse => Fit(y, x, 1 / speed, r, next);

  /// How far the peak stands out from the best place 3 s or more away from it. Two dubs share only
  /// music and noises: with 60 s lines the right place gave 0.25-0.3 on real lines, unrelated sound
  /// up to 0.18, so one measure alone counts from 0.25, two that agree from 0.13.
  double get gap => r - next;
  bool get clear => gap >= 0.25;
  bool get likely => gap >= 0.13;

  /// The same line through both: the same speed and the same place within a second.
  bool agrees(Fit o) => (speed - o.speed).abs() < 0.0005 && (map(o.x) - o.y).abs() <= 1.0;

  @override
  String toString() => 'x ${x.toStringAsFixed(1)} -> ${y.toStringAsFixed(1)} x${speed.toStringAsFixed(4)}';
}
