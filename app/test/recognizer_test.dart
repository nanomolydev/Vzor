import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/recognizer.dart';

void main() {
  test('AcoustID answer: the best result with a recording, artists joined', () {
    const body = '{"status":"ok","results":[{"id":"a","score":0.5,"recordings":[{"title":"Low","artists":[{"name":"X"}]}]},'
        '{"id":"b","score":0.93,"recordings":[{"id":"r"},{"title":"Thunderstruck","artists":[{"name":"AC/DC"},{"name":"Y"}]}]}]}';
    final t = Recognizer.parse(body)!;
    expect(t.title, 'Thunderstruck');
    expect(t.line, 'AC/DC, Y - Thunderstruck');
    expect(Recognizer.parse('{"status":"ok","results":[{"id":"a","score":0.4,"recordings":[{"title":"Z"}]}]}'), isNull);
    expect(Recognizer.parse('{"status":"ok","results":[]}'), isNull);
  });
}
