import Foundation

struct V1SampleAges: Codable, Equatable {
    let ambient, heat, voltage, control: UInt32?
    private enum CodingKeys: String, CodingKey { case ambient, heat, voltage, control }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ambient = try? c.decode(UInt32.self, forKey: .ambient)
        heat = try? c.decode(UInt32.self, forKey: .heat)
        voltage = try? c.decode(UInt32.self, forKey: .voltage)
        control = try? c.decode(UInt32.self, forKey: .control)
    }
}

struct SHTArchiveStatus {
    let blocks, missing, storage: Int
    init?(_ values: [Int]?) {
        guard let values, values.count == 3, (0...1200).contains(values[0]),
              (0...4_294_967_295).contains(values[1]), (0...2).contains(values[2]) else { return nil }
        blocks = values[0]
        missing = values[1]
        storage = values[2]
    }

    var note: String? {
        var lines: [String] = []
        if blocks > 0 { lines.append("Пульт передаёт архив. Осталось пакетов — \(blocks).") }
        if storage == 0 { lines.append("Память пульта недоступна. При отключении питания очередь пропадёт.") }
        if storage == 2 { lines.append("Пульт не может сохранить очередной пакет в память.") }
        if missing > 0 { lines.append("Пропусков после включения пульта — \(missing).") }
        return lines.isEmpty ? nil : lines.joined(separator: " ")
    }
}

/// Independent pulse counters. Radio protocol settings never populate these fields.
struct ComponentPulses: Codable, Equatable {
    let pump, fan: [Int]?

    private func value(_ pair: [Int]?, range: ClosedRange<Int>, ttl: Int, elapsed: TimeInterval) -> Int? {
        guard let pair, pair.count == 2, range.contains(pair[0]), (0..<ttl).contains(pair[1]),
              elapsed >= 0, Double(pair[1]) + elapsed * 1000 < Double(ttl) else { return nil }
        return pair[0]
    }
    func pumpText(after elapsed: TimeInterval) -> String? {
        guard let h = value(pump, range: 50...2550, ttl: 7000, elapsed: elapsed) else { return nil }
        return String(format: "%.2f Гц", locale: Locale(identifier: "ru_RU"), Double(h) / 100)
    }
    func fanText(after elapsed: TimeInterval) -> String? {
        guard let rpm = value(fan, range: 60...20000, ttl: 5000, elapsed: elapsed) else { return nil }
        return "\(rpm) об/мин"
    }
}

