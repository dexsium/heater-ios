import Foundation

struct SensorArchivePoint: Decodable, Equatable, Sendable {
    let at: Int
    let temperature: Double?
    let humidity: Double?
}

struct SensorHistory: Sendable {
    var points: [SensorArchivePoint] = []
    var issue: String?
    var background = false
}

struct SensorArchiveStatus {
    var enabled = false
    var background = false
    var checked: Date?
    var lastAt: Date?
    var issue: String?

    init() {}
    init(_ response: PlugArchiveResponse) {
        enabled = response.enabled
        background = response.background
        checked = Date()
        lastAt = response.lastAt.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        issue = response.code.map { "Связь сервера с датчиком прервана. Код \($0)." }
    }
}

extension SmartLifeStore {
    func sensor(_ id: String) -> SmartLifeDevice? {
        devices.first { $0.id == id && $0.isClimateSensor }
    }

    func sensorState(_ id: String) -> SmartLifeSensorState {
        sensors[id] ?? SmartLifeSensorState(values: sensor(id)?.status ?? [])
    }

    func canEditSensor(_ id: String) -> Bool {
        guard let state = sensors[id], !importing, !loading, !state.saving,
              state.issue == nil, state.commandIssue == nil, let date = state.received,
              listError == nil, checked != nil, sensor(id)?.online == true else { return false }
        return (0...180).contains(Date().timeIntervalSince(date))
    }

    // One read for both the list and the detail screen. The catalog can be the
    // only source of status for some accounts, but is never used to confirm writes.
    func readSensor(id: String, force: Bool = false) async {
        guard !Task.isCancelled, !importing, sensor(id) != nil else { return }
        if force || listError != nil || checked == nil || Date().timeIntervalSince(checked ?? .distantPast) >= 60 {
            await refresh(force: true)
        }
        guard !Task.isCancelled, !importing, !loading, let client = plugClient,
              let device = sensor(id), let token = plugNamespace, let checked, listError == nil else { return }
        var state = sensorState(id)
        guard !state.saving, !state.loading else { return }
        if !force, state.issue == nil, state.commandIssue == nil, let received = state.received,
           (0..<25).contains(Date().timeIntervalSince(received)) { return }
        let ticket = UUID()
        state.ticket = ticket
        state.loading = true
        sensors[id] = state
        defer { if sensors[id]?.ticket == ticket { sensors[id]?.loading = false } }
        do {
            let schema = try await client.sensorSchema(id: id)
            guard sensors[id]?.ticket == ticket, !Task.isCancelled else { return }
            sensors[id]?.schema = schema
            let values = try await client.status(id: id)
            guard token == plugNamespace, sensors[id]?.ticket == ticket, !Task.isCancelled else { return }
            guard !values.isEmpty else { throw URLError(.zeroByteResource) }
            sensors[id]?.values = values
            sensors[id]?.received = Date()
            sensors[id]?.issue = nil
            sensors[id]?.commandIssue = nil
        } catch {
            guard token == plugNamespace, sensors[id]?.ticket == ticket, !Task.isCancelled else { return }
            sensors[id]?.issue = Self.message(error)
            guard !device.status.isEmpty, checked > (state.received ?? .distantPast) else { return }
            sensors[id]?.values = device.status
            sensors[id]?.received = checked
        }
        recordSensorPoint(id)
        startMetering()
    }

    func currentSensorPoint(_ id: String) -> SensorArchivePoint? {
        guard listError == nil, checked != nil, let online = sensor(id)?.online,
              let state = sensors[id], let date = state.received,
              (0...90).contains(Date().timeIntervalSince(date)) else { return nil }
        if online && state.temperature == nil && state.humidity == nil { return nil }
        return SensorArchivePoint(at: Int(date.timeIntervalSince1970),
                                  temperature: online ? state.temperature : nil,
                                  humidity: online ? state.humidity : nil)
    }

    private func recordSensorPoint(_ id: String) {
        guard let point = currentSensorPoint(id) else { return }
        var recent = recentSensorPoints[id] ?? []
        if let last = recent.last, last.at >= point.at { return }
        recent.removeAll { $0.at < point.at - 86_400 }
        recent.append(point)
        recentSensorPoints[id] = recent
        guard automaticMetering, archives(id), let token = plugNamespace else { return }
        Task { [weak self] in
            guard let self, self.plugNamespace == token, self.sensor(id) != nil else { return }
            await self.syncArchive(id: id, action: .sample)
        }
    }

