import 'dart:typed_data';

/// Pieces of fragmented MP4 (ACDN's) put into MPEG-TS, the sound and the picture themselves
/// untouched: TVs before about 2018 don't play such pieces, and take a TS as one endless film.
class Fmp4Ts {
  Fmp4Ts._(this._video, this._audio);

  final _Track _video;
  final _Track? _audio;

  static const _videoPid = 0x100, _audioPid = 0x101, _tablesPid = 0x1000;

  /// The picture's time at the start; the clock goes half a second before it.
  static const _lead = 63000, _clockLag = 45000;

  final _counters = <int, int>{};
  int? _zero;
  final _out = BytesBuilder(copy: false);

  /// From the header piece; null when it holds something a TS can't carry.
  static Fmp4Ts? of(Uint8List init) {
    try {
      final tracks = <_Track>[];
      final b = ByteData.sublistView(init);
      for (final moov in _boxes(b, 0, init.length).where((x) => x.type == 'moov')) {
        for (final x in _boxes(b, moov.from, moov.to)) {
          if (x.type == 'trak') {
            final t = _track(b, x);
            if (t != null) tracks.add(t);
          }
        }
        for (final x in _boxes(b, moov.from, moov.to).where((x) => x.type == 'mvex')) {
          for (final e in _boxes(b, x.from, x.to).where((x) => x.type == 'trex')) {
            for (final t in tracks.where((t) => t.id == b.getUint32(e.from + 4))) {
              t
                ..length = b.getUint32(e.from + 12)
                ..size = b.getUint32(e.from + 16);
            }
          }
        }
      }
      final video = tracks.where((t) => t.video).firstOrNull;
      return video == null ? null : Fmp4Ts._(video, tracks.where((t) => !t.video).firstOrNull);
    } catch (_) {
      return null; // cut short or made otherwise
    }
  }

  /// One piece as TS packets, going on from the one before.
  Uint8List piece(Uint8List bytes) {
    final samples = _samples(bytes);
    if (samples.isEmpty) throw const FormatException('no samples');
    // By time, the picture first where both begin together.
    final order = [for (var i = 0; i < samples.length; i++) i]
      ..sort((i, j) {
        final d = samples[i].dts.compareTo(samples[j].dts);
        return d != 0 ? d : i.compareTo(j);
      });
    final zero = _zero ??= samples[order.first].dts;
    var tables = -1 << 40;
    final sound = BytesBuilder();
    var soundAt = 0, soundFrames = 0;
    void flushSound() {
      if (soundFrames == 0) return;
      _pes(_audioPid, _audio!.kind == _Kind.aac ? 0xc0 : 0xbd, sound.takeBytes(), soundAt, soundAt);
      soundFrames = 0;
    }

    for (final i in order) {
      final s = samples[i];
      final data = Uint8List.sublistView(bytes, s.from, s.from + s.size);
      final dts = s.dts - zero + _lead, pts = s.pts - zero + _lead;
      if (s.track.video) {
        final (frame, key) = _frame(data);
        if (key || dts - tables >= 18000) {
          _tables();
          tables = dts;
        }
        _pes(_videoPid, 0xe0, frame, pts, dts, clock: dts - _clockLag, key: key);
      } else {
        if (soundFrames == 0) soundAt = pts;
        if (s.track.kind == _Kind.aac) sound.add(_adts(s.track.config, data.length));
        sound.add(data);
        if (++soundFrames >= 5) flushSound();
      }
    }
    flushSound();
    return _out.takeBytes();
  }

