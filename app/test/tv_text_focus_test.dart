import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/core/account.dart';
import 'package:vzor/ui/library_screen.dart';
import 'package:vzor/ui/player_host.dart';
import 'package:vzor/ui/tv_focus.dart';
import 'package:vzor/ui/widgets.dart';

void main() {
  setUp(() => Orientation2.tv = true);
  tearDown(() {
    Orientation2.tv = false;
    Account.shared.error = null;
  });

  Widget app(Widget home) => MaterialApp(
        builder: (c, child) => PlayerHost(key: PlayerHost.hostKey, child: child!),
        home: home,
      );
  FocusNode node(WidgetTester t, Finder f) =>
      t.widget<EditableText>(find.descendant(of: f, matching: find.byType(EditableText))).focusNode;
  bool on(WidgetTester t, String button) => Focus.of(t.element(find.text(button))).hasPrimaryFocus;

  for (final (name, action) in [('next', TextInputAction.next), ('done', TextInputAction.done)]) {
    testWidgets('sign-in with a remote: keyboard OK ($name) goes e-mail, password, button', (t) async {
      await t.pumpWidget(app(const AccountScreen()));
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await t.pump();
      final fields = find.byType(TextField);
      for (var i = 0; i < 4 && !node(t, fields.at(0)).hasFocus; i++) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await t.pump();
      }
      expect(node(t, fields.at(0)).hasFocus, isTrue);
      expect(t.testTextInput.isVisible, isFalse); // the arrows only pass over it
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await t.pump();
      expect(t.testTextInput.isVisible, isTrue);
      await t.testTextInput.receiveAction(action);
      await t.pumpAndSettle();
      expect(node(t, fields.at(1)).hasFocus, isTrue);
      expect(t.testTextInput.isVisible, isTrue);
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(find.textContaining('Проверь почту'), findsOneWidget);
      expect(on(t, 'Войти'), isTrue);
      // And back by the arrows, the keyboard staying closed.
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pumpAndSettle();
      expect(node(t, fields.at(1)).hasFocus, isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pumpAndSettle();
      expect(node(t, fields.at(0)).hasFocus, isTrue);
      expect(t.testTextInput.isVisible, isFalse);
    });
  }

  testWidgets('the new account form opens without losing the place', (t) async {
    await t.pumpWidget(app(const AccountScreen()));
    Focus.of(t.element(find.text('Создать аккаунт'))).requestFocus();
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsNWidgets(3));
    expect(on(t, 'У меня уже есть аккаунт'), isTrue);
  });

  testWidgets('from the rail into a tab with a page open: that page, not the one under it', (t) async {
    final nav = GlobalKey<NavigatorState>();
    final rail = FocusNode();
    Widget button(String s) => TextButton(onPressed: () {}, child: Text(s));
    FocusNode of(String s) => Focus.of(t.element(find.text(s)));
    await t.pumpWidget(app(Row(children: [
      Focus(focusNode: rail, child: const SizedBox(width: 50, height: 50)),
      Expanded(
        child: Navigator(
          key: nav,
          onGenerateRoute: (_) => MaterialPageRoute(
              builder: (_) => Material(child: Align(alignment: Alignment.topLeft, child: button('Под')))),
        ),
      ),
    ])));
    of('Под').requestFocus();
    await t.pump();
    nav.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => Material(
              child: Column(children: [const SizedBox(height: 100), button('Верхняя'), button('Нижняя')]),
            )));
    await t.pumpAndSettle();
    rail.requestFocus();
    await t.pump();
    expect(tvLanding(nav.currentState!.focusNode), of('Верхняя'));
    of('Нижняя').requestFocus();
    await t.pump();
    rail.requestFocus();
    await t.pump();
    expect(tvLanding(nav.currentState!.focusNode), of('Нижняя'));
    nav.currentState!.pop();
    await t.pumpAndSettle();
    expect(tvLanding(nav.currentState!.focusNode), of('Под'));
  });

  testWidgets('a field at the bottom goes on to the button beside it', (t) async {
    await t.pumpWidget(app(Scaffold(
      body: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
        TextButton(onPressed: () {}, child: const Text('Верх')),
        Row(children: [
          const Expanded(child: TextField(autofocus: true)),
          TextButton(onPressed: () {}, child: const Text('Отправить')),
        ]),
      ]),
    )));
    await t.pump();
    await t.testTextInput.receiveAction(TextInputAction.send);
    await t.pumpAndSettle();
    expect(on(t, 'Отправить'), isTrue);
  });

  testWidgets('not on a TV: the field just lets go', (t) async {
    Orientation2.tv = false;
    await t.pumpWidget(app(const Scaffold(body: Column(children: [TextField(autofocus: true), TextField()]))));
    await t.pump();
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(node(t, find.byType(TextField).at(1)).hasFocus, isFalse);
  });
}
