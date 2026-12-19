import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

/// A sound's fingerprint for AcoustID, as its "fpcalc" makes it (Chromaprint's default algorithm):
/// written here from the algorithm's description, so no program or library has to be shipped
/// (an app may not run a program of its own on iPhone, nor one outside its sandbox on a Mac).
///
/// The sound at 11025 Hz in 4096-sample frames a third apart (Hamming window), each frame's
/// energy summed into 12 notes of the octave (28 to 3520 Hz), smoothed over five frames and
/// normalised; 16 box filters over that picture, each turned into two bits, make one 32-bit
/// number per frame. The numbers are packed and written in base64 as fpcalc writes them.
class ChromaResult {
  const ChromaResult(this.raw, this.duration);

  /// One number per frame (fpcalc -raw).
  final Uint32List raw;

  /// Seconds of sound read.
  final double duration;

  /// The text AcoustID takes as "fingerprint" (fpcalc's FINGERPRINT=).
  String get fingerprint => Chroma.compress(raw);
}

class Chroma {
  static const rate = 11025;
  static const _frame = 4096;
  static const _hop = _frame ~/ 3;
  static const _bands = 12;
  static const _minFreq = 28.0;
  static const _maxFreq = 3520.0;
  static const _smooth = [0.25, 0.75, 1.0, 0.75, 0.25];

  /// (filter kind, first band, bands, frames) and the three thresholds of each of the 16.
  static const _classifiers = <(int, int, int, int, double, double, double)>[
    (0, 4, 3, 15, 1.98215, 2.35817, 2.63523),
    (4, 4, 6, 15, -1.03809, -0.651211, -0.282167),
    (1, 0, 4, 16, -0.298702, 0.119262, 0.558497),
    (3, 8, 2, 12, -0.105439, 0.0153946, 0.135898),
    (3, 4, 4, 8, -0.142891, 0.0258736, 0.200632),
    (4, 0, 3, 5, -0.826319, -0.590612, -0.368214),
    (1, 2, 2, 9, -0.557409, -0.233035, 0.0534525),
    (2, 7, 3, 4, -0.0646826, 0.00620476, 0.0784847),
    (2, 6, 2, 16, -0.192387, -0.029699, 0.215855),
    (2, 1, 3, 2, -0.0397818, -0.00568076, 0.0292026),
    (5, 10, 1, 15, -0.53823, -0.369934, -0.190235),
    (3, 6, 2, 10, -0.124877, 0.0296483, 0.139239),
    (2, 1, 1, 14, -0.101475, 0.0225617, 0.231971),
    (3, 5, 6, 4, -0.0799915, -0.00729616, 0.063262),
    (1, 9, 2, 12, -0.272556, 0.019424, 0.302559),
    (3, 4, 2, 14, -0.164292, -0.0321188, 0.0846339),
  ];

  /// [pcm]: signed 16-bit samples, [channels] interleaved, at [sampleRate]. Null when it is too
  /// short for one number (about 3 s).
  static ChromaResult? fingerprint(Int16List pcm, int sampleRate, {int channels = 1}) {
    var mono = _mono(pcm, channels);
    if (sampleRate != rate) mono = _resample(mono, sampleRate, rate);
    final raw = _raw(mono);
    if (raw.isEmpty) return null;
    return ChromaResult(raw, pcm.length / channels / sampleRate);
  }

  static Int16List _mono(Int16List pcm, int channels) {
    if (channels == 1) return pcm;
    final n = pcm.length ~/ channels;
    final out = Int16List(n);
    for (var i = 0; i < n; i++) {
      var s = 0;
      for (var c = 0; c < channels; c++) {
        s += pcm[i * channels + c];
      }
      out[i] = s ~/ channels;
    }
    return out;
  }

