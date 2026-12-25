import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/ui/widgets.dart';

void main() {
  Widget page(int n, VoidCallback tap, VoidCallback hold) => MaterialApp(
        home: Material(child: Center(child: TapCard(onTap: tap, onLongPress: hold, builder: (_, _) => ViewingsBadge(n)))),
      );

  testWidgets('the badge comes from the second viewing', (t) async {
    await t.pumpWidget(page(1, () {}, () {}));
    expect(find.byType(Tooltip), findsNothing);
    await t.pumpWidget(page(2, () {}, () {}));
    expect(find.text('×2'), findsOneWidget);
  });

  testWidgets('the mouse shows the words, taps and long presses stay with the poster', (t) async {
    var taps = 0, holds = 0;
    await t.pumpWidget(page(3, () => taps++, () => holds++));
    await t.tap(find.text('×3'));
    await t.longPress(find.text('×3'));
    await t.pumpAndSettle();
    expect((taps, holds), (1, 1));
    expect(find.text(viewingsText(3)), findsNothing);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getCenter(find.text('×3')));
    await t.pumpAndSettle();
    expect(find.text('Просмотрено полностью 3 раза, пересмотрено 2 раза'), findsOneWidget);
    await mouse.removePointer();
  });
}
