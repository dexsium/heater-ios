import Foundation
import Combine

struct ModuleInfo: Decodable {
    let hostname: String?
    let wifiMode: String?
    let ip: String?
    let version: String?
    let moduleID: String?
    let firmwareBuild: Int?
    let cloudConnected: Bool?
    let wifiScan: Bool?
    let radioApi: Int?
    var meterApi: Int? = nil
    let wifiState: String?
    let wifiError: String?
    let wifiSSID: String?
    let homeIP: String?
}

protocol HeaterAPI {
    func radioPost(host: String, path: String, fields: [String: String]) async throws -> Data
    func info(host: String) async throws -> ModuleInfo
    func probe(host: String) async throws -> ModuleInfo
    func status(host: String) async throws -> HeaterStatus
    func request(host: String, path: String, query: [URLQueryItem], timeout: TimeInterval) async throws -> Data
    func configureWiFi(host: String, ssid: String, password: String, deviceName: String) async throws
}

extension HeaterAPI {
    func radioPost(host: String, path: String, fields: [String: String]) async throws -> Data {
        throw URLError(.unsupportedURL)
    }
    func probe(host: String) async throws -> ModuleInfo { try await info(host: host) }
    func configureWiFi(host: String, ssid: String, password: String, deviceName: String) async throws {
        try await CloudProvisioner.configureWiFi(moduleHost: host, ssid: ssid, password: password, deviceName: deviceName)
    }
}

private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct DieselPilotAPI: HeaterAPI {
    enum Failure: Error { case invalidAddress, response }
    static func allowedHost(_ host: String) -> Bool {
        let value = host.lowercased()
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        if parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) {
            guard parts.allSatisfy({ ($0.count == 1 || $0.first != "0") && (Int($0) ?? 256) <= 255 }) else { return false }
            let octets = parts.map { Int($0)! }
            return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) ||
                (octets[0] == 192 && octets[1] == 168) || (octets[0] == 169 && octets[1] == 254) ||
                (octets[0] == 100 && (64...127).contains(octets[1]))
        }
        guard parts.count >= 2, parts.last == "local", value.count <= 253 else { return false }
        return parts.dropLast().allSatisfy { label in
            !label.isEmpty && label.count <= 63 && label.first != "-" && label.last != "-" &&
            label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
    func request(host: String, path: String, query: [URLQueryItem] = [], timeout: TimeInterval = 10) async throws -> Data {
        try await send(host: host, path: path, query: query, body: nil, timeout: timeout)
    }
    func radioPost(host: String, path: String, fields: [String: String]) async throws -> Data {
        guard ["/api/v1/radio/pair", "/api/v1/radio/cancel", "/api/v1/radio/meter", "/api/v1/radio/meter/stop"].contains(path) else { throw Failure.invalidAddress }
        var form = URLComponents()
        form.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let encoded = form.percentEncodedQuery else { throw Failure.invalidAddress }
        return try await send(host: host, path: path, query: [], body: Data(encoded.utf8), timeout: 5)
    }
    private func send(host: String, path: String, query: [URLQueryItem], body: Data?, timeout: TimeInterval) async throws -> Data {
        let host = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.allowedHost(host) else { throw Failure.invalidAddress }
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.path = path
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw Failure.invalidAddress }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: timeout)
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else { throw Failure.response }
        return data
    }
    func info(host: String) async throws -> ModuleInfo {
        try JSONDecoder().decode(ModuleInfo.self, from: await request(host: host, path: "/api/info", query: [], timeout: 10))
    }
    func probe(host: String) async throws -> ModuleInfo {
        try JSONDecoder().decode(ModuleInfo.self, from: await request(host: host, path: "/api/info", query: [], timeout: 3))
    }
    func status(host: String) async throws -> HeaterStatus {
        try JSONDecoder().decode(HeaterStatus.self, from: await request(host: host, path: "/api/status", query: [], timeout: 10))
    }
}

