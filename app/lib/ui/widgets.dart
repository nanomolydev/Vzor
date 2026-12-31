import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/gestures.dart' show GestureBinding, PointerDownEvent;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/diag.dart';
import '../core/models.dart';
import '../core/posters.dart';
import '../core/settings.dart';
import '../core/site.dart';
import 'detail.dart';
import '../core/tizen.dart';

class AppColors {
  static const bg = Color(0xFF0D0D0F);
  static const card = Color(0xFF212121);
  static const cardHi = Color(0xFF2C2C2E);
  static const accent = Color(0xFFFF732E);
  static const secondary = Color(0x99FFFFFF);
}

/// A cover from the site: the sharp version once it is known (switched to without a
/// blank in between), [fallback] when [url] is missing or fails. No link getting through (the VPN
/// or the internet gone for a moment) is tried again by itself: the box stayed grey until the
/// screen was opened anew (25.12).
class NetImage extends StatefulWidget {
  const NetImage(this.url, {super.key, this.fallback = '', this.fit = BoxFit.cover});
  final String url;
  final String fallback;
  final BoxFit fit;

  /// Only real links: players put a 1×1 "data:" placeholder where a picture is lazy-loaded.
  static bool usable(String? u) => u != null && (u.startsWith('https://') || u.startsWith('http://'));

  /// The wait before another try after [tries] failed ones, null for no more: a server's own
  /// "no such picture" is final, a broken connection is not.
  static Duration? again(Object error, int tries) {
    if (error is NetworkImageLoadException && error.statusCode < 500) return null;
    if (error is! IOException && error is! NetworkImageLoadException && error is! TimeoutException) return null;
    const waits = [3, 6, 12, 25, 45];
    return tries < 20 ? Duration(seconds: waits[min(tries, waits.length - 1)]) : null;
  }

  @override
  State<NetImage> createState() => _NetImageState();
}

class _NetImageState extends State<NetImage> {
  String get url => widget.url;
  String get fallback => widget.fallback;
  BoxFit get fit => widget.fit;

  Timer? _timer;
  int _tries = 0;

  @override
  void didUpdateWidget(NetImage old) {
    super.didUpdateWidget(old);
    if (old.url == url && old.fallback == fallback) return;
    _timer?.cancel();
    _timer = null;
    _tries = 0;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// Every link failed, the last with [error].
  void _failed(Object error) {
    if (_timer != null) return;
    final wait = NetImage.again(error, _tries);
    if (wait == null) return;
    _timer = Timer(wait, () {
      _timer = null;
      if (mounted) setState(() => _tries++);
    });
  }

  @override
  Widget build(BuildContext context) {
    const placeholder = ColoredBox(color: AppColors.card);
    final first = NetImage.usable(url) ? url : (NetImage.usable(fallback) ? fallback : '');
    if (first.isEmpty) return placeholder;
    // Decoded at the size it is shown (a poster cell, not the whole picture): scrolling the rows
    // stuttered on TV boxes and older phones decoding full pictures.
    return LayoutBuilder(builder: (context, box) {
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final side = [box.maxWidth, box.maxHeight].where((v) => v.isFinite && v > 0).fold<double>(0, max);
      final px = side > 0 ? (side * dpr).round() : null;
      ImageProvider provider(String link) {
        // The site's cookies are for the site alone.
        final headers = SiteClient.shared.imageHeaders;
        if (!link.startsWith(SiteClient.base)) headers.remove('Cookie');
        final net = NetworkImage(link, headers: headers);
        return px == null ? net : ResizeImage(net, width: px, height: px, policy: ResizeImagePolicy.fit, allowUpscaling: false);
      }

      return ValueListenableBuilder<int>(
      valueListenable: Posters.changed,
      builder: (context, _, _) {
        final u = Posters.best(first);
        Widget image(String link, Widget Function(Object) onError) => Image(
              key: ValueKey(_tries),
              image: provider(link),
              fit: fit,
              width: double.infinity,
              height: double.infinity,
              gaplessPlayback: true,
              filterQuality: FilterQuality.medium,
              // Until the first picture is in, the grey box shows under it; when the link changes,
              // the old picture stays (gapless) instead of a blank.
              frameBuilder: (context, child, frame, sync) =>
                  frame == null && !sync ? Stack(fit: StackFit.expand, children: [placeholder, child]) : child,
              errorBuilder: (_, e, _) => onError(e),
            );
        // Then the link as saved, then the fallback (in today's cover folder, then as saved).
        final tries = <String>[first];
        if (NetImage.usable(fallback)) tries.addAll([Posters.current(fallback), fallback]);
        Widget next(int i, Object error) {
          while (i < tries.length && (tries[i] == u || tries.indexOf(tries[i]) < i)) {
            i++;
          }
          if (i < tries.length) return image(tries[i], (e) => next(i + 1, NetImage.again(error, 0) != null ? error : e));
          _failed(error);
          return placeholder;
        }

        return image(u, (e) => next(0, e));
      },
    );
    });
  }
}

void openMedia(BuildContext context, MediaItem m) {
  Navigator.of(context).push(MaterialPageRoute(builder: (_) => DetailScreen(item: m)));
}

class RatingBadge extends StatelessWidget {
  const RatingBadge(this.kp, {super.key});
  final String kp;

