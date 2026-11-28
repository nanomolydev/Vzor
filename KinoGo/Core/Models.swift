import Foundation

struct MediaItem: Identifiable, Hashable, Codable {
    var url: String
    var title: String
    var year: String
    var poster: String
    var thumb: String
    var info: String
    var genre: String
    var kp: String
    var summary: String

    var id: String { url }
    var isSeries: Bool { year.contains("сезон") || info.contains("сезон") || info.contains("сери") }

    init(url: String, title: String, year: String = "", poster: String = "", thumb: String = "",
         info: String = "", genre: String = "", kp: String = "", summary: String = "") {
        self.url = url; self.title = title; self.year = year; self.poster = poster; self.thumb = thumb
        self.info = info; self.genre = genre; self.kp = kp; self.summary = summary
    }
}

struct PlayerTab: Hashable, Codable {
    var name: String
    var source: String
    var url: String
}

struct MediaDetail: Hashable, Codable {
    var title: String
    var year: String
    var poster: String
    var country: String
    var genre: String
    var director: String
    var actors: String
    var quality: String
    var imdb: String
    var kp: String
    var summary: String
    var players: [PlayerTab]
    var related: [MediaItem]

    var collapsURL: String? { players.first { $0.source == "collapse" }?.url }
    var kinotonURL: String? { players.first { $0.source == "kinoton" }?.url }
    var webPlayers: [PlayerTab] { players.filter { $0.source != "collapse" && $0.source != "kinoton" } + players.filter { $0.source == "kinoton" } }
}

struct PageData: Codable {
    var cards: [MediaItem]
    var carousel: [MediaItem]
    var next: Bool
    var detail: MediaDetail?
}

struct SiteCategory: Identifiable, Hashable {
    var name: String
    var path: String
    var id: String { path }
}

enum Provider: String, Codable, Hashable {
    case collaps, kinoton

    var title: String { self == .collaps ? "CCDN" : "KINOGO" }
    var referer: String { self == .collaps ? "https://api.datavex.ws/" : "https://player.kinoton.cc/" }
}

struct StreamVariant: Codable, Hashable, Identifiable {
    var height: Int
    var hls: String
    var mp4: String?
    var id: Int { height }
    var label: String { "\(height)p" }
}

struct Dub: Codable, Hashable, Identifiable {
    var name: String
    var variants: [StreamVariant]
    var id: String { name }
}

struct EpisodeSource: Codable, Hashable {
    var provider: Provider
    var embed: String
    var hls: String?
    var download: String?
    var audioNames: [String]
    var dubs: [Dub]
}

struct Episode: Identifiable, Hashable, Codable {
    var season: Int
    var number: String
    var title: String
    var duration: Double
    var poster: String?
    var sources: [EpisodeSource]

    var id: String { "\(season)-\(number)" }
    var isMovie: Bool { season == 0 }
    var shortLabel: String { isMovie ? "Фильм" : "S\(season) E\(number)" }
    var longLabel: String { isMovie ? title : "\(season) сезон, \(number) серия" }
    var sortKey: Int { season * 100_000 + (Int(number) ?? 0) }
}

struct Season: Identifiable, Hashable {
    var number: Int
    var episodes: [Episode]
    var id: Int { number }
}

enum StreamContent {
    case movie(Episode)
    case series([Season])

    var episodes: [Episode] {
        switch self {
        case .movie(let e): return [e]
        case .series(let s): return s.flatMap(\.episodes)
        }
    }
}

enum SiteError: LocalizedError {
    case badURL, timeout, noStream, blocked

    var errorDescription: String? {
        switch self {
        case .badURL: return "Неверная ссылка"
        case .timeout: return "Сайт долго не отвечает. Проверь интернет и попробуй ещё раз."
        case .noStream: return "Ни один плеер сейчас не отдаёт видео"
        case .blocked: return "Сайт не пропускает запрос"
        }
    }
}

