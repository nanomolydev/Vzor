import Foundation
import WebKit

private let extractJS = #"""
(function(){
  var t = document.title || '';
  if (/Just a moment|Один момент|Attention Required|Checking your browser/i.test(t) ||
      (document.querySelector('#challenge-error-text,#cf-wrapper,.cf-turnstile,#challenge-form') && !document.querySelector('#dle-content'))) return 'CHALLENGE';
  function abs(u){ if(!u) return ''; try { return new URL(u, location.href).href; } catch(e) { return ''; } }
  function txt(el){ return el ? el.textContent.replace(/\s+/g,' ').trim() : ''; }
  function src(el){ return el ? abs(el.getAttribute('data-media-src') || el.getAttribute('data-src') || el.getAttribute('src')) : ''; }
  function big(u){ return u.replace(/\/uploads\/mini\/[^\/]+\//, '/uploads/mini/fullstory8/'); }
  function rating(s){ var m = (s||'').match(/\d+[.,]\d+/); return m ? m[0].replace(',', '.') : ''; }
  function field(root, label){
    var lines = root.querySelectorAll('.st-line');
    for (var i = 0; i < lines.length; i++) {
      var s = lines[i].querySelector('span');
      if (s && txt(s).indexOf(label) === 0) return txt(lines[i]).slice(txt(s).length).trim();
    }
    return '';
  }
  function split(a){
    var sp = a.querySelector('span'), full = txt(a);
    if (!sp) return [full, ''];
    return [full.replace(txt(sp), '').trim() || full, txt(sp).replace(/[()]/g, '').trim()];
  }
  function fromTitle(a){
    var tt = a.getAttribute('title') || '', m = tt.match(/^(.*?)\s*\(([^)]*)\)\s*$/), th = src(a.querySelector('img'));
    return { url: abs(a.getAttribute('href')), title: m ? m[1] : tt, year: m ? m[2] : '', poster: big(th), thumb: th,
             info: '', genre: '', kp: '', summary: '' };
  }
  var out = { cards: [], carousel: [], next: false, detail: null };
  document.querySelectorAll('article.short').forEach(function(a){
    var h = a.querySelector('h2 a'); if (!h) return;
    var st = split(h), img = a.querySelector('.s-img2 img') || a.querySelector('img.kinogo-lazy-image'), th = src(img), info = '';
    a.querySelectorAll('.st-line').forEach(function(l){
      var s = l.querySelector('span');
      if (!info && s && !/:$/.test(txt(s)) && /сезон|сери/i.test(txt(l))) info = txt(l);
    });
    out.cards.push({ url: abs(h.getAttribute('href')), title: st[0], year: st[1], poster: big(th), thumb: th, info: info,
                     genre: field(a, 'Жанр'), kp: rating(field(a, 'КиноПоиск')), summary: txt(a.querySelector('.st-line.line-clamp')) });
  });
  document.querySelectorAll('a.carousel__item').forEach(function(a){ out.carousel.push(fromTitle(a)); });
  var cur = 1, pm = location.href.match(/\/page\/(\d+)\//), sm = location.href.match(/search_start=(\d+)/);
  if (pm) cur = +pm[1]; if (sm) cur = +sm[1];
  out.next = Array.prototype.some.call(document.querySelectorAll('a[href], a[onclick]'), function(a){
    var h = (a.getAttribute('href') || '') + ' ' + (a.getAttribute('onclick') || '');
    var m = h.match(/\/page\/(\d+)\//) || h.match(/list_submit\((\d+)\)/);
    return m && +m[1] === cur + 1;
  });
  var h1 = document.querySelector('h1');
  if (h1 && document.querySelector('.js-player-tabs, .f-cols')) {
    var s2 = split(h1);
    var d = { title: s2[0], year: s2[1],
      poster: big(src(document.querySelector('.zhzh1 img') || document.querySelector('.f-cols img'))),
      country: field(document, 'Страна'), genre: field(document, 'Жанр'), director: field(document, 'Режиссер'),
      actors: field(document, 'Актеры'), quality: field(document, 'Качество'),
      imdb: rating(field(document, 'IMDb')), kp: rating(field(document, 'КиноПоиск')),
      summary: txt(document.querySelector('.st-desc.clearfix > div') || document.querySelector('.st-desc.clearfix')),
      players: [], related: [] };
    document.querySelectorAll('.js-player-tabs li[data-src]').forEach(function(li){
      d.players.push({ name: txt(li.querySelector('.player-tab-name')) || txt(li),
                       source: li.getAttribute('data-kinogo-source') || 'trailer', url: abs(li.getAttribute('data-src')) });
    });
    document.querySelectorAll('a.rel-item').forEach(function(a){ d.related.push(fromTitle(a)); });
    out.detail = d;
  }
  return JSON.stringify(out);
})()
"""#

private let blockRules = #"""
[
 {"trigger":{"url-filter":".*","resource-type":["image","media","font","style-sheet"]},"action":{"type":"block"}},
 {"trigger":{"url-filter":".*","load-type":["third-party"],"resource-type":["script","raw","document","popup"]},"action":{"type":"block"}},
 {"trigger":{"url-filter":"challenges\\.cloudflare\\.com"},"action":{"type":"ignore-previous-rules"}}
]
"""#

@MainActor
final class PageLoader: NSObject, WKNavigationDelegate {
    let webView: WKWebView
    weak var client: SiteClient?
    private var cont: CheckedContinuation<String, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var verifyTask: Task<Void, Never>?

    init(store: WKWebsiteDataStore) {
        let cfg = WKWebViewConfiguration()
        cfg.websiteDataStore = store
        cfg.allowsInlineMediaPlayback = true
        webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 844), configuration: cfg)
        super.init()
        webView.navigationDelegate = self
    }

    func fetch(_ url: URL) async throws -> String {
        try await withCheckedThrowingContinuation { c in
            cont = c
            webView.load(URLRequest(url: url, timeoutInterval: 30))
            timeoutTask?.cancel()
            timeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                if !Task.isCancelled { self?.finish(.failure(SiteError.timeout)) }
            }
        }
    }

    private func finish(_ result: Result<String, Error>) {
        timeoutTask?.cancel()
        verifyTask?.cancel()
        verifyTask = nil
        guard let c = cont else { return }
        cont = nil
        client?.verificationEnded(self)
        c.resume(with: result)
    }

    private func extract() {
        guard cont != nil else { return }
        webView.evaluateJavaScript(extractJS) { [weak self] res, err in
            guard let self else { return }
            if let s = res as? String {
                if s == "CHALLENGE" {
                    self.waitForChallenge()
                } else {
                    self.client?.syncCookies()
                    self.finish(.success(s))
                }
            } else if let err {
                self.finish(.failure(err))
            }
        }
    }

    private func waitForChallenge() {
        guard verifyTask == nil else { return }
        Diag.log("site", "challenge", ["url": webView.url?.absoluteString ?? ""])
        verifyTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard let self, !Task.isCancelled, self.cont != nil else { return }
            self.client?.requestVerification(self)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in self.extract() }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        Task { @MainActor in self.failed(ns) }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        Task { @MainActor in self.failed(ns) }
    }

    private func failed(_ error: NSError) {
        if error.code == NSURLErrorCancelled || (error.domain == "WebKitErrorDomain" && error.code == 102) { return }
        finish(.failure(error))
    }
}

@MainActor
final class SiteClient: ObservableObject {
    static let shared = SiteClient()
    static let base = "https://kinogo-films.vip"
    static var userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148"

    @Published var verifying: PageLoader?

    let loaders: [PageLoader]
    private var idle: [PageLoader]
    private var waiters: [CheckedContinuation<PageLoader, Never>] = []
    private var cache: [String: (date: Date, page: PageData)] = [:]
    private var ready: Task<Void, Never>?

    private init() {
        let store = WKWebsiteDataStore.default()
        loaders = (0..<3).map { _ in PageLoader(store: store) }
        idle = loaders
        loaders.forEach { $0.client = self }
        ready = Task { await self.prepare() }
    }

    private func prepare() async {
        let list = try? await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "kinogo-block-v1", encodedContentRuleList: blockRules)
        if let list {
            loaders.forEach { $0.webView.configuration.userContentController.add(list) }
        }
        loaders[0].webView.evaluateJavaScript("navigator.userAgent") { res, _ in
            if let ua = res as? String { SiteClient.userAgent = ua }
        }
    }

    func page(_ urlString: String, maxAge: TimeInterval = 900) async throws -> PageData {
        if let hit = cache[urlString], Date().timeIntervalSince(hit.date) < maxAge { return hit.page }
        await ready?.value
        guard let url = URL(string: urlString) else { throw SiteError.badURL }
        let loader = await acquire()
        defer { release(loader) }
        let started = Date()
        let json: String
        do {
            json = try await loader.fetch(url)
        } catch {
            Diag.log("site", "page-failed", ["path": url.path, "error": error.localizedDescription, "ms": Diag.ms(since: started)])
            throw error
        }
        Diag.log("site", "page", ["path": url.path, "bytes": json.count, "ms": Diag.ms(since: started)])
        let page = try JSONDecoder().decode(PageData.self, from: Data(json.utf8))
        cache[urlString] = (Date(), page)
        return page
    }

    func home() async throws -> PageData { try await page(Self.base + "/") }

    func category(_ path: String, page n: Int) async throws -> PageData {
        try await page(Self.base + path + (n > 1 ? "page/\(n)/" : ""))
    }

    func search(_ query: String, page n: Int) async throws -> PageData {
        let q = query.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? query
        return try await page(Self.base + "/index.php?do=search&subaction=search&search_start=\(n)&full_search=0&result_from=\((n - 1) * 10 + 1)&story=\(q)")
    }

    func detail(_ url: String) async throws -> MediaDetail {
        guard let d = try await page(url).detail else { throw SiteError.blocked }
        return d
    }

    private func acquire() async -> PageLoader {
        if let l = idle.popLast() { return l }
        return await withCheckedContinuation { waiters.append($0) }
    }

    private func release(_ l: PageLoader) {
        if waiters.isEmpty { idle.append(l) } else { waiters.removeFirst().resume(returning: l) }
    }

    func requestVerification(_ l: PageLoader) {
        Diag.log("site", "verification-shown")
        if verifying == nil { verifying = l }
    }

    func verificationEnded(_ l: PageLoader) {
        if verifying === l { verifying = nil }
    }

    func syncCookies() {
        WKWebsiteDataStore.default().httpCookieStore.getAllCookies { cookies in
            for c in cookies where c.domain.contains("kinogo") { HTTPCookieStorage.shared.setCookie(c) }
        }
    }
}
