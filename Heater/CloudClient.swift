import Foundation
import Security
import CryptoKit

// Package integrity here detects corruption. The controller must still verify
// the publisher's signature before erasing or booting an image.
struct LocalFirmwarePackage: Codable {
    struct Manifest: Codable {
        let target, version: String
        let build, size: Int
        let sha256, signature: String
    }
    let manifest: Manifest
    let image: Data
    func validated() throws -> LocalFirmwarePackage {
        let digest = SHA256.hash(data: image).map { String(format: "%02x", $0) }.joined()
        guard manifest.target == "heater-esp32-4m-v1", manifest.build > 0,
              manifest.size > 0, manifest.size <= 0x140000, manifest.size == image.count,
              image.first == 0xe9, manifest.sha256 == digest else { throw CloudClient.Failure.response }
        return self
    }
}

// Transport success alone does not confirm a physical state change.
struct CloudDeviceRegistration: Codable {
    let deviceID: String
    let deviceKey: String
    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case deviceKey = "device_key"
    }

    static func generate() throws -> CloudDeviceRegistration {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw CloudClient.Failure.response
        }
        let key = Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return CloudDeviceRegistration(deviceID: UUID().uuidString, deviceKey: key)
    }
}

struct CloudPowerResponse: Decodable {
    let result: String
    var status: CloudDeviceStatus? = nil

    func confirmedV1Adjustment(_ action: String, from before: HeaterStatus, desiredMode: String?,
                               sentSetting: Double) -> HeaterStatus? {
        guard result == "sent_unconfirmed", ["up", "down", "mode"].contains(action),
              before.version == "V1", before.radioSeq != nil,
              let status, status.commandPending != true, let next = try? status.onlineReading(),
              next.confirms(action, from: before, desiredMode: desiredMode, sentSetting: sentSetting)
        else { return nil }
        return next
    }
}

private struct CloudAccount: Decodable {
    let ownerToken: String
    enum CodingKeys: String, CodingKey { case ownerToken = "owner_token" }
}
private struct CloudDeviceLookup: Decodable {
    let deviceID: String
    enum CodingKeys: String, CodingKey { case deviceID = "device_id" }
}
struct CloudDeviceSummary: Decodable {
    let deviceID: String
    let moduleID: String?
    let slot: Int?
    let parentID: String?
    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id", moduleID = "module_id", slot, parentID = "parent_id"
    }
}
private struct CloudDeviceList: Decodable { let devices: [CloudDeviceSummary] }

final class CloudClient {
    enum Failure: Error { case invalidURL, invalidDevice, invalidToken, notFound, conflict, response }
    private let baseURL: URL
    private let ownerToken: String
    private let session: URLSession

