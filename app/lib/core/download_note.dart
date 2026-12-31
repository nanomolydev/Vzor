import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ui/widgets.dart' show formatBytes;
import 'diag.dart';
import 'downloads.dart';

/// Android: a notification with the progress of the downloads, and with it the right to go on
/// while the app is in the background or the screen is off (DownloadService.kt).
class DownloadNote {
  static const _app = MethodChannel('vzor/app');
  static Timer? _timer;
  static bool _busy = false;

  /// Android refused (its hours are used up): asked again no sooner than this.
  static DateTime? _refused;

  static void init() {
    if (!Platform.isAndroid) return;
    DownloadCenter.shared.addListener(_changed);
    _changed();
  }

  static void _changed() {
    if (_timer != null || DownloadCenter.shared.running.isEmpty) return;
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _tell());
    _ask();
    _tell();
  }

  /// Once: without the permission the downloads go on all the same, only unseen.
  static Future<void> _ask() async {
    try {
      final p = await SharedPreferences.getInstance();
      if (p.getBool('asked.notifications') ?? false) return;
      await p.setBool('asked.notifications', true);
      await _app.invokeMethod<void>('askNotifications');
    } catch (_) {}
  }

  static Future<void> _tell() async {
    if (_busy) return;
    _busy = true;
    try {
      final c = DownloadCenter.shared, now = c.running;
      if (now.isEmpty) {
        _timer?.cancel();
        _timer = null;
        await _app.invokeMethod<bool>('downloads');
        // One more may have started while this was being said.
        if (c.running.isNotEmpty) scheduleMicrotask(_changed);
        return;
      }
      final r = _refused;
      if (r != null && DateTime.now().difference(r) < const Duration(minutes: 1)) return;
      final (title, text, percent) = describe(now, c.activeCount - now.length, now.fold(0, (a, i) => a + c.speed(i.id)));
      final ok = await _app.invokeMethod<bool>('downloads', {'title': title, 'text': text, 'percent': percent}) ?? false;
      if (!ok && r == null) Diag.log('download', 'background-refused', {});
      _refused = ok ? null : DateTime.now();
    } catch (e) {
      _refused = DateTime.now();
    } finally {
      _busy = false;
    }
  }

  /// The notification's title, text and percent (-1: not known yet).
  static (String, String, int) describe(List<DownloadItem> now, int waiting, double speed) {
    final one = now.length == 1 ? now.first : null;
    final sized = now.isNotEmpty && now.every((i) => i.total > 0);
    final percent = sized ? (now.fold(0.0, (a, i) => a + i.progress) / now.length * 100).floor() : -1;
    final title = one == null
        ? 'Скачивается: ${now.length}'
        : [one.media.title, if (!one.episode.isMovie) one.episode.longLabel].join(', ');
    final text = [
      percent < 0 ? 'Скачивается' : '$percent%',
      if (speed > 0) '${formatBytes(speed.round())}/с',
      if (waiting > 0) 'ещё в очереди: $waiting',
    ].join(' · ');
    return (title, text, percent);
  }
}
