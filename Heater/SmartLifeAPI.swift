import CryptoKit
import Foundation

/// One client per linked account. Tokens and membership stay in memory.
actor SmartLifeAPI: SmartLifeServing {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    private let account: SmartLifeAccount
    private let transport: Transport
    private var token: (value: String, expires: Date)?
    private var tokenRequest: Task<String, Error>?
    private var listRequest: Task<[SmartLifeDevice], Error>?
    private var linkedIDs: Set<String>?
    private var useCursor = false

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForResource = 20
        return URLSession(configuration: config, delegate: SmartLifeNoRedirect(), delegateQueue: nil)
    }()

    init(account: SmartLifeAccount) {
        self.init(account: account, transport: { try await Self.session.data(for: $0) })
    }

    init(account: SmartLifeAccount, transport: @escaping Transport) {
        self.account = account
        self.transport = transport
    }

    func devices() async throws -> [SmartLifeDevice] {
        try Task.checkCancellation()
        guard account.isValid else { throw Failure.credentials }
        if let listRequest { return try await listRequest.value }
        linkedIDs = nil
        let task = Task { try await self.loadDevices() }
        listRequest = task
        defer { listRequest = nil }
        return try await withTaskCancellationHandler(operation: {
            try await task.value
        }, onCancel: { task.cancel() })
    }

    private func loadDevices() async throws -> [SmartLifeDevice] {
        // The Smart Home endpoint includes status. Some projects only grant IoT Core.
        // Both endpoints must always be scoped to the same linked Smart Life UID.
        let devices: [SmartLifeDevice]
        do {
            devices = try await pages(cursor: useCursor)
        } catch let failure as Failure where !useCursor && (failure == .access || failure == .incompatible) {
            devices = try await pages(cursor: true)
            useCursor = true
        }
        try Task.checkCancellation()
        linkedIDs = Set(devices.map(\.id))
        return devices
    }

    private func pages(cursor: Bool) async throws -> [SmartLifeDevice] {
        var devices = [SmartLifeDevice]()
        var ids = Set<String>()
        var keys = Set<String>()
        var lastKey = ""
        for number in 1...20 {
            let rows: [Row]
            let hasMore: Bool
            if cursor {
                let path = "/v1.2/iot-03/devices?\(lastKey)page_size=200&source_id=\(account.uid)&source_type=tuyaUser"
                let page: Page = try await authorized(path)
                rows = page.list
                hasMore = page.has_more
                if hasMore {
                    guard let key = page.last_row_key, (1...1024).contains(key.utf8.count),
                          keys.insert(key).inserted,
                          let encoded = key.addingPercentEncoding(withAllowedCharacters: Self.unreserved)
                    else { throw Failure.invalidResponse }
                    lastKey = "last_row_key=\(encoded)&"
                }
            } else {
                let path = "/v1.0/users/\(account.uid)/devices?page_no=\(number)&page_size=50"
                rows = try await authorized(path)
                hasMore = rows.count >= 50
            }
            let previousCount = devices.count
            for row in rows {
                guard Self.validID(row.id) else { throw Failure.invalidResponse }
                if ids.insert(row.id).inserted {
                    devices.append(SmartLifeDevice(id: row.id, name: row.name ?? "", category: row.category ?? "",
                                                   online: row.online, productName: row.product_name, status: row.status ?? []))
                }
            }
            if !hasMore { return devices }
            guard devices.count > previousCount else { throw Failure.invalidResponse }
        }
        throw Failure.tooManyPages
    }

    func status(id: String) async throws -> [SmartLifeStatus] {
        try await requireLinked(id)
        return try await authorized("/v1.0/iot-03/devices/\(id)/status")
    }

    func specifications(id: String) async throws -> [SmartLifeSpecification] {
        try await requireLinked(id)
        let result: Specification = try await authorized("/v1.0/iot-03/devices/\(id)/specification")
        return result.status
    }

    private func requireLinked(_ id: String) async throws {
        guard Self.validID(id) else { throw Failure.notLinked }
        if linkedIDs == nil { _ = try await devices() }
        guard linkedIDs?.contains(id) == true else { throw Failure.notLinked }
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")

    private static func validID(_ id: String) -> Bool {
        (1...128).contains(id.utf8.count) && id != "." && id != ".." && id.unicodeScalars.allSatisfy(unreserved.contains)
    }

    private func authorized<T: Decodable>(_ path: String) async throws -> T {
        for _ in 0...1 {
            try Task.checkCancellation()
            let access = try await accessToken()
            do {
                return try await get(path, token: access)
            } catch Failure.expired {
                if token?.value == access { token = nil }
            }
        }
        throw Failure.expired
    }

    private func accessToken() async throws -> String {
        if let token, token.expires.timeIntervalSinceNow > 60 { return token.value }
        if let tokenRequest { return try await tokenRequest.value }
        let task = Task<String, Error> {
            let started = Date()
            let result: Token
            do {
                result = try await self.get("/v1.0/token?grant_type=1", token: nil)
            } catch let failure as Failure where failure == .access || failure == .incompatible || failure == .expired {
                throw Failure.credentials
            }
            guard (1...4096).contains(result.access_token.utf8.count),
                  result.access_token.utf8.allSatisfy({ (33...126).contains($0) }),
                  result.expire_time > 0 else { throw Failure.invalidResponse }
            self.token = (result.access_token, started.addingTimeInterval(TimeInterval(result.expire_time)))
            return result.access_token
        }
        tokenRequest = task
        defer { tokenRequest = nil }
        return try await task.value
    }

    private func get<T: Decodable>(_ path: String, token: String?) async throws -> T {
        try Task.checkCancellation()
        guard let url = URL(string: "https://\(account.region.host)\(path)") else { throw Failure.invalidResponse }
        let timestamp = String(Int64(Date().timeIntervalSince1970 * 1000))
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let signature = Self.signature(account: account, token: token, timestamp: timestamp, nonce: nonce, path: path)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        request.setValue(account.clientID, forHTTPHeaderField: "client_id")
        request.setValue(token, forHTTPHeaderField: "access_token")
        request.setValue(timestamp, forHTTPHeaderField: "t")
        request.setValue(nonce, forHTTPHeaderField: "nonce")
        request.setValue("HMAC-SHA256", forHTTPHeaderField: "sign_method")
        request.setValue(signature, forHTTPHeaderField: "sign")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request)
        } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            // A transport error can include the full URL with the linked UID.
            throw Failure.network
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse, http.url == url else { throw Failure.invalidResponse }
        switch http.statusCode {
        case 200: break
        case 401: throw Failure.expired
        case 403: throw Failure.access
        case 404, 405: throw Failure.incompatible
        case 429: throw Failure.busy
        default: throw Failure.network
        }
        guard !data.isEmpty, data.count <= 2_097_152 else { throw Failure.invalidResponse }
        do {
            return try JSONDecoder().decode(Envelope<T>.self, from: data).result
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Failure.invalidResponse
        }
    }

    // Tuya signs the exact sorted, percent-encoded path. Both body and signed headers are empty.
    static func signature(account: SmartLifeAccount, token: String?, timestamp: String, nonce: String, path: String) -> String {
        let emptyHash = SHA256.hash(data: Data()).map { String(format: "%02x", $0) }.joined()
        let message = account.clientID + (token ?? "") + timestamp + nonce + "GET\n\(emptyHash)\n\n\(path)"
        let key = SymmetricKey(data: Data(account.secret.utf8))
        let digest = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key)
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    private struct Token: Decodable {
        let access_token: String
        let expire_time: Int
    }

    // Deliberately omit keys, IP addresses, coordinates and other unrelated device fields.
    private struct Row: Decodable {
        let id: String
        let name, category, product_name: String?
        let online: Bool?
        let status: [SmartLifeStatus]?
    }
    private struct Page: Decodable {
        let list: [Row]
        let has_more: Bool
        let last_row_key: String?
    }
    private struct Specification: Decodable {
        let status: [SmartLifeSpecification]
    }

    private struct Envelope<T: Decodable>: Decodable {
        let result: T
        private enum CodingKeys: CodingKey { case success, code, result }

        init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: CodingKeys.self)
            guard try data.decode(Bool.self, forKey: .success) else {
                let code = (try? data.decode(Int.self, forKey: .code))
                    ?? Int((try? data.decode(String.self, forKey: .code)) ?? "") ?? -1
                switch code {
                case 1001, 1004, 1005, 1008: throw Failure.credentials
                case 1010, 1011, 1012: throw Failure.expired
                case 1013: throw Failure.clock
                case 1106, 28841101, 28841102, 28841105, 28841106, 60009001: throw Failure.access
                case 1108, 2012: throw Failure.incompatible
                case 1110, 1111, 1113, 1199, 28841004, 28841104: throw Failure.busy
                case 28841001, 28841002, 28841003, 28841103: throw Failure.subscription
                case 2002, 2006, 2010: throw Failure.notLinked
                default: throw Failure.provider
                }
            }
            guard let value = try? data.decode(T.self, forKey: .result) else { throw Failure.incompatible }
            result = value
        }
    }

    private enum Failure: LocalizedError {
        case credentials, expired, clock, access, subscription, notLinked, busy, network
        case invalidResponse, incompatible, tooManyPages, provider

        var errorDescription: String? {
            switch self {
            case .credentials: return "Проверьте Client ID, Client Secret и центр обработки данных проекта Tuya."
            case .expired: return "Сеанс Tuya завершён. Повторите подключение."
            case .clock: return "Проверьте дату и время на iPhone и повторите запрос."
            case .access: return "Проверьте права проекта Tuya на чтение устройств и привязку Smart Life."
            case .subscription: return "Проверьте срок действия облачных сервисов в проекте Tuya."
            case .notLinked: return "Устройство недоступно. Проверьте UID и привязку аккаунта Smart Life."
            case .busy: return "Tuya временно ограничила запросы. Повторите позже."
            case .network: return "Нет связи с Tuya. Проверьте интернет и повторите попытку."
            case .invalidResponse, .incompatible: return "Не удалось прочитать ответ Tuya. Повторите попытку позже."
            case .tooManyPages: return "В аккаунте слишком много устройств для загрузки за один раз."
            case .provider: return "Tuya отклонила запрос. Проверьте проект и привязку аккаунта Smart Life."
            }
        }
    }
}

private final class SmartLifeNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
