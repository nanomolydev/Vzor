import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/ui/widgets.dart';

void main() {
  testWidgets('a TV remote reaches the cards with the arrows and opens one with OK', (t) async {
    final opened = <int>[], held = <int>[];
    final seen = <int, bool>{};
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Row(children: [
          for (var i = 0; i < 3; i++)
            SizedBox(
              width: 100,
              height: 150,
              child: TapCard(
                onTap: () => opened.add(i),
                onLongPress: () => held.add(i),
                builder: (_, focused) {
                  seen[i] = focused;
                  return Container(foregroundDecoration: focused ? focusFrame(10) : null, child: Text('$i'));
                },
              ),
            ),
        ]),
      ),
    ));
    // Nothing focused yet: the first arrow lands on a card.
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    final on = seen.entries.where((e) => e.value).map((e) => e.key).toList();
    expect(on, hasLength(1), reason: 'one card framed');
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pump();
    expect(opened, [on.single]);
    await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await t.pump();
    expect(held, [on.single]);
  });

  testWidgets('a frame shows where the remote is on plain rows, not on cards or by touch', (t) async {
    var tapped = 0;
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Stack(children: [
          ListView(children: [
            for (var i = 0; i < 3; i++) ListTile(title: Text('row $i'), onTap: () => tapped++),
          ]),
          const Positioned.fill(child: FocusRing()),
        ]),
      ),
    ));
    expect(find.byType(DecoratedBox).evaluate().where((e) => e.findAncestorWidgetOfExactType<FocusRing>() != null), isEmpty);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    final ring = find.descendant(of: find.byType(FocusRing), matching: find.byType(DecoratedBox));
    expect(ring, findsOneWidget);
    final row = t.getRect(find.ancestor(of: find.text('row 0'), matching: find.byType(ListTile)));
    expect(t.getRect(ring).center, row.center);
    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pump();
    expect(tapped, 1);
    // A touch: the frame goes.
    await t.tap(find.text('row 2'));
    await t.pumpAndSettle();
    expect(ring, findsNothing);
  });
}
