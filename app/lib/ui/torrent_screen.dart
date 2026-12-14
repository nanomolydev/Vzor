import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/diag.dart';
import '../core/models.dart';
import '../core/torrents.dart';
import 'widgets.dart';

/// Releases of a title on the trackers: pick one, then watch a file while it downloads or keep it.
class TorrentScreen extends StatefulWidget {
  const TorrentScreen({super.key, required this.media});
  final MediaItem media;

  @override
  State<TorrentScreen> createState() => _TorrentScreenState();
}

class _TorrentScreenState extends State<TorrentScreen> {
  List<TorrentRelease>? releases;
  String? error;
  int quality = 0;
  int? season;

  @override
  void initState() {
    super.initState();
    _search();
  }

  Future<void> _search() async {
    setState(() {
      error = null;
      releases = null;
    });
    try {
      final found = await Torrents.shared.search(widget.media.title, year: widget.media.year);
      if (mounted) setState(() => releases = found);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final all = releases ?? const <TorrentRelease>[];
    final qualities = {for (final r in all) if (r.quality > 0) r.quality}.toList()..sort((a, b) => b.compareTo(a));
    final seasons = {for (final r in all) ...r.seasons}.toList()..sort();
    final shown = all
        .where((r) => quality == 0 || r.quality == quality)
        .where((r) => season == null || r.seasons.contains(season))
        .toList();
    return Scaffold(
      appBar: AppBar(title: Text('Торрент: ${widget.media.title}')),
      body: releases == null && error == null
          ? const Center(child: CircularProgressIndicator())
          : error != null
              ? _message(error!, retry: _search)
              : all.isEmpty
                  ? _message('Раздач не нашлось', retry: _search)
                  : ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 40), children: [
                      const Text(
                          'Видео идёт прямо из раздачи: качается то, что смотришь, и немного вперёд. '
                          'Чем больше сидов, тем быстрее.',
                          style: TextStyle(color: AppColors.secondary, fontSize: 13)),
                      const SizedBox(height: 10),
                      if (qualities.length > 1)
                        _chips([
                          _chip('Любое', quality == 0, () => setState(() => quality = 0)),
                          for (final q in qualities) _chip(q >= 2160 ? '4K' : '${q}p', quality == q, () => setState(() => quality = q)),
                        ]),
                      if (seasons.length > 1)
                        _chips([
                          _chip('Все сезоны', season == null, () => setState(() => season = null)),
                          for (final s in seasons) _chip('$s сезон', season == s, () => setState(() => season = s)),
                        ]),
                      for (final r in shown) _release(r),
                    ]),
    );
  }

  Widget _message(String text, {VoidCallback? retry}) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(text, textAlign: TextAlign.center, style: const TextStyle(color: AppColors.secondary)),
            if (retry != null) TextButton(onPressed: retry, child: const Text('Ещё раз')),
          ]),
        ),
      );

  Widget _chips(List<Widget> c) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: SizedBox(height: 38, child: ListView(scrollDirection: Axis.horizontal, children: c)),
      );

  Widget _chip(String label, bool on, VoidCallback tap) => Padding(
        padding: const EdgeInsets.only(right: 8),
        child: ChoiceChip(
          label: Text(label),
          selected: on,
          showCheckmark: false,
          selectedColor: AppColors.accent,
          backgroundColor: AppColors.card,
          side: BorderSide.none,
          onSelected: (_) => tap(),
        ),
      );

  Widget _release(TorrentRelease r) {
    final kept = Torrents.shared.jobs.containsKey(r.hash);
    return Card(
      color: AppColors.card,
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => ReleaseScreen(release: r, media: widget.media))),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(r.title, maxLines: 3, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Wrap(spacing: 10, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('↑ ${r.seeds}', style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.w700)),
              Text(formatBytes(r.size), style: const TextStyle(color: AppColors.secondary)),
              if (r.quality > 0) Text(r.quality >= 2160 ? '4K' : '${r.quality}p', style: const TextStyle(color: AppColors.secondary)),
              Text(r.tracker, style: const TextStyle(color: AppColors.secondary)),
              if (kept) const Icon(CupertinoIcons.arrow_down_circle_fill, size: 16, color: Colors.greenAccent),
            ]),
            if (r.voices.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text('Озвучки: ${r.voices.take(6).join(', ')}${r.voices.length > 6 ? ' и ещё ${r.voices.length - 6}' : ''}',
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
            ],
          ]),
        ),
      ),
    );
  }
}

