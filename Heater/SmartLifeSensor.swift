import Foundation

extension SmartLifeDevice {
    var isClimateSensor: Bool {
        ["wsdcg", "wsdcgq"].contains(category.lowercased())
    }
}

private enum SensorFields {
    static let temperatures = ["va_temperature", "temp_current", "temperature", "temp_current_f"]
    static let humidities = ["va_humidity", "humidity_value", "humidity_current", "humidity"]
    static let batteries = ["battery_percentage", "residual_electricity", "battery_value", "va_battery"]
    static let measurements = Set(temperatures + humidities + batteries + ["battery_state", "battery_low"])

    static func number(_ value: SmartLifeValue?) -> Double? {
        switch value {
        case .number(let raw): return raw.isFinite ? raw : nil
        case .string(let text):
            guard text.range(of: #"^-?[0-9]{1,10}(?:\.[0-9]{1,6})?$"#, options: .regularExpression) != nil,
                  let raw = Double(text), raw.isFinite else { return nil }
            return raw
        default: return nil
        }
    }

    static func integer(_ value: SmartLifeValue?) -> Int? {
        switch value {
        case .number(let raw): return Int(exactly: raw)
        case .string(let text):
            let digits = text.dropFirst(text.hasPrefix("-") ? 1 : 0)
            guard (1...10).contains(digits.utf8.count), digits.utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
            return Int(text)
        default: return nil
        }
    }

    static func metadata(_ spec: SmartLifeSpecification) -> [String: SmartLifeValue]? {
        guard let values = spec.values else { return nil }
        return try? JSONDecoder().decode([String: SmartLifeValue].self, from: Data(values.utf8))
    }

    static func unit(_ field: SmartLifeValue?) -> String? {
        guard let field else { return "" }
        guard case .string(let text) = field else { return nil }
        switch text.lowercased().filter({ !$0.isWhitespace }) {
        case "": return ""
        case "c", "°c", "℃", "с", "°с", "celsius", "摄氏度": return "°C"
        case "f", "°f", "℉", "fahrenheit", "华氏度": return "°F"
        case "%", "%rh", "rh%", "％": return "%"
        case "s", "sec", "seconds", "с.", "сек", "сек.", "秒": return "с"
        case "min", "minutes", "мин", "мин.", "分钟", "分": return "мин"
        case "h", "hours", "ч", "小时": return "ч"
        default: return nil
        }
    }

    static func format(_ value: Double, scale: Int) -> String {
        value.formatted(.number.locale(Locale(identifier: "ru_RU")).grouping(.never)
            .precision(.fractionLength(0...scale)))
    }

    // Recognised settings only. A matching name on a custom status is not a write capability.
    static let switches = [
        "switch": "Питание датчика", "alarm_switch": "Оповещения",
        "temp_alarm_switch": "Оповещения о температуре", "hum_alarm_switch": "Оповещения о влажности",
        "humidity_alarm_switch": "Оповещения о влажности", "backlight": "Подсветка",
        "switch_backlight": "Подсветка", "key_tone": "Звук кнопок"
    ]
    static let numbers: [String: (title: String, unit: String)] = [
        "maxtemp_set": ("Верхний порог температуры", "°C"), "minitemp_set": ("Нижний порог температуры", "°C"),
        "maxhum_set": ("Верхний порог влажности", "%"), "minihum_set": ("Нижний порог влажности", "%"),
        "temp_max": ("Верхний порог температуры", "°C"), "temp_min": ("Нижний порог температуры", "°C"),
        "humidity_max": ("Верхний порог влажности", "%"), "humidity_min": ("Нижний порог влажности", "%"),
        "temp_set": ("Заданная температура", "°C"), "humidity_set": ("Заданная влажность", "%"),
        "temp_correction": ("Поправка температуры", "°C"), "temp_calibration": ("Поправка температуры", "°C"),
        "humidity_correction": ("Поправка влажности", "%"), "hum_correction": ("Поправка влажности", "%"),
        "humidity_calibration": ("Поправка влажности", "%"), "hum_calibration": ("Поправка влажности", "%"),
        "temp_sensitivity": ("Чувствительность к температуре", "°C"),
        "hum_sensitivity": ("Чувствительность к влажности", "%"),
        "humidity_sensitivity": ("Чувствительность к влажности", "%"),
        "sampling_temperature": ("Интервал измерения температуры", "с"),
        "temp_sampling": ("Интервал измерения температуры", "с"),
        "sampling_humidity": ("Интервал измерения влажности", "с"),
        "humidity_sampling": ("Интервал измерения влажности", "с"),
        "temp_periodic_report": ("Интервал передачи температуры", "мин"),
        "hum_periodic_report": ("Интервал передачи влажности", "мин")
    ]

    static func options(_ spec: SmartLifeSpecification) -> [SmartLifeSensorOption] {
        let type = spec.type?.lowercased()
        if switches[spec.code] != nil, type == "boolean" || type == "bool" {
            return [.init(title: "Вкл.", value: .bool(true)), .init(title: "Выкл.", value: .bool(false))]
        }
        guard spec.code == "temp_unit_convert", type == "enum",
              case .array(let choices) = metadata(spec)?["range"] else { return [] }
        var result: [SmartLifeSensorOption] = []
        for choice in choices {
            guard let unit = SensorFields.unit(choice), unit == "°C" || unit == "°F",
                  !result.contains(where: { $0.title == unit }) else { continue }
            result.append(.init(title: unit, value: choice))
        }
        return result
    }
}

struct SmartLifeSensorOption: Identifiable, Equatable, Sendable {
    var id: String { title }
    let title: String
    let value: SmartLifeValue
}

// Keep limits and the step in Tuya's integer units. Convert only at the UI boundary.
struct SmartLifeSensorRange: Equatable, Sendable {
    let unit: String
    let input: String
    let hint: String
    private let lower, upper, step, scale: Int