struct HeaterStatus: Decodable, Equatable {
    let state: String
    let voltage: Double?
    let ambient: Double?
    let caseTemperature: Double?
    let shtQueue: [Int]?
    let pulses: ComponentPulses?
    let v1Estimate: [Int]?
    let sht31: SHT31Sample?
    let thermostat: [Int]?
    let radio: RadioDiagnostics?
    let setpoint: Double?
    let pump: Double?
    let mode: String?
    let errorName: String?
    let supplyNominal: Int?
    let addr: String?
    let version: String?
    let v1AgeMs: V1SampleAges?
    let v1Page: UInt8?
    let powerLevel: Int?
    let v1Control: Bool?
    let radioSeq: UInt64?
    let radioAgeMs: UInt64?
    let radioValid: Bool?
    let receivedAt = Date()
    private let receivedAtUptime = ProcessInfo.processInfo.systemUptime
    enum CodingKeys: String, CodingKey {
        case state, voltage, ambient, setpoint, pump, mode, errorName, addr, version, radioAgeMs, radioValid
        case shtQueue, pulses, v1Estimate, sht31, thermostat, radio, v1AgeMs, v1Page, powerLevel, v1Control, radioSeq
        case caseTemperature = "case"
        case supplyNominal
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.decode(String.self, forKey: .state)
        voltage = try c.decodeIfPresent(Double.self, forKey: .voltage)
        ambient = try? c.decode(Double.self, forKey: .ambient)
        shtQueue = try? c.decode([Int].self, forKey: .shtQueue)
        pulses = try? c.decode(ComponentPulses.self, forKey: .pulses)
        v1Estimate = try? c.decode([Int].self, forKey: .v1Estimate)
        sht31 = try? c.decode(SHT31Sample.self, forKey: .sht31)
        thermostat = try? c.decode([Int].self, forKey: .thermostat)
        radio = try? c.decode(RadioDiagnostics.self, forKey: .radio)
        caseTemperature = try? c.decode(Double.self, forKey: .caseTemperature)
        setpoint = try c.decodeIfPresent(Double.self, forKey: .setpoint)
        pump = try c.decodeIfPresent(Double.self, forKey: .pump)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        errorName = try c.decodeIfPresent(String.self, forKey: .errorName)
        supplyNominal = try? c.decode(Int.self, forKey: .supplyNominal)
        addr = try c.decodeIfPresent(String.self, forKey: .addr)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        v1AgeMs = try? c.decode(V1SampleAges.self, forKey: .v1AgeMs)
        v1Page = try? c.decode(UInt8.self, forKey: .v1Page)
        powerLevel = try? c.decode(Int.self, forKey: .powerLevel)
        v1Control = try? c.decode(Bool.self, forKey: .v1Control)
        radioSeq = try? c.decode(UInt64.self, forKey: .radioSeq)
        radioAgeMs = try c.decodeIfPresent(UInt64.self, forKey: .radioAgeMs)
        radioValid = try c.decodeIfPresent(Bool.self, forKey: .radioValid)
    }
    var climateControl: ClimateControlState? {
        guard ProcessInfo.processInfo.systemUptime - receivedAtUptime < 15 else { return nil }
        return ClimateControlState(thermostat)
    }
    var controllerClimate: ControllerClimate? {
        guard let sht31 = sht31?.complete, sht31.isFresh(after: ProcessInfo.processInfo.systemUptime - receivedAtUptime) else { return nil }
        return sht31
    }
    // A V1 state reply may be newer than any of its display pages.
    private func recentV1(_ age: UInt32?) -> Bool {
        guard version == "V1", fresh, let age, age < 30_000 else { return false }
        return Double(age) / 1000 + max(0, ProcessInfo.processInfo.systemUptime - receivedAtUptime) < 30
    }
    var displayVoltage: Double? {
        guard completeTelemetry || recentV1(v1AgeMs?.voltage), let voltage, voltage.isFinite,
              voltage > 0, voltage <= 60 else { return nil }
        return voltage
    }
    var voltageText: String? {
        displayVoltage.map { String(format: "%.1f В", locale: Locale(identifier: "ru_RU"), $0) }
    }
    var v1Setting: String? {
        guard recentV1(v1AgeMs?.control) else { return nil }
        if mode == "MANUAL", let powerLevel, (1...6).contains(powerLevel) { return "Мощность H\(powerLevel)" }
        if mode == "AUTO", let setpoint, let degrees = Int8(exactly: setpoint), degrees > 0 {
            return "Задано \(degrees) °C"
        }
        return nil
    }
    var v1Detail: String {
        guard fresh else { return "Ждём ответ отопителя" }
        if v1AgeMs == nil { return "Чтобы видеть отдельные показания V1, обновите прошивку пульта до сборки 22 или выше." }
        if let v1Setting { return v1Setting }
        if state == "OFF" {
            switch (roomTemperature, displayVoltage) {
            case (nil, nil): return "Режим ожидания. Нет свежих данных о температуре и напряжении."
            case (nil, _): return "Режим ожидания. Температура в помещении пока неизвестна."
            case (_, nil): return "Режим ожидания. Напряжение пока неизвестно."
            default: return "Режим ожидания"
            }
        }
        return "Показания поступают по очереди. Прочерк означает, что свежих данных пока нет."
    }
    var roomTemperature: Int8? {
        guard completeTelemetry || recentV1(v1AgeMs?.ambient), let ambient else { return nil }
        return Int8(exactly: ambient)
    }
    // Include time spent waiting for the other response in a side-by-side check.
    var v1RoomAgeMs: Int? {
        guard let age = v1AgeMs?.ambient, recentV1(age) else { return nil }
        let elapsed = max(0, ProcessInfo.processInfo.systemUptime - receivedAtUptime)
        let total = Int(age) + Int(elapsed * 1000)
        return total < 30_000 ? total : nil
    }
    var validCaseTemperature: Double? {
        guard completeTelemetry || recentV1(v1AgeMs?.heat), let value = caseTemperature, value.isFinite,
              (0...255).contains(value), value.rounded() == value else { return nil }
        return value
    }
    var caseTemperatureText: String {
        validCaseTemperature.map { "\(Int($0)) °C" } ?? "— °C"
    }
    var caseTemperatureDiagnosticText: String {
        validCaseTemperature == nil ? "Нет данных" : caseTemperatureText
    }
    var archiveStatus: SHTArchiveStatus? {
        guard pulseAge < 15 else { return nil }
        return SHTArchiveStatus(shtQueue)
    }
    var pulseAge: TimeInterval { ProcessInfo.processInfo.systemUptime - receivedAtUptime }
    // Display only. The firmware models the transition between levels from
    // recordings. Neither value can confirm a command or replace a pulse count.
    func estimatedComponents(after elapsed: TimeInterval) -> (pump: String, fan: String)? {
        guard version == "V1", state == "RUNNING", mode == "MANUAL", errorName == "NORMAL",
              v1Page == nil || v1Page == 0x2c,
              radioValid == true, let radioAgeMs, radioAgeMs < 30_000,
              let controlAge = v1AgeMs?.control, controlAge < 30_000,
              let data = v1Estimate, data.count == 4,
              (1...6).contains(data[0]), data[0] == powerLevel,
              (140...440).contains(data[1]), (2300...4000).contains(data[2]),
              (0..<30_000).contains(data[3]), elapsed >= 0,
              Double(max(Int(radioAgeMs), Int(controlAge), data[3])) + elapsed * 1000 < 30_000 else { return nil }
        let hz = String(format: "%.2f Гц", locale: Locale(identifier: "ru_RU"), Double(data[1]) / 100)
        return (hz, "\(data[2]) об/мин")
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
    var radioSignal: Int? {
        guard fresh, let radio, radio.chip == "ready", radio.paired, !radio.searching,
              let dbm = radio.rssi, (-138 ... -1).contains(dbm) else { return nil }
        return dbm
    }
    var stablePower: Bool { fresh && (state == "OFF" || state == "RUNNING") }
    // A V1 control page says nothing about pump frequency or other V2 sensors.
    var adjustment: Double? {
        // Both the displayed setting and the re-read immediately before sending must be live.
        guard fresh, state == "RUNNING" else { return nil }
        if version == "V1" {
            guard v1Control == true, recentV1(v1AgeMs?.control),
                  errorName == "NORMAL" else { return nil }
            if mode == "MANUAL", let powerLevel, (1...6).contains(powerLevel) { return Double(powerLevel) }
            if mode == "AUTO", let setpoint, (8...35).contains(setpoint), setpoint.rounded() == setpoint { return setpoint }
            return nil
        }
        guard completeTelemetry else { return nil }
        return mode == "AUTO" ? setpoint : (mode == "MANUAL" ? pump : nil)
    }
    func allowsStep(_ up: Bool) -> Bool {
        guard let adjustment else { return false }
        if version != "V1" { return true }
        return up ? adjustment < (mode == "AUTO" ? 35 : 6) : adjustment > (mode == "AUTO" ? 8 : 1)
    }
    func confirms(_ action: String, from old: HeaterStatus, desiredMode: String?, sentSetting: Double? = nil) -> Bool {
        guard fresh, version == old.version else { return false }
        if let before = old.radioSeq {
            guard let seq = radioSeq, seq > before else { return false }
        }
        if action == "power" {
            return old.state == "OFF" ? ["STARTUP","WARMING","WARM WAIT","PRE-RUN","RUNNING"].contains(state)
                : ["SHUTDOWN","SHUTTING","COOLING","OFF"].contains(state)
        }
        // Freeze the validated starting value at TX. Only the new sample must
        // still be fresh when the heater answers.
        guard let before = sentSetting ?? old.adjustment, let after = adjustment else { return false }
        if action == "mode" { return mode == desiredMode && mode != old.mode }
        guard action == "up" || action == "down", mode == old.mode else { return false }
        if version == "V1" { return after == before + (action == "up" ? 1 : -1) }
        return action == "up" ? after > before : after < before
    }
    var completeTelemetry: Bool { fresh && version == "V2" }
    var russianError: String? {
        guard fresh, version == "V1" || version == "V2", let name = errorName else { return nil }
        switch name {
        case "NORMAL": return "Нет ошибок"
        case "STANDBY": return "Ожидание"
        default: return HeaterFault.reported(name)?.title
        }
    }
}

/// Raw values index the reference manuals. Firmware errorCode uses a different numbering.
enum HeaterFault: Int, CaseIterable, Identifiable {
    case lowVoltage = 1, highVoltage, glowPlug, pump, overheat, fan
    case controllerLink, flameOut, sensor, ignition, ambientSensor, controllerHeat

