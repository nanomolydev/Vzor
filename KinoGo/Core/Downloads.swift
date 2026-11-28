import Foundation

enum DownloadState: String, Codable {
    case queued, downloading, paused, done, failed
}

struct DownloadChoice: Codable, Hashable {
    var provider: Provider
    var dubName: String?
    var height: Int?
}

struct DownloadItem: Codable, Identifiable, Hashable {
    var id: String
    var media: MediaItem
    var episode: Episode
    var choice: DownloadChoice
    var state: DownloadState
    var written: Int64
    var total: Int64
    var fileName: String
    var errorText: String?
    var added: Date

    var progress: Double { total > 0 ? min(Double(written) / Double(total), 1) : 0 }

    var label: String {
        var parts: [String] = []
        if let h = choice.height { parts.append("\(h)p") }
        if let d = choice.dubName { parts.append(d) }
        parts.append(choice.provider.title)
        return parts.joined(separator: " · ")
    }

    var localURL: URL? {
        let url = DownloadCenter.folder.appendingPathComponent(fileName)
        return state == .done && FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

@MainActor
final class DownloadCenter: NSObject, ObservableObject {
    static let shared = DownloadCenter()
    static var backgroundCompletion: (() -> Void)?

    nonisolated static var folder: URL {
        let d = DiskStore.dir.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static var resumeFolder: URL {
        let d = DiskStore.dir.appendingPathComponent("Resume", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Published private(set) var items: [DownloadItem]
    @Published private(set) var speeds: [String: Double] = [:]

    private var session: URLSession!
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var pausing: Set<String> = []
    private var samples: [String: (bytes: Int64, time: Date)] = [:]
    private var lastCommit: [String: Date] = [:]
    private var lastSave = Date.distantPast
    private let maxActive = 2

    var activeCount: Int { items.filter { $0.state == .downloading || $0.state == .queued }.count }

    private override init() {
        items = DiskStore.load([DownloadItem].self, "downloads2") ?? []
        super.init()
        let cfg = URLSessionConfiguration.background(withIdentifier: "com.kinogo.app.mp4")
        cfg.isDiscretionary = false
        cfg.sessionSendsLaunchEvents = true
        cfg.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
        session.getAllTasks { tasks in
            let found = tasks.compactMap { t -> (String, URLSessionDownloadTask)? in
                guard let d = t.taskDescription, let id = d.components(separatedBy: "\n").first,
                      let task = t as? URLSessionDownloadTask else { return nil }
                return (id, task)
            }
            Task { @MainActor in self.reattach(found) }
        }
    }

    private func reattach(_ found: [(String, URLSessionDownloadTask)]) {
        for (id, task) in found {
            if let i = index(id), items[i].state == .downloading || items[i].state == .queued {
                tasks[id] = task
                items[i].state = .downloading
            } else {
                task.cancel()
            }
        }
        for i in items.indices where items[i].state == .downloading && tasks[items[i].id] == nil {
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
        return items.first { $0.id == id }?.localURL
    }

    var usedBytes: Int64 { items.filter { $0.state == .done }.reduce(0) { $0 + $1.total } }

    var freeBytes: Int64? {
        let values = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    func enqueue(media: MediaItem, episodes: [Episode], choice: DownloadChoice) {
        for ep in episodes {
            let id = Self.makeID(media, ep)
            if let existing = items.first(where: { $0.id == id }), existing.state != .failed { continue }
            removeFiles(id)
            items.removeAll { $0.id == id }
            items.append(DownloadItem(id: id, media: media, episode: ep, choice: choice, state: .queued, written: 0,
                                      total: 0, fileName: UUID().uuidString + ".mp4", errorText: nil, added: Date()))
        }
        save()
        pump()
    }

    func pause(_ id: String) {
        guard let i = index(id) else { return }
        if items[i].state == .queued {
            items[i].state = .paused
            save()
            return
        }
        guard items[i].state == .downloading else { return }
        items[i].state = .paused
        speeds[id] = nil
        if let task = tasks[id] {
            pausing.insert(id)
            task.cancel(byProducingResumeData: { data in
                Task { @MainActor in
                    if let data { try? data.write(to: DownloadCenter.resumeURL(id)) }
                    self.pausing.remove(id)
                }
            })
            tasks[id] = nil
        }
        save()
        pump()
    }

    func resume(_ id: String) {
        guard let i = index(id), items[i].state == .paused || items[i].state == .failed else { return }
        items[i].state = .queued
        items[i].errorText = nil
        save()
        pump()
    }

    func delete(_ id: String) {
        guard let i = index(id) else { return }
        pausing.insert(id)
        tasks[id]?.cancel()
        tasks[id] = nil
        speeds[id] = nil
        let file = DownloadCenter.folder.appendingPathComponent(items[i].fileName)
        try? FileManager.default.removeItem(at: file)
        removeFiles(id)
        items.remove(at: i)
        save()
        pump()
    }

    func deleteAll(mediaURL: String) {
        items.filter { $0.media.url == mediaURL }.forEach { delete($0.id) }
    }

    private func index(_ id: String) -> Int? { items.firstIndex { $0.id == id } }

    private static func resumeURL(_ id: String) -> URL {
        let name = Data(id.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        return resumeFolder.appendingPathComponent(String(name.suffix(120)) + ".resume")
    }

    private func removeFiles(_ id: String) {
        try? FileManager.default.removeItem(at: Self.resumeURL(id))
    }

    private func pump() {
        var running = items.filter { $0.state == .downloading }.count
        for item in items where item.state == .queued && running < maxActive {
            running += 1
            if let i = index(item.id) { items[i].state = .downloading }
            Task { await start(item) }
        }
    }

    private func start(_ item: DownloadItem) async {
        let id = item.id
        let resumeFile = Self.resumeURL(id)
        let description = id + "\n" + item.fileName
        if let data = try? Data(contentsOf: resumeFile) {
            try? FileManager.default.removeItem(at: resumeFile)
            let task = session.downloadTask(withResumeData: data)
            launch(task, id: id, description: description)
            return
        }
        guard let url = await resolve(item) else {
            return fail(id, "Не удалось получить ссылку на файл. Попробуй позже или выбери другой источник.")
        }
        var req = URLRequest(url: url)
        Net.headers(item.choice.provider).forEach { req.setValue($1, forHTTPHeaderField: $0) }
        launch(session.downloadTask(with: req), id: id, description: description)
    }

    private func launch(_ task: URLSessionDownloadTask, id: String, description: String) {
        guard let i = index(id), items[i].state == .downloading else { task.cancel(); return }
        task.taskDescription = description
        tasks[id] = task
        samples[id] = nil
        task.resume()
    }

    private func resolve(_ item: DownloadItem) async -> URL? {
        let stored = item.episode.sources.first { $0.provider == item.choice.provider }
        var source = stored
        if let embed = stored?.embed {
            let fresh: [Episode]? = item.choice.provider == .kinoton
                ? try? await KinotonClient.load(embed: embed)
                : try? await CollapsClient.load(embed: embed)
            if let ep = fresh?.first(where: { $0.id == item.episode.id }),
               let s = ep.sources.first(where: { $0.provider == item.choice.provider }) {
                source = s
            }
        }
        guard let source else { return nil }
        switch source.provider {
        case .collaps:
            return source.download.flatMap(URL.init(string:))
        case .kinoton:
            let dub = source.dubs.first { $0.name == item.choice.dubName } ?? source.dubs.first
            guard let variants = dub?.variants.filter({ $0.mp4 != nil }), !variants.isEmpty else { return nil }
            let target = item.choice.height ?? variants[0].height
            let v = variants.first { $0.height <= target } ?? variants.last
            return v?.mp4.flatMap(URL.init(string:))
        }
    }

    private func fail(_ id: String, _ text: String) {
        guard let i = index(id) else { return }
        items[i].state = .failed
        items[i].errorText = text
        tasks[id] = nil
        speeds[id] = nil
        save()
        pump()
    }

    private func progress(_ id: String, written: Int64, total: Int64) {
        guard let i = index(id), items[i].state == .downloading else { return }
        let now = Date()
        if let s = samples[id] {
            let dt = now.timeIntervalSince(s.time)
            if dt >= 1 {
                let inst = Double(written - s.bytes) / dt
                speeds[id] = speeds[id].map { $0 * 0.6 + inst * 0.4 } ?? inst
                samples[id] = (written, now)
            }
        } else {
            samples[id] = (written, now)
        }
        if now.timeIntervalSince(lastCommit[id] ?? .distantPast) >= 0.5 {
            lastCommit[id] = now
            items[i].written = written
            if total > 0 { items[i].total = total }
        }
        if now.timeIntervalSince(lastSave) > 5 { save() }
    }

    private func finished(_ id: String, size: Int64) {
        guard let i = index(id) else { return }
        items[i].state = .done
        items[i].written = size
        items[i].total = size
        items[i].errorText = nil
        tasks[id] = nil
        speeds[id] = nil
        save()
        pump()
    }

    private func completedWithError(_ id: String, message: String, resumeData: Data?) {
        if pausing.contains(id) { return }
        guard let i = index(id), items[i].state == .downloading else { return }
        if let resumeData { try? resumeData.write(to: Self.resumeURL(id)) }
        fail(id, message)
    }

    private func save() {
        lastSave = Date()
        DiskStore.save(items, "downloads2")
    }
}

extension DownloadCenter: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription?.components(separatedBy: "\n").first else { return }
        Task { @MainActor in self.progress(id, written: totalBytesWritten, total: totalBytesExpectedToWrite) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let parts = downloadTask.taskDescription?.components(separatedBy: "\n"), parts.count == 2 else { return }
        let id = parts[0]
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status) else {
            try? FileManager.default.removeItem(at: location)
            Task { @MainActor in self.completedWithError(id, message: "Ссылка устарела (код \(status)). Нажми «Повторить».", resumeData: nil) }
            return
        }
        let dest = DownloadCenter.folder.appendingPathComponent(parts[1])
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.moveItem(at: location, to: dest)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var d = dest
            try? d.setResourceValues(values)
            let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            Task { @MainActor in self.finished(id, size: size) }
        } catch {
            let message = error.localizedDescription
            Task { @MainActor in self.completedWithError(id, message: message, resumeData: nil) }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let id = task.taskDescription?.components(separatedBy: "\n").first else { return }
        let ns = error as NSError
        let resume = ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let message = ns.code == NSURLErrorNotConnectedToInternet ? "Нет интернета. Нажми «Повторить»." : ns.localizedDescription
        Task { @MainActor in self.completedWithError(id, message: message, resumeData: resume) }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            DownloadCenter.backgroundCompletion?()
            DownloadCenter.backgroundCompletion = nil
        }
    }
}
