import SwiftUI
import WebKit
import Combine

struct DetectedVideo {
    var url: String
    var pageURL: String
    var title: String
    var qualities: [String: String] = [:]
}

// MARK: - Coordinator

final class BrowserCoordinator: NSObject, ObservableObject, WKNavigationDelegate,
                                  WKScriptMessageHandler, WKUIDelegate {

    @Published var pageTitle: String = "KinoGo"
    @Published var isLoading: Bool = false
    @Published var canGoBack: Bool = false
    @Published var canGoForward: Bool = false
    @Published var detectedVideo: DetectedVideo?
    @Published var hasVideo: Bool = false

    weak var webView: WKWebView?
    private var currentPageURL: String = ""
    private var resumedPages: Set<String> = []

    static let jsInjection = """
(function() {
    if (window._kinogoReady) return;
    window._kinogoReady = true;

    function post(handler, data) {
        try { window.webkit.messageHandlers[handler].postMessage(data); } catch(e) {}
    }

    function reportVideo(url, title) {
        if (!url || typeof url !== 'string') return;
        if (!url.match(/\\.(m3u8|mp4|mkv|webm)(\\?|$)/i) && !url.includes('/hls/') &&
            !url.includes('/stream') && !url.includes('playlist')) return;
        post('videoDetected', { url: url, pageUrl: window.location.href, title: title || document.title });
    }

    function attachVideo(v) {
        if (v._kg) return; v._kg = true;
        var timer = null;
        v.addEventListener('play', function() {
            var src = v.currentSrc || v.src;
            if (src) reportVideo(src, document.title);
            if (v.duration > 0) post('progress', { t: v.currentTime, d: v.duration, url: src });
            if (timer) clearInterval(timer);
            timer = setInterval(function() {
                if (!v.paused && v.duration > 0)
                    post('progress', { t: v.currentTime, d: v.duration, url: v.currentSrc || v.src,
                                       page: window.location.href, title: document.title });
            }, 8000);
        });
        v.addEventListener('pause', function() {
            if (v.duration > 0)
                post('progress', { t: v.currentTime, d: v.duration, url: v.currentSrc || v.src,
                                   page: window.location.href, title: document.title });
        });
        v.addEventListener('ended', function() { if (timer) clearInterval(timer); });
        if (v.currentSrc || v.src) reportVideo(v.currentSrc || v.src, document.title);
    }

    new MutationObserver(function() {
        document.querySelectorAll('video').forEach(attachVideo);
    }).observe(document.documentElement, { childList: true, subtree: true });
    document.querySelectorAll('video').forEach(attachVideo);

    var _xhrOpen = XMLHttpRequest.prototype.open;
    XMLHttpRequest.prototype.open = function(m, url) {
        if (typeof url === 'string' && url.match(/\\.(m3u8|mp4)(\\?|$)/i))
            reportVideo(url, document.title);
        return _xhrOpen.apply(this, arguments);
    };

    var _fetch = window.fetch;
    window.fetch = function(input, init) {
        var url = typeof input === 'string' ? input : (input && input.url) || '';
        if (url.match(/\\.(m3u8|mp4)(\\?|$)/i)) reportVideo(url, document.title);
        return _fetch.apply(this, arguments);
    };

    document.addEventListener('change', function(e) {
        if (!e.target || e.target.tagName !== 'SELECT') return;
        var q = {};
        Array.from(e.target.options).forEach(function(o) {
            if (o.value && o.value.match(/\\.(m3u8|mp4)/i)) q[o.text.trim()] = o.value;
        });
        if (Object.keys(q).length) post('qualities', { qualities: q, page: window.location.href });
    });
})();
"""

    func setupWebView() -> WKWebView {
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        cfg.mediaTypesRequiringUserActionForPlayback = []

        let contentController = WKUserContentController()
        let script = WKUserScript(source: BrowserCoordinator.jsInjection,
                                  injectionTime: .atDocumentStart,
                                  forMainFrameOnly: false)
        contentController.addUserScript(script)
        contentController.add(self, name: "videoDetected")
        contentController.add(self, name: "progress")
        contentController.add(self, name: "qualities")
        cfg.userContentController = contentController

        let wv = WKWebView(frame: .zero, configuration: cfg)
        wv.navigationDelegate = self
        wv.uiDelegate = self
        wv.allowsBackForwardNavigationGestures = true
        wv.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        self.webView = wv
        return wv
    }

    func load(url: URL = URL(string: "https://kinogo-films.vip")!) {
        webView?.load(URLRequest(url: url))
    }

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() {
        if isLoading { webView?.stopLoading() } else { webView?.reload() }
    }

    // MARK: WKScriptMessageHandler
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        switch message.name {
        case "videoDetected":
            if let url = body["url"] as? String {
                let title = pageTitle
                let page = currentPageURL
                DispatchQueue.main.async {
                    if self.detectedVideo == nil || self.detectedVideo?.url != url {
                        self.detectedVideo = DetectedVideo(url: url, pageURL: page, title: title)
                        withAnimation { self.hasVideo = true }
                    }
                }
            }
        case "progress":
            if let t = body["t"] as? Double, let d = body["d"] as? Double, !currentPageURL.isEmpty {
                let page = currentPageURL
                if !resumedPages.contains(page) {
                    resumedPages.insert(page)
                    if let saved = WatchHistoryManager.shared.entry(for: page),
                       saved.currentTime > 10, t < 5, saved.currentTime < d - 30 {
                        let js = "document.querySelectorAll('video').forEach(function(v){v.currentTime=\(saved.currentTime);});"
                        webView?.evaluateJavaScript(js, in: message.frameInfo, in: .page, completionHandler: nil)
                        return
                    }
                }
                WatchHistoryManager.shared.update(pageURL: page, title: pageTitle,
                                                  videoURL: body["url"] as? String,
                                                  currentTime: t, duration: d)
            }
        case "qualities":
            if let q = body["qualities"] as? [String: String] {
                DispatchQueue.main.async {
                    self.detectedVideo?.qualities = q
                }
            }
        default: break
        }
    }

    // MARK: WKNavigationDelegate
    func webView(_ webView: WKWebView, didStartProvisionalNavigation _: WKNavigation!) {
        isLoading = true
        hasVideo = false
        detectedVideo = nil
        currentPageURL = webView.url?.absoluteString ?? ""
        resumedPages.remove(currentPageURL)
    }

    func webView(_ webView: WKWebView, didFinish _: WKNavigation!) {
        isLoading = false
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        pageTitle = webView.title?.isEmpty == false ? webView.title! : "KinoGo"
        currentPageURL = webView.url?.absoluteString ?? ""
    }

    func webView(_ webView: WKWebView, didFail _: WKNavigation!, withError _: Error) {
        isLoading = false
    }

    // Allow new windows to open in same webview
    func webView(_ webView: WKWebView, createWebViewWith _: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures _: WKWindowFeatures) -> WKWebView? {
        if action.targetFrame == nil { webView.load(action.request) }
        return nil
    }
}