  List<_Sample> _samples(Uint8List bytes) {
    final b = ByteData.sublistView(bytes);
    final out = <_Sample>[];
    for (final moof in _boxes(b, 0, bytes.length).where((x) => x.type == 'moof')) {
      for (final traf in _boxes(b, moof.from, moof.to).where((x) => x.type == 'traf')) {
        _Track? track;
        var base = moof.start, length = 0, size = 0, time = 0, next = -1;
        for (final x in _boxes(b, traf.from, traf.to)) {
          final flags = b.getUint32(x.from) & 0xffffff;
          var p = x.from + 4;
          int u32() => b.getUint32((p += 4) - 4);
          if (x.type == 'tfhd') {
            final id = u32();
            track = id == _video.id ? _video : id == _audio?.id ? _audio : null;
            if (track == null) break;
            length = track.length;
            size = track.size;
            if (flags & 1 != 0) base = b.getUint64((p += 8) - 8);
            if (flags & 2 != 0) p += 4;
            if (flags & 8 != 0) length = u32();
            if (flags & 0x10 != 0) size = u32();
          } else if (x.type == 'tfdt') {
            time = b.getUint8(x.from) == 1 ? b.getUint64(p) : b.getUint32(p);
          } else if (x.type == 'trun' && track != null) {
            final n = u32();
            var at = flags & 1 != 0 ? base + b.getInt32((p += 4) - 4) : next < 0 ? base : next;
            if (flags & 4 != 0) p += 4;
            for (var i = 0; i < n; i++) {
              final len = flags & 0x100 != 0 ? u32() : length;
              final bytesOf = flags & 0x200 != 0 ? u32() : size;
              if (flags & 0x400 != 0) p += 4;
              final shift = flags & 0x800 != 0 ? b.getInt32((p += 4) - 4) : 0;
              if (at + bytesOf > bytes.length) throw const FormatException('piece cut short');
              out.add(_Sample(track, at, bytesOf, time * 90000 ~/ track.scale, (time + shift) * 90000 ~/ track.scale));
              at += bytesOf;
              time += len;
            }
            next = at;
          }
        }
      }
    }
    return out;
  }

  /// A picture with start codes instead of lengths, and its parameters before each one a TV may
  /// begin with.
  (Uint8List, bool) _frame(Uint8List s) {
    final hevc = _video.kind == _Kind.hevc;
    final units = <Uint8List>[];
    var key = false, own = false, i = 0;
    while (i + _video.lengthSize <= s.length) {
      var n = 0;
      for (var k = 0; k < _video.lengthSize; k++) {
        n = n << 8 | s[i++];
      }
      if (n == 0) continue;
      if (i + n > s.length) throw const FormatException('unit cut short');
      final type = hevc ? s[i] >> 1 & 0x3f : s[i] & 0x1f;
      if (type != (hevc ? 35 : 9)) units.add(Uint8List.sublistView(s, i, i + n)); // the marks are put anew
      if (hevc ? type >= 16 && type <= 21 : type == 5) key = true;
      if (type == (hevc ? 33 : 7)) own = true;
      i += n;
    }
    final out = BytesBuilder();
    void unit(List<int> u) => out
      ..add(const [0, 0, 0, 1])
      ..add(u);
    unit(hevc ? const [0x46, 1, 0x50] : const [9, 0xf0]);
    if (key && !own) _video.parameters.forEach(unit);
    units.forEach(unit);
    return (out.takeBytes(), key);
  }

  static List<int> _adts(List<int> config, int size) {
    final object = config[0] >> 3, rate = (config[0] & 7) << 1 | config[1] >> 7, channels = config[1] >> 3 & 15;
    final n = size + 7;
    // Only the plain profiles have a number here; HE-AAC goes as LC and is found by its content.
    final profile = object >= 1 && object <= 4 ? object - 1 : 1;
    return [0xff, 0xf1, profile << 6 | rate << 2 | channels >> 2, (channels & 3) << 6 | n >> 11, n >> 3 & 0xff, (n & 7) << 5 | 0x1f, 0xfc];
  }

