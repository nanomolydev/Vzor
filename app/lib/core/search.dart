import 'package:flutter/foundation.dart';

import 'diag.dart';
import 'models.dart';
import 'site.dart';

/// Search that forgives typing: the site matches whole words exactly ("плетенный муж" finds
/// nothing, "плетеный муж" finds the show), so when a query finds nothing the app tries fixed
/// versions of it, one after another, and keeps the first that finds something.
class SmartSearch {
  SmartSearch(this.query);
  final String query;

  /// The version of the query that found the results, when it isn't the typed one.
  final corrected = ValueNotifier<String?>(null);
  String? _used;

  static const _maxTries = 6;

  Future<PageData> load(int n) async {
    final used = _used;
    if (n > 1 && used != null) return SiteClient.shared.search(used, n);
    PageData? first;
    var tries = 0;
    for (final v in variants(query)) {
      final r = await SiteClient.shared.search(v, n);
      first ??= r;
      if (r.cards.isNotEmpty) {
        _used = v;
        if (v != query.trim()) {
          corrected.value = v;
          Diag.log('search', 'corrected', {'from': query, 'to': v});
        }
        return r;
      }
      if (++tries >= _maxTries) break;
    }
    return first ?? await SiteClient.shared.search(query, n);
  }

  static const _lat = "qwertyuiop[]asdfghjkl;'zxcvbnm,.`";
  static const _cyr = 'йцукенгшщзхъфывапролджэячсмитьбюё';

  /// The typed query first, then fixes: keyboard layout, doubled letters, ё, single words.
  @visibleForTesting
  static List<String> variants(String query) {
    final q = query.trim().replaceAll(RegExp(r'\s+'), ' ');
    final out = <String>[q];
    void add(String v) {
      v = v.trim();
      if (v.length >= 2 && !out.contains(v)) out.add(v);
    }

    // Typed with the English layout on: "gktntysq" → "плетеный".
    final letters = q.replaceAll(RegExp(r'[^A-Za-zА-Яа-яЁё]'), '');
    if (letters.isNotEmpty && RegExp(r'^[A-Za-z]+$').hasMatch(letters)) {
      add(String.fromCharCodes(q.toLowerCase().runes.map((c) {
        final i = _lat.indexOf(String.fromCharCode(c));
        return i < 0 ? c : _cyr.codeUnitAt(i);
      })));
    }
    final base = [...out];
    for (final b in base) {
      final lower = b.toLowerCase().replaceAll('ё', 'е');
      // Doubled letters, the usual slip: "плетенный" → "плетеный", "класный" stays.
      add(lower.replaceAllMapped(RegExp(r'([а-яa-z])\1', unicode: true), (m) => m.group(1)!));
      add(lower);
    }
    // Each word on its own, longest first (a wrong or extra word kills the whole query).
    final words = out.last.split(' ').where((w) => w.length >= 4).toList()..sort((a, b) => b.length.compareTo(a.length));
    if (words.length > 1) {
      for (final w in words.take(2)) {
        add(w);
      }
    }
    return out;
  }
}
