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

  Future<void> load() async {
    _p = await SharedPreferences.getInstance();
    provider = Provider.values.where((v) => v.name == _p!.getString('settings.provider')).firstOrNull;
    collaps = CollapsMode.values.where((v) => v.name == _p!.getString('settings.collaps')).firstOrNull ?? CollapsMode.auto;
    autoNext = _p!.getBool('settings.autoNext') ?? true;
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
}
