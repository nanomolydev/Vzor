import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart' as tv;
import 'package:vzor/core/subtitle_lines.dart';
import 'package:vzor/core/tizen_player.dart';

/// The TV's player, writing down what it was told.
class FakeTv extends tv.VideoPlayerPlatform {
  final calls = <String>[];
  final events = <int, StreamController<tv.VideoEvent>>{};
  final sources = <tv.DataSource>[];
  var at = Duration.zero;
  var speed = 1.0;
  var _next = 0;

  void ready([Duration length = const Duration(minutes: 90)]) => events[_next]!.add(
      tv.VideoEvent(eventType: tv.VideoEventType.initialized, duration: length, size: const Size(1920, 1080)));

  @override
  Future<void> init() async {}
  @override
  Future<int?> create(tv.DataSource dataSource) async {
    sources.add(dataSource);
    events[++_next] = StreamController();
    calls.add('create $_next');
    return _next;
  }

  @override
  Future<void> dispose(int id) async => calls.add('dispose $id');
  @override
  Stream<tv.VideoEvent> videoEventsFor(int id) => events[id]!.stream;
  @override
  Future<void> play(int id) async => calls.add('play $id');
  @override
  Future<void> pause(int id) async => calls.add('pause $id');
  @override
  Future<void> setVolume(int id, double volume) async => calls.add('volume $volume');
  @override
  Future<void> setPlaybackSpeed(int id, double s) async {
    speed = s;
    calls.add('speed $s');
  }

  @override
  Future<void> seekTo(int id, Duration position) async {
    if (speed != 1) throw PlatformException(code: 'seek at speed $speed');
    at = position;
    calls.add('seek ${position.inSeconds}');
  }

  @override
  Future<Duration> getPosition(int id) async => at;
  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(int id, bool on) async {}
  @override
  Future<List<tv.VideoAudioTrack>> getAudioTracks(int id) async => const [
        tv.VideoAudioTrack(id: '0', label: null, language: 'ru', isSelected: true),
        tv.VideoAudioTrack(id: '1', label: null, language: 'en', isSelected: false),
      ];
  @override
  Future<void> selectAudioTrack(int id, String trackId) async => calls.add('audio $trackId');
  @override
  Future<List<tv.VideoTrack>> getVideoTracks(int id) async => throw PlatformException(code: 'not adaptive');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeTv fake;
  late Player player;

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

  setUp(() {
    tv.VideoPlayerPlatform.instance = fake = FakeTv();
    player = Player(platformPlayer: TizenPlayer(configuration: const PlayerConfiguration()));
  });
  tearDown(() => player.dispose());

  test('opens at the place asked for, then plays', () async {
    await player.open(Media('http://127.0.0.1:1/film.m3u8',
        httpHeaders: {'User-Agent': 'x', 'Referer': 'y'}, start: const Duration(seconds: 70)));
    expect((player.state.playing, player.state.buffering), (true, true));
    fake.ready();
    await settle();
    expect(fake.calls, ['create 1', 'volume 1.0', 'seek 70', 'play 1']);
    expect(fake.sources.single.httpHeaders, {'User-Agent': 'x'});
    expect(player.state.position, const Duration(seconds: 70));
    expect(player.state.duration, const Duration(minutes: 90));
    expect(player.state.buffering, false);
    expect((player.platform as TizenPlayer).view.value, 1);
  });

  test('paused before it opened, it stays paused', () async {
    await player.open(Media('http://127.0.0.1:1/film.mp4'));
    await player.pause();
    fake.ready();
    await settle();
    expect(fake.calls, isNot(contains('play 1')));
  });

  test('the next film gets the decoder only after the last let go of it', () async {
    await player.open(Media('http://127.0.0.1:1/a.mp4'));
    fake.ready();
    await settle();
    final next = Player(platformPlayer: TizenPlayer(configuration: const PlayerConfiguration()));
    final closed = player.dispose();
    await next.open(Media('http://127.0.0.1:1/b.mp4'));
    await closed;
    expect(fake.calls.indexOf('dispose 1'), lessThan(fake.calls.indexOf('create 2')));
    await next.dispose();
  });

  test('jumps at the usual speed and goes back to the one set', () async {
    await player.open(Media('http://127.0.0.1:1/a.mp4'));
    fake.ready();
    await settle();
    await player.setRate(1.5);
    fake.calls.clear();
    await player.seek(const Duration(seconds: 30));
    expect(fake.calls, ['speed 1.0', 'seek 30', 'speed 1.5']);
  });

  test('tracks are numbered as in mpv', () async {
    await player.open(Media('http://127.0.0.1:1/a.mp4'));
    fake.ready();
    await settle();
    expect([for (final t in player.state.tracks.audio) t.id], ['auto', 'no', '1', '2']);
    expect(player.state.track.audio.id, '1');
    await player.setAudioTrack(player.state.tracks.audio.last);
    expect(fake.calls.last, 'audio 1');
    expect(player.state.track.audio.id, '2');
  });

  test('an error and the end are told', () async {
    final errors = <String>[], ends = <bool>[];
    player.stream.error.listen(errors.add);
    player.stream.completed.listen(ends.add);
    await player.open(Media('http://127.0.0.1:1/a.mp4'));
    fake.ready();
    await settle();
    fake.events[1]!.add(tv.VideoEvent(eventType: tv.VideoEventType.completed));
    await settle();
    expect(ends.last, true);
    expect(player.state.playing, false);
    fake.events[1]!.addError(PlatformException(code: 'Player error', message: 'gone'));
    await settle();
    expect(errors, ['Tizen: Player error: gone']);
  });

  test('subtitles: SRT and WebVTT', () {
    final srt = SubtitleLines.parse('1\r\n00:00:01,500 --> 00:00:03,000\r\n<i>Привет</i>\r\nвсем\r\n\r\n'
        '2\r\n00:00:02,000 --> 00:00:04,000\r\n{\\an8}Да &amp; нет\r\n');
    expect(srt.at(const Duration(seconds: 1)), '');
    expect(srt.at(const Duration(milliseconds: 1600)), 'Привет\nвсем');
    expect(srt.at(const Duration(milliseconds: 2500)), 'Привет\nвсем\nДа & нет');
    expect(srt.at(const Duration(seconds: 4)), '');
    final vtt = SubtitleLines.parse('WEBVTT\n\n01:02.000 --> 01:03.000 line:90%\nРаз\n\n01:00:00.000 --> 01:00:01.000\nДва');
    expect(vtt.at(const Duration(seconds: 62)), 'Раз');
    expect(vtt.at(const Duration(hours: 1)), 'Два');
  });
}
