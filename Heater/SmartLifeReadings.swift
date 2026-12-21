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
        return status.enumerated().compactMap { offset, item in
            let spec = specs[item.code]
            let name = spec?.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !sensitive(item.code), !sensitive(name) else { return nil }
            let code = field(item.code, name: name)
            let title = label(code, name: name, index: offset)
            let index = occurrences[item.code, default: 0]
            occurrences[item.code] = index + 1
            return SmartLifeReading(id: "\(item.code)#\(index)", title: title,
                                    value: display(item.value, code: code, spec: spec))
        }
    }

    // Some manufacturers expose their own codes but keep the standard Tuya labels.
    private static let aliases = [
        "电压校准系数": "voltage_coe", "电流校准系数": "electric_coe",
        "功率校准系数": "power_coe", "电量校准系数": "electricity_coe",
        "电压校正系数": "voltage_coe", "电流校正系数": "electric_coe",
        "功率校正系数": "power_coe", "电量校正系数": "electricity_coe",
        "上电状态": "relay_status", "上电状态设置": "relay_status", "断电记忆": "relay_status",
        "过充保护": "overcharge_switch", "过充保护开关": "overcharge_switch",
        "指示灯状态设置": "light_mode", "指示灯模式": "light_mode", "童锁开关": "child_lock",
        "循环定时": "cycle_time", "随机定时": "random_time", "点动开关": "switch_inching",
        "电压": "cur_voltage", "电流": "cur_current", "功率": "cur_power", "增加电量": "add_ele",
        "当前电压": "cur_voltage", "当前电流": "cur_current", "当前功率": "cur_power",
        "开关": "switch", "倒计时": "countdown", "故障": "fault", "状态": "status", "数值": "value",
        "温度": "temperature", "湿度": "humidity", "电池电量": "battery_percentage",
        "当前温度": "temp_current", "设置温度": "temp_set", "目标温度": "temp_set",
        "工作模式": "work_mode", "模式": "mode", "亮度": "bright_value",
        "voltage calibration coefficient": "voltage_coe", "current calibration coefficient": "electric_coe",
        "power calibration coefficient": "power_coe", "energy calibration coefficient": "electricity_coe",
        "current_coe": "electric_coe", "energy_coe": "electricity_coe", "inching_switch": "switch_inching",
        "power on status": "relay_status", "indicator mode": "light_mode", "inching switch": "switch_inching",
        "cycle timing": "cycle_time", "random timing": "random_time", "overcharge protection": "overcharge_switch"
    ]

    private static func field(_ raw: String, name: String = "") -> String {
        let code = raw.lowercased()
        if titles[code] != nil || channelTitle(code) != nil { return code }
        if let match = aliases[code] { return match }
        let label = name.lowercased()
        if let match = aliases[label] { return match }
        return titles[label] == nil ? code : label
    }

    private static func label(_ code: String, name: String, index: Int) -> String {
        if let label = titles[code] ?? channelTitle(code) { return label }
        if SmartLifeRussian.hasRussian(name) && !SmartLifeRussian.hasHan(name) { return name }
        if SmartLifeRussian.hasRussian(code) && !SmartLifeRussian.hasHan(code) { return code }
        return "Параметр \(index + 1)"
    }

    private static let titles = [
        "voltage_coe": "Коэффициент калибровки напряжения", "electric_coe": "Коэффициент калибровки тока",
        "power_coe": "Коэффициент калибровки мощности", "electricity_coe": "Коэффициент калибровки энергии",
        "relay_status": "После восстановления питания", "overcharge_switch": "Защита от перезаряда",
        "light_mode": "Режим индикатора", "cycle_time": "Циклический таймер",
        "random_time": "Случайный таймер", "switch_inching": "Автоотключение после включения",
        "switch_backlight": "Подсветка", "test_bit": "Тестовый параметр",
        "status": "Состояние", "value": "Значение", "number": "Число", "custom_mode": "Пользовательский режим",
        "key_tone": "Звук кнопок", "payload": "Данные", "channels": "Каналы", "stream": "Поток",
        "temp_correction": "Поправка температуры", "humidity_correction": "Поправка влажности",
        "temp_min": "Минимальная температура", "temp_max": "Максимальная температура",
        "humidity_min": "Минимальная влажность", "humidity_max": "Максимальная влажность",
        "alarm_switch": "Оповещения", "battery_low": "Низкий заряд батареи", "backlight": "Подсветка",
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

    // Strings are scoped to the property. "none" and "on" have a different
    // meaning for an indicator than for a motion detector or a power relay.
    private static func mode(_ text: String, code: String) -> String? {
        let option = text.lowercased()
        let property: String
        if let separator = code.lastIndex(of: "_"), channelTitle(code) != nil {
            property = String(code[..<separator])
        } else {
            property = code
        }
        switch property {
        case "relay_status":
            switch option {
            case "last", "memory", "记忆", "恢复上次状态": return "Восстановить прежнее состояние"
            case "power_on", "on", "开启": return "Включить"
            case "power_off", "off", "关闭": return "Оставить выключенной"
            default: return nil
            }
        case "light_mode":
            switch option {
            case "relay", "跟随开关": return "Горит при включённом реле"
            case "pos", "position": return "Горит при выключенном реле"
            case "none", "off": return "Всегда выключен"
            case "on": return "Всегда включён"
            default: return nil
            }
        case "switch_inching", "cycle_time", "random_time":
            if option == "on" || option == "off" { return states[option] }
            return timer(text, code: property)
        default: return nil
        }
    }

    // Tuya socket timers are Base64-encoded records. Bit 0 enables the timer,
    // not the socket itself. Never infer the relay state from this setting.
    private static func timer(_ text: String, code: String) -> String {
        let size = code == "switch_inching" ? 3 : code == "cycle_time" ? 10 : 6
        guard text.utf8.count <= 512, let bytes = Data(base64Encoded: text),
              !bytes.isEmpty, bytes.count.isMultiple(of: size),
              bytes.base64EncodedString() == text else { return "Неизвестный формат таймера" }
        var values = [String]()
        for offset in stride(from: 0, to: bytes.count, by: size) {
            let enabled = bytes[offset] & 1 == 1
            if !enabled {
                values.append("Выкл.")
            } else if code == "switch_inching" {
                let seconds = Int(bytes[offset + 1]) * 256 + Int(bytes[offset + 2])
                guard seconds > 0 else { return "Неизвестный формат таймера" }
                let duration = [(seconds / 3600, "ч"), (seconds / 60 % 60, "мин"), (seconds % 60, "с")]
                    .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }.joined(separator: " ")
                values.append("Через \(duration)")
            } else {
                values.append("Вкл.")
            }
        }
        if values.count == 1 { return values[0] }
        return values.enumerated().map { "Запись \($0.offset + 1) — \($0.element)" }.joined(separator: "\n")
    }

    private static func display(_ value: SmartLifeValue, code: String = "", spec: SmartLifeSpecification? = nil) -> String {
        switch value {
        case .null: return "—"
        case .bool(let flag):
            switch code {
            case "doorcontact_state", "door_opened": return flag ? "Открыто" : "Закрыто"
            case "lock_motor_state": return flag ? "Отперт" : "Заперт"
            case "pir", "pir_state", "presence_state": return flag ? "Есть" : "Нет"
            case "switch", "switch_state", "child_lock", "overcharge_switch", "cycle_time", "random_time": return flag ? "Вкл." : "Выкл."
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
            if SmartLifeRussian.hasHan(trimmed) && sensitive(trimmed) { return "Скрыто" }
            if ["integer", "value", "number"].contains(spec?.type?.lowercased() ?? ""), let raw = Double(trimmed) {
                return number(raw, code: code, spec: spec)
            }
            if trimmed.contains("=") || trimmed.contains(":") {
                if sensitive(trimmed) || URLComponents(string: trimmed)?.password != nil { return "Скрыто" }
            }
            if let localized = mode(trimmed, code: code) ?? states[trimmed.lowercased()] { return localized }
            if SmartLifeRussian.hasHan(trimmed) { return "Значение без перевода" }
            if spec?.type?.lowercased() == "enum", !SmartLifeRussian.hasRussian(trimmed),
               trimmed.contains(where: { $0.isLetter }) { return "Неизвестный режим" }
            return trimmed
        case .array(let items):
            return items.isEmpty ? "—" : items.map { display($0) }.joined(separator: ", ")
        case .object(let fields):
            let items = fields.keys.sorted().enumerated().compactMap { offset, key -> String? in
                guard !sensitive(key), let nested = fields[key] else { return nil }
                let code = field(key)
                let title = label(code, name: key, index: offset)
                return "\(title) — \(display(nested, code: code))"
            }
            return items.isEmpty ? "—" : items.joined(separator: ", ")
        }
    }

    private static let states = [
        "ready": "Готово", "true": "Да", "false": "Нет", "enabled": "Вкл.", "disabled": "Выкл.",
        "normal_state": "Норма", "standby": "Ожидание", "running": "Работает", "idle": "Ожидание",
        "heating": "Обогрев", "cooling": "Охлаждение", "stop": "Остановлено", "stopped": "Остановлено",
        "online": "В сети", "offline": "Не в сети", "error": "Ошибка", "fault": "Неисправность",
        "power_on": "Вкл.", "power_off": "Выкл.", "yes": "Да", "no": "Нет",
        "开": "Вкл.", "开启": "Вкл.", "关": "Выкл.", "关闭": "Выкл.", "是": "Да", "否": "Нет",
        "正常": "Норма", "报警": "Тревога", "故障": "Неисправность", "低": "Низкий", "中": "Средний",
        "高": "Высокий", "自动": "Авто", "手动": "Ручной", "待机": "Ожидание", "工作中": "Работает",
        "在线": "В сети", "离线": "Не в сети", "摄氏度": "°C", "华氏度": "°F",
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
        "伏": "В", "伏特": "В", "毫伏": "мВ", "安": "А", "安培": "А", "毫安": "мА", "赫兹": "Гц",
        "瓦": "Вт", "瓦特": "Вт", "千瓦": "кВт", "千瓦时": "кВт·ч", "瓦时": "Вт·ч",
        "摄氏度": "°C", "华氏度": "°F", "秒": "с", "分钟": "мин", "分": "мин", "小时": "ч",
        "kW·h": "кВт·ч", "kwh": "кВт·ч", "KWh": "кВт·ч", "KW.h": "кВт·ч", "W·h": "Вт·ч",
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
            case "add_ele" where validScale == 3: unit = "кВт·ч"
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
        guard !unit.isEmpty else { return result }
        if let translated = units[unit] { return result + " " + translated }
        return SmartLifeRussian.hasHan(unit) ? result + " (единица неизвестна)" : result + " " + unit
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
                "пароль", "пинкод", "密码", "密碼", "密钥", "密鑰", "口令", "令牌"].contains { compact.contains($0) }
    }
}
