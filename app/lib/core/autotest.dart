import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'dart:ui' show Rect, Size;

import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import 'build_info.dart';
import 'diag.dart';
import 'models.dart';
import '../ui/float_window.dart';

/// A room check run by the app itself, two copies on one computer: VZOR_AUTOTEST holds JSON
/// such as {"role":"host","prov":"alloha","url":"https://…","title":"…","ep":"1-8","at":120,
/// "script":[[180,"seek",600],[300,"episode","1-7",100],[480,"quit"]]}.
///
/// The host opens the film on its player and makes a room, its code goes to a file; the guest
/// waits for the file and joins on its own player. Both write where they are every 2 s
/// ("autotest" "pos") to their own log (events-host.jsonl, events-guest.jsonl), and the host runs
/// the script: seconds from when its video started, what to do. Normal starts never see this.
class AutoTest {
  static final Map<String, dynamic>? cfg = () {
    final raw = Platform.environment['VZOR_AUTOTEST'] ?? _phone();
    if (raw == null || raw.isEmpty) return null;
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return null;
    }
  }();

  /// Android test builds have no environment to be given it by: a file put beside the voice's recordings
  /// over adb, good for one start.
  static String? _phone() {
    if (!Platform.isAndroid || kBuild.isEmpty) return null;
    try {
      final f = File('/storage/emulated/0/Android/data/com.nanomolydev.vzor/files/autotest.json');
      if (!f.existsSync()) return null;
      final s = f.readAsStringSync();
      f.deleteSync();
      return s;
    } catch (_) {
      return null;
    }
  }

  static bool get on => cfg != null;

  /// The voice's self-check: the film is heard, and the microphone goes to this device itself.
  static bool get voice => cfg?['voice'] == true;
  static String get role => '${cfg?['role'] ?? 'host'}';
  static bool get host => role == 'host';

  /// The player this copy plays (overrides the remembered choice).
  static Provider? get provider => Provider.values.where((p) => p.name == cfg?['prov']).firstOrNull;

  static Future<File> codeFile() async => File('${(await getApplicationSupportDirectory()).path}/autotest-code.txt');

  /// Set by the app: what it can do for the test (open the film, make or join a room, jump,
  /// switch episodes, say where it is). Kept here so this file needs nothing from the UI.
  static late Future<void> Function(String url, String title, String ep, double at) openFilm;
  static late Future<void> Function(String code) joinRoom;
  static late Future<String?> Function() makeRoom;
  static late void Function(double secs) seek;
  static late void Function(bool play) playPause;
  /// ACDN's quality or dub, as if tapped in the menu.
  static late void Function(String what, int n) pick;
  static late void Function(String ep, double at) episode;
  /// The glow around the picture on or off, to compare the load.
  static void Function(bool on)? glow;
  static void Function()? full;
  /// Measures the playing link against the one the hidden players read (KINOGO: its lowest
  /// quality), to see that both have the same timeline.
  static Future<void> Function()? check;
  static late Map<String, Object?>? Function() where;

  static Future<void> run() async {
    final c = cfg!;
    Diag.log('autotest', 'start', {'role': role, 'prov': c['prov']});
    // Small and over every other window, in the top right corner: a window fully covered (by the
    // other copy or another app) gets no frames, so the player screen pushed in it was not built,
    // and its timers were held back for minutes.
    try {
      await windowManager.setAlwaysOnTop(true);
      // The size kept from the owner's own copy may be the whole screen.
      if (await windowManager.isMaximized()) await windowManager.unmaximize();
      await windowManager.setMinimumSize(const Size(240, 135));
      // "hidden": nothing to be seen or clicked, whatever size the window takes.
      if (c['hidden'] == true) {
        await windowManager.setOpacity(0);
        await windowManager.setIgnoreMouseEvents(true);
        // The whole screen since before the player.
        if (c['whole'] == true) await FloatWindow.enterFull();
      }
      // "bounds": [x, y, w, h] puts the window elsewhere (bigger windows to film a demo).
      final b = (c['bounds'] as List?)?.map((v) => (v as num).toDouble()).toList();
      await windowManager.setBounds(b != null && b.length == 4
          ? Rect.fromLTWH(b[0], b[1], b[2], b[3])
          : Rect.fromLTWH(1150, host ? 40 : 220, 300, 170));
    } catch (_) {}
    // "shot": only the window is placed, the app is left as it is (pictures of its screens).
    if (role == 'shot') return;
    await Future<void>.delayed(const Duration(seconds: 4));
    final f = await codeFile();
    if (host) {
      if (f.existsSync()) f.deleteSync();
      // Until the video plays; the film is opened again every 30 s (the site sometimes answers
      // with another page).
      final began = DateTime.now();
      var opened = DateTime(0);
      while (where()?['started'] != true) {
        if (DateTime.now().difference(began) > const Duration(minutes: 4)) return _quit('host video never started');
        if (DateTime.now().difference(opened) > const Duration(seconds: 30)) {
          opened = DateTime.now();
          await openFilm('${c['url']}', '${c['title'] ?? ''}', '${c['ep']}', (c['at'] as num?)?.toDouble() ?? 0);
        }
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      // "solo": the player alone, no room.
      if (c['solo'] != true) {
        final code = await makeRoom();
        if (code == null) return _quit('no room');
        f.writeAsStringSync(code);
        Diag.log('autotest', 'room', {'code': code});
      }
    } else {
      final began = DateTime.now();
      while (!f.existsSync()) {
        if (DateTime.now().difference(began) > const Duration(minutes: 4)) return _quit('no room code');
        await Future<void>.delayed(const Duration(seconds: 1));
      }
      await joinRoom(f.readAsStringSync().trim());
    }
    final t0 = DateTime.now();
    Timer.periodic(const Duration(seconds: 2), (_) {
      final w = where();
      if (w != null) Diag.log('autotest', 'pos', {'role': role, 'wall': DateTime.now().millisecondsSinceEpoch, ...w});
    });
    final script = [for (final s in (c['script'] as List?) ?? const []) s as List];
    final quitAt = (c['quit'] as num?)?.toDouble() ?? 600;
    if (!host) {
      await Future<void>.delayed(Duration(milliseconds: (quitAt * 1000).round()));
      return _quit('done');
    }
    for (final s in script) {
      final at = (s[0] as num).toDouble();
      final wait = Duration(milliseconds: (at * 1000).round()) - DateTime.now().difference(t0);
      if (wait > Duration.zero) await Future<void>.delayed(wait);
      Diag.log('autotest', 'step', {'at': at, 'do': s.skip(1).join(' ')});
      switch (s[1]) {
        case 'seek':
          seek((s[2] as num).toDouble());
        case 'pause':
          playPause(false);
        case 'play':
          playPause(true);
        case 'episode':
          episode('${s[2]}', s.length > 3 ? (s[3] as num).toDouble() : 0);
        case 'quality' || 'dub':
          pick('${s[1]}', (s[2] as num).toInt());
        case 'full':
          full?.call();
        case 'glow':
          glow?.call(s[2] == true);
        case 'check':
          check?.call();
        case 'quit':
          return _quit('done');
      }
    }
  }

  static Future<void> _quit(String why) async {
    Diag.log('autotest', 'quit', {'role': role, 'why': why});
    await Future<void>.delayed(const Duration(seconds: 1));
    exit(0);
  }
}
