import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'diag.dart';

/// Android's picture in picture: leaving the app while a video plays shrinks it to a small
/// window over other apps (the home button, or a swipe home), the room going on in it.
class Pip {
  static const _ch = MethodChannel('vzor/pip');

  /// The app is shown as that small window now: only the picture is drawn.
  static final on = ValueNotifier<bool>(false);
  static bool _allowed = false;

  static void init() {
    if (!Platform.isAndroid) return;
    _ch.setMethodCallHandler((c) async {
      if (c.method == 'changed') {
        on.value = c.arguments == true;
        Diag.log('pip', 'changed', {'on': on.value});
      }
      return null;
    });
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
