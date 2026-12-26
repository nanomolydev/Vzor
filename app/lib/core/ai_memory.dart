import 'dart:convert';
import 'dart:math';

import 'account.dart' show Supabase;
import 'diag.dart';
import 'net.dart';

/// A film the network suggested that the user actually tapped.
class AiHint {
  const AiHint({required this.filmRu, required this.filmOrig, required this.filmYear, required this.clicks});
  final String filmRu;
  final String filmOrig;
  final int? filmYear;
  final int clicks;
}

/// Stores every AI-search query and which results the user tapped, then uses
/// those signals (via pgvector cosine similarity) to surface better answers.
/// Anonymous: no user id, no account required.
class AiMemory {
  AiMemory._();

  static String get _base => '${Supabase.url}/functions/v1/embed';
  static String get _rest => '${Supabase.url}/rest/v1';
  static String get _key => Supabase.anonKey;

  static Map<String, String> get _h => {
        'Authorization': 'Bearer $_key',
        'apikey': _key,
        'Content-Type': 'application/json',
      };

  /// Embed [text] using the Supabase Edge Function (gte-small, 384 dims).
  static Future<List<double>?> _embed(String text) async {
    try {
      final r = await Net.post(_base,
          headers: {'Authorization': 'Bearer $_key', 'Content-Type': 'application/json'},
          body: jsonEncode({'text': text}),
          timeout: const Duration(seconds: 10));
      if (r.status != 200) return null;
      final v = (jsonDecode(r.body)['embedding'] as List?)?.cast<double>();
      return v;
    } catch (e) {
      Diag.log('ai_mem', 'embed_err', {'e': '$e'});
      return null;
    }
  }

  /// Find semantically similar past results, split into good (score>0) and bad (score<=0).
  static Future<({List<AiHint> good, List<AiHint> bad})> similar(String query, {int limit = 8}) async {
    final vec = await _embed(query);
    if (vec == null) return (good: <AiHint>[], bad: <AiHint>[]);
    try {
      final r = await Net.post('$_rest/rpc/ai_similar',
          headers: _h,
          body: jsonEncode({'qvec': vec, 'lim': limit}),
          timeout: const Duration(seconds: 8));
      if (r.status != 200) return (good: <AiHint>[], bad: <AiHint>[]);
      final rows = jsonDecode(r.body) as List;
      final good = <AiHint>[], bad = <AiHint>[];
      for (final row in rows) {
        final hint = AiHint(
          filmRu: row['film_ru'] as String,
          filmOrig: (row['film_orig'] as String?) ?? '',
          filmYear: row['film_year'] as int?,
          clicks: (row['score'] as num).toInt(),
        );
        if (hint.clicks > 0) good.add(hint); else bad.add(hint);
      }
      return (good: good, bad: bad);
    } catch (e) {
      Diag.log('ai_mem', 'similar_err', {'e': '$e'});
      return (good: <AiHint>[], bad: <AiHint>[]);
    }
  }

  /// Record that the shown films were NOT what the user wanted for this query.
  static Future<void> reject(String query, List<String> filmRus, List<String> filmOrigs, List<int?> filmYears) async {
    if (filmRus.isEmpty) return;
    try {
      await Net.post('$_rest/rpc/ai_reject',
          headers: _h,
          body: jsonEncode({
            'q': query,
            'film_rus': filmRus,
            'film_origs': filmOrigs,
            'film_years': filmYears,
          }),
          timeout: const Duration(seconds: 6));
    } catch (_) {}
  }

  /// Store the query embedding and seed each film with 0 clicks (upsert-safe).
  /// Call after results arrive so we don't block the first display.
  static Future<void> record(String query, List<String> filmRus, List<String> filmOrigs, List<int?> filmYears) async {
    final vec = await _embed(query);
    final rows = <Map<String, Object?>>[];
    for (var i = 0; i < filmRus.length; i++) {
      rows.add({
        'query': query,
        'embedding': vec,
        'film_ru': filmRus[i],
        'film_orig': filmOrigs[i],
        'film_year': filmYears[i],
        'clicks': 0,
      });
    }
    if (rows.isEmpty) return;
    try {
      await Net.post('$_rest/ai_clicks',
          headers: {..._h, 'Prefer': 'resolution=ignore-duplicates'},
          body: jsonEncode(rows),
          timeout: const Duration(seconds: 8));
    } catch (_) {}
  }

  /// Increment the click counter for one film in a query. Fire-and-forget.
  static Future<void> click(String query, String filmRu, String filmOrig, int? filmYear) async {
    try {
      await Net.post('$_rest/rpc/ai_click',
          headers: _h,
          body: jsonEncode({'q': query, 'fru': filmRu, 'forig': filmOrig, 'fyear': filmYear}),
          timeout: const Duration(seconds: 6));
    } catch (_) {}
  }
}
