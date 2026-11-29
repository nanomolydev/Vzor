import Foundation
import Security

enum SupabaseConfig {
    static let url = "https://fpzaiysqbblkdtryqzle.supabase.co"
    static let anonKey = "sb_publishable_KTPlIsSo97VV11Dw10UggQ_YqwNTHm8"
    static var isConfigured: Bool { !url.isEmpty && !anonKey.isEmpty }
}

struct AuthSession: Codable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
    var userID: String
    var email: String
}

enum Keychain {
    private static let service = "com.kinogo.app.account"

    private static func fallbackURL(_ key: String) -> URL { DiskStore.dir.appendingPathComponent(".\(key).bin") }

    static func save(_ data: Data, _ key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(add as CFDictionary, nil)
        let verified = status == errSecSuccess && loadKeychain(key) == data
        if verified {
            try? FileManager.default.removeItem(at: fallbackURL(key))
        } else {
            try? data.write(to: fallbackURL(key), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        Diag.log("account", "session-stored", ["keychain": verified, "status": Int(status)])
    }

    private static func loadKeychain(_ key: String) -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: key, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    static func load(_ key: String) -> Data? {
        loadKeychain(key) ?? (try? Data(contentsOf: fallbackURL(key)))
    }

    static func delete(_ key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
        try? FileManager.default.removeItem(at: fallbackURL(key))
    }
}

@MainActor
enum Tombstones {
    private(set) static var all: [String: Date] = DiskStore.load([String: Date].self, "tombstones") ?? [:]

    static func mark(_ key: String) {
        all[key] = Date()
        DiskStore.save(all, "tombstones")
    }

    static func replace(_ value: [String: Date]) {
        all = value
        DiskStore.save(all, "tombstones")
    }
}

struct SyncPayload: Codable {
    var history: [WatchEntry]
    var progress: [String: EpisodeProgress]
    var library: [String: LibraryEntry]
    var tombstones: [String: Date]

    /// Millisecond clock, so the same moment printed with different digits on two devices compares equal.
    private static func ms(_ d: Date?) -> Double { ((d ?? .distantPast).timeIntervalSinceReferenceDate * 1000).rounded() }

    /// `a` is this device, `b` is the cloud. On a tie the cloud copy wins, so two devices settle on one version
    /// instead of overwriting each other forever.
    static func merge(_ a: SyncPayload, _ b: SyncPayload) -> SyncPayload {
        let tomb = a.tombstones.merging(b.tombstones) { max($0, $1) }

        var history: [String: WatchEntry] = [:]
        for e in a.history { if ms(history[e.id]?.updated) < ms(e.updated) { history[e.id] = e } }
        for e in b.history { if ms(history[e.id]?.updated) <= ms(e.updated) { history[e.id] = e } }
        let mergedHistory = history.values
            .filter { e in tomb["h:" + e.id].map { ms($0) < ms(e.updated) } ?? true }
            .sorted { ms($0.updated) != ms($1.updated) ? $0.updated > $1.updated : $0.id < $1.id }

        var progress = a.progress
        for (k, v) in b.progress where ms(progress[k]?.updated) <= ms(v.updated) { progress[k] = v }
        progress = progress.filter { k, v in tomb["p:" + k].map { ms($0) < ms(v.updated) } ?? true }

        var library = a.library
        for (k, v) in b.library where ms(library[k]?.updated) <= ms(v.updated) { library[k] = v }
        library = library.filter { k, v in tomb["l:" + k].map { ms($0) < ms(v.updated) } ?? true }

        let cutoff = Date().addingTimeInterval(-60 * 24 * 3600)
        return SyncPayload(history: Array(mergedHistory.prefix(300)), progress: progress, library: library,
                           tombstones: tomb.filter { $0.value > cutoff })
    }
}

@MainActor
final class Account: ObservableObject {
    static let shared = Account()

    @Published private(set) var session: AuthSession?
    @Published private(set) var syncing = false
    @Published private(set) var lastSync: Date?
    @Published var error: String?
    @Published var info: String?
    @Published private(set) var cloudSummary: String?

    private var pending: Task<Void, Never>?
    private var ticker: Timer?

    func startPeriodicSync() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in await Account.shared.syncNow() }
        }
    }

    func stopPeriodicSync() {
        ticker?.invalidate()
        ticker = nil
        RealtimeSync.shared.disconnect()
    }

    private init() {
        if let data = Keychain.load("session") { session = try? JSONDecoder().decode(AuthSession.self, from: data) }
        lastSync = UserDefaults.standard.object(forKey: "account.lastSync") as? Date
    }

    func signIn(email: String, password: String) async -> Bool {
        await authenticate(path: "/auth/v1/token?grant_type=password", email: email, password: password)
    }

    func signUp(email: String, password: String) async -> Bool {
        await authenticate(path: "/auth/v1/signup", email: email, password: password)
    }

    func signOut() {
        pending?.cancel()
        RealtimeSync.shared.disconnect()
        session = nil
        Keychain.delete("session")
        lastSync = nil
        UserDefaults.standard.removeObject(forKey: "account.lastSync")
    }

    func scheduleSync() {
        guard session != nil else { return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            await syncNow()
        }
    }

    private var rerun = false
    private var running: Task<Void, Never>?

    /// Runs a sync; if one is already running, it is repeated afterwards and this call waits for it.
    func syncNow() async {
        guard SupabaseConfig.isConfigured, session != nil else { return }
        if let running {
            rerun = true
            await running.value
            return
        }
        let task = Task { @MainActor in
            syncing = true
            repeat {
                rerun = false
                await syncOnce()
            } while rerun && session != nil
            syncing = false
            running = nil
        }
        running = task
        await task.value
    }

    private func syncOnce() async {
        guard let session else { return }
        do {
            let token = try await validToken()
            var attempt = 0
            while true {
                attempt += 1
                let remote = try await fetchRemote(token: token, userID: session.userID)
                let local = SyncPayload(history: WatchHistory.shared.entries, progress: WatchHistory.shared.progress,
                                        library: Library.shared.entries, tombstones: Tombstones.all)
                var merged = remote.payload.map { SyncPayload.merge(local, $0) } ?? local
                merged.history = merged.history.map { e in
                    var e = e
                    e.episode.sources = []
                    return e
                }
                let changed = remote.payload.map { Self.fingerprint($0) != Self.fingerprint(merged) } ?? true
                if changed, let r = remote.payload {
                    Diag.log("account", "diff", Self.diff(r, merged))
                }
                if changed {
                    let ok = try await upload(merged, token: token, userID: session.userID, previous: remote.stamp,
                                              exists: remote.exists)
                    if !ok {
                        Diag.log("account", "upload-conflict", ["attempt": attempt])
                        if attempt < 4 { continue }
                        throw AccountError.server(409, "облако меняется другим устройством, попробую позже")
                    }
                }
                // Anything the user did while we were waiting on the network must survive.
                let now = SyncPayload(history: WatchHistory.shared.entries, progress: WatchHistory.shared.progress,
                                      library: Library.shared.entries, tombstones: Tombstones.all)
                let edited = Self.fingerprint(now) != Self.fingerprint(local)
                let final = edited ? SyncPayload.merge(now, merged) : merged
                if edited {
                    rerun = true
                    Diag.log("account", "edited-during-sync")
                }
                WatchHistory.shared.replace(entries: final.history, progress: final.progress)
                Library.shared.replace(final.library)
                Tombstones.replace(final.tombstones)
                if changed { RealtimeSync.shared.notifyChanged() }
                RealtimeSync.shared.connect(userID: session.userID, token: token)
                lastSync = Date()
                UserDefaults.standard.set(lastSync, forKey: "account.lastSync")
                error = nil
                let watched = merged.progress.values.filter(\.watched).count
                cloudSummary = "В облаке: \(merged.library.count) в «Моё», \(merged.history.count) в истории, \(watched) просмотренных серий"
                Diag.log("account", "synced", ["history": merged.history.count, "library": merged.library.count,
                                               "progress": merged.progress.count, "uploaded": changed,
                                               "remoteLibrary": remote.payload?.library.count ?? -1,
                                               "localLibrary": local.library.count, "user": String(session.userID.prefix(8))])
                return
            }
        } catch {
            self.error = error.localizedDescription
            Diag.log("account", "sync-failed", ["error": error.localizedDescription])
        }
    }

    /// Which parts differ between the cloud copy and what we are about to upload.
    private static func diff(_ r: SyncPayload, _ m: SyncPayload) -> [String: Any] {
        func fp<T: Encodable>(_ v: T) -> Data? {
            let enc = JSONEncoder()
            enc.outputFormatting = [.sortedKeys]
            enc.dateEncodingStrategy = .custom { d, e in var c = e.singleValueContainer(); try c.encode(ms(d)) }
            return try? enc.encode(v)
        }
        let libKeys = Set(r.library.keys).union(m.library.keys).filter { fp(r.library[$0]) != fp(m.library[$0]) }
        let progKeys = Set(r.progress.keys).union(m.progress.keys).filter { fp(r.progress[$0]) != fp(m.progress[$0]) }
        return ["library": libKeys.map { String($0.suffix(40)) }.sorted().prefix(5).joined(separator: " "),
                "progress": progKeys.count, "history": fp(r.history) != fp(m.history),
                "tombstones": fp(r.tombstones) != fp(m.tombstones)]
    }

    private nonisolated static func ms(_ d: Date?) -> Double { ((d ?? .distantPast).timeIntervalSinceReferenceDate * 1000).rounded() }

    /// Same encoding the cloud copy goes through, so an unchanged payload compares equal.
    private static func fingerprint(_ p: SyncPayload) -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        // Devices print the same date with slightly different digits; compare at millisecond precision.
        enc.dateEncodingStrategy = .custom { date, encoder in
            var c = encoder.singleValueContainer()
            try c.encode((date.timeIntervalSinceReferenceDate * 1000).rounded())
        }
        guard let raw = try? JSONEncoder().encode(p), let obj = try? JSONSerialization.jsonObject(with: raw),
              let again = try? JSONSerialization.data(withJSONObject: obj),
              let back = try? JSONDecoder().decode(SyncPayload.self, from: again) else { return nil }
        return try? enc.encode(back)
    }

    private func authenticate(path: String, email: String, password: String) async -> Bool {
        error = nil
        info = nil
        guard SupabaseConfig.isConfigured else { error = "Синхронизация ещё не настроена"; return false }
        do {
            let json = try await call(path, method: "POST", body: ["email": email, "password": password])
            guard let s = parseSession(json, fallbackEmail: email) else {
                if json["id"] != nil || (json["user"] as? [String: Any])?["id"] != nil {
                    info = "Аккаунт создан. Подтверди почту по ссылке из письма, потом войди."
                } else {
                    error = "Не удалось войти"
                }
                return false
            }
            store(s)
            await syncNow()
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func store(_ s: AuthSession) {
        session = s
        if let data = try? JSONEncoder().encode(s) { Keychain.save(data, "session") }
    }

    private func parseSession(_ json: [String: Any], fallbackEmail: String) -> AuthSession? {
        guard let access = json["access_token"] as? String, let refresh = json["refresh_token"] as? String,
              let user = json["user"] as? [String: Any], let id = user["id"] as? String else { return nil }
        let expires = (json["expires_in"] as? Double) ?? 3600
        return AuthSession(accessToken: access, refreshToken: refresh, expiresAt: Date().addingTimeInterval(expires - 60),
                           userID: id, email: user["email"] as? String ?? fallbackEmail)
    }

    private func validToken() async throws -> String {
        guard let s = session else { throw AccountError.notSignedIn }
        if s.expiresAt > Date() { return s.accessToken }
        let json = try await call("/auth/v1/token?grant_type=refresh_token", method: "POST",
                                  body: ["refresh_token": s.refreshToken])
        guard let fresh = parseSession(json, fallbackEmail: s.email) else {
            signOut()
            throw AccountError.expired
        }
        store(fresh)
        return fresh.accessToken
    }

    private struct Remote {
        var payload: SyncPayload?
        var stamp: String?
        var exists: Bool
    }

    private func fetchRemote(token: String, userID: String) async throws -> Remote {
        let (data, status) = try await raw("/rest/v1/user_data?select=data,updated_at&user_id=eq.\(userID)", method: "GET",
                                           body: nil, token: token)
        guard (200..<300).contains(status) else { throw AccountError.server(status, String(decoding: data, as: UTF8.self)) }
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]], let row = rows.first else {
            return Remote(payload: nil, stamp: nil, exists: false)
        }
        let stamp = row["updated_at"] as? String
        guard let obj = row["data"], let dict = obj as? [String: Any], !dict.isEmpty,
              JSONSerialization.isValidJSONObject(obj) else { return Remote(payload: nil, stamp: stamp, exists: true) }
        do {
            let p = try JSONDecoder().decode(SyncPayload.self, from: JSONSerialization.data(withJSONObject: obj))
            return Remote(payload: p, stamp: stamp, exists: true)
        } catch {
            Diag.log("account", "remote-decode-failed", ["error": "\(error)".prefix(300).description, "bytes": data.count])
            throw AccountError.server(0, "не удалось прочитать данные из облака, они не перезаписаны")
        }
    }

    /// Writes only if nobody changed the cloud copy since we read it; returns false on a lost race.
    private func upload(_ payload: SyncPayload, token: String, userID: String, previous: String?,
                        exists: Bool) async throws -> Bool {
        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload))
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let now = fmt.string(from: Date())
        let data: Data, status: Int
        if exists {
            var path = "/rest/v1/user_data?user_id=eq.\(userID)"
            if let previous, let q = previous.addingPercentEncoding(withAllowedCharacters: .alphanumerics) {
                path += "&updated_at=eq.\(q)"
            }
            (data, status) = try await raw(path, method: "PATCH", body: ["data": obj, "updated_at": now], token: token,
                                           extra: ["Prefer": "return=representation"])
        } else {
            (data, status) = try await raw("/rest/v1/user_data", method: "POST",
                                           body: [["user_id": userID, "data": obj, "updated_at": now]], token: token,
                                           extra: ["Prefer": "return=representation"])
        }
        Diag.log("account", "upload", ["status": status, "bytes": data.count, "patch": exists])
        if status == 409 { return false }
        guard (200..<300).contains(status) else { throw AccountError.server(status, String(decoding: data, as: UTF8.self)) }
        let rows = (try? JSONSerialization.jsonObject(with: data) as? [Any]) ?? []
        return !rows.isEmpty
    }

    private func call(_ path: String, method: String, body: Any?) async throws -> [String: Any] {
        let (data, status) = try await raw(path, method: method, body: body, token: nil)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (200..<300).contains(status) else {
            let msg = (json["error_description"] ?? json["msg"] ?? json["message"] ?? json["error_code"] ?? json["error"]) as? String
            throw AccountError.server(status, msg ?? "")
        }
        return json
    }

    private func raw(_ path: String, method: String, body: Any?, token: String?,
                     extra: [String: String] = [:]) async throws -> (Data, Int) {
        guard let url = URL(string: SupabaseConfig.url + path) else { throw SiteError.badURL }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue(SupabaseConfig.anonKey, forHTTPHeaderField: "apikey")
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        extra.forEach { req.setValue($1, forHTTPHeaderField: $0) }
        if let body { req.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        return (data, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }
}

enum AccountError: LocalizedError {
    case notSignedIn, expired, server(Int, String)

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Ты не вошёл в аккаунт"
        case .expired: return "Сессия истекла, войди снова"
        case .server(let code, let msg):
            let m = msg.lowercased()
            if m.contains("invalid login") || m.contains("invalid_credentials") { return "Неверная почта или пароль" }
            if m.contains("already registered") || m.contains("user_already_exists") { return "Такой аккаунт уже есть, просто войди" }
            if m.contains("email not confirmed") || m.contains("email_not_confirmed") { return "Почта не подтверждена. Открой письмо от Supabase и нажми ссылку." }
            if m.contains("password") { return "Пароль слишком простой: нужно минимум 6 символов" }
            if m.contains("rate limit") || code == 429 { return "Слишком много попыток, подожди минуту" }
            return msg.isEmpty ? "Ошибка сервера (\(code))" : "Ошибка сервера (\(code)): \(msg.prefix(120))"
        }
    }
}