  @override
  Widget build(BuildContext context) {
    final r = double.tryParse(kp) ?? 0;
    if (r <= 0) return const SizedBox.shrink();
    final color = r >= 7 ? const Color(0xFF34C759) : (r >= 5 ? const Color(0xFF8E8E93) : const Color(0xFFFF3B30));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
      decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(5)),
      child: Text(r.toStringAsFixed(1), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white)),
    );
  }
}

/// Focus frames only after the arrows or Tab were pressed, gone at the next tap or click. Flutter
/// counts a Mac's mouse as "keyboard" use: every click left an orange frame and an orange shade
/// on what was clicked (15.12).
class KeyNav {
  static bool _started = false;
  static final _keys = {
    LogicalKeyboardKey.arrowUp, LogicalKeyboardKey.arrowDown, LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight, LogicalKeyboardKey.tab,
  };

  static void init() {
    if (_started) return;
    _started = true;
    _set(false);
    HardwareKeyboard.instance.addHandler((e) {
      if (e is KeyDownEvent && _keys.contains(e.logicalKey)) _set(true);
      return false;
    });
    GestureBinding.instance.pointerRouter.addGlobalRoute((e) {
      if (e is PointerDownEvent) _set(false);
    });
  }

  static void _set(bool keys) {
    final want = keys ? FocusHighlightStrategy.alwaysTraditional : FocusHighlightStrategy.alwaysTouch;
    if (FocusManager.instance.highlightStrategy != want) FocusManager.instance.highlightStrategy = want;
  }
}

/// Something to open with a tap or with a TV remote: the arrows land on it, OK opens it, the menu
/// key does the long press. [builder] gets whether it is the one picked with the remote, to frame
/// it; with touch nothing looks different (no frame, no ripple, as the plain tap area before).
class TapCard extends StatefulWidget {
  const TapCard({super.key, required this.onTap, this.onLongPress, required this.builder});
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Widget Function(BuildContext context, bool focused) builder;

  @override
  State<TapCard> createState() => _TapCardState();
}

class _TapCardState extends State<TapCard> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final remote = _focused && FocusManager.instance.highlightMode == FocusHighlightMode.traditional;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, e) {
        if (widget.onLongPress == null || e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.contextMenu)
          return KeyEventResult.ignored;
        widget.onLongPress!();
        return KeyEventResult.handled;
      },
      child: InkWell(
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        onFocusChange: (f) => setState(() => _focused = f),
        focusColor: Colors.transparent,
        hoverColor: Colors.transparent,
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        child: widget.builder(context, remote),
      ),
    );
  }
}

