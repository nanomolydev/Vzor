import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import 'models.dart';
import 'posters.dart';

/// Turns a kinogo page into cards / detail. Same rules as the iOS extractor, but in Dart,
/// so every platform (and the tests) share one implementation.
class SiteParser {
  static bool isChallenge(String page) {
    final head = page.length > 4000 ? page.substring(0, 4000) : page;
    if (RegExp(r'<title>\s*(Just a moment|Один момент|Attention Required|Checking your browser)', caseSensitive: false)
        .hasMatch(head)) {
      return true;
    }
    return (page.contains('challenge-platform') || page.contains('cf-turnstile')) && !page.contains('dle-content');
  }

  /// Some pages (e.g. older series) leave out data-kinogo-source; the site's own player number
  /// (0 CCDN, 1 ACDN, 7 VEON, 8 KINOGO; the trailer's varies) or the tab name tells the player then.
  static String _sourceOf(String? provider, String name) {
    final known = {'0': 'collapse', '1': 'aloha', '7': 'veon', '8': 'kinoton'}[provider];
    if (known != null) return known;
    return switch (name.trim().toUpperCase()) {
      'CCDN' => 'collapse',
      'ACDN' => 'aloha',
      'KINOGO' => 'kinoton',
      'VEON' => 'veon',
      _ => 'trailer',
    };
  }