  void _tables() {
    _section(0, [0, 0xb0, 13, 0, 1, 0xc1, 0, 0, 0, 1, 0xe0 | _tablesPid >> 8, _tablesPid & 0xff]);
    List<int> stream(int type, int pid, [String? name]) =>
        [type, 0xe0 | pid >> 8, pid & 0xff, 0xf0, name == null ? 0 : 6, if (name != null) ...[5, 4, ...name.codeUnits]];
    final streams = [
      ...stream(_video.kind == _Kind.hevc ? 0x24 : 0x1b, _videoPid),
      ...switch (_audio?.kind) {
        _Kind.aac => stream(0x0f, _audioPid),
        _Kind.ac3 => stream(0x81, _audioPid, 'AC-3'),
        _Kind.eac3 => stream(0x87, _audioPid, 'EAC3'),
        _ => const <int>[],
      },
    ];
    _section(_tablesPid, [2, 0xb0, 13 + streams.length, 0, 1, 0xc1, 0, 0, 0xe0 | _videoPid >> 8, _videoPid & 0xff, 0xf0, 0, ...streams]);
  }

  void _section(int pid, List<int> body) {
    var crc = 0xffffffff;
    for (final x in body) {
      crc ^= x << 24;
      for (var i = 0; i < 8; i++) {
        crc = (crc & 0x80000000 != 0 ? crc << 1 ^ 0x04c11db7 : crc << 1) & 0xffffffff;
      }
    }
    _out.add(Uint8List(188)
      ..fillRange(0, 188, 0xff)
      ..setAll(0, [0x47, 0x40 | pid >> 8, pid & 0xff, 0x10 | _count(pid), 0, ...body, crc >> 24, crc >> 16 & 0xff, crc >> 8 & 0xff, crc & 0xff]));
  }

  int _count(int pid) {
    final n = _counters[pid] ?? 0;
    _counters[pid] = (n + 1) & 15;
    return n;
  }

  void _pes(int pid, int id, Uint8List data, int pts, int dts, {int? clock, bool key = false}) {
    List<int> stamp(int mark, int t) =>
        [mark << 4 | t >> 29 & 0xe | 1, t >> 22 & 0xff, t >> 14 & 0xfe | 1, t >> 7 & 0xff, t << 1 & 0xfe | 1];
    final both = pts != dts;
    final length = data.length + (both ? 13 : 8);
    final said = id == 0xe0 || length > 0xffff ? 0 : length;
    final head = [0, 0, 1, id, said >> 8, said & 0xff, 0x84, both ? 0xc0 : 0x80, both ? 10 : 5, ...stamp(both ? 3 : 2, pts), if (both) ...stamp(1, dts)];
    final all = Uint8List(head.length + data.length)
      ..setAll(0, head)
      ..setAll(head.length, data);
    for (var at = 0; at < all.length;) {
      final first = at == 0;
      final extra = <int>[
        if (first && (clock != null || key)) (key ? 0x40 : 0) | (clock != null ? 0x10 : 0),
        if (first && clock != null) ...[clock >> 25 & 0xff, clock >> 17 & 0xff, clock >> 9 & 0xff, clock >> 1 & 0xff, (clock & 1) << 7 | 0x7e, 0],
      ];
      final room = 184 - (extra.isEmpty ? 0 : extra.length + 1);
      final n = all.length - at < room ? all.length - at : room;
      final p = Uint8List(188)..fillRange(0, 188, 0xff);
      final filled = 184 - n; // the extra field with its own length byte
      p[0] = 0x47;
      p[1] = (first ? 0x40 : 0) | pid >> 8;
      p[2] = pid & 0xff;
      p[3] = (filled > 0 ? 0x30 : 0x10) | _count(pid);
      if (filled > 0) {
        p[4] = filled - 1;
        if (filled > 1) p[5] = 0;
        p.setAll(5, extra);
      }
      p.setRange(188 - n, 188, all, at);
      _out.add(p);
      at += n;
    }
  }

  static Iterable<_Box> _boxes(ByteData b, int from, int to) sync* {
    for (var i = from; i + 8 <= to;) {
      var size = b.getUint32(i), head = 8;
      final type = String.fromCharCodes([for (var k = 4; k < 8; k++) b.getUint8(i + k)]);
      if (size == 1) {
        size = b.getUint64(i + 8);
        head = 16;
      } else if (size == 0) {
        size = to - i;
      }
      if (size < head || i + size > to) throw const FormatException('box cut short');
      yield _Box(type, i, i + head, i + size);
      i += size;
    }
  }

