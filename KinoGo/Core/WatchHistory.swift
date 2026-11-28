import Foundation

struct WatchEntry: Codable, Identifiable, Hashable {
    var media: MediaItem
    var episode: Episode
    var position: Double
    var duration: Double
    var updated: Date

    var id: String { media.url }
    var progress: Double { duration > 0 ? min(position / duration, 1) : 0 }
    var remaining: String { formatMinutes(max(0, duration - position)) }
}

struct EpisodeProgress: Codable, Hashable {
    var position: Double
    var duration: Double
    var updated: Date?
    var fraction: Double { duration > 0 ? min(position / duration, 1) : 0 }
    var watched: Bool { duration > 0 && position / duration > 0.92 }
}

@MainActor
final class WatchHistory: ObservableObject {
    static let shared = WatchHistory()

    @Published private(set) var entries: [WatchEntry]
    @Published private(set) var progress: [String: EpisodeProgress]
    private var lastSave = Date.distantPast

    private init() {
        entries = (DiskStore.load([WatchEntry].self, "history2") ?? []).map { e in
            var e = e
            e.episode.sources = []
            return e
        }
        progress = DiskStore.load([String: EpisodeProgress].self, "progress2") ?? [:]
    }

    static func key(_ mediaURL: String, _ ep: Episode) -> String { mediaURL + "#" + ep.id }

    func record(media: MediaItem, episode: Episode, position: Double, duration: Double, force: Bool = false) {
        guard duration > 30, position.isFinite, position > 3 else { return }
        var episode = episode
        episode.sources = []
        progress[Self.key(media.url, episode)] = EpisodeProgress(position: position, duration: duration, updated: Date())
        let entry = WatchEntry(media: media, episode: episode, position: position, duration: duration, updated: Date())
        entries.removeAll { $0.media.url == media.url }
        entries.insert(entry, at: 0)
        if entries.count > 300 { entries.removeLast(entries.count - 300) }
        if force || Date().timeIntervalSince(lastSave) > 15 { save() }
    }

    func progress(_ mediaURL: String, _ ep: Episode) -> EpisodeProgress? {
        progress[Self.key(mediaURL, ep)]
    }

    func entry(_ mediaURL: String) -> WatchEntry? { entries.first { $0.media.url == mediaURL } }

    func setWatched(_ media: MediaItem, _ episodes: [Episode], _ watched: Bool) {
        for ep in episodes {
            let key = Self.key(media.url, ep)
            if watched {
                let d = ep.duration > 0 ? ep.duration : 1
                progress[key] = EpisodeProgress(position: d, duration: d, updated: Date())
            } else {
                progress[key] = nil
                Tombstones.mark("p:" + key)
            }
        }
        save()
    }

    func watchedCount(_ mediaURL: String) -> Int {
        progress.filter { $0.key.hasPrefix(mediaURL + "#") && $0.value.watched }.count
    }

    func watchedSeconds(_ mediaURL: String? = nil) -> Double {
        progress.filter { mediaURL == nil || $0.key.hasPrefix(mediaURL! + "#") }
            .reduce(0) { $0 + ($1.value.duration > 1 ? min($1.value.position, $1.value.duration) : 0) }
    }

    func remove(_ entry: WatchEntry) {
        entries.removeAll { $0.id == entry.id }
        Tombstones.mark("h:" + entry.id)
        for key in progress.keys where key.hasPrefix(entry.media.url + "#") { Tombstones.mark("p:" + key) }
        progress = progress.filter { !$0.key.hasPrefix(entry.media.url + "#") }
        save()
    }

    func clear() {
        entries.forEach { Tombstones.mark("h:" + $0.id) }
        progress.keys.forEach { Tombstones.mark("p:" + $0) }
        entries = []
        progress = [:]
        save()
    }

    func replace(entries newEntries: [WatchEntry], progress newProgress: [String: EpisodeProgress]) {
        entries = newEntries
        progress = newProgress
        DiskStore.save(entries, "history2")
        DiskStore.save(progress, "progress2")
    }

    func save() {
        lastSave = Date()
        DiskStore.save(entries, "history2")
        DiskStore.save(progress, "progress2")
        Account.shared.scheduleSync()
    }
}
