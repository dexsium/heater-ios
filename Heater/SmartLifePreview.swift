import Foundation

extension SmartLifeStore {
    static func forDeviceList() -> SmartLifeStore {
        #if DEBUG && targetEnvironment(simulator)
        let flags = ProcessInfo.processInfo.arguments
        if flags.contains("-ui-smartlife") && flags.contains("-ui-test-empty") {
            return SmartLifeStore(vault: SmartLifePreviewVault()) { _ in SmartLifePreviewClient() }
        }
        #endif
        let store = SmartLifeStore()
        store.automaticMetering = true
        return store
    }
}

#if DEBUG && targetEnvironment(simulator)
extension SensorHistory {
    // Relative to the requested window so the UI tests also work across midnight
    // and on dates with 23 or 25 hours. Only the completed windows have a gap.
    static func chartFixture(start: Date?, end: Date) -> SensorHistory {
        let upper = Int(end.timeIntervalSince1970)
        let lower = Int(start?.timeIntervalSince1970 ?? end.timeIntervalSince1970 - 86_400)
        if let start, Calendar.current.isDateInToday(start) {
            return SensorHistory(points: [
                SensorArchivePoint(at: lower, temperature: 4.9, humidity: 41.8)
            ], background: true)
        }

        let duration = upper - lower
        guard duration > 0 else { return SensorHistory() }
        var points = [SensorArchivePoint]()
        var offset = 0
        while offset < duration {
            defer { offset += offset.isMultiple(of: 900) ? 540 : 360 }
            let fraction = Double(offset) / Double(duration)
            guard !(0.35...0.68).contains(fraction) else { continue }
            let left = fraction < 0.35
            let slope = min(1.0, max(0.0, (fraction - 0.89) / 0.1))
            let peak = fraction < 0.14 ? pow(sin(.pi * fraction / 0.14), 2) : 0
            let trough = (0.68...0.77).contains(fraction) ? pow(sin(.pi * (fraction - 0.68) / 0.09), 2) : 0
            points.append(SensorArchivePoint(at: lower + offset,
                temperature: left ? 7.7 + 4 * peak : -2.8 - 0.3 * slope - 3 * trough,
                humidity: left ? 35.6 + 16 * peak : 64.5 + 0.7 * slope - 20 * trough))
        }
        points.append(SensorArchivePoint(at: upper, temperature: -3.1, humidity: 65.2))
        return SensorHistory(points: points, background: true)
    }
}

private struct SmartLifePreviewVault: SmartLifeSaving {
    func load() throws -> SmartLifeLink? {
        SmartLifeLink(account: SmartLifeAccount(region: .centralEurope, clientID: "preview",
                                                secret: "example", uid: "preview"), namespace: UUID())
    }
    func save(_ link: SmartLifeLink) throws {}
    func forget() throws {}
    func catalog(for link: SmartLifeLink) -> [SmartLifeDevice] { [] }
    func remember(_ devices: [SmartLifeDevice], for link: SmartLifeLink) {}
}

