import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
// ignore: implementation_imports
import 'package:video_player_tizen/src/messages.g.dart';
import 'package:video_player_tizen/video_player_tizen.dart';

/// The film on the TV's video plane: where the app tells the TV to put it.
void main() {
  final calls = <String>[];
  var overlay = true;

  Future<int> open(WidgetTester t) async {
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(const MethodChannel('vzor/video_overlay'), (c) async {
      calls.add('${c.method} ${(c.arguments as List).join(' ')}');
      return c.method == 'is' ? overlay : null;
    });
    final tv = VideoPlayerTizen();
    m.setMockMessageHandler('dev.flutter.pigeon.video_player_tizen.TizenVideoPlayerApi.create',
        (_) async => TizenVideoPlayerApi.pigeonChannelCodec.encodeMessage([TextureMessage(textureId: 7)]));
    return (await tv.create(DataSource(sourceType: DataSourceType.network, uri: 'http://x/v.mp4')))!;
  }

  setUp(() {
    calls.clear();
    overlay = true;
  });

  Widget film(int id, BoxFit fit, {double w = 1920, double h = 1080}) => Directionality(
        textDirection: TextDirection.ltr,
        child: ClipRect(
          child: FittedBox(
            fit: fit,
            // ignore: deprecated_member_use
            child: SizedBox(width: w, height: h, child: VideoPlayerTizen().buildView(id)),
          ),
        ),
      );

  void screen(WidgetTester t) {
    t.view.physicalSize = const Size(1920, 1080);
    t.view.devicePixelRatio = 1.6;
    addTearDown(t.view.reset);
  }

  testWidgets('the whole screen, told once', (t) async {
    screen(t);
    final id = await open(t);
    expect(calls, ['window 1920 1080', 'is 7']);
    calls.clear();
    await t.pumpWidget(SizedBox.expand(child: film(id, BoxFit.contain)));
    await t.pump();
    await t.pump();
    expect(calls, ['area 7 0 0 1920 1080']);
    expect(find.byType(Texture), findsNothing);
  });

  testWidgets('a wide film filling the screen: cut, not past the edges', (t) async {
    screen(t);
    final id = await open(t);
    calls.clear();
    await t.pumpWidget(SizedBox.expand(child: film(id, BoxFit.cover, w: 1920, h: 800)));
    await t.pump();
    expect(calls.first, startsWith('part 7 1296'));
    expect(calls.last, 'area 7 0 0 1920 1080');
    // And back to the whole picture.
    calls.clear();
    await t.pumpWidget(SizedBox.expand(child: film(id, BoxFit.contain, w: 1920, h: 800)));
    await t.pump();
    await t.pump();
    expect(calls, ['part 7 0 0 1000000 1000000', 'area 7 0 140 1920 800']);
  });

  testWidgets('a TV that cannot: through Flutter as before', (t) async {
    overlay = false;
    final id = await open(t);
    await t.pumpWidget(film(id, BoxFit.contain));
    expect(find.byType(Texture), findsOneWidget);
  });
}
