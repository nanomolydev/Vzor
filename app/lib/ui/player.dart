import 'package:flutter/cupertino.dart' show CupertinoIcons;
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
import '../core/settings.dart';
import '../core/streams.dart';
import 'feedback_screen.dart';
import '../core/feedback.dart';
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
  late final player = Player(configuration: const PlayerConfiguration(title: 'Vzor', bufferSize: 64 << 20));
  late final controller = VideoController(player);
  late int index = widget.start;
  List<_Option> options = [];
  int optionIndex = 0;
  String? status;
  String? error;
  bool started = false;
  bool buffering = false;
  Timer? startTimer;
  Timer? saveTimer;
  final subs = <StreamSubscription>[];
  Provider? preferred = Settings.shared.provider;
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
    _configureMpv();
    subs.add(player.stream.error.listen((e) {
      Diag.log('player', 'error', {'provider': current?.provider.name, 'error': e, 'started': started});
      if (!started) {
        _fallback('Источник не отвечает');
      } else {
        _recover();
      }
    }));
    subs.add(player.stream.position.listen((p) {
      if (!started && p > Duration.zero) {
        started = true;
        startTimer?.cancel();
        Diag.log('player', 'playing', {'provider': current?.provider.name, 'label': current?.label});
        if (mounted) setState(() => status = null);
      }
    }));
    subs.add(player.stream.buffering.listen((b) {
      if (mounted && b != buffering) setState(() => buffering = b);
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
    _recoverTimer?.cancel();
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

  int _recoveries = 0;
  Timer? _recoverTimer;

  /// Network hiccups: let ffmpeg reconnect by itself instead of failing the stream.
  Future<void> _configureMpv() async {
    final p = player.platform;
    if (p is! NativePlayer) return;
    try {
      await p.setProperty('network-timeout', '25');
      await p.setProperty('stream-lavf-o',
          'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=5,rw_timeout=20000000');
      await p.setProperty('demuxer-max-bytes', '${96 << 20}');
      await p.setProperty('cache', 'yes');
      await p.setProperty('cache-secs', '120');
    } catch (e) {
      Diag.log('player', 'mpv-options-failed', {'error': '$e'});
    }
  }

  /// A read error mid-film: reopen the same stream where it stopped, a few times, quietly.
  void _recover() {
    if (_recoverTimer?.isActive ?? false) return;
    _recoverTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted) return;
      final at = player.state.position;
      if (_recoveries < 3) {
        _recoveries++;
        Diag.log('player', 'recover', {'n': _recoveries, 'at': at.inSeconds});
        _openOption(at: at > Duration.zero ? at : null, quiet: true);
      } else if (optionIndex + 1 < options.length) {
        _recoveries = 0;
        optionIndex++;
        _openOption(at: at > Duration.zero ? at : null);
      }
    });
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
          // Phones decode the H.264 HLS stream in hardware; the 1080p DASH one is VP9 and heavier.
          final dash = s.dash == null ? null : _Option(source: s, label: 'CCDN 1080p', url: s.dash!);
          final hls = s.hls == null ? null : _Option(source: s, label: 'CCDN 720p', url: s.hls!);
          final mode = Settings.shared.collaps;
          final hlsFirst = mode == CollapsMode.compatible || (mode == CollapsMode.auto && (Platform.isIOS || Platform.isAndroid));
          out.addAll([if (hlsFirst) ?hls, ?dash, if (!hlsFirst) ?hls]);
        case Provider.kinoton:
          if (s.dubs.isEmpty) continue;
          final di = preferredDub.clamp(0, s.dubs.length - 1);
          final vs = s.dubs[di].variants;
          final cap = preferredHeight ?? 1080;
          final v = vs.firstWhere((v) => v.height <= cap, orElse: () => vs.last);
          out.add(_Option(source: s, label: 'KINOGO ${v.height}p', url: v.hls, dub: di, height: v.height));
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

  Future<void> _openOption({Duration? at, bool quiet = false}) async {
    final o = current;
    started = false;
    if (!quiet) _recoveries = 0;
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
      status = quiet ? 'Связь пропала, подключаюсь снова…' : 'Загружаю ${o.label}…';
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
    if (index + 1 < widget.episodes.length && Settings.shared.autoNext) {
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

  /// Player, voice and quality in one sheet: easier to hit than small menus over the video.
  void _settings() {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.card,
      isScrollControlled: true,
      constraints: const BoxConstraints(maxWidth: 520),
      builder: (c) => StatefulBuilder(builder: (c, refresh) {
        final o = current;
        Widget title(String t) => Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 6),
              child: Text(t, style: const TextStyle(color: AppColors.secondary, fontSize: 13, fontWeight: FontWeight.w600)),
            );
        Widget item(String label, bool on, VoidCallback tap) => ListTile(
              dense: true,
              title: Text(label),
              trailing: on ? const Icon(CupertinoIcons.checkmark, color: AppColors.accent, size: 20) : null,
              onTap: () {
                Navigator.pop(c);
                tap();
              },
            );
        final children = <Widget>[];
        if (options.length > 1) {
          children.add(title('ПЛЕЕР'));
          for (final x in options) {
            children.add(item(x.label, x == o, () => _choose(x)));
          }
        }
        if (o != null && o.provider == Provider.kinoton && !o.offline) {
          final dubs = o.source.dubs;
          if (dubs.length > 1) {
            children.add(title('ОЗВУЧКА'));
            for (var i = 0; i < dubs.length; i++) {
              children.add(item(dubs[i].name, i == o.dub, () => _kinoton(dub: i)));
            }
          }
          children.add(title('КАЧЕСТВО'));
          for (final v in dubs[o.dub].variants) {
            children.add(item('${v.height}p', v.height == o.height, () => _kinoton(height: v.height)));
          }
        } else {
          final audio = _audioTracks;
          if (audio.length > 1) {
            final sel = player.state.track.audio;
            children.add(title('ОЗВУЧКА'));
            for (var i = 0; i < audio.length; i++) {
              children.add(item(_audioName(audio[i], i, audio), audio[i].id == sel.id, () => player.setAudioTrack(audio[i])));
            }
          }
          final video = _videoTracks;
          if (video.length > 1) {
            final sel = player.state.track.video;
            String name(VideoTrack t) => '${HLS.nominalHeight(t.w ?? 0, t.h ?? 0)}p';
            final sorted = [...video]..sort((a, b) => (b.h ?? 0).compareTo(a.h ?? 0));
            final seen = <String>{};
            children.add(title('КАЧЕСТВО'));
            children.add(item('Авто', sel.id == 'auto', () => player.setVideoTrack(VideoTrack.auto())));
            for (final t in sorted.where((t) => seen.add(name(t)))) {
              children.add(item(name(t), t.id == sel.id, () => player.setVideoTrack(t)));
            }
          }
        }
        if (children.isEmpty) children.add(const Padding(padding: EdgeInsets.all(24), child: Text('Других вариантов для этого видео нет')));
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(c).height * 0.85),
            child: ListView(shrinkWrap: true, padding: const EdgeInsets.only(bottom: 12), children: children),
          ),
        );
      }),
    );
  }

  List<Widget> _topBar() {
    final o = current;
    return [
      IconButton(icon: const Icon(CupertinoIcons.chevron_back, color: Colors.white), onPressed: () => Navigator.of(context).maybePop()),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(widget.media.title,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          Text([if (!episode.isMovie) episode.longLabel, if (o != null) o.offline ? 'офлайн' : o.label].join(' · '),
              style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ]),
      ),
      if (index > 0)
        IconButton(
            tooltip: 'Предыдущая серия',
            icon: const Icon(CupertinoIcons.backward_end_fill, color: Colors.white),
            onPressed: () => _go(index - 1)),
      if (index + 1 < widget.episodes.length)
        IconButton(
            tooltip: 'Следующая серия',
            icon: const Icon(CupertinoIcons.forward_end_fill, color: Colors.white),
            onPressed: () => _go(index + 1)),
      TextButton.icon(
        onPressed: _settings,
        style: TextButton.styleFrom(foregroundColor: Colors.white),
        icon: const Icon(CupertinoIcons.slider_horizontal_3),
        label: Text(o == null ? 'Плеер' : (o.offline ? 'Офлайн' : o.provider.title)),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final top = _topBar();
    final mobile = MaterialVideoControlsThemeData(
      topButtonBar: top,
      seekBarThumbColor: AppColors.accent,
      seekBarPositionColor: AppColors.accent,
      seekOnDoubleTap: true,
      bufferingIndicatorBuilder: (_) => const SizedBox.shrink(),
    );
    final desktop = MaterialDesktopVideoControlsThemeData(
      topButtonBar: top,
      seekBarThumbColor: AppColors.accent,
      seekBarPositionColor: AppColors.accent,
      bufferingIndicatorBuilder: (_) => const SizedBox.shrink(),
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
            if ((status != null || buffering) && error == null)
              IgnorePointer(
                child: Center(
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const CircularProgressIndicator(color: Colors.white),
                    if (status != null) ...[
                      const SizedBox(height: 12),
                      Text(status!, style: const TextStyle(color: Colors.white70)),
                    ],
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
                    TextButton(
                      onPressed: () => openFeedback(context, FeedbackKind.bug,
                          details: 'Не играет: ${widget.media.title}${episode.isMovie ? '' : ', ${episode.longLabel}'}\n${widget.media.url}\nОшибка: $error'),
                      child: const Text('Сообщить о проблеме', style: TextStyle(color: Colors.white70)),
                    ),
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