@MainActor final class HeaterStore: ObservableObject {
    @Published var devices: [SavedDevice] = [] { didSet { save() } }
    @Published var status: HeaterStatus?
    @Published var moduleOnline = false
    @Published var connectionIssue: DeviceConnectionIssue?
    @Published var busy = false
    @Published var message: String?
    private var polling = false
    private var statusRequests: [String: Task<HeaterStatus, Error>] = [:]
    private let notifications = HeaterNotifications()
    let api: any HeaterAPI
    init(api: any HeaterAPI = DieselPilotAPI()) {
        self.api = api
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-ota-reset") {
            UserDefaults.standard.removeObject(forKey: "firmware-journal-v1")
            UserDefaults.standard.removeObject(forKey: "test-ota-attempt")
        }
        if ProcessInfo.processInfo.arguments.contains("-ui-test-empty") {
            UserDefaults.standard.removeObject(forKey: "devices")
        }
        if ProcessInfo.processInfo.arguments.contains("-ui-test-device") {
            var fixture = [SavedDevice(name: "Тестовый отопитель", host: "192.0.2.1")]
            if ProcessInfo.processInfo.arguments.contains("-ui-ota-fixture") {
                fixture[0].id = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
            }
            if let data = try? JSONEncoder().encode(fixture) { UserDefaults.standard.set(data, forKey: "devices") }
        }
        #endif
        if let data = UserDefaults.standard.data(forKey: "devices"),
           var saved = try? JSONDecoder().decode([SavedDevice].self, from: data) {
            let changed = CloudDefaults.migrateDevices(&saved)
            devices = saved
            if changed { save() }
        }
    }
    private func save() { if let data = try? JSONEncoder().encode(devices) { UserDefaults.standard.set(data, forKey: "devices") } }
    func readStatus(host: String) async throws -> HeaterStatus {
        if let existing = statusRequests[host] { return try await existing.value }
        let api = self.api
        let task = Task { try await api.status(host: host) }
        statusRequests[host] = task
        defer { statusRequests.removeValue(forKey: host) }
        return try await task.value
    }
    func cloudClient(for device: SavedDevice) throws -> (CloudClient, String)? {
        guard let id = device.cloudDeviceID, let stored = device.cloudBaseURL else { return nil }
        let address = CloudDefaults.migrated(stored)
        guard let url = URL(string: address), let token = try CloudTokenStore.load(account: address) else {
            throw URLError(.userAuthenticationRequired)
        }
        return (try CloudClient(baseURL: url, ownerToken: token), id)
    }
    func readStatus(for device: SavedDevice) async throws -> HeaterStatus {
        guard device.cloudDeviceID != nil else { return try await readStatus(host: device.host) }
        do {
            guard let (client, id) = try cloudClient(for: device) else { throw DeviceConnectionIssue.enrollment }
            let response = try await client.status(deviceID: id)
            return try response.onlineReading()
        } catch let issue as DeviceConnectionIssue { throw issue }
        catch CloudClient.Failure.notFound { throw DeviceConnectionIssue.enrollment }
        catch CloudClient.Failure.invalidToken { throw DeviceConnectionIssue.ownerKey }
        catch let error as URLError where error.code == .userAuthenticationRequired { throw DeviceConnectionIssue.ownerKey }
        catch let error as NSError where error.domain == NSOSStatusErrorDomain { throw DeviceConnectionIssue.ownerKey }
        catch { throw DeviceConnectionIssue.server }
    }
    func observe(device: SavedDevice, status: HeaterStatus?) { notifications.observe(device: device, status: status) }
    private var manualRefreshPending = false
    func refreshManually(_ device: SavedDevice) async {
        guard !manualRefreshPending else { return }
        manualRefreshPending = true
        defer { manualRefreshPending = false }
        while polling || busy {
            do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
        }
        guard !Task.isCancelled, let current = devices.first(where: { $0.id == device.id }) else { return }
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-manual-refresh") {
            await (api as? FixtureHeaterAPI)?.simulateNewReading()
        }
        #endif
        await refresh(current)
    }
    func refresh(_ device: SavedDevice) async {
        guard !polling, !busy else { return }
        polling = true
        defer { polling = false }
        do {
            let current = try await readStatus(for: device)
            guard !Task.isCancelled else { return }
            connectionIssue = nil
            status = current; moduleOnline = true
            notifications.observe(device: device, status: current)
        } catch {
            guard !Task.isCancelled else { return }
            connectionIssue = error as? DeviceConnectionIssue
            status = nil; moduleOnline = false
            notifications.observe(device: device, status: nil)
        }
    }
    func command(_ value: String, device: SavedDevice, desiredMode: String? = nil, desiredPower: Bool? = nil) async {
        guard !busy, !polling else { return }
        if device.cloudDeviceID != nil {
            await cloudCommand(value, device: device, desiredMode: desiredMode, desiredPower: desiredPower)
            return
        }
        busy = true
        defer { busy = false }
        var sent = false
        do {
            let current = try await readStatus(host: device.host)
            status = current
            moduleOnline = true
            if value == "power", let desiredPower, current.fresh, current.stablePower, desiredPower == (current.state == "RUNNING") { return }
            guard current.fresh, value != "power" || current.stablePower else {
                message = "Нет актуального подтверждения состояния отопителя."
                return
            }
            guard ["power", "up", "down", "mode"].contains(value), value == "power" || current.completeTelemetry else {
                message = "Нет подтверждённых данных для изменения настройки."
                return
            }
            if value == "mode", let desiredMode, current.mode == desiredMode { return }
            sent = true
            _ = try await api.request(host: device.host, path: "/api/cmd", query: [URLQueryItem(name: "c", value: value)], timeout: 10)
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            status = try await readStatus(host: device.host)
            let confirmed: Bool
            if let next = status, next.fresh {
                switch value {
                case "power": confirmed = current.state == "OFF" ? ["STARTUP", "WARMING", "WARM WAIT", "PRE-RUN", "RUNNING"].contains(next.state) : ["SHUTDOWN", "SHUTTING", "COOLING", "OFF"].contains(next.state)
                case "mode": confirmed = current.mode != nil && next.mode != nil && current.mode != next.mode
                case "up", "down":
                    if current.mode == "AUTO" { confirmed = current.setpoint != nil && next.setpoint != nil && current.setpoint != next.setpoint }
                    else { confirmed = current.mode == "MANUAL" && current.pump != nil && next.pump != nil && current.pump != next.pump }
                default: confirmed = false
                }
            } else { confirmed = false }
            if !confirmed { message = "Команда не подтверждена. Проверьте состояние отопителя." }
        } catch {
            guard sent else {
                status = nil; moduleOnline = false
                message = "Не удалось прочитать состояние. Команда не отправлена."
                return
            }
            do { status = try await readStatus(host: device.host); moduleOnline = true }
            catch { status = nil; moduleOnline = false }
            message = "Команда не подтверждена. Проверьте состояние отопителя."
        }
    }
    private func cloudCommand(_ value: String, device: SavedDevice, desiredMode: String?, desiredPower: Bool?) async {
        busy = true
        defer { busy = false }
        guard ["power", "up", "down", "mode"].contains(value) else { return }
        var sent = false
        do {
            guard let (client, id) = try cloudClient(for: device) else { throw URLError(.userAuthenticationRequired) }
            let current = try await readStatus(for: device)
            status = current
            moduleOnline = true
            guard current.stablePower, value == "power" || current.completeTelemetry else {
                message = "Нет актуального подтверждения состояния отопителя."; return
            }
            if value == "mode", !["AUTO", "MANUAL"].contains(desiredMode ?? "") { return }
            if value == "mode", let desiredMode, current.mode == desiredMode { return }
            sent = true
            let result: CloudPowerResponse
            if value == "power" {
                let target = desiredPower ?? (current.state == "OFF")
                if target == (current.state == "RUNNING") { return }
                result = try await client.requestPower(deviceID: id, commandID: UUID(), desiredOn: target)
            } else {
                result = try await client.requestAdjustment(deviceID: id, commandID: UUID(), action: value, targetMode: desiredMode)
            }
            if result.result == "already_set" { return }
            guard result.result == "sent_unconfirmed" else {
                message = "Команда не отправлена или её результат неизвестен. При необходимости откройте «Настройки → Обслуживание → Восстановить управление»."
                return
            }
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            let next = try await readStatus(for: device)
            status = next
            let confirmed: Bool
            if !next.fresh { confirmed = false }
            else if value == "power" {
                // Receipt of a start phase is useful even though the relay
                // still reserves the command until stable RUNNING.
                confirmed = current.state == "OFF"
                    ? ["STARTUP", "WARMING", "WARM WAIT", "PRE-RUN", "RUNNING"].contains(next.state)
                    : ["SHUTDOWN", "SHUTTING", "COOLING", "OFF"].contains(next.state)
            }
            else if value == "mode" { confirmed = desiredMode != nil && next.mode == desiredMode }
            else if current.mode == next.mode, current.mode == "AUTO", let before = current.setpoint, let after = next.setpoint {
                confirmed = value == "up" ? after > before : after < before
            } else if current.mode == next.mode, current.mode == "MANUAL", let before = current.pump, let after = next.pump {
                confirmed = value == "up" ? after > before : after < before
            } else { confirmed = false }
            if !confirmed { message = "Команда отправлена, но новое состояние ещё не подтверждено." }
        } catch {
            if !sent { status = nil; moduleOnline = false }
            message = sent ? "Команда не подтверждена. Проверьте состояние отопителя." : "Не удалось прочитать состояние. Команда не отправлена."
        }
    }
    func recoverCloudCommand(device: SavedDevice) async -> String {
        guard !busy, !polling else { return "Дождитесь завершения текущего действия." }
        busy = true
        defer { busy = false }
        do {
            guard let (client, id) = try cloudClient(for: device) else { return "Удалённое управление не настроено." }
            let current = try await client.status(deviceID: id)
            guard current.online, current.radioValid == true, let age = current.radioAgeMs, age < 30000,
                  let state = current.state, ["OFF", "RUNNING"].contains(state) else {
                return "Нужно актуальное стабильное состояние отопителя. Повторите попытку позже."
            }
            guard current.commandPending == true else { return "Ожидающих команд нет." }
            let result = try await client.reconcile(deviceID: id, expectedState: state)
            guard result.result == "sent_unconfirmed" else { return "Не удалось подтвердить восстановление." }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let updated = try await client.status(deviceID: id)
            return updated.commandPending == false ? "Управление восстановлено." : "Восстановление ещё не подтверждено. Повторите проверку позже."
        } catch { return "Не удалось восстановить управление. Проверьте связь и повторите попытку позже." }
    }
}