    var id: Int { rawValue }
    var code: String { String(format: "E-%02d", rawValue) }
    var title: String { descriptionFields.title }

    private var descriptionFields: (wireName: String?, title: String) {
        switch self {
        case .lowVoltage: return ("UNDERVOLTAGE", "Низкое напряжение")
        case .highVoltage: return ("OVERVOLTAGE", "Высокое напряжение")
        case .glowPlug: return ("SPARK PLUG", "Ошибка свечи накала")
        case .pump: return ("OIL PUMP", "Ошибка топливного насоса")
        case .overheat: return ("OVERHEAT", "Перегрев")
        case .fan: return ("MOTOR", "Ошибка двигателя")
        case .controllerLink: return ("DISCONNECT", "Ошибка подключения")
        case .flameOut: return ("EXTINGUISHED", "Пламя погасло")
        case .sensor: return ("SENSOR", "Ошибка датчика")
        case .ignition: return ("IGNITION", "Ошибка розжига")
        case .ambientSensor: return (nil, "Датчик температуры воздуха")
        case .controllerHeat: return (nil, "Перегрев платы управления")
        }
    }

    static func reported(_ name: String) -> Self? {
        allCases.first { $0.descriptionFields.wireName == name }
    }
}

// Advisory thresholds only. A voltage sample cannot confirm an E-code.
enum SupplyWarning: String {
    case low = "Низкое напряжение"
    case high = "Высокое напряжение"

