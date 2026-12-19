import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/chroma.dart';

/// 20 s of three saw and square tones changing every quarter second, made of whole numbers only
/// (the same in any language), and what fpcalc 1.5.1 says for it.
Int16List _synth() {
  const rate = 11025, n = rate * 20;
  const periods = [25, 31, 37, 42, 50, 56, 63, 71, 84, 94, 100, 112, 126, 141, 150, 168];
  final out = Int16List(n);
  for (var i = 0; i < n; i++) {
    final k = i ~/ 2756;
    final p1 = periods[k % 16], p2 = periods[(k * 7 + 3) % 16] * 2, p3 = periods[(k * 5 + 1) % 16] ~/ 2 + 3;
    final v = (i % p1) * 6000 ~/ p1 + (i % p2) * 4000 ~/ p2 + ((i ~/ p3) % 2) * 3000 - 6500;
    out[i] = v.clamp(-32768, 32767);
  }
  return out;
}

const _fpcalc =
    'AQAAjIkWSnwGVcdzPMmhB6FP2EepHU8V_Aj1GqKaHFuYPIHmS8SzwCOD3MbzxXhiDQkX5JwuXLnAvEUTLTmefEfzIDyS96CUcA7uJMeO7xFyZSlUU8Zz3IKeCPmJxiglHs-SJMUv5Am0JHdwKlfRLLpy6PoRfmjqHN-F5tGFkNmRfEmUS9h59CWa9AObjBOJZkQfJE-PLFGYo8yUpMKOZ8dFB3mWGKqOp8IjIbl0NHZRHw_z4E-OJ0eY-IGmbDUaX8owMTn0Dlsd_Hg-iOZj5L2Gk8T-CI3VbqikTyQYhgjzQO-RJT-6ZMkqzMf54TlyVlCPH5cCPQlCv0Rj41p0PFaPXIcm50iT5sFWXVwQMnpwBuKZI-9wXYG35MizcYWejET-qHCcD-xCEU-UZSZ85D6SPQYTpZHxODl2Hn-QK0sF1cTz4xb0RAj9w3ZRKzueSSn-HKF-AGCIhUgpRYiUABlBjBJMCCUIIcAAIQkBQglDLFFGAUKZQoAQAIQgSgkgDBBGECUgMSAJpDBhRAEiCFCMKqCAYk4IIpwhAEgCEEACKaaMZQgQQIiCCAlEgEJMGIEUMURIoggQSCFDCCEKEEAIgEAC';

void main() {
  test('the same fingerprint as fpcalc, to the letter', () {
    final r = Chroma.fingerprint(_synth(), 11025)!;
    expect(r.fingerprint, _fpcalc);
    expect(r.duration.round(), 20);
  });

  test('from 16 kHz stereo (as the player gives it) nearly the same numbers', () {
    final s = _synth();
    // Up to 16 kHz by holding samples (rough on purpose), two equal channels.
    const to = 16000;
    final n = s.length * to ~/ 11025;
    final st = Int16List(n * 2);
    for (var i = 0; i < n; i++) {
      st[2 * i] = st[2 * i + 1] = s[i * 11025 ~/ to];
    }
    final a = Chroma.fingerprint(s, 11025)!.raw, b = Chroma.fingerprint(st, to, channels: 2)!.raw;
    var bits = 0, n2 = 0;
    for (var i = 0; i < a.length && i < b.length; i++, n2++) {
      var x = a[i] ^ b[i];
      while (x != 0) {
        bits += x & 1;
        x >>= 1;
      }
    }
    // AcoustID matches with far more differing bits than this.
    expect(bits / (32 * n2), lessThan(0.1));
  });

  test('too short: nothing', () {
    expect(Chroma.fingerprint(Int16List(11025), 11025), isNull);
  });
}
