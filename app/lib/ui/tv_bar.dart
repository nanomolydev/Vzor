import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import 'widgets.dart';

/// How far one press of an arrow jumps: a few presses in a row (or the arrow held) go further each.
int tvStep(int inARow) => switch (inARow) {
      < 4 => 10,
      < 10 => 30,
      < 20 => 60,
      _ => 180,
    };

/// A button of the player's bar on a TV.
class TvBarButton {
  const TvBarButton(this.icon, this.label, this.press);
  final IconData icon;
  final String label;
  final VoidCallback press;
}

/// One choice of a selection bar.
typedef TvChoice = ({String label, bool on, VoidCallback pick});

/// A small window in the middle of the screen: ▲ ▼ between the choices, OK takes one, Back closes.
Future<void> showTvPicker(
  BuildContext context, {
  required String title,
  required List<TvChoice> choices,
  required String none,
}) {
  final now = choices.indexWhere((c) => c.on);
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: title,
    barrierColor: const Color(0x99000000),
    transitionDuration: const Duration(milliseconds: 180),
    transitionBuilder: (_, a, _, child) {
      final t = CurvedAnimation(parent: a, curve: Curves.easeOutCubic);
      return FadeTransition(opacity: t, child: ScaleTransition(scale: Tween(begin: .94, end: 1.0).animate(t), child: child));
    },
    pageBuilder: (c, _, _) => Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 420, maxHeight: MediaQuery.sizeOf(c).height * .72),
        child: Material(
          color: const Color(0xF51A1A1D),
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28), side: const BorderSide(color: Colors.white12)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 22, 16, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w700)),
              const SizedBox(height: 14),
              if (choices.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(none, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70, fontSize: 16)),
                )
              else
                Flexible(
                  child: SingleChildScrollView(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                      for (final (i, x) in choices.indexed)
                        _Choice(
                          x,
                          autofocus: i == (now < 0 ? 0 : now),
                          pick: () {
                            Navigator.pop(c);
                            x.pick();
                          },
                        ),
                    ]),
                  ),
                ),
            ]),
          ),
        ),
      ),
    ),
  );
}

class _Choice extends StatefulWidget {
  const _Choice(this.choice, {required this.autofocus, required this.pick});
  final TvChoice choice;
  final bool autofocus;
  final VoidCallback pick;

  @override
  State<_Choice> createState() => _ChoiceState();
}

class _ChoiceState extends State<_Choice> {
  bool _here = false;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: InkWell(
        autofocus: widget.autofocus,
        focusColor: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        onFocusChange: (on) {
          setState(() => _here = on);
          if (on) Scrollable.ensureVisible(context, alignment: .5, duration: const Duration(milliseconds: 150));
        },
        onTap: widget.pick,
        child: Ink(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
          decoration: BoxDecoration(color: _here ? Colors.white : Colors.transparent, borderRadius: BorderRadius.circular(16)),
          child: Row(children: [
            Expanded(
              child: Text(widget.choice.label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: _here ? Colors.black : Colors.white, fontSize: 16, fontWeight: FontWeight.w600)),
            ),
            if (widget.choice.on) ...[
              const SizedBox(width: 10),
              const Icon(CupertinoIcons.checkmark, size: 18, color: AppColors.accent),
            ],
          ]),
        ),
      ),
    );
  }
}

/// The player's bar on a Samsung TV: the title, the film's line with the place a jump leads to, and
/// buttons under it. It only draws; the player screen takes the keys.
class TvBar extends StatelessWidget {
  const TvBar({
    super.key,
    required this.title,
    this.subtitle = '',
    required this.position,
    required this.duration,
    this.buffered = Duration.zero,
    this.target,
    required this.playing,
    required this.buttons,
    this.selected,
  });
  final String title, subtitle;
  final Duration position, duration, buffered;

  /// Where the arrows lead, while a jump is being picked or carried out.
  final Duration? target;
  final bool playing;
  final List<TvBarButton> buttons;

  /// The button the remote is on; null: the arrows jump.
  final int? selected;

