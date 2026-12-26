import 'dart:async';
import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../core/ai_search.dart';
import '../core/diag.dart';
import '../core/library.dart';
import '../core/settings.dart';
import 'catalog.dart';
import 'settings_screen.dart';
import 'widgets.dart';

/// One turn of the talk.
sealed class _Line {
  final key = GlobalKey();
}

class _Mine extends _Line {
  _Mine(this.text);
  final String text;
}

class _Reply extends _Line {
  _Reply(this.text, {this.films = const [], this.absent = const [], this.settings = false});
  final String text;
  final List<AiFilm> films;
  final List<String> absent;
  final bool settings;
}

/// The liked titles the network went by, being taken in.
class _Taste extends _Line {
  _Taste(this.liked, this.search);
  final AiSearch search;
  final List<LibraryEntry> liked;
  bool done = false;
}

/// A talk with a neural network: a film by a vague description, or one like those the viewer liked.
class AiScreen extends StatefulWidget {
  const AiScreen({super.key, this.text = ''});

  /// Typed in the search field already: asked at once.
  final String text;

  @override
  State<AiScreen> createState() => _AiScreenState();
}

class _AiScreenState extends State<AiScreen> {
  final field = TextEditingController();
  final lines = <_Line>[];
  final _waitKey = GlobalKey();
  AiSearch? search;
  List<AiFilm> shown = const [];
  bool busy = false;
  int _wait = 0, _retries = 0;
  Timer? _tick;

  /// The talk going on now: an answer to the one before is not shown.
  int _turn = 0;

