import 'dart:io';
import 'dart:ui' show ImageFilter, TileMode;

import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/settings.dart';

/// The empty bars around the picture lit with its own colours: the same video stretched over the
/// whole area, blurred and dimmed, shown only outside the picture. Computers only.
///
/// Drawn over the video (among its controls), not under it: the library's full screen is a page of
/// its own that takes nothing else along.
class Glow extends StatelessWidget {
  const Glow({super.key, required this.controller, required this.fit});
  final VideoController controller;
  final BoxFit fit;

  static final supported = Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  /// This computer can't keep up with the video itself: no extra work for it.
  static final tooSlow = ValueNotifier(false);

  /// Where the picture lies in [area]; null when there is nothing to light.
  static Rect? hole(Size area, Rect? video, BoxFit fit) {
    if (video == null || video.width <= 1 || video.height <= 1 || area.isEmpty || fit != BoxFit.contain) return null;
    final size = applyBoxFit(fit, video.size, area).destination;
    if (area.width - size.width < 4 && area.height - size.height < 4) return null;
    return Alignment.center.inscribe(size, Offset.zero & area);
  }

  @override
  Widget build(BuildContext context) {
    if (!supported) return const SizedBox.shrink();
    return IgnorePointer(
      child: ListenableBuilder(
        listenable: Listenable.merge([Settings.shared, tooSlow, controller.notifier]),
        builder: (context, _) {
          final video = controller.notifier.value;
          if (!Settings.shared.glow || tooSlow.value || video == null) return const SizedBox.shrink();
          return ListenableBuilder(
            listenable: Listenable.merge([video.id, video.rect]),
            builder: (context, _) => LayoutBuilder(builder: (context, box) {
              final id = video.id.value;
              final picture = hole(box.biggest, video.rect.value, fit);
              if (id == null || picture == null) return const SizedBox.shrink();
              return RepaintBoundary(
                child: ClipPath(
                  clipper: _Bars(picture),
                  child: Stack(fit: StackFit.expand, children: [
                    ImageFiltered(
                      imageFilter: ImageFilter.blur(sigmaX: 40, sigmaY: 40, tileMode: TileMode.clamp),
                      child: Texture(textureId: id, filterQuality: FilterQuality.low),
                    ),
                    const ColoredBox(color: Color(0x73000000)),
                  ]),
                ),
              );
            }),
          );
        },
      ),
    );
  }
}

class _Bars extends CustomClipper<Path> {
  const _Bars(this.picture);
  final Rect picture;

  // Half a point over the picture's edge: no dark line between the two.
  @override
  Path getClip(Size size) => Path()
    ..fillType = PathFillType.evenOdd
    ..addRect(Offset.zero & size)
    ..addRect(picture.deflate(.5));

  @override
  bool shouldReclip(_Bars old) => old.picture != picture;
}
