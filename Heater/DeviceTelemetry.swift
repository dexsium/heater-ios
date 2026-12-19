import Foundation

struct HeaterStatus: Decodable, Equatable {
    let state: String
    let voltage: Double?
    let ambient: Double?
    let caseTemperature: Double?
    let sht31: ControllerClimate?
    let radio: RadioDiagnostics?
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
        case sht31, radio
        case caseTemperature = "case"
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        state = try c.decode(String.self, forKey: .state)
        voltage = try c.decodeIfPresent(Double.self, forKey: .voltage)
        ambient = try? c.decode(Double.self, forKey: .ambient)
        sht31 = try? c.decode(ControllerClimate.self, forKey: .sht31)
        radio = try? c.decode(RadioDiagnostics.self, forKey: .radio)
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
    var roomTemperature: Int8? {
        guard completeTelemetry, let ambient else { return nil }
        return Int8(exactly: ambient)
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
    var radioSignal: Int? {
        guard fresh, let radio, radio.chip == "ready", radio.paired, !radio.searching,
              let dbm = radio.rssi, (-138 ... -1).contains(dbm) else { return nil }
        return dbm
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
    let radio: RadioDiagnostics?
    let commandPending: Bool?
    enum CodingKeys: String, CodingKey {
        case online, state, radioValid, radioAgeMs, voltage, ambient, setpoint, pump, mode, version, errorName, commandPending
        case sht31, radio
        case caseTemperature = "case"
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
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
        errorName = try c.decodeIfPresent(String.self, forKey: .errorName)
        sht31 = try? c.decode(ControllerClimate.self, forKey: .sht31)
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
