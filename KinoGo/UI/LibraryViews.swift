import SwiftUI
import WebKit
import UniformTypeIdentifiers

struct SharePayload: Identifiable {
    let id = UUID()
    let urls: [URL]
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct DownloadsView: View {
    @ObservedObject private var downloads = DownloadCenter.shared
    @State private var playback: Playback?
    @State private var share: SharePayload?
    @State private var sendRequest: SendRequest?
    @State private var importing = false
    @State private var importStatus: String?

    struct MediaGroup: Identifiable {
        let media: MediaItem
        let items: [DownloadItem]
        var id: String { media.url }
    }

    private var groups: [MediaGroup] {
        var order: [String] = []
        var map: [String: [DownloadItem]] = [:]
        for item in downloads.items.sorted(by: { $0.added > $1.added }) {
            if map[item.media.url] == nil { order.append(item.media.url) }
            map[item.media.url, default: []].append(item)
        }
        return order.compactMap { url -> MediaGroup? in
            guard let items = map[url], let first = items.first else { return nil }
            let sorted = items.sorted {
                $0.episode.season != $1.episode.season
                    ? $0.episode.season < $1.episode.season
                    : (Int($0.episode.number) ?? 0) < (Int($1.episode.number) ?? 0)
            }
            return MediaGroup(media: first.media, items: sorted)
        }
    }

    var body: some View {
        Group {
            if downloads.items.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "arrow.down.circle").font(.system(size: 54)).foregroundStyle(Theme.secondary)
                    Text("Здесь будут скачанные фильмы и серии").font(.headline)
                    Text("Открой фильм и нажми кнопку загрузки, а у сериала выбери нужные серии. Видео с другого телефона можно получить по Wi-Fi или через AirDrop: сохрани файл в «Файлы» и нажми кнопку импорта слева вверху.")
                        .font(.subheadline).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
                }
                .foregroundStyle(.white)
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    Section {
                        HStack {
                            Label("Загружено \(formatBytes(downloads.usedBytes))", systemImage: "internaldrive")
                            Spacer()
                            if let free = downloads.freeBytes { Text("свободно \(formatBytes(free))").foregroundStyle(Theme.secondary) }
                        }
                        .font(.footnote)
                        .foregroundStyle(.white)
                    }
                    .listRowBackground(Theme.card)
                    ForEach(groups) { group in
                        Section {
                            ForEach(group.items) { item in
                                DownloadRow(item: item)
                                    .contentShape(Rectangle())
                                    .onTapGesture { open(item, in: group.items) }
                                    .swipeActions {
                                        Button(role: .destructive) { downloads.delete(item.id) } label: {
                                            Label("Удалить", systemImage: "trash")
                                        }
                                        if item.state == .done {
                                            Button { sendRequest = SendRequest(items: [item]) } label: {
                                                Label("На телефон", systemImage: "iphone.radiowaves.left.and.right")
                                            }
                                            .tint(Theme.accent)
                                        }
                                    }
                                    .contextMenu {
                                        if item.state == .done {
                                            Button("Отправить на телефон рядом", systemImage: "iphone.radiowaves.left.and.right") {
                                                sendRequest = SendRequest(items: [item])
                                            }
                                            Button("Отправить через AirDrop, Telegram…", systemImage: "square.and.arrow.up") { send([item]) }
                                        }
                                        Button("Удалить", systemImage: "trash", role: .destructive) { downloads.delete(item.id) }
                                    }
                            }
                        } header: {
                            HStack(spacing: 10) {
                                RemoteImage(group.media.poster, group.media.thumb)
                                    .frame(width: 34, height: 51)
                                    .clipShape(RoundedRectangle(cornerRadius: 5))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(group.media.title).font(.headline).foregroundStyle(.white)
                                    Text("\(group.items.count) шт. · \(formatBytes(group.items.reduce(0) { $0 + max($1.total, $1.written) }))")
                                        .font(.caption).foregroundStyle(Theme.secondary)
                                }
                                .textCase(nil)
                                Spacer()
                                Menu {
                                    if group.items.contains(where: { $0.state == .done }) {
                                        Button("Отправить всё на телефон рядом", systemImage: "iphone.radiowaves.left.and.right") {
                                            sendRequest = SendRequest(items: group.items.filter { $0.state == .done })
                                        }
                                        Button("Отправить всё через AirDrop…", systemImage: "square.and.arrow.up") {
                                            send(group.items.filter { $0.state == .done })
                                        }
                                    }
                                    Button("Поставить всё на паузу") { group.items.forEach { downloads.pause($0.id) } }
                                    Button("Продолжить всё") { group.items.forEach { downloads.resume($0.id) } }
                                    Button("Удалить всё", role: .destructive) { downloads.deleteAll(mediaURL: group.media.url) }
                                } label: {
                                    Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(Theme.secondary)
                                }
                                if group.media.url.hasPrefix(SiteClient.base) {
                                    NavigationLink(value: group.media) {
                                        Image(systemName: "chevron.right").foregroundStyle(Theme.secondary)
                                    }
                                }
                            }
                        }
                        .listRowBackground(Theme.card)
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .background(Theme.bg)
        .navigationTitle("Загрузки")
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { importing = true } label: { Image(systemName: "square.and.arrow.down") }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                NavigationLink(value: TransferRoute()) { Image(systemName: "wifi") }
                NavigationLink(value: DiagnosticsRoute()) { Image(systemName: "gearshape") }
            }
        }
        .fullScreenCover(item: $playback) { PlayerView(playback: $0) }
        .sheet(item: $share) { ActivityView(items: $0.urls).ignoresSafeArea() }
        .sheet(item: $sendRequest) { SendToDeviceSheet(request: $0) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.mpeg4Movie, .quickTimeMovie, .movie],
                      allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result, !urls.isEmpty else { return }
            importStatus = "Импортирую \(urls.count)…"
            Task {
                let n = await downloads.importFiles(urls)
                importStatus = n > 0 ? "Добавлено: \(n)" : "Не удалось импортировать"
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                importStatus = nil
            }
        }
        .overlay(alignment: .bottom) {
            if let importStatus {
                Text(importStatus)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 20)
            }
        }
    }

    private func send(_ items: [DownloadItem]) {
        let urls = downloads.exportFiles(items)
        if !urls.isEmpty { share = SharePayload(urls: urls) }
    }

    private func open(_ item: DownloadItem, in items: [DownloadItem]) {
        guard item.state == .done else { return }
        let done = items.filter { $0.state == .done }
        let eps = done.map(\.episode)
        playback = Playback(media: item.media, episodes: eps, start: eps.firstIndex(of: item.episode) ?? 0)
    }
}

