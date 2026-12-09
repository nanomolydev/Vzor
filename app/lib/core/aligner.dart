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
  static const _aHalf = 20.0; // the known stream: this much on both sides of the moment
  static const _search = 75.0; // the other one may be off by up to this much either way

  static double knownFrom(double at) => max(0.0, at - _aHalf);
  static double searchFrom(double at) => max(0.0, at - _aHalf - _search);

  /// The loudness line of 40 s of [a] around [at] (to compare here or to send to a friend).
  static Future<List<double>> known(AlignSource a, double at) => _loudness(a, knownFrom(at), 2 * _aHalf);

  /// The loudness line of [b] wide around [at], to look for the known piece in.
  static Future<List<double>> search(AlignSource b, double at) => _loudness(b, searchFrom(at), 2 * _aHalf + 2 * _search);

  /// Seconds to add to a position in [a] to get the same scene in [b], and how sure (see [measure]).
  static Future<Shift?> offset(AlignSource a, AlignSource b, double at) async {
    final res = await Future.wait([known(a, at), search(b, at)]);
    return measure(res[0], res[1], at);
  }

  /// The same from two loudness lines made by [known] and [search] around the same [at]; null when
  /// a line is too short to compare.
  static Shift? measure(List<double> la, List<double> lb, double at) {
    final aFrom = knownFrom(at), bFrom = searchFrom(at);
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
    });
    final shift = Shift(off, m.r, m.next);
    // Not clear: both lines go to the log (dB, whole numbers), to see why (another speed, silence,
    // another cut).
    if (!shift.clear) {
      Diag.log('align', 'lines', {
        'at': at.round(),
        'a': [for (final x in la) x.round()].join(','),
        'b': [for (final x in lb) x.round()].join(','),
      });
    }
    return shift;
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
      p.stream.error.listen((e) => lastError = e);
      sub = p.stream.completed.listen((c) {
        if (c && !done.isCompleted) done.complete();
      });
      await p.open(Media(s.url, httpHeaders: s.headers, start: Duration(milliseconds: (from * 1000).round())));
      await done.future.timeout(const Duration(seconds: 45), onTimeout: () {});
    } catch (e) {
      lastError = '$e';
      Diag.log('align', 'probe-failed', {'error': '$e'});
    } finally {
      await sub?.cancel();
      // Closing the player closes the file (a hung close must not hang the measuring).
      await p.dispose().timeout(const Duration(seconds: 5), onTimeout: () {});
    }
    try {
      if (!file.existsSync()) {
        lastError = 'файл звука не создан';
        return const [];
      }
      final bytes = file.readAsBytesSync();
      return AlignMath.fromWav(bytes);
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

  /// What went wrong in the last probe (said to friends who asked for a sound line).
  static String? lastError;
}

class Shift {
  const Shift(this.seconds, this.r, this.next);
  final double seconds, r, next;

  /// A clear peak: speech and music give r above 0.8; a second place close behind means a
  /// repeating sound (music loop, silence) where any answer would be a guess.
  bool get clear => r >= 0.7 && r - next >= 0.12;

  /// Not clear alone but worth keeping: friends on two players often hear two dubs, only the music
  /// and noises are the same (r 0.6-0.7 there). Two of these at different moments that agree are
  /// taken (see the player).
  bool get likely => r >= 0.6 && r - next >= 0.1;
}
