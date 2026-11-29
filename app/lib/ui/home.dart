import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/site.dart';
import '../core/store.dart';
import 'widgets.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late Future<PageData> future = SiteClient.shared.home();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('KinoGo')),
      body: FutureBuilder<PageData>(
        future: future,
        builder: (context, snap) {
          if (snap.hasError) {
            return ErrorView(snap.error!, onRetry: () => setState(() => future = SiteClient.shared.home()));
          }
          if (!snap.hasData) return const Center(child: CircularProgressIndicator());
          final p = snap.data!;
          return PagedGrid(
            load: (n) => n == 1 ? Future.value(p) : SiteClient.shared.category('/', n),
            header: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              ListenableBuilder(
                listenable: WatchStore.shared,
                builder: (context, _) {
                  final recent = WatchStore.shared.recent;
                  if (recent.isEmpty) return const SizedBox.shrink();
                  return _Row(title: 'Продолжить', items: [for (final r in recent) (r.$1, r.$2)]);
                },
              ),
              if (p.carousel.isNotEmpty) _Row(title: 'Сейчас смотрят', items: [for (final c in p.carousel) (c, null)]),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 16, 16, 0),
                child: Text('Новинки', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
              ),
            ]),
          );
        },
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.title, required this.items});
  final String title;
  final List<(MediaItem, String?)> items;

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
      ),
      SizedBox(
        height: 230,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: items.length,
          separatorBuilder: (_, _) => const SizedBox(width: 12),
          itemBuilder: (c, i) => SizedBox(width: 110, child: PosterCard(items[i].$1, subtitle: items[i].$2)),
        ),
      ),
    ]);
  }
}