  /// To 11025 Hz through a windowed sinc low-pass (Kaiser, 16 zero crossings each side), the
  /// kernel taken from a table.
  static Int16List _resample(Int16List x, int from, int to) {
    final ratio = to / from;
    final scale = math.min(1.0, ratio);
    final cutoff = 0.9 * scale;
    const half = 16, steps = 512;
    double bessel(double v) {
      var sum = 1.0, term = 1.0;
      for (var k = 1; k < 25; k++) {
        term *= (v / (2 * k)) * (v / (2 * k));
        sum += term;
      }
      return sum;
    }
    // The kernel at distances 0..half (in input samples times scale), steps per unit.
    const beta = 8.0;
    final norm = bessel(beta);
    final table = Float64List(half * steps + 2);
    for (var i = 0; i < table.length; i++) {
      final d = i / steps;
      final r = d / half;
      if (r >= 1) continue;
      final win = bessel(beta * math.sqrt(1 - r * r)) / norm;
      table[i] = win * (d == 0 ? 1.0 : math.sin(math.pi * cutoff * d) / (math.pi * cutoff * d));
    }
    final n = (x.length * ratio).floor();
    final out = Int16List(n);
    final reach = (half / scale).ceil();
    for (var i = 0; i < n; i++) {
      final t = i / ratio;
      final c = t.floor();
      var acc = 0.0, wsum = 0.0;
      final lo = math.max(0, c - reach + 1), hi = math.min(x.length - 1, c + reach);
      for (var j = lo; j <= hi; j++) {
        final pos = (t - j).abs() * scale * steps;
        final k = pos.floor();
        if (k >= half * steps) continue;
        final f = pos - k;
        final w = table[k] + (table[k + 1] - table[k]) * f;
        acc += x[j] * w;
        wsum += w;
      }
      final v = wsum == 0 ? 0.0 : acc / wsum;
      out[i] = v.round().clamp(-32768, 32767);
    }
    return out;
  }

  static Uint32List _raw(Int16List s) {
    if (s.length < _frame) return Uint32List(0);
    // Window, scaled as samples are (to -1..1).
    final window = Float64List(_frame);
    for (var i = 0; i < _frame; i++) {
      window[i] = (0.54 - 0.46 * math.cos(2 * math.pi * i / (_frame - 1))) / 32767.0;
    }
    // Which note each FFT bin adds to.
    final minI = math.max(1, (_frame * _minFreq / rate).round());
    final maxI = math.min(_frame ~/ 2, (_frame * _maxFreq / rate).round());
    final note = Int32List(maxI);
    for (var i = minI; i < maxI; i++) {
      final freq = i * rate / _frame;
      final octave = math.log(freq / (440.0 / 16.0)) / math.ln2;
      note[i] = (_bands * (octave - octave.floor())).toInt();
    }
    final fft = _Fft(_frame);
    final re = Float64List(_frame), im = Float64List(_frame);
    final frames = (s.length - _frame) ~/ _hop + 1;
    final chroma = <Float64List>[];
    for (var f = 0; f < frames; f++) {
      final off = f * _hop;
      for (var i = 0; i < _frame; i++) {
        re[i] = s[off + i] * window[i];
        im[i] = 0;
      }
      fft.run(re, im);
      final c = Float64List(_bands);
      for (var i = minI; i < maxI; i++) {
        c[note[i]] += re[i] * re[i] + im[i] * im[i];
      }
      chroma.add(c);
    }
    // Smoothed over five frames, then each made of length 1 (a quiet one all zeros).
    final rows = <Float64List>[];
    for (var f = _smooth.length - 1; f < chroma.length; f++) {
      final r = Float64List(_bands);
      for (var k = 0; k < _smooth.length; k++) {
        final c = chroma[f - (_smooth.length - 1) + k];
        for (var b = 0; b < _bands; b++) {
          r[b] += _smooth[k] * c[b];
        }
      }
      var sq = 0.0;
      for (final v in r) {
        sq += v * v;
      }
      final norm = math.sqrt(sq);
      for (var b = 0; b < _bands; b++) {
        r[b] = norm < 0.01 ? 0 : r[b] / norm;
      }
      rows.add(r);
    }
    // The picture summed from its corner, so any box's sum is four lookups.
    const width = 16;
    if (rows.length < width) return Uint32List(0);
    final sum = List.generate(rows.length + 1, (_) => Float64List(_bands + 1));
    for (var t = 0; t < rows.length; t++) {
      for (var b = 0; b < _bands; b++) {
        sum[t + 1][b + 1] = rows[t][b] + sum[t][b + 1] + sum[t + 1][b] - sum[t][b];
      }
    }
    double area(int x1, int y1, int x2, int y2) => sum[x2][y2] - sum[x1][y2] - sum[x2][y1] + sum[x1][y1];
    double cmp(double a, double b) => math.log(1.0 + a) - math.log(1.0 + b);
    double apply(int kind, int x, int y, int w, int h) {
      switch (kind) {
        case 0:
          return cmp(area(x, y, x + w, y + h), 0);
        case 1:
          final h2 = h ~/ 2;
          return cmp(area(x, y + h2, x + w, y + h), area(x, y, x + w, y + h2));
        case 2:
          final w2 = w ~/ 2;
          return cmp(area(x + w2, y, x + w, y + h), area(x, y, x + w2, y + h));
        case 3:
          final w2 = w ~/ 2, h2 = h ~/ 2;
          return cmp(area(x, y + h2, x + w2, y + h) + area(x + w2, y, x + w, y + h2),
              area(x, y, x + w2, y + h2) + area(x + w2, y + h2, x + w, y + h));
        case 4:
          final h3 = h ~/ 3;
          return cmp(area(x, y + h3, x + w, y + 2 * h3), area(x, y, x + w, y + h3) + area(x, y + 2 * h3, x + w, y + h));
        default:
          final w3 = w ~/ 3;
          return cmp(area(x + w3, y, x + 2 * w3, y + h), area(x, y, x + w3, y + h) + area(x + 2 * w3, y, x + w, y + h));
      }
    }
    const gray = [0, 1, 3, 2];
    final out = Uint32List(rows.length - width + 1);
    for (var x = 0; x < out.length; x++) {
      var bits = 0;
      for (final c in _classifiers) {
        final v = apply(c.$1, x, c.$2, c.$4, c.$3);
        final q = v < c.$6 ? (v < c.$5 ? 0 : 1) : (v < c.$7 ? 2 : 3);
        bits = ((bits << 2) | gray[q]) & 0xffffffff;
      }
      out[x] = bits;
    }
    return out;
  }

