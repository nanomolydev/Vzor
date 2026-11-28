import Foundation
import Network
import UIKit

struct RemoteFile: Codable, Identifiable, Hashable {
    var index: Int
    var item: DownloadItem
    var size: Int64
    var id: Int { index }
}

private final class ShareCatalog: @unchecked Sendable {
    private let lock = NSLock()
    private var files: [(RemoteFile, URL)] = []

    func set(_ value: [(RemoteFile, URL)]) { lock.lock(); files = value; lock.unlock() }

    func list() -> [RemoteFile] { lock.lock(); defer { lock.unlock() }; return files.map(\.0) }

    func url(_ index: Int) -> (URL, Int64)? {
        lock.lock(); defer { lock.unlock() }
        return files.first { $0.0.index == index }.map { ($0.1, $0.0.size) }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Int64 = 0
    private var active = 0

    func add(_ n: Int) { lock.lock(); bytes += Int64(n); lock.unlock() }
    func open() { lock.lock(); active += 1; lock.unlock() }
    func close() { lock.lock(); active = max(0, active - 1); lock.unlock() }
    var snapshot: (Int64, Int) { lock.lock(); defer { lock.unlock() }; return (bytes, active) }
}

@MainActor
final class TransferServer: ObservableObject {
    static let shared = TransferServer()
    static let serviceType = "_kinogo._tcp"

    @Published private(set) var running = false
    @Published private(set) var pin = ""
    @Published private(set) var name = ""
    @Published private(set) var sentBytes: Int64 = 0
    @Published private(set) var activeConnections = 0
    @Published var error: String?

    private var listener: NWListener?
    private let catalog = ShareCatalog()
    private let counter = Counter()
    private let queue = DispatchQueue(label: "kinogo.transfer.server", attributes: .concurrent)
    private var ticker: Timer?

    func start() {
        guard !running else { return }
        error = nil
        pin = String(format: "%04d", Int.random(in: 0...9999))
        name = "\(UIDevice.current.name) · \(String(format: "%02d", Int.random(in: 10...99)))"
        refreshCatalog()
        do {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let l = try NWListener(using: params)
            l.service = NWListener.Service(name: name, type: Self.serviceType)
            let catalog = self.catalog, counter = self.counter, pin = self.pin, queue = self.queue
            l.newConnectionHandler = { conn in
                HTTPPeer(conn: conn, pin: pin, catalog: catalog, counter: counter, queue: queue).start()
            }
            l.stateUpdateHandler = { [weak self] state in
                if case .failed(let e) = state {
                    let message = e.localizedDescription
                    Task { @MainActor in self?.error = message; self?.stop() }
                }
            }
            l.start(queue: queue)
            listener = l
            running = true
            UIApplication.shared.isIdleTimerDisabled = true
            ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            Diag.log("transfer", "share-start", ["files": catalog.list().count])
        } catch {
            self.error = error.localizedDescription
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        running = false
        ticker?.invalidate()
        ticker = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    var fileCount: Int { catalog.list().count }

    func refreshCatalog() {
        var out: [(RemoteFile, URL)] = []
        for (i, item) in DownloadCenter.shared.items.enumerated() {
            guard let url = item.localURL else { continue }
            let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? item.total
            out.append((RemoteFile(index: i, item: item, size: size), url))
        }
        catalog.set(out)
    }

    private func tick() {
        let s = counter.snapshot
        sentBytes = s.0
        activeConnections = s.1
    }
}

private final class HTTPPeer: @unchecked Sendable {
    private let conn: NWConnection
    private let pin: String
    private let catalog: ShareCatalog
    private let counter: Counter
    private let queue: DispatchQueue
    private var buffer = Data()
    private var handle: FileHandle?
    private var remaining: Int64 = 0

    init(conn: NWConnection, pin: String, catalog: ShareCatalog, counter: Counter, queue: DispatchQueue) {
        self.conn = conn
        self.pin = pin
        self.catalog = catalog
        self.counter = counter
        self.queue = queue
    }

    func start() {
        counter.open()
        conn.stateUpdateHandler = { [self] state in
            switch state {
            case .failed, .cancelled: finish()
            default: break
            }
        }
        conn.start(queue: queue)
        readRequest()
    }

    private func finish() {
        try? handle?.close()
        handle = nil
        conn.stateUpdateHandler = nil
        counter.close()
    }

    private func readRequest() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16 << 10) { [self] data, _, done, error in
            if let data { buffer.append(data) }
            if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                respond(String(decoding: buffer[..<end.lowerBound], as: UTF8.self))
            } else if done || error != nil || buffer.count > 64 << 10 {
                conn.cancel()
            } else {
                readRequest()
            }
        }
    }

