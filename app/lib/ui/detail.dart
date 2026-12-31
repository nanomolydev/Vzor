import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../core/aninet.dart';
import '../core/downloads.dart';
import '../core/torrents.dart';
import '../core/library.dart';
import '../core/models.dart';
import '../core/pictures.dart';
import '../core/settings.dart';
import '../core/site.dart';
import '../core/detail_cache.dart';
import '../core/streams.dart';
import '../core/soundtrack.dart';
import 'age_gate.dart';
import 'comments.dart';
import 'pictures_strip.dart';
import 'player.dart';
import 'player_host.dart';
import 'soundtrack_ui.dart';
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
  Soundtrack? ost;
  bool _ostAsked = false;

  void _loadOst(MediaDetail d) {
    if (_ostAsked) return;
    _ostAsked = true;
    Soundtrack.find(url, d.title.isEmpty ? widget.item.title : d.title, d.year).then((o) {
      if (mounted && o != null) setState(() => ost = o);
    });
  }

  late Pictures? pictures = Pictures.known(url);
  bool _picturesAsked = false;

  void _loadPictures(MediaDetail d) {
    if (_picturesAsked || pictures != null) return;
    _picturesAsked = true;
    Pictures.find(url, d).then((p) {
      if (mounted) setState(() => pictures = p);
    });
  }

  StreamContent? content;
  Object? error;
  Object? streamError;
  bool loadingStreams = false;
  int season = 0;
  /// On a TV the remote starts on the play button, once it can be pressed.
  final _playFocus = FocusNode(debugLabel: 'play');
  bool _playFocused = false;

  @override
  void dispose() {
    _playFocus.dispose();
    super.dispose();
  }

  String get url => widget.item.url;

  MediaItem get media {
    final d = detail;
    final i = widget.item;
    if (d == null) return i;
    return MediaItem(
      url: i.url,
      title: d.title.isNotEmpty ? d.title : i.title,
      year: d.year.isNotEmpty ? d.year : i.year,
      poster: d.poster.isNotEmpty ? d.poster : i.poster,
      thumb: i.thumb,
      info: i.info,
      genre: d.genre.isNotEmpty ? d.genre : i.genre,
      kp: d.kp.isNotEmpty ? d.kp : i.kp,
      summary: d.summary,
    );
  }

  @override
  void initState() {
    super.initState();
    _load();
    // TORRENT: the engine warms up its DHT while the page is looked at (peers come 20-45 s after
    // a cold start), so a release answers sooner when picked.
    // After the page has come in: creating the engine holds the app for a moment, and opening a
    // title stuttered.
    if (Torrents.supported) {
      Future.delayed(const Duration(milliseconds: 1500), () {
        if (mounted) Torrents.shared.start();
      });
    }
  }

  Future<void> _load() async {
    // A title opened before shows its saved page at once (and looks for video with its players)
    // while the fresh page loads; the fresh one replaces it, and the video search runs again only
    // when the players changed or the first search failed.
    final saved = detail ?? DetailCache.get(url);
    setState(() {
      error = null;
      detail = saved;
    });
    if (saved != null && content == null && !loadingStreams) _loadStreams(saved);
    if (saved != null) {
      _loadOst(saved);
      _loadPictures(saved);
    }
    try {
      final d = await SiteClient.shared.detail(url, urgent: true);
      if (!mounted) return;
      final same = saved != null && _playersKey(saved) == _playersKey(d);
      setState(() => detail = d);
      if (!same || (streamError != null && !loadingStreams)) _loadStreams(d);
      _loadOst(d);
      _loadPictures(d);
    } catch (e) {
      if (mounted && saved == null) setState(() => error = e);
    }
  }

  static String _playersKey(MediaDetail d) => [for (final p in d.players) '${p.source} ${p.url}'].join('\n');

  int _streamsRun = 0;

  Future<void> _loadStreams(MediaDetail d) async {
    final run = ++_streamsRun;
    setState(() {
      loadingStreams = true;
      streamError = null;
    });
    try {
      final c = await StreamResolver.load(d, film: !media.isSeries && !d.year.contains('сезон') && !url.contains('serial'));
      if (!mounted || run != _streamsRun) return;
      setState(() {
        content = c;
        final resume = _resumeEpisode;
        if (resume != null) {
          final i = c.seasons.indexWhere((s) => s.number == resume.season);
          if (i >= 0) season = i;
        }
      });
      Library.shared.refresh(media, totalEpisodes: c.movie != null ? null : c.episodes.length);
      AninetImport.settle(media, c);
      // TORRENT: the releases of the season to be watched found and their file lists taken now,
      // so pressing play skips that wait (see TorrentAuto.warm).
      final resume = _resumeEpisode;
      if (resume != null) TorrentAuto.warm(media, resume.season);
    } catch (e) {
      if (mounted && run == _streamsRun) setState(() => streamError = e);
    }
    if (mounted && run == _streamsRun) setState(() => loadingStreams = false);
  }

  /// The page's age mark (0: none or not loaded yet).
  int get _ageMark => detail?.age ?? 0;

  Future<void> _play(Episode e, {int? picked, String? torrentDub}) async {
    if (!await ageCheck(context, _ageMark) || !mounted) return;
    final all = content!.episodes;
    PlayerHost.open(PlayerScreen(media: media, episodes: all, start: all.indexOf(e), picked: picked, torrentDub: torrentDub));
  }

  Future<void> _download({Episode? initial}) async {
    if (!await ageCheck(context, _ageMark) || !mounted || content == null) return;
    showDownloadSheet(context, media, content!, initial: initial);
  }

  /// The player, voice and quality chosen before the video loads.
  void _playWith(Episode e) => showDownloadSheet(context, media, content!, initial: e, watch: (height, torrentDub) => _play(e, picked: height, torrentDub: torrentDub));

  Episode? get _resumeEpisode {
    final c = content;
    if (c == null) return null;
    if (c.movie != null) return c.movie;
    final eps = c.episodes;
    final last = WatchHistory.shared.entry(url);
    if (last != null) {
      final i = eps.indexWhere((e) => e.id == last.episode.id);
      if (i >= 0) {
        final watched = WatchHistory.shared.watched(url, eps[i].id);
        return watched && i + 1 < eps.length ? eps[i + 1] : eps[i];
      }
    }
    return eps.firstOrNull;
  }

  @override
  Widget build(BuildContext context) {
    final d = detail;
    final top = MediaQuery.paddingOf(context).top;
    if (error != null) {
      return Scaffold(appBar: AppBar(title: Text(widget.item.title)), body: ErrorView(error!, onRetry: _load));
    }
    return Scaffold(
      body: ListenableBuilder(
        listenable: Listenable.merge([WatchHistory.shared, Library.shared, DownloadCenter.shared]),
        builder: (context, _) => CustomScrollView(slivers: [
          SliverAppBar(
            pinned: true,
            // Taller in a big window: a wide picture was cut to a strip there.
            expandedHeight: top + max(360, min(MediaQuery.sizeOf(context).width * 9 / 16, MediaQuery.sizeOf(context).height * .55)),
            backgroundColor: AppColors.bg,
            leading: Padding(
              padding: const EdgeInsets.all(6),
              child: CircleAvatar(
                backgroundColor: Colors.black45,
                // Not for the remote on a TV: it has its own Back, and this button, pinned at the top,
                // took every Up after the page was scrolled ("Смотреть" out of reach, 20.12).
                child: ExcludeFocus(
                  excluding: Orientation2.tv,
                  child: IconButton(icon: const Icon(CupertinoIcons.chevron_back, size: 20), onPressed: () => Navigator.maybePop(context)),
                ),
              ),
            ),
            flexibleSpace: FlexibleSpaceBar(
              background: Stack(fit: StackFit.expand, children: [
                NetImage(pictures?.wide ?? media.poster, fallback: media.poster.isEmpty ? media.thumb : media.poster),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x66000000), Colors.transparent, Color(0xE60D0D0F), AppColors.bg],
                      stops: [0, 0.3, 0.85, 1],
                    ),
                  ),
                ),
                Positioned(left: 16, right: 16, bottom: 12, child: _titleBlock(d)),
              ]),
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
            sliver: SliverList.list(children: [
              _actions(d),
              const SizedBox(height: 10),
              _statusMenu(),
              const SizedBox(height: 12),
              _mine(),
              if (d != null && d.summary.isNotEmpty) ...[
                const SizedBox(height: 18),
                Text(d.summary, style: const TextStyle(height: 1.45, color: Color(0xDDFFFFFF))),
              ],
              if (d != null) ...[const SizedBox(height: 14), _facts(d)],
              if (ost != null) ...[const SizedBox(height: 14), SoundtrackRow(ost!)],
              if (d == null) ...[const SizedBox(height: 18), _waiting()],
              if (content != null && content!.seasons.isNotEmpty) ..._episodes(),
              if (d != null && d.related.isNotEmpty) ...[
                const SizedBox(height: 26),
                const Text('Похожее', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                const SizedBox(height: 10),
              ],
            ]),
          ),
          if (d != null && d.related.isNotEmpty)
            SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.only(bottom: 24), child: _related(d))),
          if (pictures != null && pictures!.shots.isNotEmpty)
            SliverToBoxAdapter(child: Padding(padding: const EdgeInsets.only(bottom: 24), child: PicturesStrip(pictures!.shots))),
          SliverToBoxAdapter(
            child: Padding(padding: const EdgeInsets.fromLTRB(16, 8, 16, 48), child: CommentsSection(url: url)),
          ),
        ]),
      ),
    );
  }

  /// Grey lines where the description goes while the title's page loads the first time.
  Widget _waiting() {
    Widget bar(double w) => FractionallySizedBox(
          widthFactor: w,
          alignment: Alignment.centerLeft,
          child: Container(
            height: 14,
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(7)),
          ),
        );
    return Column(children: [bar(1), bar(.95), bar(.9), bar(.6)]);
  }

  Widget _related(MediaDetail d) => SizedBox(
        height: 230,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: d.related.length,
          separatorBuilder: (_, _) => const SizedBox(width: 12),
          itemBuilder: (c, i) => SizedBox(width: 110, child: PosterCard(d.related[i])),
        ),
      );

  Widget _titleBlock(MediaDetail? d) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(media.title, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w900, height: 1.1)),
      const SizedBox(height: 8),
      Wrap(spacing: 10, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        if (media.year.isNotEmpty) Text(media.year, style: const TextStyle(color: AppColors.secondary)),
        if (d != null && d.age > 0) AgeMark(d.age),
        if (media.kp.isNotEmpty) Text('КП ${media.kp}', style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.w600)),
        if (d != null && d.imdb.isNotEmpty)
          Text('IMDb ${d.imdb}', style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.w600)),
        if (d != null && d.quality.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(border: Border.all(color: Colors.white54), borderRadius: BorderRadius.circular(4)),
            child: Text(d.quality, style: const TextStyle(fontSize: 11)),
          ),
      ]),
      if (media.genre.isNotEmpty) ...[
        const SizedBox(height: 4),
        Text(media.genre, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppColors.secondary, fontSize: 13)),
      ],
    ]);
  }

  Widget _facts(MediaDetail d) {
    Widget line(String k, String v) => v.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text.rich(
              TextSpan(children: [
                TextSpan(text: '$k: ', style: const TextStyle(color: AppColors.secondary)),
                TextSpan(text: v),
              ]),
              style: const TextStyle(fontSize: 13),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          );
    // Names with their own page open everything with that person.
    Widget people(String k, String plain, List<Person> list) {
      if (list.isEmpty) return line(k, plain);
      final shown = list.take(12).toList();
      return Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, runSpacing: 2, children: [
          Text('$k: ', style: const TextStyle(color: AppColors.secondary, fontSize: 13)),
          for (final (i, p) in shown.indexed)
            InkWell(
              borderRadius: BorderRadius.circular(4),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => SectionScreen(title: p.name, path: p.path),
              )),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Text('${p.name}${i < shown.length - 1 ? ', ' : ''}',
                    style: const TextStyle(fontSize: 13, color: AppColors.accent)),
              ),
            ),
        ]),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      line('Страна', d.country),
      people('Режиссёр', d.director, d.directors),
      people('В ролях', d.actors, d.cast),
    ]);
  }

  static const _remove = 'remove';

  Widget _statusMenu() {
    final s = Library.shared.status(url);
    // "Убрать" is a value of its own: a null pick is taken by PopupMenuButton for a dismissed
    // menu, so removing from the list did nothing.
    return PopupMenuButton<Object>(
      color: AppColors.card,
      itemBuilder: (_) => [
        for (final v in WatchStatus.values)
          PopupMenuItem(
              value: v,
              child: Row(children: [Icon(v.icon, color: v.color, size: 20), const SizedBox(width: 10), Text(v.title)])),
        if (s != null)
          const PopupMenuItem(value: _remove, child: Text('Убрать из списка', style: TextStyle(color: Colors.redAccent))),
      ],
      onSelected: (v) => Library.shared.set(media, v is WatchStatus ? v : null),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 13),
        decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(12)),
        child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Icon(s?.icon ?? CupertinoIcons.plus, color: s?.color ?? Colors.white, size: 20),
          const SizedBox(width: 8),
          Text(s?.title ?? 'Добавить в мой список', style: const TextStyle(fontWeight: FontWeight.w600)),
        ]),
      ),
    );
  }

  /// The viewer's own side of the title: their mark and how many times they watched it whole.
  Widget _mine() {
    final total = content == null
        ? Library.shared.entries[url]?.totalEpisodes ?? (media.isSeries ? 0 : 1)
        : content!.movie != null
            ? 1
            : content!.episodes.length;
    final n = WatchHistory.shared.viewings(url, total);
    return Column(children: [
      StarRating(value: Library.shared.stars(url), onRate: (v) => Library.shared.rate(media, v)),
      if (n > 0) ...[
        const SizedBox(height: 6),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          const Icon(CupertinoIcons.repeat, size: 14, color: AppColors.secondary),
          const SizedBox(width: 6),
          Text(viewingsText(n), style: const TextStyle(color: AppColors.secondary, fontSize: 13)),
        ]),
      ],
    ]);
  }

  Widget _actions(MediaDetail? d) {
    final resume = _resumeEpisode;
    final pos = resume == null ? null : WatchHistory.shared.resume(url, resume.id);
    final label = loadingStreams
        ? 'Ищу видео…'
        : resume == null
            ? (detail == null ? 'Загрузка…' : 'Нет видео')
            : pos != null
                ? 'Продолжить ${resume.isMovie ? '' : '${resume.shortLabel} '}· ${formatTime(pos)}'
                : resume.isMovie
                    ? 'Смотреть'
                    : 'Смотреть ${resume.shortLabel}';
    // ACDN (Alloha) answers "not available in your region" everywhere, so it is not offered.
    final web = d?.players
            .where((p) => p.source != 'collapse' && p.source != 'kinoton' && !'${p.name} ${p.source} ${p.url}'.toLowerCase().contains(RegExp('acdn|alloha')))
            .toList() ??
        <PlayerTab>[];
    final dl = content?.movie == null ? null : DownloadCenter.shared.item(url, content!.movie!.id);
    Widget square(Widget child, VoidCallback? onTap, {String? tooltip}) => Tooltip(
          message: tooltip ?? '',
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(12)),
              child: Center(child: child),
            ),
          ),
        );
    if (Orientation2.tv && resume != null && !_playFocused) {
      _playFocused = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && FocusManager.instance.highlightMode == FocusHighlightMode.traditional) _playFocus.requestFocus();
      });
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Expanded(
          child: SizedBox(
            height: 52,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppColors.accent,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
              ),
              focusNode: _playFocus,
              onPressed: resume == null ? null : () => _play(resume),
              icon: loadingStreams
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(CupertinoIcons.play_fill, size: 26),
              label: Text(label, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            ),
          ),
        ),
        const SizedBox(width: 8),
        square(
          dl == null
              ? const Icon(CupertinoIcons.arrow_down_to_line)
              : dl.state == DownloadState.done
                  ? const Icon(CupertinoIcons.checkmark_circle_fill, color: Colors.greenAccent)
                  : SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(value: dl.total > 0 ? dl.progress : null, strokeWidth: 2.5)),
          content == null ? null : () => _download(),
          tooltip: 'Скачать',
        ),

        if (web.isNotEmpty && WebPlayerScreen.supported) ...[
          const SizedBox(width: 8),
          PopupMenuButton<PlayerTab>(
            tooltip: 'Другие плееры',
            color: AppColors.card,
            itemBuilder: (_) => [
              for (final p in web) PopupMenuItem(value: p, child: Text(p.source == 'trailer' ? 'Трейлер' : 'Плеер ${p.name}')),
            ],
            onSelected: (p) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => WebPlayerScreen(tab: p))),
            child: Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(12)),
              child: const Icon(CupertinoIcons.ellipsis),
            ),
          ),
        ],
      ]),
      if (resume != null && content != null) ...[
        const SizedBox(height: 4),
        TextButton.icon(
          onPressed: () => _playWith(resume),
          icon: const Icon(CupertinoIcons.slider_horizontal_3, size: 18),
          label: const Text('Озвучка и качество'),
        ),
      ],
      if (streamError != null && content == null) ...[
        const SizedBox(height: 8),
        Text('$streamError${web.isNotEmpty ? '. Можно открыть другой плеер через «…»' : ''}',
            style: const TextStyle(color: AppColors.secondary, fontSize: 13)),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(onPressed: () => _loadStreams(d!), child: const Text('Искать ещё раз')),
        ),
      ],
    ]);
  }

  List<Widget> _episodes() {
    final seasons = content!.seasons;
    final s = seasons[season.clamp(0, seasons.length - 1)];
    final allWatched = s.episodes.every((e) => WatchHistory.shared.watched(url, e.id));
    return [
      const SizedBox(height: 24),
      Row(children: [
        const Expanded(child: Text('Серии', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
        TextButton(
          onPressed: () => WatchHistory.shared.setWatched(media, s.episodes, !allWatched),
          child: Text(allWatched ? 'Снять отметки сезона' : 'Отметить сезон'),
        ),
      ]),
      if (seasons.length > 1)
        SizedBox(
          height: 44,
          child: ListView(scrollDirection: Axis.horizontal, children: [
            for (var i = 0; i < seasons.length; i++)
              Padding(
                padding: const EdgeInsets.only(right: 8, top: 4, bottom: 4),
                child: ChoiceChip(
                  label: Text('${seasons[i].number} сезон'),
                  selected: i == season,
                  showCheckmark: false,
                  selectedColor: AppColors.accent,
                  backgroundColor: AppColors.card,
                  side: BorderSide.none,
                  onSelected: (_) => setState(() => season = i),
                ),
              ),
          ]),
        ),
      const SizedBox(height: 10),
      // Tiles: two in a row on a phone, more on a wider window.
      LayoutBuilder(builder: (context, box) {
        const gap = 12.0;
        final cols = (box.maxWidth / 210).floor().clamp(2, 6);
        final w = (box.maxWidth - gap * (cols - 1)) / cols;
        return Wrap(spacing: gap, runSpacing: 14, children: [
          for (final e in s.episodes) SizedBox(width: w, child: _episodeTile(e)),
        ]);
      }),
    ];
  }

  /// Long press on an episode: what you can do with it, in one place.
  void _episodeMenu(Episode e) {
    final p = WatchHistory.shared.of(url, e.id);
    final watched = p?.watched ?? false;
    final dl = DownloadCenter.shared.item(url, e.id);
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.card,
      constraints: const BoxConstraints(maxWidth: 520),
      builder: (c) {
        Widget item(IconData icon, String text, VoidCallback onTap, {Color? color}) => ListTile(
              leading: Icon(icon, color: color ?? Colors.white),
              title: Text(text, style: TextStyle(color: color)),
              onTap: () {
                Navigator.pop(c);
                onTap();
              },
            );
        return SafeArea(
          child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
              child: Text(e.longLabel, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
            ),
            item(CupertinoIcons.play_fill,
                p != null && !watched && p.position > 10 ? 'Продолжить с ${formatTime(p.position)}' : 'Смотреть', () => _play(e)),
            if (p != null && !watched && p.position > 10)
              item(CupertinoIcons.backward_end_fill, 'Смотреть с начала', () {
                WatchHistory.shared.setWatched(media, [e], false);
                _play(e);
              }),
            if (content != null) item(CupertinoIcons.slider_horizontal_3, 'Выбрать озвучку и качество', () => _playWith(e)),
            if (dl == null && content != null)
              item(CupertinoIcons.arrow_down_to_line, 'Скачать', () => _download(initial: e)),
            if (dl != null && dl.state == DownloadState.done)
              item(CupertinoIcons.checkmark_circle_fill, 'Уже скачано', () {}, color: Colors.greenAccent),
            item(watched ? CupertinoIcons.eye_slash : CupertinoIcons.checkmark_circle,
                watched ? 'Снять отметку «просмотрено»' : 'Отметить просмотренной', () {
              WatchHistory.shared.setWatched(media, [e], !watched);
              setState(() {});
            }),
            if (!e.isMovie && content != null)
              item(CupertinoIcons.checkmark_seal, 'Отметить все до этой серии', () {
                final eps = content!.episodes;
                WatchHistory.shared.setWatched(media, eps.sublist(0, eps.indexOf(e) + 1), true);
                setState(() {});
              }),
            const SizedBox(height: 8),
          ])),
        );
      },
    );
  }

  Widget _episodeTile(Episode e) {
    final p = WatchHistory.shared.of(url, e.id);
    final watched = p?.watched ?? false;
    final dl = DownloadCenter.shared.item(url, e.id);
    final started = p != null && !watched && p.position > 10;
    return InkWell(
      onTap: () => _play(e),
      onLongPress: () => _episodeMenu(e),
      onSecondaryTap: () => _episodeMenu(e),
      borderRadius: BorderRadius.circular(10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(10),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(fit: StackFit.expand, children: [
              NetImage(e.poster ?? '', fallback: media.poster),
              if (watched) const ColoredBox(color: Color(0x99000000)),
              Positioned(
                left: 6,
                top: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(color: Colors.black.withValues(alpha: .65), borderRadius: BorderRadius.circular(6)),
                  child: Text(e.number, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                ),
              ),
              if (watched)
                const Center(child: Icon(CupertinoIcons.checkmark_circle_fill, color: Colors.greenAccent, size: 28))
              else
                Center(
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(color: Colors.black.withValues(alpha: .45), shape: BoxShape.circle),
                    child: const Icon(CupertinoIcons.play_fill, size: 18),
                  ),
                ),
              if (dl != null)
                Positioned(
                  right: 6,
                  top: 6,
                  child: dl.state == DownloadState.done
                      ? const Icon(CupertinoIcons.arrow_down_circle_fill, color: Colors.greenAccent, size: 20)
                      : SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(value: dl.total > 0 ? dl.progress : null, strokeWidth: 2)),
                ),
              if (started)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: LinearProgressIndicator(value: p.fraction, minHeight: 3, color: AppColors.accent, backgroundColor: Colors.black54),
                ),
            ]),
          ),
        ),
        const SizedBox(height: 6),
        Text('${e.number} серия',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontWeight: FontWeight.w600, color: watched ? AppColors.secondary : Colors.white)),
        Text(
          started
              ? 'остановился на ${formatTime(p.position)}'
              : watched
                  ? (p!.viewings > 1 ? 'просмотрено ${times(p.viewings)}' : 'просмотрено')
                  : e.duration > 0
                      ? formatMinutes(e.duration)
                      : ' ',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(color: AppColors.secondary, fontSize: 12),
        ),
      ]),
    );
  }
}

