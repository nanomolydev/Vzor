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
        flags = {for (final f in (j['flags'] as List? ?? const [])) '$f'};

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

  static Future<void> post(String media, String body, {bool spoiler = false, int? season, int? episode}) async {
    final r = await Account.shared.api('/rest/v1/comments', 'POST',
        needSession: true,
        body: {'media': media, 'body': body.trim(), 'spoiler': spoiler, 'season': season, 'episode': episode},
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
