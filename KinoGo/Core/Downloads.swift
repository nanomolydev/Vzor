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
    var transferURL: String?
    var imported: Bool?

    var progress: Double { total > 0 ? min(Double(written) / Double(total), 1) : 0 }

    var label: String {
        var parts: [String] = []
        if let h = choice.height { parts.append("\(h)p") }
        if let d = choice.dubName { parts.append(d) }
        parts.append(imported == true ? "AirDrop / Файлы" : (transferURL == nil ? choice.provider.title : "по Wi-Fi"))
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
    nonisolated static let chunkSize: Int64 = 24 << 20

    nonisolated static var folder: URL {
        let d = DiskStore.dir.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    nonisolated static func partURL(_ fileName: String) -> URL { folder.appendingPathComponent(fileName + ".part") }

    nonisolated static func partSize(_ fileName: String) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: partURL(fileName).path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    @Published private(set) var items: [DownloadItem]
    @Published private(set) var speeds: [String: Double] = [:]

    private var session: URLSession!
    private var localSession: URLSession!
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var resolved: [String: (url: URL, date: Date)] = [:]
    private var retries: [String: Int] = [:]
    private var samples: [String: (bytes: Int64, time: Date)] = [:]
    private var lastCommit: [String: Date] = [:]
    private var lastSave = Date.distantPast
    private let maxActive = 2

    var activeCount: Int { items.filter { $0.state == .downloading || $0.state == .queued }.count }

    private override init() {
        items = DiskStore.load([DownloadItem].self, "downloads2") ?? []
        super.init()
        for i in items.indices where items[i].state != .done {
            items[i].written = Self.partSize(items[i].fileName)
        }
        let cfg = URLSessionConfiguration.background(withIdentifier: "com.kinogo.app.mp4")
        cfg.isDiscretionary = false
        cfg.sessionSendsLaunchEvents = true
        cfg.httpMaximumConnectionsPerHost = 4
        session = URLSession(configuration: cfg, delegate: self, delegateQueue: .main)
        localSession = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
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
            if let i = index(id), items[i].state == .downloading || items[i].state == .queued, tasks[id] == nil {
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

    var usedBytes: Int64 { items.reduce(0) { $0 + ($1.state == .done ? $1.total : $1.written) } }

    var freeBytes: Int64? {
        let values = try? URL(fileURLWithPath: NSHomeDirectory())
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    func enqueue(media: MediaItem, episodes: [Episode], choice: DownloadChoice) {
        for ep in episodes {
            let id = Self.makeID(media, ep)
            if let existing = items.first(where: { $0.id == id }) {
                if existing.state == .failed || existing.state == .paused { resume(id) }
                continue
            }
            items.append(DownloadItem(id: id, media: media, episode: ep, choice: choice, state: .queued, written: 0,
                                      total: 0, fileName: UUID().uuidString + ".mp4", errorText: nil, added: Date()))
        }
        Diag.log("download", "enqueue", ["media": media.title, "count": episodes.count, "provider": choice.provider.rawValue,
                                          "dub": choice.dubName ?? "", "height": choice.height ?? 0])
        save()
        pump()
    }

    func enqueueTransfer(_ files: [RemoteFile], base: String, pin: String) {
        for f in files {
            let id = f.item.id
            if let existing = items.first(where: { $0.id == id }), existing.state == .done { continue }
            if let i = index(id) {
                tasks[id]?.cancel()
                tasks[id] = nil
                items.remove(at: i)
            }
            var item = f.item
            item.state = .queued
            item.written = 0
            item.total = f.size
            item.fileName = UUID().uuidString + ".mp4"
            item.errorText = nil
            item.added = Date()
            item.transferURL = "\(base)/file/\(f.index)?pin=\(pin)"
            items.append(item)
        }
        Diag.log("transfer", "receive-enqueue", ["count": files.count])
        save()
        pump()
    }

    nonisolated static func exportName(_ item: DownloadItem) -> String {
        let bad = CharacterSet(charactersIn: "/\\:~?*\"<>|")
        let title = item.media.title.components(separatedBy: bad).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let slug = (URL(string: item.media.url)?.lastPathComponent ?? "local").replacingOccurrences(of: ".html", with: "")
        let ep = item.episode.isMovie ? "" : " S\(item.episode.season)E\(item.episode.number)"
        return "\(title.prefix(80))\(ep) kg~\(slug)~\(item.episode.id)~\(item.choice.provider.rawValue).mp4"
    }

    func exportFiles(_ list: [DownloadItem]) -> [URL] {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Share", isDirectory: true)
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return list.compactMap { item in
            guard let src = item.localURL else { return nil }
            let dest = dir.appendingPathComponent(Self.exportName(item))
            if (try? FileManager.default.linkItem(at: src, to: dest)) == nil {
                guard (try? FileManager.default.copyItem(at: src, to: dest)) != nil else { return nil }
            }
            return dest
        }
    }

    func importFiles(_ urls: [URL]) async -> Int {
        var added = 0
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let fileName = UUID().uuidString + ".mp4"
            let dest = Self.folder.appendingPathComponent(fileName)
            let copied: Bool = await Task.detached {
                (try? FileManager.default.copyItem(at: url, to: dest)) != nil
            }.value
            guard copied else { continue }
            let size = ((try? FileManager.default.attributesOfItem(atPath: dest.path))?[.size] as? NSNumber)?.int64Value ?? 0
            let (media, episode, provider) = Self.parseImport(url.lastPathComponent)
            let id = Self.makeID(media, episode)
            if let i = index(id) {
                try? FileManager.default.removeItem(at: Self.folder.appendingPathComponent(items[i].fileName))
                items.remove(at: i)
            }
            items.append(DownloadItem(id: id, media: media, episode: episode,
                                      choice: DownloadChoice(provider: provider, dubName: nil, height: nil),
                                      state: .done, written: size, total: size, fileName: fileName,
                                      errorText: nil, added: Date(), transferURL: nil, imported: true))
            added += 1
            if media.url.hasPrefix(SiteClient.base), let detail = try? await SiteClient.shared.detail(media.url),
               let i = index(id) {
                if !detail.poster.isEmpty { items[i].media.poster = detail.poster }
                if !detail.genre.isEmpty { items[i].media.genre = detail.genre }
                if items[i].media.year.isEmpty { items[i].media.year = detail.year }
            }
        }
        Diag.log("transfer", "import", ["files": urls.count, "added": added])
        save()
        return added
    }

    static func parseImport(_ name: String) -> (MediaItem, Episode, Provider) {
        let base = (name as NSString).deletingPathExtension
        if let r = base.range(of: " kg~") {
            let title = String(base[..<r.lowerBound]).replacingOccurrences(of: #"\s+S\d+E\S+$"#, with: "", options: .regularExpression)
            let parts = base[r.upperBound...].split(separator: "~").map(String.init)
            if parts.count >= 2 {
                let slug = parts[0]
                let epParts = parts[1].split(separator: "-", maxSplits: 1).map(String.init)
                let season = Int(epParts.first ?? "0") ?? 0
                let number = epParts.count > 1 ? epParts[1] : "1"
                let provider = parts.count > 2 ? (Provider(rawValue: parts[2]) ?? .kinoton) : .kinoton
                let url = slug == "local" ? "local://\(UUID().uuidString)" : "\(SiteClient.base)/\(slug).html"
                let media = MediaItem(url: url, title: title.isEmpty ? base : title, info: season > 0 ? "сериал" : "")
                let ep = Episode(season: season, number: number, title: season == 0 ? title : "\(number) серия",
                                 duration: 0, poster: nil, sources: [])
                return (media, ep, provider)
            }
        }
        let media = MediaItem(url: "local://\(UUID().uuidString)", title: base)
        return (media, Episode(season: 0, number: "1", title: base, duration: 0, poster: nil, sources: []), .kinoton)
    }

    func pause(_ id: String) {
        guard let i = index(id), items[i].state == .downloading || items[i].state == .queued else { return }
        items[i].state = .paused
        let whole = items[i].choice.provider == .collaps && items[i].transferURL == nil
        if !whole { items[i].written = Self.partSize(items[i].fileName) }
        speeds[id] = nil
        if whole, let task = tasks[id] {
            let file = Self.resumeURL(id)
            task.cancel(byProducingResumeData: { data in if let data { try? data.write(to: file) } })
        } else {
            tasks[id]?.cancel()
        }
        tasks[id] = nil
        save()
        pump()
    }

    func resume(_ id: String) {
        guard let i = index(id), items[i].state == .paused || items[i].state == .failed else { return }
        items[i].state = .queued
        items[i].errorText = nil
        retries[id] = 0
        save()
        pump()
    }

    func delete(_ id: String) {
        guard let i = index(id) else { return }
        let name = items[i].fileName
        items.remove(at: i)
        tasks[id]?.cancel()
        tasks[id] = nil
        speeds[id] = nil
        resolved[id] = nil
        try? FileManager.default.removeItem(at: DownloadCenter.folder.appendingPathComponent(name))
        try? FileManager.default.removeItem(at: DownloadCenter.partURL(name))
        try? FileManager.default.removeItem(at: Self.resumeURL(id))
        save()
        pump()
    }

    func deleteAll(mediaURL: String) {
        items.filter { $0.media.url == mediaURL }.forEach { delete($0.id) }
    }

    private func index(_ id: String) -> Int? { items.firstIndex { $0.id == id } }

    private static var resumeFolder: URL {
        let d = DiskStore.dir.appendingPathComponent("Resume", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static func resumeURL(_ id: String) -> URL {
        let name = Data(id.utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        return resumeFolder.appendingPathComponent(String(name.suffix(120)) + ".resume")
    }

    private func pump() {
        var running = items.filter { $0.state == .downloading }.count
        for item in items where item.state == .queued && running < maxActive {
            running += 1
            if let i = index(item.id) { items[i].state = .downloading }
            Task { await nextChunk(item.id) }
        }
    }

    private func nextChunk(_ id: String) async {
        guard let i = index(id), items[i].state == .downloading else { return }
        let item = items[i]
        let whole = item.choice.provider == .collaps && item.transferURL == nil
        let offset = whole ? 0 : Self.partSize(item.fileName)
        if !whole, item.total > 0, offset >= item.total { return complete(id) }
        var url = item.transferURL.flatMap(URL.init(string:))
            ?? resolved[id].flatMap { Date().timeIntervalSince($0.date) < 1800 ? $0.url : nil }
        if url == nil {
            url = await resolve(item)
            if let url { resolved[id] = (url, Date()) }
        }
        guard let url else {
            return fail(id, "Не удалось получить ссылку на файл. Попробуй позже или выбери другой источник.")
        }
        guard let j = index(id), items[j].state == .downloading, tasks[id] == nil else { return }
        var req = URLRequest(url: url)
        Net.headers(item.choice.provider).forEach { req.setValue($1, forHTTPHeaderField: $0) }
        let task: URLSessionDownloadTask
        if whole {
            if let data = try? Data(contentsOf: Self.resumeURL(id)) {
                try? FileManager.default.removeItem(at: Self.resumeURL(id))
                task = session.downloadTask(withResumeData: data)
            } else {
                try? FileManager.default.removeItem(at: Self.partURL(item.fileName))
                task = session.downloadTask(with: req)
            }
            task.taskDescription = [id, item.fileName, "0"].joined(separator: "\n")
            tasks[id] = task
            task.resume()
            return
        }
        req.setValue("bytes=\(offset)-\(offset + Self.chunkSize - 1)", forHTTPHeaderField: "Range")
        task = (item.transferURL == nil ? session : localSession).downloadTask(with: req)
        task.taskDescription = [id, item.fileName, String(offset)].joined(separator: "\n")
        tasks[id] = task
        task.resume()
    }

    private func resolve(_ item: DownloadItem) async -> URL? {
        let started = Date()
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
        var result: URL?
        if let source {
            switch source.provider {
            case .collaps:
                result = source.download.flatMap(URL.init(string:))
            case .kinoton:
                let dub = source.dubs.first { $0.name == item.choice.dubName } ?? source.dubs.first
                let variants = dub?.variants.filter { $0.mp4 != nil } ?? []
                let target = item.choice.height ?? variants.first?.height ?? 0
                let v = variants.first { $0.height <= target } ?? variants.last
                result = v?.mp4.flatMap(URL.init(string:))
            }
        }
        Diag.log("download", "resolve", ["provider": item.choice.provider.rawValue, "ok": result != nil,
                                          "host": result?.host ?? "", "ms": Diag.ms(since: started)])
        return result
    }

    private func fail(_ id: String, _ text: String) {
        guard let i = index(id) else { return }
        items[i].state = .failed
        items[i].errorText = text
        items[i].written = Self.partSize(items[i].fileName)
        tasks[id] = nil
        speeds[id] = nil
        Diag.log("download", "failed", ["provider": items[i].choice.provider.rawValue, "error": text])
        save()
        pump()
    }

    private func complete(_ id: String) {
        guard let i = index(id) else { return }
        let name = items[i].fileName
        let dest = DownloadCenter.folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: dest)
        do {
            try FileManager.default.moveItem(at: DownloadCenter.partURL(name), to: dest)
        } catch {
            return fail(id, error.localizedDescription)
        }
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var d = dest
        try? d.setResourceValues(values)
        let size = ((try? FileManager.default.attributesOfItem(atPath: dest.path))?[.size] as? NSNumber)?.int64Value ?? 0
        items[i].state = .done
        items[i].written = size
        items[i].total = size
        items[i].errorText = nil
        tasks[id] = nil
        speeds[id] = nil
        resolved[id] = nil
        Diag.log("download", "done", ["provider": items[i].choice.provider.rawValue, "bytes": size])
        save()
        pump()
    }

    private func progress(_ id: String, written: Int64, total: Int64) {
        guard let i = index(id), items[i].state == .downloading else { return }
        let now = Date()
        if let s = samples[id] {
            let dt = now.timeIntervalSince(s.time)
            if dt >= 1 {
                let inst = max(0, Double(written - s.bytes) / dt)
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

    private func chunkFinished(_ id: String, status: Int, total: Int64?) {
        tasks[id] = nil
        guard let i = index(id) else { return }
        let size = Self.partSize(items[i].fileName)
        items[i].written = size
        if let total, total > 0 { items[i].total = total }
        if status == 200 || status == 416 || (items[i].total > 0 && size >= items[i].total) {
            return complete(id)
        }
        guard items[i].state == .downloading else { save(); return }
        Task { await nextChunk(id) }
    }

    private func chunkRejected(_ id: String, status: Int) {
        tasks[id] = nil
        resolved[id] = nil
        guard let i = index(id), items[i].state == .downloading else { return }
        let n = (retries[id] ?? 0) + 1
        retries[id] = n
        Diag.log("download", "http-error", ["provider": items[i].choice.provider.rawValue, "status": status, "retry": n])
        if items[i].transferURL != nil {
            return fail(id, status == 401 ? "Код устарел: другой телефон перезапустил раздачу" : "Другой телефон перестал раздавать (код \(status))")
        }
        if n <= 3 {
            let delays: [UInt64] = status == 429 ? [30, 90, 180] : [5, 20, 60]
            let wait = delays[min(n - 1, delays.count - 1)]
            items[i].errorText = status == 429 ? "Сервер просит подождать, повторю через \(wait) с" : nil
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
                await self?.nextChunk(id)
            }
        } else {
            fail(id, "Сервер не отдаёт файл (код \(status)). Нажми «Повторить» позже или выбери другой источник.")
        }
    }

    private func transportError(_ id: String, message: String, resumeData: Data? = nil) {
        tasks[id] = nil
        guard let i = index(id), items[i].state == .downloading else { return }
        if let resumeData, items[i].choice.provider == .collaps, items[i].transferURL == nil {
            try? resumeData.write(to: Self.resumeURL(id))
        }
        fail(id, message)
    }

    private func save() {
        lastSave = Date()
        DiskStore.save(items, "downloads2")
    }
}

extension DownloadCenter: URLSessionDownloadDelegate {
    private nonisolated static func parts(_ task: URLSessionTask) -> (id: String, file: String, offset: Int64)? {
        guard let p = task.taskDescription?.components(separatedBy: "\n"), p.count == 3, let off = Int64(p[2]) else { return nil }
        return (p[0], p[1], off)
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let p = Self.parts(downloadTask) else { return }
        let total = Self.totalSize(downloadTask.response) ?? 0
        let written = p.offset + totalBytesWritten
        Task { @MainActor in self.progress(p.id, written: written, total: total) }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let p = Self.parts(downloadTask) else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        let total = Self.totalSize(downloadTask.response)
        defer { try? FileManager.default.removeItem(at: location) }
        guard status == 206 || status == 200 || status == 416 else {
            Task { @MainActor in self.chunkRejected(p.id, status: status) }
            return
        }
        if status == 200 && p.offset == 0 {
            let part = DownloadCenter.partURL(p.file)
            try? FileManager.default.removeItem(at: part)
            do {
                try FileManager.default.moveItem(at: location, to: part)
            } catch {
                let message = error.localizedDescription
                Task { @MainActor in self.transportError(p.id, message: message) }
                return
            }
        } else if status != 416 {
            let part = DownloadCenter.partURL(p.file)
            if status == 200 { try? FileManager.default.removeItem(at: part) }
            if !FileManager.default.fileExists(atPath: part.path) { FileManager.default.createFile(atPath: part.path, contents: nil) }
            guard let chunk = try? Data(contentsOf: location, options: .mappedIfSafe),
                  let h = try? FileHandle(forWritingTo: part) else {
                Task { @MainActor in self.transportError(p.id, message: "Не удалось записать файл") }
                return
            }
            let size = h.seekToEndOfFile()
            if status == 206, size != UInt64(p.offset) { h.truncateFile(atOffset: UInt64(min(Int64(size), p.offset))) }
            h.write(chunk)
            try? h.close()
        }
        Task { @MainActor in self.chunkFinished(p.id, status: status, total: total) }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let p = Self.parts(task) else { return }
        let ns = error as NSError
        if ns.code == NSURLErrorCancelled { return }
        let resume = ns.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        let message = ns.code == NSURLErrorNotConnectedToInternet ? "Нет интернета. Нажми «Повторить»." : ns.localizedDescription
        Task { @MainActor in self.transportError(p.id, message: message, resumeData: resume) }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            DownloadCenter.backgroundCompletion?()
            DownloadCenter.backgroundCompletion = nil
        }
    }

    private nonisolated static func totalSize(_ response: URLResponse?) -> Int64? {
        guard let http = response as? HTTPURLResponse else { return nil }
        if let range = http.value(forHTTPHeaderField: "Content-Range"), let t = range.split(separator: "/").last, let n = Int64(t) {
            return n
        }
        return http.statusCode == 200 && http.expectedContentLength > 0 ? http.expectedContentLength : nil
    }
}
