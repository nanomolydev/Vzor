import 'dart:async';
import 'dart:io';
import 'dart:math' show min;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../core/diag.dart';
import '../core/settings.dart';

/// The empty bars around the picture lit with its own colours: the blurred edge of
/// the video mirrored outwards, so that each place goes on with the colour next to it. Computers only. Black bars that
/// are part of the file itself (see [FileBars]) are lit too.
///
/// It keeps up with the film: a cut takes about a tenth of a second to come through.
///
/// Drawn over the video (among its controls), not under it: the library's full screen is a page of
/// its own that takes nothing else along.
class Glow extends StatelessWidget {
  const Glow({super.key, required this.controller, required this.fit, required this.bars});
  final VideoController controller;
  final FileBars bars;
  final BoxFit fit;

  static final supported = Platform.isMacOS || Platform.isWindows || Platform.isLinux;

  /// This computer can't keep up with the video itself: no extra work for it.
  static final tooSlow = ValueNotifier(false);

  /// Where the picture lies in [area]; null when there is nothing to light.
  static Rect? hole(Size area, Rect? video, BoxFit fit, [Offset bars = Offset.zero]) {
    if (video == null || video.width <= 1 || video.height <= 1 || area.isEmpty || fit != BoxFit.contain) return null;
    final size = applyBoxFit(fit, video.size, area).destination;
    final whole = Alignment.center.inscribe(size, Offset.zero & area);
    final picture = EdgeInsets.symmetric(horizontal: size.width * bars.dx, vertical: size.height * bars.dy).deflateRect(whole);
    if (area.width - picture.width < 4 && area.height - picture.height < 4) return null;
    return picture;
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
            listenable: Listenable.merge([video.id, video.rect, bars]),
            builder: (context, _) => LayoutBuilder(builder: (context, box) {
              final id = video.id.value;
              final picture = hole(box.biggest, video.rect.value, fit, bars.value);
              if (id == null || picture == null || !bars.settled) return const SizedBox.shrink();
              return _Light(id: id, picture: picture, bars: bars.value, player: controller.player);
            }),
          );
        },
      ),
    );
  }
}

class _Light extends StatefulWidget {
  const _Light({required this.id, required this.picture, required this.bars, required this.player});
  final int id;
  final Rect picture;
  final Offset bars;
  final Player player;

  @override
  State<_Light> createState() => _LightState();
}

class _LightState extends State<_Light> {
  /// The video is drawn this small (hidden behind the picture), and the glow is made of that.
  static const _small = Size(96, 54);
  static const _every = Duration(milliseconds: 42);

