import 'dart:io';

import 'package:media_kit/media_kit.dart';

import 'tizen_player.dart';

/// Samsung TVs. Dart calls Tizen "linux" there, so this is asked before any Platform.isLinux: there
/// is no mpv, no window to manage, no vzor-web and no hidden web view (app/tizen, docs in README).
class Tizen {
  /// The system sets this for every app it starts (package flutter_tizen looks at the same).
  static final bool on = Platform.environment.containsKey('TIZEN_API_VERSION');

  /// The app is driven by a TV remote: Android (TVs and boxes) or a Samsung TV.
  static bool get remote => Platform.isAndroid || on;

  /// A player: the TV's own on Tizen, mpv everywhere else.
  static Player player([PlayerConfiguration configuration = const PlayerConfiguration()]) => on
      ? Player(platformPlayer: TizenPlayer(configuration: configuration))
      : Player(configuration: configuration);
}