struct DownloadRow: View {
    let item: DownloadItem
    @ObservedObject private var downloads = DownloadCenter.shared
    @State private var confirmDelete = false

    private var speed: Double? { downloads.speeds[item.id] }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(item.episode.isMovie ? "Фильм" : item.episode.longLabel).font(.subheadline.weight(.semibold))
                Text(item.label).font(.caption).foregroundStyle(Theme.secondary).lineLimit(1)
                switch item.state {
                case .downloading, .paused:
                    ProgressView(value: item.progress).tint(item.state == .paused ? .gray : Theme.accent)
                    Text(progressLine).font(.caption.monospacedDigit()).foregroundStyle(Theme.secondary).lineLimit(1)
                case .queued:
                    Text(item.written > 0 ? "В очереди · \(formatBytes(item.written)) скачано" : "В очереди")
                        .font(.caption).foregroundStyle(Theme.secondary)
                case .failed:
                    Text(item.errorText ?? "Ошибка").font(.caption).foregroundStyle(.red).lineLimit(2)
                case .done:
                    Text("Готово · \(formatBytes(item.total)) · можно смотреть без интернета")
                        .font(.caption).foregroundStyle(.green).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            switch item.state {
            case .downloading, .queued:
                Button { downloads.pause(item.id) } label: { Image(systemName: "pause.circle.fill").font(.title) }
            case .paused, .failed:
                Button { downloads.resume(item.id) } label: {
                    Image(systemName: item.state == .failed ? "arrow.clockwise.circle.fill" : "play.circle.fill").font(.title)
                }
            case .done:
                Image(systemName: "play.circle.fill").font(.title).foregroundStyle(Theme.accent)
            }
            Button { confirmDelete = true } label: {
                Image(systemName: "trash.circle.fill").font(.title).foregroundStyle(.white.opacity(0.35), .red.opacity(0.9))
            }
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.white)
        .padding(.vertical, 4)
        .confirmationDialog(item.state == .done ? "Удалить скачанный файл?" : "Отменить загрузку и удалить скачанное?",
                            isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { downloads.delete(item.id) }
        }
    }

    private var progressLine: String {
        var parts: [String] = []
        if item.total > 0 {
            parts.append("\(formatBytes(item.written)) из \(formatBytes(item.total))")
            parts.append("\(Int(item.progress * 100))%")
        } else {
            parts.append(formatBytes(item.written))
        }
        if item.state == .paused {
            parts.append("пауза")
        } else if let speed, speed > 0 {
            parts.append("\(formatBytes(Int64(speed)))/с")
            if item.total > item.written {
                parts.append("осталось \(formatMinutes(Double(item.total - item.written) / speed))")
            }
        }
        return parts.joined(separator: " · ")
    }
}

