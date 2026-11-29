import Foundation

struct AppError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct FamilySettings: Equatable {
    var patterns: [String] = []
    var debug = false
}

struct Device: Identifiable {
    let id: String
    let name: String
    let requested: Double
    let approved: Double
    var needsApproval: Bool { requested > approved }
}

struct Visit: Identifiable {
    let id: String
    let device: String
    let url: String
    let date: Date
    let blocked: Bool
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor final class Firebase {
    let database: URL
    let apiKey: String
    private(set) var uid = ""
    private var idToken = ""
    private var refreshToken = ""
    private var expiration = Date.distantPast
    private let network: URLSession

    init(project: String, databaseURL: String, apiKey: String, configuration: URLSessionConfiguration = .ephemeral) throws {
        let origin = databaseURL.isEmpty ? "https://\(project)-default-rtdb.firebaseio.com" : databaseURL
        guard !project.isEmpty, !apiKey.isEmpty, let url = URL(string: origin),
              url.scheme == "https", let host = url.host,
              host.hasSuffix(".firebaseio.com") || host.hasSuffix(".firebasedatabase.app"),
              url.user == nil, url.password == nil, url.port == nil, url.query == nil,
              url.fragment == nil, ["", "/"].contains(url.path)
        else { throw AppError("Укажите ID проекта, Web API Key и корректный HTTPS-адрес Realtime Database из Firebase Console.") }
        database = url
        self.apiKey = apiKey
        network = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    deinit { network.invalidateAndCancel() }

    private func request(_ endpoint: URL, query: [URLQueryItem] = [], method: String = "GET",
                         json: Any? = nil, form: Data? = nil, headers: [String: String] = [:])
        async throws -> (Any, HTTPURLResponse) {
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        else { throw AppError("Некорректный адрес Firebase.") }
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw AppError("Некорректный запрос Firebase.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: json, options: .fragmentsAllowed)
        } else if let form {
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            request.httpBody = form
        }
        let (data, response) = try await network.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AppError("Нет ответа Firebase.") }
        let payload = (try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)) ?? NSNull()
        if http.statusCode == 412 { throw AppError("Данные изменились. Обновите их перед повторной попыткой.") }
        guard (200..<300).contains(http.statusCode) else {
            let detail = (payload as? [String: Any])?["error"]
            let message = detail as? String ?? (detail as? [String: Any])?["message"] as? String
            throw AppError("Firebase (\(http.statusCode)): \(message ?? "Запрос отклонён")")
        }
        return (payload, http)
    }

    func signIn(email: String, password: String) async throws {
        let endpoint = URL(string: "https://identitytoolkit.googleapis.com/v1/accounts:signInWithPassword")!
        let (payload, _) = try await request(endpoint, query: [.init(name: "key", value: apiKey)], method: "POST",
                                             json: ["email": email, "password": password, "returnSecureToken": true])
        guard let values = payload as? [String: Any], let user = values["localId"] as? String,
              Self.validKey(user), let token = values["idToken"] as? String,
              let refresh = values["refreshToken"] as? String else { throw AppError("Некорректный ответ при входе.") }
        uid = user
        updateTokens(id: token, refresh: refresh, seconds: values["expiresIn"])
    }

    private func updateTokens(id: String, refresh: String, seconds: Any?) {
        idToken = id
        refreshToken = refresh
        expiration = Date().addingTimeInterval(Double(seconds as? String ?? "") ?? 3600)
    }

    private func ensureSession() async throws {
        guard Date().addingTimeInterval(60) >= expiration else { return }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let encoded = refreshToken.addingPercentEncoding(withAllowedCharacters: allowed)
        else { throw AppError("Войдите в аккаунт повторно.") }
        let endpoint = URL(string: "https://securetoken.googleapis.com/v1/token")!
        let (payload, _) = try await request(endpoint, query: [.init(name: "key", value: apiKey)], method: "POST",
                                             form: Data("grant_type=refresh_token&refresh_token=\(encoded)".utf8))
        guard let values = payload as? [String: Any], values["user_id"] as? String == uid,
              let token = values["id_token"] as? String, let refresh = values["refresh_token"] as? String
        else { throw AppError("Сессия истекла. Войдите повторно.") }
        updateTokens(id: token, refresh: refresh, seconds: values["expires_in"])
    }

