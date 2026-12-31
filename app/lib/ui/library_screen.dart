import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/account.dart';
import '../core/settings.dart';
import '../core/library.dart';
import 'diagnostics.dart';
import 'age_gate.dart';
import 'aninet_screen.dart';
import 'avatar.dart';
import 'share_library.dart';
import '../core/updater.dart';
import 'widgets.dart';

enum LibrarySort {
  updated('По изменению'),
  added('По добавлению'),
  alpha('По названию'),
  year('По году'),
  mine('По моей оценке'),
  rating('По рейтингу КП');

  const LibrarySort(this.title);
  final String title;
}

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  WatchStatus? status;
  MediaKind? kind;
  LibrarySort sort = LibrarySort.updated;
  String query = '';
  bool searching = false;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      if (!mounted) return;
      setState(() {
        status = WatchStatus.parse(p.getString('library.status'));
        kind = MediaKind.values.where((k) => k.name == p.getString('library.kind')).firstOrNull;
        sort = LibrarySort.values.where((s) => s.name == p.getString('library.sort')).firstOrNull ?? LibrarySort.updated;
      });
    });
  }

  void _persist() => SharedPreferences.getInstance().then((p) {
        p.setString('library.status', status?.name ?? 'all');
        p.setString('library.kind', kind?.name ?? 'all');
        p.setString('library.sort', sort.name);
      });

  bool _matches(LibraryEntry e, {WatchStatus? s, MediaKind? k, bool ignoreStatus = false, bool ignoreKind = false}) {
    final st = ignoreStatus ? s : status;
    final kd = ignoreKind ? k : kind;
    if (st != null && e.status != st) return false;
    if (kd != null && e.kind != kd) return false;
    return query.isEmpty || e.media.title.toLowerCase().contains(query.toLowerCase());
  }

  int _year(LibraryEntry e) => int.tryParse(e.media.year.length >= 4 ? e.media.year.substring(0, 4) : '') ?? 0;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([Library.shared, WatchHistory.shared, Account.shared, Updater.shared]),
      builder: (context, _) {
        final all = Library.shared.entries.values.toList();
        final list = all.where(_matches).toList()
          ..sort((a, b) => switch (sort) {
                LibrarySort.updated => b.updated.compareTo(a.updated),
                LibrarySort.added => b.added.compareTo(a.added),
                LibrarySort.alpha => a.media.title.toLowerCase().compareTo(b.media.title.toLowerCase()),
                LibrarySort.year => _year(b).compareTo(_year(a)),
                LibrarySort.mine => (b.stars ?? 0) != (a.stars ?? 0) ? (b.stars ?? 0).compareTo(a.stars ?? 0) : b.updated.compareTo(a.updated),
                LibrarySort.rating => (double.tryParse(b.media.kp) ?? 0).compareTo(double.tryParse(a.media.kp) ?? 0),
              });
        return Scaffold(
          appBar: AppBar(
            title: searching
                ? TextField(
                    autofocus: true,
                    decoration: const InputDecoration(hintText: 'Найти в моём списке', border: InputBorder.none),
                    onChanged: (v) => setState(() => query = v.trim()),
                  )
                : const Text('Моё'),
            actions: [
              IconButton(
                icon: Icon(searching ? CupertinoIcons.xmark : CupertinoIcons.search),
                onPressed: () => setState(() {
                  searching = !searching;
                  if (!searching) query = '';
                }),
              ),
              const ImportButton(),
              IconButton(
                tooltip: 'Поделиться',
                icon: const Icon(CupertinoIcons.share),
                onPressed: () => showShareLibrary(context),
              ),
              IconButton(
                tooltip: 'История',
                icon: const Icon(CupertinoIcons.clock),
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const HistoryScreen())),
              ),
              PopupMenuButton<LibrarySort>(
                tooltip: 'Сортировка',
                icon: const Icon(CupertinoIcons.arrow_up_arrow_down),
                initialValue: sort,
                itemBuilder: (_) => [for (final s in LibrarySort.values) PopupMenuItem(value: s, child: Text(s.title))],
                onSelected: (s) {
                  setState(() => sort = s);
                  _persist();
                },
              ),
            ],
          ),
          body: CustomScrollView(slivers: [
            SliverToBoxAdapter(child: _stats(all)),
            SliverToBoxAdapter(
              child: _chips<WatchStatus?>(
                [(null, 'Все'), for (final s in WatchStatus.values) (s, s.title)],
                status,
                (v) => all.where((e) => _matches(e, s: v, ignoreStatus: true)).length,
                (v) {
                  setState(() => status = v);
                  _persist();
                },
              ),
            ),
            SliverToBoxAdapter(
              child: _chips<MediaKind?>(
                [(null, 'Все типы'), for (final k in MediaKind.values) (k, k.title)],
                kind,
                (v) => all.where((e) => _matches(e, k: v, ignoreKind: true)).length,
                (v) {
                  setState(() => kind = v);
                  _persist();
                },
              ),
            ),
            if (list.isEmpty)
              SliverFillRemaining(
                hasScrollBody: false,
                child: all.isEmpty
                    ? const EmptyView(
                        icon: CupertinoIcons.square_stack,
                        title: 'Здесь будет всё, что ты смотришь',
                        text: 'Начни смотреть или нажми «Добавить в мой список» на странице фильма')
                    : const EmptyView(icon: CupertinoIcons.line_horizontal_3_decrease, title: 'Ничего не подходит под фильтры'),
              )
            else
              SliverPadding(
                padding: const EdgeInsets.all(16),
                sliver: SliverGrid(
                  gridDelegate: posterGrid(),
                  delegate: SliverChildBuilderDelegate((c, i) {
                    final e = list[i];
                    final total = e.totalEpisodes ?? 0;
                    final watched = WatchHistory.shared.watchedCount(e.media.url);
                    final series = e.media.isSeries && total > 0;
                    final viewings = WatchHistory.shared.viewings(e.media.url, e.media.isSeries ? total : 1);
                    return PosterCard(
                        e.media,
                        onLongPress: () => _statusSheet(context, e),
                        subtitle: [
                          if ((e.stars ?? 0) > 0) '★ ${e.stars}',
                          if (series) '$watched из $total серий' else e.status.title,
                        ].join(' · '),
                        progress: series ? (watched / total).clamp(0, 1).toDouble() : null,
                        badge: Icon(e.status.icon, color: e.status.color, size: 20, shadows: const [Shadow(blurRadius: 4)]),
                        viewings: viewings,
                    );
                  }, childCount: list.length),
                ),
              ),
          ]),
        );
      },
    );
  }

  void _statusSheet(BuildContext context, LibraryEntry e) {
    showModalBottomSheet(
      context: context,
      backgroundColor: AppColors.card,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(title: Text(e.media.title, style: const TextStyle(fontWeight: FontWeight.bold))),
          StarRating(
            value: e.stars ?? 0,
            onRate: (v) {
              Library.shared.rate(e.media, v);
              Navigator.pop(c);
            },
          ),
          const SizedBox(height: 8),
          for (final s in WatchStatus.values)
            ListTile(
              leading: Icon(s.icon, color: s.color),
              title: Text(s.title),
              trailing: s == e.status ? const Icon(CupertinoIcons.checkmark) : null,
              onTap: () {
                Library.shared.set(e.media, s);
                Navigator.pop(c);
              },
            ),
          ListTile(
            leading: const Icon(CupertinoIcons.trash, color: Colors.redAccent),
            title: const Text('Убрать из списка', style: TextStyle(color: Colors.redAccent)),
            onTap: () {
              Library.shared.set(e.media, null);
              Navigator.pop(c);
            },
          ),
        ])),
      ),
    );
  }

  Widget _stats(List<LibraryEntry> all) {
    final movies = all.where((e) => e.status == WatchStatus.completed && e.kind != MediaKind.series && !e.media.isSeries).length;
    final shows = all.where((e) => e.status == WatchStatus.completed && (e.kind == MediaKind.series || e.media.isSeries)).length;
    final episodes = all.where((e) => e.media.isSeries).fold(0, (a, e) => a + WatchHistory.shared.watchedCount(e.media.url));
    final hours = (WatchHistory.shared.watchedSeconds() / 3600).floor();
    Widget box(String v, String l) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(12)),
            child: Column(children: [
              Text(v, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
              const SizedBox(height: 2),
              Text(l, textAlign: TextAlign.center, style: const TextStyle(fontSize: 11, color: AppColors.secondary)),
            ]),
          ),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Row(children: [
        box('$movies', 'фильмов\nпросмотрено'),
        const SizedBox(width: 10),
        box('$shows', 'сериалов\nпросмотрено'),
        const SizedBox(width: 10),
        box('$episodes', 'серий\nпросмотрено'),
        const SizedBox(width: 10),
        box('$hours', 'часов\nпросмотра'),
      ]),
    );
  }

  Widget _chips<T>(List<(T, String)> options, T selected, int Function(T) count, void Function(T) onSelect) {
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        children: [
          for (final o in options)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text('${o.$2} ${count(o.$1)}'),
                selected: o.$1 == selected,
                showCheckmark: false,
                selectedColor: AppColors.accent,
                backgroundColor: AppColors.card,
                side: BorderSide.none,
                labelStyle: TextStyle(color: o.$1 == selected ? Colors.white : Colors.white70, fontSize: 13),
                onSelected: (_) => onSelect(o.$1),
              ),
            ),
        ],
      ),
    );
  }
}

