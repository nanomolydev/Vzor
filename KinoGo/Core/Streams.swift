import Foundation
import AVFoundation
import Network

enum Net {
    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    static func headers(_ provider: Provider) -> [String: String] {
        ["User-Agent": ua, "Referer": provider.referer]
    }

    static func asset(_ url: URL, _ provider: Provider?) -> AVURLAsset {
        guard !url.isFileURL, let provider else { return AVURLAsset(url: url) }
        return AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers(provider)])
    }

    static func html(_ urlString: String, referer: String = "https://kinogo-films.vip/") async throws -> String {
        guard let url = URL(string: urlString) else { throw SiteError.badURL }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue(referer, forHTTPHeaderField: "Referer")
        let started = Date()
        let result: (Data, URLResponse)
        do {
            result = try await URLSession.shared.data(for: req)
        } catch {
            Diag.log("http", "error", ["host": url.host ?? "", "error": (error as NSError).localizedDescription,
                                        "code": (error as NSError).code, "ms": Diag.ms(since: started)])
            throw error
        }
        let status = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
        let text = String(decoding: result.0, as: UTF8.self)
        Diag.log("http", "get", ["host": url.host ?? "", "status": status, "bytes": result.0.count, "ms": Diag.ms(since: started)])
        guard status == 200 else {
            Diag.sample("http-\(url.host ?? "")-\(status)", text, limit: 3000)
            throw SiteError.blocked
        }
        return text
    }

    static func reachable(_ urlString: String, _ provider: Provider) async -> Bool {
        guard let url = URL(string: urlString) else { return false }
        var req = URLRequest(url: url, timeoutInterval: 7)
        headers(provider).forEach { req.setValue($1, forHTTPHeaderField: $0) }
        req.setValue("bytes=0-2047", forHTTPHeaderField: "Range")
        guard let resp = try? await URLSession.shared.data(for: req),
              let code = (resp.1 as? HTTPURLResponse)?.statusCode else { return false }
        return (200..<300).contains(code)
    }

    static func contentLength(_ urlString: String, _ provider: Provider) async -> Int64? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        headers(provider).forEach { req.setValue($1, forHTTPHeaderField: $0) }
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        guard let resp = try? await URLSession.shared.data(for: req),
              let http = resp.1 as? HTTPURLResponse else { return nil }
        if let range = http.value(forHTTPHeaderField: "Content-Range"), let total = range.split(separator: "/").last {
            return Int64(total)
        }
        return http.expectedContentLength > 1 ? http.expectedContentLength : nil
    }
}

enum Text2 {
    static func block(in s: String, after key: String, open: Character, close: Character) -> String? {
        guard let k = s.range(of: key), let start = s[k.upperBound...].firstIndex(of: open) else { return nil }
        var depth = 0
        var quote: Character?
        var escaped = false
        var i = start
        while i < s.endIndex {
            let c = s[i]
            if let q = quote {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == q { quote = nil }
            } else if c == "\"" {
                quote = c
            } else if c == open {
                depth += 1
            } else if c == close {
                depth -= 1
                if depth == 0 { return String(s[start...i]) }
            }
            i = s.index(after: i)
        }
        return nil
    }