/// The frame around what the remote is on.
BoxDecoration focusFrame(double radius) => BoxDecoration(
  borderRadius: BorderRadius.circular(radius),
  border: Border.all(color: Colors.white, width: 3),
  boxShadow: const [BoxShadow(color: Color(0x88FF7A1A), blurRadius: 12)],
);

/// Poster with rating badge, title and a second line, like the iOS app.
/// "2 раза", "5 раз".
String times(int n) => '$n ${n % 10 >= 2 && n % 10 <= 4 && (n % 100 < 12 || n % 100 > 14) ? 'раза' : 'раз'}';

/// Whole viewings in words: the first one, then how many times it was watched again.
String viewingsText(int n) => n <= 1 ? 'Просмотрено полностью' : 'Просмотрено полностью ${times(n)}, пересмотрено ${times(n - 1)}';

/// "×2" on the corner of a poster watched whole more than once; the mouse over it says it in words.
class ViewingsBadge extends StatelessWidget {
  const ViewingsBadge(this.count, {super.key});
  final int count;

  @override
  Widget build(BuildContext context) => count < 2
      ? const SizedBox.shrink()
      : Tooltip(
          message: viewingsText(count),
          // Only the mouse: a long press on the poster stays its own menu.
          triggerMode: TooltipTriggerMode.manual,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
            decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.75), borderRadius: BorderRadius.circular(5)),
            child: Text('×$count', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.white)),
          ),
        );
}

/// Ten stars to mark a title; the mark given pressed again takes it back.
class StarRating extends StatelessWidget {
  const StarRating({super.key, required this.value, required this.onRate, this.color = AppColors.secondary});
  final int value;
  final void Function(int) onRate;
  final Color color;

  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, children: [
        FittedBox(
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            for (var i = 1; i <= 10; i++)
              Semantics(
                label: 'Оценка $i из 10',
                button: true,
                child: InkResponse(
                  radius: 20,
                  onTap: () => onRate(i == value ? 0 : i),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 7),
                    child: Icon(i <= value ? CupertinoIcons.star_fill : CupertinoIcons.star,
                        size: 25, color: i <= value ? Colors.amber : Colors.white38),
                  ),
                ),
              ),
          ]),
        ),
        Text(value > 0 ? 'Моя оценка: $value из 10' : 'Поставь свою оценку', style: TextStyle(color: color, fontSize: 13)),
      ]);
}

class PosterCard extends StatelessWidget {
  const PosterCard(this.item, {super.key, this.subtitle, this.progress, this.badge, this.viewings = 0, this.onLongPress});
  final MediaItem item;
  final int viewings;
  final VoidCallback? onLongPress;
  final String? subtitle;
  final double? progress;
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final sub = subtitle ?? (item.info.isNotEmpty ? item.info : item.year);
    return TapCard(
      onTap: () => openMedia(context, item),
      onLongPress: onLongPress,
      builder: (context, focused) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AspectRatio(
            aspectRatio: 2 / 3,
            child: Container(
              foregroundDecoration: focused ? focusFrame(10) : null,
              child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Stack(fit: StackFit.expand, children: [
                NetImage(item.poster, fallback: item.thumb),
                Positioned(left: 6, top: 6, child: RatingBadge(item.kp)),
                if (badge != null) Positioned(right: 6, top: 6, child: badge!),
                Positioned(right: 6, bottom: 8, child: ViewingsBadge(viewings)),
                if (progress != null)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 4,
                      backgroundColor: Colors.black54,
                      color: AppColors.accent,
                    ),
                  ),
              ]),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(item.title,
              maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500, height: 1.2)),
          if (sub.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: AppColors.secondary, fontSize: 11)),
            ),
        ],
      ),
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader(this.title, {super.key, this.onAll});
  final String title;
  final VoidCallback? onAll;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: Row(crossAxisAlignment: CrossAxisAlignment.baseline, textBaseline: TextBaseline.alphabetic, children: [
          Expanded(child: Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
          if (onAll != null)
            TapCard(
              onTap: onAll!,
              builder: (_, focused) => Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: focused ? focusFrame(6) : null,
                child: const Text('Все', style: TextStyle(color: AppColors.accent, fontSize: 15)),
              ),
            ),
        ]),
      );
}