/// Takes one title out of the history, after asking.
Future<void> forgetTitle(BuildContext context, WatchEntry e) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: const Text('Убрать из истории?'),
      content: Text('«${e.media.title}» пропадёт из «Продолжить просмотр» и истории на всех устройствах'
          '${e.episode.isMovie ? ', вместе с местом, где ты остановился.' : ', вместе с отметками о просмотренных сериях.'}'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Отмена')),
        TextButton(autofocus: true, onPressed: () => Navigator.pop(c, true), child: const Text('Убрать')),
      ],
    ),
  );
  if (ok == true) WatchHistory.shared.remove(e);
}

class HistoryScreen extends StatelessWidget {
  const HistoryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: WatchHistory.shared,
      builder: (context, _) {
        final h = WatchHistory.shared.entries;
        return Scaffold(
          appBar: AppBar(title: const Text('История'), actions: [
            if (h.isNotEmpty)
              TextButton(
                onPressed: () async {
                  final ok = await showDialog<bool>(
                    context: context,
                    builder: (c) => AlertDialog(
                      title: const Text('Очистить историю?'),
                      content: const Text('Пропадут все отметки о просмотре и места, где ты остановился, на всех устройствах.'),
                      actions: [
                        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Отмена')),
                        TextButton(onPressed: () => Navigator.pop(c, true), child: const Text('Очистить')),
                      ],
                    ),
                  );
                  if (ok == true) WatchHistory.shared.clear();
                },
                child: const Text('Очистить'),
              ),
          ]),
          body: h.isEmpty
              ? const EmptyView(icon: CupertinoIcons.clock, title: 'История пуста')
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: h.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (c, i) {
                    final e = h[i];
                    return Dismissible(
                      key: ValueKey(e.id),
                      direction: DismissDirection.endToStart,
                      background: Container(
                          alignment: Alignment.centerRight,
                          padding: const EdgeInsets.only(right: 20),
                          color: Colors.red,
                          child: const Icon(CupertinoIcons.trash)),
                      onDismissed: (_) => WatchHistory.shared.remove(e),
                      child: InkWell(
                        onTap: () => openMedia(context, e.media),
                        child: Row(children: [
                          ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: SizedBox(width: 60, height: 90, child: NetImage(e.media.poster, fallback: e.media.thumb)),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(e.media.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                              const SizedBox(height: 4),
                              Text(e.episode.isMovie ? 'Фильм' : e.episode.longLabel,
                                  style: const TextStyle(color: AppColors.secondary, fontSize: 13)),
                              const SizedBox(height: 8),
                              LinearProgressIndicator(
                                  value: e.progress, color: AppColors.accent, backgroundColor: AppColors.card, minHeight: 3),
                            ]),
                          ),
                          IconButton(
                            tooltip: 'Убрать из истории',
                            icon: const Icon(CupertinoIcons.trash, size: 20, color: AppColors.secondary),
                            onPressed: () => forgetTitle(context, e),
                          ),
                        ]),
                      ),
                    );
                  },
                ),
        );
      },
    );
  }
}

