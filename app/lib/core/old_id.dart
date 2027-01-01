import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'tizen.dart';

/// Up to 2.9.17 the app was "com.kinogo.kinogo" to every system (the name of the site it began
/// with); from 2.9.18 it is "com.nanomolydev.vzor". To a system that is another app, with its own
/// data folder: the old one's is moved over once, before anything reads its own.
/// Mac: from the old sandbox container (an entitlement lets it in, see tools/mac-quick.sh), the
/// sign-in and settings too. Linux: ~/.local/share, the settings are in there. iPhone in
/// LiveContainer: every app's data is side by side in one folder; the settings stay behind (the
/// sign-in is asked again, "Моё" comes back with it). Android and Windows: nothing (Android sees
/// a new app, Windows never had the old name).
class OldId {
  static const old = 'com.kinogo.kinogo';
  static const now = 'com.nanomolydev.vzor';

  /// What happened, for the log once it is open.
  static Map<String, Object?>? result;

  static Future<void> move() async {
    try {
      final base = await getApplicationSupportDirectory();
      if (!base.path.contains(now)) return;
      final mark = File('${base.path}/.moved-from-old-id');
      if (mark.existsSync()) return;
      final from = _oldFolder(base.path);
      if (from == null || !from.existsSync()) {
        base.createSync(recursive: true);
        mark.writeAsStringSync('nothing to move\n');
        result = {'moved': 0, 'from': from?.path};
        return;
      }
      base.createSync(recursive: true);
      var moved = 0;
      final failed = <String>[];
      for (final e in from.listSync()) {
        final name = e.path.split(Platform.pathSeparator).last;
        final to = '${base.path}/$name';
        // The new one's own (none yet, it runs first) wins.
        if (FileSystemEntity.typeSync(to) != FileSystemEntityType.notFound) continue;
        try {
          e.renameSync(to);
          moved++;
        } catch (_) {
          try {
            if (e is File) {
              e.copySync(to);
              moved++;
            } else {
              failed.add(name);
            }
          } catch (_) {
            failed.add(name);
          }
        }
      }
      final prefs = Platform.isMacOS ? await _macPrefs(from.path) : 0;
      mark.writeAsStringSync('from ${from.path}\n');
      result = {'moved': moved, 'failed': failed, 'prefs': prefs, 'from': from.path};
    } catch (e) {
      // Not marked: tried again next time (a refused access may be allowed later).
      result = {'error': '$e'};
    }
  }

  static Directory? _oldFolder(String base) {
    if (Tizen.on) return null; // never had the old id
    if (Platform.isLinux) return Directory(base.replaceAll(now, old));
    if (Platform.isMacOS) {
      // ~/Library/Containers/com.nanomolydev.vzor/Data/Library/Application Support/com.nanomolydev.vzor
      final i = base.indexOf('/Library/Containers/');
      if (i <= 0) return null;
      return Directory('${base.substring(0, i)}/Library/Containers/$old/Data/Library/Application Support/$old');
    }
    if (Platform.isIOS) {
      // LiveContainer: <data>/<app folder>/Library/Application Support/<id>; the old app's
      // folder is a sibling of this one's, found by what it holds.
      final i = base.indexOf('/Library/Application Support/');
      if (i <= 0) return null;
      final mine = Directory(base.substring(0, i));
      try {
        for (final d in mine.parent.listSync().whereType<Directory>()) {
          if (d.path == mine.path) continue;
          final o = Directory('${d.path}/Library/Application Support/$old');
          if (Directory('${o.path}/Vzor').existsSync() || Directory('${o.path}/KinoGo').existsSync()) return o;
        }
      } catch (_) {}
      return null;
    }
    return null;
  }

  /// The old app's settings and sign-in (its preferences file), into this one's.
  static Future<int> _macPrefs(String oldSupport) async {
    final i = oldSupport.indexOf('/Application Support/');
    final plist = '${oldSupport.substring(0, i)}/Preferences/$old.plist';
    if (!File(plist).existsSync()) return 0;
    final r = await Process.run('/usr/bin/plutil', ['-convert', 'xml1', '-o', '-', plist]);
    if (r.exitCode != 0) return 0;
    final xml = '${r.stdout}';
    final p = await SharedPreferences.getInstance();
    var n = 0;
    // Top-level "flutter.<key>" entries: strings, numbers, true/false and lists of strings.
    final entry = RegExp(r'<key>flutter\.([^<]*)</key>\s*(<string>([\s\S]*?)</string>|<integer>([^<]*)</integer>|<real>([^<]*)</real>|<(true|false)/>|<array>([\s\S]*?)</array>|<array/>)');
    for (final m in entry.allMatches(xml)) {
      final key = _unxml(m.group(1)!);
      if (p.containsKey(key)) continue;
      if (m.group(3) != null) {
        await p.setString(key, _unxml(m.group(3)!));
      } else if (m.group(4) != null) {
        await p.setInt(key, int.parse(m.group(4)!.trim()));
      } else if (m.group(5) != null) {
        await p.setDouble(key, double.parse(m.group(5)!.trim()));
      } else if (m.group(6) != null) {
        await p.setBool(key, m.group(6) == 'true');
      } else {
        final items = RegExp(r'<string>([\s\S]*?)</string>').allMatches(m.group(7) ?? '').map((s) => _unxml(s.group(1)!)).toList();
        await p.setStringList(key, items);
      }
      n++;
    }
    return n;
  }

  static String _unxml(String s) => s
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&amp;', '&');
}