  @override
  void initState() {
    super.initState();
    if (widget.text.trim().length >= 3) {
      _send(widget.text);
    } else {
      field.text = widget.text;
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    field.dispose();
    super.dispose();
  }

  void _add(_Line l) {
    lines.add(l);
    _show(l.key);
  }

  void _show(GlobalKey key) => WidgetsBinding.instance.addPostFrameCallback((_) {
        final c = key.currentContext;
        if (c != null && c.mounted) Scrollable.ensureVisible(c, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
      });

  void _send(String typed) {
    final text = typed.trim();
    if (text.isEmpty || busy) return;
    if (search == null && text.length < 3) return;
    field.clear();
    _add(_Mine(text));
    final s = search;
    if (s == null) {
      search = AiSearch.describe(text, Library.shared.entries.values.toList());
    } else {
      s.note(text);
    }
    _ask();
  }

  void _alike() {
    final all = Library.shared.entries.values.toList();
    final extra = field.text.trim();
    field.clear();
    _add(_Mine(extra.isEmpty ? 'Похожее на то, что мне понравилось' : 'Похожее на то, что мне понравилось: $extra'));
    if (AiSearch.favourites(all).isEmpty) {
      setState(() => _add(_Reply('Пока не знаю твой вкус. Поставь фильмам звёзды или отметь просмотренное в «Моё».')));
      return;
    }
    final s = search = AiSearch.like(all);
    if (extra.isNotEmpty) s.note(extra);
    _ask();
  }

  void _other() {
    final s = search!;
    // "Show others" of the liked is no refusal of these.
    if (!s.similar) s.refused(shown);
    _add(_Mine(s.similar ? 'Покажи другие' : 'Не то, ищи другое'));
    _ask();
  }

  void _anew() {
    _tick?.cancel();
    _turn++;
    setState(() {
      lines.clear();
      search = null;
      shown = const [];
      busy = false;
    });
  }

  void _ask() {
    _retries = 0;
    _next();
  }

  Future<void> _next() async {
    final s = search!;
    final turn = ++_turn;
    FocusManager.instance.primaryFocus?.unfocus();
    _tick?.cancel();
    setState(() {
      busy = true;
      _wait = 0;
    });
    _show(_waitKey);
    _Taste? taste;
    var seen = DateTime.now();
    s.onTaste = (from) {
      if (!mounted || turn != _turn) return;
      seen = DateTime.now().add(MediaQuery.disableAnimationsOf(context) ? Duration.zero : _TasteView.length(from.length));
      // "Show others" by the same titles: not played again.
      final last = lines.whereType<_Taste>().lastOrNull;
      if (last != null && last.search == s && last.liked.every(from.contains)) return;
      setState(() => _add(taste = _Taste(from, s)));
    };

    void answer(_Reply r) {
      if (!mounted || turn != _turn) return;
      setState(() {
        busy = false;
        taste?.done = true;
        shown = r.films;
        _add(r);
      });
    }

    final absentBefore = s.absent.length;
    try {
      final found = await s.next(s.similar ? 8 : 5);
      // The liked are seen going in even when the titles are found quickly.
      final left = taste == null ? Duration.zero : seen.difference(DateTime.now());
      if (left > Duration.zero) await Future<void>.delayed(left);
      final absent = s.absent.skip(absentBefore).take(6).toList();
      answer(found.isEmpty
          ? _Reply(s.absent.isEmpty ? 'Ничего не придумал. Опиши иначе или добавь деталей.' : 'В каталоге таких нет. Добавь деталей, поищу другое.',
              absent: absent)
          : _Reply(s.similar ? 'Вот что тебе может зайти:' : found.length == 1 ? 'Думаю, это он:' : 'Думаю, это один из этих:',
              films: found, absent: absent));
    } catch (error, at) {
      if (!mounted || turn != _turn) return;
      if (error is AiBusy && _retries++ < 4) {
        // Asked again by itself when its time comes.
        setState(() => _wait = error.seconds);
        _tick = Timer.periodic(const Duration(seconds: 1), (t) {
          if (--_wait <= 0) {
            t.cancel();
            taste?.done = true;
            _next();
          } else {
            setState(() {});
          }
        });
      } else if (error is AiBusy) {
        answer(_Reply('Нейросеть перегружена. Попробуй чуть позже или выбери другую в настройках.', settings: true));
      } else if (error is AiNoKey) {
        answer(_Reply('Этой нейросети нужен рабочий API-ключ. Его можно вписать в настройках.', settings: true));
      } else {
        Diag.log('ai', 'no-answer', {'error': '$error', 'at': '$at'.split('\n').take(4).join(' ')});
        answer(_Reply('Нейросеть не ответила. Проверь интернет и попробуй ещё раз.'));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = search;
    return Scaffold(
      appBar: AppBar(
        title: const Text('ИИ-поиск'),
        actions: [
          if (lines.isNotEmpty)
            Padding(padding: const EdgeInsets.only(right: 8), child: TextButton(onPressed: _anew, child: const Text('Новый разговор'))),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Column(children: [
              Expanded(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    _bubble(const Text('Опиши, что помнишь, и я найду фильм, сериал или аниме. Или подберу похожее на то, что тебе понравилось.')),
                    for (final l in lines) KeyedSubtree(key: l.key, child: _line(l)),
                    if (busy)
                      Padding(
                        key: _waitKey,
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: Row(children: [
                          const _Dots(),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(_wait > 0 ? 'Нейросеть занята, спрошу ещё раз через $_wait с' : 'Думаю и смотрю в каталоге',
                                style: const TextStyle(color: AppColors.secondary)),
                          ),
                        ]),
                      ),
                    if (lines.isEmpty) _privacy(),
                  ]),
                ),
              ),
              if (!busy)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(spacing: 8, runSpacing: 8, children: [
                      if (s != null && lines.isNotEmpty)
                        _chip(CupertinoIcons.arrow_2_circlepath, s.similar ? 'Покажи другие' : 'Не то, ищи другое', _other),
                      _chip(CupertinoIcons.heart_fill, 'Похожее на понравившееся', _alike),
                    ]),
                  ),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: TextField(
                  controller: field,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  decoration: InputDecoration(
                    hintText: s == null ? 'Мужик живёт в доме, а вокруг все актёры' : 'Уточни: старее, там был пёс…',
                    filled: true,
                    fillColor: AppColors.card,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(22), borderSide: BorderSide.none),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                    suffixIcon: IconButton(
                      tooltip: 'Отправить',
                      icon: const Icon(CupertinoIcons.arrow_up_circle_fill, size: 28, color: AppColors.accent),
                      onPressed: busy ? null : () => _send(field.text),
                    ),
                  ),
                  onSubmitted: _send,
                ),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _chip(IconData icon, String text, VoidCallback onTap) =>
      ActionChip(avatar: Icon(icon, size: 16, color: AppColors.accent), label: Text(text), onPressed: onTap);

  Widget _bubble(Widget child, {bool mine = false}) => Align(
        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 520),
          margin: const EdgeInsets.symmetric(vertical: 5),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: mine ? AppColors.accent.withValues(alpha: 0.24) : AppColors.card,
            borderRadius: BorderRadius.circular(18),
          ),
          child: child,
        ),
      );

  Widget _line(_Line l) => switch (l) {
        _Mine() => _bubble(Text(l.text), mine: true),
        _Taste() => _bubble(_TasteView(liked: l.liked, done: l.done)),
        _Reply() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _bubble(Text(l.text)),
            const SizedBox(height: 4),
            for (final (i, f) in l.films.indexed) _Appear(delay: i * 70, child: _row(f)),
            if (l.absent.isNotEmpty) _absent(l.absent),
            if (l.settings)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen())),
                  child: const Text('Открыть настройки'),
                ),
              ),
          ]),
      };

  Widget _absent(List<String> names) => Padding(
        padding: const EdgeInsets.only(top: 2, bottom: 8),
        child: Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 6, children: [
          const Text('Подходит, но в каталоге нет:', style: TextStyle(color: AppColors.secondary, fontSize: 13)),
          for (final n in names)
            InkWell(
              onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => SearchScreen(initial: n.replaceAll(RegExp(r'\s*\(\d{4}\)$'), '')))),
              child: Text(n, style: const TextStyle(color: AppColors.accent, fontSize: 13)),
            ),
        ]),
      );

  Widget _privacy() => ListenableBuilder(
        listenable: Settings.shared,
        builder: (_, _) {
          final name = switch (Settings.shared.aiProvider) {
            'groq' => 'Groq',
            'gemini' => 'Google Gemini',
            'openai' => 'OpenAI',
            _ => 'Pollinations',
          };
          return Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
                'Описание, названия понравившихся фильмов и их оценки уходят нейросети $name. '
                'Запросы и то, какой фильм подошёл или не подошёл, сохраняются без имени в общей базе, чтобы поиск становился точнее у всех.',
                style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
          );
        },
      );

  Widget _row(AiFilm f) {
    final m = f.item!;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TapCard(
        onTap: () {
          search?.chose(f);
          openMedia(context, m);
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

/// The liked titles gone by, the most fitting first: each comes up with its mark and is drawn into the spark
/// below. Once answered, a still row of them.
class _TasteView extends StatefulWidget {
  const _TasteView({required this.liked, required this.done});
  final List<LibraryEntry> liked;
  final bool done;

  static const _most = 8, _step = 420;

  static Duration length(int films) => Duration(milliseconds: min(films, _most) * _step + 700);

  @override
  State<_TasteView> createState() => _TasteViewState();
}

class _TasteViewState extends State<_TasteView> with SingleTickerProviderStateMixin {
  late final films = widget.liked.take(_TasteView._most).toList();
  late final clock = AnimationController.unbounded(vsync: this);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!widget.done && !clock.isAnimating && !MediaQuery.disableAnimationsOf(context)) {
      // Milliseconds since the start; the spark goes on beating until the answer.
      clock.animateTo(600000, duration: const Duration(minutes: 10));
    }
  }

  @override
  void didUpdateWidget(_TasteView old) {
    super.didUpdateWidget(old);
    if (widget.done) clock.stop();
  }

  @override
  void dispose() {
    clock.dispose();
    super.dispose();
  }

  Widget _poster(LibraryEntry e, double w) => Stack(clipBehavior: Clip.none, children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(width: w, height: w * 1.5, child: NetImage(e.media.poster, fallback: e.media.thumb)),
        ),
        if ((e.stars ?? 0) > 0)
          Positioned(
            right: -5,
            top: -6,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(color: AppColors.accent, borderRadius: BorderRadius.circular(8)),
              child: Text('${e.stars}', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Colors.black)),
            ),
          ),
      ]);

  @override
  Widget build(BuildContext context) {
    if (widget.done || MediaQuery.disableAnimationsOf(context)) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(films.length == 1 ? 'Опирался на это' : 'Опирался на это, сначала самое подходящее'),
        const SizedBox(height: 14),
        Wrap(spacing: 12, runSpacing: 12, children: [for (final e in films) _poster(e, 36)]),
      ]);
    }
    return LayoutBuilder(builder: (context, box) {
      const tall = 216.0, spark = 172.0;
      final width = box.maxWidth.isFinite ? box.maxWidth : 480.0;
      final w = min(52.0, (width - 12) / films.length - 10);
      final slot = (width - 12) / films.length;
      return AnimatedBuilder(
        animation: clock,
        builder: (context, _) {
          final t = clock.value;
          final taking = (t / _TasteView._step).floor();
          final e = taking < films.length ? films[taking] : null;
          // A jump each time one has gone in, then a slow beat.
          final beat = e == null ? 0.5 + 0.5 * sin(t / 260) : 1 - (t % _TasteView._step) / _TasteView._step;
          return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(
              height: tall,
              child: Stack(clipBehavior: Clip.none, children: [
                for (final (i, f) in films.indexed)
                  () {
                    final come = Curves.easeOutBack.transform(((t - i * 60) / 300).clamp(0.0, 1.0));
                    final go = Curves.easeInCubic.transform(((t - i * _TasteView._step - 200) / 520).clamp(0.0, 1.0));
                    final x = 6 + slot * i + (slot - w) / 2, y = 10.0;
                    return Positioned(
                      left: x + (width / 2 - w / 2 - x) * go,
                      top: y + (spark - w * 0.75 - y) * go,
                      child: Opacity(
                        opacity: (go < 0.7 ? 1 : (1 - go) / 0.3) * come.clamp(0.0, 1.0),
                        child: Transform.scale(scale: max(0, come) * (1 - 0.85 * go), child: _poster(f, w)),
                      ),
                    );
                  }(),
                Positioned(
                  left: width / 2 - 28,
                  top: spark - 28,
                  child: Transform.scale(
                    scale: 0.9 + 0.18 * beat,
                    child: Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: AppColors.cardHi,
                        boxShadow: [BoxShadow(color: AppColors.accent.withValues(alpha: 0.2 + 0.4 * beat), blurRadius: 12 + 18 * beat)],
                      ),
                      child: const Icon(CupertinoIcons.sparkles, color: AppColors.accent, size: 26),
                    ),
                  ),
                ),
              ]),
            ),
            Text(
              e == null
                  ? 'Ищу похожее в каталоге'
                  : (e.stars ?? 0) > 0
                      ? '«${e.media.title}», твоя оценка ${e.stars}'
                      : '«${e.media.title}», досмотрено',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.secondary),
            ),
          ]);
        },
      );
    });
  }
}

/// Fades and slides in, [delay] ms after it is put on the screen.
class _Appear extends StatelessWidget {
  const _Appear({required this.delay, required this.child});
  final int delay;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;
    final all = 260 + delay;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: all),
      curve: Interval(delay / all, 1, curve: Curves.easeOut),
      builder: (_, v, child) => Opacity(opacity: v, child: Transform.translate(offset: Offset(0, 14 * (1 - v)), child: child)),
      child: child,
    );
  }
}

class _Dots extends StatefulWidget {
  const _Dots();

  @override
  State<_Dots> createState() => _DotsState();
}

class _DotsState extends State<_Dots> with SingleTickerProviderStateMixin {
  late final clock = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat();

  @override
  void dispose() {
    clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: clock,
        builder: (_, _) => Row(mainAxisSize: MainAxisSize.min, children: [
          for (var i = 0; i < 3; i++)
            Container(
              width: 7,
              height: 7,
              margin: const EdgeInsets.only(right: 4),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: AppColors.accent.withValues(alpha: 0.3 + 0.7 * max(0, sin((clock.value - i * 0.18) * 2 * pi))),
              ),
            ),
        ]),
      );
}
