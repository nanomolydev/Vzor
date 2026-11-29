import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

/// Where the user stopped in each episode, plus the recently watched titles for "Продолжить".
class WatchStore extends ChangeNotifier {
  WatchStore._();
  static final shared = WatchStore._();

  SharedPreferences? _prefs;
  Map<String, dynamic> _pos = {};
  List<Map<String, dynamic>> _recent = [];

  Future<void> load() async {
    _prefs = await SharedPreferences.getInstance();
    try {
      _pos = jsonDecode(_prefs!.getString('positions') ?? '{}') as Map<String, dynamic>;
      _recent = (jsonDecode(_prefs!.getString('recent') ?? '[]') as List).cast<Map<String, dynamic>>();
    } catch (_) {}
  }

  String _key(String media, Episode e) => '$media|${e.id}';

  double? position(String media, Episode e) {
    final v = _pos[_key(media, e)];
    if (v is! Map) return null;
    final p = (v['p'] as num?)?.toDouble() ?? 0;
    final d = (v['d'] as num?)?.toDouble() ?? 0;
    if (p < 10 || (d > 0 && p > d - 60)) return null;
    return p;
  }

  bool watched(String media, Episode e) {
    final v = _pos[_key(media, e)];
    return v is Map && v['w'] == true;
  }

  void save(MediaItem media, Episode e, double pos, double dur) {
    final done = dur > 0 && pos > dur * 0.92;
    _pos[_key(media.url, e)] = {'p': pos, 'd': dur, 'w': done || watched(media.url, e), 't': DateTime.now().millisecondsSinceEpoch};
    _recent.removeWhere((r) => r['media']?['url'] == media.url);
    _recent.insert(0, {'media': media.toJson(), 'episode': e.id, 'label': e.longLabel});
    if (_recent.length > 30) _recent = _recent.sublist(0, 30);
    _prefs?.setString('positions', jsonEncode(_pos));
    _prefs?.setString('recent', jsonEncode(_recent));
    notifyListeners();
  }

  List<(MediaItem, String)> get recent => [
        for (final r in _recent)
          if (r['media'] is Map) (MediaItem.fromJson((r['media'] as Map).cast<String, dynamic>()), '${r['label'] ?? ''}')
      ];
}