    static func matches(_ pattern: String, in s: String) -> [[String]] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { m in
            (1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : ns.substring(with: m.range(at: $0)) }
        }
    }

    static func first(_ pattern: String, in s: String) -> String? { matches(pattern, in: s).first?.first }

    static func unescapeJSON(_ s: String) -> String {
        (try? JSONDecoder().decode(String.self, from: Data("\"\(s)\"".utf8))) ?? s
    }

    static func stripTags(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

enum CollapsClient {
    static func load(embed: String) async throws -> [Episode] {
        let html = try await Net.html(embed)
        do {
            let eps = try parse(html, embed: embed)
            let first = eps.first?.sources.first
            Diag.log("collaps", "parsed", ["embed": embed, "episodes": eps.count, "movie": eps.first?.isMovie ?? false,
                                           "audio": first?.audioNames ?? [], "download": first?.download != nil,
                                           "tokenFound": token(in: html) != nil])
            let call = html.range(of: "makePlayer({").map { String(html[$0.lowerBound...]) } ?? ""
            Diag.sample("collaps-\(embed.split(separator: "/").last ?? "")", String(call.prefix(6000)))
            return eps
        } catch {
            Diag.log("collaps", "parse-failed", ["embed": embed, "bytes": html.count])
            Diag.sample("collaps-failed-\(embed.split(separator: "/").last ?? "")", html, limit: 8000)
            throw error
        }
    }

    static func parse(_ html: String, embed: String) throws -> [Episode] {
        let token = token(in: html)
        let call = html.range(of: "makePlayer({").map { String(html[$0.lowerBound...]) } ?? html

        if let arr = Text2.block(in: call, after: "seasons:", open: "[", close: "]"),
           let raw = try? JSONDecoder().decode([RawSeason].self, from: Data(arr.utf8)) {
            let eps = raw.flatMap { s in s.episodes.compactMap { $0.make(season: s.season, token: token, embed: embed) } }
            if !eps.isEmpty { return eps }
        }

        guard let src = Text2.block(in: call, after: "source:", open: "{", close: "}"),
              let hls = Text2.first(#"hls:\s*"([^"]+)""#, in: src) else { throw SiteError.noStream }
        let audio = Text2.block(in: src, after: "audio:", open: "{", close: "}")
            .flatMap { try? JSONDecoder().decode(RawAudio.self, from: Data($0.utf8)) }?.names ?? []
        let title = Text2.first(#"title:\s*"([^"]*)""#, in: call).map(Text2.unescapeJSON) ?? ""
        let download = Text2.first(#"download:\s*"([^"]+)""#, in: html).map(Text2.unescapeJSON)
        let source = EpisodeSource(provider: .collaps, embed: embed, hls: withToken(Text2.unescapeJSON(hls), token),
                                   download: download.map { downloadWithToken($0, token) }, audioNames: audio, dubs: [])
        return [Episode(season: 0, number: "1", title: title, duration: 0, poster: nil, sources: [source])]
    }

    static func withToken(_ url: String, _ token: String?) -> String {
        guard let token else { return url }
        return url + "&" + token
    }

    static func downloadWithToken(_ url: String, _ token: String?) -> String {
        guard let token, var comps = URLComponents(string: url), var items = comps.percentEncodedQueryItems,
              let i = items.firstIndex(where: { $0.name == "m" }) else { return url }
        items[i].value = (items[i].value ?? "") + "%26" + token
        comps.percentEncodedQueryItems = items
        return comps.url?.absoluteString ?? url
    }

    static func token(in html: String) -> String? {
        guard let name = Text2.first(#"o\[k\]\+='&'\+(\w+)"#, in: html) else { return nil }
        return Text2.matches(NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*"([^"]+)""#, in: html).last?.first
    }
}

private struct RawAudio: Decodable {
    let names: [String]
}

private struct RawSeason: Decodable {
    let season: Int
    let episodes: [RawEpisode]

    enum K: String, CodingKey { case season, episodes }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        if let i = try? c.decode(Int.self, forKey: .season) {
            season = i
        } else {
            season = Int((try? c.decode(String.self, forKey: .season)) ?? "") ?? 1
        }
        episodes = (try? c.decode([RawEpisode].self, forKey: .episodes)) ?? []
    }
}

private struct RawEpisode: Decodable {
    let episode: String?
    let hls: String?
    let download: String?
    let duration: Double?
    let title: String?
    let poster: String?
    let audio: RawAudio?

    enum K: String, CodingKey { case episode, hls, download, duration, title, poster, audio }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        if let s = try? c.decode(String.self, forKey: .episode) {
            episode = s
        } else if let i = try? c.decode(Int.self, forKey: .episode) {
            episode = String(i)
        } else {
            episode = nil
        }
        hls = try? c.decode(String.self, forKey: .hls)
        download = try? c.decode(String.self, forKey: .download)
        duration = try? c.decode(Double.self, forKey: .duration)
        title = try? c.decode(String.self, forKey: .title)
        poster = try? c.decode(String.self, forKey: .poster)
        audio = try? c.decode(RawAudio.self, forKey: .audio)
    }

    func make(season: Int, token: String?, embed: String) -> Episode? {
        guard let hls, let episode else { return nil }
        let source = EpisodeSource(provider: .collaps, embed: embed, hls: CollapsClient.withToken(hls, token),
                                   download: download.map { CollapsClient.downloadWithToken($0, token) },
                                   audioNames: audio?.names ?? [], dubs: [])
        return Episode(season: season, number: episode, title: "\(episode) серия", duration: duration ?? 0,
                       poster: poster, sources: [source])
    }
}

enum IPv4HTTP {
    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private var cont: CheckedContinuation<Data, Error>?

        init(_ c: CheckedContinuation<Data, Error>) { cont = c }

        func append(_ d: Data) { lock.lock(); data.append(d); lock.unlock() }

        func finish(_ error: Error?) {
            lock.lock()
            let c = cont
            cont = nil
            let d = data
            lock.unlock()
            guard let c else { return }
            if let error, d.isEmpty { c.resume(throwing: error) } else { c.resume(returning: d) }
        }
    }

    static func get(_ url: URL, headers: [String: String]) async throws -> String {
        guard let host = url.host else { throw SiteError.badURL }
        let params = NWParameters(tls: NWProtocolTLS.Options(), tcp: NWProtocolTCP.Options())
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let conn = NWConnection(host: NWEndpoint.Host(host), port: 443, using: params)
        var path = url.path.isEmpty ? "/" : url.path
        if let q = url.query { path += "?" + q }
        var request = "GET \(path) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\nAccept-Encoding: identity\r\nAccept: text/html,*/*\r\n"
        headers.forEach { request += "\($0): \($1)\r\n" }
        request += "\r\n"
        let payload = Data(request.utf8)

        let raw: Data = try await withCheckedThrowingContinuation { cont in
            let box = Collector(cont)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: payload, completion: .contentProcessed { if let e = $0 { box.finish(e) } })
                    receive(conn, box)
                case .failed(let e), .waiting(let e):
                    box.finish(e)
                default:
                    break
                }
            }
            conn.start(queue: .global())
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) { box.finish(SiteError.timeout) }
        }
        conn.cancel()
        return try decode(raw)
    }

    private static func receive(_ conn: NWConnection, _ box: Collector) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, done, error in
            if let data { box.append(data) }
            if done || error != nil { box.finish(error) } else { receive(conn, box) }
        }
    }

    private static func decode(_ raw: Data) throws -> String {
        guard let sep = raw.range(of: Data("\r\n\r\n".utf8)) else { throw SiteError.blocked }
        let head = String(decoding: raw[..<sep.lowerBound], as: UTF8.self)
        guard head.hasPrefix("HTTP/1.1 200") || head.hasPrefix("HTTP/1.0 200") else { throw SiteError.blocked }
        var body = Data(raw[sep.upperBound...])
        if head.lowercased().contains("transfer-encoding: chunked") {
            var out = Data()
            var i = body.startIndex
            while let lineEnd = body[i...].range(of: Data("\r\n".utf8)) {
                let sizeLine = String(decoding: body[i..<lineEnd.lowerBound], as: UTF8.self)
                guard let size = Int(sizeLine.split(separator: ";").first ?? "", radix: 16), size > 0 else { break }
                let start = lineEnd.upperBound
                let end = body.index(start, offsetBy: size, limitedBy: body.endIndex) ?? body.endIndex
                out.append(body[start..<end])
                i = body.index(end, offsetBy: 2, limitedBy: body.endIndex) ?? body.endIndex
            }
            body = out
        }
        return String(decoding: body, as: UTF8.self)
    }
}

