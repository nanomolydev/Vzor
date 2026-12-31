class MediaItem {
  MediaItem({
    required this.url,
    required this.title,
    this.year = '',
    this.poster = '',
    this.thumb = '',
    this.info = '',
    this.genre = '',
    this.kp = '',
    this.kpVotes = 0,
    this.summary = '',
  });

  final String url;
  final String title;
  final String year;
  final String poster;
  final String thumb;
  final String info;
  final String genre;
  final String kp;

  /// How many rated it on KinoPoisk (from list pages; not saved).
  final int kpVotes;
  final String summary;

  bool get isSeries => year.contains('сезон') || info.contains('сезон') || info.contains('сери');

  Map<String, dynamic> toJson() => {
        'url': url,
        'title': title,
        'year': year,
        'poster': poster,
        'thumb': thumb,
        'info': info,
        'genre': genre,
        'kp': kp,
        'summary': summary,
      };

  factory MediaItem.fromJson(Map<String, dynamic> j) => MediaItem(
        url: j['url'] ?? '',
        title: j['title'] ?? '',
        year: j['year'] ?? '',
        poster: j['poster'] ?? '',
        thumb: j['thumb'] ?? '',
        info: j['info'] ?? '',
        genre: j['genre'] ?? '',
        kp: j['kp'] ?? '',
        summary: j['summary'] ?? '',
      );

  @override
  bool operator ==(Object other) => other is MediaItem && other.url == url;

  @override
  int get hashCode => url.hashCode;
}

/// Someone in a title's credits, and the site's page of everything with them.
class Person {
  const Person(this.name, this.path);
  final String name;

  /// Like "/xfsearch/director/%D1%85…/", for [SiteClient.category].
  final String path;

  Map<String, dynamic> toJson() => {'name': name, 'path': path};
  factory Person.fromJson(Map<String, dynamic> j) => Person(j['name'] ?? '', j['path'] ?? '');
}

class PlayerTab {
  PlayerTab({required this.name, required this.source, required this.url});
  final String name;
  final String source;
  final String url;

  Map<String, dynamic> toJson() => {'name': name, 'source': source, 'url': url};
  factory PlayerTab.fromJson(Map<String, dynamic> j) =>
      PlayerTab(name: j['name'] ?? '', source: j['source'] ?? '', url: j['url'] ?? '');
}

class MediaDetail {
  MediaDetail({
    required this.title,
    required this.year,
    required this.poster,
    required this.country,
    required this.genre,
    required this.director,
    required this.actors,
    required this.quality,
    required this.imdb,
    required this.kp,
    required this.summary,
    required this.players,
    required this.related,
    this.thumbPoster = '',
    this.directors = const [],
    this.cast = const [],
    this.age = 0,
  });

  /// The age mark from the page ("18+" → 18); 0 when the page has none.
  final int age;

  /// The people with their pages on the site (everything they're in), as the page links them.
  final List<Person> directors, cast;

  /// The list thumbnail of this title, which [poster] (the original) replaces (see Posters).
  final String thumbPoster;

  final String title, year, poster, country, genre, director, actors, quality, imdb, kp, summary;
  final List<PlayerTab> players;
  final List<MediaItem> related;

  Map<String, dynamic> toJson() => {
        'title': title,
        'year': year,
        'poster': poster,
        'country': country,
        'genre': genre,
        'director': director,
        'actors': actors,
        'quality': quality,
        'imdb': imdb,
        'kp': kp,
        'summary': summary,
        'players': [for (final p in players) p.toJson()],
        'related': [for (final r in related) r.toJson()],
        'thumbPoster': thumbPoster,
        'directors': [for (final p in directors) p.toJson()],
        'cast': [for (final p in cast) p.toJson()],
        'age': age,
      };