/// The files of one release: watch any of them, or keep some (or all) on this device.
class ReleaseScreen extends StatefulWidget {
  const ReleaseScreen({super.key, required this.release, required this.media});
  final TorrentRelease release;
  final MediaItem media;

  @override
  State<ReleaseScreen> createState() => _ReleaseScreenState();
}

class _ReleaseScreenState extends State<ReleaseScreen> {
  List<FileInfo>? files;
  String? error;
  bool showAll = false;

  TorrentRelease get r => widget.release;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    setState(() => error = null);
    try {
      final f = await Torrents.shared.open(r);
      if (mounted) setState(() => files = f);
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
  }

  void _watch(FileInfo f) {
    final local = Torrents.shared.localFile(r.hash, f);
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => TorrentPlayerScreen(title: _name(f), hash: r.hash, file: f, local: local)));
  }

  static String _name(FileInfo f) {
    final n = f.name.isNotEmpty ? f.name : f.path.split('/').last;
    return n.replaceAll(RegExp(r'\.[A-Za-z0-9]{2,4}$'), '');
  }

  @override
  Widget build(BuildContext context) {
    final t = Torrents.shared;
    return ListenableBuilder(
      listenable: t,
      builder: (context, _) {
        final id = t.idOf(r.hash);
        final info = id == null ? null : t.torrents[id];
        final job = t.jobs[r.hash];
        final all = files ?? const <FileInfo>[];
        final videos = all.where((f) => Torrents.isVideo(f.path)).toList()..sort((a, b) => a.path.compareTo(b.path));
        final list = showAll || videos.isEmpty ? (List.of(all)..sort((a, b) => a.path.compareTo(b.path))) : videos;
        return Scaffold(
          appBar: AppBar(title: Text(r.title, maxLines: 1, overflow: TextOverflow.ellipsis), actions: [
            if (job != null)
              IconButton(
                tooltip: 'Удалить скачанное',
                icon: const Icon(CupertinoIcons.trash),
                onPressed: () {
                  t.remove(r.hash);
                  Navigator.pop(context);
                },
              ),
          ]),
          body: files == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      if (error == null) ...[
                        const CircularProgressIndicator(),
                        const SizedBox(height: 16),
                        Text('Получаю список файлов раздачи…${info != null && info.numPeers > 0 ? '\nПиров: ${info.numPeers}' : ''}',
                            textAlign: TextAlign.center, style: const TextStyle(color: AppColors.secondary)),
                      ] else ...[
                        Text(error!, textAlign: TextAlign.center, style: const TextStyle(color: AppColors.secondary)),
                        TextButton(onPressed: _open, child: const Text('Ещё раз')),
                      ],
                    ]),
                  ),
                )
              : ListView(padding: const EdgeInsets.fromLTRB(16, 8, 16, 40), children: [
                  if (info != null)
                    Text(
                        'Пиров: ${info.numPeers}, сидов: ${info.numSeeds}'
                        '${info.downloadRate > 0 ? ', скорость ${formatBytes(info.downloadRate)}/с' : ''}'
                        '${job != null ? ', скачано ${(info.progress * 100).round()}%' : ''}',
                        style: const TextStyle(color: AppColors.secondary, fontSize: 13)),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: AppColors.accent, minimumSize: const Size.fromHeight(46)),
                    onPressed: videos.isEmpty || (job != null && videos.every((f) => job.files.contains(f.index)))
                        ? null
                        : () => t.download(r, {for (final f in videos) f.index}),
                    icon: const Icon(CupertinoIcons.arrow_down_to_line),
                    label: Text(job != null && videos.every((f) => job.files.contains(f.index))
                        ? 'Скачивается целиком'
                        : 'Скачать всё (${formatBytes(videos.fold<int>(0, (s, f) => s + f.size))})'),
                  ),
                  const SizedBox(height: 8),
                  for (final f in list)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(_name(f), maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                          '${formatBytes(f.size)}${f.path.contains('/') ? '  ·  ${f.path.substring(0, f.path.lastIndexOf('/'))}' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
                      onTap: Torrents.isVideo(f.path) ? () => _watch(f) : null,
                      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                        if (Torrents.isVideo(f.path))
                          IconButton(tooltip: 'Смотреть', icon: const Icon(CupertinoIcons.play_fill), onPressed: () => _watch(f)),
                        job != null && job.files.contains(f.index)
                            ? Padding(
                                padding: const EdgeInsets.all(12),
                                child: Icon(
                                    t.localFile(r.hash, f) != null
                                        ? CupertinoIcons.checkmark_circle_fill
                                        : CupertinoIcons.arrow_down_circle,
                                    color: Colors.greenAccent,
                                    size: 20),
                              )
                            : IconButton(
                                tooltip: 'Скачать',
                                icon: const Icon(CupertinoIcons.arrow_down_to_line),
                                onPressed: () => t.download(r, {f.index})),
                      ]),
                    ),
                  if (videos.isNotEmpty && videos.length < all.length)
                    TextButton(
                      onPressed: () => setState(() => showAll = !showAll),
                      child: Text(showAll ? 'Только видео' : 'Все файлы раздачи (${all.length})'),
                    ),
                ]),
        );
      },
    );
  }
}