    fileprivate init?(_ spec: SmartLifeSpecification, current: SmartLifeValue) {
        guard let definition = SensorFields.numbers[spec.code],
              ["integer", "value"].contains(spec.type?.lowercased() ?? ""),
              let fields = SensorFields.metadata(spec),
              let low = SensorFields.integer(fields["min"]), let high = SensorFields.integer(fields["max"]),
              let increment = SensorFields.integer(fields["step"]), let digits = SensorFields.integer(fields["scale"]),
              low >= Int(Int32.min), high <= Int(Int32.max), low < high, (1...(high - low)).contains(increment),
              (0...6).contains(digits), let raw = SensorFields.integer(current), (low...high).contains(raw),
              let reported = SensorFields.unit(fields["unit"]) else { return nil }
        let expected = definition.unit
        let unit = reported.isEmpty ? expected : reported
        let times = ["с", "мин", "ч"]
        guard unit == expected || (expected == "°C" && unit == "°F") ||
            (times.contains(expected) && times.contains(unit)) else { return nil }
        let factor = pow(10.0, Double(digits))
        func display(_ raw: Int) -> String { SensorFields.format(Double(raw) / factor, scale: digits) }
        self.unit = unit
        lower = low
        upper = high
        step = increment
        scale = digits
        input = display(raw)
        hint = "От \(display(low)) до \(display(high)) \(unit), шаг \(display(increment)) \(unit)"
    }

    fileprivate func contains(_ raw: Int) -> Bool {
        (lower...upper).contains(raw) && (raw - lower).isMultiple(of: step)
    }

    func value(_ input: String) -> SmartLifeValue? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "−", with: "-").replacingOccurrences(of: ",", with: ".")
        let magnitude = text.dropFirst(text.hasPrefix("-") ? 1 : 0)
        let parts = magnitude.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count),
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        let fraction = parts.count == 2 ? String(parts[1]) : ""
        guard fraction.count <= scale else { return nil }
        let digits = String(parts[0]) + fraction + String(repeating: "0", count: scale - fraction.count)
        guard let raw = Int((text.hasPrefix("-") ? "-" : "") + digits), contains(raw) else { return nil }
        return .number(Double(raw))
    }
}

struct SmartLifeSensorSetting: Identifiable, Equatable, Sendable {
    var id: String { code }
    let code: String
    let title: String
    let text: String
    let current: SmartLifeValue
    let options: [SmartLifeSensorOption]
    let numeric: SmartLifeSensorRange?
    var editable: Bool { !options.isEmpty || numeric != nil }
}

extension SmartLifePlugSchema {
    fileprivate func sensorFunction(_ code: String) -> SmartLifeSpecification? {
        let matches = functions.filter { $0.code == code }
        return matches.count == 1 ? matches.first : nil
    }

    func allowsSensor(_ command: SmartLifePlugCommand) -> Bool {
        guard let spec = sensorFunction(command.code) else { return false }
        if case .number(let raw) = command.value, let integer = Int(exactly: raw),
           let range = SmartLifeSensorRange(spec, current: command.value) {
            return range.contains(integer)
        }
        return SensorFields.options(spec).contains { $0.value == command.value }
    }
}

struct SmartLifeSensorState {
    var values: [SmartLifeStatus] = []
    var schema = SmartLifePlugSchema(status: [], functions: [])
    var received: Date?
    var loading = false
    var saving = false
    var issue: String?
    var commandIssue: String?
    var ticket = UUID()

    func value(_ code: String) -> SmartLifeValue? {
        let matches = values.filter { $0.code == code }
        return matches.count == 1 ? matches.first?.value : nil
    }

