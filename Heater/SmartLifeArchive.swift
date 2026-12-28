import Foundation
import CryptoKit

struct PlugArchiveResponse: Decodable, Sendable {
    let enabled: Bool
    let background: Bool
    let days: [String: Double]
    let seconds: [String: Int]
    let code: Int?
    var lastAt: Int? = nil
    var watts: Double? = nil
    var points: [SensorArchivePoint]? = nil
    var counter: PlugCounter? = nil
}

struct PlugCounter: Decodable, Sendable {
    struct Month: Decodable, Sendable {
        let start, end, energy: Double
        let seconds: Int
    }
    let at: Int
    let reading, current, energy: Double
    let covered, elapsed, lastAt: Int
    let months: [String: Month]
}

enum PlugArchiveError: LocalizedError {
    case unavailable, rejected(Int), busy
    var errorDescription: String? {
        switch self {
        case .unavailable: return "Сервер учёта недоступен. Проверьте подключение и повторите."
        case .busy: return "Идёт подключение счётчика. Подождите несколько секунд."
        case .rejected(let code): return "Не удалось подключить фоновый учёт. Код \(code)."
        }
    }
}

struct PlugArchiveRequest: Encodable, Sendable {
    enum Action: String, Encodable { case enable, sample, history, disable, forget, counter }
    struct Access: Encodable, Sendable {
        let clientID, secret, region, deviceID: String
    }
    let scope: String
    let meter: String
    let year: Int
    let action: Action
    let tuya: Access?
    let watts: Double?
    let increment: Double?

    let climate: Bool
    let endingAt: Int?
    let temperature: Double?
    let humidity: Double?
    var counterAt: Int? = nil
    var counterReading: Double? = nil

    private enum CodingKeys: String, CodingKey {
        case scope, meter, year, action, tuya, watts, increment, kind, endingAt, temperature, humidity, counterAt, counterReading
    }
    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(scope, forKey: .scope)
        try fields.encode(meter, forKey: .meter)
        try fields.encode(year, forKey: .year)
        try fields.encode(action, forKey: .action)
        try fields.encodeIfPresent(tuya, forKey: .tuya)
        try fields.encodeIfPresent(counterAt, forKey: .counterAt)
        try fields.encodeIfPresent(counterReading, forKey: .counterReading)
        if climate {
            try fields.encode("climate", forKey: .kind)
            try fields.encodeIfPresent(endingAt, forKey: .endingAt)
            if action == .sample {
                try fields.encode(temperature, forKey: .temperature)
                try fields.encode(humidity, forKey: .humidity)
            }
        } else if action == .sample {
            try fields.encode(watts, forKey: .watts)
            try fields.encodeIfPresent(increment, forKey: .increment)
        }
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    init(_ action: Action, account: SmartLifeAccount, id: String, year: Int,
         allowBackground: Bool = false, watts: Double? = nil, increment: Double? = nil,
         climate: Bool = false, endingAt: Date? = nil, temperature: Double? = nil, humidity: Double? = nil) {
        self.climate = climate
        self.endingAt = climate && action == .history ? endingAt.map { Int($0.timeIntervalSince1970) } : nil
        self.temperature = climate && action == .sample ? temperature : nil
        self.humidity = climate && action == .sample ? humidity : nil
        self.action = action
        self.year = year
        scope = Self.digest([account.region.rawValue, account.clientID, account.uid].joined(separator: "/"))
        meter = Self.digest(scope + "/" + id)
        self.watts = action == .sample ? watts : nil
        self.increment = action == .sample ? increment : nil
        // Only the initial background registration needs Tuya credentials.
        tuya = action == .enable && allowBackground ?
            Access(clientID: account.clientID, secret: account.secret, region: account.region.rawValue, deviceID: id) : nil
    }
}

struct PlugArchiveClient {
    var send: (PlugArchiveRequest) async throws -> PlugArchiveResponse
    static let live = PlugArchiveClient { request in
        #if os(iOS)
        let address = CloudDefaults.address
        guard let base = URL(string: address), base.scheme == "https" else { throw PlugArchiveError.unavailable }
        let token: String
        if let saved = try CloudTokenStore.load(account: address) {
            token = saved
        } else if request.action == .enable {
            let created = try await CloudClient.createAccount(baseURL: base)
            if let existing = try CloudTokenStore.load(account: address) {
                token = existing
            } else {
                try CloudTokenStore.save(created, account: address)
                token = created
            }
        } else { throw PlugArchiveError.unavailable }
        let endpoint = base.appendingPathComponent("v1/plug-meter")
        var message = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData,
                                 timeoutInterval: request.action == .enable ? 32 : 10)
        message.httpMethod = "POST"
        message.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        message.setValue("application/json", forHTTPHeaderField: "Content-Type")
        message.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        message.httpBody = try JSONEncoder().encode(request)
        let (data, response) = try await archiveSession.data(for: message)
        guard let http = response as? HTTPURLResponse, http.url == endpoint, data.count < (request.climate ? 250000 : 150000) else {
            throw PlugArchiveError.unavailable
        }
        if http.statusCode == 422, let fields = try? JSONDecoder().decode([String:Int].self, from: data),
           let code = fields["code"] { throw PlugArchiveError.rejected(code) }
        guard http.statusCode == 200 else { throw PlugArchiveError.unavailable }
        if request.action == .forget {
            guard (try JSONDecoder().decode([String: Bool].self, from: data))["ok"] == true else {
                throw PlugArchiveError.unavailable
            }
            return PlugArchiveResponse(enabled: false, background: false, days: [:], seconds: [:], code: nil)
        }
        return try JSONDecoder().decode(PlugArchiveResponse.self, from: data)
        #else
        throw PlugArchiveError.unavailable
        #endif
    }
    #if os(iOS)
    private static let archiveSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: PlugArchiveRedirectGuard(), delegateQueue: nil)
    }()
    #endif
}

