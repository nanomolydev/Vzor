import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/party.dart';
import '../core/pip.dart';
import '../main.dart' show navKey;
import 'float_window.dart';
import 'party_ui.dart' show PartyLoader;
import 'tv_focus.dart';
import 'widgets.dart' show Orientation2;

/// The player lives above the whole app: full screen, or a small window in the corner that keeps
/// playing while you browse. Leaving the player makes it small; the cross on the window closes it.
class PlayerHost extends StatefulWidget {
  const PlayerHost({super.key, required this.child});

  /// The player's own use of Back on a TV (its bar on screen goes first); false: nothing to hide.
  static bool Function()? backTaken;
  final Widget child;

  static final hostKey = GlobalKey<PlayerHostState>();
  static PlayerHostState? get _s => hostKey.currentState;

  /// Shows [page] (the player, or the room loader that turns into it) full screen, replacing any
  /// player that was open.
  static void open(Widget page) => _s?._open(page);
  static void minimize() => _s?._setMini(true);
  static void expand() => _s?._setMini(false);
  static void close() => _s?._close();

  /// Closed by the viewer (the cross on the small window): out of the room too, the others stop
  /// waiting for this device.
  static void closeAndLeave() {
    if (WatchParty.shared.active) WatchParty.shared.leave();
    close();
  }
  static bool get active => _s?._page != null;

  /// For widgets inside the player: shown as the small window.
  static bool miniOf(BuildContext c) => c.dependOnInheritedWidgetOfExactType<_Scope>()?.mini ?? false;

  /// For widgets inside the player: the app is Android's small window over other apps.
  static bool pipOf(BuildContext c) => c.dependOnInheritedWidgetOfExactType<_Scope>()?.pip ?? false;

  @override
  State<PlayerHost> createState() => PlayerHostState();
}

class PlayerHostState extends State<PlayerHost> {
  Widget? _page;
  GlobalKey<NavigatorState> _nav = GlobalKey();
  bool _mini = false;
  bool _dragging = false;

  /// Where the small window is, as distance from the bottom right corner.
  Offset _corner = const Offset(12, 0);
  Route<void>? _guard;

  @override
  void initState() {
    super.initState();
    Pip.on.addListener(_pipChanged);
    FocusManager.instance.addListener(_focusChanged);
    if (FloatWindow.supported) FocusManager.instance.addEarlyKeyEventHandler(_escape);
    // Someone in the room switched the film while no player is open here: follow them.
    WatchParty.shared.onIdleRemote = (s, who) {
      if (who.isNotEmpty && _page == null) _open(PartyLoader(state: s));
    };
  }

  /// Esc on a computer goes one step back: out of a text field, a sheet, the full screen, then the
  /// player itself gets small. The video's own Esc knew only the full screen it had opened, so with
  /// a window that was full screen before the film it did nothing (31.12).
  KeyEventResult _escape(KeyEvent e) {
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
    if (_page == null || _mini) {
      // The app itself in the Mac's own full screen; dialogs and pictures close on Esc themselves.
      Route<void>? top;
      navKey.currentState?.popUntil((r) {
        top = r;
        return true;
      });
      if (FloatWindow.whole.value == 0 || focusedField() != null || top is! MaterialPageRoute) return KeyEventResult.ignored;
      FloatWindow.leaveFull();
      return KeyEventResult.handled;
    }
    if (focusedField() != null) {
      FocusManager.instance.primaryFocus?.unfocus();
    } else if (!(_nav.currentState?.canPop() ?? false) && FloatWindow.on.value) {
      FloatWindow.toggle();
    } else {
      _back();
    }
    return KeyEventResult.handled;
  }

  FocusNode? _focused;

  static const _arrows = [
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
  ];

  /// On a TV the keyboard's OK goes on to what is under the field. Flutter takes the focus off the
  /// field then and leaves it nowhere, so the next Down began from the top of the page: after the
  /// e-mail the password could never be reached (25.12).
  void _focusChanged() {
    final was = _focused, now = FocusManager.instance.primaryFocus;
    _focused = now;
    // A field the arrows came to waits for OK: its keyboard opened at once and took the next arrow
    // for itself, so from the bottom of a form the first field couldn't be reached (25.12).
    if (Orientation2.tv && focusedField() != null && _arrows.any(HardwareKeyboard.instance.isLogicalKeyPressed)) {
      SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
    }
    if (!Orientation2.tv || was == null || now is! FocusScopeNode || was.enclosingScope != now) return;
    final c = was.context;
    if (c == null || !c.mounted || !was.canRequestFocus || c.findAncestorWidgetOfExactType<EditableText>() == null) return;
    // Moving starts from the scope's focused child, so the field is that again first. Both happen
    // before the focus is applied: the field doesn't open its keyboard anew.
    was.requestFocus();
    if (!was.focusInDirection(TraversalDirection.down)) was.nextFocus();
  }

  void _open(Widget page) {
    setState(() {
      _page = page;
      _nav = GlobalKey();
      _mini = false;
    });
    _guardOn();
    _phoneMode(player: true);
  }

  void _close() {
    if (_page == null) return;
    _guardOff();
    setState(() {
      _page = null;
      _mini = false;
    });
    _phoneMode(player: false);
  }

  void _setMini(bool mini) {
    if (_page == null || mini == _mini) return;
    if (mini) {
      // Sheets and dialogs over the player would be tiny in the window.
      _nav.currentState?.popUntil((r) => r.isFirst);
      _guardOff();
    } else {
      _guardOn();
    }
    setState(() => _mini = mini);
    _phoneMode(player: !mini);
  }

