import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'aligner.dart' show AlignSource;
import 'chroma.dart';
import 'diag.dart';
import 'net.dart' show Net;
import 'tizen.dart';

class RecognizedTrack {
  final String title;
  final String artist;
  final int? releaseYear;
  const RecognizedTrack({required this.title, required this.artist, this.releaseYear});

  String get line => artist.isEmpty ? title : '$artist - $title';
}

/// What the visible player plays now: its stream (null: nothing to listen to), the film's moment
/// in seconds, and whether it plays.
typedef RecognizerNow = ({AlignSource? src, double moment, bool playing});

/// The song playing in the film, shown over the picture: now and then [_take] seconds of the same
/// film's sound from the moment on screen are decoded in a hidden player (no picture, the sound to a
/// file, as fast as it decodes: a few seconds), fingerprinted (chroma.dart) and looked up in AcoustID.
///
/// One hidden player at a time, closed once and awaited: the first version (19.12) started one
/// every 30 s and could close it twice (a new film while one was decoding); mpv then called back
/// into a closed one and the app fell (three times in ten minutes).
class Recognizer extends ChangeNotifier {
  Recognizer._();
  static final shared = Recognizer._();

  static const _clientKey = 'bWMXlHqsbM';
  static const _rate = 11025;

  /// Seconds of sound taken; how often; how long a found song is shown after it was heard.
  static const _take = 14;
  static const _every = Duration(seconds: 45);
  static const _shown = Duration(seconds: 70);

  RecognizedTrack? _current;
  RecognizedTrack? get current => _current;
  DateTime _heardAt = DateTime(2000);

  RecognizerNow Function()? _now;
  Timer? _timer;
  bool _busy = false;
  int _gen = 0;

  /// Off (20.12): AcoustID knows whole files, not a song from the middle under a film's sound
  /// (checked: real film music and clean 20 s excerpts of known songs, nothing found). The code
  /// stays for a service that does (AudD, ACRCloud).
  static const enabled = false;

  /// Starts listening to what [now] says plays (again with every film: a new [now]).
  void watch(RecognizerNow Function() now) {
    if (!enabled) return;
    _now = now;
    _gen++;
    _set(null);
    _timer?.cancel();
    // The first look soon after the film starts, then every [_every].
    _timer = Timer(const Duration(seconds: 12), () {
      unawaited(_tick());
      _timer = Timer.periodic(_every, (_) => unawaited(_tick()));
    });
  }

  void stop() {
    _now = null;
    _gen++;
    _timer?.cancel();
    _timer = null;
    _set(null);
  }

  void _set(RecognizedTrack? t) {
    if (t?.line == _current?.line) return;
    _current = t;
    notifyListeners();
  }

  Future<void> _tick() async {
    if (_current != null && DateTime.now().difference(_heardAt) > _shown) _set(null);
    final now = _now?.call();
    if (_busy || now == null || now.src == null || !now.playing) return;
    _busy = true;
    final gen = _gen;
    try {
      final pcm = await _capture(now.src!, now.moment);
      if (pcm == null || gen != _gen) return;
      final fp = await Isolate.run(() => Chroma.fingerprint(pcm, _rate));
      if (fp == null || gen != _gen) return;
      final track = await _lookup(fp.duration.round(), fp.fingerprint);
      if (gen != _gen) return;
      Diag.log('recognizer', track == null ? 'none' : 'heard', {'at': now.moment.round(), if (track != null) 'track': track.line});
      if (track != null) {
        _heardAt = DateTime.now();
        _set(track);
      }
    } catch (e) {
      Diag.log('recognizer', 'failed', {'error': '$e'});
    } finally {
      _busy = false;
    }
  }

  /// [_take] s of the film's sound from [moment] on, mono [_rate] Hz; null if it did not come.
  static Future<Int16List?> _capture(AlignSource src, double moment) async {
    if (Tizen.on) return null; // needs mpv
    final dir = await getTemporaryDirectory();
    final f = File('${dir.path}/vzor-recognize-${DateTime.now().microsecondsSinceEpoch}.pcm');
    final want = _take * _rate * 2;
    final p = Player(configuration: const PlayerConfiguration(title: 'Vzor recognize'));
    try {
      final np = p.platform;
      if (np is! NativePlayer) return null;
      for (final (k, v) in [
        ('vid', 'no'),
        ('ao', 'pcm'),
        ('ao-pcm-file', f.path),
        ('ao-pcm-waveheader', 'no'),
        ('audio-samplerate', '$_rate'),
        ('audio-channels', 'mono'),
        ('audio-format', 's16'),
        ('hls-bitrate', 'min'),
        ('cache', 'no'),
        ('demuxer-readahead-secs', '5'),
        ('hr-seek', 'yes'),
        if (src.audio != null) ('aid', src.audio!),
      ]) {
        await np.setProperty(k, v);
      }
      await p.open(Media(src.url, httpHeaders: src.headers, start: Duration(milliseconds: (moment * 1000).round())));
      // ao=pcm is not paced: it writes as fast as the sound decodes.
      for (var i = 0; i < 300; i++) {
        if (f.existsSync() && f.lengthSync() >= want) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    } finally {
      // Once, awaited, after open has finished (see the class).
      try {
        await p.dispose().timeout(const Duration(seconds: 5), onTimeout: () {});
      } catch (_) {}
    }
    try {
      if (!f.existsSync()) return null;
      final bytes = await f.readAsBytes();
      final n = (bytes.length < want ? bytes.length : want) ~/ 2;
      if (n < 6 * _rate) return null;
      return Int16List.fromList(bytes.buffer.asInt16List(bytes.offsetInBytes, n));
    } finally {
      try {
        f.deleteSync();
      } catch (_) {}
    }
  }

  static Future<RecognizedTrack?> _lookup(int duration, String fingerprint) async {
    final uri = Uri.https('api.acoustid.org', '/v2/lookup', {
      'client': _clientKey,
      'meta': 'recordings',
      'duration': '$duration',
      'fingerprint': fingerprint,
    });
    final r = await Net.get(uri.toString());
    if (r.status != 200) return null;
    return parse(r.body);
  }

  /// The best AcoustID result with a recording (score 0.7 or more).
  @visibleForTesting
  static RecognizedTrack? parse(String body) {
    final d = jsonDecode(body);
    if (d is! Map || d['status'] != 'ok') return null;
    final results = (d['results'] as List? ?? const []).whereType<Map>().toList()
      ..sort((a, b) => ((b['score'] as num?) ?? 0).compareTo((a['score'] as num?) ?? 0));
    for (final res in results) {
      if (((res['score'] as num?) ?? 0) < 0.7) break;
      for (final rec in (res['recordings'] as List? ?? const []).whereType<Map>()) {
        final title = rec['title'];
        if (title is! String || title.isEmpty) continue;
        final artists = (rec['artists'] as List? ?? const []).whereType<Map>().map((a) => a['name']).whereType<String>();
        return RecognizedTrack(title: title, artist: artists.join(', '));
      }
    }
    return null;
  }
}