  final _source = GlobalKey();
  final _shown = ValueNotifier<int>(0);
  Timer? _timer;
  ui.Image? _to;
  Duration? _seen;
  int _still = 0;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(_every, (_) => _take());
  }

  Future<void> _take() async {
    if (_busy) return;
    // Paused: two seconds more to settle, then nothing until it plays or jumps.
    final at = widget.player.state.position;
    _still = at == _seen ? _still + 1 : 0;
    _seen = at;
    if (_still > 48) return;
    final source = _source.currentContext?.findRenderObject();
    if (source is! RenderRepaintBoundary) return;
    _busy = true;
    try {
      final frame = await source.toImage();
      // Until there is something but black the video itself is shown blurred: where the system gives
      // no copy of the video's texture, it stays so.
      if (mounted && (_to != null || await _hasLight(frame)) && mounted) _next(frame);
      frame.dispose();
    } catch (_) {
    } finally {
      _busy = false;
    }
  }

  static Future<bool> _hasLight(ui.Image image) async {
    final data = await image.toByteData();
    if (data == null) return false;
    for (var i = 0; i + 3 < data.lengthInBytes; i += 4) {
      if (data.getUint8(i) > 24 || data.getUint8(i + 1) > 24 || data.getUint8(i + 2) > 24) return true;
    }
    return false;
  }

  void _next(ui.Image frame) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final last = _to;
    if (last != null) canvas.drawImage(last, Offset.zero, Paint());
    // A part of the colours before stays: a short flash hardly shows.
    canvas.drawImage(
      frame,
      Offset.zero,
      Paint()
        ..color = Color.fromRGBO(0, 0, 0, last == null ? 1 : .7)
        ..imageFilter = ui.ImageFilter.blur(sigmaX: 7, sigmaY: 5, tileMode: TileMode.clamp),
    );
    final drawn = recorder.endRecording();
    final image = drawn.toImageSync(_small.width.toInt(), _small.height.toInt());
    drawn.dispose();
    _to = image;
    _shown.value++;
    last?.dispose();
    if (last == null) setState(() {});
  }

  @override
  void dispose() {
    _timer?.cancel();
    _to?.dispose();
    _shown.dispose();
    super.dispose();
  }

  /// The video without the file's own bars, stretched over [size].
  Widget _video(Size size) {
    final w = size.width / (1 - 2 * widget.bars.dx), h = size.height / (1 - 2 * widget.bars.dy);
    return ClipRect(
      child: OverflowBox(
        minWidth: w,
        maxWidth: w,
        minHeight: h,
        maxHeight: h,
        child: Texture(textureId: widget.id, filterQuality: FilterQuality.medium),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, box) {
      final picture = widget.picture;
      final upright = picture.top > picture.left;
      final from = upright ? picture.top / box.maxHeight : picture.left / box.maxWidth;
      final blur = (box.biggest.shortestSide * .14).clamp(30.0, 160.0);
      return RepaintBoundary(
        child: ClipPath(
          clipper: _Bars(picture),
          child: Stack(fit: StackFit.expand, children: [
            Center(
              child: SizedBox.fromSize(size: _small, child: RepaintBoundary(key: _source, child: _video(_small))),
            ),
            if (_to == null)
              ImageFiltered(
                imageFilter: ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur, tileMode: TileMode.clamp),
                child: _video(box.biggest),
              )
            else
              RepaintBoundary(child: CustomPaint(painter: _Flow(this, picture))),
            // Brightest at the picture, melting away towards the edge of the screen.
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: upright ? Alignment.topCenter : Alignment.centerLeft,
                  end: upright ? Alignment.bottomCenter : Alignment.centerRight,
                  colors: const [
                    Color(0x58000000), Color(0x28000000), Color(0x00000000), //
                    Color(0x00000000), Color(0x28000000), Color(0x58000000),
                  ],
                  stops: [0, from * .5, from, 1 - from, 1 - from * .5, 1],
                ),
              ),
            ),
          ]),
        ),
      );
    });
  }
}

class _Flow extends CustomPainter {
  _Flow(this.light, this.picture) : super(repaint: light._shown);
  final _LightState light;
  final Rect picture;

  @override
  void paint(Canvas canvas, Size size) {
    final i = light._to;
    if (i == null) return;
    final w = i.width.toDouble(), h = i.height.toDouble();
    final paint = Paint()..filterQuality = FilterQuality.medium;
    // Only this much of the picture at each edge: from deeper in, bright spots came up in mid-bar.
    const deep = .12;
    void bar(Rect from, Rect to, {bool upright = false}) {
      if (to.width < 1 || to.height < 1) return;
      canvas
        ..save()
        ..translate(to.center.dx, to.center.dy)
        ..scale(upright ? 1 : -1, upright ? -1 : 1)
        ..drawImageRect(i, from, Rect.fromCenter(center: Offset.zero, width: to.width, height: to.height), paint)
        ..restore();
    }

    bar(Rect.fromLTWH(0, 0, w * deep, h), Rect.fromLTRB(0, picture.top, picture.left + 1, picture.bottom));
    bar(Rect.fromLTWH(w * (1 - deep), 0, w * deep, h), Rect.fromLTRB(picture.right - 1, picture.top, size.width, picture.bottom));
    bar(Rect.fromLTWH(0, 0, w, h * deep), Rect.fromLTRB(0, 0, size.width, picture.top + 1), upright: true);
    bar(Rect.fromLTWH(0, h * (1 - deep), w, h * deep), Rect.fromLTRB(0, picture.bottom - 1, size.width, size.height), upright: true);
  }

  @override
  bool shouldRepaint(_Flow old) => old.light != light || old.picture != picture;
}

class _Bars extends CustomClipper<Path> {
  const _Bars(this.picture);
  final Rect picture;

  // Half a point over the picture's edge: no dark line between the two. Where there is no bar,
  // nothing at all.
  @override
  Path getClip(Size size) {
    final sides = picture.left >= 1, ends = picture.top >= 1;
    return Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addRect(Rect.fromLTRB(
        sides ? picture.left + .5 : 0,
        ends ? picture.top + .5 : 0,
        sides ? picture.right - .5 : size.width,
        ends ? picture.bottom - .5 : size.height,
      ));
  }

  @override
  bool shouldReclip(_Bars old) => old.picture != picture;
}