// MARK: - WebView Representable

struct WebViewRepresentable: UIViewRepresentable {
    @ObservedObject var coordinator: BrowserCoordinator

    func makeUIView(context: Context) -> WKWebView {
        let wv = coordinator.setupWebView()
        coordinator.load()
        return wv
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
    func makeCoordinator() -> BrowserCoordinator { coordinator }
}

// MARK: - Download Sheet

struct DownloadSheet: View {
    let video: DetectedVideo
    @Environment(\.dismiss) var dismiss

    private var qualities: [(label: String, url: String)] {
        if video.qualities.isEmpty {
            return [("Авто", video.url)]
        }
        return video.qualities
            .sorted { $0.key > $1.key }
            .map { (label: $0.key, url: $0.value) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(video.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(video.pageURL)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Section("Качество") {
                    ForEach(qualities, id: \.url) { item in
                        Button {
                            let dl = DownloadItem(title: video.title, videoURL: item.url,
                                                  pageURL: video.pageURL, quality: item.label)
                            DownloadManager.shared.start(dl)
                            dismiss()
                        } label: {
                            Label(item.label, systemImage: "arrow.down.circle")
                        }
                    }
                }
            }
            .navigationTitle("Скачать")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
        }
    }
}

// MARK: - BrowserView

struct BrowserView: View {
    @StateObject private var coordinator = BrowserCoordinator()
    @State private var showDownload = false

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                WebViewRepresentable(coordinator: coordinator)
                    .ignoresSafeArea(edges: .bottom)

                if coordinator.hasVideo {
                    Button { showDownload = true } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.down.circle.fill")
                            Text("Скачать")
                                .fontWeight(.semibold)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .background(.blue)
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                        .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
                    }
                    .padding(.bottom, 12)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .animation(.spring(), value: coordinator.hasVideo)
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 4) {
                        if coordinator.isLoading {
                            ProgressView().scaleEffect(0.7)
                        }
                        Text(coordinator.pageTitle)
                            .font(.headline)
                            .lineLimit(1)
                    }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    HStack(spacing: 0) {
                        Button { coordinator.goBack() } label: {
                            Image(systemName: "chevron.left")
                                .padding(.horizontal, 4)
                        }
                        .disabled(!coordinator.canGoBack)
                        Button { coordinator.goForward() } label: {
                            Image(systemName: "chevron.right")
                                .padding(.horizontal, 4)
                        }
                        .disabled(!coordinator.canGoForward)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { coordinator.reload() } label: {
                        Image(systemName: coordinator.isLoading ? "xmark" : "arrow.clockwise")
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .openURL)) { note in
            if let url = note.userInfo?["url"] as? URL { coordinator.load(url: url) }
        }
        .sheet(isPresented: $showDownload) {
            if let v = coordinator.detectedVideo {
                DownloadSheet(video: v).presentationDetents([.medium])
            }
        }
    }
}
