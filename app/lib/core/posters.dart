import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Sharper covers. Lists on the site come only as 220×330 thumbnails; a title's own page has the
/// original (420×630 and more). Once a title was opened, its original replaces the thumbnail
/// wherever that thumbnail shows (lists, library, "continue watching").
class Posters {
  static final _hd = <String, String>{};
  static SharedPreferences? _p;
  static const _key = 'posters.hd';
  static const _max = 3000;

  static Future<void> load() async {
    _p = await SharedPreferences.getInstance();
    try {
      _hd.addAll(Map<String, String>.from(jsonDecode(_p!.getString(_key) ?? '{}') as Map));
    } catch (_) {}
  }

  /// The sharp version of [url] when known, else [url].
  static String best(String url) => _hd[url] ?? url;

  static void remember(String thumb, String hd) {
    if (thumb.isEmpty || hd.isEmpty || thumb == hd || _hd[thumb] == hd) return;
    _hd.remove(thumb);
    _hd[thumb] = hd;
    while (_hd.length > _max) {
      _hd.remove(_hd.keys.first);
    }
    _p?.setString(_key, jsonEncode(_hd));
  }
}
