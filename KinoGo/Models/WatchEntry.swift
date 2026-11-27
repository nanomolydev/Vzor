import Foundation

struct WatchEntry: Codable, Identifiable {
    var id: String { pageURL }
    let pageURL: String
    var title: String
    var videoURL: String?
    var currentTime: Double
    var duration: Double
    var lastWatched: Date
    var thumbnailData: Data?

    var progress: Double {
        guard duration > 0 else { return 0 }
        return min(currentTime / duration, 1.0)
    }

    var remainingString: String {
        let rem = max(0, duration - currentTime)
        let h = Int(rem) / 3600
        let m = (Int(rem) % 3600) / 60
        return h > 0 ? "\(h)ч \(m)мин" : "\(m) мин"
    }
}
