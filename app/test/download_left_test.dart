import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/downloads.dart';

void main() {
  test('the time left in words', () {
    expect(DownloadCenter.leftText(const Duration(seconds: 40)), 'осталось меньше минуты');
    expect(DownloadCenter.leftText(const Duration(minutes: 5)), 'осталось 5 мин');
    expect(DownloadCenter.leftText(const Duration(minutes: 106)), 'осталось 1 ч 46 мин');
    expect(DownloadCenter.leftText(const Duration(hours: 2)), 'осталось 2 ч');
  });
}
