import Foundation
import AVFoundation

enum Net {
    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
    static let streamHeaders = ["User-Agent": ua, "Referer": "https://api.datavex.ws/", "Origin": "https://api.datavex.ws"]

    static func asset(_ url: URL) -> AVURLAsset {
        if url.isFileURL { return AVURLAsset(url: url) }
        return AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": streamHeaders])
    }
}

enum CollapsClient {
    static func load(embed: String) async throws -> StreamContent {
        guard let url = URL(string: embed) else { throw SiteError.badURL }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.setValue(Net.ua, forHTTPHeaderField: "User-Agent")
        req.setValue("https://kinogo-films.vip/", forHTTPHeaderField: "Referer")
        let (data, _) = try await URLSession.shared.data(for: req)
        return try parse(String(decoding: data, as: UTF8.self))
    }

    static func parse(_ html: String) throws -> StreamContent {
        let token = token(in: html)
        let call = html.range(of: "makePlayer({").map { String(html[$0.lowerBound...]) } ?? html

        if let arr = block(in: call, after: "seasons:", open: "[", close: "]"),
           let raw = try? JSONDecoder().decode([RawSeason].self, from: Data(arr.utf8)) {
            let seasons = raw.map { s in
                Season(number: s.season,
                       episodes: s.episodes.compactMap { $0.make(season: s.season, token: token) }
                        .sorted { (Int($0.number) ?? 0) < (Int($1.number) ?? 0) })
            }
            .filter { !$0.episodes.isEmpty }
            .sorted { $0.number < $1.number }
            if !seasons.isEmpty { return .series(seasons) }
        }

        guard let src = block(in: call, after: "source:", open: "{", close: "}"),
              let hls = firstMatch(#"hls:\s*"([^"]+)""#, in: src) else { throw SiteError.noStream }
        let audio = block(in: src, after: "audio:", open: "{", close: "}")
            .flatMap { try? JSONDecoder().decode(RawAudio.self, from: Data($0.utf8)) }?.names ?? []
        let cc = block(in: src, after: "cc:", open: "[", close: "]")
            .flatMap { try? JSONDecoder().decode([Subtitle].self, from: Data($0.utf8)) } ?? []
        let title = firstMatch(#"title:\s*"([^"]*)""#, in: call) ?? ""
        return .movie(Episode(season: 0, number: "1", title: unescape(title), hls: withToken(unescape(hls), token),
                              duration: 0, poster: nil, audio: audio, subtitles: cc))
    }

    fileprivate static func withToken(_ url: String, _ token: String?) -> String {
        guard let token else { return url }
        return url + "&" + token
    }

    private static func token(in html: String) -> String? {
        guard let name = firstMatch(#"o\[k\]\+='&'\+(\w+)"#, in: html) else { return nil }
        return allMatches(NSRegularExpression.escapedPattern(for: name) + #"\s*=\s*"([^"]+)""#, in: html).last
    }

    private static func block(in s: String, after key: String, open: Character, close: Character) -> String? {
        guard let k = s.range(of: key), let start = s[k.upperBound...].firstIndex(of: open) else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var i = start
        while i < s.endIndex {
            let c = s[i]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
            } else if c == "\"" {
                inString = true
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

    private static func firstMatch(_ pattern: String, in s: String) -> String? {
        allMatches(pattern, in: s).first
    }

    private static func allMatches(_ pattern: String, in s: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).compactMap {
            $0.numberOfRanges > 1 ? ns.substring(with: $0.range(at: 1)) : nil
        }
    }

    fileprivate static func unescape(_ s: String) -> String {
        (try? JSONDecoder().decode(String.self, from: Data("\"\(s)\"".utf8))) ?? s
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
    let duration: Double?
    let title: String?
    let poster: String?
    let audio: RawAudio?
    let cc: [Subtitle]?

    enum K: String, CodingKey { case episode, hls, duration, title, poster, audio, cc }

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
        duration = try? c.decode(Double.self, forKey: .duration)
        title = try? c.decode(String.self, forKey: .title)
        poster = try? c.decode(String.self, forKey: .poster)
        audio = try? c.decode(RawAudio.self, forKey: .audio)
        cc = try? c.decode([Subtitle].self, forKey: .cc)
    }

    func make(season: Int, token: String?) -> Episode? {
        guard let hls, let episode else { return nil }
        return Episode(season: season, number: episode, title: title ?? "\(episode) серия",
                       hls: CollapsClient.withToken(hls, token), duration: duration ?? 0, poster: poster,
                       audio: audio?.names ?? [], subtitles: cc ?? [])
    }
}

struct StreamQuality: Hashable, Identifiable, Codable {
    let height: Int
    let bandwidth: Int
    var id: Int { height }
    var label: String { "\(height)p" }
}

enum HLS {
    static func qualities(_ master: String) async -> [StreamQuality] {
        guard let url = URL(string: master) else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 15)
        Net.streamHeaders.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        guard let resp = try? await URLSession.shared.data(for: req) else { return [] }
        var best: [Int: Int] = [:]
        for line in String(decoding: resp.0, as: UTF8.self).split(whereSeparator: \.isNewline)
        where line.hasPrefix("#EXT-X-STREAM-INF") {
            let l = String(line)
            guard let res = value("RESOLUTION", in: l), let h = res.split(separator: "x").last.flatMap({ Int($0) }) else { continue }
            let bw = Int(value("BANDWIDTH", in: l) ?? "") ?? 0
            best[h] = max(best[h] ?? 0, bw)
        }
        return best.map { StreamQuality(height: $0.key, bandwidth: $0.value) }.sorted { $0.height > $1.height }
    }

    private static func value(_ key: String, in line: String) -> String? {
        guard let r = line.range(of: key + "=") else { return nil }
        let rest = line[r.upperBound...]
        return String(rest.prefix { $0 != "," })
    }
}