enum KinotonClient {
    static func load(embed: String) async throws -> [Episode] {
        let html: String
        let started = Date()
        var v4error = ""
        var fetched: String?
        if let url = URL(string: embed) {
            do {
                fetched = try await IPv4HTTP.get(url, headers: ["User-Agent": Net.ua, "Referer": "https://kinogo-films.vip/"])
            } catch {
                v4error = (error as NSError).localizedDescription
            }
        }
        if let fetched, fetched.contains("window.options") {
            html = fetched
            Diag.log("kinoton", "ipv4-fetch", ["ok": true, "bytes": fetched.count, "ms": Diag.ms(since: started)])
        } else {
            Diag.log("kinoton", "ipv4-fetch", ["ok": false, "error": v4error, "ms": Diag.ms(since: started)])
            html = try await Net.html(embed)
        }
        guard let opts = Text2.block(in: html, after: "window.options =", open: "{", close: "}"),
              let obj = try JSONSerialization.jsonObject(with: Data(opts.utf8)) as? [String: Any],
              let file = obj["file"] as? String,
              let raw = Data(base64Encoded: file), raw.count > 40 else { throw SiteError.noStream }
        let bytes = [UInt8](raw)
        let key = Array(bytes[0..<40])
        let body = bytes[40...].enumerated().map { $0.element ^ key[$0.offset % 40] }
        guard let list = try JSONSerialization.jsonObject(with: Data(body)) as? [[String: Any]] else { throw SiteError.noStream }

        let isSeries = (list.first?["folder"] as? [[String: Any]])?.first?["folder"] != nil
        if !isSeries {
            let dubs = makeDubs(list)
            guard !dubs.isEmpty else { throw SiteError.noStream }
            let duration = list.compactMap { $0["duration"] as? Double }.first ?? 0
            let source = EpisodeSource(provider: .kinoton, embed: embed, hls: nil, download: nil, audioNames: [], dubs: dubs)
            Diag.log("kinoton", "parsed", ["embed": embed, "movie": true, "dubs": dubs.map(\.name),
                                           "heights": dubs.first?.variants.map(\.height) ?? []])
            return [Episode(season: 0, number: "1", title: "", duration: duration, poster: nil, sources: [source])]
        }

        var result: [Episode] = []
        for (si, season) in list.enumerated() {
            let sNum = number(season["title"] as? String) ?? (si + 1)
            for (ei, ep) in ((season["folder"] as? [[String: Any]]) ?? []).enumerated() {
                let eNum = number(ep["title"] as? String) ?? (ei + 1)
                let folder = (ep["folder"] as? [[String: Any]]) ?? []
                let dubs = makeDubs(folder)
                guard !dubs.isEmpty else { continue }
                let duration = folder.compactMap { $0["duration"] as? Double }.first ?? 0
                let source = EpisodeSource(provider: .kinoton, embed: embed, hls: nil, download: nil, audioNames: [], dubs: dubs)
                result.append(Episode(season: sNum, number: String(eNum), title: "\(eNum) серия", duration: duration,
                                      poster: nil, sources: [source]))
            }
        }
        let dubs = result.first?.sources.first?.dubs ?? []
        Diag.log("kinoton", "parsed", ["embed": embed, "movie": false, "episodes": result.count, "dubs": dubs.map(\.name),
                                       "heights": dubs.first?.variants.map(\.height) ?? []])
        return result
    }

