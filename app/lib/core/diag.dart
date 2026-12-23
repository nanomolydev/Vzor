import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'build_info.dart';

/// Small event log, kept on disk so a report can be shared from the app.
class Diag {
  static final List<Map<String, dynamic>> _recent = [];
  static File? _file, _mirror;

  static Future<void> start() async {
    try {
      final dir = await getApplicationSupportDirectory();
      // A self-check copy (see AutoTest) writes its own log: two copies run side by side.
      final role = Platform.environment['VZOR_AUTOTEST'] == null ? null : RegExp(r'"role"\s*:\s*"(\w+)"').firstMatch(Platform.environment['VZOR_AUTOTEST']!)?.group(1);
      _file = File('${dir.path}/events${role == null ? '' : '-$role'}.jsonl');
      if (await _file!.exists() && await _file!.length() > 4 << 20) await _file!.writeAsString('');
      // Test builds on Android keep a copy where adb can read it: a report went out only every 4
      // minutes of a room, and what came after the last one stayed on the phone (23.12).
      if (Platform.isAndroid && kBuild.isNotEmpty) {
        final out = await getExternalStorageDirectory();
        if (out != null) {
          final m = File('${out.path}/events.jsonl');
          if (await m.exists() && await m.length() > 4 << 20) await m.writeAsString('');
          _mirror = m;
        }
      }
    } catch (_) {}
  }

  static int ms(DateTime since) => DateTime.now().difference(since).inMilliseconds;

  /// Test builds (--dart-define=VZOR_ECHO=true, the TV emulator check) also print each event, so the
  /// device log shows what loaded and how long it took.
  static const _echo = bool.fromEnvironment('VZOR_ECHO');

  static void log(String c, String m, [Map<String, dynamic> data = const {}]) {
    final e = {'t': DateTime.now().toUtc().toIso8601String(), 'c': c, 'm': m, for (final k in data.keys) k: short(data[k])};
    // ignore: avoid_print
    if (_echo) print('VZOR ${jsonEncode(e, toEncodable: (o) => '$o')}');
    _recent.add(e);
    if (_recent.length > 300) _recent.removeAt(0);
    if (_file == null) return;
    _pending.writeln(jsonEncode(e, toEncodable: (o) => '$o'));
    // Written together a moment later, off the frame: playing a torrent logs up to 10 lines a
    // second, each a file opened and closed while the screen waited.
    _flush ??= Timer(const Duration(milliseconds: 400), _write);
  }

  static final _pending = StringBuffer();
  static Timer? _flush;
  static Future<void>? _writing;

  static Future<void> _write() async {
    await _writing;
    _flush = null;
    if (_pending.isEmpty) return;
    final text = _pending.toString();
    _pending.clear();
    final w = _file!.writeAsString(text, mode: FileMode.append).then((_) {}, onError: (_) {});
    _mirror?.writeAsString(text, mode: FileMode.append).ignore();
    _writing = w;
    await w;
  }

  /// A long text cut in the middle: mpv's warnings carry ACDN's whole list of pieces, 100 KB a line;
  /// a few of them were all a report's 300 KB held, the last minute of a Linux log (10.12).
  static Object? short(Object? v, [int max = 600]) {
    if (v is! String || v.length <= max) return v;
    return '${v.substring(0, max * 2 ~/ 3)} …(${v.length})… ${v.substring(v.length - max ~/ 3)}';
  }

  static List<Map<String, dynamic>> get recent => List.unmodifiable(_recent);

  static Future<String> export() async {
    try {
      _flush?.cancel();
      await _write();
      return await _file?.readAsString() ?? '';
    } catch (_) {
      return _recent.map(jsonEncode).join('\n');
    }
  }
}