  void _phoneMode({required bool player}) {
    FloatWindow.playerOpen(player);
    if (!(Platform.isAndroid || Platform.isIOS)) return;
    if (player) {
      Orientation2.player();
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      Orientation2.app();
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  /// While the player is full screen, the system back button lands on this invisible route of the
  /// app's navigator: it closes a sheet in the player or makes the player small.
  void _guardOn() {
    if (_guard != null) return;
    final r = PageRouteBuilder<void>(
      opaque: false,
      transitionDuration: Duration.zero,
      reverseTransitionDuration: Duration.zero,
      pageBuilder: (_, _, _) => PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _back();
        },
        child: const SizedBox.shrink(),
      ),
    );
    _guard = r;
    navKey.currentState?.push(r);
  }

  void _guardOff() {
    final r = _guard;
    _guard = null;
    if (r != null && r.isActive) navKey.currentState?.removeRoute(r);
  }

  void _back() {
    final n = _nav.currentState;
    if (n != null && n.canPop()) {
      n.maybePop();
    } else if (PlayerHost.backTaken?.call() ?? false) {
      // The bar is hidden, the film goes on: the next Back closes it.
    } else if (Orientation2.tv) {
      // A TV has no small window to come back to (it stayed black over the screens and the next
      // Back left the app): Back closes the player.
      _close();
    } else {
      _setMini(true);
    }
  }

  @override
  void dispose() {
    Pip.on.removeListener(_pipChanged);
    FocusManager.instance.removeListener(_focusChanged);
    if (FloatWindow.supported) FocusManager.instance.removeEarlyKeyEventHandler(_escape);
    super.dispose();
  }

  void _pipChanged() => setState(() {});

  @override
  Widget build(BuildContext context) {
    final page = _page;
    final pip = Pip.on.value && page != null;
    // In Android's small window the player takes all of it, even when it was small in the app.
    final full = page != null && (!_mini || pip);
    final mq = MediaQuery.of(context);
    final size = mq.size;
    final w = min(size.width * (size.width < 600 ? 0.55 : 0.3), 360.0);
    final h = w * 9 / 16;
    final bottom = mq.padding.bottom + 76 + _corner.dy;
    final stack = Stack(children: [
      // The app stays alive under a full screen player, it just isn't drawn.
      Offstage(offstage: full, child: TickerMode(enabled: !full, child: widget.child)),
      if (page != null)
        AnimatedPositioned(
          duration: _dragging ? Duration.zero : const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          left: full ? 0 : size.width - w - _corner.dx,
          top: full ? 0 : size.height - h - bottom,
          width: full ? size.width : w,
          height: full ? size.height : h,
          child: GestureDetector(
            onPanStart: _mini ? (_) => setState(() => _dragging = true) : null,
            onPanUpdate: _mini
                ? (d) => setState(() => _corner = Offset(
                      (_corner.dx - d.delta.dx).clamp(0, size.width - w),
                      (_corner.dy - d.delta.dy).clamp(-mq.padding.bottom - 64, size.height - h - mq.padding.bottom - 140),
                    ))
                : null,
            onPanEnd: _mini
                ? (_) => setState(() {
                      _dragging = false;
                      // Snap to the nearer side.
                      _corner = Offset(_corner.dx + w / 2 < size.width / 2 ? 12 : size.width - w - 12, _corner.dy);
                    })
                : null,
            child: Container(
              decoration: full
                  ? null
                  : BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      boxShadow: const [BoxShadow(color: Colors.black54, blurRadius: 16, offset: Offset(0, 6))],
                    ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(full ? 0 : 12),
                child: _Scope(
                  mini: _mini && !pip,
                  pip: pip,
                  child: MediaQuery(
                    data: full
                        ? mq
                        : mq.copyWith(size: Size(w, h), padding: EdgeInsets.zero, viewPadding: EdgeInsets.zero, viewInsets: EdgeInsets.zero),
                    child: HeroControllerScope.none(
                      child: Navigator(
                        key: _nav,
                        onGenerateInitialRoutes: (_, _) => [MaterialPageRoute<void>(builder: (_) => page)],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
    ]);
    // On a TV Up and Down leave a text field for the remote: a one-line field kept them for the caret,
    // so the password under the e-mail and the 18+ checkbox couldn't be reached (20.12). Nearer the
    // fields than the app's own text shortcuts, so it is asked first; ignoreTextFields: false, or the
    // field's own focus action does nothing.
    if (!Orientation2.tv) return stack;
    return Actions(
      actions: {TvKeyboardIntent: TvKeyboardAction()},
      child: Shortcuts(shortcuts: _tvTextKeys, child: stack),
    );
  }

  static const _tvTextKeys = <ShortcutActivator, Intent>{
    SingleActivator(LogicalKeyboardKey.arrowDown): DirectionalFocusIntent(TraversalDirection.down, ignoreTextFields: false),
    SingleActivator(LogicalKeyboardKey.arrowUp): DirectionalFocusIntent(TraversalDirection.up, ignoreTextFields: false),
    SingleActivator(LogicalKeyboardKey.select): TvKeyboardIntent(),
    SingleActivator(LogicalKeyboardKey.enter): TvKeyboardIntent(),
    SingleActivator(LogicalKeyboardKey.numpadEnter): TvKeyboardIntent(),
  };
}

class _Scope extends InheritedWidget {
  const _Scope({required this.mini, required this.pip, required super.child});
  final bool mini, pip;

  @override
  bool updateShouldNotify(_Scope old) => old.mini != mini || old.pip != pip;
}