    private static func number(_ title: String?) -> Int? {
        title.flatMap { Text2.first(#"(\d+)"#, in: $0) }.flatMap { Int($0) }
    }

    private static func makeDubs(_ items: [[String: Any]]) -> [Dub] {
        var seen: [String: Int] = [:]
        return items.compactMap { item -> Dub? in
            guard let file = item["file"] as? String else { return nil }
            var name = Text2.stripTags(item["title"] as? String ?? "Озвучка")
            if name.isEmpty { name = "Озвучка" }
            seen[name, default: 0] += 1
            if let n = seen[name], n > 1 { name += " \(n)" }
            let variants = Text2.matches(#"\[([^\]]+)\]([^,\[]+)"#, in: file).compactMap { m -> StreamVariant? in
                guard m.count == 2, let h = Text2.first(#"(\d{3,4})"#, in: m[0]).flatMap({ Int($0) }) else { return nil }
                let urls = m[1].components(separatedBy: " or ").map { $0.trimmingCharacters(in: .whitespaces) }
                guard let hls = urls.first(where: { $0.contains(".m3u8") }) ?? urls.first else { return nil }
                return StreamVariant(height: h, hls: hls, mp4: urls.first { !$0.contains(".m3u8") })
            }
            .sorted { $0.height > $1.height }
            return variants.isEmpty ? nil : Dub(name: name, variants: variants)
        }
    }
}

enum StreamResolver {
    static func load(_ detail: MediaDetail) async throws -> StreamContent {
        async let c = loadCollaps(detail.collapsURL)
        async let k = loadKinoton(detail.kinotonURL)
        let lists = [await c, await k].compactMap { $0 }.filter { !$0.isEmpty }
        guard !lists.isEmpty else { throw SiteError.noStream }

        var merged: [String: Episode] = [:]
        for list in lists {
            for ep in list {
                if var existing = merged[ep.id] {
                    existing.sources += ep.sources
                    if existing.duration == 0 { existing.duration = ep.duration }
                    if existing.poster == nil { existing.poster = ep.poster }
                    if existing.title.isEmpty { existing.title = ep.title }
                    merged[ep.id] = existing
                } else {
                    merged[ep.id] = ep
                }
            }
        }
        let all = merged.values.sorted { $0.sortKey < $1.sortKey }
        if all.count == 1, let only = all.first, only.isMovie { return .movie(only) }
        let seasons = Dictionary(grouping: all.filter { !$0.isMovie }, by: \.season)
            .map { Season(number: $0.key, episodes: $0.value.sorted { $0.sortKey < $1.sortKey }) }
            .sorted { $0.number < $1.number }
        if seasons.isEmpty, let first = all.first { return .movie(first) }
        return .series(seasons)
    }

    private static func loadCollaps(_ url: String?) async -> [Episode]? {
        guard let url else { return nil }
        return try? await CollapsClient.load(embed: url)
    }

    private static func loadKinoton(_ url: String?) async -> [Episode]? {
        guard let url else { return nil }
        return try? await KinotonClient.load(embed: url)
    }

    static func bestHeight(_ source: EpisodeSource) async -> Int? {
        switch source.provider {
        case .collaps:
            guard let hls = source.hls else { return nil }
            return await HLS.qualities(hls, .collaps).first?.height
        case .kinoton:
            guard let dub = source.dubs.first else { return nil }
            return await KinotonProbe.sustainableHeight(dub)
        }
    }

    static func rank(_ sources: [EpisodeSource], prefer: Provider?) async -> [(index: Int, height: Int)] {
        let results = await withTaskGroup(of: (Int, Int?).self) { group -> [(Int, Int?)] in
            for (i, s) in sources.enumerated() {
                group.addTask {
                    let started = Date()
                    let h = await bestHeight(s)
                    Diag.log("source", "probe", ["provider": s.provider.rawValue, "ok": h != nil, "height": h ?? 0,
                                                 "ms": Diag.ms(since: started)])
                    return (i, h)
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 4_500_000_000)
                return (-1, nil)
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 14_000_000_000)
                return (-2, nil)
            }
            var out: [(Int, Int?)] = []
            var pending = sources.count
            for await r in group {
                if r.0 == -2 { break }
                if r.0 == -1 {
                    if out.contains(where: { $0.1 != nil }) { break }
                    continue
                }
                out.append(r)
                pending -= 1
                if pending == 0 { break }
            }
            group.cancelAll()
            return out
        }
        return results.compactMap { r in r.1.map { (index: r.0, height: $0) } }
            .sorted { a, b in
                let pa = ProviderHealth.shared.penalized(sources[a.index].provider)
                let pb = ProviderHealth.shared.penalized(sources[b.index].provider)
                if pa != pb { return !pa }
                if a.height != b.height { return a.height > b.height }
                if sources[a.index].provider == prefer { return true }
                if sources[b.index].provider == prefer { return false }
                return sources[a.index].provider == .collaps
            }
    }
}

final class ProviderHealth: @unchecked Sendable {
    static let shared = ProviderHealth()
    private let lock = NSLock()
    private var failures: [Provider: Date] = [:]
    private var kinotonBitrate480: Double = 900_000

    func penalize(_ p: Provider) { lock.lock(); failures[p] = Date(); lock.unlock() }
    func clear(_ p: Provider) { lock.lock(); failures[p] = nil; lock.unlock() }

    func penalized(_ p: Provider) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let d = failures[p] else { return false }
        return Date().timeIntervalSince(d) < 20 * 60
    }

    var bitrate480: Double {
        get { lock.lock(); defer { lock.unlock() }; return kinotonBitrate480 }
        set { lock.lock(); kinotonBitrate480 = newValue; lock.unlock() }
    }

    func estimatedBitrate(_ height: Int) -> Double {
        bitrate480 * pow(Double(height) / 480.0, 2)
    }
}

enum KinotonProbe {
    static func sustainableHeight(_ dub: Dub) async -> Int? {
        guard let test = dub.variants.first(where: { $0.height <= 480 }) ?? dub.variants.last,
              let url = URL(string: test.hls) else { return nil }
        let started = Date()
        var req = URLRequest(url: url, timeoutInterval: 6)
        Net.headers(.kinoton).forEach { req.setValue($1, forHTTPHeaderField: $0) }
        guard let manifest = try? await URLSession.shared.data(for: req),
              (manifest.1 as? HTTPURLResponse)?.statusCode == 200 else {
            Diag.log("kinoton", "probe-manifest-failed", ["ms": Diag.ms(since: started)])
            return nil
        }
        let lines = String(decoding: manifest.0, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        guard let infIndex = lines.firstIndex(where: { $0.hasPrefix("#EXTINF:") }),
              let segLine = lines[(infIndex + 1)...].first(where: { !$0.hasPrefix("#") && !$0.isEmpty }),
              let segURL = URL(string: segLine, relativeTo: manifest.1.url ?? url)?.absoluteURL else { return nil }
        let segSeconds = Double(lines[infIndex].dropFirst(8).split(separator: ",").first ?? "") ?? 6
        var segReq = URLRequest(url: segURL, timeoutInterval: 8)
        Net.headers(.kinoton).forEach { segReq.setValue($1, forHTTPHeaderField: $0) }
        let segStart = Date()
        guard let seg = try? await URLSession.shared.data(for: segReq),
              (seg.1 as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) == true,
              seg.0.count > 20_000 else {
            Diag.log("kinoton", "probe-segment-failed", ["ms": Diag.ms(since: segStart), "host": segURL.host ?? ""])
            return nil
        }
        let dt = max(Date().timeIntervalSince(segStart), 0.05)
        let segBitrate = Double(seg.0.count) * 8 / segSeconds
        let throughput = Double(seg.0.count) * 8 / dt
        ProviderHealth.shared.bitrate480 = segBitrate * pow(480.0 / Double(test.height), 2)
        let height = dub.variants.first { ProviderHealth.shared.estimatedBitrate($0.height) * 1.4 <= throughput }?.height
        Diag.log("kinoton", "probe", ["testHeight": test.height, "segKB": seg.0.count / 1024,
                                      "segMbps": (segBitrate / 1e5).rounded() / 10, "netMbps": (throughput / 1e5).rounded() / 10,
                                      "chosen": height ?? 0, "ms": Diag.ms(since: started)])
        return height
    }

    static func masterPlaylist(_ dub: Dub) -> String {
        var out = "#EXTM3U\n#EXT-X-VERSION:3\n"
        for v in dub.variants.sorted(by: { $0.height < $1.height }) {
            let bw = Int(ProviderHealth.shared.estimatedBitrate(v.height) * 1.2)
            out += "#EXT-X-STREAM-INF:BANDWIDTH=\(bw),RESOLUTION=\(v.height * 16 / 9)x\(v.height)\n\(v.hls)\n"
        }
        return out
    }
}

struct StreamQuality: Hashable, Identifiable, Codable {
    let height: Int
    let bandwidth: Int
    var id: Int { height }
    var label: String { "\(height)p" }
}

enum HLS {
    static func qualities(_ master: String, _ provider: Provider) async -> [StreamQuality] {
        guard let url = URL(string: master) else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 8)
        Net.headers(provider).forEach { req.setValue($1, forHTTPHeaderField: $0) }
        guard let resp = try? await URLSession.shared.data(for: req),
              (resp.1 as? HTTPURLResponse)?.statusCode == 200 else {
            Diag.log("hls", "master-failed", ["provider": provider.rawValue, "host": url.host ?? ""])
            return []
        }
        Diag.sample("master-\(provider.rawValue)-\(url.path.split(separator: "/").suffix(2).joined(separator: "_"))",
                    String(decoding: resp.0, as: UTF8.self), limit: 6000)
        var best: [Int: Int] = [:]
        for line in String(decoding: resp.0, as: UTF8.self).split(whereSeparator: \.isNewline)
        where line.hasPrefix("#EXT-X-STREAM-INF") {
            let l = String(line)
            guard let res = value("RESOLUTION", in: l),
                  let w = res.split(separator: "x").first.flatMap({ Int($0) }),
                  let raw = res.split(separator: "x").last.flatMap({ Int($0) }) else { continue }
            // Widescreen films are e.g. 1272x530: name them by width the way players do (720p, not 530p).
            let h = w >= 1800 ? 1080 : w >= 1200 ? 720 : w >= 800 ? 480 : w >= 600 ? 360 : raw
            best[h] = max(best[h] ?? 0, Int(value("BANDWIDTH", in: l) ?? "") ?? 0)
        }
        return best.map { StreamQuality(height: $0.key, bandwidth: $0.value) }.sorted { $0.height > $1.height }
    }

    private static func value(_ key: String, in line: String) -> String? {
        guard let r = line.range(of: key + "=") else { return nil }
        return String(line[r.upperBound...].prefix { $0 != "," })
    }
}
