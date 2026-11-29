import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/site.dart';
import 'detail.dart';

class AppColors {
  static const bg = Color(0xFF0E0F13);
  static const card = Color(0xFF1A1C22);
  static const accent = Color(0xFFFF5A36);
  static const secondary = Color(0xFF9A9CA5);
}

class NetImage extends StatelessWidget {
  const NetImage(this.url, {super.key, this.fallback = '', this.fit = BoxFit.cover});
  final String url;
  final String fallback;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final u = url.isNotEmpty ? url : fallback;
    if (u.isEmpty) return const ColoredBox(color: AppColors.card);
    return Image.network(
      u,
      fit: fit,
      headers: SiteClient.shared.imageHeaders,
      errorBuilder: (_, _, _) => fallback.isNotEmpty && u != fallback
          ? Image.network(fallback, fit: fit, headers: SiteClient.shared.imageHeaders,
              errorBuilder: (_, _, _) => const ColoredBox(color: AppColors.card))
          : const ColoredBox(color: AppColors.card),
    );
  }
}

void openMedia(BuildContext context, MediaItem m) {
  Navigator.of(context).push(MaterialPageRoute(builder: (_) => DetailScreen(item: m)));
}

class PosterCard extends StatelessWidget {
  const PosterCard(this.item, {super.key, this.subtitle});
  final MediaItem item;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final sub = subtitle ?? [item.year, if (item.kp.isNotEmpty) '★ ${item.kp}'].where((s) => s.isNotEmpty).join(' · ');
    return InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: () => openMedia(context, item),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 2 / 3,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: NetImage(item.poster, fallback: item.thumb),
            ),
          ),
          const SizedBox(height: 6),
          Text(item.title, maxLines: 2, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          if (sub.isNotEmpty)
            Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
        ],
      ),
    );
  }
}

SliverGridDelegate posterGrid(BuildContext context) => const SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 150,
      mainAxisSpacing: 16,
      crossAxisSpacing: 12,
      childAspectRatio: 0.52,
    );

class ErrorView extends StatelessWidget {
  const ErrorView(this.error, {super.key, required this.onRetry});
  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.wifi_off, size: 44, color: AppColors.secondary),
            const SizedBox(height: 12),
            Text('$error', textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton(onPressed: onRetry, child: const Text('Повторить')),
          ]),
        ),
      );
}

/// A paged grid of cards: categories and search share it.
class PagedGrid extends StatefulWidget {
  const PagedGrid({super.key, required this.load, this.header});
  final Future<PageData> Function(int page) load;
  final Widget? header;

  @override
  State<PagedGrid> createState() => _PagedGridState();
}

class _PagedGridState extends State<PagedGrid> {
  final items = <MediaItem>[];
  int page = 0;
  bool more = true;
  bool loading = false;
  Object? error;

  @override
  void initState() {
    super.initState();
    _next();
  }

  Future<void> _next() async {
    if (loading || !more) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final p = await widget.load(page + 1);
      final seen = items.map((e) => e.url).toSet();
      items.addAll(p.cards.where((c) => !seen.contains(c.url)));
      page++;
      more = p.next && p.cards.isNotEmpty;
    } catch (e) {
      error = e;
    }
    if (mounted) setState(() => loading = false);
  }

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty && error != null) return ErrorView(error!, onRetry: _next);
    if (items.isEmpty && !loading) return const Center(child: Text('Ничего не найдено'));
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.pixels > n.metrics.maxScrollExtent - 600) _next();
        return false;
      },
      child: CustomScrollView(slivers: [
        if (widget.header != null) SliverToBoxAdapter(child: widget.header),
        SliverPadding(
          padding: const EdgeInsets.all(16),
          sliver: SliverGrid(
            gridDelegate: posterGrid(context),
            delegate: SliverChildBuilderDelegate((c, i) => PosterCard(items[i]), childCount: items.length),
          ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 32),
            child: Center(
              child: loading
                  ? const CircularProgressIndicator()
                  : error != null
                      ? TextButton(onPressed: _next, child: const Text('Не загрузилось. Ещё раз'))
                      : const SizedBox.shrink(),
            ),
          ),
        ),
      ]),
    );
  }
}