class Shimmer extends StatefulWidget {
  const Shimmer({super.key, required this.width, required this.height, this.radius = 10});
  final double width, height, radius;

  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer> with SingleTickerProviderStateMixin {
  late final c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat(reverse: true);

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: c,
        builder: (_, _) => Container(
          width: widget.width,
          height: widget.height,
          decoration: BoxDecoration(
            color: Color.lerp(AppColors.card, AppColors.cardHi, c.value),
            borderRadius: BorderRadius.circular(widget.radius),
          ),
        ),
      );
}

/// Horizontal shelf of posters.
class PosterRow extends StatelessWidget {
  const PosterRow({super.key, required this.items, this.loading = false, this.width = 118});
  final List<MediaItem> items;
  final bool loading;
  final double width;

  @override
  Widget build(BuildContext context) {
    final h = width * 1.5 + 52;
    if (items.isEmpty && loading) {
      return SizedBox(
        height: h,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          itemCount: 6,
          separatorBuilder: (_, _) => const SizedBox(width: 12),
          itemBuilder: (_, _) => Align(alignment: Alignment.topCenter, child: Shimmer(width: width, height: width * 1.5)),
        ),
      );
    }
    return SizedBox(
      height: h,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: 12),
        itemBuilder: (c, i) => SizedBox(width: width, child: PosterCard(items[i])),
      ),
    );
  }
}

SliverGridDelegate posterGrid() => const SliverGridDelegateWithMaxCrossAxisExtent(
      maxCrossAxisExtent: 140,
      mainAxisSpacing: 18,
      crossAxisSpacing: 12,
      childAspectRatio: 0.5,
    );

class ErrorView extends StatelessWidget {
  const ErrorView(this.error, {super.key, required this.onRetry});
  final Object error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(CupertinoIcons.wifi_slash, size: 42, color: AppColors.secondary),
            const SizedBox(height: 14),
            Text('$error', textAlign: TextAlign.center, style: const TextStyle(color: AppColors.secondary)),
            const SizedBox(height: 14),
            FilledButton(onPressed: onRetry, child: const Text('Повторить')),
          ]),
        ),
      );
}

class EmptyView extends StatelessWidget {
  const EmptyView({super.key, required this.icon, required this.title, this.text});
  final IconData icon;
  final String title;
  final String? text;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 52, color: AppColors.secondary),
            const SizedBox(height: 14),
            Text(title, textAlign: TextAlign.center, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            if (text != null) ...[
              const SizedBox(height: 8),
              Text(text!, textAlign: TextAlign.center, style: const TextStyle(color: AppColors.secondary, fontSize: 14)),
            ],
          ]),
        ),
      );
}

/// A paged grid of cards: categories and search share it.
class PagedGrid extends StatefulWidget {
  const PagedGrid({super.key, required this.load, this.header});
  final Future<PageData> Function(int page) load;
  final Widget? header;

  @override
  State<PagedGrid> createState() => _PagedGridState();
}

class _PagedGridState extends State<PagedGrid> {
  final items = <MediaItem>[];
  int page = 0;
  bool more = true;
  bool loading = false;
  Object? error;

  @override
  void initState() {
    super.initState();
    _next();
  }

