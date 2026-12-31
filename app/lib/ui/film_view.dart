import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart' show VideoPlayerPlatform;

import '../core/tizen_player.dart';

/// The picture of the TV's own player with its subtitles (Samsung TVs; elsewhere media_kit's Video).
class FilmView extends StatelessWidget {
  const FilmView(this.player, {super.key, this.fit = BoxFit.contain});
  final Player player;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final p = player.platform;
    if (p is! TizenPlayer) return const ColoredBox(color: Colors.black);
    return ColoredBox(
      color: Colors.black,
      child: Stack(fit: StackFit.expand, children: [
        ValueListenableBuilder<int?>(
          valueListenable: p.view,
          builder: (_, id, _) {
            if (id == null) return const SizedBox.shrink();
            final w = p.state.width ?? 0, h = p.state.height ?? 0;
            return ClipRect(
              child: FittedBox(
                fit: fit,
                child: SizedBox(
                  width: w > 0 ? w.toDouble() : 16,
                  height: h > 0 ? h.toDouble() : 9,
                  // ignore: deprecated_member_use
                  child: VideoPlayerPlatform.instance.buildView(id),
                ),
              ),
            );
          },
        ),
        StreamBuilder<List<String>>(
          stream: player.stream.subtitle,
          initialData: player.state.subtitle,
          builder: (context, s) {
            final text = (s.data ?? const <String>[]).where((l) => l.isNotEmpty).join('\n');
            if (text.isEmpty) return const SizedBox.shrink();
            return Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(60, 0, 60, 36),
                child: Text(
                  text,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: MediaQuery.sizeOf(context).height * .045,
                    height: 1.3,
                    fontWeight: FontWeight.w500,
                    shadows: const [Shadow(blurRadius: 6), Shadow(blurRadius: 2, offset: Offset(1, 1))],
                  ),
                ),
              ),
            );
          },
        ),
      ]),
    );
  }
}