    // Keep conversion in sync with the Tuya archive reader. Never infer a scale from the magnitude.
    private func measurement(_ codes: [String]) -> Double? {
        for code in codes {
            let specs = schema.status.filter { $0.code == code }
            guard specs.count == 1, let spec = specs.first,
                  ["integer", "number", "value"].contains(spec.type?.lowercased() ?? "integer"),
                  let fields = SensorFields.metadata(spec),
                  let scale = SensorFields.integer(fields["scale"]), (0...6).contains(scale),
                  let unit = SensorFields.unit(fields["unit"]), let raw = SensorFields.number(value(code)) else { continue }
            var result = raw / pow(10.0, Double(scale))
            if SensorFields.temperatures.contains(code) {
                guard ["", "°C", "°F"].contains(unit) else { continue }
                if unit == "°F" || (unit.isEmpty && code == "temp_current_f") { result = (result - 32) * 5 / 9 }
                guard (-100...150).contains(result) else { continue }
            } else {
                let needsPercent = code == "battery_value" || code == "va_battery"
                guard unit == "%" || (unit.isEmpty && !needsPercent), (0...100).contains(result) else { continue }
            }
            return (result * 1_000_000).rounded(.toNearestOrEven) / 1_000_000
        }
        return nil
    }

    var temperature: Double? { measurement(SensorFields.temperatures) }
    var humidity: Double? { measurement(SensorFields.humidities) }
    var battery: Double? { measurement(SensorFields.batteries) }
    var batteryText: String {
        if let battery { return SensorFields.format(battery, scale: 1) + " %" }
        if value("battery_low") == .bool(true) { return "Низкий" }
        guard case .string(let level) = value("battery_state") else { return "Нет данных" }
        switch level.lowercased() {
        case "low", "低": return "Низкий"
        case "medium", "middle", "中": return "Средний"
        case "high", "高": return "Высокий"
        case "normal", "正常": return "Нормальный"
        case "poweroff": return "Батарея разряжена"
        default: return "Нет данных"
        }
    }

    var settings: [SmartLifeSensorSetting] {
        // Reuse the same exclusions for credentials and private fields as the generic device page.
        let rows = SmartLifeReadings.rows(status: values, specifications: schema.status)
        return rows.enumerated().compactMap { index, row -> SmartLifeSensorSetting? in
            let code = String(row.id.dropLast(2))
            guard row.id.hasSuffix("#0"), !SensorFields.measurements.contains(code),
                  let current = value(code) else { return nil }
            switch current {
            case .array, .object: return nil
            case .string(let text):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.hasPrefix("[") || trimmed.hasPrefix("{") { return nil }
            default: break
            }
            let duplicates = schema.status.filter { $0.code == code }.count > 1
            let spec = duplicates ? nil : schema.sensorFunction(code)
            var options = spec.map(SensorFields.options) ?? []
            if !options.contains(where: { $0.value == current }) || options.count < 2 { options = [] }
            let numeric = spec.flatMap { SmartLifeSensorRange($0, current: current) }
            let fallback = Self.localized(row.title) ? row.title : "Параметр \(index + 1)"
            let title = SensorFields.switches[code] ?? SensorFields.numbers[code]?.title ?? fallback
            let text: String
            if let numeric {
                text = numeric.input + " " + numeric.unit
            } else if let choice = options.first(where: { $0.value == current }) {
                text = choice.title
            } else if code == "temp_unit_convert", let unit = SensorFields.unit(current), ["°C", "°F"].contains(unit) {
                text = unit
            } else if Self.localized(row.value) {
                text = row.value
            } else {
                text = "Неизвестное значение"
            }
            return SmartLifeSensorSetting(code: code, title: title, text: text,
                                          current: current, options: options, numeric: numeric)
        }
    }

    private static func localized(_ text: String) -> Bool {
        let words = text.replacingOccurrences(of: "°C", with: "").replacingOccurrences(of: "°F", with: "")
        return words.unicodeScalars.allSatisfy {
            !CharacterSet.letters.contains($0) || (0x0400...0x04FF).contains($0.value)
        }
    }

    static func confirms(_ command: SmartLifePlugCommand, in values: [SmartLifeStatus]) -> Bool {
        let readings = values.filter { $0.code == command.code }
        guard readings.count == 1, let actual = readings.first?.value else { return false }
        if case .number(let expected) = command.value {
            return SensorFields.number(actual) == expected
        }
        return actual == command.value
    }

    func command(for code: String, value: SmartLifeValue) -> SmartLifePlugCommand? {
        let proposed = SmartLifePlugCommand(code: code, value: value)
        guard let item = settings.first(where: { $0.code == code }), item.editable,
              item.current != value, schema.allowsSensor(proposed) else { return nil }
        if case .number(let raw) = value, let previous = SensorFields.number(item.current), previous == raw {
            return nil
        }
        return proposed
    }
}