struct HistoryView: View {
    @ObservedObject private var history = WatchHistory.shared
    @State private var confirmClear = false

    var body: some View {
        List {
            ForEach(history.entries) { entry in
                NavigationLink(value: entry.media) {
                    HStack(spacing: 12) {
                        RemoteImage(entry.media.poster, entry.media.thumb)
                            .frame(width: 54, height: 81)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        VStack(alignment: .leading, spacing: 5) {
                            Text(entry.media.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                            if !entry.episode.isMovie {
                                Text(entry.episode.longLabel).font(.caption).foregroundStyle(Theme.secondary)
                            }
                            ProgressView(value: entry.progress).tint(Theme.accent)
                            Text(entry.updated.formatted(.relative(presentation: .named)))
                                .font(.caption2).foregroundStyle(Theme.secondary)
                        }
                    }
                    .foregroundStyle(.white)
                }
                .listRowBackground(Theme.card)
            }
            .onDelete { idx in idx.map { history.entries[$0] }.forEach(history.remove) }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.bg)
        .navigationTitle("История")
        .toolbar {
            if !history.entries.isEmpty {
                Button("Очистить") { confirmClear = true }.foregroundStyle(.red)
            }
        }
        .confirmationDialog("Очистить историю просмотров?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Очистить", role: .destructive) { history.clear() }
        }
    }
}

struct WebPlayerSheet: View {
    let tab: PlayerTab
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            EmbedWebView(url: tab.url)
                .ignoresSafeArea(edges: .bottom)
                .background(Color.black)
                .navigationTitle(tab.source == "trailer" ? "Трейлер" : "Плеер \(tab.name)")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
        }
    }
}

struct EmbedWebView: UIViewRepresentable {
    let url: String

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.isOpaque = false
        wv.backgroundColor = .black
        if let u = URL(string: url) {
            var req = URLRequest(url: u)
            req.setValue(SiteClient.base + "/", forHTTPHeaderField: "Referer")
            wv.load(req)
        }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

struct LoaderHost: UIViewRepresentable {
    let loaders: [PageLoader]
    let verifying: PageLoader?

    func makeUIView(context: Context) -> UIView {
        let v = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        v.isUserInteractionEnabled = false
        v.alpha = 0.01
        v.clipsToBounds = true
        return v
    }

    func updateUIView(_ v: UIView, context: Context) {
        for l in loaders where l !== verifying && l.webView.superview == nil {
            l.webView.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            v.addSubview(l.webView)
        }
    }
}

struct VerificationView: UIViewRepresentable {
    let loader: PageLoader

    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.backgroundColor = .black
        loader.webView.removeFromSuperview()
        loader.webView.translatesAutoresizingMaskIntoConstraints = true
        loader.webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        loader.webView.frame = v.bounds
        v.addSubview(loader.webView)
        return v
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
