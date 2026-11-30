import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'models.dart';

enum CollapsMode {
  auto('Авто'),
  hd('1080p'),
  compatible('720p');

  const CollapsMode(this.title);
  final String title;
}

/// Small user preferences.
class Settings extends ChangeNotifier {
  Settings._();
  static final shared = Settings._();

  SharedPreferences? _p;

  /// null = pick automatically.
  Provider? provider;
  CollapsMode collaps = CollapsMode.auto;
  bool autoNext = true;

  /// Name shown to friends in a watch-together room. Empty = taken from the account email.
  String nick = '';

  // ---- voice in a room
  /// Microphone device id; empty = the system default.
  String mic = '';
  NoiseMode noise = NoiseMode.normal;

  /// Turn the film down a little while someone speaks.
  bool duck = true;

  /// Start voice as soon as you are in a room, so you can talk while the video loads.
  bool voiceOnJoin = true;

  /// Pause the film when someone talks for more than [talkPauseSecs], go on when everyone is quiet.
  bool talkPause = true;
  static const talkPauseSecs = 5;
  static const quietResumeSecs = 3;

  Future<void> load() async {
    _p = await SharedPreferences.getInstance();
    provider = Provider.values.where((v) => v.name == _p!.getString('settings.provider')).firstOrNull;
    collaps = CollapsMode.values.where((v) => v.name == _p!.getString('settings.collaps')).firstOrNull ?? CollapsMode.auto;
    autoNext = _p!.getBool('settings.autoNext') ?? true;
    nick = _p!.getString('settings.nick') ?? '';
    mic = _p!.getString('settings.mic') ?? '';
    noise = NoiseMode.values.where((v) => v.name == _p!.getString('settings.noise')).firstOrNull ?? NoiseMode.normal;
    // The old strong mode closed the mic for good (no level is measured while it is closed).
    if (noise == NoiseMode.strong) noise = NoiseMode.normal;
    duck = _p!.getBool('settings.duck') ?? true;
    voiceOnJoin = _p!.getBool('settings.voiceOnJoin') ?? true;
    talkPause = _p!.getBool('settings.talkPause') ?? true;
  }

  void setMic(String v) {
    mic = v;
    v.isEmpty ? _p?.remove('settings.mic') : _p?.setString('settings.mic', v);
    notifyListeners();
  }

  void setNoise(NoiseMode v) {
    noise = v;
    _p?.setString('settings.noise', v.name);
    notifyListeners();
  }

  void setVoiceOnJoin(bool v) {
    voiceOnJoin = v;
    _p?.setBool('settings.voiceOnJoin', v);
    notifyListeners();
  }

  void setDuck(bool v) {
    duck = v;
    _p?.setBool('settings.duck', v);
    notifyListeners();
  }

  void setTalkPause(bool v) {
    talkPause = v;
    _p?.setBool('settings.talkPause', v);
    notifyListeners();
  }

  void setProvider(Provider? v) {
    provider = v;
    v == null ? _p?.remove('settings.provider') : _p?.setString('settings.provider', v.name);
    notifyListeners();
  }

  void setCollaps(CollapsMode v) {
    collaps = v;
    _p?.setString('settings.collaps', v.name);
    notifyListeners();
  }

  void setAutoNext(bool v) {
    autoNext = v;
    _p?.setBool('settings.autoNext', v);
    notifyListeners();
  }

  void setNick(String v) {
    nick = v.trim().length > 32 ? v.trim().substring(0, 32) : v.trim();
    nick.isEmpty ? _p?.remove('settings.nick') : _p?.setString('settings.nick', nick);
    notifyListeners();
  }
}

/// How hard the microphone is cleaned up before it goes to friends.
enum NoiseMode {
  off('Выкл.', 'Микрофон как есть, без обработки шума'),
  normal('Обычное', 'Убирает ровный шум: вентилятор, улицу, гул'),
  /// Not offered: a mic gate can't hear you while it is closed. Kept so old saved values load.
  strong('Сильное', '');

  const NoiseMode(this.title, this.hint);
  final String title, hint;
}
