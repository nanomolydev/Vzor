import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../core/ai_memory.dart';
import '../core/ai_search.dart';
import '../core/library.dart';
import '../core/settings.dart';
import 'catalog.dart';
import 'settings_screen.dart';
import 'widgets.dart';

/// A film by a vague description, or one like those the viewer liked, through a neural network.
class AiScreen extends StatefulWidget {
  const AiScreen({super.key, this.text = ''});

  /// Typed in the search field already: asked at once.
  final String text;

  @override
  State<AiScreen> createState() => _AiScreenState();
}

class _AiScreenState extends State<AiScreen> {
  late final wish = TextEditingController(text: widget.text);
  AiSearch? search;
  List<AiFilm> films = const [];
  bool busy = false;
  String? said;
  int _wait = 0;
  Timer? _tick;

  /// The talk going on now: an answer to the one before is not shown.
  int _turn = 0;

  @override
  void initState() {
    super.initState();
    if (widget.text.trim().isNotEmpty) _describe();
  }

  @override
  void dispose() {
    _tick?.cancel();
    wish.dispose();
    super.dispose();
  }

  void _describe() {
    if (wish.text.trim().length < 3) return;
    _start(AiSearch.describe(wish.text.trim()));
  }

  void _alike() {
    final all = Library.shared.entries;
    final liked = AiSearch.favourites(all.values);
    if (liked.isEmpty) {
      setState(() {
        films = const [];
        search = null;
        said = 'Пока не знаю твой вкус: поставь фильмам звёзды или отметь просмотренное в «Моё».';
      });
      return;
    }
    final s = AiSearch.like(
      [for (final e in liked) e.media.year.isEmpty ? e.media.title : '${e.media.title} (${e.media.year})'],
      all.keys.toSet(),
    );
    final filter = wish.text.trim();
    if (filter.isNotEmpty) s.note(filter);
    _start(s);
  }

  void _start(AiSearch s) {
    search = s;
    _next();
  }

  void _other() {
    final s = search;
    if (s != null && films.isNotEmpty) {
      AiMemory.reject(
        s.question(),
        films.map((f) => f.ru).toList(),
        films.map((f) => f.orig).toList(),
        films.map((f) => f.year).toList(),
      );
    }
    _next();
  }

