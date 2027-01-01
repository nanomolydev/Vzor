import 'dart:async';
import 'dart:convert';
import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shorebird_code_push/shorebird_code_push.dart';
import 'package:url_launcher/url_launcher.dart';

import 'diag.dart';
import 'voice.dart';
import 'tizen.dart';

class Update {
  Update(this.version, this.notes);
  final String version;
  final String notes;
}

/// Checks the LiveContainer source (the CI keeps it current) and offers the new build for this platform.
class Updater extends ChangeNotifier {
  Updater._();
  static final shared = Updater._();

  static const source = 'https://raw.githubusercontent.com/nanomolydev/vzor/main/apps-flutter.json';
  static const release = 'https://github.com/nanomolydev/vzor/releases/download/flutter-latest';

  String current = '';
  Update? available;
  String? dismissed;
  DateTime _lastCheck = DateTime(2000);

  /// Over-the-air code patch (Shorebird): downloaded in the background, applied on restart.
  final _patches = ShorebirdUpdater();
  int? patch;
  bool patchReady = false;
  bool _patching = false;

  bool get show => (available != null && available!.version != dismissed) || (patchReady && dismissed != 'patch');

  /// "2.6.0" or "2.6.0, патч 3".
  String get currentLabel => patch == null ? current : '$current, патч $patch';

  Future<void> _checkPatch() async {
    if (_patching || patchReady || !_patches.isAvailable) return;
    _patching = true;
    try {
      patch ??= (await _patches.readCurrentPatch())?.number;
      var status = await _patches.checkForUpdate();
      if (status == UpdateStatus.outdated) {
        Diag.log('app', 'patch-downloading', {'current': patch});
        await _patches.update();
        status = await _patches.checkForUpdate();
      }
      if (status == UpdateStatus.restartRequired) {
        patchReady = true;
        Diag.log('app', 'patch-ready', {'next': (await _patches.readNextPatch())?.number});
        notifyListeners();
      }
    } catch (e) {
      Diag.log('app', 'patch-failed', {'error': '$e'});
    } finally {
      _patching = false;
    }
  }

  static const _channel = MethodChannel('vzor/app');

  /// Applies a downloaded patch. Android relaunches by itself; elsewhere the app closes and is opened again.
  Future<bool> restart() async {
    Diag.log('app', 'restart-for-patch');
    if (Platform.isAndroid) {
      try {
        await _channel.invokeMethod('restart');
        return true;
      } catch (_) {}
    }
    return false;
  }

  Future<void> check({bool force = false}) async {
    if (Tizen.on) {
      // Installed from a computer: there is no build to offer. Only the version, for the settings.
      if (current.isEmpty) current = (await PackageInfo.fromPlatform()).version;
      return notifyListeners();
    }
    if (!force && DateTime.now().difference(_lastCheck).inMinutes < 10) return;
    _lastCheck = DateTime.now();
    try {
      if (current.isEmpty) current = (await PackageInfo.fromPlatform()).version;
      unawaited(_checkPatch().then((_) => notifyListeners()));
      final String latest, notes;
      if (Platform.isIOS) {
        // LiveContainer installs from the source, which CI updates as soon as the IPA is up.
        final v = ((jsonDecode(await _fetchSource()) as Map)['apps'] as List).first['versions'][0] as Map;
        latest = '${v['version']}';
        notes = '${v['localizedDescription'] ?? ''}';
      } else {
        // Written after all other files are uploaded, so the APK or installer is already the new one.
        final j = jsonDecode(await _fetchLatest()) as Map;
        // A release for some systems only names their version under "platforms"; "version" stays
        // the one every system has.
        final mine = j['platforms'] is Map ? (j['platforms'] as Map)[Platform.operatingSystem] : null;
        latest = '${mine ?? j['version']}';
        notes = '${j['notes'] ?? ''}';
      }
      if (_newer(latest, current)) {
        available = Update(latest, notes);
        Diag.log('app', 'update-available', {'current': current, 'latest': latest});
        notifyListeners();
      }
    } catch (e) {
      Diag.log('app', 'update-check-failed', {'error': '$e'});
    }
  }

  /// The GitHub API serves the file fresh; raw.githubusercontent.com caches it for up to 5 minutes.
  static const api = 'https://api.github.com/repos/nanomolydev/vzor/contents/apps-flutter.json?ref=main';