/// Choose source, voice, quality and (for series) episodes, then queue the download. With [watch]
/// the same choice for playing [initial]: it is remembered and [watch] opens the player.
void showDownloadSheet(BuildContext context, MediaItem media, StreamContent content,
    {Episode? initial, void Function(int? height, String? torrentDub)? watch}) {
  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: AppColors.card,
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: content.movie != null || watch != null ? 0.5 : 0.85,
      builder: (c, scroll) => _DownloadSheet(media: media, content: content, scroll: scroll, initial: initial, watch: watch),
    ),
  );
}

class _DownloadSheet extends StatefulWidget {
  const _DownloadSheet({required this.media, required this.content, required this.scroll, this.initial, this.watch});
  final void Function(int? height, String? torrentDub)? watch;
  final Episode? initial;
  final MediaItem media;
  final StreamContent content;
  final ScrollController scroll;

  @override
  State<_DownloadSheet> createState() => _DownloadSheetState();
}

class _DownloadSheetState extends State<_DownloadSheet> {
  bool get _watch => widget.watch != null;

  late final providers = {
    for (final e in _watch ? [widget.initial!] : widget.content.episodes)
      for (final s in e.sources)
        if ((s.provider == Provider.collaps && (s.hls != null || s.download != null || s.dubs.isNotEmpty)) ||
            (s.provider == Provider.kinoton && s.dubs.any((d) => d.variants.any((v) => _watch || v.mp4 != null))) ||
            (s.provider == Provider.veon && s.files.isNotEmpty) ||
            (s.provider == Provider.alloha && s.dubs.isNotEmpty) ||
            (s.provider == Provider.torrent && !s.missing))
          s.provider
  }.toList();