private actor SmartLifePreviewClient: SmartLifeServing {
    private var sensor: [SmartLifeStatus] = [
        .init(code: "va_temperature", value: .number(49)), .init(code: "va_humidity", value: .number(418)),
        .init(code: "battery_percentage", value: .number(25)), .init(code: "temp_unit_convert", value: .string("c")),
        .init(code: "temp_correction", value: .number(0)), .init(code: "alarm_switch", value: .bool(false))
    ]
    private var plug: [SmartLifeStatus] = [
        .init(code: "switch_1", value: .bool(true)), .init(code: "countdown_1", value: .number(0)),
        .init(code: "cur_power", value: .number(14825)), .init(code: "cur_voltage", value: .number(2300)),
        .init(code: "cur_current", value: .number(6450)), .init(code: "add_ele", value: .number(245)),
        .init(code: "fault", value: .number(0)), .init(code: "relay_status", value: .string("last")),
        .init(code: "light_mode", value: .string("relay")), .init(code: "child_lock", value: .bool(false)),
        .init(code: "overcharge_switch", value: .bool(true)), .init(code: "power_coe", value: .number(3500))
    ]
    func plugSchema(id: String) async throws -> SmartLifePlugSchema {
        let controls: [SmartLifeSpecification] = [
            .init(code: "switch_1", type: "Boolean"), .init(code: "child_lock", type: "Boolean"),
            .init(code: "overcharge_switch", type: "Boolean"),
            .init(code: "countdown_1", type: "Integer", values: #"{"min":0,"max":86400,"step":1,"scale":0,"unit":"s"}"#),
            .init(code: "relay_status", type: "Enum", values: #"{"range":["power_on","power_off","last"]}"#),
            .init(code: "light_mode", type: "Enum", values: #"{"range":["none","relay","pos"]}"#)
        ]
        let meter: [SmartLifeSpecification] = [
            .init(code: "cur_power", type: "Integer", values: #"{"scale":1,"unit":"W"}"#),
            .init(code: "cur_voltage", type: "Integer", values: #"{"scale":1,"unit":"V"}"#),
            .init(code: "cur_current", type: "Integer", values: #"{"scale":0,"unit":"mA"}"#),
            .init(code: "add_ele", type: "Integer", values: #"{"scale":3,"unit":"kWh"}"#)
        ]
        return SmartLifePlugSchema(status: meter + controls, functions: controls)
    }
    func sendPlug(id: String, command: SmartLifePlugCommand) async throws {
        guard id == "previewPlug", let index = plug.firstIndex(where: { $0.code == command.code }) else {
            throw URLError(.unsupportedURL)
        }
        plug[index] = .init(code: command.code, value: command.value)
        if command.code == "switch_1" {
            plug[2] = .init(code: "cur_power", value: .number(command.value == .bool(true) ? 14825 : 0))
            plug[4] = .init(code: "cur_current", value: .number(command.value == .bool(true) ? 6450 : 0))
        }
    }
    func plugEnergy(id: String, period: SmartLifeEnergyPeriod, start: String, end: String) async throws -> [String: Double] {
        let prefix = String(start.dropLast(2))
        let count = Int(end.suffix(2)) ?? 1
        let now = Date()
        let current = SmartLifeEnergySnapshot.key(now, period: .month)
        func dailyEnergy(_ day: Int) -> Double {
            Double((day * 7) % 13 + 5) / 4
        }
        var data = [String: Double]()
        for index in 1...count {
            let code = prefix + String(format: "%02d", index)
            if period == .day {
                data[code] = dailyEnergy(index)
            } else {
                let cal = SmartLifeEnergySnapshot.calendar
                let date = cal.date(from: DateComponents(year: Int(prefix), month: index)) ?? now
                let days = code == current ? cal.component(.day, from: now) : cal.range(of: .day, in: .month, for: date)?.count ?? 30
                data[code] = (1...days).reduce(0.0) { $0 + dailyEnergy($1) }
            }
        }
        return data
    }

    func devices() async throws -> [SmartLifeDevice] {
        [SmartLifeDevice(id: "previewSensor", name: "Датчик в гостиной", category: "wsdcg", online: true,
                         productName: "Температура и влажность", status: []),
         SmartLifeDevice(id: "previewPlug", name: "Умная розетка в гараже", category: "cz", online: true,
                         productName: "Умная розетка", status: []),
         SmartLifeDevice(id: "previewDoor", name: "Входная дверь", category: "mcs", online: false,
                         productName: "Датчик открытия", status: [])]
    }
    func status(id: String) async throws -> [SmartLifeStatus] {
        if id == "previewPlug" { return plug }
        if id == "previewDoor" { return [.init(code: "doorcontact_state", value: .bool(false))] }
        return sensor
    }
    func sensorSchema(id: String) async throws -> SmartLifePlugSchema {
        let controls: [SmartLifeSpecification] = [
            .init(code: "temp_unit_convert", type: "Enum", values: #"{"range":["c","f"]}"#),
            .init(code: "temp_correction", type: "Integer", values: #"{"min":-50,"max":50,"step":1,"scale":1,"unit":"°C"}"#),
            .init(code: "alarm_switch", type: "Boolean")
        ]
        let fields = try await specifications(id: id)
        return SmartLifePlugSchema(status: fields + controls, functions: controls)
    }
    func sendSensor(id: String, command: SmartLifePlugCommand) async throws {
        guard id == "previewSensor", let index = sensor.firstIndex(where: { $0.code == command.code }) else {
            throw URLError(.unsupportedURL)
        }
        sensor[index] = .init(code: command.code, value: command.value)
    }
    func specifications(id: String) async throws -> [SmartLifeSpecification] {
        [.init(code: "va_temperature", values: #"{"scale":1,"unit":"℃"}"#),
         .init(code: "va_humidity", values: #"{"scale":1,"unit":"%"}"#),
         .init(code: "battery_percentage", values: #"{"scale":0,"unit":"%"}"#)]
    }
}
#endif
