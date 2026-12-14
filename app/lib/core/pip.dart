import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'diag.dart';

/// Picture in picture. Android: leaving the app while a video plays shrinks the app to a small
/// window over other apps (the home button, or a swipe home), the room going on in it.
/// iPhone: its window shows only Apple's player, so the "Окошко" button hands the video (the same
/// link, from the same second) to it; when the window closes, the app's player goes on from there.
class Pip {
  static const _ch = MethodChannel('vzor/pip');

  /// The app is shown as that small window now: only the picture is drawn.
  static final on = ValueNotifier<bool>(false);
  static bool _allowed = false;

  static void init() {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    _ch.setMethodCallHandler((c) async {
      if (c.method == 'changed') {
        on.value = c.arguments == true;
        Diag.log('pip', 'changed', {'on': on.value});
      }
      if (c.method == 'ended') {
        final a = Map<String, dynamic>.from(c.arguments as Map);
        iosActive.value = false;
        Diag.log('pip', 'ios-ended', a);
        onIosEnded?.call((a['position'] as num?)?.toDouble() ?? 0, a['playing'] == true);
      }
      return null;
    });
  }

  /// iPhone: Apple's player is in the small window now (the app's own player waits).
  static final iosActive = ValueNotifier<bool>(false);

  /// iPhone: where Apple's player was when its window closed, to go on from there.
  static void Function(double position, bool playing)? onIosEnded;

  /// iPhone: opens [url] in Apple's player at [position] and shows it in the small window. Null
  /// when it is up, else why not.
  static Future<String?> startIos(String url, Map<String, String> headers, double position, bool playing) async {
    if (!Platform.isIOS) return 'только на iPhone';
    try {
      await _ch.invokeMethod('start', {'url': url, 'headers': headers, 'position': position, 'playing': playing});
      iosActive.value = true;
      Diag.log('pip', 'ios-started', {'position': position});
      return null;
    } on PlatformException catch (e) {
      Diag.log('pip', 'ios-failed', {'error': e.message ?? e.code});
      return e.message ?? e.code;
    } on MissingPluginException {
      return 'нужна новая версия приложения';
    }
  }

  /// iPhone: the room moved (a pause, a jump): Apple's player in the window follows.
  static void iosControl({double? position, bool? playing}) {
    if (!iosActive.value) return;
    _ch.invokeMethod('control', {'position': ?position, 'playing': ?playing}).catchError((Object _) => null);
  }

  static void stopIos() {
    if (iosActive.value) _ch.invokeMethod('stop').catchError((Object _) => null);
  }

  /// While a video plays: leaving the app takes it along in the small window.
  static void allow(bool v, {double aspect = 16 / 9}) {
    if (!Platform.isAndroid || v == _allowed) return;
    _allowed = v;
    _ch.invokeMethod('allow', {'on': v, 'aspect': aspect}).catchError((Object e) {
      Diag.log('pip', 'allow-failed', {'error': '$e'});
      return null;
    });
  }
}