  /// Every player, always in this order: one that can't download this title stays, with why.
  static const _all = [Provider.collaps, Provider.alloha, Provider.kinoton, Provider.veon, Provider.torrent];

  String? _why(Provider p) {
    if (providers.contains(p)) return null;
    if (p == Provider.torrent) return 'TORRENT на этом устройстве пока не работает, скоро добавлю.';
    final onSite = widget.content.episodes.any((e) => e.sources.any((s) => s.provider == p && s.embed.isNotEmpty));
    if (_watch && onSite) return '${p.title} сейчас не отдаёт это видео.';
    return onSite ? '${p.title} не даёт скачать это видео.' : 'У этого фильма на сайте нет ${p.title}.';
  }

  /// ACDN tells its qualities only when an episode is asked for; the one picked or the next below.
  static const _acdnHeights = [1080, 720, 480, 360];

  /// CCDN's and VEON's qualities, read from their own lists for the first episode chosen (by its
  /// link; null while they are being asked for).
  final _read = <String, List<int>?>{};

  void _readHeights(EpisodeSource s) {
    final key = s.hls ?? s.files.firstOrNull;
    if (key == null || _read.containsKey(key)) return;
    _read[key] = null;
    final Future<List<int>> asked = s.provider == Provider.veon
        ? VeonClient.probeAll(s.files).then((_) => VeonClient.qualities(s.files))
        : HLS.qualities(s.hls!, s.provider).then((q) => [for (final x in q) x.height]);
    asked.then((h) {
      if (mounted) setState(() => _read[key] = h);
    }, onError: (_) {
      if (mounted) setState(() => _read[key] = const []);
    });
  }

