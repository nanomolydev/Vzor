import Foundation
import AVFoundation

enum DownloadState: String, Codable {
    case queued, downloading, paused, done, failed
}

struct DownloadItem: Codable, Identifiable, Hashable {
    var id: String
    var media: MediaItem
    var episode: Episode
    var qualityLabel: String
    var bitrate: Int
    var audioIndex: Int
    var audioName: String
    var state: DownloadState
    var progress: Double
    var relativePath: String?
    var errorText: String?
    var added: Date

    var localURL: URL? {
        guard let relativePath else { return nil }
        let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(relativePath)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var detailText: String {
        [qualityLabel, audioName].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

@MainActor
final class DownloadCenter: NSObject, ObservableObject {
    static let shared = DownloadCenter()
    static var backgroundCompletion: (() -> Void)?

    @Published private(set) var items: [DownloadItem]
    private var session: AVAssetDownloadURLSession!
    private var tasks: [String: AVAssetDownloadTask] = [:]
    private let maxActive = 2

    var activeCount: Int { items.filter { $0.state == .downloading || $0.state == .queued }.count }

    private override init() {
        items = DiskStore.load([DownloadItem].self, "downloads") ?? []
        super.init()
        let cfg = URLSessionConfiguration.background(withIdentifier: "com.kinogo.app.hls")
        cfg.isDiscretionary = false
        cfg.sessionSendsLaunchEvents = true
        session = AVAssetDownloadURLSession(configuration: cfg, assetDownloadDelegate: self, delegateQueue: .main)
        session.getAllTasks { tasks in
            let found = tasks.compactMap { t -> (String, AVAssetDownloadTask)? in
                guard let id = t.taskDescription, let a = t as? AVAssetDownloadTask else { return nil }
                return (id, a)
            }
            Task { @MainActor in self.reattach(found) }
        }
    }

    private func reattach(_ found: [(String, AVAssetDownloadTask)]) {
        for (id, task) in found {
            if items.contains(where: { $0.id == id }) { tasks[id] = task } else { task.cancel() }
        }
        for i in items.indices where (items[i].state == .downloading || items[i].state == .paused) && tasks[items[i].id] == nil {
            items[i].state = .queued
        }
        save()
        pump()
    }

    static func makeID(_ media: MediaItem, _ ep: Episode) -> String { media.url + "#" + ep.id }

    func item(_ media: MediaItem, _ ep: Episode) -> DownloadItem? {
        let id = Self.makeID(media, ep)
        return items.first { $0.id == id }
    }

    func localFile(_ mediaURL: String, _ ep: Episode) -> URL? {
        let id = mediaURL + "#" + ep.id
        return items.first { $0.id == id && $0.state == .done }?.localURL
    }

    func enqueue(media: MediaItem, episodes: [Episode], quality: StreamQuality?, audioIndex: Int) {
        for ep in episodes {
            let id = Self.makeID(media, ep)
            if let existing = items.first(where: { $0.id == id }), existing.state != .failed { continue }
            items.removeAll { $0.id == id }
            let audioName = ep.audio.indices.contains(audioIndex) ? ep.audio[audioIndex] : ""
            items.append(DownloadItem(id: id, media: media, episode: ep, qualityLabel: quality?.label ?? "Авто",
                                      bitrate: quality?.bandwidth ?? 0, audioIndex: audioIndex, audioName: audioName,
                                      state: .queued, progress: 0, relativePath: nil, errorText: nil, added: Date()))
        }
        save()
        pump()
    }

    func pause(_ id: String) {
        guard let i = index(id), items[i].state == .downloading else { return }
        tasks[id]?.suspend()
        items[i].state = .paused
        save()
        pump()
    }

    func resume(_ id: String) {
        guard let i = index(id) else { return }
        if items[i].state == .paused, let task = tasks[id] {
            items[i].state = .downloading
            task.resume()
        } else if items[i].state == .failed || items[i].state == .paused {
            items[i].state = .queued
            items[i].errorText = nil
            pump()
        }
        save()
    }

    func delete(_ id: String) {
        guard let i = index(id) else { return }
        tasks[id]?.cancel()
        tasks[id] = nil
        if let url = items[i].localURL { try? FileManager.default.removeItem(at: url) }
        items.remove(at: i)
        save()
        pump()
    }

    func deleteAll(mediaURL: String) {
        items.filter { $0.media.url == mediaURL }.forEach { delete($0.id) }
    }

    private func index(_ id: String) -> Int? { items.firstIndex { $0.id == id } }

    private func pump() {
        var running = items.filter { $0.state == .downloading }.count
        for item in items where item.state == .queued && running < maxActive {
            running += 1
            if let i = index(item.id) { items[i].state = .downloading }
            Task { await start(item) }
        }
    }

    private func start(_ item: DownloadItem) async {
        guard let url = URL(string: item.episode.hls) else { return fail(item.id, "Неверная ссылка") }
        let asset = Net.asset(url)
        var options: [String: Any] = [:]
        if item.bitrate > 0 { options[AVAssetDownloadTaskMinimumRequiredMediaBitrateKey] = item.bitrate }
        if let group = try? await asset.loadMediaSelectionGroup(for: .audible),
           group.options.indices.contains(item.audioIndex),
           let preferred = try? await asset.load(.preferredMediaSelection),
           let selection = preferred.mutableCopy() as? AVMutableMediaSelection {
            selection.select(group.options[item.audioIndex], in: group)
            options[AVAssetDownloadTaskMediaSelectionKey] = selection
        }
        guard index(item.id) != nil else { return }
        let title = item.episode.isMovie ? item.media.title : "\(item.media.title) \(item.episode.shortLabel)"
        guard let task = session.makeAssetDownloadTask(asset: asset, assetTitle: title, assetArtworkData: nil,
                                                        options: options) else {
            return fail(item.id, "Не удалось начать загрузку")
        }
        task.taskDescription = item.id
        tasks[item.id] = task
        task.resume()
        save()
    }

    private func fail(_ id: String, _ text: String) {
        guard let i = index(id) else { return }
        items[i].state = .failed
        items[i].errorText = text
        tasks[id] = nil
        save()
        pump()
    }

    private func setProgress(_ id: String, _ p: Double) {
        guard let i = index(id), items[i].state == .downloading || items[i].state == .paused else { return }
        items[i].progress = p
    }

    private func setLocation(_ id: String, _ path: String) {
        guard let i = index(id) else { return }
        items[i].relativePath = path
        save()
    }

    private func completed(_ id: String, errorCode: Int?, message: String?) {
        guard let i = index(id) else { return }
        tasks[id] = nil
        if let errorCode {
            if errorCode == NSURLErrorCancelled && items[i].state != .downloading { return }
            items[i].state = .failed
            items[i].errorText = message
        } else {
            items[i].state = .done
            items[i].progress = 1
        }
        save()
        pump()
    }

    private func save() { DiskStore.save(items, "downloads") }
}

extension DownloadCenter: AVAssetDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask,
                                didLoad timeRange: CMTimeRange, totalTimeRangesLoaded loadedTimeRanges: [NSValue],
                                timeRangeExpectedToLoad: CMTimeRange) {
        let expected = timeRangeExpectedToLoad.duration.seconds
        guard expected > 0, let id = assetDownloadTask.taskDescription else { return }
        let loaded = loadedTimeRanges.reduce(0.0) { $0 + $1.timeRangeValue.duration.seconds }
        let p = min(loaded / expected, 1)
        Task { @MainActor in self.setProgress(id, p) }
    }

    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask,
                                didFinishDownloadingTo location: URL) {
        guard let id = assetDownloadTask.taskDescription else { return }
        let home = NSHomeDirectory()
        var path = location.path
        if path.hasPrefix(home) { path = String(path.dropFirst(home.count + 1)) }
        Task { @MainActor in self.setLocation(id, path) }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = task.taskDescription else { return }
        let ns = error.map { $0 as NSError }
        let code = ns?.code
        let message = ns?.localizedDescription
        Task { @MainActor in self.completed(id, errorCode: code, message: message) }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            DownloadCenter.backgroundCompletion?()
            DownloadCenter.backgroundCompletion = nil
        }
    }
}
