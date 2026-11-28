import SwiftUI

enum WatchStatus: String, Codable, CaseIterable, Identifiable {
    case watching, planned, completed, dropped

    var id: String { rawValue }

    var title: String {
        switch self {
        case .watching: return "Смотрю"
        case .planned: return "Буду смотреть"
        case .completed: return "Просмотрено"
        case .dropped: return "Брошено"
        }
    }

    var icon: String {
        switch self {
        case .watching: return "play.circle.fill"
        case .planned: return "bookmark.fill"
        case .completed: return "checkmark.circle.fill"
        case .dropped: return "xmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .watching: return Theme.accent
        case .planned: return .blue
        case .completed: return .green
        case .dropped: return .gray
        }
    }
}

enum MediaKind: String, Codable, CaseIterable, Identifiable {
    case movie, series, anime, cartoon, documentary

    var id: String { rawValue }

    var title: String {
        switch self {
        case .movie: return "Фильмы"
        case .series: return "Сериалы"
        case .anime: return "Аниме"
        case .cartoon: return "Мультфильмы"
        case .documentary: return "Документальные"
        }
    }

    static func of(_ m: MediaItem) -> MediaKind {
        let g = m.genre.lowercased()
        if g.contains("аниме") { return .anime }
        if g.contains("мульт") { return .cartoon }
        if g.contains("документ") { return .documentary }
        return m.isSeries ? .series : .movie
    }
}

struct LibraryEntry: Codable, Identifiable, Hashable {
    var media: MediaItem
    var status: WatchStatus
    var kind: MediaKind
    var added: Date
    var updated: Date
    var totalEpisodes: Int?

    var id: String { media.url }
}

@MainActor
final class Library: ObservableObject {
    static let shared = Library()

    @Published private(set) var entries: [String: LibraryEntry]

    private init() {
        entries = DiskStore.load([String: LibraryEntry].self, "library") ?? [:]
        if entries.isEmpty {
            for h in WatchHistory.shared.entries {
                let done = h.episode.isMovie && (WatchHistory.shared.progress(h.media.url, h.episode)?.watched ?? false)
                entries[h.media.url] = LibraryEntry(media: h.media, status: done ? .completed : .watching,
                                                    kind: MediaKind.of(h.media), added: h.updated, updated: h.updated)
            }
            if !entries.isEmpty { save() }
        }
    }

    func status(_ url: String) -> WatchStatus? { entries[url]?.status }

    func set(_ media: MediaItem, _ status: WatchStatus?) {
        guard let status else {
            entries[media.url] = nil
            Tombstones.mark("l:" + media.url)
            save()
            return
        }
        var e = entries[media.url] ?? LibraryEntry(media: media, status: status, kind: MediaKind.of(media),
                                                   added: Date(), updated: Date())
        e.status = status
        e.updated = Date()
        merge(&e, media)
        entries[media.url] = e
        save()
    }

    func startedWatching(_ media: MediaItem) {
        if let s = entries[media.url]?.status, s == .completed || s == .watching {
            entries[media.url]?.updated = Date()
            save()
            return
        }
        set(media, .watching)
    }

    func finished(_ media: MediaItem) { set(media, .completed) }

    func refresh(_ media: MediaItem, totalEpisodes: Int?) {
        guard var e = entries[media.url] else { return }
        merge(&e, media)
        if let totalEpisodes { e.totalEpisodes = totalEpisodes }
        entries[media.url] = e
        save()
    }

    private func merge(_ e: inout LibraryEntry, _ media: MediaItem) {
        if !media.poster.isEmpty { e.media.poster = media.poster }
        if !media.genre.isEmpty { e.media.genre = media.genre }
        if !media.year.isEmpty { e.media.year = media.year }
        if !media.kp.isEmpty { e.media.kp = media.kp }
        if !media.title.isEmpty { e.media.title = media.title }
        e.kind = MediaKind.of(e.media)
    }

    func replace(_ value: [String: LibraryEntry]) {
        entries = value
        DiskStore.save(entries, "library")
    }

    private func save() {
        DiskStore.save(entries, "library")
        Account.shared.scheduleSync()
    }
}
