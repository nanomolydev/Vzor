import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Small event log, kept on disk so a report can be shared from the app.
class Diag {
  static final List<Map<String, dynamic>> _recent = [];
  static File? _file;

  static Future<void> start() async {
    try {
      final dir = await getApplicationSupportDirectory();
      // A self-check copy (see AutoTest) writes its own log: two copies run side by side.
      final role = Platform.environment['VZOR_AUTOTEST'] == null ? null : RegExp(r'"role"\s*:\s*"(\w+)"').firstMatch(Platform.environment['VZOR_AUTOTEST']!)?.group(1);
      _file = File('${dir.path}/events${role == null ? '' : '-$role'}.jsonl');
      if (await _file!.exists() && await _file!.length() > 4 << 20) await _file!.writeAsString('');
    } catch (_) {}
  }

  static int ms(DateTime since) => DateTime.now().difference(since).inMilliseconds;

  static void log(String c, String m, [Map<String, dynamic> data = const {}]) {
    final e = {'t': DateTime.now().toUtc().toIso8601String(), 'c': c, 'm': m, ...data};
    _recent.add(e);
    if (_recent.length > 300) _recent.removeAt(0);
    final line = jsonEncode(e, toEncodable: (o) => '$o');
    try {
      _file?.writeAsStringSync('$line\n', mode: FileMode.append);
    } catch (_) {}
  }

  static List<Map<String, dynamic>> get recent => List.unmodifiable(_recent);

  static Future<String> export() async {
    try {
      return await _file?.readAsString() ?? '';
    } catch (_) {
      return _recent.map(jsonEncode).join('\n');
    }
  }
}
