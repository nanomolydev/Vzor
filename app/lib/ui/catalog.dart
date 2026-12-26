import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'dart:async';

import 'package:flutter/material.dart';

import '../core/models.dart';
import '../core/search.dart';
import 'ai_screen.dart';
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
                      builder: (_) => SectionScreen(title: c.name, path: c.path),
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
  const SearchScreen({super.key, this.initial = ''});
  final String initial;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends State<SearchScreen> {
  late final controller = TextEditingController(text: widget.initial);
  late String query = widget.initial.trim().length >= 2 ? widget.initial.trim() : '';
  SearchKind kind = SearchKind.all;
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
            suffixIconConstraints: const BoxConstraints(minHeight: 40),
            suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: [
              if (query.isNotEmpty)
                IconButton(icon: const Icon(CupertinoIcons.xmark_circle_fill, size: 18), onPressed: () { controller.clear(); setState(() => query = ''); }),
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.accent,
                  minimumSize: const Size(0, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                ),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => AiScreen(text: controller.text.trim()))),
                child: Text(MediaQuery.sizeOf(context).width < 600 ? 'ИИ' : 'Спросить ИИ'),
              ),
            ]),
          ),
          style: const TextStyle(fontSize: 16),
          onChanged: _changed,
          onSubmitted: (v) => setState(() => query = v.trim()),
        ),
      ),
      body: Column(children: [
        _kinds(),
        Expanded(
          child: query.isEmpty
              ? const CatalogList()
              : _SmartResults(key: ValueKey('$query|${kind.name}'), query: query, kind: kind),
        ),
      ]),
    );
  }

  /// Film, series, cartoon or anime; a kind typed into the query ("аниме наруто") shows here too.
  Widget _kinds() {
    final typed = SearchKind.fromQuery(query).$1;
    final shown = typed ?? kind;
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        children: [
          for (final k in SearchKind.values)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: ChoiceChip(
                label: Text(k.title),
                selected: k == shown,
                showCheckmark: false,
                selectedColor: AppColors.accent,
                backgroundColor: AppColors.card,
                side: BorderSide.none,
                onSelected: (_) {
                  if (typed != null && k != typed) {
                    // The kind word in the field would win: take it out.
                    final rest = SearchKind.fromQuery(query).$2;
                    controller.text = rest;
                    query = rest;
                  }
                  setState(() => kind = k);
                },
              ),
            ),
        ],
      ),
    );
  }
}


/// Search results; when the typed query found nothing and a fixed one did, says what was searched.
class _SmartResults extends StatefulWidget {
  const _SmartResults({super.key, required this.query, required this.kind});
  final String query;
  final SearchKind kind;

  @override
  State<_SmartResults> createState() => _SmartResultsState();
}

class _SmartResultsState extends State<_SmartResults> {
  late final search = SmartSearch(widget.query, kind: widget.kind);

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
