import 'dart:async';
import 'dart:math';

import 'package:media_kit/media_kit.dart';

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
/// No real playback: no picture, a silent audio output that doesn't wait for the clock
/// (ao-null-untimed), so mpv decodes the sound as fast as it downloads.
class Aligner {
  static const _bin = 0.1; // seconds per loudness value
  static const _aHalf = 20.0; // the known stream: this much on both sides of the moment
  static const _search = 75.0; // the other one may be off by up to this much either way

  /// Seconds to add to a position in [a] to get the same scene in [b] (null when unsure).
  static Future<double?> offset(AlignSource a, AlignSource b, double at) async {
    final started = DateTime.now();
    final aFrom = max(0.0, at - _aHalf);
    final bFrom = max(0.0, at - _aHalf - _search);
    final res = await Future.wait([
      _loudness(a, aFrom, 2 * _aHalf),
      _loudness(b, bFrom, 2 * _aHalf + 2 * _search),
    ]);
    final la = res[0], lb = res[1];
    if (la.length < 150 || lb.length < la.length) {
      Diag.log('align', 'short', {'a': la.length, 'b': lb.length});
      return null;
    }
    final m = AlignMath.match(la, lb);
    final off = bFrom + m.lag * _bin - aFrom;
    Diag.log('align', 'result', {
      'at': at.round(),
      'offset': (off * 10).round() / 10,
      'r': (m.r * 100).round() / 100,
      'next': (m.next * 100).round() / 100,
      'ms': Diag.ms(started),
    });
    // A clear peak only: speech and music give r above 0.8; a second place close behind means a
    // repeating sound (music loop, silence) where any answer would be a guess.
    if (m.r < 0.7 || m.r - m.next < 0.12) return null;
    return off;
  }

  /// Momentary loudness (LUFS) every 0.1 s from [from] for [secs] seconds of the stream.
  static Future<List<double>> _loudness(AlignSource s, double from, double secs) async {
    // ffmpeg's info lines (the loudness log) reach mpv clients at level "v".
    final p = Player(configuration: const PlayerConfiguration(muted: true, logLevel: MPVLogLevel.v, title: 'Vzor align'));
    final out = <double>[];
    final done = Completer<void>();
    StreamSubscription<PlayerLog>? sub;
    try {
      final np = p.platform;
      if (np is NativePlayer) {
        await np.setProperty('vid', 'no');
        await np.setProperty('ao', 'null');
        await np.setProperty('hls-bitrate', 'min');
        await np.setProperty('ao-null-untimed', 'yes');
        await np.setProperty('hr-seek', 'yes');
        await np.setProperty('af', 'lavfi=[ebur128=framelog=info]');
        await np.setProperty('cache', 'yes');
        if (s.audio != null) await np.setProperty('aid', s.audio!);
      }
      sub = p.stream.log.listen((l) {
        AlignMath.add(out, l.text);
        if (out.length * _bin >= secs && !done.isCompleted) done.complete();
      });
      p.stream.completed.listen((c) {
        if (c && !done.isCompleted) done.complete();
      });
      await p.open(Media(s.url, httpHeaders: s.headers, start: Duration(milliseconds: (from * 1000).round())));
      await done.future.timeout(const Duration(seconds: 40), onTimeout: () {});
    } catch (e) {
      Diag.log('align', 'probe-failed', {'error': '$e'});
    } finally {
      await sub?.cancel();
      await p.dispose();
    }
    return out;
  }
}