    static func check(_ volts: Double?, nominal: Int) -> Self? {
        guard let volts, volts.isFinite, volts > 0, volts <= 60 else { return nil }
        if volts < (nominal == 24 ? 18 : 11.5) { return .low }
        if nominal == 12 && volts > 17 || nominal == 24 && volts > 32 { return .high }
        return nil
    }

    static func key(_ id: UUID) -> String { "heater.voltage." + id.uuidString }
    static func profile(_ id: UUID) -> Int { UserDefaults.standard.integer(forKey: key(id)) }
    static func remember(_ nominal: Int, for id: UUID) {
        if [0, 12, 24].contains(nominal), nominal != profile(id) {
            UserDefaults.standard.set(nominal, forKey: key(id))
        }
    }
}

enum HeaterFaultState: Equatable {
    case clear, fault(HeaterFault), unknown, unavailable

    init(status: HeaterStatus?) {
        guard let status, status.fresh, status.version == "V1" || status.version == "V2",
              let name = status.errorName, !name.isEmpty else { self = .unavailable; return }
        if let radio = status.radio, !radio.paired || radio.searching || radio.chip != "ready" {
            self = .unavailable
        } else if name == "NORMAL" || (name == "STANDBY" && status.state == "OFF") {
            self = .clear
        } else if let fault = HeaterFault.reported(name) {
            self = .fault(fault)
        } else {
            self = .unknown
        }
    }

    var buttonTitle: String {
        switch self {
        case .clear: return "Нет ошибок"
        case .fault: return "Есть ошибка"
        case .unknown: return "Код неизвестен"
        case .unavailable: return "Нет данных"
        }
    }

