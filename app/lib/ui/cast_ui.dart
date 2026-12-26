import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
// ignore: depend_on_referenced_packages
import 'package:wakelock_plus/wakelock_plus.dart';

import '../core/cast.dart';
import 'widgets.dart';

/// Picks a TV in the home network; null when closed.
Future<CastDevice?> pickTv(BuildContext context) => showModalBottomSheet<CastDevice>(
      context: context,
      backgroundColor: AppColors.card,
      constraints: const BoxConstraints(maxWidth: 480),
      builder: (_) => const _Picker(),
    );

class _Picker extends StatefulWidget {
  const _Picker();

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  final found = <CastDevice>[];
  bool looking = true;

  @override
  void initState() {
    super.initState();
    _look();
  }

  Future<void> _look() async {
    setState(() {
      looking = true;
      found.clear();
    });
    try {
      await CastFinder.run((d) {
        if (mounted) setState(() => found.add(d));
      });
    } catch (_) {}
    if (mounted) setState(() => looking = false);
  }

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 16, 8, 12),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(children: [
                const Expanded(child: Text('Показать на телевизоре', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600))),
                if (looking)
                  const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                else
                  IconButton(tooltip: 'Искать снова', onPressed: _look, icon: const Icon(CupertinoIcons.refresh, size: 20)),
              ]),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ListView(shrinkWrap: true, children: [
                for (final d in found)
                  ListTile(
                    leading: const Icon(CupertinoIcons.tv, color: AppColors.accent),
                    title: Text(d.name),
                    subtitle: Text(d.kind),
                    onTap: () => Navigator.of(context).pop(d),
                  ),
              ]),
            ),
            if (found.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Text(
                    looking
                        ? 'Ищу телевизоры в домашней сети'
                        : 'Телевизор не нашёлся. Включи его, проверь, что он в той же сети Wi-Fi, и разреши приложению доступ к локальной сети. VPN тоже может мешать.',
                    style: const TextStyle(color: AppColors.secondary)),
              ),
          ]),
        ),
      );
}

/// The film is on a TV: its controls. Pops with the place it stopped at.
class CastScreen extends StatefulWidget {
  const CastScreen({super.key, required this.cast, required this.onPlace});
  final Cast cast;
  final void Function(Duration position, Duration duration) onPlace;

  @override
  State<CastScreen> createState() => _CastScreenState();
}

class _CastScreenState extends State<CastScreen> {
  Cast get c => widget.cast;
  double? _drag, _loud;
  int _saved = 0;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
    // The film goes through this device: asleep, it would stop on the TV.
    unawaited(WakelockPlus.enable().catchError((Object _) {}));
  }

  @override
  void dispose() {
    c.removeListener(_changed);
    unawaited(WakelockPlus.disable().catchError((Object _) {}));
    unawaited(c.stop());
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    final s = c.position.inSeconds;
    if (c.playing && (s - _saved).abs() >= 10) {
      _saved = s;
      widget.onPlace(c.position, c.duration);
    }
    setState(() {});
    if (c.ended) _leave();
  }

  void _leave() {
    if (_leaving) return;
    _leaving = true;
    widget.onPlace(c.position, c.duration);
    Navigator.of(context).pop(c.position);
  }

  static String _time(Duration d) {
    String two(int n) => '$n'.padLeft(2, '0');
    return d.inHours > 0 ? '${d.inHours}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}' : '${two(d.inMinutes)}:${two(d.inSeconds % 60)}';
  }

  @override
  Widget build(BuildContext context) {
    final len = c.duration.inSeconds.toDouble();
    final at = (_drag ?? c.position.inSeconds.toDouble()).clamp(0.0, len > 0 ? len : 0.0);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (did, _) {
        if (!did) _leave();
      },
      child: Scaffold(
        backgroundColor: AppColors.bg,
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Column(children: [
                  if (c.film.poster.isNotEmpty)
                    ClipRRect(borderRadius: BorderRadius.circular(14), child: SizedBox(width: 130, height: 195, child: NetImage(c.film.poster))),
                  const SizedBox(height: 18),
                  Text(c.film.title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 6),
                  Text(c.error ?? (c.waiting && !c.playing ? 'Загружается на «${c.device.name}»' : 'Идёт на «${c.device.name}»'),
                      textAlign: TextAlign.center, style: TextStyle(color: c.error == null ? AppColors.secondary : Colors.redAccent)),
                  const SizedBox(height: 18),
                  if (len > 0) ...[
                    Slider(
                      value: at,
                      max: len,
                      onChanged: (v) => setState(() => _drag = v),
                      onChangeEnd: (v) async {
                        await c.seek(Duration(seconds: v.round()));
                        if (mounted) setState(() => _drag = null);
                      },
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 22),
                      child: Row(mainAxisAlignment: MainAxisAlignment.spaceBetween, children: [
                        Text(_time(Duration(seconds: at.round())), style: const TextStyle(color: AppColors.secondary)),
                        Text(_time(c.duration), style: const TextStyle(color: AppColors.secondary)),
                      ]),
                    ),
                  ],
                  Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    IconButton(
                        tooltip: 'Назад на 10 секунд', iconSize: 30, icon: const Icon(CupertinoIcons.gobackward_10),
                        onPressed: () => c.seek(c.position - const Duration(seconds: 10))),
                    const SizedBox(width: 12),
                    IconButton(
                        tooltip: c.playing ? 'Пауза' : 'Продолжить', iconSize: 52, autofocus: true,
                        icon: Icon(c.playing ? CupertinoIcons.pause_circle_fill : CupertinoIcons.play_circle_fill, color: AppColors.accent),
                        onPressed: c.toggle),
                    const SizedBox(width: 12),
                    IconButton(
                        tooltip: 'Вперёд на 10 секунд', iconSize: 30, icon: const Icon(CupertinoIcons.goforward_10),
                        onPressed: () => c.seek(c.position + const Duration(seconds: 10))),
                  ]),
                  if (c.volume != null)
                    Row(children: [
                      const Icon(CupertinoIcons.speaker_1_fill, size: 18, color: AppColors.secondary),
                      Expanded(
                        child: Slider(
                          value: (_loud ?? c.volume!).clamp(0.0, 1.0),
                          onChanged: (v) => setState(() => _loud = v),
                          onChangeEnd: (v) async {
                            await c.setVolume(v);
                            if (mounted) setState(() => _loud = null);
                          },
                        ),
                      ),
                      const Icon(CupertinoIcons.speaker_3_fill, size: 18, color: AppColors.secondary),
                    ]),
                  const SizedBox(height: 14),
                  FilledButton.tonal(onPressed: _leave, child: const Text('Вернуть на это устройство')),
                  const SizedBox(height: 14),
                  const Text('Видео идёт через это устройство: не закрывай приложение, пока смотришь.',
                      textAlign: TextAlign.center, style: TextStyle(color: AppColors.secondary, fontSize: 12)),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