  /// The chosen episodes that [provider] has (all of them while none is chosen).
  List<EpisodeSource> get _sources {
    final all = widget.content.episodes;
    final eps = selected.isEmpty ? all : all.where((e) => selected.contains(e.id));
    return [
      for (final e in eps)
        for (final s in e.sources)
          if (s.provider == provider && !s.placeholder) s
    ];
  }

  static String _voice(String name) => name.split(' · ').first;
  static List<String> _voicesOf(EpisodeSource s) => s.dubs.isEmpty ? [for (final n in s.audioNames) if (n.trim().toLowerCase() != 'delete') n] : [for (final d in s.dubs) d.name];

  /// The voices of the chosen episodes and how many of them have each. They were taken from the
  /// title's first episode: another one's own voice wasn't offered, or a missing one failed later.
  Map<String, int> _voices(List<EpisodeSource> from) {
    final shown = <String, String>{}, count = <String, int>{};
    for (final s in from) {
      final here = <String, String>{};
      for (final n in _voicesOf(s)) {
        // One voice twice in one episode ("WEB-DL" and "TS"): both are offered.
        here[here.containsKey(_voice(n)) ? n : _voice(n)] = n;
      }
      here.forEach((k, n) {
        shown.putIfAbsent(k, () => n);
        count[k] = (count[k] ?? 0) + 1;
      });
    }
    return {for (final k in shown.keys) shown[k]!: count[k]!};
  }
  /// Where the same title downloads as fast as the network goes, unlike from ACDN.
  List<String> get _faster => [
        for (final p in const [Provider.kinoton, Provider.collaps, Provider.torrent]) if (providers.contains(p)) p.title,
      ];