    static func createAccount(baseURL: URL) async throws -> String {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https", components.host != nil,
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, components.path.isEmpty || components.path == "/" else {
            throw Failure.invalidURL
        }
        components.path = "/v1/accounts"
        guard let url = components.url else { throw Failure.invalidURL }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        request.httpMethod = "POST"
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: CloudNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode), data.count <= 4096 else {
            throw Failure.response
        }
        return try JSONDecoder().decode(CloudAccount.self, from: data).ownerToken
    }

    init(baseURL: URL, ownerToken: String, session: URLSession = .shared) throws {
        guard let components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https", components.host != nil,
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, components.path.isEmpty || components.path == "/" else {
            throw Failure.invalidURL
        }
        guard ownerToken.utf8.count >= 43, ownerToken.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw Failure.invalidToken
        }
        self.baseURL = baseURL
        self.ownerToken = ownerToken
        self.session = session
    }

    func registerDevice(moduleID: String, registration: CloudDeviceRegistration) async throws -> CloudDeviceRegistration {
        let body = try JSONSerialization.data(withJSONObject: ["module_id": try validModuleID(moduleID),
            "device_id": try validDeviceID(registration.deviceID), "device_key": registration.deviceKey])
        return try await request(path: "/v1/devices", method: "POST", body: body)
    }

    func existingDeviceID(moduleID: String) async throws -> String? {
        do {
            let result: CloudDeviceLookup = try await request(path: "/v1/modules/\(try validModuleID(moduleID))", method: "GET", body: nil)
            return result.deviceID
        } catch Failure.notFound { return nil }
    }

    func devices() async throws -> [CloudDeviceSummary] {
        let response: CloudDeviceList
        do {
            response = try await request(path: "/v1/devices", method: "GET", body: nil,
                query: [URLQueryItem(name: "slots", value: "all")])
        } catch Failure.response {
            let legacy: CloudDeviceList = try await request(path: "/v1/devices", method: "GET", body: nil,
                query: [URLQueryItem(name: "slots", value: "2")])
            return legacy.devices
        }
        // Earlier servers silently omit secondary cards unless slots=2.
        if !response.devices.isEmpty, !response.devices.contains(where: { $0.parentID != nil }),
           let legacy: CloudDeviceList = try? await request(path: "/v1/devices", method: "GET", body: nil,
               query: [URLQueryItem(name: "slots", value: "2")]) {
            return response.devices + legacy.devices.filter { $0.slot == 2 && $0.parentID != nil }
        }
        return response.devices
    }

    func localAccess(deviceID: String) async throws -> String {
        struct Access: Decodable { let key: String }
        let access: Access = try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/local", method: "POST", body: Data("{}".utf8))
        return access.key
    }

    func status(deviceID: String) async throws -> CloudDeviceStatus {
        let result: CloudDeviceStatus = try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/status", method: "GET", body: nil)
        guard result.belongs(to: deviceID) else { throw Failure.invalidDevice }
        return result
    }

    func measurements(deviceID: String, page: MeasurementRequest) async throws -> MeasurementPage {
        try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/measurements",
                          method: "GET", body: nil, query: page.query)
    }

    func configureClimate(deviceID: String, action: String) async throws {
        let body = try JSONEncoder().encode(["action": action])
        let response: CloudPowerResponse = try await request(
            path: "/v1/devices/\(try validDeviceID(deviceID))/thermostat", method: "POST", body: body)
        guard response.result == "sent_unconfirmed" else { throw Failure.response }
    }

    private static let recordingQuery = [URLQueryItem(name: "extended", value: "1")]

    func recordings(deviceID: String) async throws -> V1Recordings {
        try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/v1-recordings",
                          method: "GET", body: nil, query: Self.recordingQuery)
    }

    static func recordingBody(seconds: Int, tag: V1RecordingTag, passive: Bool = false) throws -> Data {
        guard [60, 180, 300].contains(seconds) else { throw Failure.invalidDevice }
        let attempt = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        var fields: [String: Any] = ["attempt": attempt, "seconds": seconds, "tag": tag.rawValue]
        // Existing servers reject even a false value for an unrecognised key.
        if passive { fields["passive"] = true }
        return try JSONSerialization.data(withJSONObject: fields)
    }

    func startRecording(deviceID: String, seconds: Int, tag: V1RecordingTag,
                        passive: Bool = false) async throws -> V1Recordings {
        let body = try Self.recordingBody(seconds: seconds, tag: tag, passive: passive)
        return try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/v1-recordings",
                                 method: "POST", body: body, query: Self.recordingQuery)
    }

    func recording(deviceID: String, id: Int, tag: V1RecordingTag? = nil) async throws -> V1RecordingDetail {
        guard id > 0 else { throw Failure.invalidDevice }
        let body = try tag.map { try JSONEncoder().encode(["tag": $0]) }
        return try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/v1-recordings/\(id)",
                                 method: tag == nil ? "GET" : "POST", body: body, query: Self.recordingQuery)
    }

    func diagnostics(deviceID: String, update: [String: Int]? = nil) async throws -> FaultJournal {
        let data = try update.map { try JSONSerialization.data(withJSONObject: $0) }
        return try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/diagnostics",
                                 method: update == nil ? "GET" : "POST", body: data)
    }

    func linkDiagnostics(deviceID: String) async throws -> LinkDiagnostics {
        try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/link-diagnostics",
                          method: "GET", body: nil, query: [URLQueryItem(name: "summary", value: "1")])
    }

    func fuel(deviceID: String, change: FuelChange? = nil) async throws -> FuelReport {
        let data = try change.map { try JSONEncoder().encode($0) }
        return try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/fuel",
                                 method: change == nil ? "GET" : "POST", body: data,
                                 query: FuelReport.calendarQuery())
    }

    func activity(deviceID: String, date: Date? = nil, zone: TimeZone = .current) async throws -> HeaterActivity {
        try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/activity", method: "GET", body: nil,
                          query: date.map { HeaterActivity.dayQuery(for: $0, zone: zone) } ?? [])
    }

    func schedule(deviceID: String, body: Data?) async throws -> ScheduleSnapshot {
        try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/schedule",
                          method: body == nil ? "GET" : "POST", body: body,
                          query: [URLQueryItem(name: "v", value: "2")])
    }

    func notices(deviceID: String, installation: String, token: String, kinds: [String], name: String) async throws -> CloudPowerResponse {
        let body = try JSONSerialization.data(withJSONObject: ["installation": installation, "token": token,
                            "kinds": kinds, "name": String(name.prefix(48))] as [String: Any])
        return try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/notices", method: "POST", body: body)
    }

    func testNotice(deviceID: String, installation: String, token: String) async throws -> CloudPowerResponse {
        let body = try JSONSerialization.data(withJSONObject: ["installation": installation, "token": token])
        return try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/notices/test", method: "POST", body: body)
    }

    func firmware(deviceID: String, install build: Int? = nil, attempt: String? = nil,
                  live: Bool = false, downloadOnly: Bool = false) async throws -> FirmwareInfo {
        struct Install: Encodable {
            let build: Int
            let attempt: String?
            let live, downloadOnly: Bool?
        }
        guard !live || !downloadOnly else { throw Failure.conflict }
        let data = try build.map {
            try JSONEncoder().encode(Install(build: $0, attempt: attempt, live: live ? true : nil,
                                             downloadOnly: downloadOnly ? true : nil))
        }
        return try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/firmware",
                                 method: build == nil ? "GET" : "POST", body: data)
    }

    func localFirmwarePackage(deviceID: String) async throws -> LocalFirmwarePackage {
        let package: LocalFirmwarePackage = try await request(
            path: "/v1/devices/\(try validDeviceID(deviceID))/firmware/local-package", method: "GET", body: nil)
        return try package.validated()
    }

    func setFirmwareAutoUpdate(deviceID: String, enabled: Bool) async throws {
        guard !HeaterRoute.hasSlotSuffix(deviceID) else { throw Failure.invalidDevice }
        struct Setting: Codable { let enabled: Bool }
        let body = try JSONEncoder().encode(Setting(enabled: enabled))
        let result: Setting = try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/firmware/auto-update",
                                                method: "PUT", body: body)
        guard result.enabled == enabled else { throw Failure.response }
    }

    func requestPower(deviceID: String, commandID: UUID, desiredOn: Bool) async throws -> CloudPowerResponse {
        let body = try JSONSerialization.data(withJSONObject: ["command_id": commandID.uuidString, "desired_on": desiredOn])
        return try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/power", method: "POST", body: body)
    }

    func requestAdjustment(deviceID: String, commandID: UUID, action: String, targetMode: String? = nil, expected: HeaterStatus? = nil) async throws -> CloudPowerResponse {
        let body = try Self.adjustmentBody(commandID: commandID, action: action, targetMode: targetMode, expected: expected)
        return try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/adjustment", method: "POST", body: body)
    }

    static func adjustmentBody(commandID: UUID, action: String, targetMode: String?, expected: HeaterStatus?) throws -> Data {
        guard ["up", "down", "mode"].contains(action), action != "mode" || ["AUTO", "MANUAL"].contains(targetMode ?? "") else {
            throw Failure.response
        }
        var object: [String: Any] = ["command_id": commandID.uuidString, "action": action]
        if let targetMode { object["target_mode"] = targetMode }
        if let expected {
            // A setting may expire between the tap and serialization. Never drop
            // the server's compare-and-set guard on a command that supplied one.
            guard let version = expected.version, let mode = expected.mode,
                  let number = expected.adjustment else { throw Failure.conflict }
            object["expected_mode"] = mode
            object["expected_value"] = number
            object["expected_version"] = version
            if version == "V1" { object["wait_ms"] = 2200 }
        }
        return try JSONSerialization.data(withJSONObject: object)
    }

    func reconcile(deviceID: String, expectedState: String) async throws -> CloudPowerResponse {
        guard ["OFF", "RUNNING"].contains(expectedState) else { throw Failure.response }
        let body = try JSONSerialization.data(withJSONObject: ["expected_state": expectedState])
        return try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/reconcile", method: "POST", body: body)
    }

    func authorizeReset(_ challenge: FactoryReset.Message) async throws -> FactoryReset.Authorization {
        let id = try validDeviceID(challenge.device_id)
        return try await request(path: "/v1/devices/\(id)/reset/authorize", method: "POST",
                                 body: try JSONEncoder().encode(challenge))
    }

    func completeReset(_ receipt: FactoryReset.Message) async throws -> CloudPowerResponse {
        let id = try validDeviceID(receipt.device_id)
        return try await request(path: "/v1/devices/\(id)/reset/complete", method: "POST",
                                 body: try JSONEncoder().encode(receipt))
    }

    private func validDeviceID(_ value: String) throws -> String {
        guard !value.isEmpty, value.utf8.count <= (HeaterRoute.hasSlotSuffix(value) ? 131 : 128),
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else {
            throw Failure.invalidDevice
        }
        return value
    }

    private func validModuleID(_ value: String) throws -> String {
        guard value.utf8.count == 12, value.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) }) else {
            throw Failure.invalidDevice
        }
        return value
    }

    private func request<T: Decodable>(path: String, method: String, body: Data?,
                                       query: [URLQueryItem] = []) async throws -> T {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { throw Failure.invalidURL }
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw Failure.invalidURL }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        request.httpMethod = method
        request.httpBody = body
        if path.hasSuffix("/status") { request.timeoutInterval = 3 }
        if path.hasSuffix("/firmware/local-package") { request.timeoutInterval = 60 }
        // A live install may wait up to 16 seconds for a fresh V1 state page.
        if method == "POST", path.hasSuffix("/firmware") {
            request.timeoutInterval = 24
            request.setValue("16", forHTTPHeaderField: "X-Heater-OTA-Wait")
        }
        request.setValue("Bearer \(ownerToken)", forHTTPHeaderField: "Authorization")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await session.data(for: request, delegate: CloudNoRedirect())
        guard let response = response as? HTTPURLResponse else { throw Failure.response }
        if response.statusCode == 404 { throw Failure.notFound }
        if response.statusCode == 401 { throw URLError(.userAuthenticationRequired) }
        if path.hasSuffix("/adjustment") || path.hasSuffix("/firmware") || path.hasSuffix("/v1-recordings") || path.hasSuffix("/thermostat") || path.hasSuffix("/fuel") || path.hasSuffix("/schedule"), response.statusCode == 409 { throw Failure.conflict }
        let limit = path.hasSuffix("/firmware/local-package") ? 2_000_000 :
            path.hasSuffix("/measurements") ? 524_288 :
            path.contains("/v1-recordings/") ? 1_500_000 :
            (["/devices", "/activity", "/schedule", "/diagnostics", "/link-diagnostics"].contains(where: { path.hasSuffix($0) }) ? 524_288 : 16_384)
        guard (200..<300).contains(response.statusCode), data.count <= limit else {
            throw Failure.response
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

final class CloudNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum CloudTokenStore {
    private static let service = "ru.heater.cloud.owner"
    private static let syncService = "ru.heater.cloud.owner.sync"
    private static func syncOwner(_ token: String, account: String) {
        guard !account.hasPrefix("pending:") else { return }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: syncService,
                                    kSecAttrAccount as String: account,
                                    kSecAttrSynchronizable as String: true]
        let value: [String: Any] = [kSecValueData as String: Data(token.utf8),
                                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var existing: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &existing)
        // Never replace a different owner's synchronised key. Another iPhone
        // may have created an account before iCloud finished synchronising.
        if status == errSecSuccess { return }
        if status == errSecItemNotFound {
            var item = query
            value.forEach { item[$0.key] = $0.value }
            _ = SecItemAdd(item as CFDictionary, nil)
        }
    }
    static func save(_ token: String, account: String, replaceExisting: Bool = true) throws {
        let data = Data(token.utf8)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        let attributes: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        // A transfer must never replace a key that appeared during the exchange.
        let status = replaceExisting ? SecItemUpdate(query as CFDictionary, attributes as CFDictionary) : errSecItemNotFound
        if status == errSecItemNotFound {
            var item = query
            attributes.forEach { item[$0.key] = $0.value }
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(added)) }
        } else if status != errSecSuccess {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        syncOwner(token, account: account)
    }

    static func load(account: String) throws -> String? {
        if let current = try read(account: account) { return current }
        guard account == CloudDefaults.address else { return nil }
        for previous in CloudDefaults.previousAccounts {
            if let existing = try read(account: previous) {
                try save(existing, account: account)
                return existing
            }
        }
        return nil
    }

    private static func read(account: String) throws -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account,
                                    kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            guard !account.hasPrefix("pending:") else { return nil }
            let syncQuery: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                           kSecAttrService as String: syncService,
                                           kSecAttrAccount as String: account,
                                           kSecAttrSynchronizable as String: true,
                                           kSecReturnData as String: true,
                                           kSecMatchLimit as String: kSecMatchLimitOne]
            var synced: CFTypeRef?
            let syncedStatus = SecItemCopyMatching(syncQuery as CFDictionary, &synced)
            if syncedStatus == errSecItemNotFound { return nil }
            guard syncedStatus == errSecSuccess, let bytes = synced as? Data,
                  let token = String(data: bytes, encoding: .utf8) else {
                throw NSError(domain: NSOSStatusErrorDomain, code: Int(syncedStatus))
            }
            try save(token, account: account)
            return token
        }
        guard status == errSecSuccess, let data = result as? Data, let value = String(data: data, encoding: .utf8) else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        syncOwner(value, account: account)
        return value
    }

    static func remove(account: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}

// Retain the one-time device key until setup is recorded locally. This permits
// recovery after the app is interrupted between registration and provisioning.
enum PendingCloudRegistrationStore {
    private static func account(address: String, moduleID: String) -> String {
        // Preserve pending local registrations across an app update.
        let localNamespace = address == CloudDefaults.address ? CloudDefaults.legacyAddress : address
        return "pending:\(localNamespace):\(moduleID)"
    }
    static func save(_ value: CloudDeviceRegistration, address: String, moduleID: String) throws {
        let data = try JSONEncoder().encode(value)
        guard let text = String(data: data, encoding: .utf8) else { throw CloudClient.Failure.response }
        try CloudTokenStore.save(text, account: account(address: address, moduleID: moduleID))
    }
    static func load(address: String, moduleID: String) throws -> CloudDeviceRegistration? {
        guard let text = try CloudTokenStore.load(account: account(address: address, moduleID: moduleID)) else { return nil }
        return try JSONDecoder().decode(CloudDeviceRegistration.self, from: Data(text.utf8))
    }
    static func remove(address: String, moduleID: String) throws {
        try CloudTokenStore.remove(account: account(address: address, moduleID: moduleID))
    }
}
