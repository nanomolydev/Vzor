import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/alloha.dart';
import 'package:vzor/core/models.dart';

void main() {
  test("ACDN's menu takes the stream's own dubs when the page names one", () {
    AllohaClient.heard = ['(Russian) ПМ (Ozz)', '(Russian) Дубляж RUSCICO', '(English) Original'];
    AllohaClient.heardPick = 0;
    final page = [Dub(name: 'Ozz · WEBRip', variants: const [], key: '43')];
    final got = AllohaClient.dubsHeard(page, 0)!;
    expect(got.map((d) => d.name), ['ПМ (Ozz)', 'Дубляж RUSCICO', '(English) Original']);
    expect(got.every((d) => d.key == '43'), isTrue);
    // The one playing stays where the menu has it.
    AllohaClient.heardPick = 1;
    expect(AllohaClient.dubsHeard(page, 0)!.first.name, 'Дубляж RUSCICO');
    // The page already names several: left as it is.
    expect(AllohaClient.dubsHeard([...page, ...page], 0), isNull);
  });

  test('two dubs of one name are told apart', () {
    final s = [
      {'label': '(ukr) Украинский Дубляж', 'audioId': 1},
      {'label': '(rus) Дубляж', 'audioId': 2, 'default': 1},
      {'label': '(rus) Дубляж', 'audioId': 3},
    ];
    AllohaClient.heard = [for (final x in s) '${x['label']}'];
    AllohaClient.heardPick = AllohaClient.heard.indexOf('(rus) Дубляж');
    final menu = AllohaClient.dubsHeard([Dub(name: 'Дублированный · BDRip', variants: const [], key: '66')], 0)!;
    expect(menu.map((d) => d.name), ['Дубляж (1)', '(ukr) Украинский Дубляж', 'Дубляж (2)']);
    expect([for (final d in menu) AllohaClient.pickSource(s, d.name)['audioId']], [2, 1, 3]);
    expect(AllohaClient.pickSource(s, 'Дублированный · BDRip')['audioId'], 2);
  });
}
