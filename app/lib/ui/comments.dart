import 'dart:ui' show ImageFilter;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../core/account.dart';
import '../core/comments.dart';
import '../core/library.dart';
import 'avatar.dart';
import 'library_screen.dart' show AccountScreen;
import 'widgets.dart';

/// Comments under a title: newest first, 20 at a time. Spoilers (marked by the author, or by two
/// viewers) are blurred until tapped; comments with three abuse marks are folded away.
class CommentsSection extends StatefulWidget {
  const CommentsSection({super.key, required this.url});
  final String url;

  @override
  State<CommentsSection> createState() => _CommentsSectionState();
}

class _CommentsSectionState extends State<CommentsSection> {
  late final String? media = Comments.key(widget.url);
  final items = <Comment>[];
  final shown = <int>{};
  final text = TextEditingController();
  int total = 0;
  bool loading = false, more = true, sending = false, spoiler = false;
  String? error, sendError;

  @override
  void initState() {
    super.initState();
    _load(first: true);
  }

  Future<void> _load({bool first = false}) async {
    final m = media;
    if (m == null || loading) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final p = await Comments.page(m, before: first || items.isEmpty ? null : items.last.id);
      if (!mounted) return;
      setState(() {
        if (first) items.clear();
        items.addAll(p.items);
        total = p.total;
        more = p.items.length >= 20;
      });
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    }
    if (mounted) setState(() => loading = false);
  }

  /// Where the viewer is in a series, saved with the comment.
  EpisodeRef? get _at => WatchHistory.shared.entry(widget.url)?.episode;

  Future<void> _send() async {
    final m = media;
    final body = text.text.trim();
    if (m == null || body.isEmpty || sending) return;
    setState(() {
      sending = true;
      sendError = null;
    });
    try {
      final at = _at;
      // Number like "5" (some sites write "5-6": the first is kept).
      final ep = int.tryParse(RegExp(r'\d+').firstMatch(at?.number ?? '')?.group(0) ?? '');
      await Comments.post(m, body,
          spoiler: spoiler, season: at == null || at.isMovie ? null : at.season, episode: at == null || at.isMovie ? null : ep);
      text.clear();
      spoiler = false;
      await _load(first: true);
    } catch (e) {
      if (mounted) setState(() => sendError = '$e');
    }
    if (mounted) setState(() => sending = false);
  }

  Future<void> _act(Comment c, String what) async {
    try {
      if (what == 'delete') {
        await Comments.delete(c.id);
      } else {
        await Comments.flag(c.id, what, !c.flags.contains(what));
      }
      await _load(first: true);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (media == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Account.shared,
      builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(total > 0 ? 'Комментарии $total' : 'Комментарии',
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        _composer(),
        const SizedBox(height: 8),
        for (final c in items) _comment(c),
        if (error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(children: [
              Expanded(child: Text(error!, style: const TextStyle(color: AppColors.secondary))),
              TextButton(onPressed: () => _load(first: items.isEmpty), child: const Text('Ещё раз')),
            ]),
          )
        else if (loading)
          const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
        else if (items.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 12),
            child: Text('Пока никто не написал. Будь первым.', style: TextStyle(color: AppColors.secondary)),
          )
        else if (more)
          Center(child: TextButton(onPressed: _load, child: const Text('Показать ещё'))),
      ]),
    );
  }

  Widget _composer() {
    if (Account.shared.session == null) {
      return OutlinedButton.icon(
        onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AccountScreen())),
        icon: const Icon(CupertinoIcons.person, size: 18),
        label: const Text('Войди, чтобы писать комментарии'),
      );
    }
    final at = _at;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
      decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(14)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 4), child: Avatar.mine(size: 32)),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: text,
              minLines: 1,
              maxLines: 6,
              maxLength: 1000,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: 'Что думаешь?',
                border: InputBorder.none,
                counterText: '',
                isDense: true,
              ),
            ),
          ),
        ]),
        Row(children: [
          Checkbox(value: spoiler, visualDensity: VisualDensity.compact, onChanged: (v) => setState(() => spoiler = v == true)),
          GestureDetector(onTap: () => setState(() => spoiler = !spoiler), child: const Text('Спойлер')),
          if (at != null && at.season > 0) ...[
            const SizedBox(width: 10),
            Flexible(
              child: Text('ты на ${at.season} сезоне, ${at.number} серии',
                  overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
            ),
          ],
          const Spacer(),
          IconButton(
            tooltip: 'Отправить',
            onPressed: sending || text.text.trim().isEmpty ? null : _send,
            icon: sending
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(CupertinoIcons.paperplane_fill, color: AppColors.accent),
          ),
        ]),
        if (sendError != null)
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 6),
            child: Text(sendError!, style: const TextStyle(color: Colors.redAccent, fontSize: 13)),
          ),
      ]),
    );
  }

  Widget _comment(Comment c) {
    final open = shown.contains(c.id) || c.mine;
    final hide = c.folded && !open;
    final blur = c.blurred && !open;
    final name = c.nick.isEmpty ? 'Зритель' : c.nick;
    Widget body = Text(c.body, style: const TextStyle(height: 1.4));
    if (hide) {
      body = const Text('Скрыт по жалобам. Нажми, чтобы показать', style: TextStyle(color: AppColors.secondary, fontStyle: FontStyle.italic));
    } else if (blur) {
      body = Stack(children: [
        ImageFiltered(imageFilter: ImageFilter.blur(sigmaX: 7, sigmaY: 7), child: body),
        Positioned.fill(
          child: Center(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(20)),
              child: const Text('Спойлер: нажми, чтобы показать', style: TextStyle(fontSize: 12)),
            ),
          ),
        ),
      ]);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Avatar(avatar: c.avatar, nick: c.nick, uid: c.user, size: 36),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(
                child: Text(name, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              const SizedBox(width: 8),
              Text(_ago(c.created), style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
              if (c.season != null && c.season! > 0) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(border: Border.all(color: Colors.white24), borderRadius: BorderRadius.circular(4)),
                  child: Text('${c.season} сезон, ${c.episode ?? 0} серия',
                      style: const TextStyle(fontSize: 11, color: AppColors.secondary)),
                ),
              ],
            ]),
            const SizedBox(height: 4),
            GestureDetector(
              onTap: hide || blur ? () => setState(() => shown.add(c.id)) : null,
              child: body,
            ),
          ]),
        ),
        _menu(c),
      ]),
    );
  }

  Widget _menu(Comment c) {
    if (Account.shared.session == null) return const SizedBox(width: 8);
    return PopupMenuButton<String>(
      icon: const Icon(CupertinoIcons.ellipsis, size: 18, color: AppColors.secondary),
      padding: EdgeInsets.zero,
      onSelected: (v) => _act(c, v),
      itemBuilder: (_) => c.mine
          ? const [PopupMenuItem(value: 'delete', child: Text('Удалить'))]
          : [
              PopupMenuItem(
                  value: 'spoiler', child: Text(c.flags.contains('spoiler') ? 'Это не спойлер (убрать отметку)' : 'Это спойлер')),
              PopupMenuItem(value: 'abuse', child: Text(c.flags.contains('abuse') ? 'Убрать жалобу' : 'Пожаловаться')),
            ],
    );
  }

  static String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inMinutes < 1) return 'только что';
    if (d.inMinutes < 60) return '${d.inMinutes} мин назад';
    if (d.inHours < 24) return '${d.inHours} ч назад';
    if (d.inDays < 30) return '${d.inDays} дн назад';
    const months = ['янв', 'фев', 'мар', 'апр', 'мая', 'июн', 'июл', 'авг', 'сен', 'окт', 'ноя', 'дек'];
    return '${t.day} ${months[t.month - 1]} ${t.year}';
  }
}
