import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/library.dart';
import '../core/models.dart';
import '../core/posters.dart';
import '../core/site.dart';
import 'library_screen.dart';
import 'widgets.dart';

class _Row {
  _Row(this.title, this.path);
  final String title, path;
  List<MediaItem> items = [];
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<MediaItem> carousel = [];
  List<MediaItem> latest = [];
  final rows = [
    _Row('Популярные фильмы', '/collections/35-populjarnye-filmy/'),
    _Row('Популярные сериалы', '/collections/2-populjarnye-serialy/'),
    _Row('Новые сериалы', '/serialy/'),
    _Row('Мультфильмы', '/multfilmy/'),
    _Row('Аниме', '/anime/'),
  ];
  bool loading = false;
  Object? error;
  /// Tries again by itself while something on the screen stayed empty (no internet yet, a VPN
  /// switched on a moment later, a slow check): a TV remote has no pull to refresh.
  Timer? _again;
  int _tries = 0;

  @override
  void initState() {
    super.initState();
    _restore();
    _load();
  }

  @override
  void dispose() {
    _again?.cancel();
    super.dispose();
  }

  void _restore() {
    final j = DiskStore.load('home_flutter');
    if (j is! Map) return;
    List<MediaItem> list(Object? v) =>
        v is List ? v.whereType<Map>().map((m) => MediaItem.fromJson(m.cast<String, dynamic>())).toList() : [];
    carousel = list(j['carousel']);
    latest = list(j['latest']);
    for (final r in rows) {
      r.items = list((j['rows'] as Map?)?[r.path]);
    }
  }

  Future<void> _load({bool force = false, bool quiet = false}) async {
    if (loading) return;
    _again?.cancel();
    setState(() {
      loading = true;
      error = null;
    });
    final maxAge = force ? Duration.zero : const Duration(minutes: 15);
    var empty = false;
    await Future.wait([
      () async {
        try {
          final p = await SiteClient.shared.page('${SiteClient.base}/', maxAge: maxAge, quiet: quiet);
          if (!mounted) return;
          setState(() {
            // Came empty: what is shown stays, and it is loaded again soon.
            if (p.carousel.isNotEmpty) carousel = p.carousel;
            if (p.cards.isNotEmpty) latest = p.cards;
            empty |= p.cards.isEmpty;
          });
        } catch (e) {
          if (latest.isEmpty && mounted) setState(() => error = e);
        }
      }(),
      for (final r in rows)
        () async {
          try {
            final p = await SiteClient.shared.page('${SiteClient.base}${r.path}', maxAge: maxAge, quiet: quiet);
            empty |= p.cards.isEmpty;
            if (mounted && p.cards.isNotEmpty) setState(() => r.items = p.cards);
          } catch (_) {}
        }(),
    ]);
    if (!mounted) return;
    setState(() => loading = false);
    if (empty || latest.isEmpty || rows.any((r) => r.items.isEmpty)) {
      // 5, 10, 20, 40 s, then every minute; quiet, so no "not a robot" window pops up each time.
      final wait = Duration(seconds: _tries < 4 ? 5 << _tries : 60);
      _tries++;
      _again = Timer(wait, () {
        if (mounted) _load(force: true, quiet: true);
      });
    } else {
      _tries = 0;
    }
    DiskStore.save('home_flutter', {
      'carousel': carousel.map((e) => e.toJson()).toList(),
      'latest': latest.map((e) => e.toJson()).toList(),
      'rows': {for (final r in rows) r.path: r.items.map((e) => e.toJson()).toList()},
    });
    // The site lists only small covers; the big pictures at the top get the sharp ones from their
    // title pages, in the background once the screen is loaded.
    unawaited(Future.delayed(const Duration(seconds: 2),
        () => Posters.fetch(carousel, (url) => SiteClient.shared.detail(url, quiet: true))));
  }

  void _openCategory(String title, String path) {
    Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => SectionScreen(title: title, path: path),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: RefreshIndicator(
        onRefresh: () => _load(force: true),
        child: ListView(padding: const EdgeInsets.only(bottom: 30), children: [
          if (carousel.isNotEmpty)
            HeroPager(items: carousel)
          else if (loading)
            Shimmer(width: double.infinity, height: MediaQuery.paddingOf(context).top + 440, radius: 0)
          else
            SizedBox(height: MediaQuery.paddingOf(context).top + 12),
          if (error != null && latest.isEmpty)
            SizedBox(height: 260, child: ErrorView(error!, onRetry: () => _load(force: true))),
          ListenableBuilder(
            listenable: WatchHistory.shared,
            builder: (context, _) {
              final h = WatchHistory.shared.entries;
              if (h.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 24),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SectionHeader('Продолжить просмотр',
                      onAll: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const HistoryScreen()))),
                  SizedBox(
                    height: 150,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      itemCount: h.length.clamp(0, 15),
                      separatorBuilder: (_, _) => const SizedBox(width: 12),
                      itemBuilder: (c, i) => ContinueCard(entry: h[i]),
                    ),
                  ),
                ]),
              );
            },
          ),
          const SizedBox(height: 24),
          const SectionHeader('Новинки на сайте'),
          PosterRow(items: latest, loading: loading),
          for (final r in rows) ...[
            const SizedBox(height: 24),
            SectionHeader(r.title, onAll: () => _openCategory(r.title, r.path)),
            PosterRow(items: r.items, loading: loading),
          ],
        ]),
      ),
    );
  }
}

class HeroPager extends StatefulWidget {
  const HeroPager({super.key, required this.items});
  final List<MediaItem> items;

  @override
  State<HeroPager> createState() => _HeroPagerState();
}

