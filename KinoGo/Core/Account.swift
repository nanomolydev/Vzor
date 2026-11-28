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

    static func save(_ data: Data, _ key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func load(_ key: String) -> Data? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: key, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }

    static func delete(_ key: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: key]
        SecItemDelete(query as CFDictionary)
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

    static func merge(_ a: SyncPayload, _ b: SyncPayload) -> SyncPayload {
        let tomb = a.tombstones.merging(b.tombstones) { max($0, $1) }

        var history: [String: WatchEntry] = [:]
        for e in a.history + b.history where (history[e.id]?.updated ?? .distantPast) < e.updated {
            history[e.id] = e
        }
        let mergedHistory = history.values
            .filter { e in tomb["h:" + e.id].map { $0 < e.updated } ?? true }
            .sorted { $0.updated > $1.updated }

        var progress = a.progress
        for (k, v) in b.progress {
            guard let old = progress[k] else { progress[k] = v; continue }
            if (old.updated ?? .distantPast) < (v.updated ?? .distantPast) { progress[k] = v }
        }
        progress = progress.filter { k, v in tomb["p:" + k].map { $0 < (v.updated ?? .distantPast) } ?? true }

        var library = a.library
        for (k, v) in b.library where (library[k]?.updated ?? .distantPast) < v.updated {
            library[k] = v
        }
        library = library.filter { k, v in tomb["l:" + k].map { $0 < v.updated } ?? true }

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
        ticker = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in await Account.shared.syncNow() }
        }
    }

    func stopPeriodicSync() {
        ticker?.invalidate()
        ticker = nil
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
        session = nil
        Keychain.delete("session")
        lastSync = nil
        UserDefaults.standard.removeObject(forKey: "account.lastSync")
    }

    func scheduleSync() {
        guard session != nil else { return }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            guard !Task.isCancelled else { return }
            await syncNow()
        }
    }

    func syncNow() async {
        guard SupabaseConfig.isConfigured, let session, !syncing else { return }
        syncing = true
        defer { syncing = false }
        do {
            let token = try await validToken()
            let remote = try await fetchRemote(token: token, userID: session.userID)
            let local = SyncPayload(history: WatchHistory.shared.entries, progress: WatchHistory.shared.progress,
                                    library: Library.shared.entries, tombstones: Tombstones.all)
            var merged = remote.map { SyncPayload.merge(local, $0) } ?? local
            merged.history = merged.history.map { e in
                var e = e
                e.episode.sources = []
                return e
            }
            WatchHistory.shared.replace(entries: merged.history, progress: merged.progress)
            Library.shared.replace(merged.library)
            Tombstones.replace(merged.tombstones)
            try await upload(merged, token: token, userID: session.userID)
            lastSync = Date()
            UserDefaults.standard.set(lastSync, forKey: "account.lastSync")
            error = nil
            let watched = merged.progress.values.filter(\.watched).count
            cloudSummary = "В облаке: \(merged.library.count) в «Моё», \(merged.history.count) в истории, \(watched) просмотренных серий"
            Diag.log("account", "synced", ["history": merged.history.count, "library": merged.library.count,
                                           "progress": merged.progress.count])
        } catch {
            self.error = error.localizedDescription
            Diag.log("account", "sync-failed", ["error": error.localizedDescription])
        }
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

    private func fetchRemote(token: String, userID: String) async throws -> SyncPayload? {
        let (data, status) = try await raw("/rest/v1/user_data?select=data&user_id=eq.\(userID)", method: "GET",
                                           body: nil, token: token)
        guard (200..<300).contains(status) else { throw AccountError.server(status, String(decoding: data, as: UTF8.self)) }
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let obj = rows.first?["data"], let dict = obj as? [String: Any], !dict.isEmpty,
              JSONSerialization.isValidJSONObject(obj) else { return nil }
        do {
            return try JSONDecoder().decode(SyncPayload.self, from: JSONSerialization.data(withJSONObject: obj))
        } catch {
            Diag.log("account", "remote-decode-failed", ["error": "\(error)".prefix(300).description, "bytes": data.count])
            throw AccountError.server(0, "не удалось прочитать данные из облака, они не перезаписаны")
        }
    }

    private func upload(_ payload: SyncPayload, token: String, userID: String) async throws {
        let obj = try JSONSerialization.jsonObject(with: JSONEncoder().encode(payload))
        let body: [[String: Any]] = [["user_id": userID, "data": obj,
                                      "updated_at": ISO8601DateFormatter().string(from: Date())]]
        let (data, status) = try await raw("/rest/v1/user_data?on_conflict=user_id", method: "POST", body: body,
                                           token: token, extra: ["Prefer": "resolution=merge-duplicates,return=minimal"])
        Diag.log("account", "upload", ["status": status, "bytes": (try? JSONSerialization.data(withJSONObject: body).count) ?? 0])
        guard (200..<300).contains(status) else { throw AccountError.server(status, String(decoding: data, as: UTF8.self)) }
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
