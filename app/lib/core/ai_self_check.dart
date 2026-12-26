import 'ai_search.dart';
import 'diag.dart';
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
    for (var i = 0; i < 4; i++) {
      final began = DateTime.now();
      try {
        final s = AiSearch.describe(wish);
        final films = await s.next(5);
        Diag.log('selfcheck', 'ai', {
          'q': wish,
          'ms': Diag.ms(began),
          'films': [for (final f in films) '${f.item?.title}|${f.year}|${f.why}'],
          'absent': s.absent,
        });
        break;
      } on AiBusy catch (e) {
        Diag.log('selfcheck', 'ai-busy', {'seconds': e.seconds});
        await Future<void>.delayed(Duration(seconds: e.seconds));
      } catch (e) {
        Diag.log('selfcheck', 'ai-failed', {'error': '$e'});
        break;
      }
    }
    await Future<void>.delayed(const Duration(seconds: 2)); // the log is written
  }
}
