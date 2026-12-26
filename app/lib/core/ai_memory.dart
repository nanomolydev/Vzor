import 'dart:convert';

import 'account.dart' show Supabase;
import 'diag.dart';
import 'net.dart';

/// A film people chose ([score] > 0) or turned down (< 0) for a request of nearly the same meaning.
class AiHint {
  const AiHint({required this.ru, required this.orig, required this.year, required this.score});
  final String ru, orig;
  final int? year;
  final int score;
}

/// What people looked for and which film turned out right, shared by everyone and nameless. Compared
/// by meaning (gte-small, pgvector), so a request must be in English: the model gives every Russian
/// text nearly the same numbers.
class AiMemory {
  AiMemory._();

  static Map<String, String> get _headers => {
        'Authorization': 'Bearer ${Supabase.anonKey}',
        'apikey': Supabase.anonKey,
        'Content-Type': 'application/json',
      };

  static Future<String?> _post(String path, Object body) async {
    try {
      final r = await Net.post('${Supabase.url}$path', headers: _headers, body: jsonEncode(body), timeout: const Duration(seconds: 8));
      if (r.status >= 200 && r.status < 300) return r.body;
      Diag.log('ai_mem', 'refused', {'path': path, 'status': r.status});
    } catch (e) {
      Diag.log('ai_mem', 'failed', {'path': path, 'error': '$e'});
    }
    return null;
  }

  static Future<List<double>?> embed(String english) async {
    final body = await _post('/functions/v1/embed', {'text': english});
    if (body == null) return null;
    try {
      return [for (final x in (jsonDecode(body) as Map)['embedding'] as List) (x as num).toDouble()];
    } catch (_) {
      return null;
    }
  }

  static Future<List<AiHint>> near(List<double> vec) async {
    final body = await _post('/rest/v1/rpc/ai_near', {'qvec': vec, 'lim': 12});
    if (body == null) return const [];
    try {
      return [
        for (final r in (jsonDecode(body) as List).whereType<Map>())
          AiHint(ru: '${r['film_ru']}', orig: '${r['film_orig'] ?? ''}', year: r['film_year'] as int?, score: (r['score'] as num).toInt()),
      ];
    } catch (_) {
      return const [];
    }
  }

  static Future<void> learn(String english, List<double> vec, {required bool liked, required List<AiHint> films}) async {
    if (films.isEmpty) return;
    final ok = await _post('/rest/v1/rpc/ai_learn', {
      'q': english,
      'qvec': vec,
      'liked': liked,
      'films': [for (final f in films.take(12)) {'ru': f.ru, 'orig': f.orig, 'year': f.year}],
    });
    if (ok != null) Diag.log('ai_mem', 'learned', {'q': english, 'liked': liked, 'films': films.length});
  }
}
