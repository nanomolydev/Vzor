import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'diag.dart';
import 'tizen.dart';

/// Short voice sounds: someone turned the mic off or on, joined or left the voice.
enum Chime {
  micOff([660, 440]),
  micOn([440, 660]),
  joined([523, 659, 784]),
  left([587, 392]);

  const Chime(this.notes);
  final List<int> notes;

  static Player? _player;
  static final _files = <Chime, String>{};

  Future<void> play() async {
    if (Tizen.on) return; // a second player would take the decoder from the film
    // iPhone: a second video player would switch the phone's audio to playback-only and silence the
    // microphone; the system click doesn't touch it.
    if (Platform.isIOS) {
      SystemSound.play(SystemSoundType.click);
      if (notes.length > 2) Future.delayed(const Duration(milliseconds: 120), () => SystemSound.play(SystemSoundType.click));
      return;
    }
    try {
      final path = _files[this] ??= await _write();
      final p = _player ??= Player();
      await p.setVolume(55);
      await p.open(Media(path), play: true);
    } catch (e) {
      Diag.log('voice', 'chime-failed', {'error': '$e'});
    }
  }

  /// A soft two or three note blip as a tiny WAV.
  Future<String> _write() async {
    const rate = 22050, noteMs = 85;
    final n = rate * noteMs ~/ 1000;
    final samples = Int16List(n * notes.length);
    for (var k = 0; k < notes.length; k++) {
      for (var i = 0; i < n; i++) {
        final t = i / rate;
        // Quick fade in and out so it doesn't click.
        final env = min(1.0, min(i / (rate * 0.008), (n - i) / (rate * 0.03)));
        samples[k * n + i] = (sin(2 * pi * notes[k] * t) * env * 0.5 * 32767).round();
      }
    }
    final data = samples.buffer.asUint8List();
    final b = BytesBuilder()
      ..add('RIFF'.codeUnits)
      ..add(_u32(36 + data.length))
      ..add('WAVEfmt '.codeUnits)
      ..add(_u32(16))
      ..add(_u16(1))
      ..add(_u16(1))
      ..add(_u32(rate))
      ..add(_u32(rate * 2))
      ..add(_u16(2))
      ..add(_u16(16))
      ..add('data'.codeUnits)
      ..add(_u32(data.length))
      ..add(data);
    final f = File('${(await getTemporaryDirectory()).path}/chime_$name.wav');
    // The temporary folder may not exist yet (on macOS it often doesn't).
    await f.parent.create(recursive: true);
    await f.writeAsBytes(b.toBytes());
    return f.path;
  }

  static List<int> _u32(int v) => (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List();
  static List<int> _u16(int v) => (ByteData(2)..setUint16(0, v, Endian.little)).buffer.asUint8List();
}