    func sensorHistory(id: String, endingAt end: Date, startingAt start: Date? = nil) async -> SensorHistory {
        #if DEBUG && targetEnvironment(simulator)
        let flags = ProcessInfo.processInfo.arguments
        if id == "previewSensor", flags.contains("-ui-smartlife-chart-history"),
           flags.contains("-ui-smartlife"), flags.contains("-ui-test-empty") {
            return .chartFixture(start: start, end: end)
        }
        #endif
        guard let account = plugAccount, let token = plugNamespace, sensor(id) != nil else {
            return SensorHistory(issue: "Датчик недоступен.")
        }
        let upper = Int(end.timeIntervalSince1970)
        let lower = Int((start ?? end.addingTimeInterval(-86_400)).timeIntervalSince1970)
        guard lower <= upper, upper - lower <= 26 * 3600 else { return SensorHistory(issue: "Проверьте выбранную дату.") }
        let cached = (recentSensorPoints[id] ?? []).filter { (lower...upper).contains($0.at) }
        guard archives(id), !archiveChanges.contains("*"), !archiveChanges.contains(id) else {
            return SensorHistory(points: cached, issue: sensorArchives[id]?.issue ??
                (automaticMetering ? "Подключаем архив датчика…" : nil))
        }
        do {
            var points = [Int: SensorArchivePoint]()
            var status = SensorArchiveStatus()
            // The server returns a rolling 24-hour window. A calendar day can
            // be longer when daylight saving time ends.
            var ends = [upper]
            if upper - lower > 86_400 { ends.append(upper - 86_401) }
            for at in ends {
                let date = Date(timeIntervalSince1970: TimeInterval(at))
                let request = PlugArchiveRequest(.history, account: account, id: id,
                    year: Calendar.current.component(.year, from: date), climate: true, endingAt: date)
                let response = try await archiveClient.send(request)
                guard token == plugNamespace, sensor(id) != nil, archives(id), !Task.isCancelled else { return SensorHistory() }
                guard response.enabled, let samples = response.points else { throw PlugArchiveError.unavailable }
                if at == upper { status = SensorArchiveStatus(response) }
                for point in samples where (lower...upper).contains(point.at) {
                    points[point.at] = point
                }
            }
            if points.isEmpty && !cached.isEmpty {
                return SensorHistory(points: cached, issue: "За этот период пока есть только замеры с телефона.",
                                     background: status.background)
            }
            return SensorHistory(points: points.values.sorted { $0.at < $1.at }, issue: status.issue, background: status.background)
        } catch {
            guard token == plugNamespace, sensor(id) != nil, archives(id), !Task.isCancelled else { return SensorHistory() }
            return SensorHistory(points: cached, issue: cached.isEmpty
                ? "Не удалось загрузить историю. Проверьте подключение к интернету."
                : "Сервер недоступен. Показаны замеры с этого телефона.")
        }
    }

    // Only a supported absolute value chosen by the user may be written. Never
    // replay the command, even when a sleeping sensor cannot confirm it at once.
    @discardableResult
    func applySensor(id: String, setting: SmartLifeSensorSetting, value: SmartLifeValue) async -> Bool {
        guard canEditSensor(id), var state = sensors[id], let client = plugClient,
              let current = state.value(setting.code), current == setting.current,
              let command = state.command(for: setting.code, value: value) else { return false }
        let ticket = UUID()
        state.ticket = ticket
        state.saving = true
        state.loading = false
        sensors[id] = state
        defer { if sensors[id]?.ticket == ticket { sensors[id]?.saving = false } }
        do {
            try await client.sendSensor(id: id, command: command)
            for delay in [0, 800, 2000, 3500] {
                guard sensors[id]?.ticket == ticket else { return false }
                if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
                guard sensors[id]?.ticket == ticket else { return false }
                let values = try await client.status(id: id)
                guard sensors[id]?.ticket == ticket else { return false }
                guard SmartLifeSensorState.confirms(command, in: values) else { continue }
                sensors[id]?.values = values
                sensors[id]?.received = Date()
                sensors[id]?.commandIssue = nil
                recordSensorPoint(id)
                return true
            }
            sensors[id]?.commandIssue = "Датчик пока не подтвердил изменение. Дождитесь следующего обновления."
        } catch {
            if sensors[id]?.ticket == ticket { sensors[id]?.commandIssue = Self.message(error) }
        }
        return false
    }
}
