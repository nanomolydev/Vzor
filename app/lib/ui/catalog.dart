import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'dart:async';

import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/search.dart';
import '../core/site.dart';
import 'widgets.dart';

class CatalogList extends StatelessWidget {
  const CatalogList({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          for (final g in catalogGroups) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 8),
              child: Text(g.$1, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(spacing: 8, runSpacing: 8, children: [
                for (final c in g.$2)
                  ActionChip(
                    label: Text(c.name),
                    backgroundColor: AppColors.card,
                    side: BorderSide.none,
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => Scaffold(
                        appBar: AppBar(title: Text(c.name)),
                        body: PagedGrid(load: (n) => SiteClient.shared.category(c.path, n)),
                      ),
                    )),
                  ),
              ]),
            ),
          ],
        ],
    );
  }
}

class SearchScreen extends StatefulWidget {
  const SearchScreen({super.key});

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  final controller = TextEditingController();
  String query = '';
  Timer? debounce;

  void _changed(String v) {
    debounce?.cancel();
    debounce = Timer(const Duration(milliseconds: 600), () {
      if (v.trim().length >= 2 && v.trim() != query) setState(() => query = v.trim());
    });
  }

  @override
  void dispose() {
    debounce?.cancel();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: TextField(
          controller: controller,
          autofocus: false,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            hintText: 'Фильм, сериал, аниме…',
            prefixIcon: const Icon(CupertinoIcons.search, size: 20),
            filled: true,
            fillColor: AppColors.card,
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
            suffixIcon: query.isEmpty ? null : IconButton(icon: const Icon(CupertinoIcons.xmark_circle_fill, size: 18), onPressed: () { controller.clear(); setState(() => query = ''); }),
          ),
          style: const TextStyle(fontSize: 16),
          onChanged: _changed,
          onSubmitted: (v) => setState(() => query = v.trim()),
        ),
      ),
      body: query.isEmpty
          ? const CatalogList()
          : _SmartResults(key: ValueKey(query), query: query),
    );
  }
}


/// Search results; when the typed query found nothing and a fixed one did, says what was searched.
class _SmartResults extends StatefulWidget {
  const _SmartResults({super.key, required this.query});
  final String query;

  @override
  State<_SmartResults> createState() => _SmartResultsState();
}

class _SmartResultsState extends State<_SmartResults> {
  late final search = SmartSearch(widget.query);

  @override
  Widget build(BuildContext context) {
    return PagedGrid(
      load: search.load,
      header: ValueListenableBuilder<String?>(
        valueListenable: search.corrected,
        builder: (_, fixed, _) => fixed == null
            ? const SizedBox.shrink()
            : Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                child: Text('Ничего не нашлось по «${widget.query}», показываю «$fixed»',
                    style: const TextStyle(color: AppColors.secondary, fontSize: 13)),
              ),
      ),
    );
  }
}