  Future<void> _next() async {
    if (loading || !more) return;
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final p = await widget.load(page + 1);
      final seen = items.map((e) => e.url).toSet();
      items.addAll(p.cards.where((c) => !seen.contains(c.url)));
      page++;
      more = p.next && p.cards.isNotEmpty;
    } catch (e) {
      error = e;
    }
    if (mounted) setState(() => loading = false);
  }

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty && error != null) return ErrorView(error!, onRetry: _next);
    if (items.isEmpty && !loading) return const EmptyView(icon: CupertinoIcons.search, title: 'Ничего не найдено');
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.metrics.pixels > n.metrics.maxScrollExtent - 800) _next();
        return false;
      },
      child: CustomScrollView(slivers: [
        if (widget.header != null) SliverToBoxAdapter(child: widget.header),
        SliverPadding(
          padding: const EdgeInsets.all(16),
          sliver: items.isEmpty
              ? SliverGrid(
                  gridDelegate: posterGrid(),
                  delegate: SliverChildBuilderDelegate((c, i) => const Shimmer(width: 140, height: 210), childCount: 12),
                )
              : SliverGrid(
                  gridDelegate: posterGrid(),
                  delegate: SliverChildBuilderDelegate((c, i) => PosterCard(items[i]), childCount: items.length),
                ),
        ),
        SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.only(bottom: 32),
            child: Center(
              child: loading && items.isNotEmpty
                  ? const CircularProgressIndicator()
                  : error != null
                      ? TextButton(onPressed: _next, child: const Text('Не загрузилось. Ещё раз'))
                      : const SizedBox.shrink(),
            ),
          ),
        ),
      ]),
    );
  }
}

String formatBytes(int b) {
  if (b < 1024) return '$b Б';
  const units = ['КБ', 'МБ', 'ГБ', 'ТБ'];
  var v = b / 1024;
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v >= 100 || i == 0 ? 0 : 1)} ${units[i]}';
}

String formatMinutes(double s) {
  final m = (s / 60).floor();
  return m >= 60 ? '${m ~/ 60} ч ${m % 60} мин' : '$m мин';
}


/// Phones keep the app upright; the player may turn. Tablets, computers and TVs turn freely.
class Orientation2 {
  /// An Android TV or set-top box: a 1080p TV is only 540 logical pixels tall, so the size alone
  /// would take it for a phone and lock it upright (a narrow strip in the middle of the screen).
  static bool tv = false;

  static bool get phone {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    if (tv || views.isEmpty || !(Platform.isIOS || Platform.isAndroid)) return false;
    final v = views.first;
    return v.physicalSize.shortestSide / v.devicePixelRatio < 600;
  }

  /// Asks Android whether this is a TV; a screen wider than tall at launch counts as one too
  /// (phones start upright). Some set-top boxes claim a touchscreen and no TV mode, and were
  /// locked upright on the TV (18.12).
  static Future<void> detect() async {
    if (Tizen.on) {
      tv = true;
      return;
    }
    if (!Platform.isAndroid) return;
    var native = false;
    try {
      native = await const MethodChannel('vzor/app').invokeMethod<bool>('isTv') ?? false;
    } catch (_) {
      // An older app without that answer: the screen's shape alone.
    }
    final views = WidgetsBinding.instance.platformDispatcher.views;
    final size = views.isEmpty ? Size.zero : views.first.physicalSize;
    tv = native || size.width > size.height;
    Diag.log('app', 'tv', {'native': native, 'w': size.width, 'h': size.height, 'tv': tv});
  }

  static void app() {
    if (phone) SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  }

  /// null: follows the phone; true or false: locks landscape or portrait (the rotate button).
  static void player({bool? landscape}) {
    if (!phone) return;
    SystemChrome.setPreferredOrientations(switch (landscape) {
      true => [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight],
      false => [DeviceOrientation.portraitUp],
      null => [DeviceOrientation.portraitUp, DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight],
    });
  }
}

/// A section of the site (films, anime, a genre…) with its order picked in the corner.
class SectionScreen extends StatefulWidget {
  const SectionScreen({super.key, required this.title, required this.path});
  final String title;
  final String path;

  @override
  State<SectionScreen> createState() => _SectionScreenState();
}