class AccountScreen extends StatefulWidget {
  const AccountScreen({super.key});

  @override
  State<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends State<AccountScreen> {
  final email = TextEditingController();
  final password = TextEditingController();
  final code = TextEditingController();
  final year = TextEditingController();
  bool busy = false;

  /// The form for a new account (with the birth year), not the sign-in one.
  bool creating = false;
  bool accepted = false;

  int? get _year {
    final y = int.tryParse(year.text.trim());
    final now = DateTime.now().year;
    return y != null && y > now - 110 && y <= now - 3 ? y : null;
  }

  /// The highest mark (18 / 16 / 0) the new viewer's age allows, whose warning they accept.
  int get _mark {
    final y = _year;
    if (y == null) return 0;
    final age = DateTime.now().year - y;
    return age >= 18 ? 18 : age >= 16 ? 16 : 0;
  }

  Future<void> _verify() async {
    if (busy || code.text.trim().length < 6) return;
    setState(() => busy = true);
    await Account.shared.verifyCode(code.text);
    if (mounted) setState(() => busy = false);
  }

  // The buttons stay enabled while signing in and only do nothing: a disabled one loses the remote's
  // focus back to the password, whose keyboard opened over the answer.
  Future<void> _go(bool signUp) async {
    if (busy) return;
    final a = Account.shared;
    final mail = a.pendingEmail ?? email.text.trim();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(mail)) {
      a.error = 'Проверь почту: похоже, в ней опечатка';
      setState(() {});
      return;
    }
    if (password.text.length < 6) {
      a.error = 'Пароль: минимум 6 символов';
      setState(() {});
      return;
    }
    if (signUp) {
      if (_year == null) {
        a.error = 'Укажи год рождения';
        setState(() {});
        return;
      }
      if (_mark > 0 && !accepted) {
        a.error = 'Отметь, что понимаешь предупреждение о возрасте';
        setState(() {});
        return;
      }
      Settings.shared.setBirthYear(_year!, accepted: _mark);
    }
    setState(() => busy = true);
    signUp ? await a.signUp(mail, password.text) : await a.signIn(mail, password.text);
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Account.shared,
      builder: (context, _) {
        final a = Account.shared;
        final s = a.session;
        return Scaffold(
          appBar: AppBar(title: const Text('Аккаунт'), actions: [
            IconButton(
              tooltip: 'Диагностика',
              icon: const Icon(CupertinoIcons.gear),
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const DiagnosticsScreen())),
            ),
          ]),
          body: ListView(padding: const EdgeInsets.all(20), children: [
            if (s != null) ...[
              Center(child: GestureDetector(onTap: () => editProfile(context), child: Avatar.mine(size: 72))),
              const SizedBox(height: 10),
              Text(s.email, textAlign: TextAlign.center, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
              const SizedBox(height: 4),
              const Text('Ник и картинка меняются в профиле: нажми на картинку',
                  textAlign: TextAlign.center, style: TextStyle(color: AppColors.secondary, fontSize: 12)),
              const SizedBox(height: 10),
              if (a.cloudSummary != null)
                Text(a.cloudSummary!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.greenAccent)),
              if (a.lastSync != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('Синхронизировано: ${TimeOfDay.fromDateTime(a.lastSync!).format(context)}',
                      textAlign: TextAlign.center, style: const TextStyle(color: AppColors.secondary)),
                ),
              if (a.error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(a.error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.redAccent)),
                ),
              const SizedBox(height: 20),
              FilledButton.icon(
                onPressed: a.syncing ? null : () => a.syncNow(force: true),
                icon: a.syncing
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(CupertinoIcons.arrow_2_circlepath),
                label: const Text('Синхронизировать сейчас'),
              ),
              const SizedBox(height: 10),
              OutlinedButton(onPressed: a.signOut, child: const Text('Выйти')),
              const SizedBox(height: 16),
              const Text(
                '«Моё», история и отметки серий синхронизируются между всеми устройствами с этим аккаунтом.',
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.secondary, fontSize: 13),
              ),
            ] else if (a.pendingEmail != null) ...[
              const Icon(CupertinoIcons.envelope_badge, size: 64, color: AppColors.accent),
              const SizedBox(height: 14),
              Text('Мы отправили письмо на ${a.pendingEmail}',
                  textAlign: TextAlign.center, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
              const SizedBox(height: 8),
              const Text('Введи код из письма. Если в письме ссылка, нажми её и потом «Войти».',
                  textAlign: TextAlign.center, style: TextStyle(color: AppColors.secondary)),
              const SizedBox(height: 20),
              TextField(
                controller: code,
                keyboardType: TextInputType.number,
                textAlign: TextAlign.center,
                maxLength: 8,
                style: const TextStyle(fontSize: 26, letterSpacing: 8, fontWeight: FontWeight.bold),
                decoration: const InputDecoration(hintText: '••••••', counterText: '', border: OutlineInputBorder()),
                onSubmitted: (_) => _verify(),
              ),
              if (a.error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(a.error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.redAccent)),
                ),
              const SizedBox(height: 16),
              FilledButton(key: const ValueKey('verify'), onPressed: _verify, child: Text(busy ? 'Секунду…' : 'Подтвердить')),
              const SizedBox(height: 8),
              OutlinedButton(onPressed: () => _go(false), child: const Text('Я нажал ссылку, войти')),
              TextButton(onPressed: a.resendCode, child: const Text('Отправить письмо ещё раз')),
              TextButton(onPressed: a.cancelPending, child: const Text('Другая почта')),
            ] else ...[
              const Text('Войди, чтобы «Моё» и история были одинаковыми на всех устройствах.',
                  textAlign: TextAlign.center, style: TextStyle(color: AppColors.secondary)),
              const SizedBox(height: 12),
              TextField(
                controller: email,
                keyboardType: TextInputType.emailAddress,
                textInputAction: TextInputAction.next,
                autocorrect: false,
                decoration: const InputDecoration(labelText: 'Почта', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: password,
                obscureText: true,
                decoration: const InputDecoration(labelText: 'Пароль', border: OutlineInputBorder()),
                onSubmitted: (_) => _go(creating),
              ),
              if (creating) ...[
                const SizedBox(height: 12),
                TextField(
                  controller: year,
                  keyboardType: TextInputType.number,
                  maxLength: 4,
                  onChanged: (_) => setState(() => accepted = false),
                  decoration: const InputDecoration(
                      labelText: 'Год рождения', counterText: '', border: OutlineInputBorder(),
                      helperText: 'Фильмы 16+ и 18+ открываются по нему. Другим он не виден'),
                ),
                if (_mark > 0)
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: accepted,
                    onChanged: (v) => setState(() => accepted = v == true),
                    title: Text(ageWarning(_mark), style: const TextStyle(fontSize: 13)),
                  )
                else if (_year != null)
                  const Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text('Фильмы 16+ и 18+ будут закрыты.', style: TextStyle(color: AppColors.secondary, fontSize: 13)),
                  ),
              ],
              if (a.error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(a.error!, style: const TextStyle(color: Colors.redAccent)),
                ),
              const SizedBox(height: 18),
              // Keyed: a line of error or the birth year appearing above made these buttons anew, and
              // the remote's focus jumped off them.
              FilledButton(
                  key: const ValueKey('go'),
                  onPressed: () => _go(creating),
                  child: Text(busy ? 'Секунду…' : creating ? 'Создать аккаунт' : 'Войти')),
              const SizedBox(height: 8),
              TextButton(
                key: const ValueKey('creating'),
                onPressed: busy
                    ? null
                    : () => setState(() {
                          creating = !creating;
                          a.error = null;
                        }),
                child: Text(creating ? 'У меня уже есть аккаунт' : 'Создать аккаунт'),
              ),
            ],
          ]),
        );
      },
    );
  }
}