    static func validKey(_ key: String) -> Bool {
        key.range(of: #"^[A-Za-z0-9_-]{1,128}$"#, options: .regularExpression) != nil &&
            !key.contains(where: { $0.isNewline })
    }

    private func family(_ path: [String] = [], query: [URLQueryItem] = [], method: String = "GET",
                        json: Any? = nil, headers: [String: String] = [:]) async throws -> (Any, HTTPURLResponse) {
        try await ensureSession()
        let url = (["families", uid] + path).reduce(database) { $0.appendingPathComponent($1) }.appendingPathExtension("json")
        return try await request(url, query: query + [.init(name: "auth", value: idToken)],
                                 method: method, json: json, headers: headers)
    }

    private func decodedSettings(_ payload: Any) -> FamilySettings {
        let values = payload as? [String: Any] ?? [:]
        let patterns: [String]
        if let array = values["blockedPatterns"] as? [Any] {
            patterns = array.compactMap { $0 as? String }
        } else if let indexed = values["blockedPatterns"] as? [String: String] {
            patterns = indexed.sorted { (Int($0.key) ?? 0) < (Int($1.key) ?? 0) }.map(\.value)
        } else { patterns = [] }
        return FamilySettings(patterns: patterns, debug: values["debugEnabled"] as? Bool ?? false)
    }

    func settings() async throws -> FamilySettings {
        let (payload, _) = try await family(["settings"])
        return decodedSettings(payload)
    }

    func save(settings: FamilySettings, replacing original: FamilySettings) async throws {
        let (payload, http) = try await family(["settings"], headers: ["X-Firebase-ETag": "true"])
        guard decodedSettings(payload) == original, let etag = http.value(forHTTPHeaderField: "ETag") else {
            throw AppError("Настройки были изменены. Нажмите «Загрузить из Firebase» и повторите правку.")
        }
        var updated = payload as? [String: Any] ?? [:]
        updated["blockedPatterns"] = settings.patterns
        updated["debugEnabled"] = settings.debug
        _ = try await family(["settings"], method: "PUT", json: updated, headers: ["if-match": etag])
    }

    func devices() async throws -> [Device] {
        let (payload, _) = try await family(["devices"])
        return (payload as? [String: [String: Any]] ?? [:]).map { id, record in
            Device(id: id, name: record["name"] as? String ?? id, requested: record["removalRequestedAt"] as? Double ?? 0,
                   approved: record["removalApprovedAt"] as? Double ?? 0)
        }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
    }

    func register(id: String, name: String) async throws {
        guard Self.validKey(id), id != uid, !name.isEmpty else { throw AppError("Укажите имя и UID отдельного детского аккаунта Firebase.") }
        _ = try await family(method: "PATCH", json: ["members/\(id)": true, "devices/\(id)/name": name])
    }

    func approve(_ device: Device) async throws {
        let path = ["devices", device.id]
        let (payload, http) = try await family(path, headers: ["X-Firebase-ETag": "true"])
        guard var values = payload as? [String: Any], let etag = http.value(forHTTPHeaderField: "ETag"),
              values["removalRequestedAt"] as? Double == device.requested,
              device.requested > (values["removalApprovedAt"] as? Double ?? 0)
        else { throw AppError("Запрос изменился. Обновите список устройств.") }
        values["removalApprovedAt"] = [".sv": "timestamp"]
        _ = try await family(path, method: "PUT", json: values, headers: ["if-match": etag])
    }

    func visits(device: Device) async throws -> [Visit] {
        let query = [URLQueryItem(name: "orderBy", value: "\"timestamp\""), URLQueryItem(name: "limitToLast", value: "200")]
        let (payload, _) = try await family(["visits", device.id], query: query)
        return (payload as? [String: [String: Any]] ?? [:]).compactMap { key, record in
            guard let url = record["url"] as? String, let timestamp = record["timestamp"] as? Double,
                  let blocked = record["blocked"] as? Bool else { return nil }
            return Visit(id: device.id + "/" + key, device: device.name, url: url,
                         date: Date(timeIntervalSince1970: timestamp / 1000), blocked: blocked)
        }
    }
}