    var current: HeaterFault? {
        if case .fault(let fault) = self { return fault }
        return nil
    }
}

/// A mode-based indication is not a measurement of a component or proof of ignition.
/// This model is for display only. It never authorizes or confirms a command.
struct HeaterIndicators {
    enum Reading: Equatable {
        case noData, notReported, standby, byMode, cooling, fault, fuel, running, glowOff
        case frequency(String, active: Bool)
        case measured(String)
        case estimated(String)

        var active: Bool {
            switch self {
            case .byMode, .cooling, .fuel, .running, .measured, .estimated: return true
            case let .frequency(_, active): return active
            default: return false
            }
        }

        var isEstimate: Bool {
            if case .estimated = self { return true }
            return false
        }

        var componentValue: String? {
            switch self {
            case .measured, .estimated: return label
            default: return nil
            }
        }

        var spokenValue: String {
            if case let .estimated(value) = self { return "Оценка по звуку, \(value)" }
            return label
        }

        var label: String {
            switch self {
            case .noData: return "Нет данных"
            case .notReported: return "Нет статуса"
            case .standby: return "Ожидание"
            case .byMode: return "По режиму"
            case .cooling: return "Охлаждение"
            case .fault: return "Ошибка"
            case .fuel: return "Подача топлива"
            case .running: return "Работает"
            case .glowOff: return "Нет индикации"
            case let .estimated(value): return "≈\(value)"
            case let .frequency(value, _), let .measured(value): return value
            }
        }
    }

    private(set) var pump = Reading.noData
    private(set) var fan = Reading.noData
    private(set) var glowPlug = Reading.noData
    private(set) var purge = Reading.noData

    private(set) var page: UInt8?

    init(_ status: HeaterStatus?) {
        guard let status, status.fresh, status.version == "V1" || status.version == "V2" else { return }
        if let radio = status.radio, !radio.paired || radio.searching || radio.chip != "ready" { return }
        let state = status.state
        let v1 = status.version == "V1"
        let heating = state == "RUNNING"
        let cooling = state == "COOLING"
        let starting = ["STARTUP", "WARMING", "WARM WAIT", "PRE-RUN"].contains(state)
        let stopping = !v1 && ["SHUTDOWN", "SHUTTING"].contains(state)
        guard heating || cooling || starting || stopping || state == "OFF" else { return }
        let fault = status.errorName
        let normal = fault == "NORMAL" || fault == nil || (state == "OFF" && fault == "STANDBY")
        let idle: Reading = state == "OFF" && normal ? .standby : .notReported
        pump = idle
        fan = idle
        glowPlug = idle
        purge = cooling ? .cooling : idle
        if normal {
            if cooling || stopping { fan = .byMode }
            if v1 {
                // These are exact observed pages, not an unrestricted bit mask.
                // No timing or fabricated Hz/RPM values are used to light a tile.
                switch (status.v1Page, state) {
                case (0x2a, "STARTUP"):
                    page = 0x2a
                    pump = .standby
                    fan = .byMode
                    glowPlug = .byMode
                case (0x2e, "WARMING"):
                    page = 0x2e
                    pump = .byMode
                    fan = .byMode
                    glowPlug = .byMode
                case (0x2c, "RUNNING"):
                    page = 0x2c
                    pump = .fuel
                    fan = .running
                    glowPlug = .glowOff
                case (nil, "RUNNING"):
                    // Legacy 31/20 carries no separate component status.
                    fan = .byMode
                default: break
                }
            } else {
                if heating || starting { fan = .byMode }
                if let text = status.pumpFrequencyText, state != "OFF" {
                    pump = .frequency(text, active: (heating || starting) && (status.pump ?? 0) > 0)
                }
                if state == "STARTUP" || state == "WARMING" { glowPlug = .byMode }
            }
        }
        let elapsed = status.pulseAge
        if let estimate = status.estimatedComponents(after: elapsed) {
            pump = .estimated(estimate.pump)
            fan = .estimated(estimate.fan)
        }
        if normal && state != "OFF", let pulses = status.pulses {
            if let text = pulses.pumpText(after: elapsed) { pump = .measured(text) }
            if let text = pulses.fanText(after: elapsed) { fan = .measured(text) }
        }
        if fault == "OIL PUMP" { pump = .fault }
        if fault == "MOTOR" { fan = .fault }
        if fault == "SPARK PLUG" { glowPlug = .fault }
    }