  factory MediaDetail.fromJson(Map<String, dynamic> j) {
    List<Map<String, dynamic>> list(String k) =>
        [for (final v in (j[k] as List? ?? const [])) Map<String, dynamic>.from(v as Map)];
    return MediaDetail(
      title: j['title'] ?? '',
      year: j['year'] ?? '',
      poster: j['poster'] ?? '',
      country: j['country'] ?? '',
      genre: j['genre'] ?? '',
      director: j['director'] ?? '',
      actors: j['actors'] ?? '',
      quality: j['quality'] ?? '',
      imdb: j['imdb'] ?? '',
      kp: j['kp'] ?? '',
      summary: j['summary'] ?? '',
      players: [for (final p in list('players')) PlayerTab.fromJson(p)],
      related: [for (final r in list('related')) MediaItem.fromJson(r)],
      thumbPoster: j['thumbPoster'] ?? '',
      age: (j['age'] as num?)?.toInt() ?? 0,
      directors: [for (final p in list('directors')) Person.fromJson(p)],
      cast: [for (final p in list('cast')) Person.fromJson(p)],
    );
  }

  String? get collapsURL => _src('collapse', 'CCDN');
  String? get kinotonURL => _src('kinoton', 'KINOGO');
  String? get allohaURL => _src('aloha', 'ACDN');
  String? get veonURL => _src('veon', 'VEON');

  /// The tab named [name] first: on 20.12 the site gave the app a page whose CCDN tab (datavex)
  /// was marked "aloha" too, ahead of the ACDN tab, so ACDN opened CCDN's player and failed.
  String? _src(String s, String name) {
    for (final p in players) {
      if (p.name.trim().toUpperCase() == name) return p.url;
    }
    for (final p in players) {
      if (p.source == s) return p.url;
    }
    return null;
  }
}

class PageData {
  PageData({required this.cards, required this.carousel, required this.next, this.detail});
  final List<MediaItem> cards;
  final List<MediaItem> carousel;
  final bool next;
  final MediaDetail? detail;
}

enum Provider {
  collaps('CCDN', 'https://api.datavex.ws/'),
  kinoton('KINOGO', 'https://player.kinoton.cc/'),
  // Its host changes; requests take the origin from the embed link (AllohaClient.headers).
  alloha('ACDN', ''),
  veon('VEON', 'https://player.shortener2.link/'),
  // Not a site player: a release on the trackers, found by the app itself (TorrentAuto).
  torrent('TORRENT', '');

  const Provider(this.title, this.referer);
  final String title;
  final String referer;
}

class StreamVariant {
  StreamVariant({required this.height, required this.hls, this.mp4});
  final int height;
  final String hls;
  final String? mp4;
}

/// Subtitles in a file of their own beside the video (SRT or WebVTT).
typedef Subs = ({String name, String url});

class Dub {
  Dub({required this.name, required this.variants, this.key, this.uhd = false, this.subs = const []});

  /// The subtitles this dub comes with.
  final List<Subs> subs;
  final String name;
  final List<StreamVariant> variants;

  /// ACDN: the player's translation id, to ask for this dub's links when it plays.
  /// KINOGO: its ticket to the player's download list (see KinotonLine).
  final String? key;

  /// ACDN: the player's list marks this dub 4K.
  final bool uhd;
}

class EpisodeSource {
  EpisodeSource({
    required this.provider,
    required this.embed,
    this.hls,
    this.dash,
    this.download,
    this.audioNames = const [],
    this.dubs = const [],
    this.files = const [],
    this.subs = const [],
    this.failed = false,
    this.missing = false,
  });

  /// The site has this player but it didn't load (yet): shown in the menu, loaded again when picked.
  final bool failed;

  /// The player loaded, but this episode isn't in it: still shown in the menu, as "no such episode".
  final bool missing;

  /// Stands in the menu without a video of its own.
  bool get placeholder => failed || missing;
  final Provider provider;
  final String embed;
  final String? hls;
  final String? dash;
  final String? download;
  final List<String> audioNames;
  final List<Dub> dubs;