  late Provider? provider = _watch ? _usual : providers.contains(Provider.kinoton) ? Provider.kinoton : providers.firstOrNull;

  /// The player this title would open in.
  Provider? get _usual {
    final want = Settings.shared.choiceFor(widget.media.url)?.provider ?? Settings.shared.provider;
    return providers.contains(want) ? want : _all.where(providers.contains).firstOrNull;
  }

  /// The voice picked; until then the one this title was last watched in, else the first.
  String? voice;
  late int? height = _watch ? Settings.shared.quality : null;

  /// Tapped, not lowered to what this video has: only then is it the quality for other titles too.
  bool heightPicked = false;
  final selected = <String>{};

  /// The qualities torrent releases come in, for the season shown (found when TORRENT is picked).
  List<int>? torrentHeights;
  /// The dubs those releases have (0 in [torrentDub]: any).
  List<String> torrentDubs = const [];
  int torrentDub = 0;
  int? torrentSeason;
  String? torrentError;

  void _findTorrent(int sn) {
    torrentSeason = sn;
    torrentHeights = null;
    torrentDubs = const [];
    torrentDub = 0;
    torrentError = null;
    TorrentAuto.findQualities(widget.media, sn).then((qs) {
      if (!mounted || torrentSeason != sn) return;
      setState(() {
        torrentHeights = qs;
        torrentDubs = TorrentAuto.dubs(widget.media, sn);
        if (height == null || !qs.contains(height)) height = qs.where((h) => h <= 1080).firstOrNull ?? qs.firstOrNull;
      });
    }, onError: (Object e) {
      if (mounted && torrentSeason == sn) setState(() => torrentError = '$e'.replaceAll('Exception: ', ''));
    });
  }
  int season = 0;