  static _Box? _in(ByteData b, _Box? of, String type) =>
      of == null ? null : _boxes(b, of.from, of.to).where((x) => x.type == type).firstOrNull;

  static _Track? _track(ByteData b, _Box trak) {
    final mdia = _in(b, trak, 'mdia');
    final tkhd = _in(b, trak, 'tkhd')!, mdhd = _in(b, mdia, 'mdhd')!;
    final stsd = _in(b, _in(b, _in(b, mdia, 'minf'), 'stbl'), 'stsd')!;
    final entry = _boxes(b, stsd.from + 8, stsd.to).first;
    final id = b.getUint32(tkhd.from + (b.getUint8(tkhd.from) == 1 ? 20 : 12));
    final scale = b.getUint32(mdhd.from + (b.getUint8(mdhd.from) == 1 ? 20 : 12));
    Uint8List bytes(int from, int n) => Uint8List.fromList([for (var i = 0; i < n; i++) b.getUint8(from + i)]);
    // What follows a picture's or a sound's fixed fields.
    _Box? config(int fixed, String type) => _boxes(b, entry.from + fixed, entry.to).where((x) => x.type == type).firstOrNull;
    switch (entry.type) {
      case 'avc1' || 'avc3':
        final c = config(78, 'avcC')!;
        final t = _Track(id, scale, _Kind.h264)..lengthSize = (b.getUint8(c.from + 4) & 3) + 1;
        var p = c.from + 5;
        for (final mask in const [0x1f, 0xff]) {
          for (var n = b.getUint8(p++) & mask; n > 0; n--) {
            final size = b.getUint16(p);
            t.parameters.add(bytes(p + 2, size));
            p += 2 + size;
          }
        }
        return t;
      case 'hvc1' || 'hev1':
        final c = config(78, 'hvcC')!;
        final t = _Track(id, scale, _Kind.hevc)..lengthSize = (b.getUint8(c.from + 21) & 3) + 1;
        var p = c.from + 23;
        for (var sets = b.getUint8(c.from + 22); sets > 0; sets--) {
          final n = b.getUint16(p + 1);
          p += 3;
          for (var i = 0; i < n; i++) {
            final size = b.getUint16(p);
            t.parameters.add(bytes(p + 2, size));
            p += 2 + size;
          }
        }
        return t;
      case 'mp4a':
        final e = config(28, 'esds')!;
        var p = e.from + 4;
        while (p < e.to) {
          final tag = b.getUint8(p++);
          var size = 0, x = 0;
          do {
            x = b.getUint8(p++);
            size = size << 7 | x & 0x7f;
          } while (x & 0x80 != 0);
          if (tag == 3) {
            p += 3;
          } else if (tag == 4) {
            if (b.getUint8(p) != 0x40) return null; // MP3 and the like
            p += 13;
          } else if (tag == 5) {
            return _Track(id, scale, _Kind.aac)..config = bytes(p, size);
          } else {
            p += size;
          }
        }
        return null;
      case 'ac-3':
        return _Track(id, scale, _Kind.ac3);
      case 'ec-3':
        return _Track(id, scale, _Kind.eac3);
    }
    return null;
  }
}

enum _Kind { h264, hevc, aac, ac3, eac3 }

class _Box {
  const _Box(this.type, this.start, this.from, this.to);
  final String type;
  final int start, from, to;
}

class _Track {
  _Track(this.id, this.scale, this.kind);
  final int id, scale;
  final _Kind kind;
  bool get video => kind == _Kind.h264 || kind == _Kind.hevc;
  int length = 0, size = 0, lengthSize = 4;
  List<Uint8List> parameters = [];
  Uint8List config = Uint8List(0);
}

class _Sample {
  const _Sample(this.track, this.from, this.size, this.dts, this.pts);
  final _Track track;
  final int from, size, dts, pts;
}