enum Catalog {
    static let groups: [(String, [SiteCategory])] = [
        ("Фильмы", [
            .init(name: "Все фильмы", path: "/filmy/"),
            .init(name: "Зарубежные", path: "/zarubezhnye-filmy/"),
            .init(name: "Российские", path: "/ru-filmy/"),
            .init(name: "Популярные", path: "/collections/35-populjarnye-filmy/"),
            .init(name: "Мультфильмы", path: "/multfilmy/"),
            .init(name: "Аниме", path: "/anime/"),
        ]),
        ("Сериалы", [
            .init(name: "Все сериалы", path: "/serialy/"),
            .init(name: "Зарубежные", path: "/zarubezhnye-serialy/"),
            .init(name: "Российские", path: "/ru-serialy/"),
            .init(name: "Турецкие", path: "/tureckie-serialy/"),
            .init(name: "Популярные", path: "/collections/2-populjarnye-serialy/"),
            .init(name: "Аниме сериалы", path: "/anime-serialy/"),
            .init(name: "Мультсериалы", path: "/multserialy/"),
            .init(name: "ТВ-передачи", path: "/tv-peredachi/"),
        ]),
        ("Жанры", [
            .init(name: "Боевики", path: "/boevik/"),
            .init(name: "Комедии", path: "/komedia/"),
            .init(name: "Драмы", path: "/drama/"),
            .init(name: "Триллеры", path: "/trillery/"),
            .init(name: "Ужасы", path: "/uzhasy/"),
            .init(name: "Фантастика", path: "/fantastika/"),
            .init(name: "Фэнтези", path: "/fjentezi/"),
            .init(name: "Детективы", path: "/detektiv/"),
            .init(name: "Криминал", path: "/kriminal/"),
            .init(name: "Мелодрамы", path: "/melodramy/"),
            .init(name: "Приключения", path: "/prikljuchenija/"),
            .init(name: "Семейные", path: "/semejnye/"),
            .init(name: "Военные", path: "/voennye/"),
            .init(name: "Исторические", path: "/istoricheskie/"),
            .init(name: "Биографии", path: "/biografia/"),
            .init(name: "Документальные", path: "/dokumentalnye/"),
            .init(name: "Вестерны", path: "/vestern/"),
            .init(name: "Спортивные", path: "/cportivnye/"),
            .init(name: "Мюзиклы", path: "/mjuzikly/"),
            .init(name: "Детские", path: "/detskie/"),
        ]),
        ("Фильмы по годам", (2020...2026).reversed().map { .init(name: "\($0)", path: "/filmy/filmy-\($0)/") }),
        ("Сериалы по годам", (2020...2026).reversed().map { .init(name: "\($0)", path: "/serialy/serialy-\($0)/") }),
        ("Студии", [
            .init(name: "Netflix", path: "/xfsearch/netflix/"),
            .init(name: "HBO", path: "/xfsearch/kolekcija/hbo/"),
            .init(name: "Marvel", path: "/xfsearch/Marvel/"),
            .init(name: "Disney", path: "/xfsearch/Disney/"),
            .init(name: "Apple TV+", path: "/xfsearch/Apple%20TV+/"),
            .init(name: "Amazon", path: "/xfsearch/Amazon%20Prime%20Video/"),
            .init(name: "Кинопоиск", path: "/xfsearch/kolekcija/%D0%BA%D0%B8%D0%BD%D0%BE%D0%BF%D0%BE%D0%B8%D1%81%D0%BA/"),
            .init(name: "Okko", path: "/xfsearch/kolekcija/okko/"),
            .init(name: "START", path: "/xfsearch/kolekcija/start/"),
            .init(name: "Premier", path: "/xfsearch/kolekcija/premier/"),
        ]),
    ]
}

enum DiskStore {
    static var dir: URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("KinoGo", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func save<T: Encodable>(_ value: T, _ name: String) {
        if let data = try? JSONEncoder().encode(value) {
            try? data.write(to: dir.appendingPathComponent(name + ".json"), options: .atomic)
        }
    }

    static func load<T: Decodable>(_ type: T.Type, _ name: String) -> T? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(name + ".json")) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

func formatTime(_ s: Double) -> String {
    guard s.isFinite, s >= 0 else { return "0:00" }
    let t = Int(s)
    let h = t / 3600, m = (t % 3600) / 60, sec = t % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}

func formatBytes(_ b: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: b, countStyle: .file)
}

func formatMinutes(_ s: Double) -> String {
    let m = Int(s / 60)
    return m >= 60 ? "\(m / 60) ч \(m % 60) мин" : "\(m) мин"
}
