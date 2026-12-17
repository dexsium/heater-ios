import Foundation
import Combine

struct HeaterStatus: Decodable, Equatable {
    let state: String
    let voltage: Double?
    let ambient: Double?
    let caseTemperature: Double?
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
        case caseTemperature = "case"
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
}

protocol HeaterAPI {
    func info(host: String) async throws -> ModuleInfo
    func status(host: String) async throws -> HeaterStatus
    func request(host: String, path: String, query: [URLQueryItem], timeout: TimeInterval) async throws -> Data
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
    func status(host: String) async throws -> HeaterStatus {
        try JSONDecoder().decode(HeaterStatus.self, from: await request(host: host, path: "/api/status", query: [], timeout: 10))
    }
}

struct SavedDevice: Codable, Identifiable {
    var id = UUID()
    var name: String
    var host: String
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
        if ProcessInfo.processInfo.arguments.contains("-ui-test-empty") {
            UserDefaults.standard.removeObject(forKey: "devices")
        }
        if ProcessInfo.processInfo.arguments.contains("-ui-test-device") {
            let fixture = [SavedDevice(name: "Тестовый отопитель", host: "192.0.2.1")]
            if let data = try? JSONEncoder().encode(fixture) { UserDefaults.standard.set(data, forKey: "devices") }
        }
        #endif
        if let data = UserDefaults.standard.data(forKey: "devices"), let value = try? JSONDecoder().decode([SavedDevice].self, from: data) { devices = value }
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
    func observe(device: SavedDevice, status: HeaterStatus?) { notifications.observe(device: device, status: status) }
    func refresh(_ device: SavedDevice) async {
        guard !polling, !busy else { return }
        polling = true
        defer { polling = false }
        do {
            let current = try await readStatus(host: device.host)
            status = current; moduleOnline = true
            notifications.observe(device: device, status: current)
        } catch {
            guard !Task.isCancelled else { return }
            status = nil; moduleOnline = false
            notifications.observe(device: device, status: nil)
        }
    }
    func command(_ value: String, device: SavedDevice) async {
        guard !busy, !polling else { return }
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
            sent = true
            _ = try await api.request(host: device.host, path: "/api/cmd", query: [URLQueryItem(name: "c", value: value)], timeout: 10)
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            status = try await readStatus(host: device.host)
            let confirmed: Bool
            if let next = status, next.fresh {
                switch value {
                case "power": confirmed = current.state == "OFF" ? ["STARTUP", "WARMING", "WARM WAIT", "PRE-RUN", "RUNNING"].contains(next.state) : ["SHUTDOWN", "SHUTTING", "COOLING", "OFF"].contains(next.state)
                case "mode": confirmed = current.mode != nil && next.mode != nil && current.mode != next.mode
                case "up", "down": confirmed = current.setpoint != nil && next.setpoint != nil && current.setpoint != next.setpoint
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
}
