import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/torrents.dart';

FileInfo f(int i, String path) => FileInfo(index: i, name: path.split('/').last, path: path, size: 1000 + i, isStreamable: true);

void main() {
  test('the release of this very title, not a similar one', () {
    final file = File(Platform.environment['KG_JACRED'] ?? '');
    if (!file.existsSync()) return markTestSkipped('KG_JACRED: a saved jacred answer for "Пацаны"');
    List<TorrentRelease> read(String path) =>
        [for (final j in jsonDecode(File(path).readAsStringSync()) as List) TorrentRelease.fromJson(Map<String, dynamic>.from(j as Map))];
    // Both searches the app makes: by the title and by the original one ("The Boys").
    final found = [...read(file.path), ...read(file.path.replaceFirst('jac_jr.maxvol.pro', 'jac_theboys'))];
    for (final season in [1, 2, 5]) {
      final got = TorrentAuto.pick(found, 'Пацаны', season, original: 'The Boys');
      print('season $season: ${got.length}; first: ${got.take(3).map((r) => '${r.title} [${r.seeds}]').join(' | ')}');
      expect(got, isNotEmpty);
      expect(got.any((r) => r.title.contains('Реальные')), isFalse);
      expect(got.first.allSeasons, contains(season));
      expect(got.any((r) => r.title.contains('Осатанелые')), isFalse);
    }
  });

  test('the file of the episode, whatever the names', () {
    final a = [f(0, 'The.Boys.S05/The.Boys.S05E01.WEB-DLRip.mkv'), f(1, 'The.Boys.S05/The.Boys.S05E02.WEB-DLRip.mkv'), f(2, 'The.Boys.S05/info.txt')];
    expect(TorrentAuto.fileFor(a, 5, '2')!.index, 1);
    expect(TorrentAuto.fileFor(a, 4, '2'), isNull);
    final b = [f(0, 'Пацаны/Сезон 2/01. Серия.mkv'), f(1, 'Пацаны/Сезон 2/02. Серия.mkv'), f(2, 'Пацаны/Сезон 3/01. Серия.mkv')];
    expect(TorrentAuto.fileFor(b, 3, '1')!.index, 2);
    expect(TorrentAuto.fileFor(b, 2, '2')!.index, 1);
    final c = [f(0, 'Show/2x05.avi'), f(1, 'Show/2x06.avi')];
    expect(TorrentAuto.fileFor(c, 2, '6')!.index, 1);
    final d = [f(0, 'Season pack/Episode one.mkv'), f(1, 'Season pack/Episode two.mkv')];
    expect(TorrentAuto.fileFor(d, 1, '2', seasonPack: true)!.index, 1);
    final movie = [f(0, 'Film/sample.mkv'), FileInfo(index: 1, name: 'Film.mkv', path: 'Film/Film.mkv', size: 9999999, isStreamable: true)];
    expect(TorrentAuto.fileFor(movie, 0, '')!.index, 1);
  });
}
