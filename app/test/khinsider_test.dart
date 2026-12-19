import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/soundtrack.dart';

void main() {
  test("album: the like one, or none (never another film's first result)", () {
    const html = '<a href="/movie-soundtracks/album/spirited-away-1">x</a>'
        '<a href="/anime-soundtracks/album/howl-s-moving-castle-original-soundtrack">x</a>';
    expect(KhinsiderClient.albumSlug(html, "Howl's Moving Castle (Original Soundtrack)"),
        'anime-soundtracks/album/howl-s-moving-castle-original-soundtrack');
    expect(KhinsiderClient.albumSlug(html, 'The Boys Soundtrack (Inspired)'), isNull);
    // One word in common is not the album (it took the game "Boys Be..." for "The Boys").
    expect(KhinsiderClient.albumSlug('<a href="/game-soundtracks/album/boys-be-original-soundtrack">x</a>', 'The Boys Soundtrack (Inspired)'), isNull);
  });

  test('tracks: each once by its title; a track not there is null', () {
    const html = '<td><a href="/movie-soundtracks/album/x/01.%20Merry-Go-Round.mp3">1.</a></td>'
        '<td><a href="/movie-soundtracks/album/x/01.%20Merry-Go-Round.mp3">Merry-Go-Round of Life</a></td>'
        '<td><a href="/movie-soundtracks/album/x/01.%20Merry-Go-Round.mp3">5:13</a></td>'
        '<td><a href="/movie-soundtracks/album/x/02.%20Sophie.mp3">Sophie&#039;s Theme</a></td>';
    final t = KhinsiderClient.parseTracks(html);
    expect(t.map((x) => x.title), ['Merry-Go-Round of Life', "Sophie's Theme"]);
    expect(KhinsiderClient.trackFor(t, 'Merry Go Round of Life')?.title, 'Merry-Go-Round of Life');
    expect(KhinsiderClient.trackFor(t, 'Cave of Mind'), isNull);
  });
}