/// Black bars inside the video file: the share of its width (dx) and height (dy) each one takes.
/// Found on frames looked at now and then. Within one file they only get smaller, so a dark scene
/// can't hide a part of the picture for long.
class FileBars extends ValueNotifier<Offset> {
  FileBars(this.player) : super(Offset.zero) {
    _opened = player.stream.playlist.listen((_) => _reset());
    _timer = Timer.periodic(const Duration(milliseconds: 700), (_) => _look());
  }

  final Player player;
  late final StreamSubscription<Playlist> _opened;
  late final Timer _timer;
  final _rows = BarGuess(.18), _columns = BarGuess(.22);
  int _ticks = 0, _file = 0;
  bool _busy = false, _gone = false;

  /// Known whether there are bars (or looked for long enough): no glow around black bars before.
  bool settled = false;

  void _settle() {
    if (settled || _gone || !(_ticks > 10 || _rows.known && _columns.known)) return;
    settled = true;
    notifyListeners();
  }

  void _reset() {
    _file++;
    _ticks = 0;
    settled = false;
    _rows.reset();
    _columns.reset();
    if (_gone) return;
    value = Offset.zero;
    notifyListeners();
  }

  Future<void> _look() async {
    if (_busy || _gone || !Settings.shared.glow || Glow.tooSlow.value || !player.state.playing) return;
    if (_rows.none && _columns.none) return;
    // Often at first, then only to notice bars that got smaller.
    if (_ticks > 10 && ++_ticks % 7 != 0) return;
    final w = player.state.width ?? 0, h = player.state.height ?? 0;
    if (w < 64 || h < 64) return;
    if (_ticks <= 10) _ticks++;
    _busy = true;
    final file = _file;
    try {
      final frame = await player.screenshot(format: null);
      if (frame == null || _gone || file != _file) return;
      if (frame.length % h != 0 || frame.length ~/ h < w * 4) return;
      _rows.add(measure(frame, w, h, rows: true, most: _rows.most));
      _columns.add(measure(frame, w, h, rows: false, most: _columns.most));
      final found = Offset(_columns.bar, _rows.bar);
      if (found == value) return;
      value = found;
      Diag.log('player', 'file-bars', {'x': found.dx, 'y': found.dy, 'w': w, 'h': h});
    } catch (_) {
    } finally {
      _busy = false;
      _settle();
    }
  }

  /// How far the black goes in from both sides of a BGRx [frame], as shares, and whether the
  /// picture starts there along a good part of the line (a logo on black does not).
  static ({double a, double b, bool edge}) measure(Uint8List frame, int w, int h, {required bool rows, required double most}) {
    final stride = frame.length ~/ h, lines = rows ? h : w, across = rows ? w : h;
    int lit(int line, int over) {
      var n = 0;
      for (var k = 0; k < 48; k++) {
        final c = (k * 2 + 1) * across ~/ 96;
        final i = rows ? line * stride + c * 4 : c * stride + line * 4;
        if (frame[i] > over || frame[i + 1] > over || frame[i + 2] > over) n++;
      }
      return n;
    }

    final cap = (lines * most).ceil();
    (int, bool) side(int Function(int) at) {
      var n = 0;
      while (n < cap && lit(at(n), 12) <= 1) {
        n++;
      }
      return (n, n < cap && lit(at(n + 4), 16) >= 14);
    }

    final a = side((n) => n), b = side((n) => lines - 1 - n);
    return (a: a.$1 / lines, b: b.$1 / lines, edge: a.$2 && b.$2);
  }

  @override
  void dispose() {
    _gone = true;
    _opened.cancel();
    _timer.cancel();
    super.dispose();
  }
}

/// The pair of bars along one direction, from several frames.
class BarGuess {
  BarGuess(this.most) : _bound = most;

  /// Bars wider than this are taken for a dark scene.
  final double most;
  double _bound;
  double? _last;
  bool _sure = false;

  /// There are certainly no bars.
  bool get none => _bound < .006;
  bool get known => _sure || none;

  /// A little over the edge: its last lines are often half black.
  double get bar => !_sure || none ? 0 : _bound + .002;

  void reset() {
    _bound = most;
    _last = null;
    _sure = false;
  }

  void add(({double a, double b, bool edge}) m) {
    final both = min(m.a, m.b);
    _bound = min(_bound, both);
    if (_sure || !m.edge || (m.a - m.b).abs() > .01) return;
    // The same on two frames.
    if (_last != null && (_last! - both).abs() < .006) _sure = true;
    _last = both;
  }
}
