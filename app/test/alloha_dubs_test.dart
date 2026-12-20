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
}
