import Foundation

struct SmartLifeStatus: Codable, Equatable, Sendable {
    let code: String
    let value: SmartLifeValue
}

// Tuya reports a JSON value directly, without a discriminator or an enum wrapper.
enum SmartLifeValue: Codable, Equatable, Sendable {
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([SmartLifeValue])
    case object([String: SmartLifeValue])
    case null

    init(from decoder: Decoder) throws {
        let data = try decoder.singleValueContainer()
        if data.decodeNil() { self = .null }
        else if let value = try? data.decode(Bool.self) { self = .bool(value) }
        else if let value = try? data.decode(Double.self) { self = .number(value) }
        else if let value = try? data.decode(String.self) { self = .string(value) }
        else if let items = try? data.decode([SmartLifeValue].self) { self = .array(items) }
        else { self = .object(try data.decode([String: SmartLifeValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var data = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try data.encode(value)
        case .number(let value): try data.encode(value)
        case .string(let value): try data.encode(value)
        case .array(let items): try data.encode(items)
        case .object(let fields): try data.encode(fields)
        case .null: try data.encodeNil()
        }
    }
}

struct SmartLifeSpecification: Codable, Equatable, Sendable {
    let code: String
    let name: String?
    let type: String?
    let values: String?

    init(code: String, name: String? = nil, type: String? = nil, values: String? = nil) {
        self.code = code
        self.name = name
        self.type = type
        self.values = values
    }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        code = try data.decode(String.self, forKey: .code)
        name = try? data.decode(String.self, forKey: .name)
        type = try? data.decode(String.self, forKey: .type)
        if let object = try? data.decode([String: SmartLifeValue].self, forKey: .values) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            values = String(decoding: try encoder.encode(object), as: UTF8.self)
        } else {
            values = try? data.decode(String.self, forKey: .values)
        }
    }
}

struct SmartLifeReading: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let value: String
}

