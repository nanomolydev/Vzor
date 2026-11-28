import Foundation
import Network
import UIKit

enum Diag {
    private static let queue = DispatchQueue(label: "kinogo.diag")
    private static let maxLog = 4 << 20
    private static let maxSamples = 80
    private static let monitor = NWPathMonitor()
    private static var started = false
    private static var lastNet = ""

    private static var dir: URL {
        let d = DiskStore.dir.appendingPathComponent("Diagnostics", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private static var logURL: URL { dir.appendingPathComponent("events.jsonl") }

    private static var samplesDir: URL {
        let d = dir.appendingPathComponent("samples", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func start() {
        queue.async {
            guard !started else { return }
            started = true
            monitor.pathUpdateHandler = { path in
                let d = describe(path)
                if d != lastNet { lastNet = d; log("net", d) }
            }
            monitor.start(queue: queue)
        }
        let info = Bundle.main.infoDictionary
        log("app", "launch", ["version": "\(info?["CFBundleShortVersionString"] ?? "")(\(info?["CFBundleVersion"] ?? ""))",
                              "ios": UIDevice.current.systemVersion, "device": modelName()])
    }

    static func log(_ category: String, _ message: String, _ data: [String: Any] = [:]) {
        var obj = data
        obj["t"] = ISO8601DateFormatter().string(from: Date())
        obj["c"] = category
        obj["m"] = message
        guard JSONSerialization.isValidJSONObject(obj),
              var line = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else { return }
        line.append(0x0A)
        queue.async {
            if let h = try? FileHandle(forWritingTo: logURL) {
                h.seekToEndOfFile()
                h.write(line)
                let size = h.offsetInFile
                try? h.close()
                if size > maxLog, let all = try? Data(contentsOf: logURL) {
                    try? all.suffix(maxLog / 2).write(to: logURL)
                }
            } else {
                try? line.write(to: logURL)
            }
        }
    }

    static func sample(_ key: String, _ text: String, limit: Int = 12000) {
        let name = key.replacingOccurrences(of: "[^A-Za-z0-9._-]", with: "_", options: .regularExpression).prefix(90)
        let body = Data(String(text.prefix(limit)).utf8)
        queue.async {
            try? body.write(to: samplesDir.appendingPathComponent(name + ".txt"))
            let files = (try? FileManager.default.contentsOfDirectory(at: samplesDir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            guard files.count > maxSamples else { return }
            let sorted = files.sorted {
                let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return a < b
            }
            sorted.prefix(files.count - maxSamples).forEach { try? FileManager.default.removeItem(at: $0) }
        }
    }

    static func ms(since start: Date) -> Int { Int(Date().timeIntervalSince(start) * 1000) }

    static func recent(_ limit: Int = 150) -> [[String: Any]] {
        queue.sync {
            guard let data = try? Data(contentsOf: logURL) else { return [] }
            let lines = data.split(separator: 0x0A).suffix(limit)
            return lines.reversed().compactMap { try? JSONSerialization.jsonObject(with: Data($0)) as? [String: Any] }
        }
    }

    static func exportFile() -> URL? {
        queue.sync {
            let df = DateFormatter()
            df.dateFormat = "yyyyMMdd-HHmm"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("KinoGo-diagnostics-\(df.string(from: Date())).txt")
            var out = "KinoGo diagnostics\n"
            out += "ios \(UIDevice.current.systemVersion), device \(modelName())\n"
            out += "net now: \(describe(monitor.currentPath))\n\n=== EVENTS ===\n"
            out += (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
            let files = (try? FileManager.default.contentsOfDirectory(at: samplesDir, includingPropertiesForKeys: nil)) ?? []
            for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                out += "\n\n=== SAMPLE \(f.lastPathComponent) ===\n"
                out += (try? String(contentsOf: f, encoding: .utf8)) ?? ""
            }
            do {
                try out.write(to: url, atomically: true, encoding: .utf8)
                return url
            } catch {
                return nil
            }
        }
    }

    static func clear() {
        queue.async {
            try? FileManager.default.removeItem(at: logURL)
            try? FileManager.default.removeItem(at: samplesDir)
        }
    }

    private static func describe(_ path: NWPath) -> String {
        let kinds = path.availableInterfaces.map { i -> String in
            switch i.type {
            case .wifi: return "wifi(\(i.name))"
            case .cellular: return "cell(\(i.name))"
            case .wiredEthernet: return "eth(\(i.name))"
            case .loopback: return "lo"
            default: return "other(\(i.name))"
            }
        }
        let vpn = path.availableInterfaces.contains { $0.type == .other && ($0.name.hasPrefix("utun") || $0.name.hasPrefix("ipsec") || $0.name.hasPrefix("tun")) }
        return "status=\(path.status) ifaces=\(kinds.joined(separator: ",")) ipv4=\(path.supportsIPv4) ipv6=\(path.supportsIPv6) vpn=\(vpn) expensive=\(path.isExpensive)"
    }

    private static func modelName() -> String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}