@MainActor
final class RealtimeSync {
    static let shared = RealtimeSync()

    private var socket: URLSessionWebSocketTask?
    private var heartbeat: Timer?
    private var userID: String?
    private var topic = ""
    private var ref = 0
    private var joined = false
    private var reconnectTask: Task<Void, Never>?

    let deviceID: String = {
        if let id = UserDefaults.standard.string(forKey: "sync.device") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "sync.device")
        return id
    }()

    func connect(userID: String, token: String) {
        if self.userID == userID, socket != nil { return }
        disconnect()
        let host = SupabaseConfig.url.replacingOccurrences(of: "https://", with: "wss://")
        guard let url = URL(string: "\(host)/realtime/v1/websocket?apikey=\(SupabaseConfig.anonKey)&vsn=1.0.0") else { return }
        self.userID = userID
        topic = "realtime:kinogo-sync-\(userID)"
        let ws = URLSession.shared.webSocketTask(with: url)
        socket = ws
        ws.resume()
        send(["topic": topic, "event": "phx_join", "join_ref": "1",
              "payload": ["config": ["broadcast": ["ack": false, "self": false], "presence": ["key": ""], "private": false],
                          "access_token": token]])
        heartbeat = Timer.scheduledTimer(withTimeInterval: 25, repeats: true) { _ in
            Task { @MainActor in
                RealtimeSync.shared.send(["topic": "phoenix", "event": "heartbeat", "payload": [String: Any]()])
                RealtimeSync.shared.announceDevice()
            }
        }
        listen(ws)
    }

    func disconnect() {
        reconnectTask?.cancel()
        heartbeat?.invalidate()
        heartbeat = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        userID = nil
        joined = false
    }

    /// Tells the account's other devices where this one can be reached in the local network.
    func announceDevice(ask: Bool = false) {
        guard socket != nil, joined else { return }
        let server = TransferServer.shared
        send(["topic": topic, "event": "broadcast", "join_ref": "1",
              "payload": ["type": "broadcast", "event": "device",
                          "payload": ["device": deviceID, "name": TransferServer.deviceName,
                                      "host": TransferServer.localIPv4() ?? "", "port": server.port, "ask": ask]]])
    }

    func notifyChanged() {
        guard socket != nil else { return }
        send(["topic": topic, "event": "broadcast", "join_ref": "1",
              "payload": ["type": "broadcast", "event": "changed", "payload": ["device": deviceID]]])
    }

    private func send(_ message: [String: Any]) {
        guard let socket else { return }
        ref += 1
        var m = message
        m["ref"] = String(ref)
        guard let data = try? JSONSerialization.data(withJSONObject: m), let text = String(data: data, encoding: .utf8) else { return }
        socket.send(.string(text)) { _ in }
    }

    private func listen(_ ws: URLSessionWebSocketTask) {
        ws.receive { result in
            Task { @MainActor in
                guard ws === RealtimeSync.shared.socket else { return }
                switch result {
                case .success(let message):
                    if case .string(let text) = message { RealtimeSync.shared.handle(text) }
                    RealtimeSync.shared.listen(ws)
                case .failure(let error):
                    Diag.log("account", "realtime-closed", ["error": error.localizedDescription])
                    RealtimeSync.shared.scheduleReconnect()
                }
            }
        }
    }

    private func handle(_ text: String) {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              let event = obj["event"] as? String else { return }
        let payload = obj["payload"] as? [String: Any]
        switch event {
        case "phx_reply":
            if !joined, (payload?["status"] as? String) == "ok" {
                joined = true
                Diag.log("account", "realtime-joined")
                announceDevice(ask: true)
            } else if (payload?["status"] as? String) == "error" {
                Diag.log("account", "realtime-error", ["response": "\(payload?["response"] ?? "")".prefix(200).description])
            }
        case "broadcast":
            let inner = payload?["payload"] as? [String: Any]
            if (payload?["event"] as? String) == "device", let inner, let device = inner["device"] as? String,
               device != deviceID {
                TransferServer.shared.noteAccountPeer(device: device, name: inner["name"] as? String ?? "Устройство",
                                                      host: inner["host"] as? String ?? "",
                                                      port: (inner["port"] as? NSNumber)?.intValue ?? 0)
                if (inner["ask"] as? Bool) == true { announceDevice() }
            }
            if (payload?["event"] as? String) == "changed", (inner?["device"] as? String) != deviceID {
                Diag.log("account", "realtime-changed")
                Task { await Account.shared.syncNow() }
            }
        default:
            break
        }
    }

    private func scheduleReconnect() {
        let uid = userID
        disconnect()
        guard uid != nil else { return }
        reconnectTask = Task {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            await Account.shared.syncNow()
        }
    }
}
