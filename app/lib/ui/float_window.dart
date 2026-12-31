import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit_video/media_kit_video.dart' show defaultEnterNativeFullscreen, defaultExitNativeFullscreen;
import 'package:window_manager/window_manager.dart';

import '../core/diag.dart';
import '../core/tizen.dart';

/// Computers: the whole Vzor window becomes a small video in the corner of the screen, above every
/// other window ("picture in picture"); the same button brings it back as it was.
class FloatWindow {
  static bool get supported => !kIsWeb && !Tizen.on && (Platform.isMacOS || Platform.isWindows || Platform.isLinux);

  static final on = ValueNotifier<bool>(false);
  static Rect? _bounds;
  static bool _maximized = false;
  static bool _busy = false;

  static Future<void> init() async {
    if (!supported) return;
    try {
      await windowManager.ensureInitialized();
      if (Platform.isMacOS) {
        _mac.setMethodCallHandler((c) async {
          if (c.method == 'toggle') (onToggle ?? switchFull)();
          if (c.method == 'whole') {
            whole.value = (c.arguments as num).toDouble();
            // The player may have opened or closed meanwhile.
            if (whole.value == 0 && !on.value && !_busy) await _title();
          }
        });
      }
    } catch (e) {
      Diag.log('window', 'init-failed', {'error': '$e'});
    }
  }

  /// Mac: while the player fills the window the title bar is see-through and the picture goes under
  /// it (a grey strip stayed over the glow); its three buttons stay.
  static const titleHeight = 28.0;
  static bool _player = false;

  /// The app's own full screen on a Mac with a camera notch, over the strip beside it too
  /// (MainFlutterWindow.swift). Elsewhere it answers false and the system's one is used.
  static const _mac = MethodChannel('vzor/window');

  /// The strip's height while that full screen is on, else 0.
  static final whole = ValueNotifier<double>(0);

  /// The window's green button was pressed while the player is open.
  static VoidCallback? onToggle;

  static Future<bool> _whole(String what) async {
    if (!Platform.isMacOS) return false;
    try {
      return await _mac.invokeMethod<bool>(what) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> enterFull() async {
    if (!await _whole('enter')) await defaultEnterNativeFullscreen();
  }

  static Future<void> leaveFull() async {
    if (!await _whole('leave')) await defaultExitNativeFullscreen();
  }

  static void closeWindow() => _whole('close');
  static void minimizeWindow() => _whole('minimize');
  static void switchFull() => whole.value > 0 ? leaveFull() : enterFull();

  static Future<void> playerOpen(bool open) async {
    if (!Platform.isMacOS || open == _player) return;
    _player = open;
    try {
      await _mac.invokeMethod<void>('player', open);
    } catch (_) {}
    // Without a title bar in the whole-screen window: its plugin crashes there.
    if (!on.value && !_busy && whole.value == 0) await _title();
  }

  static Future<void> _title() async {
    if (!Platform.isMacOS) return windowManager.setTitleBarStyle(TitleBarStyle.normal);
    try {
      // macOS keeps the size of the inside, so the window itself got lower by the bar each time.
      final frame = await windowManager.isFullScreen() ? null : await windowManager.getBounds();
      await windowManager.setTitleBarStyle(_player ? TitleBarStyle.hidden : TitleBarStyle.normal);
      if (frame != null) await windowManager.setBounds(frame);
    } catch (e) {
      Diag.log('window', 'title-failed', {'error': '$e'});
    }
  }

  static Future<void> toggle() async {
    if (!supported || _busy) return;
    _busy = true;
    try {
      if (!on.value) {
        await _whole('leave');
        _bounds = await windowManager.getBounds();
        _maximized = await windowManager.isMaximized();
        if (await windowManager.isFullScreen()) {
          await windowManager.setFullScreen(false);
          // macOS animates out of full screen; resizing during it is ignored.
          await Future.delayed(const Duration(milliseconds: 700));
        }
        if (_maximized) await windowManager.unmaximize();
        await windowManager.setTitleBarStyle(TitleBarStyle.hidden, windowButtonVisibility: false);
        await windowManager.setMinimumSize(const Size(240, 135));
        await windowManager.setSize(const Size(480, 270));
        await windowManager.setAspectRatio(16 / 9);
        await windowManager.setAlignment(Alignment.bottomRight);
        await windowManager.setAlwaysOnTop(true);
        if (Platform.isMacOS) await windowManager.setVisibleOnAllWorkspaces(true, visibleOnFullScreen: true);
        on.value = true;
      } else {
        await windowManager.setAlwaysOnTop(false);
        if (Platform.isMacOS) await windowManager.setVisibleOnAllWorkspaces(false);
        await windowManager.setAspectRatio(0);
        await _title();
        await windowManager.setMinimumSize(const Size(400, 300));
        final b = _bounds;
        if (b != null) await windowManager.setBounds(b);
        if (_maximized) await windowManager.maximize();
        on.value = false;
      }
      Diag.log('window', 'float', {'on': on.value});
    } catch (e) {
      Diag.log('window', 'float-failed', {'error': '$e'});
    } finally {
      _busy = false;
    }
  }
}

/// The window's three buttons where the Mac's own full screen of the app has none: close, minimize,
/// leave the full screen. Their signs show under the pointer, as the system's do.
class MacLights extends StatefulWidget {
  const MacLights({super.key});

  @override
  State<MacLights> createState() => _MacLightsState();
}

class _MacLightsState extends State<MacLights> {
  bool _over = false;

  Widget _light(String label, Color color, IconData sign, VoidCallback tap) => Semantics(
        button: true,
        label: label,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: tap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Container(
              width: 14,
              height: 14,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              child: _over ? Icon(sign, size: 10, color: Colors.black87) : null,
            ),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) => MouseRegion(
        // Not opaque: the player under it must not think the pointer left, or its buttons go.
        opaque: false,
        onEnter: (_) => setState(() => _over = true),
        onExit: (_) => setState(() => _over = false),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          _light('Закрыть', const Color(0xFFFF5F57), Icons.close, FloatWindow.closeWindow),
          _light('Свернуть в Dock', const Color(0xFFFEBC2E), Icons.remove, FloatWindow.minimizeWindow),
          _light('Выйти из полного экрана', const Color(0xFF28C840), Icons.close_fullscreen, () => (FloatWindow.onToggle ?? FloatWindow.switchFull)()),
        ]),
      );
}

/// The app (not the player) kept below the camera notch in the Mac's whole-screen window.
class NotchStrip extends StatelessWidget {
  const NotchStrip({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!Platform.isMacOS) return child;
    return ValueListenableBuilder<double>(
      valueListenable: FloatWindow.whole,
      child: child,
      builder: (context, strip, c) => ColoredBox(
        color: Theme.of(context).scaffoldBackgroundColor,
        child: Stack(fit: StackFit.expand, children: [
          Padding(padding: EdgeInsets.only(top: strip), child: c),
          if (strip > 0)
            Positioned(
              left: 12,
              top: 0,
              height: strip,
              child: const MacLights(),
            ),
        ]),
      ),
    );
  }
}

/// While the window floats it has no title bar: dragging the video moves the window.
class FloatDrag extends StatelessWidget {
  const FloatDrag({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: FloatWindow.on,
      builder: (_, floating, c) => floating
          ? GestureDetector(
              behavior: HitTestBehavior.translucent,
              onPanStart: (_) => windowManager.startDragging(),
              child: c,
            )
          : c!,
      child: child,
    );
  }
}
