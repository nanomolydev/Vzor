import 'dart:math';
import 'dart:typed_data';

/// The comparison behind Aligner, kept free of the player so it can be tested.
class AlignMath {
  /// Where [a] best matches inside [b] (in values from the start of [b]), by Pearson correlation of
  /// the two loudness lines; [next] is the best match at least 3 s (30 values) away from it, to
  /// tell a clear answer from a repeating sound.
  static ({int lag, double r, double next}) match(List<double> a, List<double> b) {
    final n = a.length;
    if (n == 0 || b.length < n) return (lag: 0, r: 0, next: 0);
    final ma = a.reduce((x, y) => x + y) / n;
    final da = [for (final x in a) x - ma];
    final sa = sqrt(da.fold(0.0, (s, x) => s + x * x));
    // Running sums of b and b² make each window's mean and spread O(1).
    final pre = List<double>.filled(b.length + 1, 0), pre2 = List<double>.filled(b.length + 1, 0);
    for (var i = 0; i < b.length; i++) {
      pre[i + 1] = pre[i] + b[i];
      pre2[i + 1] = pre2[i] + b[i] * b[i];
    }
    final rs = <double>[];
    for (var lag = 0; lag + n <= b.length; lag++) {
      final sum = pre[lag + n] - pre[lag];
      final sb2 = (pre2[lag + n] - pre2[lag]) - sum * sum / n;
      var num = 0.0;
      for (var i = 0; i < n; i++) {
        num += da[i] * b[lag + i];
      }
      rs.add(sa == 0 || sb2 <= 0 ? 0 : num / (sa * sqrt(sb2)));
    }
    var best = 0;
    for (var i = 1; i < rs.length; i++) {
      if (rs[i] > rs[best]) best = i;
    }
    var next = -1.0;
    for (var i = 0; i < rs.length; i++) {
      if ((i - best).abs() > 30 && rs[i] > next) next = rs[i];
    }
    return (lag: best, r: rs[best], next: next);
  }

  /// The speeds two versions of a film play at against each other: the same; 25 frames a second
  /// against 24 (Europe's TV copies run 4% fast); 24 against 23.976.
  static const speeds = [1.0, 25 / 24, 24 / 25, 1.001, 1 / 1.001];

  /// A loudness line made to compare versions: everything quieter than -50 dB counts as one level
  /// (a silent logo in one and a quiet ad in the other are not a match), and each value minus the
  /// mean of the 10 s around it, so the rises and falls of the scene count, not how loud a stretch
  /// is. Two dubs share only the music and noises; on the real ACDN/KINOGO lines this tells the
  /// right place from a wrong one best (tried 1-5 s and -50/-60 dB).
  static List<double> shape(List<double> x) {
    const w = 50;
    final c = [for (final v in x) max(v, -50.0)];
    final pre = List<double>.filled(c.length + 1, 0);
    for (var i = 0; i < c.length; i++) {
      pre[i + 1] = pre[i] + c[i];
    }
    return [
      for (var i = 0; i < c.length; i++)
        c[i] - (pre[min(c.length, i + w + 1)] - pre[max(0, i - w)]) / (min(c.length, i + w + 1) - max(0, i - w)),
    ];
  }

  /// [x] played [k] times longer (k > 1: slower), by the nearest value.
  static List<double> stretch(List<double> x, double k) {
    if (k == 1) return x;
    final n = (x.length * k).floor();
    return [for (var i = 0; i < n; i++) x[min(x.length - 1, (i / k).floor())]];
  }

  /// [match] of [a] in [b] at each of [only] (default [speeds]; a stretched by it), shaped first
  /// (see [shape]); the speed whose peak stands out most.
  static ({int lag, double r, double next, double speed}) matchSpeeds(List<double> a, List<double> b,
      {List<double> only = speeds}) {
    final sb = shape(b);
    ({int lag, double r, double next, double speed})? best;
    for (final k in only) {
      final sa = shape(stretch(a, k));
      if (sa.length > sb.length) continue;
      final m = match(sa, sb);
      if (best == null || m.r - m.next > best.r - best.next) best = (lag: m.lag, r: m.r, next: m.next, speed: k);
    }
    return best ?? (lag: 0, r: 0, next: 0, speed: 1);
  }

  /// Loudness (dB, -80 for silence) every 0.1 s of 16-bit mono PCM at [rate], smoothed over 0.3 s
  /// like a listener hears it.
  static List<double> fromPcm(Int16List pcm, int rate) {
    final step = rate ~/ 10;
    final raw = <double>[];
    for (var i = 0; i + step <= pcm.length; i += step) {
      var sum = 0.0;
      for (var k = i; k < i + step; k++) {
        final v = pcm[k] / 32768;
        sum += v * v;
      }
      raw.add(max(-80.0, 10 * log(sum / step + 1e-12) / ln10));
    }
    return [
      for (var i = 0; i < raw.length; i++)
        (raw[max(0, i - 1)] + raw[i] + raw[min(raw.length - 1, i + 1)]) / 3,
    ];
  }

  /// [fromPcm] of a WAV file as mpv's file writer makes it (16-bit mono, header with the rate). The
  /// data size in the header may be unfinished; everything after the "data" chunk header is read.
  static List<double> fromWav(Uint8List bytes) {
    if (bytes.length < 44) return const [];
    final b = ByteData.sublistView(bytes);
    var rate = 8000;
    var pos = 12;
    while (pos + 8 <= bytes.length) {
      final id = String.fromCharCodes(bytes.sublist(pos, pos + 4));
      final size = b.getUint32(pos + 4, Endian.little);
      if (id == 'fmt ' && pos + 16 <= bytes.length) rate = b.getUint32(pos + 12, Endian.little);
      if (id == 'data') {
        final start = pos + 8;
        final n = (bytes.length - start) ~/ 2;
        final pcm = Int16List(n);
        for (var i = 0; i < n; i++) {
          pcm[i] = b.getInt16(start + 2 * i, Endian.little);
        }
        return fromPcm(pcm, rate);
      }
      pos += 8 + size + (size & 1);
    }
    return const [];
  }
}
