import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'diag.dart';

class Update {
  Update(this.version, this.notes);
  final String version;
  final String notes;
}

/// Checks the LiveContainer source (the CI keeps it current) and offers the new build for this platform.
class Updater extends ChangeNotifier {
  Updater._();
  static final shared = Updater._();

  static const source = 'https://raw.githubusercontent.com/nanomolydev/kinogo-ios/main/apps-flutter.json';
  static const release = 'https://github.com/nanomolydev/kinogo-ios/releases/download/flutter-latest';

  String current = '';
  Update? available;
  String? dismissed;
  DateTime _lastCheck = DateTime(2000);

  bool get show => available != null && available!.version != dismissed;

  Future<void> check({bool force = false}) async {
    if (!force && DateTime.now().difference(_lastCheck).inMinutes < 10) return;
    _lastCheck = DateTime.now();
    try {
      if (current.isEmpty) current = (await PackageInfo.fromPlatform()).version;
      final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
      final req = await client.getUrl(Uri.parse('$source?t=${DateTime.now().millisecondsSinceEpoch}'));
      req.headers.set('Cache-Control', 'no-cache');
      final resp = await req.close();
      final text = await resp.transform(utf8.decoder).join();
      client.close();
      final v = ((jsonDecode(text) as Map)['apps'] as List).first['versions'][0] as Map;
      final latest = '${v['version']}';
      if (_newer(latest, current)) {
        available = Update(latest, '${v['localizedDescription'] ?? ''}');
        Diag.log('app', 'update-available', {'current': current, 'latest': latest});
        notifyListeners();
      }
    } catch (e) {
      Diag.log('app', 'update-check-failed', {'error': '$e'});
    }
  }

  static bool _newer(String a, String b) {
    List<int> p(String s) => s.split('.').map((x) => int.tryParse(x) ?? 0).toList();
    final x = p(a), y = p(b);
    for (var i = 0; i < 3; i++) {
      final d = (i < x.length ? x[i] : 0) - (i < y.length ? y[i] : 0);
      if (d != 0) return d > 0;
    }
    return false;
  }

  String get _file => Platform.isIOS
      ? 'KinoGo-ios-unsigned.ipa'
      : Platform.isAndroid
          ? 'KinoGo-android-arm64.apk'
          : Platform.isMacOS
              ? 'KinoGo-macos.dmg'
              : Platform.isWindows
                  ? 'KinoGo-windows.zip'
                  : 'KinoGo-linux-x64.tar.gz';

  /// iOS: hands the IPA to LiveContainer; elsewhere the browser downloads the new build.
  Future<void> install() async {
    final url = '$release/$_file';
    Diag.log('app', 'update-install', {'file': _file});
    if (Platform.isIOS) {
      final lc = Uri.parse('livecontainer://install?url=${Uri.encodeComponent(url)}');
      if (await launchUrl(lc, mode: LaunchMode.externalApplication)) return;
    }
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  void dismiss() {
    dismissed = available?.version;
    notifyListeners();
  }
}