#if os(iOS)
private final class PlugArchiveRedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
#endif

extension SmartLifeStore {
    func savePlugCounter(id: String, reading: Double, at: Date) async throws {
        guard let account = plugAccount, socket(id) != nil, archives(id),
              reading.isFinite, (0...1_000_000_000).contains(reading), at <= Date() else {
            throw PlugArchiveError.unavailable
        }
        let token = plugNamespace
        var request = PlugArchiveRequest(.counter, account: account, id: id,
            year: SmartLifeEnergySnapshot.calendar.component(.year, from: at))
        request.counterAt = Int(at.timeIntervalSince1970)
        request.counterReading = reading
        let result = try await archiveClient.send(request)
        guard token == plugNamespace, let counter = result.counter else { throw PlugArchiveError.unavailable }
        var snapshot = energySnapshot(id: id)
        snapshot.counter = counter
        energy[id] = snapshot
    }
    private func archiveKey(_ account: SmartLifeAccount) -> String {
        "plug-archive." + PlugArchiveRequest(.forget, account: account, id: "", year: 0).scope
    }

    private func meters(_ account: SmartLifeAccount) -> Set<String> {
        Set(plugDefaults.stringArray(forKey: archiveKey(account)) ?? [])
    }

    var hasArchives: Bool { plugAccount.map { !meters($0).isEmpty } ?? false }

    func archives(_ id: String) -> Bool {
        guard let account = plugAccount else { return false }
        let request = PlugArchiveRequest(.history, account: account, id: id, year: 0)
        return meters(account).contains(request.meter)
    }

    // Run independently of relay control. Only the live app enables registration.
    // The test/preview stores use injected transports and never contact this server.
    func startMetering() {
        guard automaticMetering, let token = plugNamespace, let account = plugAccount,
              !archiveChanges.contains("*"), registration == nil else { return }
        let ids = devices.filter { $0.isPlug || $0.isClimateSensor }.map(\.id)
        guard !ids.isEmpty else { return }
        registration = Task { [weak self] in
            defer { if self?.plugNamespace == token { self?.registration = nil } }
            var previousActivation: Date?
            for id in ids {
                guard let self, self.plugNamespace == token, self.plugAccount == account, !Task.isCancelled else { return }
                let climate = self.sensor(id) != nil
                if !climate && self.socket(id) == nil { continue }
                let checked = climate ? self.sensorArchives[id]?.checked : self.energy[id]?.serverChecked
                if let checked, self.hasBackgroundReader(id), Date().timeIntervalSince(checked) < 120 { continue }
                if self.archives(id) {
                    await self.syncArchive(id: id, action: .history)
                    guard self.plugNamespace == token, !Task.isCancelled else { return }
                    if self.hasBackgroundReader(id) { continue }
                }
                if let retry = self.registrationRetry[id], retry > Date() { continue }
                if let previousActivation, Date().timeIntervalSince(previousActivation) < 3.2 {
                    do { try await Task.sleep(for: .milliseconds(3300)) } catch { return }
                }
                guard self.plugNamespace == token, self.socket(id) != nil || self.sensor(id) != nil, !Task.isCancelled else { return }
                await self.syncArchive(id: id, action: .enable, background: true)
                previousActivation = Date()
                guard self.plugNamespace == token, !Task.isCancelled else { return }
                if self.hasBackgroundReader(id) {
                    self.registrationRetry[id] = nil
                } else {
                    self.registrationRetry[id] = Date().addingTimeInterval(600)
                    // If the server cannot access Tuya, keep collecting phone samples.
                    if !self.archives(id) {
                        do { try await Task.sleep(for: .milliseconds(3300)) } catch { return }
                        guard self.plugNamespace == token, !Task.isCancelled else { return }
                        await self.syncArchive(id: id, action: .enable)
                        previousActivation = Date()
                    }
                }
            }
        }
    }

    private func hasBackgroundReader(_ id: String) -> Bool {
        sensor(id) != nil ? sensorArchives[id]?.background == true : energy[id]?.background == true
    }