class _SectionScreenState extends State<SectionScreen> {
  SiteSort sort = Settings.shared.sectionSort;
  late SectionPages pages = SectionPages(widget.path, sort);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          if (SiteClient.canSort)
            PopupMenuButton<SiteSort>(
              tooltip: 'Сортировка',
              initialValue: sort,
              onSelected: (v) => setState(() {
                sort = v;
                pages = SectionPages(widget.path, v);
                Settings.shared.setSectionSort(v);
              }),
              itemBuilder: (_) => [
                for (final v in SiteSort.values) CheckedPopupMenuItem(value: v, checked: v == sort, child: Text(v.title)),
              ],
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(CupertinoIcons.sort_down, size: 20),
                  const SizedBox(width: 4),
                  Text(sort.title, style: const TextStyle(fontSize: 13)),
                ]),
              ),
            ),
        ],
      ),
      body: PagedGrid(key: ValueKey(sort), load: pages.load),
    );
  }
}

/// Inside it the remote's place is shown by the widgets themselves, not by [FocusRing]'s frame
/// (the side rail: a white frame around its tall items looked out of place, 20.12).
class NoFocusRing extends StatelessWidget {
  const NoFocusRing({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}

/// A frame around whatever a TV remote or a keyboard is on, over the whole app: the usual focus
/// shade of buttons and rows is all but invisible on the dark screens. Shown only after keys were
/// used (touch and mouse show nothing); cards frame themselves (TapCard), the player takes no frame.
class FocusRing extends StatefulWidget {
  const FocusRing({super.key});

  @override
  State<FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<FocusRing> {
  Rect? _rect;
  double _radius = 8;
  bool _alive = true;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_measure);
    FocusManager.instance.addHighlightModeListener(_mode);
    // Measured again after every frame drawn anyway (the focused row moves as its list scrolls),
    // without asking for frames of its own.
    WidgetsBinding.instance.addPersistentFrameCallback((_) {
      if (!_alive || (_rect == null && FocusManager.instance.highlightMode != FocusHighlightMode.traditional)) return;
      WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    });
  }

  @override
  void dispose() {
    _alive = false;
    FocusManager.instance.removeListener(_measure);
    FocusManager.instance.removeHighlightModeListener(_mode);
    super.dispose();
  }

  void _mode(FocusHighlightMode _) => _measure();

  void _measure() {
    if (!_alive || !mounted) return;
    Rect? r;
    final n = FocusManager.instance.primaryFocus;
    final c = n?.context;
    if (FocusManager.instance.highlightMode == FocusHighlightMode.traditional && c != null && c.mounted && n is! FocusScopeNode) {
      final screen = MediaQuery.sizeOf(context);
      final box = c.findRenderObject();
      final framedItself = c.findAncestorStateOfType<_TapCardState>() != null || c.findAncestorWidgetOfExactType<NoFocusRing>() != null;
      // Only on the screen in front: a control of the page under it (the "Моё" list under a film's
      // page) kept the focus and its frame hung over the new page (20.12).
      final behind = ModalRoute.of(c)?.isCurrent == false;
      if (!framedItself && !behind && box is RenderBox && box.attached && box.hasSize) {
        final rect = box.localToGlobal(Offset.zero) & box.size;
        // Something the size of the screen (the player, a page): no frame.
        if (rect.width * rect.height < screen.width * screen.height * .6 && rect.width > 4 && rect.height > 4) r = rect;
      }
    }
    if (r != _rect && mounted) {
      setState(() {
        _rect = r;
        _radius = r == null ? 8 : min(12, r.shortestSide / 2);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = _rect;
    if (r == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: Stack(children: [
        Positioned.fromRect(
          rect: r.inflate(3),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(_radius),
              border: Border.all(color: Colors.white, width: 2.5),
              boxShadow: const [BoxShadow(color: Color(0x66FF7A1A), blurRadius: 10)],
            ),
          ),
        ),
      ]),
    );
  }
}
