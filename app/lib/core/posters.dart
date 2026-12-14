import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'diag.dart';
import 'models.dart';

/// Sharper covers. Lists on the site come only as 220×330 thumbnails; a title's own page has the
/// original (420×630 and more). Once a title was opened, its original replaces the thumbnail
/// wherever that thumbnail shows (lists, library, "continue watching").
class Posters {
  static final _hd = <String, String>{};

  /// Bumped when a sharp cover becomes known, so pictures on screen switch to it.
  static final changed = ValueNotifier<int>(0);
  static SharedPreferences? _p;
  static const _key = 'posters.hd';
  static const _max = 3000;

  static Future<void> load() async {
    _p = await SharedPreferences.getInstance();
    try {
      _hd.addAll(Map<String, String>.from(jsonDecode(_p!.getString(_key) ?? '{}') as Map));
    } catch (_) {}
  }

  /// The site's folder of large list covers. It was renamed once (fullstory8 became fullstory13
  /// and the old one went away), so covers saved before that are pointed here by [current].
  static const folder = 'fullstory13';
  static final _folderRe = RegExp(r'/uploads/mini/fullstory\d+/');

  /// [url] with the cover folder of today.
  static String current(String url) => url.replaceFirst(_folderRe, '/uploads/mini/$folder/');

  /// The sharp version of [url] when known, else [url] in today's cover folder.
  static String best(String url) => _hd[url] ?? current(url);

  static void remember(String thumb, String hd) {
    if (thumb.isEmpty || hd.isEmpty || thumb == hd || _hd[thumb] == hd) return;
    _hd.remove(thumb);
    _hd[thumb] = hd;
    while (_hd.length > _max) {
      _hd.remove(_hd.keys.first);
    }
    _p?.setString(_key, jsonEncode(_hd));
    changed.value++;
  }

  static bool _fetching = false;

  /// Sharp covers for [items] (the big pictures at the top of the home screen), one title page at
  /// a time in the background; titles already known are skipped. [page] loads a title's page
  /// without asking the user anything (it gives up on a "not a robot" check).
  static Future<void> fetch(List<MediaItem> items, Future<void> Function(String url) page) async {
    if (_fetching) return;
    _fetching = true;
    var got = 0;
    try {
      for (final m in items.take(12)) {
        if (m.url.isEmpty || m.poster.isEmpty || _hd.containsKey(m.poster)) continue;
        try {
          await page(m.url);
          got++;
        } catch (_) {
          break; // the site is slow or checking: not now
        }
      }
    } finally {
      _fetching = false;
      if (got > 0) Diag.log('posters', 'fetched', {'count': got});
    }
  }
}
