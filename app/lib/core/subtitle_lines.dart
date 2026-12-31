/// Subtitles from a file's text (SRT or WebVTT), for a player that can't show them itself.
class SubtitleLines {
  SubtitleLines._(this._cues);
  final List<(Duration, Duration, String)> _cues;

  static final _times = RegExp(r'((?:\d+:)?\d{1,2}:\d{2}[.,]\d{1,3})\s*-->\s*((?:\d+:)?\d{1,2}:\d{2}[.,]\d{1,3})');

  factory SubtitleLines.parse(String text) {
    final cues = <(Duration, Duration, String)>[];
    final lines = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n').split('\n');
    for (var i = 0; i < lines.length; i++) {
      final m = _times.firstMatch(lines[i]);
      if (m == null) continue;
      final said = <String>[];
      while (i + 1 < lines.length && lines[i + 1].trim().isNotEmpty && !_times.hasMatch(lines[i + 1])) {
        said.add(lines[++i]);
      }
      final clean = _clean(said.join('\n'));
      if (clean.isNotEmpty) cues.add((_time(m.group(1)!), _time(m.group(2)!), clean));
    }
    cues.sort((a, b) => a.$1.compareTo(b.$1));
    return SubtitleLines._(cues);
  }

  static Duration _time(String s) {
    final p = s.replaceAll(',', '.').split(':');
    final sec = p.last.split('.');
    return Duration(
      hours: p.length > 2 ? int.parse(p[0]) : 0,
      minutes: int.parse(p[p.length - 2]),
      seconds: int.parse(sec[0]),
      milliseconds: int.parse(sec[1].padRight(3, '0')),
    );
  }

  /// Tags (`<i>`, `<c.color>`) and ASS marks (`{\an8}`) out, the usual entities as characters.
  static String _clean(String s) => s
      .replaceAll(RegExp(r'<[^>]*>|\{\\[^}]*\}'), '')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&')
      .trim();

  int get length => _cues.length;

  /// What is said at [t], one line under another; empty when nothing is.
  String at(Duration t) => [
        for (final c in _cues.takeWhile((c) => c.$1 <= t))
          if (t < c.$2) c.$3
      ].join('\n');
}
