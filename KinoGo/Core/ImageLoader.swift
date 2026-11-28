import SwiftUI
import UIKit

final class ImageCache {
    static let shared = ImageCache()

    private let memory = NSCache<NSString, UIImage>()
    private let session: URLSession

    private init() {
        memory.countLimit = 400
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = URLCache(memoryCapacity: 30 << 20, diskCapacity: 300 << 20)
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        cfg.httpCookieStorage = .shared
        cfg.httpMaximumConnectionsPerHost = 6
        session = URLSession(configuration: cfg)
    }

    func cached(_ url: String) -> UIImage? { memory.object(forKey: url as NSString) }

    func load(_ url: String) async -> UIImage? {
        if let img = cached(url) { return img }
        guard let u = URL(string: url) else { return nil }
        var req = URLRequest(url: u, timeoutInterval: 20)
        req.setValue(await SiteClient.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue(SiteClient.base + "/", forHTTPHeaderField: "Referer")
        guard let resp = try? await session.data(for: req),
              (resp.1 as? HTTPURLResponse)?.statusCode == 200,
              let img = UIImage(data: resp.0) else { return nil }
        let prepared = await img.byPreparingForDisplay() ?? img
        memory.setObject(prepared, forKey: url as NSString)
        return prepared
    }
}

struct RemoteImage: View {
    let urls: [String]
    var icon = "film"
    @State private var image: UIImage?

    init(_ urls: String?...) {
        self.urls = urls.compactMap { $0 }.filter { !$0.isEmpty }
        _image = State(initialValue: self.urls.lazy.compactMap { ImageCache.shared.cached($0) }.first)
    }

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(Theme.card)
                Image(systemName: icon).font(.system(size: 26)).foregroundStyle(.white.opacity(0.15))
            }
        }
        .clipped()
        .task(id: urls.first) {
            guard image == nil else { return }
            for u in urls {
                if let img = await ImageCache.shared.load(u) {
                    withAnimation(.easeOut(duration: 0.2)) { image = img }
                    return
                }
            }
        }
    }
}
