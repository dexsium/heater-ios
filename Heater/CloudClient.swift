import Foundation
import Security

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

struct CloudDeviceStatus: Codable {
    let online: Bool
    let state: String?
    let radioValid: Bool?
    let radioAgeMs: UInt64?
    let voltage: Double?
    let ambient: Double?
    let setpoint: Double?
    let pump: Double?
    let mode: String?
    let version: String?
    let errorName: String?
    let caseTemperature: Double?
    let sht31: ControllerClimate?
    let commandPending: Bool?
    enum CodingKeys: String, CodingKey {
        case online, state, radioValid, radioAgeMs, voltage, ambient, setpoint, pump, mode, version, errorName, commandPending
        case sht31
        case caseTemperature = "case"
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        online = try c.decode(Bool.self, forKey: .online)
        state = try c.decodeIfPresent(String.self, forKey: .state)
        radioValid = try c.decodeIfPresent(Bool.self, forKey: .radioValid)
        radioAgeMs = try c.decodeIfPresent(UInt64.self, forKey: .radioAgeMs)
        voltage = try c.decodeIfPresent(Double.self, forKey: .voltage)
        ambient = try c.decodeIfPresent(Double.self, forKey: .ambient)
        setpoint = try c.decodeIfPresent(Double.self, forKey: .setpoint)
        pump = try c.decodeIfPresent(Double.self, forKey: .pump)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        errorName = try c.decodeIfPresent(String.self, forKey: .errorName)
        sht31 = try? c.decode(ControllerClimate.self, forKey: .sht31)
        caseTemperature = try? c.decode(Double.self, forKey: .caseTemperature)
        commandPending = try c.decodeIfPresent(Bool.self, forKey: .commandPending)
    }
}

struct CloudPowerResponse: Decodable {
    let result: String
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
    enum CodingKeys: String, CodingKey { case deviceID = "device_id", moduleID = "module_id" }
}
private struct CloudDeviceList: Decodable { let devices: [CloudDeviceSummary] }

enum CloudDefaults {
    static let address = "https://heater-45-92-160-227.sslip.io:10444"
    // Migration only. The previous host is never used as a network fallback.
    static let legacyAddress = "https://heater-162-35-229-162.sslip.io:10444"
    static func migrated(_ value: String) -> String {
        value == legacyAddress || value == legacyAddress + "/" ? address : value
    }

    static func migrateDevices(_ devices: inout [SavedDevice]) -> Bool {
        var changed = false
        for index in devices.indices {
            guard let old = devices[index].cloudBaseURL, migrated(old) != old else { continue }
            devices[index].cloudBaseURL = address
            changed = true
        }
        return changed
    }
}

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
        let response: CloudDeviceList = try await request(path: "/v1/devices", method: "GET", body: nil)
        return response.devices
    }

    func status(deviceID: String) async throws -> CloudDeviceStatus {
        try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/status", method: "GET", body: nil)
    }

    func firmware(deviceID: String, install build: Int? = nil, attempt: String? = nil) async throws -> FirmwareInfo {
        struct Install: Encodable { let build: Int; let attempt: String? }
        let data = try build.map { try JSONEncoder().encode(Install(build: $0, attempt: attempt)) }
        return try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/firmware",
                                 method: build == nil ? "GET" : "POST", body: data)
    }

    func requestPower(deviceID: String, commandID: UUID, desiredOn: Bool) async throws -> CloudPowerResponse {
        let body = try JSONSerialization.data(withJSONObject: ["command_id": commandID.uuidString, "desired_on": desiredOn])
        return try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/power", method: "POST", body: body)
    }

    func requestAdjustment(deviceID: String, commandID: UUID, action: String, targetMode: String? = nil) async throws -> CloudPowerResponse {
        guard ["up", "down", "mode"].contains(action), action != "mode" || ["AUTO", "MANUAL"].contains(targetMode ?? "") else {
            throw Failure.response
        }
        var object: [String: Any] = ["command_id": commandID.uuidString, "action": action]
        if let targetMode { object["target_mode"] = targetMode }
        let body = try JSONSerialization.data(withJSONObject: object)
        return try await request(path: "/v1/devices/\(try validDeviceID(deviceID))/adjustment", method: "POST", body: body)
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
        guard !value.isEmpty, value.utf8.count <= 128,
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

    private func request<T: Decodable>(path: String, method: String, body: Data?) async throws -> T {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else { throw Failure.invalidURL }
        components.path = path
        guard let url = components.url else { throw Failure.invalidURL }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
        request.httpMethod = method
        request.httpBody = body
        request.setValue("Bearer \(ownerToken)", forHTTPHeaderField: "Authorization")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, response) = try await session.data(for: request, delegate: CloudNoRedirect())
        guard let response = response as? HTTPURLResponse else { throw Failure.response }
        if response.statusCode == 404 { throw Failure.notFound }
        if path.hasSuffix("/firmware") {
            if response.statusCode == 409 { throw Failure.conflict }
            if response.statusCode == 401 { throw URLError(.userAuthenticationRequired) }
        }
        guard (200..<300).contains(response.statusCode), data.count <= 16_384 else {
            throw Failure.response
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

private final class CloudNoRedirect: NSObject, URLSessionTaskDelegate {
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
    static func save(_ token: String, account: String) throws {
        let data = Data(token.utf8)
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service,
                                    kSecAttrAccount as String: account]
        let attributes: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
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
        guard account == CloudDefaults.address,
              let existing = try read(account: CloudDefaults.legacyAddress) else { return nil }
        try save(existing, account: account)
        return existing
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