  static PageData parse(String source, String pageUrl) {
    final doc = html.parse(source);
    final base = Uri.parse(pageUrl);

    String abs(String? u) {
      if (u == null || u.isEmpty) return '';
      try {
        return base.resolve(u.trim()).toString();
      } catch (_) {
        return '';
      }
    }

    String txt(Element? el) => el == null ? '' : el.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    String src(Element? el) => el == null
        ? ''
        : abs(el.attributes['data-media-src'] ?? el.attributes['data-src'] ?? el.attributes['src']);
    String big(String u) => u.replaceFirst(RegExp(r'/uploads/mini/[^/]+/'), '/uploads/mini/${Posters.folder}/');
    String rating(String s) {
      final m = RegExp(r'\d+[.,]\d+').firstMatch(s);
      return m == null ? '' : m.group(0)!.replaceAll(',', '.');
    }

    // "18+" → 18 (the page's "Возраст:" line).
    int ageMark(String s) => int.tryParse(RegExp(r'(\d{1,2})\s*\+').firstMatch(s)?.group(1) ?? '') ?? 0;

    String field(Element root, String label) {
      for (final line in root.querySelectorAll('.st-line')) {
        final s = line.querySelector('span');
        if (s != null && txt(s).startsWith(label)) return txt(line).substring(txt(s).length).trim();
      }
      return '';
    }

    List<Person> people(Element root, String label) {
      for (final line in root.querySelectorAll('.st-line')) {
        final s = line.querySelector('span');
        if (s == null || !txt(s).startsWith(label)) continue;
        return [
          for (final a in line.querySelectorAll('a[href*="/xfsearch/"]'))
            if (txt(a).isNotEmpty)
              Person(txt(a), () {
                final p = Uri.parse(abs(a.attributes['href'])).path;
                return p.endsWith('/') ? p : '$p/';
              }()),
        ];
      }
      return const [];
    }

    (String, String) split(Element a) {
      final sp = a.querySelector('span');
      final full = txt(a);
      if (sp == null) return (full, '');
      final t = full.replaceFirst(txt(sp), '').trim();
      return (t.isEmpty ? full : t, txt(sp).replaceAll(RegExp(r'[()]'), '').trim());
    }

    MediaItem fromTitle(Element a) {
      final tt = a.attributes['title'] ?? '';
      final m = RegExp(r'^(.*?)\s*\(([^)]*)\)\s*$').firstMatch(tt);
      final th = src(a.querySelector('img'));
      return MediaItem(
          url: abs(a.attributes['href']), title: m?.group(1) ?? tt, year: m?.group(2) ?? '', poster: big(th), thumb: th);
    }

    final cards = <MediaItem>[];
    for (final a in doc.querySelectorAll('article.short')) {
      final h = a.querySelector('h2 a');
      if (h == null) continue;
      final st = split(h);
      final img = a.querySelector('.s-img2 img') ?? a.querySelector('img.kinogo-lazy-image');
      final th = src(img);
      var info = '';
      for (final l in a.querySelectorAll('.st-line')) {
        final s = l.querySelector('span');
        if (info.isEmpty && s != null && !txt(s).endsWith(':') && RegExp(r'сезон|сери', caseSensitive: false).hasMatch(txt(l))) {
          info = txt(l);
        }
      }
      cards.add(MediaItem(
        url: abs(h.attributes['href']),
        title: st.$1,
        year: st.$2,
        poster: big(th),
        thumb: th,
        info: info,
        genre: field(a, 'Жанр'),
        kp: rating(field(a, 'КиноПоиск')),
        kpVotes: int.tryParse(RegExp(r'\((\d+)\)').firstMatch(field(a, 'КиноПоиск'))?.group(1) ?? '') ?? 0,
        summary: txt(a.querySelector('.st-line.line-clamp')),
      ));
    }

    final carousel = [for (final a in doc.querySelectorAll('a.carousel__item')) fromTitle(a)];

    var cur = 1;
    final pm = RegExp(r'/page/(\d+)/').firstMatch(pageUrl);
    final sm = RegExp(r'search_start=(\d+)').firstMatch(pageUrl);
    if (pm != null) cur = int.parse(pm.group(1)!);
    if (sm != null) cur = int.parse(sm.group(1)!);
    final next = doc.querySelectorAll('a').any((a) {
      final h = '${a.attributes['href'] ?? ''} ${a.attributes['onclick'] ?? ''}';
      final m = RegExp(r'/page/(\d+)/').firstMatch(h) ?? RegExp(r'list_submit\((\d+)\)').firstMatch(h);
      return m != null && int.parse(m.group(1)!) == cur + 1;
    });

    MediaDetail? detail;
    final h1 = doc.querySelector('h1');
    if (h1 != null && (doc.querySelector('.js-player-tabs') != null || doc.querySelector('.f-cols') != null)) {
      final s2 = split(h1);
      final root = doc.documentElement!;
      final players = <PlayerTab>[];
      for (final li in doc.querySelectorAll('.js-player-tabs li[data-src]')) {
        final name = txt(li.querySelector('.player-tab-name'));
        players.add(PlayerTab(
          name: name.isEmpty ? txt(li) : name,
          // VEON's link tells it whatever the tab says (its data-kinogo-source isn't known yet).
          source: (li.attributes['data-src'] ?? '').contains('/balancer-api/iframe')
              ? 'veon'
              : li.attributes['data-kinogo-source'] ?? _sourceOf(li.attributes['data-provider'], name.isEmpty ? txt(li) : name),
          url: abs(li.attributes['data-src']),
        ));
      }
      final thumb = big(src(doc.querySelector('.zhzh1 img') ?? doc.querySelector('.f-cols img')));
      final og = doc.querySelector('meta[property="og:image"]')?.attributes['content']?.trim() ?? '';
      detail = MediaDetail(
        title: s2.$1,
        year: s2.$2,
        // The original from the page's preview tag (420×630); the 220×330 thumbnail when missing.
        poster: og.isNotEmpty ? abs(og) : thumb,
        thumbPoster: thumb,
        country: field(root, 'Страна'),
        genre: field(root, 'Жанр'),
        director: field(root, 'Режиссер'),
        actors: field(root, 'Актеры'),
        directors: people(root, 'Режиссер'),
        cast: people(root, 'Актеры'),
        quality: field(root, 'Качество'),
        imdb: rating(field(root, 'IMDb')),
        kp: rating(field(root, 'КиноПоиск')),
        summary: txt(doc.querySelector('.st-desc.clearfix > div') ?? doc.querySelector('.st-desc.clearfix')),
        players: players,
        related: [for (final a in doc.querySelectorAll('a.rel-item')) fromTitle(a)],
        age: ageMark(field(root, 'Возраст')),
      );
    }
    return PageData(cards: cards, carousel: carousel, next: next, detail: detail);
  }
}
