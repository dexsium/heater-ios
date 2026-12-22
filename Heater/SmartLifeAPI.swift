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
    private var plugs = [String: Bool]()
    private var sensors = [String: Bool]()
    private var plugSchemas = [String: SmartLifePlugSchema]()
    private var schemaRequests = [String: Task<SmartLifePlugSchema, Error>]()
    private var catalogRevision = UUID()
    private var pendingWrites = Set<String>()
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
        plugs.removeAll()
        sensors.removeAll()
        plugSchemas.removeAll()
        catalogRevision = UUID()
        for request in schemaRequests.values { request.cancel() }
        schemaRequests.removeAll()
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
        var devices: [SmartLifeDevice]
        if useCursor {
            devices = try await pages(cursor: true)
        } else {
            do {
                devices = try await pages(cursor: false)
            } catch let rejected as Rejection where rejected.canUseIoTCore {
                devices = try await pages(cursor: true)
                useCursor = true
            }
            // Some Smart Home projects return an empty first page even when
            // IoT Core lists devices. Never broaden the request to all accounts.
            if !useCursor && devices.isEmpty {
                devices = try await pages(cursor: true)
                useCursor = !devices.isEmpty
            }
        }
        try Task.checkCancellation()
        linkedIDs = Set(devices.map(\.id))
        for device in devices {
            if device.isPlug { plugs[device.id] = device.online == true }
            if device.isClimateSensor { sensors[device.id] = device.online == true }
        }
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
        if plugs[id] != nil { return try await plugSchema(id: id).status }
        let result: Specification = try await authorized("/v1.0/iot-03/devices/\(id)/specification")
        return result.status
    }

    func plugSchema(id: String) async throws -> SmartLifePlugSchema {
        try await controlSchema(id: id, sensor: false)
    }

    func sensorSchema(id: String) async throws -> SmartLifePlugSchema {
        try await controlSchema(id: id, sensor: true)
    }

    private func controlSchema(id: String, sensor: Bool) async throws -> SmartLifePlugSchema {
        try Task.checkCancellation()
        try await requireLinked(id)
        guard (sensor ? sensors[id] : plugs[id]) != nil else { throw Failure.notLinked }
        if let schema = plugSchemas[id] { return schema }
        // The dashboard and the energy graph can request the same metadata together.
        if let request = schemaRequests[id] { return try await request.value }
        let revision = catalogRevision
        let task = Task<SmartLifePlugSchema, Error> {
            let result: Specification = try await self.authorized("/v1.0/iot-03/devices/\(id)/specification")
            guard revision == self.catalogRevision else { throw Failure.notLinked }
            let schema = SmartLifePlugSchema(status: result.status, functions: result.functions ?? [])
            self.plugSchemas[id] = schema
            return schema
        }
        schemaRequests[id] = task
        defer { if revision == catalogRevision { schemaRequests[id] = nil } }
        return try await task.value
    }

    func plugGET<T: Decodable>(id: String, path: String) async throws -> T {
        guard Self.validID(id), SmartLifeEnergyPeriod.permits(path: path, id: id) else {
            throw Failure.notLinked
        }
        try await requireLinked(id)
        guard plugs[id] != nil else { throw Failure.notLinked }
        return try await authorized(path)
    }

    func sendPlug(id: String, command: SmartLifePlugCommand) async throws {
        try await sendControl(id: id, command: command, sensor: false)
    }

    func sendSensor(id: String, command: SmartLifePlugCommand) async throws {
        try await sendControl(id: id, command: command, sensor: true)
    }

    private func sendControl(id: String, command: SmartLifePlugCommand, sensor: Bool) async throws {
        try await requireLinked(id)
        guard (sensor ? sensors[id] : plugs[id]) == true else { throw Failure.offline }
        guard pendingWrites.insert(id).inserted else { throw Failure.pending }
        defer { pendingWrites.remove(id) }
        let schema = try await controlSchema(id: id, sensor: sensor)
        let allowed = sensor ? schema.allowsSensor(command) : schema.allows(command)
        guard allowed else { throw Failure.unsupported }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let body = try encoder.encode(["commands": [command]])
        let access = try await accessToken()
        // A catalog refresh can remove this device while fetching the schema or token.
        guard (sensor ? sensors[id] : plugs[id]) == true, plugSchemas[id] == schema else { throw Failure.offline }
        let accepted: Bool
        do {
            // A timeout may happen after a relay changed state. Never replay a POST.
            accepted = try await perform("/v1.0/iot-03/devices/\(id)/commands", token: access, body: body)
        } catch let rejected as Rejection {
            if rejected.reason == .expired, token?.value == access { token = nil }
            throw rejected
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw Failure.unconfirmed
        }
        guard accepted else { throw Failure.commandRefused }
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
        for attempt in 0...1 {
            try Task.checkCancellation()
            let access = try await accessToken()
            do {
                return try await perform(path, token: access)
            } catch let rejected as Rejection where rejected.reason == .expired {
                if attempt == 1 { throw rejected }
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
            let result: Token = try await self.perform("/v1.0/token?grant_type=1", token: nil)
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

    private func perform<T: Decodable>(_ path: String, token: String?, body: Data? = nil) async throws -> T {
        try Task.checkCancellation()
        guard let url = URL(string: "https://\(account.region.host)\(path)") else { throw Failure.invalidResponse }
        let timestamp = String(Int64(Date().timeIntervalSince1970 * 1000))
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let signature = Self.signature(account: account, token: token, timestamp: timestamp, nonce: nonce,
                                       path: path, body: body)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.httpMethod = body == nil ? "GET" : "POST"
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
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
        let stage: Stage
        if token == nil { stage = .token }
        else if path.hasPrefix("/v1.0/users/") { stage = .account }
        else if path.hasPrefix("/v1.2/") { stage = .catalog }
        else if path.hasSuffix("/specification") { stage = .schema }
        else if body != nil { stage = .command }
        else if path.contains("/statistics/") { stage = .statistics }
        else { stage = .readings }

        func rejected(_ reason: Failure, code: Int? = nil) -> Rejection {
            Rejection(stage: stage, reason: reason, code: code, http: http.statusCode)
        }
        let decoder = JSONDecoder()
        guard data.count <= 2_097_152 else { throw rejected(.invalidResponse) }
        // Decode only the numeric error identifier. Tuya's free text may
        // contain account information. An HTTP failure can carry a Tuya code.
        let payload = try? decoder.decode(Envelope<T>.self, from: data)
        if let failure = payload, !failure.success, let code = failure.code,
           (1...999_999_999).contains(code) {
            throw rejected(Failure.tuya(code), code: code)
        }
        switch http.statusCode {
        case 200: break
        case 401: throw rejected(token == nil ? .access : .expired)
        case 403: throw rejected(.access)
        case 404, 405: throw rejected(.incompatible)
        case 429: throw rejected(.busy)
        default: throw rejected(.network)
        }
        guard let envelope = payload else { throw rejected(.invalidResponse) }
        guard envelope.success else { throw rejected(.provider) }
        guard let value = envelope.result else { throw rejected(.incompatible) }
        return value
    }

    // Hash exactly the bytes passed to URLSession. No additional headers are signed.
    static func signature(account: SmartLifeAccount, token: String?, timestamp: String, nonce: String,
                          path: String, body: Data? = nil) -> String {
        let hash = SHA256.hash(data: body ?? Data()).map { String(format: "%02x", $0) }.joined()
        let method = body == nil ? "GET" : "POST"
        let message = account.clientID + (token ?? "") + timestamp + nonce + "\(method)\n\(hash)\n\n\(path)"
        let key = SymmetricKey(data: Data(account.secret.utf8))
        let digest = HMAC<SHA256>.authenticationCode(for: Data(message.utf8), using: key)
        return digest.map { String(format: "%02X", $0) }.joined()
    }

    private struct Token: Decodable {
        let access_token: String
        let expire_time: Int

        private enum CodingKeys: CodingKey { case access_token, expire_time }
        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            access_token = try fields.decode(String.self, forKey: .access_token)
            if let seconds = try? fields.decode(Int.self, forKey: .expire_time) {
                expire_time = seconds
            } else {
                let text = try fields.decode(String.self, forKey: .expire_time)
                guard let seconds = Int(text) else {
                    throw DecodingError.dataCorruptedError(forKey: .expire_time, in: fields,
                                                           debugDescription: "Invalid token lifetime")
                }
                expire_time = seconds
            }
        }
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
        let functions: [SmartLifeSpecification]?

        private enum CodingKeys: CodingKey { case status, functions }

        init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: CodingKeys.self)
            status = try data.decode([SmartLifeSpecification].self, forKey: .status)
            // An unrecognized command schema must not break read-only measurements.
            functions = try? data.decode([SmartLifeSpecification].self, forKey: .functions)
        }
    }

    private struct Envelope<T: Decodable>: Decodable {
        let result: T?
        let success: Bool
        let code: Int?

        private enum CodingKeys: CodingKey { case success, code, result }

        init(from decoder: Decoder) throws {
            let data = try decoder.container(keyedBy: CodingKeys.self)
            success = try data.decode(Bool.self, forKey: .success)
            code = (try? data.decode(Int.self, forKey: .code))
                ?? Int((try? data.decode(String.self, forKey: .code)) ?? "")
            result = success ? (try? data.decode(T.self, forKey: .result)) : nil
        }
    }

    private enum Stage: String {
        case token = "Вход в Tuya"
        case account = "Список Smart Life"
        case catalog = "Список IoT Core"
        case readings = "Показания"
        case schema = "Параметры устройства"
        case command = "Управление устройством"
        case statistics = "Расход энергии"
    }

    static func statisticsUnavailable(_ error: Error) -> Bool {
        guard let rejection = error as? Rejection, rejection.stage == .statistics else { return false }
        return [.access, .subscription, .quota, .incompatible].contains(rejection.reason)
    }

    private struct Rejection: LocalizedError {
        let stage: Stage
        let reason: Failure
        let code: Int?
        let http: Int

        var canUseIoTCore: Bool {
            stage == .account && (reason == .access || reason == .incompatible ||
                [2002, 28841101, 28841102, 28841106].contains(code ?? 0))
        }

        var errorDescription: String? {
            let reference = code.map { "код \($0)" } ?? "HTTP \(http)"
            let hint: String
            if code == 28841101 || code == 28841106 {
                hint = stage == .statistics ? "К проекту Tuya не подключён архив расхода." : "К проекту Tuya не подключён этот API."
            } else if reason == .access && stage == .command {
                hint = "Проверьте право управления устройством в проекте Tuya."
            } else if reason == .access && stage == .statistics {
                hint = "Проверьте доступ проекта Tuya к статистике устройства."
            } else if stage == .command && reason == .expired {
                hint = "Сеанс Tuya истёк. Обновите показания устройства."
            } else if stage == .command && [Failure.network, .incompatible, .invalidResponse].contains(reason) {
                hint = Failure.unconfirmed.errorDescription ?? ""
            } else if reason == .access && stage == .token {
                hint = "Проверьте доступ проекта к управлению авторизационными токенами и выбранный центр данных."
            } else if reason == .incompatible && stage == .token {
                hint = "Tuya вернула неожиданный формат ответа при входе."
            } else {
                hint = reason.errorDescription ?? "Запрос отклонён."
            }
            return "\(stage.rawValue) · \(reference). \(hint)"
        }
    }

    private enum Failure: LocalizedError {
        case credentials, expired, clock, access, subscription, notLinked, busy, network
        case invalidResponse, incompatible, tooManyPages, provider
        case secret, clientID, signature, syncing, restrictedIP, region, quota
        case offline, pending, unsupported, commandRefused, unconfirmed

        static func tuya(_ code: Int) -> Failure {
            switch code {
            case 1001: return .secret
            case 1004: return .signature
            case 1005, 1008: return .clientID
            case 1010, 1011, 1012: return .expired
            case 1013: return .clock
            case 1106, 28841105, 60009001: return .access
            case 1108, 2012: return .incompatible
            case 1110, 1111, 1113, 1199: return .busy
            case 1112: return .syncing
            case 1114: return .restrictedIP
            case 2007: return .region
            case 28841004, 28841104: return .quota
            case 28841001...28841003, 28841101...28841103, 28841106: return .subscription
            case 2002, 2006, 2010: return .notLinked
            default: return .provider
            }
        }

        var errorDescription: String? {
            switch self {
            case .offline: return "Устройство недоступно. Обновите список устройств."
            case .pending: return "Дождитесь ответа на предыдущую команду."
            case .unsupported: return "Эта настройка недоступна для этого устройства."
            case .commandRefused: return "Tuya отклонила команду устройству."
            case .unconfirmed: return "Не удалось подтвердить команду. Обновите показания и проверьте состояние устройства."
            case .secret: return "Tuya отклонила Client Secret. Скопируйте его из Overview того же проекта."
            case .clientID: return "Tuya не распознала Client ID. Проверьте проект и центр данных."
            case .signature: return "Tuya отклонила подпись запроса. Проверьте, что Client ID и Client Secret скопированы из одного проекта."
            case .syncing: return "Tuya ещё синхронизирует аккаунт. Повторите импорт немного позже."
            case .restrictedIP: return "Сеть iPhone не входит в список разрешённых IP-адресов проекта Tuya."
            case .region: return "Проверьте регион сети и центр данных привязанного аккаунта Tuya."
            case .quota: return "Исчерпан лимит запросов Tuya. Проверьте квоту проекта."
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