  /// One episode in the sheet: a tile with its number, lit when chosen.
  Widget _episodeChip(Episode e) {
    final on = selected.contains(e.id);
    final have = DownloadCenter.shared.item(widget.media.url, e.id) != null;
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => setState(() => on ? selected.remove(e.id) : selected.add(e.id)),
      child: Container(
        width: 56,
        height: 44,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: on ? AppColors.accent : Colors.white10,
          border: Border.all(color: have ? Colors.greenAccent : Colors.transparent, width: 1.5),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Text(e.number, style: const TextStyle(fontWeight: FontWeight.w700)),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    if (widget.content.movie != null) selected.add(widget.content.movie!.id);
    final first = widget.initial;
    if (first != null) {
      selected.add(first.id);
      final i = widget.content.seasons.indexWhere((s) => s.number == first.season);
      if (i >= 0) season = i;
    }
  }

  @override
  Widget build(BuildContext context) {
    final from = provider == Provider.torrent ? const <EpisodeSource>[] : _sources;
    final voices = _voices(from);
    final names = voices.keys.toList();
    final last = Settings.shared.choiceFor(widget.media.url)?.dub;
    final name = names.contains(voice)
        ? voice
        : names.where((n) => n == last).firstOrNull ?? names.where((n) => voice != null && _voice(n) == _voice(voice!)).firstOrNull ?? names.firstOrNull;
    // The first chosen episode that has the voice tells the qualities.
    final s = from.where((s) => name == null || _voicesOf(s).any((n) => _voice(n) == _voice(name))).firstOrNull;
    final d = s?.dubs.where((d) => d.name == name).firstOrNull ??
        s?.dubs.where((d) => name != null && _voice(d.name) == _voice(name)).firstOrNull;
    final reads = s != null && (provider == Provider.veon || provider == Provider.collaps && s.dubs.isEmpty);
    if (reads) _readHeights(s);
    final asking = reads && _read.containsKey(s.hls ?? s.files.firstOrNull) && _read[s.hls ?? s.files.firstOrNull] == null;
    final seasonsAll = widget.content.seasons;
    if (provider == Provider.torrent && providers.contains(Provider.torrent)) {
      final sn = seasonsAll.isEmpty ? 0 : seasonsAll[season.clamp(0, seasonsAll.length - 1)].number;
      if (torrentSeason != sn) _findTorrent(sn);
    }
    final heights = provider == Provider.torrent
        ? (torrentHeights ?? const <int>[])
        : reads
        ? <int>{if (_watch && s.dash != null) 1080, ...?_read[s.hls ?? s.files.firstOrNull]}.toList()
        : provider == Provider.alloha
        ? [if (d?.uhd ?? false) 2160, ..._acdnHeights]
        : provider == Provider.collaps
        ? HdvbClient.heights
        : [for (final v in d?.variants ?? const <StreamVariant>[]) if (_watch || v.mp4 != null) v.height];
    if (heights.isNotEmpty && !asking && !heights.contains(height)) {
      height = heights.where((h) => h <= (height ?? 1080)).firstOrNull ?? heights.last;
    }
    final seasons = widget.content.seasons;
    return ListView(controller: widget.scroll, padding: const EdgeInsets.all(16), children: [
      Text(_watch ? [widget.media.title, if (!widget.initial!.isMovie) widget.initial!.longLabel].join(', ') : 'Скачать «${widget.media.title}»', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
      const SizedBox(height: 14),
      ...[
        Text(_watch ? 'Плеер' : 'Источник', style: const TextStyle(color: AppColors.secondary)),
        const SizedBox(height: 6),
        Wrap(spacing: 8, children: [
          for (final p in _all)
            ChoiceChip(
              label: Text(p.title, style: providers.contains(p) ? null : const TextStyle(color: AppColors.secondary)),
              selected: p == provider,
              showCheckmark: false,
              selectedColor: AppColors.accent,
              onSelected: (_) => setState(() {
                provider = p;
                height = null;
              }),
            ),
        ]),
        if (provider != null && _why(provider!) != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_why(provider!)!, style: const TextStyle(color: Colors.orangeAccent, fontSize: 13)),
          ),
        if (names.length > 1 || names.length == 1 && voices[name]! < from.length) ...[
          const SizedBox(height: 14),
          const Text('Озвучка', style: TextStyle(color: AppColors.secondary)),
          DropdownButton<String>(
            isExpanded: true,
            value: name,
            items: [
              for (final n in names)
                DropdownMenuItem(
                  value: n,
                  child: Text(voices[n]! < from.length ? '$n (${voices[n]} из ${from.length} серий)' : n, overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) => setState(() => voice = v),
          ),
        ],
        if (provider == Provider.torrent && torrentDubs.isNotEmpty) ...[
          const SizedBox(height: 14),
          const Text('Озвучка', style: TextStyle(color: AppColors.secondary)),
          DropdownButton<int>(
            isExpanded: true,
            value: torrentDub.clamp(0, torrentDubs.length),
            items: [
              const DropdownMenuItem(value: 0, child: Text('Любая (где больше раздающих)')),
              for (var i = 0; i < torrentDubs.length; i++) DropdownMenuItem(value: i + 1, child: Text(torrentDubs[i])),
            ],
            onChanged: (v) => setState(() => torrentDub = v ?? 0),
          ),
        ],
        if (heights.isNotEmpty) ...[
          const SizedBox(height: 14),
          const Text('Качество', style: TextStyle(color: AppColors.secondary)),
          const SizedBox(height: 6),
          Wrap(spacing: 8, children: [
            for (final h in heights)
              ChoiceChip(
                label: Text(h >= 2160 ? '4K' : '${h}p'),
                selected: h == height,
                showCheckmark: false,
                selectedColor: AppColors.accent,
                onSelected: (_) => setState(() {
                  height = h;
                  heightPicked = true;
                }),
              ),
          ]),
        ],
        if (asking)
          const Padding(
            padding: EdgeInsets.only(top: 10),
            child: Text('Узнаю, какие есть качества…', style: TextStyle(color: AppColors.secondary, fontSize: 12)),
          ),
        if (!_watch && provider == Provider.collaps && reads && !asking)
          const Padding(
            padding: EdgeInsets.only(top: 10),
            child: Text('1080p CCDN отдаёт только для просмотра, скачать можно до 720p.',
                style: TextStyle(color: AppColors.secondary, fontSize: 12)),
          ),
        if (provider == Provider.torrent && providers.contains(Provider.torrent))
          const Padding(
            padding: EdgeInsets.only(top: 10),
            child: Text('Раздача найдётся сама, в выбранном качестве и с выбранной озвучкой, если такая есть; в файле все её озвучки.',
                style: TextStyle(color: AppColors.secondary, fontSize: 12)),
          ),
        if (provider == Provider.torrent && providers.contains(Provider.torrent) && torrentHeights == null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(torrentError ?? 'Ищу раздачи…', style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
          ),
        if (!_watch && provider == Provider.alloha && providers.contains(Provider.alloha))
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
                'Если у серии нет такого качества, ACDN даст ближайшее ниже. Качает он со скоростью просмотра: фильм на два часа займёт около двух часов.${_faster.isEmpty ? '' : ' Быстрее: ${_faster.join(', ')}.'}',
                style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
          ),
        if (!_watch && seasons.isNotEmpty) ...[
          const SizedBox(height: 16),
          SizedBox(
            height: 40,
            child: ListView(scrollDirection: Axis.horizontal, children: [
              for (var i = 0; i < seasons.length; i++)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text('${seasons[i].number} сезон'),
                    selected: i == season,
                    showCheckmark: false,
                    onSelected: (_) => setState(() => season = i),
                  ),
                ),
            ]),
          ),
          if (seasons.length > 1)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('Все сезоны (${widget.content.episodes.length} серий)'),
              value: widget.content.episodes.every((e) => selected.contains(e.id)),
              onChanged: (v) => setState(() {
                for (final e in widget.content.episodes) {
                  v == true ? selected.add(e.id) : selected.remove(e.id);
                }
              }),
            ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: Text('Весь ${seasons[season].number} сезон (${seasons[season].episodes.length})'),
            value: seasons[season].episodes.every((e) => selected.contains(e.id)),
            onChanged: (v) => setState(() {
              for (final e in seasons[season].episodes) {
                v == true ? selected.add(e.id) : selected.remove(e.id);
              }
            }),
          ),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final e in seasons[season].episodes)
              _episodeChip(e),
          ]),
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Зелёным отмечено то, что уже скачано или скачивается.',
                style: TextStyle(color: AppColors.secondary, fontSize: 12)),
          ),
        ],
        const SizedBox(height: 16),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: AppColors.accent, minimumSize: const Size.fromHeight(50)),
          onPressed: selected.isEmpty || provider == null || _why(provider!) != null
              ? null
              : () {
                  if (_watch) {
                    final torrent = provider == Provider.torrent;
                    final h = heights.isEmpty ? null : height;
                    Settings.shared.setChoice(widget.media.url, provider!, torrent ? null : name);
                    if (h != null && heightPicked) Settings.shared.setQuality(h);
                    Navigator.pop(context);
                    widget.watch!(heightPicked ? h : null, torrent && torrentDub > 0 && torrentDub <= torrentDubs.length ? torrentDubs[torrentDub - 1] : null);
                    return;
                  }
                  final added = DownloadCenter.shared.enqueue(
                    widget.media,
                    widget.content.episodes.where((e) => selected.contains(e.id)).toList(),
                    provider: provider!,
                    dubName: provider == Provider.torrent
                        ? (torrentDub > 0 && torrentDub <= torrentDubs.length ? torrentDubs[torrentDub - 1] : null)
                        : name,
                    height: heights.isEmpty ? null : height,
                  );
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                      content: Text(added == 0
                          ? (selected.length == 1 ? 'Это уже в загрузках' : 'Всё это уже в загрузках')
                          : added < selected.length
                              ? 'Добавлено в загрузки: $added, остальное там уже есть'
                              : 'Добавлено в загрузки: $added')));
                },
          child: Text(_watch ? 'Смотреть' : selected.length > 1 ? 'Скачать ${selected.length} серий' : 'Скачать'),
        ),
      ],
    ]);
  }
}
