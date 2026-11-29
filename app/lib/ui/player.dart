import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/diag.dart';
import '../core/models.dart';
import '../core/net.dart';
import '../core/downloads.dart';
import '../core/library.dart';
import '../core/streams.dart';
import 'widgets.dart';

/// One way to play an episode: a provider plus the exact stream.
class _Option {
  _Option({required this.source, required this.label, required this.url, this.dub = 0, this.height, this.offline = false});
  final bool offline;
  final EpisodeSource source;
  final String label;
  final String url;
  final int dub;
  final int? height;
  Provider get provider => source.provider;
}

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key, required this.media, required this.episodes, required this.start});
  final MediaItem media;
  final List<Episode> episodes;
  final int start;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  late final player = Player(configuration: const PlayerConfiguration(title: 'KinoGo', bufferSize: 64 << 20));
  late final controller = VideoController(player);
  late int index = widget.start;
  List<_Option> options = [];
  int optionIndex = 0;
  String? status;
  String? error;
  bool started = false;
  Timer? startTimer;
  Timer? saveTimer;
  final subs = <StreamSubscription>[];
  Provider? preferred;
  int? preferredHeight;
  int preferredDub = 0;

  Episode get episode => widget.episodes[index];
  _Option? get current => optionIndex < options.length ? options[optionIndex] : null;

  @override
  void initState() {
    super.initState();
    if (Platform.isAndroid || Platform.isIOS) {
      SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
    subs.add(player.stream.error.listen((e) {
      Diag.log('player', 'error', {'provider': current?.provider.name, 'error': e});
      if (!started) _fallback('Ошибка: $e');
    }));
    subs.add(player.stream.position.listen((p) {
      if (!started && p > Duration.zero) {
        started = true;
        startTimer?.cancel();
        Diag.log('player', 'playing', {'provider': current?.provider.name, 'label': current?.label});
        if (mounted) setState(() => status = null);
      }
    }));
    subs.add(player.stream.completed.listen((done) {
      if (done && started) _ended();
    }));
    subs.add(player.stream.tracks.listen((_) {
      if (mounted) setState(() {});
    }));
    saveTimer = Timer.periodic(const Duration(seconds: 5), (_) => _save());
    _openEpisode();
  }

  @override
  void dispose() {
    _save(force: true);
    startTimer?.cancel();
    saveTimer?.cancel();
    for (final s in subs) {
      s.cancel();
    }
    player.dispose();
    if (Platform.isAndroid || Platform.isIOS) {
      SystemChrome.setPreferredOrientations([]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  void _save({bool force = false}) {
    final pos = player.state.position.inMilliseconds / 1000;
    final dur = player.state.duration.inMilliseconds / 1000;
    if (!started || pos <= 5) return;
    WatchHistory.shared.record(widget.media, episode, pos, dur, force: force);
    if (dur > 0 && pos / dur > 0.92 && episode.isMovie && Library.shared.status(widget.media.url) != WatchStatus.completed) {
      Library.shared.set(widget.media, WatchStatus.completed);
    }
  }

  List<_Option> _optionsFor(Episode e) {
    final out = <_Option>[];
    final local = DownloadCenter.shared.localFile(widget.media.url, e.id);
    if (local != null) {
      out.add(_Option(
          source: EpisodeSource(provider: Provider.collaps, embed: ''), label: 'Скачанное видео', url: local.path, offline: true));
    }
    for (final s in e.sources) {
      switch (s.provider) {
        case Provider.collaps:
          if (s.dash != null) out.add(_Option(source: s, label: 'CCDN · до 1080p', url: s.dash!));
          if (s.hls != null) out.add(_Option(source: s, label: 'CCDN · HLS', url: s.hls!));
        case Provider.kinoton:
          if (s.dubs.isEmpty) continue;
          final di = preferredDub.clamp(0, s.dubs.length - 1);
          final vs = s.dubs[di].variants;
          final cap = preferredHeight ?? 1080;
          final v = vs.firstWhere((v) => v.height <= cap, orElse: () => vs.last);
          out.add(_Option(source: s, label: 'KINOGO · ${v.height}p', url: v.hls, dub: di, height: v.height));
      }
    }
    if (preferred != null) {
      out.sort((a, b) => a.offline != b.offline
          ? (a.offline ? -1 : 1)
          : (a.provider == preferred ? 0 : 1).compareTo(b.provider == preferred ? 0 : 1));
    }
    return out;
  }

  void _openEpisode({Duration? at}) {
    options = _optionsFor(episode);
    optionIndex = 0;
    final resume = WatchHistory.shared.resume(widget.media.url, episode.id);
    if (!widget.media.url.startsWith('file:')) Library.shared.startedWatching(widget.media);
    _openOption(at: at ?? (resume == null ? null : Duration(milliseconds: (resume * 1000).round())));
  }

  Future<void> _openOption({Duration? at}) async {
    final o = current;
    started = false;
    startTimer?.cancel();
    if (o == null) {
      setState(() {
        error = 'Ни один плеер сейчас не отдаёт видео';
        status = null;
      });
      return;
    }
    setState(() {
      error = null;
      status = 'Загружаю ${o.label}…';
    });
    Diag.log('player', 'open', {'media': widget.media.title, 'episode': episode.id, 'option': o.label});
    startTimer = Timer(const Duration(seconds: 20), () => _fallback('Источник слишком долго не отвечает'));
    await player.open(o.offline ? Media(o.url, start: at) : Media(o.url, httpHeaders: Net.headers(o.provider), start: at));
  }

  void _fallback(String why) {
    if (started || !mounted) return;
    Diag.log('player', 'fallback', {'from': current?.label, 'why': why});
    final at = player.state.position > Duration.zero ? player.state.position : null;
    if (optionIndex + 1 < options.length) {
      optionIndex++;
      _openOption(at: at);
    } else {
      startTimer?.cancel();
      setState(() {
        error = '$why. Попробуй позже или другой плеер на странице фильма.';
        status = null;
      });
    }
  }

  void _ended() {
    _save(force: true);
    if (index + 1 < widget.episodes.length) {
      _go(index + 1);
    } else {
      Navigator.of(context).maybePop();
    }
  }

  void _go(int i) {
    _save(force: true);
    setState(() => index = i);
    _openEpisode();
  }

  void _choose(_Option o) {
    preferred = o.provider;
    final at = player.state.position;
    optionIndex = options.indexOf(o);
    _openOption(at: at > Duration.zero ? at : null);
  }

  void _kinoton({int? dub, int? height}) {
    if (dub != null) preferredDub = dub;
    if (height != null) preferredHeight = height;
    preferred = Provider.kinoton;
    final at = player.state.position;
    options = _optionsFor(episode);
    optionIndex = options.indexWhere((o) => o.provider == Provider.kinoton).clamp(0, options.length - 1);
    _openOption(at: at > Duration.zero ? at : null);
  }

  // ---- menus

  List<AudioTrack> get _audioTracks =>
      player.state.tracks.audio.where((t) => t.id != 'auto' && t.id != 'no').toList();
  List<VideoTrack> get _videoTracks =>
      player.state.tracks.video.where((t) => t.id != 'auto' && t.id != 'no' && (t.h ?? 0) > 0).toList();

  String _audioName(AudioTrack t, int i, List<AudioTrack> all) {
    final names = current?.source.audioNames ?? const [];
    if (names.length == all.length) return names[i];
    return [t.title, t.language].whereType<String>().where((s) => s.isNotEmpty).join(' · ').ifEmpty('Дорожка ${i + 1}');
  }

  Widget _menuButton<T>(IconData icon, String tooltip, List<(T, String, bool)> items, void Function(T) onSelected,
      {String? text}) {
    return PopupMenuButton<T>(
      tooltip: tooltip,
      color: AppColors.card,
      itemBuilder: (_) => [
        for (final it in items)
          PopupMenuItem<T>(
            value: it.$1,
            child: Row(children: [
              SizedBox(width: 24, child: it.$3 ? const Icon(Icons.check, size: 18) : null),
              Flexible(child: Text(it.$2)),
            ]),
          ),
      ],
      onSelected: onSelected,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: text == null
            ? Icon(icon, color: Colors.white)
            : Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
                decoration: BoxDecoration(border: Border.all(color: Colors.white70), borderRadius: BorderRadius.circular(5)),
                child: Text(text, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
              ),
      ),
    );
  }

  List<Widget> _topBar() {
    final o = current;
    final widgets = <Widget>[
      IconButton(icon: const Icon(Icons.arrow_back, color: Colors.white), onPressed: () => Navigator.of(context).maybePop()),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(widget.media.title,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          Text([if (!episode.isMovie) episode.longLabel, if (o != null) o.offline ? 'офлайн' : o.provider.title].join(' · '),
              style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ]),
      ),
    ];
    if (index > 0) {
      widgets.add(IconButton(
          tooltip: 'Предыдущая серия',
          icon: const Icon(Icons.skip_previous, color: Colors.white),
          onPressed: () => _go(index - 1)));
    }
    if (index + 1 < widget.episodes.length) {
      widgets.add(IconButton(
          tooltip: 'Следующая серия', icon: const Icon(Icons.skip_next, color: Colors.white), onPressed: () => _go(index + 1)));
    }
    if (options.length > 1) {
      widgets.add(_menuButton<_Option>(Icons.dns, 'Плеер', [for (final x in options) (x, x.label, x == o)], _choose));
    }
    if (o?.provider == Provider.kinoton && !o!.offline) {
      final dubs = o.source.dubs;
      if (dubs.length > 1) {
        widgets.add(_menuButton<int>(Icons.record_voice_over, 'Озвучка',
            [for (var i = 0; i < dubs.length; i++) (i, dubs[i].name, i == o.dub)], (i) => _kinoton(dub: i)));
      }
      final vs = dubs[o.dub].variants;
      widgets.add(_menuButton<int>(Icons.hd, 'Качество', [for (final v in vs) (v.height, '${v.height}p', v.height == o.height)],
          (h) => _kinoton(height: h),
          text: '${o.height}p'));
    } else {
      final audio = _audioTracks;
      if (audio.length > 1) {
        final sel = player.state.track.audio;
        widgets.add(_menuButton<AudioTrack>(Icons.record_voice_over, 'Озвучка',
            [for (var i = 0; i < audio.length; i++) (audio[i], _audioName(audio[i], i, audio), audio[i].id == sel.id)],
            player.setAudioTrack));
      }
      final video = _videoTracks;
      if (video.length > 1) {
        final sel = player.state.track.video;
        final auto = sel.id == 'auto';
        String name(VideoTrack t) => '${HLS.nominalHeight(t.w ?? 0, t.h ?? 0)}p';
        final sorted = [...video]..sort((a, b) => (b.h ?? 0).compareTo(a.h ?? 0));
        final seen = <String>{};
        final unique = sorted.where((t) => seen.add(name(t))).toList();
        widgets.add(_menuButton<VideoTrack>(
          Icons.hd,
          'Качество',
          [(VideoTrack.auto(), 'Авто', auto), for (final t in unique) (t, name(t), t.id == sel.id)],
          player.setVideoTrack,
          text: auto ? 'Авто' : (video.any((t) => t.id == sel.id) ? name(video.firstWhere((t) => t.id == sel.id)) : 'Авто'),
        ));
      }
    }
    return widgets;
  }

  @override
  Widget build(BuildContext context) {
    final top = _topBar();
    final mobile = MaterialVideoControlsThemeData(
      topButtonBar: top,
      seekBarThumbColor: AppColors.accent,
      seekBarPositionColor: AppColors.accent,
      seekOnDoubleTap: true,
    );
    final desktop = MaterialDesktopVideoControlsThemeData(
      topButtonBar: top,
      seekBarThumbColor: AppColors.accent,
      seekBarPositionColor: AppColors.accent,
    );
    return Scaffold(
      backgroundColor: Colors.black,
      body: MaterialVideoControlsTheme(
        normal: mobile,
        fullscreen: mobile,
        child: MaterialDesktopVideoControlsTheme(
          normal: desktop,
          fullscreen: desktop,
          child: Stack(children: [
            Positioned.fill(child: Video(controller: controller, controls: AdaptiveVideoControls)),
            if (status != null && error == null)
              IgnorePointer(
                child: Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const CircularProgressIndicator(color: Colors.white),
                    const SizedBox(height: 12),
                    Text(status!, style: const TextStyle(color: Colors.white70)),
                  ]),
                ),
              ),
            if (error != null)
              Center(
                child: Container(
                  margin: const EdgeInsets.all(24),
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(16)),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)),
                    const SizedBox(height: 12),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      FilledButton(onPressed: () => _openEpisode(), child: const Text('Повторить')),
                      const SizedBox(width: 8),
                      OutlinedButton(onPressed: () => Navigator.of(context).maybePop(), child: const Text('Закрыть')),
                    ]),
                  ]),
                ),
              ),
          ]),
        ),
      ),
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
