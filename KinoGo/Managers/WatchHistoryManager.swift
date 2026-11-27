import Foundation
import Combine

class WatchHistoryManager: ObservableObject {
    static let shared = WatchHistoryManager()

    @Published var entries: [WatchEntry] = []

    private let key = "watch_history_v1"

    private init() { load() }

    func update(pageURL: String, title: String, videoURL: String?, currentTime: Double, duration: Double) {
        guard duration > 5 else { return }
        let entry = WatchEntry(
            pageURL: pageURL,
            title: title,
            videoURL: videoURL,
            currentTime: currentTime,
            duration: duration,
            lastWatched: Date()
        )
        DispatchQueue.main.async {
            if let idx = self.entries.firstIndex(where: { $0.pageURL == pageURL }) {
                self.entries[idx] = entry
            } else {
                self.entries.insert(entry, at: 0)
            }
            if self.entries.count > 200 {
                self.entries = Array(self.entries.prefix(200))
            }
            self.save()
        }
    }

    func entry(for pageURL: String) -> WatchEntry? {
        entries.first { $0.pageURL == pageURL }
    }

    func delete(_ entry: WatchEntry) {
        entries.removeAll { $0.pageURL == entry.pageURL }
        save()
    }

    func clear() {
        entries.removeAll()
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode([WatchEntry].self, from: data) else { return }
        entries = saved
    }
}