    private func respond(_ head: String) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2, let comps = URLComponents(string: String(parts[1])) else { return send(400, "bad request") }
        guard comps.queryItems?.first(where: { $0.name == "pin" })?.value == pin else { return send(401, "wrong pin") }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            if let i = l.firstIndex(of: ":") {
                headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces)
            }
        }
        if comps.path == "/catalog" {
            let body = (try? JSONEncoder().encode(catalog.list())) ?? Data("[]".utf8)
            return send(200, body, type: "application/json")
        }
        if comps.path.hasPrefix("/file/"), let index = Int(comps.path.dropFirst(6)), let (url, size) = catalog.url(index) {
            return sendFile(url, size: size, range: headers["range"])
        }
        send(404, "not found")
    }

    private func send(_ status: Int, _ text: String) { send(status, Data(text.utf8), type: "text/plain") }

    private func send(_ status: Int, _ body: Data, type: String) {
        let head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { [self] _ in conn.cancel() })
    }

    private func sendFile(_ url: URL, size: Int64, range: String?) {
        var start: Int64 = 0
        var end = size - 1
        var partial = false
        if let range, range.hasPrefix("bytes=") {
            let spec = range.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            if let a = spec.first.flatMap({ Int64($0) }) { start = a; partial = true }
            if spec.count > 1, let b = Int64(spec[1]) { end = min(b, size - 1) }
        }
        guard start < size, start <= end, let h = try? FileHandle(forReadingFrom: url) else {
            let head = "HTTP/1.1 416 Range Not Satisfiable\r\nContent-Range: bytes */\(size)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            conn.send(content: Data(head.utf8), completion: .contentProcessed { [self] _ in conn.cancel() })
            return
        }
        try? h.seek(toOffset: UInt64(start))
        handle = h
        remaining = end - start + 1
        var head = partial ? "HTTP/1.1 206 Partial Content\r\n" : "HTTP/1.1 200 OK\r\n"
        head += "Content-Type: video/mp4\r\nAccept-Ranges: bytes\r\nContent-Length: \(remaining)\r\n"
        if partial { head += "Content-Range: bytes \(start)-\(end)/\(size)\r\n" }
        head += "Connection: close\r\n\r\n"
        conn.send(content: Data(head.utf8), completion: .contentProcessed { [self] error in
            if error != nil { conn.cancel() } else { pump() }
        })
    }

    private func pump() {
        guard remaining > 0, let handle else { conn.cancel(); return }
        let chunk = handle.readData(ofLength: Int(min(remaining, 1 << 20)))
        guard !chunk.isEmpty else { conn.cancel(); return }
        remaining -= Int64(chunk.count)
        conn.send(content: chunk, completion: .contentProcessed { [self] error in
            if error != nil { conn.cancel(); return }
            counter.add(chunk.count)
            pump()
        })
    }
}

struct TransferPeer: Identifiable, Hashable {
    let name: String
    let endpoint: NWEndpoint
    var id: String { name }
}

@MainActor
final class TransferBrowser: ObservableObject {
    @Published private(set) var peers: [TransferPeer] = []
    @Published var error: String?
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let params = NWParameters()
        params.includePeerToPeer = true
        let b = NWBrowser(for: .bonjour(type: TransferServer.serviceType, domain: nil), using: params)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { r -> TransferPeer? in
                if case .service(let name, _, _, _) = r.endpoint { return TransferPeer(name: name, endpoint: r.endpoint) }
                return nil
            }
            Task { @MainActor in
                let own = TransferServer.shared.running ? TransferServer.shared.name : ""
                self?.peers = found.filter { $0.name != own }.sorted { $0.name < $1.name }
            }
        }
        b.stateUpdateHandler = { [weak self] state in
            if case .failed(let e) = state {
                let message = e.localizedDescription
                Task { @MainActor in self?.error = message }
            }
            if case .waiting(let e) = state {
                let message = "Нет доступа к локальной сети. Разреши его в Настройках → KinoGo → Локальная сеть. (\(e.localizedDescription))"
                Task { @MainActor in self?.error = message }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    func stop() {
        browser?.cancel()
        browser = nil
        peers = []
    }

    static func resolve(_ peer: TransferPeer) async throws -> String {
        let params = NWParameters.tcp
        params.includePeerToPeer = true
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options { ip.version = .v4 }
        let conn = NWConnection(to: peer.endpoint, using: params)
        defer { conn.cancel() }
        return try await withCheckedThrowingContinuation { cont in
            let once = OnceBox(cont)
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case .hostPort(let host, let port)? = conn.currentPath?.remoteEndpoint {
                        var h = "\(host)"
                        if let pct = h.firstIndex(of: "%") { h = String(h[..<pct]) }
                        if h.contains(":") { h = "[\(h)]" }
                        once.finish(.success("http://\(h):\(port.rawValue)"))
                    } else {
                        once.finish(.failure(SiteError.blocked))
                    }
                case .failed(let e), .waiting(let e):
                    once.finish(.failure(e))
                default:
                    break
                }
            }
            conn.start(queue: .main)
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { once.finish(.failure(SiteError.timeout)) }
        }
    }

    static func catalog(base: String, pin: String) async throws -> [RemoteFile] {
        guard let url = URL(string: "\(base)/catalog?pin=\(pin)") else { throw SiteError.badURL }
        let (data, resp) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 10))
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 { throw TransferError.wrongPin }
        guard status == 200 else { throw SiteError.blocked }
        return try JSONDecoder().decode([RemoteFile].self, from: data)
    }
}

private final class OnceBox: @unchecked Sendable {
    private let lock = NSLock()
    private var cont: CheckedContinuation<String, Error>?

    init(_ c: CheckedContinuation<String, Error>) { cont = c }

    func finish(_ r: Result<String, Error>) {
        lock.lock()
        let c = cont
        cont = nil
        lock.unlock()
        c?.resume(with: r)
    }
}

enum TransferError: LocalizedError {
    case wrongPin
    var errorDescription: String? { "Неверный код. Посмотри код на экране другого телефона." }
}
