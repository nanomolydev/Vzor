import 'package:flutter/material.dart';

import '../core/aninet.dart';
import '../core/library.dart';
import 'widgets.dart';

/// "Перенести из AniNet": the viewer's nick there, their lists, what of them was found here, and
/// all of it into "Моё".
class AninetScreen extends StatefulWidget {
  const AninetScreen({super.key});

  @override
  State<AninetScreen> createState() => _AninetScreenState();
}

class _AninetScreenState extends State<AninetScreen> {
  final nick = TextEditingController();
  List<AninetUser>? users;
  bool busy = false;
  String? error;

  AninetImport get _in => AninetImport.shared;

  @override
  void dispose() {
    nick.dispose();
    super.dispose();
  }

  Future<void> _busy(Future<void> Function() f) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await f();
    } catch (e) {
      error = 'AniNet не отвечает: $e';
    }
    if (mounted) setState(() => busy = false);
  }

  void _find() {
    final text = nick.text.trim();
    if (text.isEmpty) return;
    final id = AninetImport.idIn(text);
    if (id != null) {
      _open(AninetUser(id, 'Профиль $id', ''));
    } else {
      _busy(() async => users = await AninetImport.find(text));
    }
  }

  void _open(AninetUser u) => _busy(() async {
        await _in.loadLists(u);
        if (_in.titles.isEmpty) {
          error = 'У «${u.name}» списки пустые';
          _in.reset();
        }
      });

  void _apply() {
    final n = _in.apply();
    final messenger = ScaffoldMessenger.of(context);
    _in.reset();
    Navigator.pop(context);
    messenger.showSnackBar(SnackBar(content: Text('Готово, новых в «Моё»: $n. Серии отметятся, когда откроешь аниме')));
  }

  int _count(WatchStatus s) => _in.titles.where((t) => t.status == s).length;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: _in,
        builder: (context, _) => Scaffold(
          appBar: AppBar(title: const Text('Перенести из AniNet')),
          body: _in.user == null ? _who() : _lists(),
        ),
      );

  Widget _who() => ListView(padding: const EdgeInsets.all(16), children: [
        const Text('Напиши свой ник в AniNet или вставь ссылку на профиль. Пароль не нужен.',
            style: TextStyle(color: AppColors.secondary)),
        const SizedBox(height: 12),
        TextField(
          controller: nick,
          autocorrect: false,
          textInputAction: TextInputAction.search,
          decoration: const InputDecoration(labelText: 'Ник или ссылка', border: OutlineInputBorder()),
          onSubmitted: (_) => _find(),
        ),
        const SizedBox(height: 12),
        FilledButton(onPressed: _find, child: Text(busy ? 'Секунду…' : 'Найти')),
        if (error != null) _error(error!),
        if (users != null && users!.isEmpty) _error('Такого ника нет'),
        const SizedBox(height: 8),
        for (final u in users ?? const <AninetUser>[])
          ListTile(
            leading: ClipOval(child: SizedBox(width: 40, height: 40, child: NetImage(u.image))),
            title: Text(u.name),
            onTap: () => _open(u),
          ),
      ]);

  Widget _error(String text) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Text(text, style: const TextStyle(color: Colors.redAccent)),
      );

  Widget _lists() {
    final chosen = _in.matches.where((m) => m.on).length;
    final started = _in.searching || _in.done > 0;
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text(_in.user!.name, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
            TextButton(onPressed: _in.reset, child: const Text('Другой ник')),
          ]),
          Text(
            'Просмотрено ${_count(WatchStatus.completed)} · в планах ${_count(WatchStatus.planned)} · брошено ${_count(WatchStatus.dropped)}',
            style: const TextStyle(color: AppColors.secondary),
          ),
          const SizedBox(height: 12),
          if (started) ...[
            LinearProgressIndicator(value: _in.done / _in.total, color: AppColors.accent, backgroundColor: AppColors.card),
            const SizedBox(height: 6),
            Text(
              _in.searching
                  ? 'Ищу на сайте: ${_in.done} из ${_in.total}. Экран можно закрыть, поиск продолжится'
                  : _in.finished
                      ? 'Нашлось ${_in.total - _in.missing.length} из ${_in.total}. Сезоны одного аниме собраны вместе'
                      : 'Остановлено на ${_in.done} из ${_in.total}',
              style: const TextStyle(color: AppColors.secondary, fontSize: 13),
            ),
            const SizedBox(height: 10),
          ],
          if (_in.searching)
            OutlinedButton(onPressed: _in.stop, child: const Text('Остановить'))
          else if (!_in.finished)
            FilledButton(onPressed: _in.search, child: Text(started ? 'Искать дальше' : 'Найти их в Vzor')),
          if (!_in.searching && chosen > 0)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: FilledButton(onPressed: _apply, child: Text('Добавить в «Моё»: $chosen')),
            ),
        ]),
      ),
      Expanded(
        child: CustomScrollView(slivers: [
          SliverList.builder(itemCount: _in.matches.length, itemBuilder: (_, i) => _match(_in.matches[i])),
          if (_in.missing.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 6),
                child: Text('На сайте не нашлось: ${_in.missing.length}', style: const TextStyle(fontWeight: FontWeight.bold)),
              ),
            ),
            SliverList.builder(
              itemCount: _in.missing.length,
              itemBuilder: (_, i) => Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 3),
                child: Text(_in.missing[i].name, style: const TextStyle(color: AppColors.secondary, fontSize: 13)),
              ),
            ),
          ],
          const SliverToBoxAdapter(child: SizedBox(height: 24)),
        ]),
      ),
    ]);
  }

  Widget _match(AninetMatch m) => CheckboxListTile(
        value: m.on,
        onChanged: (v) => setState(() => m.on = v == true),
        secondary: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(width: 38, height: 56, child: NetImage(m.media.poster, fallback: m.media.thumb)),
        ),
        title: Text(m.media.title),
        subtitle: Row(children: [
          Icon(m.status.icon, color: m.status.color, size: 14),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              [m.status.title, if (m.stars > 0) '★ ${m.stars}', if (m.titles.length > 1) 'частей в AniNet: ${m.titles.length}'].join(' · '),
              style: const TextStyle(color: AppColors.secondary, fontSize: 12),
            ),
          ),
        ]),
      );
}

/// The button of "Моё".
class AninetButton extends StatelessWidget {
  const AninetButton({super.key});

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: 'Перенести из AniNet',
        icon: Image.asset('assets/aninet.png', width: 26, height: 26, filterQuality: FilterQuality.medium),
        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AninetScreen())),
      );
}

/// Import-from button: shows a menu of sources (AniNet now, more later).
class ImportButton extends StatelessWidget {
  const ImportButton({super.key});

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
        tooltip: 'Перенести из',
        icon: const Icon(Icons.download_for_offline_outlined),
        color: Theme.of(context).colorScheme.surface,
        itemBuilder: (_) => [
          PopupMenuItem<String>(
            value: 'aninet',
            child: Row(children: [
              Image.asset('assets/aninet.png', width: 22, height: 22, filterQuality: FilterQuality.medium),
              const SizedBox(width: 10),
              const Text('AniNet'),
            ]),
          ),
        ],
        onSelected: (src) {
          if (src == 'aninet') {
            Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AninetScreen()));
          }
        },
      );
}