/// Plays one file of a release: from disk when it's downloaded, else through the engine's local
/// address while it downloads. Audio tracks (dubs inside MKV) are in the player's menu.
class TorrentPlayerScreen extends StatefulWidget {
  const TorrentPlayerScreen({super.key, required this.title, required this.hash, required this.file, this.local});
  final String title, hash;
  final FileInfo file;
  final String? local;

  @override
  State<TorrentPlayerScreen> createState() => _TorrentPlayerScreenState();
}

class _TorrentPlayerScreenState extends State<TorrentPlayerScreen> {
  late final player = Player();
  late final controller = VideoController(player);
  StreamInfo? stream;
  Timer? ticker;
  String status = '';

  @override
  void initState() {
    super.initState();
    final local = widget.local;
    if (local != null) {
      player.open(Media(local));
    } else {
      final s = Torrents.shared.watch(widget.hash, widget.file.index);
      stream = s;
      player.open(Media(s.url));
      ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        final i = Torrents.shared.streamInfo(s.id);
        if (i == null || !mounted) return;
        setState(() => status = i.streamState == StreamState.ready
            ? '${formatBytes(i.downloadRate)}/с, пиров ${i.activePeers}'
            : 'Загрузка: ${formatBytes(i.downloadRate)}/с, пиров ${i.activePeers}');
      });
    }
    player.stream.error.listen((e) => Diag.log('torrent', 'player-error', {'error': e}));
  }

  @override
  void dispose() {
    ticker?.cancel();
    final s = stream;
    if (s != null) Torrents.shared.stopWatching(s);
    player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        title: Text(widget.title, maxLines: 1, overflow: TextOverflow.ellipsis),
        bottom: status.isEmpty
            ? null
            : PreferredSize(
                preferredSize: const Size.fromHeight(20),
                child: Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(status, style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
                ),
              ),
      ),
      body: Video(controller: controller, controls: AdaptiveVideoControls),
    );
  }
}