  Future<void> _next() async {
    final s = search!;
    final turn = ++_turn;
    FocusScope.of(context).unfocus();
    _tick?.cancel();
    setState(() {
      busy = true;
      said = null;
      _wait = 0;
    });
    try {
      final found = await s.next(s.similar ? 8 : 5);
      if (!mounted || turn != _turn) return;
      setState(() {
        busy = false;
        films = found;
        if (found.isEmpty) {
          said = s.absent.isEmpty ? 'Ничего не придумал. Опиши иначе или добавь деталей.' : 'В каталоге таких нет. Добавь деталей и поищу другое.';
        }
      });
      if (found.isNotEmpty) {
        AiMemory.record(
          s.question(),
          found.map((f) => f.ru).toList(),
          found.map((f) => f.orig).toList(),
          found.map((f) => f.year).toList(),
        );
      }
    } on AiBusy catch (e) {
      if (!mounted || turn != _turn) return;
      // Asked again by itself when its time comes.
      setState(() => _wait = e.seconds);
      _tick = Timer.periodic(const Duration(seconds: 1), (t) {
        if (--_wait <= 0) {
          t.cancel();
          _next();
        } else {
          setState(() {});
        }
      });
    } on AiNoKey catch (_) {
      if (!mounted || turn != _turn) return;
      setState(() {
        busy = false;
        films = const [];
        said = null;
      });
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: const Text('Нужен API-ключ для этого провайдера'),
        action: SnackBarAction(
          label: 'Настройки',
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen())),
        ),
        duration: const Duration(seconds: 6),
      ));
    } catch (_) {
      if (!mounted || turn != _turn) return;
      setState(() {
        busy = false;
        films = const [];
        said = 'Нейросеть не ответила. Проверь интернет и попробуй ещё раз.';
      });
    }
  }

  InputDecoration _field(String hint) => InputDecoration(
        hintText: hint,
        hintMaxLines: 2,
        filled: true,
        fillColor: AppColors.card,
        isDense: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      );

  @override
  Widget build(BuildContext context) {
    final s = search;
    return Scaffold(
      appBar: AppBar(title: const Text('AI-поиск')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
            children: [
              TextField(
                controller: wish,
                minLines: 1,
                maxLines: 4,
                textInputAction: TextInputAction.search,
                decoration: _field('Опиши, что помнишь: «мужик живёт в доме, а вокруг все актёры»'),
                onSubmitted: (_) => _describe(),
              ),
              const SizedBox(height: 10),
              Wrap(spacing: 10, runSpacing: 8, children: [
                FilledButton.icon(
                  onPressed: _describe,
                  icon: const Icon(CupertinoIcons.sparkles, size: 18),
                  label: const Text('Найти'),
                ),
                FilledButton.tonalIcon(
                  onPressed: _alike,
                  icon: const Icon(CupertinoIcons.heart_fill, size: 18),
                  label: const Text('Похожее на то, что мне понравилось'),
                ),
              ]),
              const SizedBox(height: 16),
              if (busy)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Column(children: [
                    const CircularProgressIndicator(),
                    const SizedBox(height: 12),
                    Text(_wait > 0 ? 'Нейросеть отвечает раз в 45 секунд, спрошу через $_wait с' : 'Думаю и ищу в каталоге…',
                        style: const TextStyle(color: AppColors.secondary)),
                  ]),
                )
              else ...[
                for (final f in films) _row(f),
                if (said != null)
                  Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Text(said!, style: const TextStyle(color: AppColors.secondary))),
                if (s != null && s.absent.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4, bottom: 8),
                    child: Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text('Ещё подходит, но в каталоге нет: ', style: const TextStyle(color: AppColors.secondary, fontSize: 13)),
                        for (final name in s.absent.take(6)) ...[
                          GestureDetector(
                            onTap: () {
                              final title = name.replaceAll(RegExp(r'\s*\(\d{4}\)$'), '');
                              Navigator.of(context).push(MaterialPageRoute(builder: (_) => SearchScreen(initial: title)));
                            },
                            child: Text(name, style: const TextStyle(color: AppColors.accent, fontSize: 13, decoration: TextDecoration.underline)),
                          ),
                          if (name != s.absent.take(6).last) Text(', ', style: const TextStyle(color: AppColors.secondary, fontSize: 13)),
                        ],
                      ],
                    ),
                  ),
                if (s != null) ...[
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.tonalIcon(
                      onPressed: _other,
                      icon: const Icon(CupertinoIcons.arrow_2_circlepath, size: 18),
                      label: Text(s.similar ? 'Показать другие' : 'Не то, ищи другое'),
                    ),
                  ),
                ],
              ],
              const SizedBox(height: 24),
              ListenableBuilder(
                listenable: Settings.shared,
                builder: (_, __) {
                  final prov = Settings.shared.aiProvider;
                  final name = switch (prov) {
                    'groq' => 'Groq',
                    'gemini' => 'Google Gemini',
                    'openai' => 'OpenAI',
                    _ => 'Pollinations',
                  };
                  return Text(
                      'Описание и названия понравившихся фильмов уходят нейросети $name. '
                      'Запросы и выборы анонимно сохраняются для улучшения поиска.',
                      style: const TextStyle(color: AppColors.secondary, fontSize: 12));
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(AiFilm f) {
    final m = f.item!;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TapCard(
        onTap: () {
          openMedia(context, m);
          final s = search;
          if (s != null) {
            AiMemory.click(s.question(), f.ru, f.orig, f.year);
          }
        },
        builder: (context, focused) => Container(
          foregroundDecoration: focused ? focusFrame(12) : null,
          decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(12)),
          padding: const EdgeInsets.all(10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(width: 76, height: 114, child: NetImage(m.poster, fallback: m.thumb)),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(m.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                const SizedBox(height: 3),
                Text([if (m.year.isNotEmpty) m.year, if (m.kp.isNotEmpty) 'КП ${m.kp}'].join(' · '),
                    style: const TextStyle(color: AppColors.secondary, fontSize: 13)),
                if (f.why.isNotEmpty) ...[const SizedBox(height: 6), Text(f.why, maxLines: 3, overflow: TextOverflow.ellipsis)],
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
