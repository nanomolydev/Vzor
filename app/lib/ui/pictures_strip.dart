import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/pictures.dart';
import '../core/site.dart';
import 'widgets.dart';

ImageProvider _net(String url) => NetworkImage(url, headers: url.startsWith(SiteClient.base) ? SiteClient.shared.imageHeaders : const {});

/// A title's pictures in a row, each whole in its own shape; one opens over the whole screen. A
/// picture takes its place once it has come: a trailer may have no such frame.
class PicturesStrip extends StatefulWidget {
  const PicturesStrip(this.shots, {super.key});
  final List<Shot> shots;

  @override
  State<PicturesStrip> createState() => _PicturesStripState();
}

class _PicturesStripState extends State<PicturesStrip> {
  static const _height = 170.0;
  final _shape = <String, double>{};
  final _live = <String, (ImageStream, ImageStreamListener)>{};
  final _again = <Timer>[];
  final _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _ask();
  }

  @override
  void didUpdateWidget(PicturesStrip old) {
    super.didUpdateWidget(old);
    if (!identical(old.shots, widget.shots)) _ask();
  }

  void _ask() {
    for (final s in widget.shots) {
      if (!_shape.containsKey(s.thumb) && !_live.containsKey(s.thumb)) _load(s.thumb, 0);
    }
  }

  ImageProvider _thumb(String url) => ResizeImage(_net(url), height: (_height * 2).round(), policy: ResizeImagePolicy.fit);

  void _load(String url, int tries) {
    final stream = _thumb(url).resolve(ImageConfiguration.empty);
    late ImageStreamListener l;
    l = ImageStreamListener((i, _) {
      final shape = i.image.width / i.image.height;
      i.dispose();
      if (mounted && _shape[url] != shape) setState(() => _shape[url] = shape);
    }, onError: (e, _) {
      _live.remove(url)?.$1.removeListener(l);
      final wait = NetImage.again(e, tries);
      if (mounted && wait != null && tries < 5) _again.add(Timer(wait, () => _load(url, tries + 1)));
    });
    _live[url] = (stream, l);
    stream.addListener(l);
  }

  @override
  void dispose() {
    for (final t in _again) {
      t.cancel();
    }
    for (final (s, l) in _live.values) {
      s.removeListener(l);
    }
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = [for (final s in widget.shots) if (_shape.containsKey(s.thumb)) s];
    if (shown.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const Padding(
        padding: EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: Text('Кадры и постеры', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
      ),
      SizedBox(
        height: _height,
        child: Scrollbar(
          controller: _scroll,
          child: ListView.separated(
            controller: _scroll,
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: shown.length,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (c, i) => AspectRatio(
              aspectRatio: _shape[shown[i].thumb]!,
              child: TapCard(
                onTap: () => Navigator.of(context).push(PageRouteBuilder(
                  opaque: false,
                  pageBuilder: (_, _, _) => PicturesView(shown, i),
                  transitionsBuilder: (_, a, _, child) => FadeTransition(opacity: a, child: child),
                )),
                builder: (_, focused) => Container(
                  foregroundDecoration: focused ? focusFrame(10) : null,
                  child: ClipRRect(borderRadius: BorderRadius.circular(10), child: Image(image: _thumb(shown[i].thumb), fit: BoxFit.cover)),
                ),
              ),
            ),
          ),
        ),
      ),
    ]);
  }
}

/// The pictures one at a time over the whole screen: swipe or arrows for the next, two fingers (or
/// the wheel) to look closer, Esc or Back to leave.
class PicturesView extends StatefulWidget {
  const PicturesView(this.shots, this.start, {super.key});
  final List<Shot> shots;
  final int start;

  @override
  State<PicturesView> createState() => _PicturesViewState();
}

class _PicturesViewState extends State<PicturesView> {
  late final _pages = PageController(initialPage: widget.start);
  late int _at = widget.start;
  final _zoom = TransformationController();
  bool _near = false;

  @override
  void dispose() {
    _pages.dispose();
    _zoom.dispose();
    super.dispose();
  }

  void _go(int by) {
    final to = _at + by;
    if (to < 0 || to >= widget.shots.length) return;
    _pages.animateToPage(to, duration: const Duration(milliseconds: 220), curve: Curves.easeOut);
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.arrowRight) {
      _go(1);
    } else if (e.logicalKey == LogicalKeyboardKey.arrowLeft) {
      _go(-1);
    } else if (e.logicalKey == LogicalKeyboardKey.escape && e is KeyDownEvent) {
      Navigator.maybePop(context);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.shots.length;
    Widget arrow(IconData icon, int by, Alignment where) => (by < 0 ? _at == 0 : _at == n - 1)
        ? const SizedBox.shrink()
        : Align(
            alignment: where,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: IconButton.filled(
                style: IconButton.styleFrom(backgroundColor: Colors.black54, foregroundColor: Colors.white),
                icon: Icon(icon),
                onPressed: () => _go(by),
              ),
            ),
          );
    return Focus(
      autofocus: true,
      onKeyEvent: _key,
      child: Scaffold(
        backgroundColor: Colors.black,
        body: ExcludeFocus(
          child: Stack(children: [
            PageView.builder(
              controller: _pages,
              physics: _near ? const NeverScrollableScrollPhysics() : null,
              itemCount: n,
              onPageChanged: (i) => setState(() {
                _at = i;
                _near = false;
                _zoom.value = Matrix4.identity();
              }),
              itemBuilder: (_, i) => InteractiveViewer(
                transformationController: i == _at ? _zoom : null,
                maxScale: 5,
                onInteractionEnd: (_) {
                  final near = _zoom.value.getMaxScaleOnAxis() > 1.01;
                  if (near != _near) setState(() => _near = near);
                },
                child: Stack(fit: StackFit.expand, children: [
                  // The small one at once, the large one over it when it has come.
                  NetImage(widget.shots[i].thumb, fit: BoxFit.contain),
                  Image(
                    image: _net(widget.shots[i].full),
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.medium,
                    errorBuilder: (_, _, _) => const SizedBox.shrink(),
                  ),
                ]),
              ),
            ),
            arrow(CupertinoIcons.chevron_left, -1, Alignment.centerLeft),
            arrow(CupertinoIcons.chevron_right, 1, Alignment.centerRight),
            SafeArea(
              child: Row(children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: IconButton.filled(
                    tooltip: 'Закрыть',
                    style: IconButton.styleFrom(backgroundColor: Colors.black54, foregroundColor: Colors.white),
                    icon: const Icon(CupertinoIcons.xmark, size: 18),
                    onPressed: () => Navigator.maybePop(context),
                  ),
                ),
                const Spacer(),
                Padding(padding: const EdgeInsets.all(20), child: Text('${_at + 1} из $n', style: const TextStyle(color: Colors.white70))),
              ]),
            ),
          ]),
        ),
      ),
    );
  }
}
