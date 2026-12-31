import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vzor/main.dart' show navKey;
import 'package:vzor/ui/player_host.dart';

void main() {
  testWidgets('player opens full, back makes it small, expand and close work', (t) async {
    await t.pumpWidget(MaterialApp(
      navigatorKey: navKey,
      builder: (c, child) => PlayerHost(key: PlayerHost.hostKey, child: child!),
      home: const Scaffold(body: Center(child: Text('APP'))),
    ));
    final screen = t.view.physicalSize / t.view.devicePixelRatio;
    Size box() => t.getSize(find.ancestor(of: find.text('PLAYER'), matching: find.byType(Navigator)).first);

    PlayerHost.open(Builder(builder: (c) => Scaffold(body: Text(PlayerHost.miniOf(c) ? 'mini' : 'PLAYER'))));
    await t.pumpAndSettle();
    expect(find.text('PLAYER'), findsOneWidget);
    expect(box(), screen);
    expect(find.text('APP'), findsNothing); // offstage under the full player

    // System back: the player gets small, the app shows again.
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('mini'), findsOneWidget);
    expect(find.text('APP'), findsOneWidget);
    final small = t.getSize(find.ancestor(of: find.text('mini'), matching: find.byType(Navigator)).first);
    expect(small.width < screen.width, isTrue);

    // Back again now goes to the app, the window stays.
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();
    expect(find.text('mini'), findsOneWidget);

    PlayerHost.expand();
    await t.pumpAndSettle();
    expect(box(), screen);

    PlayerHost.close();
    await t.pumpAndSettle();
    expect(find.text('PLAYER'), findsNothing);
    expect(find.text('mini'), findsNothing);
    expect(find.text('APP'), findsOneWidget);
  });

  testWidgets('Esc closes a sheet over the player, then makes the player small', (t) async {
    await t.pumpWidget(MaterialApp(
      navigatorKey: navKey,
      builder: (c, child) => PlayerHost(key: PlayerHost.hostKey, child: child!),
      home: const Scaffold(body: Text('APP')),
    ));
    late BuildContext inside;
    PlayerHost.open(Builder(builder: (c) {
      inside = c;
      return Scaffold(body: Text(PlayerHost.miniOf(c) ? 'mini' : 'PLAYER'));
    }));
    await t.pumpAndSettle();
    showModalBottomSheet<void>(context: inside, builder: (_) => const Text('SHEET'));
    await t.pumpAndSettle();
    expect(find.text('SHEET'), findsOneWidget);

    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.text('SHEET'), findsNothing);
    expect(find.text('PLAYER'), findsOneWidget);

    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.text('mini'), findsOneWidget);

    PlayerHost.close();
    await t.pumpAndSettle();
  }, skip: !(Platform.isMacOS || Platform.isWindows || Platform.isLinux));
}
