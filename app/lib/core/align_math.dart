import 'dart:math';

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

  static final _line = RegExp(r't:\s*([\d.]+)\s+TARGET:\S+\s+LUFS\s+M:\s*(-?[\d.]+)');

  /// Adds the momentary loudness from one ffmpeg ebur128 log line ("t: 1.2 … M: -23.4") to [out],
  /// which holds a value per 0.1 s from the start (gaps filled with the last value, silence at -70).
  static void add(List<double> out, String text) {
    final m = _line.firstMatch(text);
    if (m == null) return;
    final idx = (double.parse(m.group(1)!) / 0.1).round() - 1;
    if (idx < 0) return;
    while (out.length < idx) {
      out.add(out.isEmpty ? -70 : out.last);
    }
    if (out.length == idx) out.add(max(-70.0, double.parse(m.group(2)!)));
  }
}