  /// CCDN: the episode's subtitles, the same for every voice.
  final List<Subs> subs;

  /// VEON: copies of the same file (plain MP4), some of them dead; tried in order.
  final List<String> files;
}

class Episode {
  Episode({
    required this.season,
    required this.number,
    required this.title,
    this.duration = 0,
    this.poster,
    required this.sources,
  });

  final int season;
  final String number;
  String title;
  double duration;
  String? poster;
  final List<EpisodeSource> sources;

  String get id => '$season-$number';
  bool get isMovie => season == 0;
  String get shortLabel => isMovie ? 'Фильм' : 'S$season E$number';
  String get longLabel => isMovie ? title : '$season сезон, $number серия';
  int get sortKey => season * 100000 + (int.tryParse(number) ?? 0);
}

class Season {
  Season(this.number, this.episodes);
  final int number;
  final List<Episode> episodes;
}

class StreamContent {
  StreamContent.movie(Episode e)
      : movie = e,
        seasons = const [];
  StreamContent.series(this.seasons) : movie = null;

  final Episode? movie;
  final List<Season> seasons;

  List<Episode> get episodes => movie != null ? [movie!] : [for (final s in seasons) ...s.episodes];
}

class SiteError implements Exception {
  const SiteError(this.message);
  final String message;

  static const timeout = SiteError('Сайт долго не отвечает. Проверь интернет и попробуй ещё раз.');
  static const oldWebView = SiteError(
      'На этом устройстве старая версия Android System WebView, страницы в ней не открываются. Обнови её в Google Play и перезапусти Vzor.');
  static const noStream = SiteError('Ни один плеер сейчас не отдаёт видео');
  static const blocked = SiteError('Сайт не пропускает запрос');
  static const refused = SiteError('Плеер не пускает запрос. Если включён VPN, выключи его или пусти через него сайты плееров напрямую');
  static const filmClosed = SiteError('ACDN на время закрыл доступ к этому фильму. Попробуй позже или выбери другой плеер');
  static const challenge = SiteError('Сайт просит проверку, что ты не робот');
  static const needWebKit = SiteError(
      'Сайт просит проверку, что ты не робот, а для неё на Linux нужен WebKitGTK. Поставь его (Ubuntu, Mint, Debian: sudo apt install libwebkit2gtk-4.1-0) и перезапусти Vzor.');

  @override
  String toString() => message;
}

/// The orders the site's sections offer. The rating ones skip titles with few votes: on top by
/// KinoPoisk rating alone sit things a hundred people rated.
enum SiteSort {
  date('date', 'Новые'),
  trending('popular_3', 'Популярные сейчас'),
  famous('vote_kp', 'Самые известные'),
  kp('rate_kp', 'Рейтинг КиноПоиска'),
  imdb('rate_imdb', 'Рейтинг IMDb');

  const SiteSort(this.id, this.title);
  final String id;
  final String title;

  bool get byRating => this == kp || this == imdb;
}

class SiteCategory {
  const SiteCategory(this.name, this.path);
  final String name;
  final String path;
}