    func forgetArchives() async throws {
        guard let account = plugAccount else { return }
        registration?.cancel()
        if let registration { await registration.value }
        guard hasArchives else { return }
        guard archiveChanges.isEmpty else { throw PlugArchiveError.busy }
        let token = plugNamespace
        archiveChanges.insert("*")
        defer { archiveChanges.remove("*") }
        _ = try await archiveClient.send(PlugArchiveRequest(.forget, account: account, id: "", year: 0))
        guard token == plugNamespace else { return }
        plugDefaults.removeObject(forKey: archiveKey(account))
        archiveTickets.removeAll()
        sensorArchives.removeAll()
        recentSensorPoints.removeAll()
        energy.removeAll()
    }

    func syncArchive(id: String, action: PlugArchiveRequest.Action, date: Date = Date(),
                     background: Bool = false) async {
        let climate = sensor(id) != nil
        guard let account = plugAccount, let token = plugNamespace, climate || socket(id) != nil,
              !archiveChanges.contains("*"), !archiveChanges.contains(id), action != .forget else { return }
        let changing = action == .enable || action == .disable
        if !changing && !archives(id) { return }
        if action == .sample && archiveTickets[id] != nil { return }
        let stamp = UUID()
        let request: PlugArchiveRequest
        let year = SmartLifeEnergySnapshot.calendar.component(.year, from: date)
        if climate {
            let point = action == .sample ? currentSensorPoint(id) : nil
            if action == .sample && point == nil { return }
            request = PlugArchiveRequest(action, account: account, id: id, year: year,
                allowBackground: background, climate: true, temperature: point?.temperature, humidity: point?.humidity)
        } else {
            let watts = liveWatts(id)
            if action == .sample && watts == nil && !(checked != nil && listError == nil && socket(id)?.online == false) { return }
            request = PlugArchiveRequest(action, account: account, id: id, year: year,
                allowBackground: background, watts: watts, increment: plugState(id).incrementKWh)
        }
        if changing { archiveChanges.insert(id) }
        archiveTickets[id] = stamp
        defer {
            if archiveTickets[id] == stamp { archiveTickets[id] = nil }
            if changing { archiveChanges.remove(id) }
        }
        // Persist the registration attempt before the POST: a lost response must
        // still allow the owner to revoke the connection after an app restart.
        if action == .enable {
            plugDefaults.set(Array(meters(account).union([request.meter])), forKey: archiveKey(account))
        }
        do {
            let response = try await archiveClient.send(request)
            guard token == plugNamespace, archiveTickets[id] == stamp else { return }
            if !response.enabled {
                plugDefaults.set(Array(meters(account).subtracting([request.meter])), forKey: archiveKey(account))
            }
            if climate {
                guard sensor(id) != nil else { return }
                sensorArchives[id] = SensorArchiveStatus(response)
                return
            }
            var snapshot = energySnapshot(id: id)
            if !response.enabled {
                let local = localMeter(id: id)?.history()
                snapshot.estimates = local?.days ?? [:]
                snapshot.coverage = local?.seconds ?? [:]
                snapshot.serverDates.removeAll()
            } else {
                for (day, amount) in response.days where day.count == 8 && day.hasPrefix(String(request.year))
                    && amount.isFinite && amount >= 0 {
                    guard let seconds = response.seconds[day], (1...86400).contains(seconds) else { continue }
                    snapshot.estimates[day] = amount
                    snapshot.coverage[day] = seconds
                    snapshot.serverDates.insert(day)
                }
            }
            snapshot.serverEnabled = response.enabled
            snapshot.counter = response.counter
            snapshot.background = response.background
            snapshot.serverChecked = Date()
            snapshot.serverLast = response.lastAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
            snapshot.serverHasPower = response.watts != nil
            snapshot.serverIssue = response.code.map { "Фоновый опрос приостановлен. Код \($0)." }
            energy[id] = snapshot
        } catch {
            guard token == plugNamespace, archiveTickets[id] == stamp, !Task.isCancelled else { return }
            if climate {
                guard sensor(id) != nil else { return }
                if case PlugArchiveError.rejected = error, sensorArchives[id]?.enabled != true {
                    plugDefaults.set(Array(meters(account).subtracting([request.meter])), forKey: archiveKey(account))
                }
                sensorArchives[id, default: SensorArchiveStatus()].issue =
                    (error as? PlugArchiveError)?.errorDescription ?? PlugArchiveError.unavailable.errorDescription
                return
            }
            var snapshot = energySnapshot(id: id)
            if case PlugArchiveError.rejected = error, !snapshot.serverEnabled {
                plugDefaults.set(Array(meters(account).subtracting([request.meter])), forKey: archiveKey(account))
            }
            snapshot.serverIssue = (error as? PlugArchiveError)?.errorDescription ?? PlugArchiveError.unavailable.errorDescription
            energy[id] = snapshot
        }
    }
}
