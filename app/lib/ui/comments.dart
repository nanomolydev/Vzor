import 'dart:ui' show ImageFilter;

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../core/account.dart';
import '../core/comments.dart';
import '../core/library.dart';
import 'avatar.dart';
import 'library_screen.dart' show AccountScreen;
import 'widgets.dart';

/// Comments under a title: threads newest first, 20 at a time, answers under each thread behind
/// a "N ответов" button, emoji reactions. Spoilers (the author's mark, or two viewers' marks) are
/// blurred until tapped; comments with three complaints are folded away.
class CommentsSection extends StatefulWidget {
  const CommentsSection({super.key, required this.url});
  final String url;

  @override
  State<CommentsSection> createState() => _CommentsSectionState();
}

/// The answers of one thread, as far as they were opened.
class _Thread {
  final items = <Comment>[];
  bool open = false, loading = false, more = true;
  String? error;
}

class _CommentsSectionState extends State<CommentsSection> {
  late final String? media = Comments.key(widget.url);
  final items = <Comment>[];
  final threads = <int, _Thread>{};
  final shown = <int>{};
  int total = 0;
  bool loading = false, more = true;
  String? error;

  /// The thread being answered (its first comment's id); the field shows under that thread.
  int? replyTo;
  final replyText = TextEditingController();
  final replyFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    _load(first: true);
  }

  @override
  void dispose() {
    replyText.dispose();
    replyFocus.dispose();
    super.dispose();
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

  Future<void> _loadReplies(Comment root, {bool fresh = false}) async {
    final t = threads.putIfAbsent(root.id, _Thread.new);
    if (t.loading) return;
    setState(() {
      t.open = true;
      t.loading = true;
      t.error = null;
    });
    try {
      final got = await Comments.replies(root.id, after: fresh || t.items.isEmpty ? null : t.items.last.id);
      if (!mounted) return;
      setState(() {
        if (fresh) t.items.clear();
        t.items.addAll(got);
        t.more = got.length >= 20;
      });
    } catch (e) {
      if (mounted) setState(() => t.error = '$e');
    }
    if (mounted) setState(() => t.loading = false);
  }

  /// Where the viewer is in a series, saved with the comment.
  EpisodeRef? get _at => WatchHistory.shared.entry(widget.url)?.episode;

  /// Sends [body]; null when it went, else the reason it didn't.
  Future<String?> _send(String body, {required bool spoiler, int? parent}) async {
    final m = media;
    if (m == null || body.trim().isEmpty) return null;
    try {
      final at = _at;
      // Number like "5" (some sites write "5-6": the first is kept).
      final ep = int.tryParse(RegExp(r'\d+').firstMatch(at?.number ?? '')?.group(0) ?? '');
      final series = at != null && !at.isMovie;
      await Comments.post(m, body, spoiler: spoiler, season: series ? at.season : null, episode: series ? ep : null, parent: parent);
      if (parent == null) {
        await _load(first: true);
      } else {
        final root = items.where((c) => c.id == parent).firstOrNull;
        if (root != null) {
          root.replies++;
          await _loadReplies(root, fresh: true);
        }
        setState(() => total++);
      }
      return null;
    } catch (e) {
      return '$e';
    }
  }

  Future<void> _react(Comment c, String emoji) async {
    if (Account.shared.session == null) return _signIn();
    final before = c.myReaction;
    final next = before == emoji ? null : emoji;
    // At once on screen; the server's counts replace these when it answers.
    setState(() {
      if (before != null) c.reactions.update(before, (n) => n - 1);
      if (next != null) c.reactions.update(next, (n) => n + 1, ifAbsent: () => 1);
      c.reactions.removeWhere((_, n) => n <= 0);
      c.myReaction = next;
    });
    try {
      final counts = await Comments.react(c.id, next);
      if (mounted) {
        setState(() => c.reactions
          ..clear()
          ..addAll(counts));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => c.myReaction = before);
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  Future<void> _act(Comment c, String what) async {
    try {
      if (what == 'delete') {
        if (c.parent == null && c.replies > 0) {
          final ok = await showDialog<bool>(
            context: context,
            builder: (d) => AlertDialog(
              title: const Text('Удалить комментарий?'),
              content: Text('Вместе с ним удалятся ответы: ${c.replies}.'),
              actions: [
                TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Отмена')),
                TextButton(onPressed: () => Navigator.pop(d, true), child: const Text('Удалить')),
              ],
            ),
          );
          if (ok != true) return;
        }
        await Comments.delete(c.id);
      } else {
        await Comments.flag(c.id, what, !c.flags.contains(what));
      }
      final root = c.parent == null ? null : items.where((x) => x.id == c.parent).firstOrNull;
      if (root != null) {
        if (what == 'delete') root.replies--;
        await _loadReplies(root, fresh: true);
      } else {
        await _load(first: true);
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  void _signIn() => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AccountScreen()));

  /// Opens the answer field under [root]'s thread; answering an answer starts with its author's nick.
  void _reply(Comment root, Comment to) {
    if (Account.shared.session == null) return _signIn();
    setState(() {
      replyTo = root.id;
      replyText.text = to.id == root.id || to.nick.isEmpty ? '' : '${to.nick}, ';
      replyText.selection = TextSelection.collapsed(offset: replyText.text.length);
    });
    if (!(threads[root.id]?.open ?? false) && root.replies > 0) _loadReplies(root);
    WidgetsBinding.instance.addPostFrameCallback((_) => replyFocus.requestFocus());
  }

  @override
  Widget build(BuildContext context) {
    if (media == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: Listenable.merge([Account.shared, Library.shared]),
      builder: (context, _) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(total > 0 ? 'Комментарии $total' : 'Комментарии', style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        if (Account.shared.session == null)
          OutlinedButton.icon(
            onPressed: _signIn,
            icon: const Icon(CupertinoIcons.person, size: 18),
            label: const Text('Войди, чтобы писать комментарии'),
          )
        else
          _Composer(hint: 'Что думаешь?', at: _at, onSend: (b, sp) => _send(b, spoiler: sp)),
        const SizedBox(height: 8),
        for (final c in items) _thread(c),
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

  Widget _thread(Comment root) {
    final t = threads[root.id];
    final open = t?.open ?? false;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _comment(root, root),
      if (root.replies > 0 || replyTo == root.id)
        Padding(
          padding: const EdgeInsets.only(left: 46),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (root.replies > 0)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6), visualDensity: VisualDensity.compact),
                  onPressed: () => open ? setState(() => t!.open = false) : _loadReplies(root, fresh: true),
                  icon: Icon(open ? CupertinoIcons.chevron_up : CupertinoIcons.chevron_down, size: 14),
                  label: Text(open ? 'Скрыть ответы' : _repliesLabel(root.replies)),
                ),
              ),
            if (open) ...[
              for (final r in t!.items) _comment(r, root, small: true),
              if (t.loading)
                const Padding(padding: EdgeInsets.all(8), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
              else if (t.error != null)
                Text(t.error!, style: const TextStyle(color: AppColors.secondary))
              else if (t.more && t.items.length < root.replies)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(onPressed: () => _loadReplies(root), child: const Text('Ещё ответы')),
                ),
            ],
            if (replyTo == root.id)
              Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 8),
                child: _Composer(
                  hint: 'Ответ для ${root.nick.isEmpty ? 'зрителя' : root.nick}',
                  controller: replyText,
                  focus: replyFocus,
                  small: true,
                  onCancel: () => setState(() => replyTo = null),
                  onSend: (b, sp) async {
                    final err = await _send(b, spoiler: sp, parent: root.id);
                    if (err == null && mounted) setState(() => replyTo = null);
                    return err;
                  },
                ),
              ),
          ]),
        ),
    ]);
  }

  static String _repliesLabel(int n) {
    final d = n % 10, h = n % 100;
    final w = d == 1 && h != 11
        ? 'ответ'
        : d >= 2 && d <= 4 && (h < 12 || h > 14)
            ? 'ответа'
            : 'ответов';
    return '$n $w';
  }

  Widget _comment(Comment c, Comment root, {bool small = false}) {
    final open = shown.contains(c.id) || c.mine;
    final hide = c.folded && !open;
    final blur = c.blurred && !open;
    final name = c.nick.isEmpty ? 'Зритель' : c.nick;
    // One's own mark as it is on this device: the server learns of it with the next sync.
    final stars = c.mine ? Library.shared.stars(widget.url) : c.stars;
    Widget body = Text(c.body, style: const TextStyle(height: 1.4));
    if (hide) {
      body = const Text('Скрыт по жалобам. Нажми, чтобы показать',
          style: TextStyle(color: AppColors.secondary, fontStyle: FontStyle.italic));
    } else if (blur) {
      body = ClipRRect(
        borderRadius: BorderRadius.circular(8),
        child: Stack(children: [
          ImageFiltered(imageFilter: ImageFilter.blur(sigmaX: 8, sigmaY: 8), child: body),
          Positioned.fill(
            child: Container(
              color: const Color(0x33000000),
              alignment: Alignment.center,
              child: const Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(CupertinoIcons.eye_slash_fill, size: 15, color: Colors.white70),
                SizedBox(width: 6),
                Text('Спойлер, нажми чтобы прочитать', style: TextStyle(fontSize: 12, color: Colors.white70)),
              ]),
            ),
          ),
        ]),
      );
    }
    return Padding(
      padding: EdgeInsets.symmetric(vertical: small ? 5 : 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Avatar(avatar: c.avatar, nick: c.nick, uid: c.user, size: small ? 28 : 36),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 8, runSpacing: 2, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text(name, style: const TextStyle(fontWeight: FontWeight.w600)),
              if (stars > 0)
                Tooltip(
                  message: 'Оценка автора: $stars из 10',
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(CupertinoIcons.star_fill, size: 13, color: Colors.amber),
                    const SizedBox(width: 3),
                    Text('$stars из 10', style: const TextStyle(color: Colors.amber, fontSize: 12, fontWeight: FontWeight.w600)),
                  ]),
                ),
              Text(_ago(c.created), style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
              if (c.season != null && c.season! > 0)
                _tag('${c.season} сезон, ${c.episode ?? 0} серия'),
              if (c.blurred && open) _tag('спойлер', color: Colors.orangeAccent),
            ]),
            const SizedBox(height: 4),
            GestureDetector(onTap: hide || blur ? () => setState(() => shown.add(c.id)) : null, child: body),
            const SizedBox(height: 4),
            _actions(c, root),
          ]),
        ),
        _menu(c),
      ]),
    );
  }

  Widget _tag(String text, {Color color = AppColors.secondary}) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        decoration: BoxDecoration(border: Border.all(color: color.withValues(alpha: .5)), borderRadius: BorderRadius.circular(4)),
        child: Text(text, style: TextStyle(fontSize: 11, color: color)),
      );

  /// The reactions under a comment (tap one to add or take yours back), a button to pick another,
  /// and "Ответить".
  Widget _actions(Comment c, Comment root) {
    final counts = c.reactions.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    return Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
      for (final e in counts)
        InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => _react(c, e.key),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: c.myReaction == e.key ? AppColors.accent.withValues(alpha: .25) : AppColors.card,
              border: Border.all(color: c.myReaction == e.key ? AppColors.accent : Colors.transparent),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Text('${e.key} ${e.value}', style: const TextStyle(fontSize: 13)),
          ),
        ),
      PopupMenuButton<String>(
        tooltip: 'Реакция',
        color: AppColors.card,
        padding: EdgeInsets.zero,
        onSelected: (e) => _react(c, e),
        itemBuilder: (ctx) => [
          PopupMenuItem<String>(
            enabled: false,
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              for (final e in Comments.emoji)
                InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => Navigator.pop(ctx, e),
                  child: Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: c.myReaction == e ? AppColors.accent.withValues(alpha: .3) : null,
                      shape: BoxShape.circle,
                    ),
                    child: Text(e, style: const TextStyle(fontSize: 22)),
                  ),
                ),
            ]),
          ),
        ],
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(14)),
          child: const Icon(CupertinoIcons.smiley, size: 17, color: AppColors.secondary),
        ),
      ),
      InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => _reply(root, c),
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          child: Text('Ответить', style: TextStyle(color: AppColors.secondary, fontSize: 13, fontWeight: FontWeight.w600)),
        ),
      ),
    ]);
  }

  Widget _menu(Comment c) {
    if (Account.shared.session == null) return const SizedBox(width: 8);
    return PopupMenuButton<String>(
      icon: const Icon(CupertinoIcons.ellipsis, size: 18, color: AppColors.secondary),
      padding: EdgeInsets.zero,
      color: AppColors.card,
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

/// The field for a comment or an answer, with the spoiler switch and the send button.
class _Composer extends StatefulWidget {
  const _Composer({
    required this.hint,
    required this.onSend,
    this.at,
    this.controller,
    this.focus,
    this.small = false,
    this.onCancel,
  });
  final String hint;

  /// Sends the text with the spoiler mark; returns the reason when it didn't go.
  final Future<String?> Function(String body, bool spoiler) onSend;
  final EpisodeRef? at;
  final TextEditingController? controller;
  final FocusNode? focus;
  final bool small;
  final VoidCallback? onCancel;

  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  late final text = widget.controller ?? TextEditingController();
  bool spoiler = false, sending = false;
  String? error;

  Future<void> _send() async {
    final body = text.text.trim();
    if (body.isEmpty || sending) return;
    setState(() {
      sending = true;
      error = null;
    });
    final err = await widget.onSend(body, spoiler);
    if (!mounted) return;
    setState(() {
      sending = false;
      error = err;
      if (err == null) {
        text.clear();
        spoiler = false;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final at = widget.at;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 6, 6),
      decoration: BoxDecoration(color: AppColors.card, borderRadius: BorderRadius.circular(14)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 2), child: Avatar.mine(size: widget.small ? 26 : 32)),
          const SizedBox(width: 10),
          Expanded(
            child: TextField(
              controller: text,
              focusNode: widget.focus,
              minLines: 1,
              maxLines: 6,
              maxLength: 1000,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(hintText: widget.hint, border: InputBorder.none, counterText: '', isDense: true),
            ),
          ),
        ]),
        const SizedBox(height: 6),
        Row(children: [
          // The spoiler switch: a pill that lights up when on.
          InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => setState(() => spoiler = !spoiler),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: spoiler ? Colors.orange.withValues(alpha: .2) : Colors.transparent,
                border: Border.all(color: spoiler ? Colors.orangeAccent : Colors.white24),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(spoiler ? CupertinoIcons.eye_slash_fill : CupertinoIcons.eye_slash,
                    size: 15, color: spoiler ? Colors.orangeAccent : AppColors.secondary),
                const SizedBox(width: 6),
                Text(spoiler ? 'Спойлер: будет скрыт' : 'Спойлер',
                    style: TextStyle(fontSize: 13, color: spoiler ? Colors.orangeAccent : AppColors.secondary)),
              ]),
            ),
          ),
          if (at != null && !at.isMovie && !widget.small) ...[
            const SizedBox(width: 10),
            Flexible(
              child: Text('ты на ${at.season} сезоне, ${at.number} серии',
                  overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
            ),
          ],
          const Spacer(),
          if (widget.onCancel != null)
            TextButton(onPressed: widget.onCancel, child: const Text('Отмена')),
          IconButton(
            tooltip: 'Отправить',
            onPressed: sending || text.text.trim().isEmpty ? null : _send,
            icon: sending
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(CupertinoIcons.paperplane_fill, color: AppColors.accent),
          ),
        ]),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 6),
            child: Text(error!, style: const TextStyle(color: Colors.redAccent, fontSize: 13)),
          ),
      ]),
    );
  }
}