    var explanation: String? {
        let measured = [pump, fan].contains { reading in
            if case .measured = reading { return true }
            return false
        }
        if pump.isEstimate || fan.isEstimate {
            let source = "Знаком ≈ отмечена оценка по записям звука отопителя для текущей ступени мощности."
            return measured ? source + " Второе значение получено с импульсного датчика." : source
        }
        if measured {
            return "Числа получены с импульсных датчиков пульта. Текстовые статусы определяются по режиму отопителя."
        }
        if page == 0x2c {
            return "Данные по режиму V1. Нет свежих измерений частоты насоса и оборотов вентилятора."
        }
        if [pump, fan, glowPlug].contains(.byMode) {
            return "«По режиму» — оценка по стадии работы. Она не подтверждает работу отдельного узла."
        }
        return nil
    }
}

// A frozen pair of observations, never a replacement for live control telemetry.
struct V1TemperatureCheck {
    struct Sample {
        let degrees: Int
        let ageMs: Int

        init?(_ status: HeaterStatus?) {
            guard let status, let degrees = status.roomTemperature, let age = status.v1RoomAgeMs else { return nil }
            self.degrees = Int(degrees)
            self.ageMs = age
        }

        var text: String {
            let age = String(format: "%.1f", locale: Locale(identifier: "ru_RU"), Double(ageMs) / 1000)
            return "\(degrees) °C · \(age) с"
        }
    }

    let time = Date()
    let local: Sample?
    let cloud: Sample?
    let difference: Int?

    init(local: HeaterStatus?, cloud: HeaterStatus?) {
        self.local = Sample(local)
        self.cloud = Sample(cloud)
        if let a = self.local, let b = self.cloud, local?.state == cloud?.state {
            difference = b.degrees - a.degrees
        } else {
            difference = nil
        }
    }
}

/// Freeze the server's signed number and the exact dashboard string from the same reply.
/// A stale value or a missing sensor must not be reported as zero.
struct RemoteRoomSample {
    let time: Date
    let mode: String
    let server: Int?
    let dashboard: String
    let age: Int?
    let sequence: UInt64?

    init(_ response: CloudDeviceStatus, time: Date = .now) {
        self.time = time
        guard let status = try? response.onlineReading(), status.version == "V1", status.fresh else {
            mode = !response.online ? "Пульт не в сети" : "Нет свежего ответа V1"
            server = nil
            dashboard = "—"
            age = nil
            sequence = nil
            return
        }
        mode = status.russianState
        age = status.v1RoomAgeMs
        sequence = status.radioSeq
        server = age == nil ? nil : response.ambient.flatMap { Int(exactly: $0) }
        dashboard = DashboardClimate(status: status).roomTemperature
    }

    var serverText: String { server.map { "\($0) °C" } ?? "—" }
    var timestamp: String { time.formatted(date: .omitted, time: .standard) }
    var details: String {
        let duration = age.map { String(format: "%.1f с", locale: Locale(identifier: "ru_RU"), Double($0) / 1000) }
        let frame = sequence.map { " · кадр \($0)" } ?? ""
        return (duration.map { "Давность " + $0 } ?? "Нет свежего замера") + frame
    }
    var report: String {
        "\(timestamp) · \(mode)\nСервер \(serverText) · Карточка \(dashboard)\n\(details)"
    }
}

struct RadioDiagnostics: Codable, Equatable {
    let chip: String
    let paired, searching: Bool
    let rssi, wifiRssi: Int?
    let revision, reason: UInt8?
    let drops, recoveries, repairs, restarts: UInt32?

