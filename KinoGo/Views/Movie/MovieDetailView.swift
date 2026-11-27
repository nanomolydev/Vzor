import SwiftUI
import AVKit

struct MovieDetailView: View {
    let movie: Movie
    @State private var detail: Movie?
    @State private var sources: [VideoSource] = []
    @State private var isLoadingDetail = true
    @State private var isLoadingVideo = false
    @State private var showQualityPicker = false
    @State private var showIframePlayer = false
    @State private var iframeURL: String?
    @State private var avItem: PlayerItem?
    @Environment(\.dismiss) var dismiss

    var displayMovie: Movie { detail ?? movie }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {

                    // Poster header
                    posterHeader

                    // Info
                    VStack(alignment: .leading, spacing: 12) {
                        Text(displayMovie.title)
                            .font(.title2.bold())
                            .foregroundStyle(.white)

                        if !displayMovie.year.isEmpty || !displayMovie.rating.isEmpty {
                            HStack(spacing: 12) {
                                if !displayMovie.year.isEmpty {
                                    Label(displayMovie.year, systemImage: "calendar")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                                if !displayMovie.rating.isEmpty {
                                    Label(displayMovie.rating, systemImage: "star.fill")
                                        .font(.subheadline)
                                        .foregroundStyle(.orange)
                                }
                            }
                        }

                        if !displayMovie.genre.isEmpty {
                            Text(displayMovie.genre)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }

                        // Action buttons
                        HStack(spacing: 12) {
                            Button { loadAndPlay() } label: {
                                Label(isLoadingVideo ? "Загрузка..." : "Смотреть",
                                      systemImage: "play.fill")
                                    .font(.headline)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 14)
                                    .background(.blue)
                                    .foregroundStyle(.white)
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                            .disabled(isLoadingVideo)

                            Button { loadAndDownload() } label: {
                                Image(systemName: "arrow.down.circle")
                                    .font(.title2)
                                    .foregroundStyle(.white)
                                    .frame(width: 50, height: 50)
                                    .background(Color.white.opacity(0.1))
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            }
                        }

                        if !displayMovie.overview.isEmpty {
                            Text(displayMovie.overview)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(nil)
                                .padding(.top, 4)
                        }
                    }
                    .padding(16)

                    if isLoadingDetail {
                        HStack { Spacer(); ProgressView().tint(.white); Spacer() }
                            .padding(.top, 8)
                    }

                    Spacer().frame(height: 40)
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(displayMovie.title)
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
        }
        .confirmationDialog("Выберите качество", isPresented: $showQualityPicker, titleVisibility: .visible) {
            ForEach(sources.filter { $0.isStream }) { src in
                Button(src.quality) { play(source: src) }
            }
            Button("Отмена", role: .cancel) {}
        }
        .fullScreenCover(item: $avItem) { item in
            NativePlayerView(url: item.url, movie: displayMovie)
        }
        .sheet(isPresented: $showIframePlayer) {
            if let url = iframeURL {
                IframePlayerView(url: url, title: displayMovie.title)
            }
        }
        .task {
            await loadDetail()
        }
    }

    // MARK: Poster

    private var posterHeader: some View {
        ZStack(alignment: .bottom) {
            AsyncImage(url: URL(string: displayMovie.poster)) { phase in
                switch phase {
                case .success(let img):
                    img.resizable().aspectRatio(contentMode: .fill)
                default:
                    Rectangle().fill(Color.white.opacity(0.07))
                        .overlay(Image(systemName: "film").font(.system(size: 60)).foregroundStyle(.white.opacity(0.2)))
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 340)
            .clipped()

            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 200)
        }
        .frame(height: 340)
    }

    // MARK: Actions

    private func loadDetail() async {
        isLoadingDetail = true
        if let d = try? await SiteManager.shared.loadDetail(url: movie.url) {
            detail = d
        }
        isLoadingDetail = false
    }

    private func loadAndPlay() {
        Task {
            isLoadingVideo = true
            do {
                sources = try await SiteManager.shared.loadVideoSources(url: movie.url)
                let streams = sources.filter { $0.isStream }
                let iframes = sources.filter { !$0.isStream }

                if streams.count > 1 {
                    showQualityPicker = true
                } else if let first = streams.first {
                    play(source: first)
                } else if let first = iframes.first {
                    iframeURL = first.url
                    showIframePlayer = true
                }
            } catch {
                // fallback: open in iframe
                iframeURL = movie.url
                showIframePlayer = true
            }
            isLoadingVideo = false
        }
    }

    private func loadAndDownload() {
        Task {
            isLoadingVideo = true
            let srcs = (try? await SiteManager.shared.loadVideoSources(url: movie.url)) ?? []
            isLoadingVideo = false
            let streams = srcs.filter { $0.isStream }
            guard let first = streams.first else { return }
            let dl = DownloadItem(title: displayMovie.title, videoURL: first.url,
                                  pageURL: movie.url, quality: first.quality)
            DownloadManager.shared.start(dl)
        }
    }

    private func play(source: VideoSource) {
        avItem = PlayerItem(url: source.url)
    }
}

struct PlayerItem: Identifiable {
    let id = UUID()
    let url: String
}

// MARK: - Native AVPlayer

struct NativePlayerView: View {
    let url: String
    let movie: Movie
    @Environment(\.dismiss) var dismiss
    @StateObject private var vm = PlayerViewModel()
    @State private var loaded = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if loaded {
                VideoPlayer(player: vm.player)
                    .ignoresSafeArea()
            } else {
                ProgressView().tint(.white)
            }

            VStack {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title)
                            .foregroundStyle(.white.opacity(0.8))
                            .padding()
                    }
                    Spacer()
                }
                Spacer()
            }
        }
        .statusBar(hidden: true)
        .onAppear {
            guard let avURL = URL(string: url) else { return }
            vm.player.replaceCurrentItem(with: AVPlayerItem(url: avURL))
            if let entry = WatchHistoryManager.shared.entry(for: movie.url),
               entry.currentTime > 5 {
                vm.player.seek(to: CMTime(seconds: entry.currentTime, preferredTimescale: 600))
            }
            vm.player.play()
            loaded = true
            vm.startTracking(pageURL: movie.url, title: movie.title, videoURL: url)
        }
        .onDisappear { vm.stopTracking() }
    }
}

// MARK: - Iframe fallback player

struct IframePlayerView: View {
    let url: String
    let title: String
    @Environment(\.dismiss) var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                BrowserWebView(url: url)
                    .ignoresSafeArea()
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
    }
}

// MARK: - Simple WebView for iframe players

import WebKit

struct BrowserWebView: UIViewRepresentable {
    let url: String

    func makeUIView(context: Context) -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []
        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        wv.backgroundColor = .black
        if let u = URL(string: url) { wv.load(URLRequest(url: u)) }
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