  /// fpcalc's text: algorithm and count, then each number's changed bits as gaps between them
  /// (three bits each, a gap of 7 and more with the rest in five bits after), base64 for URLs.
  static String compress(Uint32List raw, {int algorithm = 1}) {
    final normal = <int>[], extra = <int>[];
    var last = 0;
    for (final cur in raw) {
      var x = (cur ^ last) & 0xffffffff;
      last = cur;
      var bit = 1, lastBit = 0;
      while (x != 0) {
        if (x & 1 == 1) {
          final v = bit - lastBit;
          if (v >= 7) {
            normal.add(7);
            extra.add(v - 7);
          } else {
            normal.add(v);
          }
          lastBit = bit;
        }
        x >>= 1;
        bit++;
      }
      normal.add(0);
    }
    final out = BytesBuilder()
      ..addByte(algorithm)
      ..addByte((raw.length >> 16) & 0xff)
      ..addByte((raw.length >> 8) & 0xff)
      ..addByte(raw.length & 0xff);
    // Three bits a value, the first value in the lowest bits.
    var acc = 0, have = 0;
    for (final v in normal) {
      acc |= (v & 7) << have;
      have += 3;
      while (have >= 8) {
        out.addByte(acc & 0xff);
        acc >>= 8;
        have -= 8;
      }
    }
    if (have > 0) out.addByte(acc & 0xff);
    // The rest of the long gaps, five bits each, the same way.
    acc = 0;
    have = 0;
    for (final v in extra) {
      acc |= (v & 31) << have;
      have += 5;
      while (have >= 8) {
        out.addByte(acc & 0xff);
        acc >>= 8;
        have -= 8;
      }
    }
    if (have > 0) out.addByte(acc & 0xff);
    return base64Url.encode(out.toBytes()).replaceAll('=', '');
  }
}

/// An in-place radix-2 FFT of one size.
class _Fft {
  _Fft(this.n)
      : cos = Float64List(n ~/ 2),
        sin = Float64List(n ~/ 2),
        rev = Int32List(n) {
    for (var i = 0; i < n ~/ 2; i++) {
      cos[i] = math.cos(2 * math.pi * i / n);
      sin[i] = -math.sin(2 * math.pi * i / n);
    }
    final bits = (math.log(n) / math.ln2).round();
    for (var i = 0; i < n; i++) {
      var r = 0;
      for (var b = 0; b < bits; b++) {
        if (i & (1 << b) != 0) r |= 1 << (bits - 1 - b);
      }
      rev[i] = r;
    }
  }

  final int n;
  final Float64List cos, sin;
  final Int32List rev;

  void run(Float64List re, Float64List im) {
    for (var i = 0; i < n; i++) {
      final j = rev[i];
      if (j > i) {
        final tr = re[i], ti = im[i];
        re[i] = re[j];
        im[i] = im[j];
        re[j] = tr;
        im[j] = ti;
      }
    }
    for (var size = 2; size <= n; size <<= 1) {
      final half = size >> 1, step = n ~/ size;
      for (var start = 0; start < n; start += size) {
        for (var k = 0; k < half; k++) {
          final wr = cos[k * step], wi = sin[k * step];
          final a = start + k, b = a + half;
          final xr = re[b] * wr - im[b] * wi;
          final xi = re[b] * wi + im[b] * wr;
          re[b] = re[a] - xr;
          im[b] = im[a] - xi;
          re[a] += xr;
          im[a] += xi;
        }
      }
    }
  }
}
