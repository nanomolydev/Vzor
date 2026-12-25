import 'dart:convert';

import 'account.dart';
import 'diag.dart';

/// One comment under a title (supabase/social.sql).
class Comment {
  Comment.fromJson(Map<String, dynamic> j)
      : id = (j['id'] as num).toInt(),
        user = '${j['user'] ?? ''}',
        body = '${j['body'] ?? ''}',
        spoiler = j['spoiler'] == true,
        season = (j['season'] as num?)?.toInt(),
        episode = (j['episode'] as num?)?.toInt(),
        spoilerVotes = (j['spoiler_votes'] as num?)?.toInt() ?? 0,
        abuseVotes = (j['abuse_votes'] as num?)?.toInt() ?? 0,
        created = DateTime.fromMillisecondsSinceEpoch(((j['created'] as num?)?.toInt() ?? 0) * 1000),
        nick = '${j['nick'] ?? ''}',
        avatar = '${j['avatar'] ?? ''}',
        mine = j['mine'] == true,
        stars = (j['stars'] as num?)?.toInt() ?? 0,
        parent = (j['parent'] as num?)?.toInt(),
        replies = (j['replies'] as num?)?.toInt() ?? 0,
        reactions = {
          for (final e in ((j['reactions'] as Map?) ?? const {}).entries) '${e.key}': (e.value as num).toInt()
        },
        myReaction = j['my_reaction'] as String?,
        flags = {for (final f in (j['flags'] as List? ?? const [])) '$f'};

  /// The thread's first comment this one answers (null: it starts a thread).
  final int? parent;
  int replies;

  /// Emoji → how many put it; changed in place when the viewer reacts.
  final Map<String, int> reactions;
  String? myReaction;

  /// The author's own mark of the title, 1-10 (0: none).
  final int stars;

  final int id;
  final String user, body, nick, avatar;
  final bool spoiler, mine;
  final int? season, episode;
  final int spoilerVotes, abuseVotes;
  final DateTime created;

  /// What this viewer marked: 'spoiler', 'abuse'.
  final Set<String> flags;

  /// Two viewers' marks make a comment a spoiler for everyone, like the author's own mark.
  bool get blurred => spoiler || spoilerVotes >= 2 || flags.contains('spoiler');

  /// Three abuse marks fold it away behind a tap.
  bool get folded => abuseVotes >= 3 || flags.contains('abuse');
}

class CommentError implements Exception {
  CommentError(this.message);
  final String message;
  @override
  String toString() => message;
}

class Comments {
  /// The title's key: the site's number in its page address ("/43309-pacany.html" → "kinogo:43309"),
  /// so a new site address keeps the comments. Null when the address has no number.
  static String? key(String url) {
    final m = RegExp(r'/(\d{1,10})-[^/]*\.html').firstMatch(url);
    return m == null ? null : 'kinogo:${m.group(1)}';
  }

  /// One page, newest first; [before] is the last id of the page before.
  static Future<({int total, List<Comment> items})> page(String media, {int? before}) async {
    final r = await Account.shared.api('/rest/v1/rpc/comments_page', 'POST',
        body: {'p_media': media, 'p_before': before, 'p_limit': 20});
    if (r.status < 200 || r.status >= 300) {
      Diag.log('comments', 'page-failed', {'status': r.status, 'body': r.body});
      throw CommentError(r.status == 404 ? 'Комментарии на этом сервере не включены' : 'Не удалось загрузить комментарии');
    }
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    return (
      total: (j['total'] as num?)?.toInt() ?? 0,
      items: [for (final c in (j['items'] as List? ?? const [])) Comment.fromJson(Map<String, dynamic>.from(c as Map))],
    );
  }

  /// The reactions one can put (the server takes only these).
  static const emoji = ['👍', '❤️', '😂', '😮', '😢', '🔥', '👎'];

