import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/download_note.dart';
import 'package:vzor/core/downloads.dart';
import 'package:vzor/core/library.dart';
import 'package:vzor/core/models.dart';
import 'package:vzor/core/streams.dart';

void main() {
  const cc = '[{"url":"https://s.example/a.vtt?x=1","name":"Рус. полные"},{"url":"https:\\/\\/s.example/b.vtt","name":"Рус. полные"},{"url":"","name":"пусто"}]';

  test('CCDN: subtitles of a film', () {
    final e = CollapsClient.parse(
        'makePlayer({ title: "Фильм", source: { hls: "https://s.example/m.m3u8", audio: {"names":["Дубляж"]}, cc: $cc, }, })', 'https://e.example/1');
    expect(e.single.sources.single.subs, [
      (name: 'Рус. полные', url: 'https://s.example/a.vtt?x=1'),
      (name: 'Рус. полные 2', url: 'https://s.example/b.vtt'),
    ]);
  });

  test('CCDN: subtitles of a series, and none', () {
    final e = CollapsClient.parse(
        'makePlayer({ seasons:[{"season":1,"episodes":[{"episode":"1","hls":"https://s.example/1.m3u8","cc":$cc},{"episode":"2","hls":"https://s.example/2.m3u8"}]}] })',
        'https://e.example/1');
    expect(e.first.sources.single.subs.length, 2);
    expect(e.last.sources.single.subs, isEmpty);
  });

  test('KINOGO: subtitles by dub', () {
    final list = jsonEncode([
      {'title': 'Дубляж', 'file': '[720p]https://v.example/720.mp4', 'subtitle': '[rus]https://s.example/1.srt,[rus]https://s.example/2.srt,[eng]https://s.example/3.srt'},
      {'title': 'Оригинал', 'file': '[720p]https://v.example/720b.mp4', 'subtitle': ''},
    ]);
    final key = List.filled(40, 7), body = utf8.encode(list);
    final file = base64.encode([...key, for (final b in body) b ^ 7]);
    final dubs = KinotonClient.parseHtml('window.options = {"file":"$file"};', 'https://e.example/1').single.sources.single.dubs;
    expect([for (final s in dubs.first.subs) s.name], ['Русские', 'Русские 2', 'Английские']);
    expect(dubs.last.subs, isEmpty);
  });

  test('the notification of downloads', () {
    DownloadItem item(String number, int written, int total) => DownloadItem(
        id: number, media: MediaItem(url: 'u', title: 'Название'), episode: EpisodeRef(season: 1, number: number, title: ''),
        provider: Provider.kinoton, embed: '', fileName: 'f', added: 0, written: written, total: total);
    final (_, text, percent) = DownloadNote.describe([item('1', 50, 100), item('2', 0, 100)], 3, 0);
    expect(percent, 25);
    expect(text, contains('ещё в очереди: 3'));
    expect(DownloadNote.describe([item('1', 5, 0)], 0, 0).$3, -1);
  });
}