class _HeroPagerState extends State<HeroPager> {
  final controller = PageController();
  int index = 0;
  Timer? timer;

  /// The remote is on the "Смотреть" button: the pages stay put (turning took the button away and
  /// the remote lost its place), the arrows turn them.
  bool held = false;

  void turn(int by) {
    if (!controller.hasClients || widget.items.isEmpty) return;
    controller.animateToPage((index + by) % widget.items.length, duration: const Duration(milliseconds: 350), curve: Curves.easeInOut);
  }

  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 6), (_) {
      if (held || !controller.hasClients || widget.items.isEmpty) return;
      controller.animateToPage((index + 1) % widget.items.length,
          duration: const Duration(milliseconds: 500), curve: Curves.easeInOut);
    });
  }

  @override
  void dispose() {
    timer?.cancel();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final top = MediaQuery.paddingOf(context).top;
    final wide = MediaQuery.sizeOf(context).width > 700;
    return SizedBox(
      height: top + (wide ? 420 : 480),
      child: Stack(children: [
        PageView.builder(
          controller: controller,
          itemCount: widget.items.length,
          onPageChanged: (i) => setState(() => index = i),
          itemBuilder: (c, i) {
            final item = widget.items[i];
            // Only the page on screen takes the focus, not its neighbours at the edges.
            return ExcludeFocus(
              excluding: i != index,
              child: GestureDetector(
              onTap: () => openMedia(context, item),
              child: Stack(fit: StackFit.expand, children: [
                NetImage(item.poster, fallback: item.thumb, fit: BoxFit.cover),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x59000000), Colors.transparent, Color(0xD90D0D0F), AppColors.bg],
                      stops: [0, 0.35, 0.8, 1],
                    ),
                  ),
                ),
                Positioned(
                  left: 20,
                  right: 20,
                  bottom: 36,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w900, height: 1.1)),
                    if (item.year.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Text(item.year, style: const TextStyle(color: AppColors.secondary, fontSize: 15)),
                    ],
                    const SizedBox(height: 14),
                    Focus(
                      canRequestFocus: false,
                      skipTraversal: true,
                      onFocusChange: (f) => held = f,
                      onKeyEvent: (_, e) {
                        if (e is KeyUpEvent) return KeyEventResult.ignored;
                        final by = switch (e.logicalKey) {
                          LogicalKeyboardKey.arrowLeft => -1,
                          LogicalKeyboardKey.arrowRight => 1,
                          _ => 0,
                        };
                        if (by == 0) return KeyEventResult.ignored;
                        turn(by + widget.items.length);
                        return KeyEventResult.handled;
                      },
                      child: FilledButton.icon(
                        onPressed: () => openMedia(context, item),
                        style: FilledButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: Colors.black,
                          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 12),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                        icon: const Icon(CupertinoIcons.play_fill),
                        label: const Text('Смотреть', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                      ),
                    ),
                  ]),
                ),
              ]),
              ),
            );
          },
        ),
        Positioned(
          bottom: 12,
          left: 0,
          right: 0,
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var i = 0; i < widget.items.length && i < 12; i++)
              AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                margin: const EdgeInsets.symmetric(horizontal: 3),
                width: i == index ? 16 : 6,
                height: 6,
                decoration: BoxDecoration(
                  color: i == index ? Colors.white : Colors.white38,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
          ]),
        ),
      ]),
    );
  }
}

class ContinueCard extends StatelessWidget {
  const ContinueCard({super.key, required this.entry});
  final WatchEntry entry;

  @override
  Widget build(BuildContext context) {
    final left = (entry.duration - entry.position).clamp(0, double.infinity).toDouble();
    void forget() => forgetTitle(context, entry);
    return GestureDetector(
      onSecondaryTap: forget,
      child: TapCard(
      onTap: () => openMedia(context, entry.media),
      onLongPress: forget,
      builder: (context, focused) => SizedBox(
        width: 220,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            foregroundDecoration: focused ? focusFrame(10) : null,
            child: ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: SizedBox(
              height: 110,
              width: 220,
              child: Stack(fit: StackFit.expand, children: [
                NetImage(
                  // The episode's own picture, else the title's cover (history saved before 2.9.12 may
                  // hold a "data:" placeholder as the episode's picture).
                  [entry.episode.poster, entry.media.poster, entry.media.thumb].firstWhere(NetImage.usable, orElse: () => '') ?? '',
                  fallback: NetImage.usable(entry.media.poster) ? entry.media.poster : entry.media.thumb,
                ),
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                        begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Color(0xCC000000)]),
                  ),
                ),
                const Center(child: Icon(CupertinoIcons.play_circle_fill, size: 40, color: Colors.white70)),
                Positioned(
                  left: 8,
                  bottom: 10,
                  right: 8,
                  child: Text(entry.episode.isMovie ? 'осталось ${formatMinutes(left)}' : '${entry.episode.shortLabel} · ${formatMinutes(left)}',
                      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: LinearProgressIndicator(value: entry.progress, minHeight: 3, color: AppColors.accent, backgroundColor: Colors.white24),
                ),
                // With a remote it is the menu key or a long OK.
                if (!Orientation2.tv)
                  Positioned(
                    right: 0,
                    top: 0,
                    child: Semantics(
                      button: true,
                      label: 'Убрать из истории',
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: forget,
                        child: const Padding(
                          padding: EdgeInsets.all(8),
                          child: CircleAvatar(radius: 12, backgroundColor: Color(0x99000000), child: Icon(CupertinoIcons.xmark, size: 12, color: Colors.white)),
                        ),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
          ),
          const SizedBox(height: 6),
          Text(entry.media.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
        ]),
      ),
      ),
    );
  }
}