  static String time(Duration d) {
    final s = d.inSeconds < 0 ? 0 : d.inSeconds;
    String two(int n) => '$n'.padLeft(2, '0');
    return s >= 3600 ? '${s ~/ 3600}:${two(s ~/ 60 % 60)}:${two(s % 60)}' : '${s ~/ 60}:${two(s % 60)}';
  }

  @override
  Widget build(BuildContext context) {
    final at = target ?? position;
    double part(Duration d) => duration > Duration.zero ? (d.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0) : 0;
    final jump = target == null ? 0 : (target! - position).inSeconds;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0x99000000), Colors.transparent, Colors.transparent, Color(0xE6000000)],
          stops: [0, .25, .5, 1],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(48, 32, 48, 30),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title,
              maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white, fontSize: 24, fontWeight: FontWeight.w700)),
          if (subtitle.isNotEmpty) Text(subtitle, style: const TextStyle(color: Colors.white70, fontSize: 15)),
          const Spacer(),
          if (jump != 0)
            Center(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 14),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(jump < 0 ? CupertinoIcons.backward_fill : CupertinoIcons.forward_fill, color: AppColors.accent, size: 24),
                  const SizedBox(width: 10),
                  Text(time(at), style: const TextStyle(color: Colors.white, fontSize: 30, fontWeight: FontWeight.w700)),
                  const SizedBox(width: 10),
                  Text('${jump < 0 ? '−' : '+'}${time(Duration(seconds: jump.abs()))}',
                      style: const TextStyle(color: Colors.white70, fontSize: 17)),
                ]),
              ),
            ),
          Row(children: [
            Icon(playing ? CupertinoIcons.play_fill : CupertinoIcons.pause_fill, color: Colors.white, size: 20),
            const SizedBox(width: 12),
            SizedBox(width: 66, child: Text(time(at), style: const TextStyle(color: Colors.white, fontSize: 16))),
            Expanded(
              child: SizedBox(
                height: 18,
                child: CustomPaint(painter: _Line(part(at), part(buffered), target == null ? null : part(position), selected == null)),
              ),
            ),
            SizedBox(
              width: 78,
              child: Text('−${time(duration - at)}',
                  textAlign: TextAlign.right, style: const TextStyle(color: Colors.white70, fontSize: 16)),
            ),
          ]),
          const SizedBox(height: 16),
          Row(children: [
            Expanded(
              // A series has more of them: all a little smaller rather than cut short.
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(children: [
                  for (final (i, b) in buttons.indexed) _button(b, i == selected),
                ]),
              ),
            ),
            const SizedBox(width: 12),
            Text(selected == null ? '◀ ▶ перемотка   ▼ кнопки' : '◀ ▶ выбор   ▲ к фильму',
                style: const TextStyle(color: Colors.white54, fontSize: 13)),
          ]),
        ]),
      ),
    );
  }
}

Widget _button(TvBarButton b, bool on) => Container(
      margin: const EdgeInsets.only(right: 10),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
      decoration: BoxDecoration(color: on ? Colors.white : Colors.white12, borderRadius: BorderRadius.circular(22)),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(b.icon, size: 18, color: on ? Colors.black : Colors.white),
        const SizedBox(width: 8),
        Text(b.label,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: on ? Colors.black : Colors.white)),
      ]),
    );

class _Line extends CustomPainter {
  const _Line(this.at, this.held, this.was, this.active);
  final double at, held;
  final double? was;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2, h = active ? 6.0 : 4.0;
    void bar(double to, Color c) => canvas.drawRRect(
        RRect.fromLTRBR(0, y - h / 2, size.width * to, y + h / 2, Radius.circular(h / 2)), Paint()..color = c);
    bar(1, Colors.white24);
    if (held > 0) bar(held, Colors.white38);
    bar(at, AppColors.accent);
    final w = was;
    if (w != null) canvas.drawRect(Rect.fromCenter(center: Offset(size.width * w, y), width: 3, height: 14), Paint()..color = Colors.white70);
    canvas.drawCircle(Offset(size.width * at, y), active ? 8 : 5, Paint()..color = Colors.white);
  }

  @override
  bool shouldRepaint(_Line o) => o.at != at || o.held != held || o.was != was || o.active != active;
}
