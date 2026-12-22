import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/alloha.dart';

void main() {
  test('ACDN: a season counted from episode 0 comes as a list', () async {
    const page = '''const fileList = JSON.parse('{"type":"serial","all":{"1":[{"t66":{"id_translation":66,"translation":"AlexFilm"}},{"t66":{"id_translation":66,"translation":"AlexFilm"}}],"2":{"1":{"t7":{"id_translation":7,"translation":"Dub"}}}}}');''';
    final eps = await AllohaClient.parse(page, 'https://x/');
    expect([for (final e in eps) e.id], ['1-0', '1-1', '2-1']);
    expect(eps[1].sources.single.dubs.single.key, '66');
  });
}
