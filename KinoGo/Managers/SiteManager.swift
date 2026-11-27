import Foundation
import WebKit
import Combine

// MARK: - JS extraction scripts (raw strings - no Swift escaping needed)

private let kExtractCards = #"""
(function(){
    var r=[],seen={};
    var pats=['article','.short','.news-item','.film-item','.movie-item',
              '.full-box','.item','.card','.poster-item','.video-item'];
    var items=[];
    for(var i=0;i<pats.length;i++){
        var q=document.querySelectorAll(pats[i]);
        if(q.length>2){items=Array.from(q);break;}
    }
    if(items.length<3){
        items=Array.from(document.querySelectorAll('a[href]')).filter(function(a){
            return a.querySelector('img')&&a.href!==location.href&&a.closest('nav')==null;
        });
    }
    items.slice(0,80).forEach(function(el){
        var link=el.tagName==='A'?el:el.querySelector('a[href]');
        if(!link||!link.href||seen[link.href])return;
        var url=link.href;
        if(/\/(page|tag|user|login|search)\//i.test(url)&&!/\d{3,}/.test(url))return;
        if(url===location.href||url.includes('#'))return;
        seen[url]=1;
        var img=el.querySelector('img');
        var src=img?(img.src||img.getAttribute('data-src')||img.getAttribute('data-lazy')||img.getAttribute('data-original')||''):'';
        var titleEl=el.querySelector('h1,h2,h3,.title,.name,[class*="title"],[class*="name"],.caption');
        var title=(titleEl?titleEl.textContent:link.textContent||link.title||'').trim().slice(0,120);
        if(!title||title.length<2)return;
        var rEl=el.querySelector('.rating,.mark,.rate,.imdb,[class*="rating"]');
        var yr=(el.textContent.match(/(19|20)\d{2}/)||[])[0]||'';
        r.push({url:url,title:title,poster:src,rating:rEl?rEl.textContent.trim():'',year:yr});
    });
    return JSON.stringify(r);
})()
"""#

private let kExtractNav = #"""
(function(){
    var r=[],seen={};
    var navEls=document.querySelectorAll('nav a,#nav a,.menu a,.top-menu a,.navigation a,.main-menu a');
    navEls.forEach(function(a){
        var url=a.href;
        if(!url||seen[url]||url===location.href||url.includes('#'))return;
        var text=a.textContent.trim();
        if(!text||text.length<2||text.length>50)return;
        seen[url]=1;
        r.push({name:text,url:url});
    });
    return JSON.stringify(r.slice(0,30));
})()
"""#

private let kExtractDetail = #"""
(function(){
    var d={};
    var h=document.querySelector('h1,.full-title,.movie-title,.film-title');
    d.title=h?h.textContent.trim():document.title;
    var desc=document.querySelector('.full-text,.description,.movie-desc,.synopsis,p.desc,.content p');
    d.desc=desc?desc.textContent.trim().slice(0,600):'';
    var img=document.querySelector('.full-poster img,.poster img,.movie-poster img,[class*="poster"] img');
    d.poster=img?(img.src||img.getAttribute('data-src')||''):'';
    var yr=(document.body.textContent.match(/(19|20)\d{2}/)||[])[0]||'';
    d.year=yr;
    var rat=document.querySelector('.imdb,.rating,.mark,[class*="rating"],[class*="imdb"]');
    d.rating=rat?rat.textContent.trim():'';
    var gen=document.querySelector('.genre,.ganres,.categories,[class*="genre"],[class*="categor"]');
    d.genre=gen?gen.textContent.trim().slice(0,80):'';
    return JSON.stringify(d);
})()
"""#

private let kExtractVideo = #"""
(function(){
    var s=[],seen={};
    function add(url,q,stream){
        if(!url||seen[url]||url==='about:blank'||url.startsWith('javascript'))return;
        seen[url]=1;
        s.push({url:url,quality:q||'Auto',stream:!!stream});
    }
    document.querySelectorAll('video').forEach(function(v){
        add(v.src,'Auto',true);
        v.querySelectorAll('source').forEach(function(src){add(src.src,src.getAttribute('label')||'Auto',true);});
    });
    var html=document.documentElement.innerHTML;
    var pats=[
        /['"](?:file|src)['"]\s*:\s*['"]([^'"]+\.(?:m3u8|mp4)[^'"]*)['"]/g,
        /(?:file|source)\s*=\s*['"]([^'"]+\.(?:m3u8|mp4)[^'"]*)['"]/g,
        /url\s*:\s*['"]([^'"]+\.(?:m3u8|mp4)[^'"]*)['"]/g
    ];
    pats.forEach(function(pat){
        var m;pat.lastIndex=0;
        while((m=pat.exec(html))!==null) add(m[1],'Auto',true);
    });
    document.querySelectorAll('iframe[src]').forEach(function(fr){
        add(fr.src,'Встроенный плеер',false);
    });
    return JSON.stringify(s);
})()
"""#

// MARK: - SiteManager

@MainActor
final class SiteManager: NSObject, ObservableObject {
    static let shared = SiteManager()

    @Published var sections: [SiteSection] = []
    @Published var categories: [SiteCategory] = []
    @Published var isLoading = false
    @Published var error: String?

    private var loader: WKWebView!
    private var pendingCont: CheckedContinuation<String, Error>?
    private var pendingJS: String = ""
    private var cfRetries = 0
    private var executing = false
    private var queue: [(URLRequest, String, CheckedContinuation<String, Error>)] = []

    private override init() {
        super.init()
        let cfg = WKWebViewConfiguration()
        cfg.allowsInlineMediaPlayback = true
        loader = WKWebView(frame: CGRect(x: -1000, y: -1000, width: 375, height: 812),
                           configuration: cfg)
        loader.navigationDelegate = self
        loader.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    }

    // MARK: - Public API

    func loadHome() async {
        isLoading = true
        error = nil
        do {
            let base = URL(string: "https://kinogo-films.vip")!
            let mj = try await run(js: kExtractCards, url: URLRequest(url: base))
            let movies = parseMovies(mj)
            let nj = try await run(js: kExtractNav, url: URLRequest(url: base))
            categories = parseCategories(nj)

            var newSections: [SiteSection] = []
            let histMovies = historySection()
            if !histMovies.isEmpty {
                newSections.append(SiteSection(title: "Продолжить смотреть", movies: histMovies))
            }
            if !movies.isEmpty {
                newSections.append(SiteSection(title: "Новинки", movies: movies))
            }
            sections = newSections
        } catch {
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    func loadCategory(url: String) async throws -> [Movie] {
        guard let u = URL(string: url) else { return [] }
        let json = try await run(js: kExtractCards, url: URLRequest(url: u))
        return parseMovies(json)
    }

    func loadDetail(url: String) async throws -> Movie {
        guard let u = URL(string: url) else { throw SiteError.badURL }
        let json = try await run(js: kExtractDetail, url: URLRequest(url: u))
        guard let data = json.data(using: String.Encoding.utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SiteError.parseError
        }
        return Movie(url: url,
                     title: dict["title"] as? String ?? "",
                     poster: dict["poster"] as? String ?? "",
                     year: dict["year"] as? String ?? "",
                     rating: dict["rating"] as? String ?? "",
                     genre: dict["genre"] as? String ?? "",
                     overview: dict["desc"] as? String ?? "")
    }

    func loadVideoSources(url: String) async throws -> [VideoSource] {
        guard let u = URL(string: url) else { throw SiteError.badURL }
        let json = try await run(js: kExtractVideo, url: URLRequest(url: u))
        guard let data = json.data(using: String.Encoding.utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        return arr.compactMap { d -> VideoSource? in
            guard let url = d["url"] as? String else { return nil }
            return VideoSource(url: url,
                               quality: d["quality"] as? String ?? "Auto",
                               isStream: d["stream"] as? Bool ?? false)
        }
    }

    func search(query: String) async throws -> [Movie] {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? query
        guard let u = URL(string: "https://kinogo-films.vip/?do=search&subaction=search&story=\(encoded)") else {
            return []
        }
        let searchJS = #"""
        (function(q){
            var r=[],seen={};
            document.querySelectorAll('a[href]').forEach(function(a){
                var url=a.href;
                if(!url||seen[url]||url===location.href)return;
                var text=(a.closest('[class*="item"],[class*="card"],[class*="movie"]')?.querySelector('h1,h2,h3,[class*="title"]')?.textContent||a.textContent||'').trim();
                if(!text||text.length<2)return;
                seen[url]=1;
                var img=a.closest('[class*="item"],[class*="card"]')?.querySelector('img')||a.querySelector('img');
                var src=img?(img.src||img.getAttribute('data-src')||''):'';
                r.push({url:url,title:text.slice(0,120),poster:src});
            });
            return JSON.stringify(r.slice(0,40));
        })()
        """#
        let json = try await run(js: searchJS, url: URLRequest(url: u))
        return parseMovies(json)
    }

    // MARK: - Private

    private func run(js: String, url: URLRequest) async throws -> String {
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            if executing {
                queue.append((url, js, cont))
            } else {
                execute(url: url, js: js, cont: cont)
            }
        }
    }

    private func execute(url: URLRequest, js: String, cont: CheckedContinuation<String, Error>) {
        executing = true
        pendingCont = cont
        pendingJS = js
        cfRetries = 0
        loader.load(url)
    }

    private func processQueue() {
        guard !queue.isEmpty else { executing = false; return }
        let (url, js, cont) = queue.removeFirst()
        execute(url: url, js: js, cont: cont)
    }

    private func runPendingJS() {
        guard let cont = pendingCont else { return }
        loader.evaluateJavaScript(pendingJS) { [weak self] result, err in
            guard let self else { return }
            self.pendingCont = nil
            if let err = err {
                cont.resume(throwing: err)
            } else {
                cont.resume(returning: result as? String ?? "[]")
            }
            self.processQueue()
        }
    }

    private func parseMovies(_ json: String) -> [Movie] {
        guard let data = json.data(using: String.Encoding.utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr.compactMap { Movie(dict: $0) }
    }

    private func parseCategories(_ json: String) -> [SiteCategory] {
        guard let data = json.data(using: String.Encoding.utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr.compactMap { d -> SiteCategory? in
            guard let name = d["name"] as? String, let url = d["url"] as? String else { return nil }
            return SiteCategory(name: name, url: url)
        }
    }

    private func historySection() -> [Movie] {
        WatchHistoryManager.shared.entries.prefix(10).map { entry in
            Movie(url: entry.pageURL, title: entry.title)
        }
    }
}

// MARK: - WKNavigationDelegate

extension SiteManager: WKNavigationDelegate {
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            webView.evaluateJavaScript("document.title") { result, _ in
                let title = result as? String ?? ""
                if title.contains("Just a moment") || title.contains("Checking your browser") {
                    if self.cfRetries < 5 {
                        self.cfRetries += 1
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            Task { @MainActor in self.loader.reload() }
                        }
                    } else {
                        self.pendingCont?.resume(throwing: SiteError.cloudflareBlock)
                        self.pendingCont = nil
                        self.processQueue()
                    }
                    return
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    self.runPendingJS()
                }
            }
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor [weak self] in
            self?.pendingCont?.resume(throwing: error)
            self?.pendingCont = nil
            self?.processQueue()
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError error: Error) {
        Task { @MainActor [weak self] in
            self?.pendingCont?.resume(throwing: error)
            self?.pendingCont = nil
            self?.processQueue()
        }
    }
}

// MARK: - Errors

enum SiteError: LocalizedError {
    case badURL, parseError, cloudflareBlock
    var errorDescription: String? {
        switch self {
        case .badURL: return "Неверный URL"
        case .parseError: return "Ошибка разбора данных"
        case .cloudflareBlock: return "Сайт не отвечает. Проверьте интернет."
        }
    }
}
