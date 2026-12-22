import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/alloha.dart';

void main() {
  Future<(int?, int, int)> run(List<int> answers, {bool live = true}) async {
    var asked = 0, renewed = 0;
    final r = await AllohaClient.retried(
      () async {
        final s = answers[asked < answers.length ? asked : answers.length - 1];
        asked++;
        return s == 0 ? null : (status: s, type: '', bytes: Uint8List(0));
      },
      () async => renewed++,
      live: () => live,
    );
    return (r?.status, asked, renewed);
  }

  test('a refused piece is asked for again with a new key', () async {
    expect(await run([200]), (200, 1, 0));
    expect(await run([403, 200]), (200, 2, 1));
    expect(await run([0, 403, 200]), (200, 3, 2));
  });
  test('refused for good: a few times only; not at all once the player is gone', () async {
    expect(await run([403]), (403, 4, 3));
    expect(await run([403], live: false), (403, 1, 0));
  });
}