    var wifiSignal: Int? {
        guard let wifiRssi, (-127 ... -1).contains(wifiRssi) else { return nil }
        return wifiRssi
    }
    var label: String {
        switch chip {
        case "ready": return "Отвечает по SPI"
        case "timeout": return "Нет ответа по SPI"
        case "identity": return "Чип не опознан"
        case "config": return "Ошибка настройки"
        default: return "Не проверен"
        }
    }
    static func strength(_ dbm: Int) -> String {
        let grade = dbm >= -70 ? "Сильный" : dbm >= -90 ? "Средний" : "Слабый"
        return "\(grade) · \(dbm) дБм"
    }
}

struct CloudDeviceStatus: Codable {
    let slot: Int?
    let parentID: String?
    let secondDeviceID: String?
    let heaterIDs: [String]?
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
    let v1AgeMs: V1SampleAges?
    let v1Page: UInt8?
    let powerLevel: Int?
    let v1Control: Bool?
    let radioSeq: UInt64?
    let errorName: String?
    let supplyNominal: Int?
    let caseTemperature: Double?
    let shtQueue: [Int]?
    let pulses: ComponentPulses?
    let v1Estimate: [Int]?
    let sht31: SHT31Sample?
    let thermostat: [Int]?
    let radio: RadioDiagnostics?
    let commandPending: Bool?
    enum CodingKeys: String, CodingKey {
        case slot, parentID = "parent_id", secondDeviceID, heaterIDs
        case online, state, radioValid, radioAgeMs, voltage, ambient, setpoint, pump, mode, version, errorName, commandPending
        case shtQueue, pulses, v1Estimate, sht31, thermostat, radio, v1AgeMs, v1Page, powerLevel, v1Control, radioSeq
        case caseTemperature = "case"
        case supplyNominal
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        slot = try c.decodeIfPresent(Int.self, forKey: .slot)
        parentID = try c.decodeIfPresent(String.self, forKey: .parentID)
        secondDeviceID = try c.decodeIfPresent(String.self, forKey: .secondDeviceID)
        heaterIDs = try c.decodeIfPresent([String].self, forKey: .heaterIDs)
        online = try c.decode(Bool.self, forKey: .online)
        state = try c.decodeIfPresent(String.self, forKey: .state)
        radioValid = try c.decodeIfPresent(Bool.self, forKey: .radioValid)
        radioAgeMs = try c.decodeIfPresent(UInt64.self, forKey: .radioAgeMs)
        voltage = try c.decodeIfPresent(Double.self, forKey: .voltage)
        ambient = try? c.decode(Double.self, forKey: .ambient)
        setpoint = try c.decodeIfPresent(Double.self, forKey: .setpoint)
        pump = try c.decodeIfPresent(Double.self, forKey: .pump)
        mode = try c.decodeIfPresent(String.self, forKey: .mode)
        version = try c.decodeIfPresent(String.self, forKey: .version)
        v1AgeMs = try? c.decode(V1SampleAges.self, forKey: .v1AgeMs)
        v1Page = try? c.decode(UInt8.self, forKey: .v1Page)
        powerLevel = try? c.decode(Int.self, forKey: .powerLevel)
        v1Control = try? c.decode(Bool.self, forKey: .v1Control)
        radioSeq = try? c.decode(UInt64.self, forKey: .radioSeq)
        errorName = try c.decodeIfPresent(String.self, forKey: .errorName)
        supplyNominal = try? c.decode(Int.self, forKey: .supplyNominal)
        shtQueue = try? c.decode([Int].self, forKey: .shtQueue)
        pulses = try? c.decode(ComponentPulses.self, forKey: .pulses)
        v1Estimate = try? c.decode([Int].self, forKey: .v1Estimate)
        sht31 = try? c.decode(SHT31Sample.self, forKey: .sht31)
        thermostat = try? c.decode([Int].self, forKey: .thermostat)
        radio = try? c.decode(RadioDiagnostics.self, forKey: .radio)
        caseTemperature = try? c.decode(Double.self, forKey: .caseTemperature)
        commandPending = try c.decodeIfPresent(Bool.self, forKey: .commandPending)
    }
}

extension CloudDeviceStatus {
    func onlineReading() throws -> HeaterStatus {
        guard online else { throw DeviceConnectionIssue.offline }
        guard var fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(self)) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }
        if state == nil {
            fields["state"] = "UNKNOWN"
            fields["radioValid"] = false
        }
        return try JSONDecoder().decode(HeaterStatus.self, from: JSONSerialization.data(withJSONObject: fields))
    }
}
