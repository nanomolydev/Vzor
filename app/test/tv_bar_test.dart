import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/ui/tv_bar.dart';

void main() {
  test('presses in a row go further', () {
    expect([0, 3, 4, 10, 30].map(tvStep), [10, 10, 30, 60, 180]);
  });

  test('time', () {
    expect(TvBar.time(const Duration(seconds: 65)), '1:05');
    expect(TvBar.time(const Duration(hours: 2, minutes: 3, seconds: 4)), '2:03:04');
    expect(TvBar.time(const Duration(seconds: -3)), '0:00');
  });

  testWidgets('shows where a jump leads, and fits a TV with every button', (t) async {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 1.6;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
      home: TvBar(
        title: 'Фильм',
        subtitle: 'Сезон 1, серия 2',
        position: const Duration(minutes: 10),
        duration: const Duration(minutes: 100),
        target: const Duration(minutes: 12),
        playing: true,
        selected: 1,
        buttons: [
          for (final l in ['Пауза', 'С начала', 'Предыдущая', 'Следующая', 'Плеер', 'Озвучка', 'Качество', 'Субтитры'])
            TvBarButton(CupertinoIcons.play_fill, l, () {}),
        ],
      ),
    ));
    expect(find.text('+2:00'), findsOneWidget);
    expect(find.text('12:00'), findsNWidgets(2));
    expect(find.text('−1:28:00'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('the choice window: opens on the choice in use, the arrows move, OK takes', (t) async {
    final picked = <String>[];
    late BuildContext at;
    await t.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      at = c;
      return const SizedBox();
    })));
    showTvPicker(at, title: 'Качество', none: '', choices: [
      for (final q in ['1080p', '720p', '480p']) (label: q, on: q == '720p', pick: () => picked.add(q)),
    ]);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(picked, ['480p']);
    expect(find.text('Качество'), findsNothing);
  });

  testWidgets('a choice window with nothing to choose says so', (t) async {
    late BuildContext at;
    await t.pumpWidget(MaterialApp(home: Builder(builder: (c) {
      at = c;
      return const SizedBox();
    })));
    showTvPicker(at, title: 'Субтитры', choices: const [], none: 'Здесь нет субтитров');
    await t.pumpAndSettle();
    expect(find.text('Здесь нет субтитров'), findsOneWidget);
  });
}
