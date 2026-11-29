import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/site.dart';
import '../core/store.dart';
import '../core/streams.dart';
import 'player.dart';
import 'web_player.dart';
import 'widgets.dart';

class DetailScreen extends StatefulWidget {
  const DetailScreen({super.key, required this.item});
  final MediaItem item;

  @override
  State<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends State<DetailScreen> {
  MediaDetail? detail;
  StreamContent? content;
  Object? error;
  Object? streamError;
  bool loadingStreams = false;
  int season = 0;

  MediaItem get media {
    final d = detail;
    if (d == null) return widget.item;
    return MediaItem(
      url: widget.item.url,
      title: d.title.isNotEmpty ? d.title : widget.item.title,
      year: d.year.isNotEmpty ? d.year : widget.item.year,
      poster: d.poster.isNotEmpty ? d.poster : widget.item.poster,
      thumb: widget.item.thumb,
      info: widget.item.info,
      genre: d.genre,
      kp: d.kp,
      summary: d.summary,
    );
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      error = null;
      detail = null;
    });
    try {
      final d = await SiteClient.shared.detail(widget.item.url);
      if (!mounted) return;
      setState(() => detail = d);
      _loadStreams(d);
    } catch (e) {
      if (mounted) setState(() => error = e);
    }
  }

  Future<void> _loadStreams(MediaDetail d) async {
    setState(() {
      loadingStreams = true;
      streamError = null;
    });
    try {
      final c = await StreamResolver.load(d);
      if (!mounted) return;
      setState(() {
        content = c;
        season = 0;
        // Open on the season the user was watching.
        for (var i = 0; i < c.seasons.length; i++) {
          if (c.seasons[i].episodes.any((e) => WatchStore.shared.position(widget.item.url, e) != null)) season = i;
        }
      });
    } catch (e) {
      if (mounted) setState(() => streamError = e);
    }
    if (mounted) setState(() => loadingStreams = false);
  }

  void _play(Episode e) {
    final all = content!.episodes;
    Navigator.of(context, rootNavigator: true).push(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => PlayerScreen(media: media, episodes: all, start: all.indexOf(e)),
    ));
  }

  Episode? get _resumeEpisode {
    final c = content;
    if (c == null) return null;
    if (c.movie != null) return c.movie;
    final eps = c.episodes;
    for (final e in eps.reversed) {
      if (WatchStore.shared.position(widget.item.url, e) != null) return e;
      if (WatchStore.shared.watched(widget.item.url, e)) {
        final i = eps.indexOf(e);
        return i + 1 < eps.length ? eps[i + 1] : e;
      }
    }
    return eps.firstOrNull;
  }

  @override
  Widget build(BuildContext context) {
    final d = detail;
    return Scaffold(
      appBar: AppBar(title: Text(media.title)),
      body: error != null
          ? ErrorView(error!, onRetry: _load)
          : ListenableBuilder(
              listenable: WatchStore.shared,
              builder: (context, _) => ListView(padding: const EdgeInsets.all(16), children: [
                LayoutBuilder(builder: (context, box) {
                  final poster = SizedBox(
                    width: box.maxWidth > 600 ? 220 : 140,
                    child: AspectRatio(
                      aspectRatio: 2 / 3,
                      child: ClipRRect(borderRadius: BorderRadius.circular(12), child: NetImage(media.poster, fallback: media.thumb)),
                    ),
                  );
                  return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    poster,
                    const SizedBox(width: 16),
                    Expanded(child: _info(d)),
                  ]);
                }),
                const SizedBox(height: 16),
                _actions(d),
                if (d != null && d.summary.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Text(d.summary, style: const TextStyle(height: 1.4)),
                ],
                if (content != null && content!.seasons.isNotEmpty) ..._episodes(),
              ]),
            ),
    );
  }

  Widget _info(MediaDetail? d) {
    if (d == null) return const Padding(padding: EdgeInsets.only(top: 40), child: Center(child: CircularProgressIndicator()));
    Widget line(String k, String v) => v.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text.rich(TextSpan(children: [
              TextSpan(text: '$k: ', style: const TextStyle(color: AppColors.secondary)),
              TextSpan(text: v),
            ]), maxLines: 3, overflow: TextOverflow.ellipsis),
          );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(media.title, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
      const SizedBox(height: 6),
      Wrap(spacing: 10, children: [
        if (d.year.isNotEmpty) Text(d.year),
        if (d.kp.isNotEmpty) Text('КП ${d.kp}', style: const TextStyle(color: Colors.amber)),
        if (d.imdb.isNotEmpty) Text('IMDb ${d.imdb}', style: const TextStyle(color: Colors.amber)),
      ]),
      const SizedBox(height: 8),
      line('Жанр', d.genre),
      line('Страна', d.country),
      line('Режиссёр', d.director),
      line('Качество', d.quality),
      line('В ролях', d.actors),
    ]);
  }

  Widget _actions(MediaDetail? d) {
    final resume = _resumeEpisode;
    final pos = resume == null ? null : WatchStore.shared.position(widget.item.url, resume);
    final label = loadingStreams
        ? 'Ищу видео…'
        : resume == null
            ? 'Нет видео'
            : pos != null
                ? 'Продолжить ${resume.isMovie ? '' : '${resume.shortLabel} '}с ${formatTime(pos)}'
                : resume.isMovie
                    ? 'Смотреть'
                    : 'Смотреть ${resume.shortLabel}';
    final web = d == null
        ? <PlayerTab>[]
        : d.players.where((p) => p.source != 'collapse' && p.source != 'kinoton').toList();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: FilledButton.icon(
            style: FilledButton.styleFrom(
                backgroundColor: AppColors.accent, padding: const EdgeInsets.symmetric(vertical: 16)),
            onPressed: resume == null ? null : () => _play(resume),
            icon: loadingStreams
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.play_arrow),
            label: Text(label, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
          ),
        ),
        if (web.isNotEmpty && WebPlayerScreen.supported) ...[
          const SizedBox(width: 8),
          PopupMenuButton<PlayerTab>(
            tooltip: 'Другие плееры',
            icon: const Icon(Icons.more_horiz),
            itemBuilder: (_) => [
              for (final p in web)
                PopupMenuItem(value: p, child: Text(p.source == 'trailer' ? 'Трейлер' : 'Плеер ${p.name}')),
            ],
            onSelected: (p) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => WebPlayerScreen(tab: p))),
          ),
        ],
      ]),
      if (streamError != null && content == null) ...[
        const SizedBox(height: 8),
        Text('$streamError${web.isNotEmpty ? '. Можно открыть другой плеер через «…»' : ''}',
            style: const TextStyle(color: AppColors.secondary, fontSize: 13)),
        TextButton(onPressed: () => _loadStreams(d!), child: const Text('Искать ещё раз')),
      ],
    ]);
  }

  List<Widget> _episodes() {
    final seasons = content!.seasons;
    final s = seasons[season.clamp(0, seasons.length - 1)];
    return [
      const SizedBox(height: 20),
      if (seasons.length > 1)
        SizedBox(
          height: 40,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (var i = 0; i < seasons.length; i++)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text('${seasons[i].number} сезон'),
                  selected: i == season,
                  onSelected: (_) => setState(() => season = i),
                ),
              ),
          ]),
        ),
      const SizedBox(height: 8),
      for (final e in s.episodes)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(
            WatchStore.shared.watched(widget.item.url, e) ? Icons.check_circle : Icons.play_circle_outline,
            color: WatchStore.shared.watched(widget.item.url, e) ? Colors.green : AppColors.secondary,
          ),
          title: Text('${e.number} серия'),
          subtitle: Text([
            if (e.duration > 0) formatTime(e.duration),
            if (WatchStore.shared.position(widget.item.url, e) case final p?) 'остановился на ${formatTime(p)}',
            e.sources.map((s) => s.provider.title).join(', '),
          ].join(' · '), style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
          onTap: () => _play(e),
        ),
    ];
  }
}