  /// Links of any kind, also written around a filter ("site . ru", "site точка ру"); the server
  /// refuses them too, this only says so at once.
  static final linkRe = RegExp(
      r'(https?://|www\.|t\.me/|telegram\.me|wa\.me|vk\.(com|cc|me)/|bit\.ly|clck\.ru|[a-zа-яё0-9-]{2,} *(\.|\(dot\)|\[dot\]| точка ) *(ru|ру|рф|com|ком|net|org|su|io|me|cc|tv|xyz|top|online|site|club|shop|pro|info|biz|link|live|fun|app|store|vip|bet|casino|porn|sex|xxx|ly|gg|to|ws|ua|kz|by|uz)(?![a-zа-яё0-9]))',
      caseSensitive: false);

  /// Answers in a thread, oldest first; [after] is the last one already shown.
  static Future<List<Comment>> replies(int parent, {int? after}) async {
    final r = await Account.shared.api('/rest/v1/rpc/comment_replies', 'POST',
        body: {'p_parent': parent, 'p_after': after, 'p_limit': 20});
    if (r.status < 200 || r.status >= 300) {
      Diag.log('comments', 'replies-failed', {'status': r.status, 'body': r.body});
      throw CommentError('Не удалось загрузить ответы');
    }
    return [for (final c in jsonDecode(r.body) as List) Comment.fromJson(Map<String, dynamic>.from(c as Map))];
  }

  /// Puts [emoji] on a comment (null: takes the viewer's reaction back); the new counts.
  static Future<Map<String, int>> react(int id, String? emoji) async {
    final r = await Account.shared.api('/rest/v1/rpc/comment_react', 'POST',
        needSession: true, body: {'p_comment': id, 'p_emoji': emoji ?? ''});
    if (r.status < 200 || r.status >= 300) throw CommentError(_message(r.body) ?? 'Не получилось');
    return {for (final e in (jsonDecode(r.body) as Map? ?? const {}).entries) '${e.key}': (e.value as num).toInt()};
  }

  static Future<void> post(String media, String body,
      {bool spoiler = false, int? season, int? episode, int? parent}) async {
    if (linkRe.hasMatch(body)) throw CommentError('Ссылки в комментариях нельзя');
    final r = await Account.shared.api('/rest/v1/comments', 'POST',
        needSession: true,
        body: {
          'media': media,
          'body': body.trim(),
          'spoiler': spoiler,
          'season': season,
          'episode': episode,
          if (parent != null) 'parent_id': parent,
        },
        headers: {'Prefer': 'return=minimal'});
    if (r.status < 200 || r.status >= 300) {
      Diag.log('comments', 'post-failed', {'status': r.status, 'body': r.body});
      throw CommentError(_message(r.body) ?? 'Не удалось отправить комментарий');
    }
    Diag.log('comments', 'posted', {'media': media, 'spoiler': spoiler});
  }

  static Future<void> delete(int id) async {
    final r = await Account.shared.api('/rest/v1/comments?id=eq.$id', 'DELETE', needSession: true, headers: {'Prefer': 'return=minimal'});
    if (r.status < 200 || r.status >= 300) throw CommentError('Не удалось удалить');
  }

  /// Marks someone else's comment ([kind] 'spoiler' or 'abuse'), or takes the mark back.
  static Future<void> flag(int id, String kind, bool on) async {
    final r = on
        ? await Account.shared.api('/rest/v1/comment_flags', 'POST',
            needSession: true, body: {'comment_id': id, 'kind': kind}, headers: {'Prefer': 'return=minimal'})
        : await Account.shared.api('/rest/v1/comment_flags?comment_id=eq.$id&kind=eq.$kind', 'DELETE',
            needSession: true, headers: {'Prefer': 'return=minimal'});
    if (r.status == 409) return; // already marked
    if (r.status < 200 || r.status >= 300) throw CommentError(_message(r.body) ?? 'Не получилось');
  }

  /// The server's own words for refusals it explains (too often, a day's limit).
  static String? _message(String body) {
    try {
      final m = '${(jsonDecode(body) as Map)['message'] ?? ''}';
      return RegExp(r'[А-Яа-яЁё]').hasMatch(m) ? m : null;
    } catch (_) {
      return null;
    }
  }
}