enum SmartLifeReadings {
    static func rows(status: [SmartLifeStatus], specifications: [SmartLifeSpecification] = []) -> [SmartLifeReading] {
        let specs = Dictionary(specifications.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first })
        var occurrences: [String: Int] = [:]
        return status.compactMap { item in
            let spec = specs[item.code]
            let name = spec?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !sensitive(item.code), !sensitive(name) else { return nil }
            let code = item.code.lowercased()
            let title = titles[code] ?? channelTitle(code) ?? (name.isEmpty ? item.code : name)
            let index = occurrences[item.code, default: 0]
            occurrences[item.code] = index + 1
            return SmartLifeReading(id: "\(item.code)#\(index)", title: title.isEmpty ? "Параметр" : title,
                                    value: display(item.value, code: code, spec: spec))
        }
    }

    private static let titles = [
        "temp_current": "Температура", "va_temperature": "Температура", "temperature": "Температура",
        "temp_current_f": "Температура", "temp_set": "Заданная температура", "temp_set_f": "Заданная температура",
        "temp_unit_convert": "Единицы температуры", "humidity_value": "Влажность", "va_humidity": "Влажность",
        "humidity_current": "Влажность", "humidity": "Влажность", "humidity_set": "Заданная влажность",
        "temp_alarm": "Сигнал температуры", "hum_alarm": "Сигнал влажности", "pressure_value": "Давление",
        "battery_percentage": "Заряд батареи", "residual_electricity": "Заряд батареи",
        "battery_state": "Уровень заряда", "battery_value": "Батарея", "va_battery": "Батарея",
        "battery_voltage": "Напряжение батареи", "charge_state": "Зарядка", "signal_strength": "Уровень сигнала",
        "switch": "Питание", "switch_led": "Свет", "switch_usb": "USB", "switch_state": "Выключатель",
        "cur_voltage": "Напряжение", "cur_current": "Ток", "cur_power": "Мощность",
        "add_ele": "Расход энергии", "total_forward_energy": "Потреблено энергии",
        "total_reverse_energy": "Отдано энергии", "power_factor": "Коэффициент мощности",
        "countdown": "Таймер", "work_mode": "Режим работы", "mode": "Режим", "work_state": "Состояние",
        "bright_value": "Яркость", "bright_value_v2": "Яркость", "temp_value_v2": "Цветовая температура",
        "colour_data_v2": "Цвет", "illuminance_value": "Освещённость", "fan_speed": "Скорость вентилятора",
        "percent_state": "Положение", "percent_control": "Заданное положение", "control": "Управление",
        "doorcontact_state": "Датчик открытия", "closed_opened": "Дверь", "door_opened": "Дверь",
        "lock_motor_state": "Замок", "lock_state": "Замок", "child_lock": "Защита от детей",
        "pir": "Движение", "pir_state": "Движение", "presence_state": "Присутствие",
        "watersensor_state": "Протечка", "smoke_sensor_state": "Дым", "gas_sensor_state": "Утечка газа",
        "co_state": "Угарный газ", "co_value": "Угарный газ", "co2_value": "Углекислый газ",
        "pm25_value": "PM2,5", "temper_alarm": "Вскрытие корпуса", "fault": "Код ошибки"
    ]

    private static func channelTitle(_ code: String) -> String? {
        guard let separator = code.lastIndex(of: "_") else { return nil }
        let suffix = code[code.index(after: separator)...]
        guard !suffix.isEmpty, suffix.allSatisfy(\.isNumber) else { return nil }
        let base = String(code[..<separator])
        if base == "switch" { return "Канал \(suffix)" }
        return titles[base].map { "\($0) \(suffix)" }
    }

    private static func display(_ value: SmartLifeValue, code: String = "", spec: SmartLifeSpecification? = nil) -> String {
        switch value {
        case .null: return "—"
        case .bool(let flag):
            switch code {
            case "doorcontact_state", "door_opened": return flag ? "Открыто" : "Закрыто"
            case "lock_motor_state": return flag ? "Отперт" : "Заперт"
            case "pir", "pir_state", "presence_state": return flag ? "Есть" : "Нет"
            case "switch", "switch_state", "child_lock": return flag ? "Вкл." : "Выкл."
            default:
                if code.hasPrefix("switch_") { return flag ? "Вкл." : "Выкл." }
                return flag ? "Да" : "Нет"
            }
        case .number(let raw): return number(raw, code: code, spec: spec)
        case .string(let text):
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return "—" }
            if trimmed.first == "{" || trimmed.first == "[",
               let json = try? JSONDecoder().decode(SmartLifeValue.self, from: Data(trimmed.utf8)) {
                return display(json)
            }
            if ["integer", "value", "number"].contains(spec?.type?.lowercased() ?? ""), let raw = Double(trimmed) {
                return number(raw, code: code, spec: spec)
            }
            if trimmed.contains("=") || trimmed.contains(":") {
                if sensitive(trimmed) || URLComponents(string: trimmed)?.password != nil { return "Скрыто" }
            }
            if titles[code] != nil || spec?.type?.lowercased() == "enum" {
                return states[trimmed.lowercased()] ?? trimmed
            }
            return trimmed
        case .array(let items):
            return items.isEmpty ? "[]" : items.map { display($0) }.joined(separator: ", ")
        case .object(let fields):
            let items = fields.keys.sorted().compactMap { key -> String? in
                guard !sensitive(key), let field = fields[key] else { return nil }
                return "\(key) = \(display(field))"
            }
            return items.isEmpty ? "{}" : items.joined(separator: ", ")
        }
    }

    private static let states = [
        "on": "Вкл.", "off": "Выкл.", "low": "Низкий", "middle": "Средний", "medium": "Средний",
        "high": "Высокий", "poweroff": "Разряжена", "normal": "Норма", "alarm": "Тревога",
        "loweralarm": "Ниже порога", "upperalarm": "Выше порога", "cancel": "Сброшено",
        "open": "Открыто", "closed": "Закрыто", "locked": "Заперт", "unlocked": "Отперт",
        "pir": "Есть", "presence": "Есть", "none": "Нет", "unknown": "Неизвестно",
        "auto": "Авто", "manual": "Ручной", "heat": "Обогрев", "cool": "Охлаждение",
        "eco": "Экономичный", "sleep": "Сон", "white": "Белый", "colour": "Цветной", "scene": "Сценарий",
        "celsius": "°C", "fahrenheit": "°F"
    ]

    private static let units = [
        "℃": "°C", "℉": "°F", "W": "Вт", "kW": "кВт", "Wh": "Вт·ч", "kWh": "кВт·ч",
        "A": "А", "mA": "мА", "V": "В", "mV": "мВ", "Hz": "Гц", "lux": "лк", "lx": "лк",
        "s": "с", "min": "мин", "h": "ч", "dBm": "дБм"
    ]

    private static func number(_ raw: Double, code: String, spec: SmartLifeSpecification?) -> String {
        guard raw.isFinite else { return "—" }
        let attributes = spec?.values.flatMap {
            try? JSONDecoder().decode([String: SmartLifeValue].self, from: Data($0.utf8))
        }
        let scale: Int?
        switch attributes?["scale"] {
        case .number(let n): scale = Int(exactly: n)
        case .string(let s): scale = Int(s)
        default: scale = nil
        }
        // A status code alone does not determine the scale. Never guess from magnitude.
        let validScale = scale.flatMap { (0...18).contains($0) ? $0 : nil }
        let scaled = raw / pow(10.0, Double(validScale ?? 0))
        var result = String(scaled == 0 ? 0 : scaled)
        if result.hasSuffix(".0") { result.removeLast(2) }
        result = result.replacingOccurrences(of: ".", with: ",").replacingOccurrences(of: "-", with: "−")
        var unit = ""
        if case .string(let label) = attributes?["unit"] { unit = label.trimmingCharacters(in: .whitespacesAndNewlines) }
        if unit.isEmpty {
            switch code {
            case "battery_percentage", "residual_electricity": unit = "%"
            case "va_humidity", "humidity_value", "humidity_current", "humidity_set":
                if validScale != nil { unit = "%" }
            case "va_temperature", "temp_current", "temp_set":
                if validScale != nil { unit = "°C" }
            case "temp_current_f", "temp_set_f":
                if validScale != nil { unit = "°F" }
            default: break
            }
        } else if (unit == "C" || unit == "F") && code.contains("temp") {
            unit = "°" + unit
        }
        return unit.isEmpty ? result : result + " " + (units[unit] ?? unit)
    }

    // Apply the same exclusion to custom data points and fields inside JSON payloads.
    private static func sensitive(_ name: String) -> Bool {
        let lower = name.lowercased()
        let parts = lower.split { !$0.isLetter && !$0.isNumber }
        if parts.contains("pin") || parts.contains("pwd") || parts.contains("passwd") ||
           parts.last == "key" || parts.contains("pass") { return true }
        let compact = parts.joined()
        return ["password", "passwd", "passcode", "pincode", "secret", "token", "credential", "wifipwd",
                "localkey", "accesskey", "apikey", "devicekey", "privatekey", "setkey", "remotenodpkey",
                "пароль", "пинкод", "密码"].contains { compact.contains($0) }
    }
}
