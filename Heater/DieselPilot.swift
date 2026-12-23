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
    var dualV1: Bool? = nil
    var secondPaired: Bool? = nil
    var heaterCount: Int? = nil
    var heaterCapacity: Int? = nil
    var heaterRegistryValid: Bool? = nil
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
        guard ["/api/v1/radio/pair", "/api/v1/radio/pair-second", "/api/v1/radio/cancel", "/api/v1/radio/meter", "/api/v1/radio/meter/stop"].contains(path) else { throw Failure.invalidAddress }
        let slot = path == "/api/v1/radio/pair-second" ? fields["slot"] : nil
        if path == "/api/v1/radio/pair-second" {
            guard let slot, let number = Int(slot), (2...HeaterRoute.maxSlot).contains(number),
                  String(number) == slot, fields["version"] == "V1" else { throw Failure.invalidAddress }
        }
        var form = URLComponents()
        form.queryItems = fields.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let encoded = form.percentEncodedQuery else { throw Failure.invalidAddress }
        return try await send(host: host, path: path, query: [], body: Data(encoded.utf8), timeout: 5, pairingSlot: slot)
    }
    private func send(host: String, path: String, query: [URLQueryItem], body: Data?, timeout: TimeInterval, pairingSlot: String? = nil) async throws -> Data {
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
            if let pairingSlot { request.setValue(pairingSlot, forHTTPHeaderField: "X-Heater-Pair") }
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
    private var activePoll: (device: SavedDevice, task: Task<CommandRoute, Error>)?
    private var polling: Bool { activePoll != nil }
    // Only the reading actually displayed on the dashboard can qualify.
    // History and climate also read status, possibly via a different route.
    private var displayedCloud: (device: SavedDevice, receivedAt: Date)?

    private func sameRoute(_ a: SavedDevice, _ b: SavedDevice) -> Bool {
        a.sameAddress(as: b)
    }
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
    func cloudClient(for device: SavedDevice, unsubscribing: Bool = false) throws -> (CloudClient, String)? {
        guard device.validTarget else { throw DeviceConnectionIssue.enrollment }
        if device.isSecond && !unsubscribing {
            guard devices.contains(where: { device.belongsTo($0) }),
                  devices.contains(where: { device.sameAddress(as: $0) }) else {
                throw DeviceConnectionIssue.enrollment
            }
        }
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
    @Published private var recordingTimers: [V1RecordingKey: V1RecordingCountdown] = [:]

    func recordingTimer(for device: SavedDevice) -> V1RecordingCountdown? {
        guard let key = V1RecordingKey(device) else { return nil }
        return recordingTimers[key]
    }
    func showRecording(_ report: V1Recordings, for device: SavedDevice) {
        guard let key = V1RecordingKey(device) else { return }
        var timer = recordingTimers[key] ?? V1RecordingCountdown()
        timer.accept(report)
        recordingTimers[key] = timer
    }
    func monitorRecording(_ device: SavedDevice) async {
        guard !device.isSecond, let key = V1RecordingKey(device) else { return }
        while !Task.isCancelled {
            guard devices.contains(where: { V1RecordingKey($0) == key }) else { return }
            do {
                guard let (client, id) = try cloudClient(for: device) else { return }
                let report = try await client.recordings(deviceID: id)
                guard !Task.isCancelled else { return }
                showRecording(report, for: device)
            } catch {
                // A missed GET is never evidence that recording has finished.
                if Task.isCancelled { return }
            }
            let timer = recordingTimers[key]
            let nearEnd = (timer?.remaining() ?? 0) <= 3 || timer?.current?.state == "pending"
            let pause = timer?.current == nil ? 30 : (nearEnd ? 1 : 3)
            do { try await Task.sleep(for: .seconds(pause)) } catch { return }
        }
    }
    let measurements = MeasurementStore()
    let downloads = MeasurementDownloads()
    func commandRoute(_ device: SavedDevice) async throws -> CommandRoute {
        let route = try await resolveRoute(device)
        recordMeasurement(route.status, for: device)
        return route
    }
    private func recordMeasurement(_ reading: HeaterStatus, for device: SavedDevice) {
        if let sample = reading.sht31 {
            let received = reading.receivedAt
            // Disk I/O must not delay or fail a heater command.
            Task { await measurements.record(sample, device: device.id, received: received) }
        }
    }
    private func resolveRoute(_ device: SavedDevice) async throws -> CommandRoute {
        // A module's LAN API only addresses the first heater.
        if device.isSecond { return try await cloudRoute(for: device) }
        if device.cloudDeviceID == nil {
            let reading = try await readStatus(host: device.host)
            if reading.radioSeq != nil {
                let lan = try await LANSession.open(device)
                return CommandRoute(status: lan.status, lan: lan)
            }
            return CommandRoute(status: reading)
        }
        do {
            return try await cloudRoute(for: device)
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
    private func cloudRoute(for device: SavedDevice) async throws -> CommandRoute {
        do {
            guard let (client, id) = try cloudClient(for: device) else { throw DeviceConnectionIssue.enrollment }
            let response = try await client.status(deviceID: id)
            let reading = try response.onlineReading()
            if !device.isSecond {
                discoverChildren(response.attachedIDs, on: device)
                if reading.radioSeq != nil { LANSession.prepare(client, id: id) }
            }
            return CommandRoute(status: reading, cloud: (client, id))
        } catch let issue as DeviceConnectionIssue { throw issue }
        catch CloudClient.Failure.notFound { throw DeviceConnectionIssue.enrollment }
        catch CloudClient.Failure.invalidDevice { throw DeviceConnectionIssue.enrollment }
        catch is DecodingError { throw DeviceConnectionIssue.enrollment }
        catch CloudClient.Failure.invalidToken { throw DeviceConnectionIssue.ownerKey }
        catch let error as URLError where error.code == .userAuthenticationRequired { throw DeviceConnectionIssue.ownerKey }
        catch let error as NSError where error.domain == NSOSStatusErrorDomain { throw DeviceConnectionIssue.ownerKey }
        catch { throw DeviceConnectionIssue.server }
    }
    func observe(device: SavedDevice, status: HeaterStatus?) { notifications.observe(device: device, status: status) }
    private func display(_ route: CommandRoute, for device: SavedDevice, allowReuse: Bool) {
        let reading = route.status
        if screenID == device.id { localRoute = route.lan != nil }
        connectionIssue = nil
        status = reading
        moduleOnline = true
        displayedCloud = nil
        if allowReuse, screenID == device.id, route.lan == nil,
           let (_, id) = route.cloud, id == device.cloudDeviceID, reading.version == "V1" {
            displayedCloud = (device, reading.receivedAt)
        }
        observe(device: device, status: reading)
    }

    private func recentCloudAdjustment(for device: SavedDevice) throws -> CommandRoute? {
        guard screenID == device.id, !polling, !manualRefreshPending,
              moduleOnline, !localRoute, connectionIssue == nil,
              let origin = displayedCloud, sameRoute(origin.device, device),
              let reading = status, reading.receivedAt == origin.receivedAt,
              (0.0..<3.0).contains(reading.pulseAge), reading.radioSeq != nil,
              reading.version == "V1", reading.adjustment != nil,
              let cloud = try cloudClient(for: device) else { return nil }
        return CommandRoute(status: reading, cloud: cloud)
    }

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
        let task = Task { try await commandRoute(device) }
        activePoll = (device, task)
        defer { activePoll = nil }
        do {
            let route = try await withTaskCancellationHandler(operation: {
                try await task.value
            }, onCancel: { task.cancel() })
            guard !Task.isCancelled, screenID == nil || screenID == device.id else { return }
            display(route, for: device, allowReuse: true)
        } catch {
            guard !Task.isCancelled, screenID == nil || screenID == device.id else { return }
            connectionIssue = error as? DeviceConnectionIssue
            status = nil; moduleOnline = false
            observe(device: device, status: nil)
        }
    }
    struct PowerRequest {
        let deviceID: UUID
        let turnOn: Bool
        var sending = false
        var label: String {
            guard sending else { return "Проверяем состояние…" }
            return turnOn ? "Запускаем…" : "Останавливаем…"
        }
    }
    @Published private(set) var powerRequest: PowerRequest?
    @Published var commandProgress: String?
    @Published var localRoute = false
    var confirmationDelay: UInt64 = 1_500_000_000
    @Published private var screenID: UUID?
    func isSelected(_ id: UUID) -> Bool { screenID == id }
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
        defer { powerRequest = nil; busy = false; commandProgress = nil }
        let shown = status
        let liveDevice = devices.contains { $0.id == device.id }
        guard device.validTarget, (screenID == nil || liveDevice), screenID == nil || screenID == device.id,
              !liveDevice || devices.contains(where: { $0.sameAddress(as: device) }) else { return }
        if value == "power", let desiredPower {
            powerRequest = PowerRequest(deviceID: device.id, turnOn: desiredPower)
        }
        let start = ProcessInfo.processInfo.systemUptime
        func stillSelected() -> Bool {
            (screenID == nil || screenID == device.id) && (!liveDevice || devices.contains {
                sameRoute($0, device)
            })
        }
        // An in-flight read takes precedence. Only a guarded V1 adjustment
        // may reuse the displayed cloud reading. Power always gets a new read.
        let canReuse = value != "power" && liveDevice && !polling
        let checking = activePoll.flatMap { poll in
            value != "power" && sameRoute(poll.device, device) ? poll.task : nil
        }
        while polling && ProcessInfo.processInfo.systemUptime - start < 4 {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        guard !Task.isCancelled, stillSelected() else { return }
        guard !polling else { message = "Проверка связи затянулась. Команда не отправлена."; return }
        let route: CommandRoute
        let reused: Bool
        do {
            if canReuse, let recent = try recentCloudAdjustment(for: device) {
                route = recent
                reused = true
            } else {
                reused = false
                if let checking {
                    guard !checking.isCancelled else { return }
                    route = try await checking.value
                } else {
                    route = try await commandRoute(device)
                }
            }
        } catch {
            guard stillSelected() else { return }
            status = nil; moduleOnline = false
            message = "Не удалось прочитать состояние. Команда не отправлена."
            return
        }
        guard !Task.isCancelled, stillSelected() else { return }
        let current = route.status
        if !reused { display(route, for: device, allowReuse: false) }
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
        let sentSetting = current.adjustment
        if value != "power" && sentSetting == nil {
            message = "Настройка устарела. Команда не отправлена."
            return
        }
        displayedCloud = nil
        let fast = value != "power" && current.version == "V1"
        let awaiting: String
        if fast, value != "mode", let sentSetting {
            let targetValue = Int(sentSetting) + (value == "up" ? 1 : -1)
            let text = current.mode == "AUTO" ? "\(targetValue) °C" : "H\(targetValue)"
            awaiting = "Ждём подтверждения \(text)"
        } else {
            awaiting = "Ждём подтверждения отопителя"
        }
        commandProgress = fast && route.cloud != nil ? awaiting : "Отправляем команду"
        if value == "power" {
            powerRequest = PowerRequest(deviceID: device.id, turnOn: target, sending: true)
        }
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
                guard stillSelected(), !Task.isCancelled else { return }
                if fast, result.status?.belongs(to: cloudID) == true, let sentSetting,
                   let next = result.confirmedV1Adjustment(value, from: current, desiredMode: desiredMode,
                                                           sentSetting: sentSetting) {
                    recordMeasurement(next, for: device)
                    display(CommandRoute(status: next, cloud: (client, cloudID)), for: device, allowReuse: true)
                    return
                }
                if result.result == "already_set" { return }
                if result.result == "reject" {
                    message = "Команда отклонена. Проверьте состояние и ожидающие команды в разделе «Обслуживание»."
                    return
                }
            } else {
                _ = try await api.request(host: device.host, path: "/api/cmd", query: [URLQueryItem(name: "c", value: value)], timeout: 5)
            }
        } catch CloudClient.Failure.conflict {
            // Refresh once after a conflicting snapshot, never replay the POST.
            guard stillSelected(), !Task.isCancelled else { return }
            if fast, route.cloud != nil, let fresh = try? await cloudRoute(for: device) {
                guard stillSelected(), !Task.isCancelled else { return }
                recordMeasurement(fresh.status, for: device)
                display(fresh, for: device, allowReuse: true)
            }
            if stillSelected(), !Task.isCancelled { message = "Регулировка отклонена. Проверьте режим и текущую настройку." }
            return
        } catch CloudClient.Failure.notFound {
            if stillSelected() { message = "Сервер не нашёл пульт. Проверьте привязку устройства." }
            return
        } catch let error as URLError where error.code == .userAuthenticationRequired && route.cloud != nil {
            if stillSelected() { message = "Сервер отклонил доступ. Проверьте подключение к удалённому управлению." }
            return
        } catch {
            // Delivery may have succeeded. Do not retry or change the write route.
        }
        guard stillSelected(), !Task.isCancelled else { return }
        commandProgress = awaiting
        let deadline = ProcessInfo.processInfo.systemUptime + 16
        // Read only. Cover both fast V1 reply slots and keep the longer fallback
        // window for earlier firmware. The dashboard still uses actual telemetry.
        let early: [UInt64] = fast ? [550_000_000, 450_000_000, 700_000_000] : []
        for index in 0..<(fast ? 12 : 10) {
            let pause = index < early.count ? min(early[index], confirmationDelay) : confirmationDelay
            do { try await Task.sleep(nanoseconds: pause) } catch { return }
            guard stillSelected(), !Task.isCancelled else { return }
            if let next = try? await commandRoute(device) {
                guard stillSelected(), !Task.isCancelled else { return }
                let confirmed = next.status.confirms(value, from: current, desiredMode: desiredMode, sentSetting: sentSetting)
                display(next, for: device, allowReuse: confirmed)
                if confirmed { return }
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
            guard !Task.isCancelled, devices.contains(where: { $0.sameAddress(as: device) }) else {
                return "Устройство изменилось. Повторите проверку."
            }
            let result = try await client.reconcile(deviceID: id, expectedState: state)
            guard result.result == "sent_unconfirmed" else { return "Не удалось подтвердить восстановление." }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            let updated = try await client.status(deviceID: id)
            return updated.commandPending == false ? "Управление восстановлено." : "Восстановление ещё не подтверждено. Повторите проверку позже."
        } catch { return "Не удалось восстановить управление. Проверьте связь и повторите попытку позже." }
    }
}
