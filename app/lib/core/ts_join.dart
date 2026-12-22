import 'dart:typed_data';

/// CCDN keeps the picture and every voice in streams of their own, both MPEG-TS on one clock. Put
/// into one file they need only different packet ids and one table that names both; nothing is
/// decoded or timed anew.
class TsJoin {
  static const video = 0x100, audio = 0x101, _pmt = 0x1000;

  /// One piece of the film: [picture] with the sound of its time, [from] to [to] seconds, taken out
  /// of the voice's pieces [sounds] that lie over it. The sound goes just before the frames it is
  /// heard with: kept in long runs, a jump into the film was silent until the next run.
  static Uint8List merge(List<int> picture, List<List<int>> sounds, double from, double to) {
    final voice = <({double at, Uint8List packets})>[];
    for (final s in sounds) {
      final b = _packets(s);
      final pid = _stream(b, sound: true);
      if (pid == null) throw const FormatException('в части нет звука');
      double? at;
      var run = BytesBuilder(copy: false);
      void end() {
        if (at != null && at >= from && at < to) voice.add((at: at, packets: run.takeBytes()));
        run = BytesBuilder(copy: false);
      }

      for (var i = 0; i + 188 <= b.length; i += 188) {
        if (_pid(b, i) != pid) continue;
        if (b[i + 1] & 0x40 != 0) {
          end();
          at = _time(b, i);
        }
        run.add(_as(b, i, audio));
      }
      end();
    }
    final b = _packets(picture);
    final pid = _stream(b, sound: false);
    if (pid == null) throw const FormatException('в части нет видео');
    final out = BytesBuilder(copy: false)
      ..add(_packet(0, _pat))
      ..add(_packet(_pmt, _table));
    var k = 0;
    for (var i = 0; i + 188 <= b.length; i += 188) {
      if (_pid(b, i) != pid) continue;
      final t = b[i + 1] & 0x40 != 0 ? _time(b, i) : null;
      while (t != null && k < voice.length && voice[k].at <= t + 0.2) {
        out.add(voice[k++].packets);
      }
      out.add(_as(b, i, video));
    }
    while (k < voice.length) {
      out.add(voice[k++].packets);
    }
    return out.takeBytes();
  }

  static Uint8List _packets(List<int> piece) {
    final b = piece is Uint8List ? piece : Uint8List.fromList(piece);
    if (b.length < 188) throw const FormatException('часть не в формате MPEG-TS');
    for (var i = 0; i + 188 <= b.length; i += 188) {
      if (b[i] != 0x47) throw const FormatException('часть не в формате MPEG-TS');
    }
    return b;
  }

  static int _pid(Uint8List b, int i) => (b[i + 1] & 0x1f) << 8 | b[i + 2];

  static Uint8List _as(Uint8List b, int i, int pid) {
    final p = Uint8List.fromList(Uint8List.sublistView(b, i, i + 188));
    p[1] = p[1] & 0xe0 | pid >> 8;
    p[2] = pid & 0xff;
    return p;
  }

  /// When the frame that begins in this packet is decoded, in seconds.
  static double? _time(Uint8List b, int i) {
    var o = i + 4;
    if (b[i + 3] & 0x20 != 0) o += 1 + b[o];
    if (o + 19 > i + 188 || b[o] != 0 || b[o + 1] != 0 || b[o + 2] != 1 || b[o + 7] & 0x80 == 0) return null;
    // The decoding time when it is told apart from the showing time.
    final t = b[o + 7] & 0x40 != 0 ? o + 14 : o + 9;
    return ((b[t] >> 1 & 7) * 0x40000000 + (b[t + 1] << 22 | b[t + 2] >> 1 << 15 | b[t + 3] << 7 | b[t + 4] >> 1)) / 90000;
  }

  /// The id of the piece's H.264 or AAC stream, from its own tables.
  static int? _stream(Uint8List b, {required bool sound}) {
    int? pmt;
    for (var i = 0; i + 188 <= b.length; i += 188) {
      final pid = (b[i + 1] & 0x1f) << 8 | b[i + 2];
      if (b[i + 1] & 0x40 == 0 || pid != 0 && pid != pmt) continue;
      var o = i + 4;
      if (b[i + 3] & 0x20 != 0) o += 1 + b[o];
      o += 1 + b[o];
      if (o + 12 > i + 188) continue;
      final end = o + 3 + ((b[o + 1] & 0x0f) << 8 | b[o + 2]) - 4;
      if (pid == 0) {
        for (var k = o + 8; k + 4 <= end && k + 4 <= i + 188; k += 4) {
          if (b[k] << 8 | b[k + 1] != 0) pmt = (b[k + 2] & 0x1f) << 8 | b[k + 3];
        }
        continue;
      }
      var k = o + 12 + ((b[o + 10] & 0x0f) << 8 | b[o + 11]);
      while (k + 5 <= end && k + 5 <= i + 188) {
        if (b[k] == (sound ? 0x0f : 0x1b)) return (b[k + 1] & 0x1f) << 8 | b[k + 2];
        k += 5 + ((b[k + 3] & 0x0f) << 8 | b[k + 4]);
      }
      return null;
    }
    return null;
  }

  static final _pat = _section([0x00, 0xb0, 13, 0, 1, 0xc1, 0, 0, 0, 1, 0xe0 | _pmt >> 8, _pmt & 0xff]);
  static final _table = _section([
    0x02, 0xb0, 23, 0, 1, 0xc1, 0, 0, 0xe0 | video >> 8, video & 0xff, 0xf0, 0, //
    0x1b, 0xe0 | video >> 8, video & 0xff, 0xf0, 0, 0x0f, 0xe0 | audio >> 8, audio & 0xff, 0xf0, 0,
  ]);

  static List<int> _section(List<int> s) {
    var crc = 0xffffffff;
    for (final x in s) {
      crc ^= x << 24;
      for (var k = 0; k < 8; k++) {
        crc = (crc & 0x80000000 != 0 ? crc << 1 ^ 0x04c11db7 : crc << 1) & 0xffffffff;
      }
    }
    return [...s, crc >> 24, crc >> 16 & 0xff, crc >> 8 & 0xff, crc & 0xff];
  }

  static Uint8List _packet(int pid, List<int> section) => Uint8List(188)
    ..fillRange(0, 188, 0xff)
    ..setAll(0, [0x47, 0x40 | pid >> 8, pid & 0xff, 0x10, 0, ...section]);
}
