import Foundation
import Combine

class DownloadManager: NSObject, ObservableObject {
    static let shared = DownloadManager()

    @Published var downloads: [DownloadItem] = []

    private var tasks: [UUID: URLSessionDownloadTask] = [:]
    private var urlSession: URLSession!
    private let key = "downloads_v1"
    private let downloadsDir: URL

    var activeCount: Int { downloads.filter { $0.status == .downloading }.count }

    override private init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        downloadsDir = docs.appendingPathComponent("KinoGoDownloads")
        super.init()
        try? FileManager.default.createDirectory(at: downloadsDir, withIntermediateDirectories: true)
        let cfg = URLSessionConfiguration.background(withIdentifier: "com.kinogo.dl")
        cfg.isDiscretionary = false
        cfg.sessionSendsLaunchEvents = true
        urlSession = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        load()
    }

    func start(_ item: DownloadItem) {
        guard let url = URL(string: item.videoURL) else { return }
        var newItem = item
        newItem.status = .downloading
        upsert(newItem)
        let task = urlSession.downloadTask(with: url)
        task.taskDescription = item.id.uuidString
        tasks[item.id] = task
        task.resume()
    }

    func pause(id: UUID) {
        tasks[id]?.cancel()
        tasks.removeValue(forKey: id)
        setStatus(id: id, status: .paused)
    }

    func resume(id: UUID) {
        guard let item = downloads.first(where: { $0.id == id }) else { return }
        var updated = item
        updated.status = .pending
        upsert(updated)
        start(updated)
    }

    func delete(id: UUID) {
        tasks[id]?.cancel()
        tasks.removeValue(forKey: id)
        if let item = downloads.first(where: { $0.id == id }), let path = item.localPath {
            try? FileManager.default.removeItem(atPath: path)
        }
        DispatchQueue.main.async {
            self.downloads.removeAll { $0.id == id }
            self.save()
        }
    }

    func localURL(for item: DownloadItem) -> URL? {
        guard let path = item.localPath else { return nil }
        let url = URL(fileURLWithPath: path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func upsert(_ item: DownloadItem) {
        DispatchQueue.main.async {
            if let idx = self.downloads.firstIndex(where: { $0.id == item.id }) {
                self.downloads[idx] = item
            } else {
                self.downloads.insert(item, at: 0)
            }
            self.save()
        }
    }

    private func setStatus(id: UUID, status: DownloadStatus, progress: Double? = nil) {
        DispatchQueue.main.async {
            guard let idx = self.downloads.firstIndex(where: { $0.id == id }) else { return }
            self.downloads[idx].status = status
            if let p = progress { self.downloads[idx].progress = p }
            self.save()
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(downloads) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    private func load() {
        guard let data = UserDefaults.standard.data(forKey: key),
              let saved = try? JSONDecoder().decode([DownloadItem].self, from: data) else { return }
        downloads = saved.map {
            var i = $0
            if i.status == .downloading { i.status = .paused }
            return i
        }
    }
}

extension DownloadManager: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let idStr = downloadTask.taskDescription,
              let id = UUID(uuidString: idStr),
              let item = downloads.first(where: { $0.id == id }) else { return }

        let ext = URL(string: item.videoURL)?.pathExtension.isEmpty == false
            ? URL(string: item.videoURL)!.pathExtension : "mp4"
        let dest = downloadsDir.appendingPathComponent("\(id.uuidString).\(ext)")

        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.moveItem(at: location, to: dest)
            DispatchQueue.main.async {
                guard let idx = self.downloads.firstIndex(where: { $0.id == id }) else { return }
                self.downloads[idx].localPath = dest.path
                self.downloads[idx].status = .completed
                self.downloads[idx].progress = 1.0
                self.save()
            }
        } catch {
            setStatus(id: id, status: .failed)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let idStr = downloadTask.taskDescription,
              let id = UUID(uuidString: idStr) else { return }
        let progress = totalBytesExpectedToWrite > 0
            ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        DispatchQueue.main.async {
            guard let idx = self.downloads.firstIndex(where: { $0.id == id }) else { return }
            self.downloads[idx].progress = progress
            self.downloads[idx].downloadedSize = totalBytesWritten
            self.downloads[idx].fileSize = totalBytesExpectedToWrite
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error,
              let idStr = task.taskDescription,
              let id = UUID(uuidString: idStr) else { return }
        let ns = error as NSError
        if ns.code != NSURLErrorCancelled {
            setStatus(id: id, status: .failed)
        }
    }
}