  Future<String> _fetchLatest() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final req = await client.getUrl(Uri.parse('$release/latest.json?t=${DateTime.now().millisecondsSinceEpoch}'));
      req.headers.set('Cache-Control', 'no-cache');
      final resp = await req.close().timeout(const Duration(seconds: 12));
      final text = await resp.transform(utf8.decoder).join();
      if (resp.statusCode == 200 && text.contains('"version"')) return text;
      throw Exception('latest.json: ${resp.statusCode}');
    } finally {
      client.close();
    }
  }

  Future<String> _fetchSource() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      for (final (url, headers) in [
        (api, {'Accept': 'application/vnd.github.raw+json', 'User-Agent': 'Vzor'}),
        ('$source?t=${DateTime.now().millisecondsSinceEpoch}', {'Cache-Control': 'no-cache'}),
      ]) {
        try {
          final req = await client.getUrl(Uri.parse(url));
          headers.forEach(req.headers.set);
          final resp = await req.close().timeout(const Duration(seconds: 12));
          final text = await resp.transform(utf8.decoder).join();
          if (resp.statusCode == 200 && text.contains('"versions"')) return text;
        } catch (_) {}
      }
      throw Exception('source unavailable');
    } finally {
      client.close();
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
      ? 'Vzor-ios-unsigned.ipa'
      : Platform.isAndroid
          // The APK for this processor (one per processor since 2.9.19; before, both names were
          // the same file for all of them).
          ? !Voice.available
              ? 'Vzor-android-tv.apk'
              : (Abi.current() == Abi.androidArm ? 'Vzor-android-armv7.apk' : 'Vzor-android-arm64.apk')
          : Platform.isMacOS
              ? 'Vzor-macos.dmg'
              : Platform.isWindows
                  // Installed by Vzor-windows-setup.exe (since 2.9.20): the installer again; a copy
                  // unpacked from the zip by hand: the zip.
                  ? (_bySetup ? 'Vzor-windows-setup.exe' : 'Vzor-windows.zip')
                  // Started from the AppImage (it sets APPIMAGE): the new AppImage.
                  : Platform.environment.containsKey('APPIMAGE')
                      ? 'Vzor-linux-x86_64.AppImage'
                      // Installed from the .deb (/opt/vzor, apt upgrade updates it too).
                      : Platform.resolvedExecutable.startsWith('/opt/vzor/')
                          ? 'Vzor-linux-amd64.deb'
                          : 'Vzor-linux-x64.tar.gz';

  /// The installer's uninstaller next to vzor.exe (.github/windows-setup.iss).
  static bool get _bySetup =>
      Platform.isWindows && File('${File(Platform.resolvedExecutable).parent.path}\\unins000.exe').existsSync();

  /// The Windows installer is being downloaded (the banner shows it instead of the button).
  bool installing = false;

  /// iOS: hands the IPA to LiveContainer; Windows installed by the installer: downloads it and
  /// runs it silently (it closes Vzor, updates it and opens it again); elsewhere the browser
  /// downloads the new build.
  Future<void> install() async {
    if (installing) return;
    final url = '$release/$_file';
    Diag.log('app', 'update-install', {'file': _file});
    if (Platform.isIOS) {
      final lc = Uri.parse('livecontainer://install?url=${Uri.encodeComponent(url)}');
      if (await launchUrl(lc, mode: LaunchMode.externalApplication)) return;
    }
    if (_bySetup) {
      installing = true;
      notifyListeners();
      try {
        final setup = File('${Directory.systemTemp.path}\\Vzor-windows-setup.exe');
        final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
        try {
          final resp = await (await client.getUrl(Uri.parse(url))).close();
          if (resp.statusCode != 200) throw Exception('HTTP ${resp.statusCode}');
          await resp.pipe(setup.openWrite());
        } finally {
          client.close();
        }
        Diag.log('app', 'update-setup-run', {'bytes': setup.lengthSync()});
        await Process.start(setup.path, ['/SILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/LAUNCH=1'],
            mode: ProcessStartMode.detached);
        exit(0);
      } catch (e) {
        Diag.log('app', 'update-setup-failed', {'error': '$e'});
        installing = false;
        notifyListeners();
      }
    }
    await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
  }

  void dismiss() {
    dismissed = available?.version ?? (patchReady ? 'patch' : null);
    notifyListeners();
  }
}
