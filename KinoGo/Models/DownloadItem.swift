import Foundation

enum DownloadStatus: String, Codable {
    case pending, downloading, paused, completed, failed
}

struct DownloadItem: Codable, Identifiable {
    let id: UUID
    var title: String
    var videoURL: String
    var pageURL: String
    var quality: String
    var status: DownloadStatus
    var progress: Double
    var localPath: String?
    var fileSize: Int64
    var downloadedSize: Int64
    var createdAt: Date

    init(id: UUID = UUID(), title: String, videoURL: String, pageURL: String, quality: String = "Auto") {
        self.id = id
        self.title = title
        self.videoURL = videoURL
        self.pageURL = pageURL
        self.quality = quality
        self.status = .pending
        self.progress = 0
        self.localPath = nil
        self.fileSize = 0
        self.downloadedSize = 0
        self.createdAt = Date()
    }

    var fileSizeString: String {
        fileSize > 0 ? ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file) : "неизвестно"
    }

    var downloadedSizeString: String {
        ByteCountFormatter.string(fromByteCount: downloadedSize, countStyle: .file)
    }
}
