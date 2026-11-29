import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kinogo/core/account.dart';

void main() {
  test('swift data roundtrip', () {
    final dir = '${Platform.environment['KG_FIXTURES']}/swift';
    Object? j(String n) => jsonDecode(File('$dir/$n.json').readAsStringSync());
    final raw = {'library': j('library'), 'history': j('history2'), 'progress': j('progress2'), 'tombstones': j('tombstones')};
    final p = SyncPayload.fromJson(raw);
    print('library=${p.library.length} history=${p.history.length} progress=${p.progress.length} tomb=${p.tombstones.length}');
    final back = jsonDecode(jsonEncode(p.toJson())) as Map;
    // Every key Swift wrote must still be there with the same value.
    void same(Object? a, Object? b, String path) {
      if (a is Map) {
        for (final k in a.keys) {
          expect((b as Map).containsKey(k), isTrue, reason: 'missing $path.$k');
          same(a[k], b[k], '$path.$k');
        }
      } else if (a is List) {
        expect((b as List).length, a.length, reason: path);
        for (var i = 0; i < a.length; i++) {
          same(a[i], b[i], '$path[$i]');
        }
      } else if (a is num) {
        expect((b as num).toDouble(), closeTo(a.toDouble(), 1e-6), reason: path);
      } else {
        expect(b, a, reason: path);
      }
    }
    same(raw, back, '');
    final m = SyncPayload.merge(p, p);
    expect(m.fingerprint(), p.fingerprint());
    print('roundtrip ok, merge stable');
  });
}
