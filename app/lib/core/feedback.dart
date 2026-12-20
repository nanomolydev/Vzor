import 'dart:convert';
import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';

import 'account.dart';
import 'diag.dart';
import 'build_info.dart';

enum FeedbackKind {
  bug('Сообщить о проблеме', 'Что случилось? Что ты делал перед этим, какой фильм или серия?'),
  idea('Предложить идею', 'Что добавить или сделать удобнее?');

  const FeedbackKind(this.title, this.hint);
  final String title;
  final String hint;
}

/// Sends bug reports and ideas to the `feedback` table in Supabase (insert-only for the app).
class FeedbackSender {
  static const _maxDiag = 300000;

  static DateTime? _lastSent;

  static Future<void> send({
    required FeedbackKind kind,
    required String message,
    String contact = '',
    bool attachDiagnostics = false,
  }) async {
    final last = _lastSent;
    if (last != null && DateTime.now().difference(last).inSeconds < 3) {
      throw Exception('Подожди несколько секунд перед следующим сообщением.');
    }
    final info = await PackageInfo.fromPlatform();
    String? diag;
    if (attachDiagnostics) {
      // Lines written before the log cut long texts (see Diag.short), cut here too.
      final all = (await Diag.export()).split('\n').map((l) => Diag.short(l, 2000) as String).join('\n');
      // Newest events matter most: keep the tail.
      diag = all.length > _maxDiag ? all.substring(all.length - _maxDiag) : all;
    }
    // Reports always go to the Vzor project, even when sync uses the user's own server.
    final session = Supabase.isCustom ? null : Account.shared.session;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
    try {
      final req = await client.postUrl(Uri.parse('${Supabase.defaultUrl}/rest/v1/feedback'));
      req.headers.set('apikey', Supabase.defaultKey);
      req.headers.set('Authorization', 'Bearer ${session?.accessToken ?? Supabase.defaultKey}');
      req.headers.set('Prefer', 'return=minimal');
      req.headers.contentType = ContentType.json;
      req.add(utf8.encode(jsonEncode({
        'kind': kind.name,
        'message': message.trim(),
        if (contact.trim().isNotEmpty) 'contact': contact.trim(),
        'app_version': withBuild('${info.version}+${info.buildNumber}'),
        'platform': '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
        if (diag != null) 'diagnostics': diag,
      })));
      final resp = await req.close().timeout(const Duration(seconds: 30));
      final body = await resp.transform(utf8.decoder).join();
      Diag.log('feedback', 'sent', {'kind': kind.name, 'status': resp.statusCode, 'diag': diag != null});
      if (resp.statusCode == 404 || body.contains('42P01')) {
        throw Exception('Приём сообщений ещё не настроен. Попробуй позже.');
      }
      if (body.contains('rate_limited')) {
        String? hint;
        try {
          hint = (jsonDecode(body) as Map)['hint'] as String?;
        } catch (_) {}
        throw Exception(hint ?? 'Слишком много сообщений. Попробуй позже.');
      }
      if (resp.statusCode < 200 || resp.statusCode >= 300) {
        throw Exception('Не удалось отправить (${resp.statusCode}). Попробуй позже.');
      }
      _lastSent = DateTime.now();
    } on SocketException {
      throw Exception('Нет интернета. Попробуй позже.');
    } finally {
      client.close();
    }
  }
}
