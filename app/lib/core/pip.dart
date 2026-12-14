import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'diag.dart';

/// Picture in picture. Android: leaving the app while a video plays shrinks the app to a small
/// window over other apps (the home button, or a swipe home), the room going on in it.
/// iPhone, the same by itself (as in YouTube): its window shows only Apple's player, so while the
/// app's player plays, Apple's keeps pace with it quietly (see VzorPip in AppDelegate.swift), and
/// iOS takes that one along when the app is left; back in the app the app's player goes on.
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
      if (c.method == 'started') {
        iosActive.value = true;
        Diag.log('pip', 'ios-started', Map<String, dynamic>.from(c.arguments as Map));
        onIosStarted?.call();
      }
      if (c.method == 'log') {
        final a = Map<String, dynamic>.from(c.arguments as Map);
        Diag.log('pip', 'ios-${a.remove('event')}', a);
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

  /// iPhone: the small window came up: the app's player waits (not a pause for the room).
  static void Function()? onIosStarted;

  static bool _armed = false;

  /// iPhone: gets Apple's player ready with [url] at [position], for the app to be left with it.
  static Future<void> armIos(String url, Map<String, String> headers, double position, bool playing) async {
    if (!Platform.isIOS) return;
    // The small window is up: it stays as it is (a new arm would take it away).
    if (iosActive.value) return;
    try {
      final err = await _ch.invokeMethod<String>('arm', {'url': url, 'headers': headers, 'position': position, 'playing': playing});
      _armed = err == null;
      Diag.log('pip', err == null ? 'ios-armed' : 'ios-arm-failed', {if (err != null) 'error': err});
    } on PlatformException catch (e) {
      _armed = false;
      Diag.log('pip', 'ios-arm-failed', {'error': e.message ?? e.code});
    } on MissingPluginException {
      _armed = false;
      Diag.log('pip', 'ios-arm-failed', {'error': 'no native part'});
    }
  }

  /// iPhone: where the app's player (or the room, while in the window) is: Apple's follows.
  static void iosControl({double? position, bool? playing}) {
    if (!_armed) return;
    _ch.invokeMethod('control', {'position': ?position, 'playing': ?playing}).catchError((Object _) => null);
  }

  static void disarmIos() {
    if (!_armed) return;
    _armed = false;
    iosActive.value = false;
    _ch.invokeMethod('disarm').catchError((Object _) => null);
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
