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
        let route = try await commandRoute(device)
        if screenID == device.id { localRoute = route.lan != nil }
        return route.status
    }
    let measurements = MeasurementStore()
    let downloads = MeasurementDownloads()
    func commandRoute(_ device: SavedDevice) async throws -> CommandRoute {
        let route = try await resolveRoute(device)
        if let sample = route.status.sht31 {
            let received = route.status.receivedAt
            // Disk I/O must not delay or fail a heater command.
            Task { await measurements.record(sample, device: device.id, received: received) }
        }
        return route
    }
    private func resolveRoute(_ device: SavedDevice) async throws -> CommandRoute {
        if device.cloudDeviceID == nil {
            let reading = try await readStatus(host: device.host)
            if reading.radioSeq != nil {
                let lan = try await LANSession.open(device)
                return CommandRoute(status: lan.status, lan: lan)
            }
            return CommandRoute(status: reading)
        }
        do {
            let reading = try await cloudReading(for: device)
            guard let (client, id) = try cloudClient(for: device) else { throw DeviceConnectionIssue.enrollment }
            if reading.radioSeq != nil { LANSession.prepare(client, id: id) }
            return CommandRoute(status: reading, cloud: (client, id))
        } catch let issue as DeviceConnectionIssue {
            switch issue {
            case .offline, .server:
                if !Task.isCancelled, let lan = try? await LANSession.open(device) {
                    return CommandRoute(status: lan.status, lan: lan)
                }
            default: break
            }
            throw issue
        }
    }
    private func cloudReading(for device: SavedDevice) async throws -> HeaterStatus {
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
            observe(device: device, status: current)
        } catch {
            guard !Task.isCancelled else { return }
            connectionIssue = error as? DeviceConnectionIssue
            status = nil; moduleOnline = false
            observe(device: device, status: nil)
        }
    }
    @Published var commandProgress: String?
    @Published var localRoute = false
    var confirmationDelay: UInt64 = 1_500_000_000
    private var screenID: UUID?
    func deselect(_ id: UUID) {
        if screenID == id { screenID = UUID() }
    }
    func activate(_ id: UUID) {
        if screenID != id { status = nil; moduleOnline = false }
        screenID = id
    }
    func select(_ id: UUID) {
        screenID = id
        localRoute = false
        status = nil
    }
    func command(_ value: String, device: SavedDevice, desiredMode: String? = nil, desiredPower: Bool? = nil) async {
        guard !busy, ["power", "up", "down", "mode"].contains(value) else { return }
        busy = true
        message = nil
        commandProgress = "Проверяем состояние"
        defer { busy = false; commandProgress = nil }
        let shown = status
        let liveDevice = devices.contains { $0.id == device.id }
        let start = ProcessInfo.processInfo.systemUptime
        func stillSelected() -> Bool {
            (screenID == nil || screenID == device.id) && (!liveDevice || devices.contains {
                $0.id == device.id && $0.host == device.host && $0.cloudDeviceID == device.cloudDeviceID
            })
        }
        while polling && ProcessInfo.processInfo.systemUptime - start < 4 {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        guard !Task.isCancelled, stillSelected() else { return }
        guard !polling else { message = "Проверка связи затянулась. Команда не отправлена."; return }
        let route: CommandRoute
        do { route = try await commandRoute(device) }
        catch {
            guard stillSelected() else { return }
            status = nil; moduleOnline = false
            message = "Не удалось прочитать состояние. Команда не отправлена."
            return
        }
        guard !Task.isCancelled, stillSelected() else { return }
        let current = route.status
        status = current; moduleOnline = true; connectionIssue = nil
        localRoute = route.lan != nil
        observe(device: device, status: current)
        guard current.stablePower, ProcessInfo.processInfo.systemUptime - start < 9 else {
            message = "Нет актуального подтверждения состояния. Команда не отправлена."; return
        }
        let target = desiredPower ?? (current.state == "OFF")
        if value == "power" {
            guard target != (current.state == "RUNNING") else { return }
        } else {
            guard current.adjustment != nil, shown == nil || (shown?.mode == current.mode &&
                shown?.version == current.version && shown?.adjustment == current.adjustment) else {
                message = "Настройки изменились или устарели. Проверьте показания."; return
            }
            if value == "mode" {
                guard ["AUTO","MANUAL"].contains(desiredMode ?? ""), desiredMode != current.mode else { return }
            } else if !current.allowsStep(value == "up") { message = "Достигнут предел настройки."; return }
        }
        commandProgress = "Отправляем команду"
        do {
            let id = UUID()
            if let lan = route.lan {
                try await lan.send(value, target: target, mode: desiredMode, id: id)
            } else if let (client, cloudID) = route.cloud {
                let result: CloudPowerResponse
                if value == "power" {
                    result = try await client.requestPower(deviceID: cloudID, commandID: id, desiredOn: target)
                } else {
                    result = try await client.requestAdjustment(deviceID: cloudID, commandID: id, action: value,
                        targetMode: desiredMode, expected: current)
                }
                if result.result == "already_set" { return }
                if result.result == "reject" {
                    message = "Команда отклонена. Проверьте состояние и ожидающие команды в разделе «Обслуживание»."
                    return
                }
            } else {
                _ = try await api.request(host: device.host, path: "/api/cmd", query: [URLQueryItem(name: "c", value: value)], timeout: 5)
            }
        } catch {
            // Delivery may have succeeded. Do not retry or change the write route.
        }
        commandProgress = "Ждём подтверждения отопителя"
        let deadline = ProcessInfo.processInfo.systemUptime + 16
        for _ in 0..<10 {
            do { try await Task.sleep(nanoseconds: confirmationDelay) } catch { return }
            guard stillSelected(), !Task.isCancelled else { return }
            if let next = try? await readStatus(for: device) {
                guard stillSelected(), !Task.isCancelled else { return }
                status = next; moduleOnline = true
                observe(device: device, status: next)
                if next.confirms(value, from: current, desiredMode: desiredMode) { return }
            }
            else if stillSelected() && !Task.isCancelled {
                status = nil
                moduleOnline = false
            }
            if ProcessInfo.processInfo.systemUptime >= deadline { break }
        }
        if stillSelected() {
            message = "Нет подтверждения от отопителя. Проверьте состояние перед следующей командой. Автоматического повтора не будет."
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
