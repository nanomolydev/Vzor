import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'diag.dart';
import 'models.dart';

/// Title pages seen before, so opening one again shows its description, facts and players at once
/// while the fresh page loads behind it. Kept in one file, newest last, up to [_max] titles.
class DetailCache {
  static const _max = 300;
  static final _pages = <String, MediaDetail>{};
  static File? _file;
  static bool _loaded = false;
  static bool _saving = false, _dirty = false;

  static Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      _file = File('${(await getApplicationSupportDirectory()).path}/details.json');
      if (!await _file!.exists()) return;
      final m = jsonDecode(await _file!.readAsString()) as Map;
      for (final e in m.entries) {
        try {
          _pages[e.key as String] = MediaDetail.fromJson(Map<String, dynamic>.from(e.value as Map));
        } catch (_) {}
      }
    } catch (e) {
      Diag.log('details', 'load-failed', {'error': '$e'});
    }
  }

  static MediaDetail? get(String url) => _pages[url];

  static void put(String url, MediaDetail d) {
    if (url.isEmpty) return;
    _pages.remove(url);
    _pages[url] = d;
    while (_pages.length > _max) {
      _pages.remove(_pages.keys.first);
    }
    _save();
  }

  /// One write at a time; a change during a write is written right after it.
  static Future<void> _save() async {
    final f = _file;
    if (f == null) return;
    if (_saving) {
      _dirty = true;
      return;
    }
    _saving = true;
    try {
      do {
        _dirty = false;
        final tmp = File('${f.path}.tmp');
        await tmp.writeAsString(jsonEncode({for (final e in _pages.entries) e.key: e.value.toJson()}));
        await tmp.rename(f.path);
      } while (_dirty);
    } catch (e) {
      Diag.log('details', 'save-failed', {'error': '$e'});
    } finally {
      _saving = false;
    }
  }
}
