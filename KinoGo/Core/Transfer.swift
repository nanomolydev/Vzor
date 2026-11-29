import Foundation
import Network
import UIKit

struct TransferOffer: Codable, Identifiable {
    var id = UUID()
    var sender: String
    var port: Int
    var pin: String
    var files: [RemoteFile]
    var host: String?
    /// Sender's KinoGo account; offers between devices of the same account are taken without asking.
    var account: String?

    var base: String? {
        guard let host else { return nil }
        let h = host.contains(":") ? "[\(host)]" : host
        return "http://\(h):\(port)"
    }
    var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
}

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
    @Published var incoming: TransferOffer?
    @Published private(set) var port: Int = 0

    private var listener: NWListener?
    private var bonjourBroken = false

    /// Devices signed in to the same account, announced over the sync channel (works without Bonjour).
    struct AccountPeer {
        var name: String
        var host: String
        var port: Int
        var seen: Date
    }
    @Published private(set) var accountPeers: [String: AccountPeer] = [:]

    func noteAccountPeer(device: String, name: String, host: String, port: Int) {
        guard device != RealtimeSync.shared.deviceID, port > 0, !host.isEmpty else { return }
        if accountPeers[device]?.host != host || accountPeers[device]?.port != port {
            Diag.log("transfer", "account-peer", ["name": name, "host": host, "port": port])
        }
        accountPeers[device] = AccountPeer(name: name, host: host, port: port, seen: Date())
    }

    /// This device's address in the local network, for other devices of the account.
    static func localIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }
        var best: (rank: Int, ip: String)?
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let a = p.pointee
            guard let sa = a.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                  (a.ifa_flags & UInt32(IFF_UP)) != 0, (a.ifa_flags & UInt32(IFF_LOOPBACK)) == 0 else { continue }
            let name = String(cString: a.ifa_name)
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            guard ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || ip.hasPrefix("172.") else { continue }
            let rank = name == "en0" ? 0 : name.hasPrefix("en") ? 1 : name.hasPrefix("bridge") ? 2 : 3
            if rank < 3, best == nil || rank < best!.rank { best = (rank, ip) }
        }
        return best?.ip
    }
    private let catalog = ShareCatalog()
    private let counter = Counter()
    private let queue = DispatchQueue(label: "kinogo.transfer.server", attributes: .concurrent)
    private var ticker: Timer?

    static var deviceName: String {
        if let n = UserDefaults.standard.string(forKey: "transfer.name") { return n }
        let n = "\(UIDevice.current.name) · \(String(format: "%02d", Int.random(in: 10...99)))"
        UserDefaults.standard.set(n, forKey: "transfer.name")
        return n
    }

    nonisolated(unsafe) static var diagKey: String?

    func startInbox() {
        Self.diagKey = Account.shared.session?.userID
        guard listener == nil else { return }
        error = nil
        if pin.isEmpty { pin = String(format: "%04d", Int.random(in: 0...9999)) }
        name = Self.deviceName
        refreshCatalog()
        do {
            let params = NWParameters.tcp
            params.includePeerToPeer = true
            let l = try NWListener(using: params)
            if !bonjourBroken { l.service = NWListener.Service(name: name, type: Self.serviceType) }
            let catalog = self.catalog, counter = self.counter, pin = self.pin, queue = self.queue
            l.newConnectionHandler = { conn in
                HTTPPeer(conn: conn, pin: pin, catalog: catalog, counter: counter, queue: queue).start()
            }
            l.stateUpdateHandler = { [weak self, weak l] state in
                switch state {
                case .ready:
                    let p = Int(l?.port?.rawValue ?? 0)
                    Task { @MainActor in
                        self?.port = p
                        RealtimeSync.shared.announceDevice()
                    }
                case .failed(let e):
                    let message = e.localizedDescription
                    Task { @MainActor in
                        guard let self else { return }
                        self.stopInbox()
                        if !self.bonjourBroken {
                            // Inside LiveContainer Bonjour may be off limits; plain TCP still works.
                            self.bonjourBroken = true
                            Diag.log("transfer", "listener-retry-without-bonjour", ["error": message])
                            self.startInbox()
                        } else {
                            self.error = message
                        }
                    }
                default:
                    break
                }
            }
            l.start(queue: queue)
            listener = l
            ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func stopInbox() {
        listener?.cancel()
        listener = nil
        port = 0
        running = false
        ticker?.invalidate()
        ticker = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func start() {
        startInbox()
        refreshCatalog()
        running = true
        UIApplication.shared.isIdleTimerDisabled = true
        Diag.log("transfer", "share-start", ["files": catalog.list().count])
    }

    func stop() {
        running = false
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func send(_ items: [DownloadItem], to peer: TransferPeer) async throws {
        startInbox()
        refreshCatalog()
        for _ in 0..<20 where port == 0 { try? await Task.sleep(nanoseconds: 100_000_000) }
        guard port > 0 else { throw TransferError.notReady }
        let ids = Set(items.map(\.id))
        let files = catalog.list().filter { ids.contains($0.item.id) }
        guard !files.isEmpty else { throw TransferError.nothing }
        let base = try await TransferBrowser.resolve(peer)
        var req = URLRequest(url: URL(string: base + "/offer")!, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(TransferOffer(sender: name, port: port, pin: pin, files: files,
                                                                account: Account.shared.session?.userID))
        let (_, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw TransferError.rejected }
        UIApplication.shared.isIdleTimerDisabled = true
        let total = files.reduce(Int64(0)) { $0 + $1.size }
        if var o = outgoing, o.finished == nil {
            o.total += total
            outgoing = o
        } else {
            outgoing = Outgoing(peer: peer.name, total: total, startBytes: counter.snapshot.0)
        }
        Diag.log("transfer", "offer-sent", ["files": files.count])
    }

    fileprivate func received(_ offer: TransferOffer) {
        let mine = offer.account != nil && offer.account == Account.shared.session?.userID
        Diag.log("transfer", "offer-received", ["files": offer.files.count, "from": offer.sender, "auto": mine])
        if mine, let base = offer.base {
            DownloadCenter.shared.enqueueTransfer(offer.files, base: base, pin: offer.pin)
            autoReceived = offer
            return
        }
        guard incoming == nil else { return }
        incoming = offer
    }

    /// Last offer taken automatically, shown as a short banner.
    @Published var autoReceived: TransferOffer?

    func accept() {
        guard let offer = incoming, let base = offer.base else { incoming = nil; return }
        DownloadCenter.shared.enqueueTransfer(offer.files, base: base, pin: offer.pin)
        incoming = nil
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
        Self.diagKey = Account.shared.session?.userID
        let s = counter.snapshot
        let delta = s.0 - sentBytes
        sentBytes = s.0
        activeConnections = s.1
        guard var o = outgoing else { return }
        o.speed = o.speed == 0 ? Double(delta) : o.speed * 0.6 + Double(delta) * 0.4
        o.sent = min(o.total, sentBytes - o.startBytes)
        if delta > 0 { o.lastActivity = Date() }
        if o.sent >= o.total {
            if o.finished == nil { o.finished = Date(); Diag.log("transfer", "send-done", ["bytes": o.total]) }
        }
        if let f = o.finished, Date().timeIntervalSince(f) > 4 { outgoing = nil; idleIfDone(); return }
        if o.finished == nil, Date().timeIntervalSince(o.lastActivity) > 90 { outgoing = nil; idleIfDone(); return }
        outgoing = o
    }

    private func idleIfDone() {
        if !running { UIApplication.shared.isIdleTimerDisabled = false }
    }

    /// What this device is currently sending, for the progress banner.
    struct Outgoing {
        var peer: String
        var total: Int64
        var startBytes: Int64
        var sent: Int64 = 0
        var speed: Double = 0
        var lastActivity = Date()
        var finished: Date?
        var fraction: Double { total > 0 ? Double(sent) / Double(total) : 0 }
    }
    @Published var outgoing: Outgoing?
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
                let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
                let length = head.components(separatedBy: "\r\n")
                    .first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) ?? "") } ?? 0
                let body = buffer[end.upperBound...]
                if body.count >= length {
                    respond(head, body: Data(body.prefix(length)))
                } else if done || error != nil || length > 4 << 20 {
                    conn.cancel()
                } else {
                    readRequest()
                }
            } else if done || error != nil || buffer.count > 64 << 10 {
                conn.cancel()
            } else {
                readRequest()
            }
        }
    }

    private func respond(_ head: String, body: Data) {
        let lines = head.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2, let comps = URLComponents(string: String(parts[1])) else { return send(400, "bad request") }
        if parts[0] == "POST" && comps.path == "/offer" {
            guard var offer = try? JSONDecoder().decode(TransferOffer.self, from: body) else { return send(400, "bad offer") }
            if case .hostPort(let host, _)? = conn.currentPath?.remoteEndpoint {
                var h = "\(host)"
                if let pct = h.firstIndex(of: "%") { h = String(h[..<pct]) }
                offer.host = h
            }
            let received = offer
            Task { @MainActor in TransferServer.shared.received(received) }
            return send(200, "ok")
        }
        if comps.path == "/diag" {
            // Diagnostics for the owner's other devices: the key is the account ID, never shown to strangers.
            guard let key = TransferServer.diagKey, !key.isEmpty,
                  comps.queryItems?.first(where: { $0.name == "key" })?.value == key else { return send(401, "no") }
            var out = Data()
            if let url = Diag.exportFile(), let d = try? Data(contentsOf: url) { out.append(d) }
            let ud = UserDefaults.standard
            out.append(Data("\n=== UI status=\(ud.string(forKey: "library.status") ?? "all") kind=\(ud.string(forKey: "library.kind") ?? "all") sort=\(ud.string(forKey: "library.sort") ?? "-") ===\n".utf8))
            for name in ["library", "tombstones", "progress2", "history2"] {
                out.append(Data("\n=== FILE \(name).json ===\n".utf8))
                if let d = try? Data(contentsOf: DiskStore.dir.appendingPathComponent("\(name).json")) { out.append(d) }
            }
            return send(200, out, type: "text/plain; charset=utf-8")
        }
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
    @Published private var bonjourError: String?
    private var browser: NWBrowser?
    private var bonjourPeers: [TransferPeer] = []
    private var ticker: Timer?

    var error: String? { peers.isEmpty ? bonjourError : nil }

    private func rebuild() {
        let own = TransferServer.shared.name
        var byName: [String: TransferPeer] = [:]
        for p in bonjourPeers where p.name != own { byName[p.name] = p }
        let fresh = Date().addingTimeInterval(-120)
        for p in TransferServer.shared.accountPeers.values where p.seen > fresh && p.name != own {
            byName[p.name] = TransferPeer(name: p.name, endpoint: .hostPort(host: NWEndpoint.Host(p.host),
                                                                            port: NWEndpoint.Port(integerLiteral: UInt16(p.port))))
        }
        let list = byName.values.sorted { $0.name < $1.name }
        if list != peers { peers = list }
    }

    func start() {
        guard browser == nil else { return }
        TransferServer.shared.startInbox()
        RealtimeSync.shared.announceDevice(ask: true)
        rebuild()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.rebuild() }
        }
        let params = NWParameters()
        params.includePeerToPeer = true
        let b = NWBrowser(for: .bonjour(type: TransferServer.serviceType, domain: nil), using: params)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { r -> TransferPeer? in
                if case .service(let name, _, _, _) = r.endpoint { return TransferPeer(name: name, endpoint: r.endpoint) }
                return nil
            }
            Task { @MainActor in
                self?.bonjourPeers = found
                self?.rebuild()
            }
        }
        b.stateUpdateHandler = { [weak self] state in
            if case .failed(let e) = state {
                let message = e.localizedDescription
                Diag.log("transfer", "bonjour-failed", ["error": message])
                Task { @MainActor in self?.bonjourError = "Поиск по Bonjour недоступен. Устройства с твоим аккаунтом всё равно появятся здесь, если KinoGo открыт на них. (\(message))" }
            }
            if case .waiting(let e) = state {
                let message = "Нет доступа к локальной сети. Разреши его в Настройках → Конфиденциальность → Локальная сеть (для LiveContainer, если KinoGo запущен в нём). (\(e.localizedDescription))"
                Diag.log("transfer", "bonjour-waiting", ["error": e.localizedDescription])
                Task { @MainActor in self?.bonjourError = message }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    func stop() {
        browser?.cancel()
        browser = nil
        ticker?.invalidate()
        ticker = nil
        bonjourPeers = []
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
    case wrongPin, notReady, nothing, rejected

    var errorDescription: String? {
        switch self {
        case .wrongPin: return "Неверный код. Посмотри код на экране другого телефона."
        case .notReady: return "Не удалось включить передачу. Проверь доступ к локальной сети в Настройках."
        case .nothing: return "Нечего отправлять: выбери скачанные файлы"
        case .rejected: return "Другой телефон не принял запрос. Открой на нём KinoGo."
        }
    }
}
