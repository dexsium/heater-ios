import Foundation
import Combine

struct HeaterStatus: Decodable, Equatable {
    let state: String
    let voltage: Double?
    let ambient: Double?
    let caseTemperature: Double?
    let sht31: ControllerClimate?
    let setpoint: Double?
    let pump: Double?
    let mode: String?
    let errorName: String?
    let addr: String?
    let version: String?
    let radioAgeMs: UInt64?
    let radioValid: Bool?
    private let receivedAtUptime = ProcessInfo.processInfo.systemUptime
    enum CodingKeys: String, CodingKey {
        case state, voltage, ambient, setpoint, pump, mode, errorName, addr, version, radioAgeMs, radioValid
        case sht31
        case caseTemperature = "case"
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.decode(String.self, forKey: .state)
        voltage = try c.decodeIfPresent(Double.self, forKey: .voltage)
        ambient = try c.decodeIfPresent(Double.self, forKey: .ambient)
        sht31 = try? c.decode(ControllerClimate.self, forKey: .sht31)
        caseTemperature = try? c.decode(Double.self, forKey: .caseTemperature)
        setpoint = try c.decodeIfPresent(Double.self, forKey: .setpoint)
        pump = try c.decodeIfPresent(Double.self, forKey: .pump)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        errorName = try c.decodeIfPresent(String.self, forKey: .errorName)
        addr = try c.decodeIfPresent(String.self, forKey: .addr)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        radioAgeMs = try c.decodeIfPresent(UInt64.self, forKey: .radioAgeMs)
        radioValid = try c.decodeIfPresent(Bool.self, forKey: .radioValid)
    }
    var controllerClimate: ControllerClimate? {
        guard let sht31, sht31.isFresh(after: ProcessInfo.processInfo.systemUptime - receivedAtUptime) else { return nil }
        return sht31
    }
    var validCaseTemperature: Double? {
        guard completeTelemetry, let value = caseTemperature, value.isFinite,
              (0...255).contains(value), value.rounded() == value else { return nil }
        return value
    }
    var caseTemperatureText: String {
        validCaseTemperature.map { "\(Int($0)) °C" } ?? "— °C"
    }
    var caseTemperatureDiagnosticText: String {
        validCaseTemperature == nil ? "Нет данных" : caseTemperatureText
    }
    var pumpFrequencyText: String? {
        guard completeTelemetry, let value = pump, value.isFinite, (0...25.5).contains(value) else { return nil }
        return String(format: "%.1f Гц", locale: Locale(identifier: "ru_RU"), value)
    }
    var fresh: Bool {
        guard radioValid == true, let age = radioAgeMs, age < 30_000 else { return false }
        return Double(age) / 1000 + max(0, ProcessInfo.processInfo.systemUptime - receivedAtUptime) < 30
    }
    var russianState: String {
        switch state {
        case "OFF": return "Выключен"
        case "STARTUP": return "Запуск"
        case "WARMING": return "Прогрев"
        case "WARM WAIT": return "Ожидание прогрева"
        case "PRE-RUN": return "Подготовка к работе"
        case "RUNNING": return "Работает"
        case "SHUTDOWN": return "Остановка"
        case "SHUTTING": return "Завершение работы"
        case "COOLING": return "Охлаждение"
        default: return "Неизвестное состояние"
        }
    }
    var stablePower: Bool { fresh && (state == "OFF" || state == "RUNNING") }
    var completeTelemetry: Bool { fresh && version == "V2" }
    var russianError: String? {
        guard completeTelemetry, let name = errorName else { return nil }
        switch name {
        case "NORMAL": return "Нет ошибок"
        case "UNDERVOLTAGE": return "Низкое напряжение"
        case "OVERVOLTAGE": return "Высокое напряжение"
        case "SPARK PLUG": return "Ошибка свечи накала"
        case "OIL PUMP": return "Ошибка топливного насоса"
        case "OVERHEAT": return "Перегрев"
        case "MOTOR": return "Ошибка двигателя"
        case "DISCONNECT": return "Ошибка подключения"
        case "EXTINGUISHED": return "Пламя погасло"
        case "SENSOR": return "Ошибка датчика"
        case "IGNITION": return "Ошибка розжига"
        case "STANDBY": return "Ожидание"
        default: return nil
        }
    }
}

struct ModuleInfo: Decodable {
    let hostname: String?
    let wifiMode: String?
    let ip: String?
    let version: String?
    let moduleID: String?
    let firmwareBuild: Int?
    let cloudConnected: Bool?
    let wifiScan: Bool?
    let wifiState: String?
    let wifiError: String?
    let wifiSSID: String?
    let homeIP: String?
}

protocol HeaterAPI {
    func info(host: String) async throws -> ModuleInfo
    func probe(host: String) async throws -> ModuleInfo
    func status(host: String) async throws -> HeaterStatus
    func request(host: String, path: String, query: [URLQueryItem], timeout: TimeInterval) async throws -> Data
    func configureWiFi(host: String, ssid: String, password: String, deviceName: String) async throws
}

extension HeaterAPI {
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

struct SavedDevice: Codable, Identifiable {
    var id = UUID()
    var name: String
    var host: String
    var cloudDeviceID: String? = nil
    var cloudBaseURL: String? = nil
    var moduleID: String? = nil
    var moduleName: String? = nil
    var enteredSSID: String? = nil
}

@MainActor final class HeaterStore: ObservableObject {
    @Published var devices: [SavedDevice] = [] { didSet { save() } }
    @Published var status: HeaterStatus?
    @Published var moduleOnline = false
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
        guard let (client, id) = try cloudClient(for: device) else { return try await readStatus(host: device.host) }
        let response = try await client.status(deviceID: id)
        guard response.online else { throw URLError(.notConnectedToInternet) }
        let encoded = try JSONEncoder().encode(response)
        guard var fields = try JSONSerialization.jsonObject(with: encoded) as? [String: Any] else { throw URLError(.cannotParseResponse) }
        if response.state == nil { fields["state"] = "UNKNOWN"; fields["radioValid"] = false }
        return try JSONDecoder().decode(HeaterStatus.self, from: JSONSerialization.data(withJSONObject: fields))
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
            status = current; moduleOnline = true
            notifications.observe(device: device, status: current)
        } catch {
            guard !Task.isCancelled else { return }
            status = nil; moduleOnline = false
            notifications.observe(device: device, status: nil)
        }
    }
    func command(_ value: String, device: SavedDevice, desiredMode: String? = nil) async {
        guard !busy, !polling else { return }
        if device.cloudDeviceID != nil {
            await cloudCommand(value, device: device, desiredMode: desiredMode)
            return
        }
        busy = true
        defer { busy = false }
        var sent = false
        do {
            let current = try await readStatus(host: device.host)
            status = current
            moduleOnline = true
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
    private func cloudCommand(_ value: String, device: SavedDevice, desiredMode: String?) async {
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
                result = try await client.requestPower(deviceID: id, commandID: UUID(), desiredOn: current.state == "OFF")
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
            else if value == "power" { confirmed = current.state == "OFF" ? next.state == "RUNNING" : next.state == "OFF" }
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
