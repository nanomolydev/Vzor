import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/account.dart';
import 'package:vzor/core/library.dart';
import 'package:vzor/core/models.dart';

final film = MediaItem(url: 'https://x/1-film.html', title: 'Фильм');

/// Plays from [from] to [to] seconds, a save every 5 s, as the player does.
EpisodeProgress? play(EpisodeProgress? p, double from, double to, {double of = 6000, double step = 5}) {
  for (var t = from; t <= to; t += step) {
    p = EpisodeProgress.next(p, t, of, t);
  }
  return p;
}

void main() {
  test('a film played whole counts once, played whole again twice', () {
    var p = play(null, 5, 6000);
    expect(p!.viewings, 1);
    p = play(p, 5, 5000);
    expect(p!.viewings, 1, reason: 'not to the end yet');
    p = play(p, 5000, 6000);
    expect(p!.viewings, 2);
    // Twice as fast it is the same viewing.
    expect(play(p, 10, 6000, step: 10)!.viewings, 3);
  });
  test('clicked through, or only the end looked at again: not a viewing', () {
    var p = play(null, 5, 6000);
    p = play(p, 4500, 6000);
    expect(p!.viewings, 1);
    p = play(p, 5, 600);
    p = play(p, 5400, 6000);
    expect(p!.viewings, 1);
    expect(play(null, 5700, 6000)!.viewings, 0);
  });
  test('watched over several evenings, with a jump back: one viewing', () {
    var p = play(null, 5, 2000);
    p = play(p, 1700, 4000);
    p = play(p, 5, 30); // the beginning shown to someone
    p = play(p, 4000, 6000);
    expect(p!.viewings, 1);
  });
  test('progress of an old version: watched is once, half watched goes on', () {
    expect(EpisodeProgress.fromJson({'position': 5900, 'duration': 6000})!.viewings, 1);
    final half = EpisodeProgress.fromJson({'position': 3000, 'duration': 6000});
    expect(play(half, 3000, 6000)!.viewings, 1);
  });
  test('a series: as many times as its least watched episode', () {
    final h = WatchHistory.shared;
    EpisodeProgress seen(int n) => EpisodeProgress(position: 1200, duration: 1200, updated: 1, times: n, parts: 0);
    h.progress = {'s#1-1': seen(3), 's#1-2': seen(2), 's#1-3': seen(2)};
    expect(h.viewings('s', 3), 2);
    expect(h.viewings('s', 4), 0);
    expect(h.viewings('s', 0), 0);
  });
  test('an older app that leaves viewings and marks out does not wipe them', () {
    SyncPayload side(EpisodeProgress p, LibraryEntry e) =>
        SyncPayload(history: [], progress: {'k': p}, library: {film.url: e}, tombstones: {});
    LibraryEntry entry(double at, int? stars) =>
        LibraryEntry(media: film, status: WatchStatus.completed, kind: MediaKind.movie, added: 1, updated: at, stars: stars);
    final counted = side(EpisodeProgress(position: 10, duration: 100, updated: 5, times: 2, parts: 1), entry(5, 9));
    final old = side(EpisodeProgress(position: 50, duration: 100, updated: 8), entry(8, null));
    for (final m in [SyncPayload.merge(counted, old), SyncPayload.merge(old, counted)]) {
      expect(m.progress['k']!.position, 50);
      expect(m.progress['k']!.viewings, 2);
      expect(m.library[film.url]!.stars, 9);
    }
    // Taken back on purpose: it stays taken back.
    final back = SyncPayload.merge(counted, side(EpisodeProgress(position: 1, duration: 100, updated: 9, times: 1), entry(9, 0)));
    expect(back.library[film.url]!.stars, 0);
    expect(back.progress['k']!.viewings, 1);
    expect(SyncPayload.fromJson(counted.toJson()).fingerprint(), counted.fingerprint());
  });
}
