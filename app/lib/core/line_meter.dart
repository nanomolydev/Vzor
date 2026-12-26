import 'dart:math';

/// How fast a source comes over the line now, from the bytes of the requests under way.
class LineMeter {
  final _got = <(DateTime, int)>[];
  final _sizes = <int>[];
  var _open = 0;
  DateTime? _busy;

  static const _window = Duration(seconds: 10);

  void begin([DateTime? now]) {
    if (_open++ == 0) {
      _busy = now ?? DateTime.now();
      _got.clear();
    }
  }

  void end() {
    if (_open > 0) _open--;
  }

  /// All the bytes that ever came.
  int total = 0;

  void add(int bytes, [DateTime? now]) {
    total += bytes;
    final t = now ?? DateTime.now();
    _got.add((t, bytes));
    _got.removeWhere((x) => t.difference(x.$1) > _window);
    _last = (_rate(t) ?? _last?.$1, t);
  }

  (double?, DateTime)? _last;

  double? _rate(DateTime t) {
    final b = _busy;
    if (b == null) return null;
    final span = min(t.difference(b).inMilliseconds, _window.inMilliseconds);
    // A piece that came whole in a second says enough; a slow one is watched for longer.
    final sum = _got.where((x) => t.difference(x.$1) <= _window).fold(0, (a, x) => a + x.$2);
    if (span < 5000 && sum < 1500000) return null;
    return sum * 1000 / max(span, 300);
  }

  /// Bytes a second; null while too little is known.
  double? rate([DateTime? now]) => _open > 0 ? _rate(now ?? DateTime.now()) : _last?.$1;

  /// A piece's whole length, as its answer says.
  void size(int bytes) {
    _sizes.add(bytes);
    if (_sizes.length > 8) _sizes.removeAt(0);
  }

  /// The mean length of the last pieces; null: none seen since [reset].
  double? get piece => _sizes.isEmpty ? null : _sizes.reduce((a, b) => a + b) / _sizes.length;

  /// Another quality: its pieces are of another length.
  void reset() => _sizes.clear();

  /// The quality below [now] that a line of [rate] bytes a second keeps up with, when [now] needs
  /// [need]; the lowest when none does, null when [now] is the lowest already.
  static int? fitting(Iterable<int> heights, int now, double need, double rate) {
    final below = heights.where((h) => h < now).toList()..sort((a, b) => b.compareTo(a));
    if (below.isEmpty) return null;
    return below.firstWhere((h) => need * pow(h / now, 1.6) <= rate * .8, orElse: () => below.last);
  }
}
