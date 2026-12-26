import 'ai_search.dart';
import 'diag.dart';
import 'library.dart';
import 'search.dart';

/// The search and the AI search checked with no window: VZOR_AITEST holds the request. What was found
/// goes to the log ("selfcheck"). Nothing is taught to the shared base.
class AiSelfCheck {
  static Future<void> run(String wish) async {
    for (final q in {'девочка лисица', wish}) {
      final began = DateTime.now();
      try {
        final s = SmartSearch(q);
        final cards = (await s.load(1)).cards;
        Diag.log('selfcheck', 'search', {'q': q, 'as': s.corrected.value, 'ms': Diag.ms(began), 'found': [for (final c in cards) '${c.title}|${c.genre}']});
      } catch (e) {
        Diag.log('selfcheck', 'search-failed', {'q': q, 'error': '$e'});
      }
    }
    final all = Library.shared.entries.values.toList();
    await _ask('ai', () => AiSearch.describe(wish, all));
    await _ask('taste', () => AiSearch.like(all)..note('аниме'));
    await Future<void>.delayed(const Duration(seconds: 2)); // the log is written
  }

  static Future<void> _ask(String what, AiSearch Function() make) async {
    for (var i = 0; i < 4; i++) {
      final began = DateTime.now();
      try {
        final s = make();
        s.onTaste = (from) => Diag.log('selfcheck', 'taken', {'from': [for (final e in from) '${e.media.title}|${e.kind.name}|${e.stars}']});
        final films = await s.next(5);
        Diag.log('selfcheck', what, {
          'ms': Diag.ms(began),
          'similar': s.similar,
          'films': [for (final f in films) '${f.item?.title}|${f.year}|${f.item?.genre}'],
          'absent': s.absent,
        });
        return;
      } on AiBusy catch (e) {
        Diag.log('selfcheck', '$what-busy', {'seconds': e.seconds});
        await Future<void>.delayed(Duration(seconds: e.seconds));
      } catch (e, at) {
        Diag.log('selfcheck', '$what-failed', {'error': '$e', 'at': '$at'.split('\n').take(5).join(' ')});
        return;
      }
    }
  }
}