const catalogGroups = <(String, List<SiteCategory>)>[
  ('Фильмы', [
    SiteCategory('Все фильмы', '/filmy/'),
    SiteCategory('Зарубежные', '/zarubezhnye-filmy/'),
    SiteCategory('Российские', '/ru-filmy/'),
    SiteCategory('Популярные', '/collections/35-populjarnye-filmy/'),
    SiteCategory('Мультфильмы', '/multfilmy/'),
    SiteCategory('Аниме', '/anime/'),
  ]),
  ('Сериалы', [
    SiteCategory('Все сериалы', '/serialy/'),
    SiteCategory('Зарубежные', '/zarubezhnye-serialy/'),
    SiteCategory('Российские', '/ru-serialy/'),
    SiteCategory('Турецкие', '/tureckie-serialy/'),
    SiteCategory('Популярные', '/collections/2-populjarnye-serialy/'),
    SiteCategory('Аниме сериалы', '/anime-serialy/'),
    SiteCategory('Мультсериалы', '/multserialy/'),
    SiteCategory('ТВ-передачи', '/tv-peredachi/'),
  ]),
  ('Жанры', [
    SiteCategory('Боевики', '/boevik/'),
    SiteCategory('Комедии', '/komedia/'),
    SiteCategory('Драмы', '/drama/'),
    SiteCategory('Триллеры', '/trillery/'),
    SiteCategory('Ужасы', '/uzhasy/'),
    SiteCategory('Фантастика', '/fantastika/'),
    SiteCategory('Фэнтези', '/fjentezi/'),
    SiteCategory('Детективы', '/detektiv/'),
    SiteCategory('Криминал', '/kriminal/'),
    SiteCategory('Мелодрамы', '/melodramy/'),
    SiteCategory('Приключения', '/prikljuchenija/'),
    SiteCategory('Семейные', '/semejnye/'),
    SiteCategory('Военные', '/voennye/'),
    SiteCategory('Исторические', '/istoricheskie/'),
    SiteCategory('Биографии', '/biografia/'),
    SiteCategory('Документальные', '/dokumentalnye/'),
    SiteCategory('Вестерны', '/vestern/'),
    SiteCategory('Спортивные', '/cportivnye/'),
    SiteCategory('Мюзиклы', '/mjuzikly/'),
    SiteCategory('Детские', '/detskie/'),
  ]),
  ('Фильмы по годам', [
    SiteCategory('2026', '/filmy/filmy-2026/'),
    SiteCategory('2025', '/filmy/filmy-2025/'),
    SiteCategory('2024', '/filmy/filmy-2024/'),
    SiteCategory('2023', '/filmy/filmy-2023/'),
    SiteCategory('2022', '/filmy/filmy-2022/'),
    SiteCategory('2021', '/filmy/filmy-2021/'),
    SiteCategory('2020', '/filmy/filmy-2020/'),
  ]),
  ('Сериалы по годам', [
    SiteCategory('2026', '/serialy/serialy-2026/'),
    SiteCategory('2025', '/serialy/serialy-2025/'),
    SiteCategory('2024', '/serialy/serialy-2024/'),
    SiteCategory('2023', '/serialy/serialy-2023/'),
    SiteCategory('2022', '/serialy/serialy-2022/'),
    SiteCategory('2021', '/serialy/serialy-2021/'),
    SiteCategory('2020', '/serialy/serialy-2020/'),
  ]),
  ('Студии', [
    SiteCategory('Netflix', '/xfsearch/netflix/'),
    SiteCategory('HBO', '/xfsearch/kolekcija/hbo/'),
    SiteCategory('Marvel', '/xfsearch/Marvel/'),
    SiteCategory('Disney', '/xfsearch/Disney/'),
    SiteCategory('Apple TV+', '/xfsearch/Apple%20TV+/'),
    SiteCategory('Amazon', '/xfsearch/Amazon%20Prime%20Video/'),
    SiteCategory('Кинопоиск', '/xfsearch/kolekcija/%D0%BA%D0%B8%D0%BD%D0%BE%D0%BF%D0%BE%D0%B8%D1%81%D0%BA/'),
    SiteCategory('Okko', '/xfsearch/kolekcija/okko/'),
    SiteCategory('START', '/xfsearch/kolekcija/start/'),
    SiteCategory('Premier', '/xfsearch/kolekcija/premier/'),
  ]),
];

String formatTime(double s) {
  if (!s.isFinite || s < 0) return '0:00';
  final t = s.toInt();
  final h = t ~/ 3600, m = (t % 3600) ~/ 60, sec = t % 60;
  String two(int v) => v.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '$m:${two(sec)}';
}
