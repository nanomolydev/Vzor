import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/profile.dart';
import '../core/settings.dart';
import 'widgets.dart';

/// The warning for a mark (16 or 18) the viewer agrees to.
String ageWarning(int mark) => mark >= 18
    ? 'Мне есть 18 лет. Понимаю, что в фильмах 18+ и в комментариях других людей бывают откровенные сцены, '
        'насилие и грубость, и смотрю на свой риск.'
    : 'Мне есть 16 лет. Понимаю, что в фильмах 16+ бывают насилие, грубость и откровенные сцены, и смотрю на свой риск.';

/// True when the viewer may open a title marked [mark]+ (the page's "Возраст"). Asks for the
/// birth year the first time, and for the warning once per mark.
Future<bool> ageCheck(BuildContext context, int mark) async {
  if (mark < 16) return true;
  final st = Settings.shared;
  final age = st.age;
  if (age != null && age >= mark && st.ageAccepted >= mark) return true;
  if (age != null && age < mark) {
    await showDialog<void>(
      context: context,
      builder: (d) => AlertDialog(
        title: Text('Фильм $mark+'),
        content: Text('По году рождения ($age) смотреть его пока нельзя. Год рождения меняется в профиле.'),
        actions: [TextButton(onPressed: () => Navigator.pop(d), child: const Text('Понятно'))],
      ),
    );
    return false;
  }
  final ok = await showDialog<bool>(context: context, builder: (_) => AgeDialog(mark: mark));
  return ok == true;
}

/// Asks the birth year (when not known) and, for [mark] 16 / 18, the warning to accept.
/// [mark] 0: only the year (from the profile).
class AgeDialog extends StatefulWidget {
  const AgeDialog({super.key, this.mark = 0});
  final int mark;

  @override
  State<AgeDialog> createState() => _AgeDialogState();
}

class _AgeDialogState extends State<AgeDialog> {
  late final year = TextEditingController(text: Settings.shared.birthYear == 0 ? '' : '${Settings.shared.birthYear}');
  bool accepted = false;

  int? get _year {
    final y = int.tryParse(year.text.trim());
    final now = DateTime.now().year;
    return y != null && y > now - 110 && y <= now - 3 ? y : null;
  }

  int? get _age => _year == null ? null : DateTime.now().year - _year!;

  @override
  Widget build(BuildContext context) {
    final mark = widget.mark;
    final age = _age;
    final tooYoung = mark > 0 && age != null && age < mark;
    final canSave = age != null && !tooYoung && (mark == 0 || accepted);
    return AlertDialog(
      title: Text(mark > 0 ? 'Фильм $mark+' : 'Год рождения'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (mark > 0)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text('Укажи год рождения: фильмы с возрастной отметкой открываются по нему.',
                style: TextStyle(color: AppColors.secondary)),
          ),
        // Up and Down leave the field for the remote: a one-line field took them for the caret, so
        // on a TV the checkbox under it couldn't be reached (20.12). The keyboard's "next" goes on too.
        Shortcuts(
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.arrowDown): DirectionalFocusIntent(TraversalDirection.down, ignoreTextFields: false),
            SingleActivator(LogicalKeyboardKey.arrowUp): DirectionalFocusIntent(TraversalDirection.up, ignoreTextFields: false),
          },
          child: TextField(
            controller: year,
            autofocus: true,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.next,
            onSubmitted: (_) => FocusScope.of(context).nextFocus(),
            maxLength: 4,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(labelText: 'Год рождения', hintText: 'например, 2001', counterText: ''),
          ),
        ),
        if (tooYoung)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text('Этот фильм $mark+, по возрасту его смотреть нельзя.', style: const TextStyle(color: Colors.redAccent)),
          )
        else if (mark > 0 && age != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: accepted,
              onChanged: (v) => setState(() => accepted = v == true),
              title: Text(ageWarning(mark), style: const TextStyle(fontSize: 13)),
            ),
          ),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Отмена')),
        TextButton(
          onPressed: !canSave && !(tooYoung && _year != null)
              ? null
              : () {
                  Settings.shared.setBirthYear(_year!, accepted: accepted ? mark : 0);
                  Profile.shared.pushBirthYear();
                  Navigator.pop(context, !tooYoung);
                },
          child: Text(mark > 0 && !tooYoung ? 'Смотреть' : 'Сохранить'),
        ),
      ],
    );
  }
}

/// A small "18+" tag for the title page.
class AgeMark extends StatelessWidget {
  const AgeMark(this.mark, {super.key});
  final int mark;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
        decoration: BoxDecoration(
          border: Border.all(color: mark >= 18 ? Colors.redAccent : Colors.white38),
          borderRadius: BorderRadius.circular(4),
        ),
        child: Text('$mark+',
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: mark >= 18 ? Colors.redAccent : AppColors.secondary)),
      );
}

/// The profile line for the birth year.
Widget birthYearTile(BuildContext context, Widget icon) => ListenableBuilder(
      listenable: Settings.shared,
      builder: (context, _) => ListTile(
        leading: icon,
        title: const Text('Год рождения'),
        subtitle: Text(
            Settings.shared.birthYear == 0
                ? 'Не указан: фильмы 16+ и 18+ спросят его'
                : '${Settings.shared.birthYear}',
            style: const TextStyle(color: AppColors.secondary, fontSize: 12)),
        trailing: const Icon(CupertinoIcons.pencil, size: 18, color: AppColors.secondary),
        onTap: () => showDialog<bool>(context: context, builder: (_) => const AgeDialog()),
      ),
    );
