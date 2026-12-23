import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/aligner.dart';

void main() {
  test('a part that lost its start does not move the scene', () {
    List<double> part(int from, int n) => [for (var i = 0; i < n; i++) (from + i).toDouble()];
    final whole = Aligner.join([part(0, 698), part(700, 700), part(1400, 699)], 210);
    expect(whole[750], 750);
    // The middle one without its first 7 s: nothing there rather than the wrong scene.
    final lost = Aligner.join([part(0, 698), part(770, 629), part(1400, 699)], 210);
    expect(lost[750], -90);
    expect(lost[1500], 1500);
    // The film ends inside the last part.
    expect(Aligner.join([part(0, 700), part(700, 700), part(1400, 300)], 210).length, 1700);
  });
  test('the same shift far apart means the same speed', () {
    const early = Fit(126.1, 126.2, 0.999), late = Fit(2735.6, 2735.7, 0.999);
    expect(late.steadied([early]).speed, 1);
    expect(const Fit(2735.6, 2733.1, 0.999).steadied([early]).speed, 0.999); // truly slower
    expect(const Fit(200, 200.1, 0.999).steadied([early]).speed, 0.999); // too near to tell
    expect(const Fit(2735.6, 2735.7, 0.96).steadied([early]).speed, 0.96);
  });
}
