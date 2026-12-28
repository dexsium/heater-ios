import Foundation

struct SmartLifeEnergySnapshot {
    var days = [String: Double]()
    var months = [String: Double]()
    var tariff: Double?
    var issue: String?
    var loading = false
    var updated: Date?
    var ticket = UUID()
    var monthChecked = [String: Date]()
    var yearChecked = [String: Date]()
    var retryStatisticsAfter: Date?
    var estimates = [String: Double]()
    var coverage = [String: Int]()
    var serverDates = Set<String>()
    var serverIssue: String?
    var serverChecked: Date?
    var serverEnabled = false
    var background = false
    var serverLast: Date?
    var serverHasPower = false
    var counter: PlugCounter?

    // A calendar bucket has exactly one source. A published Tuya total,
    // including zero, replaces any estimate for the same period.
    func dayTotal(_ key: String) -> Double? { days[key] ?? estimates[key] }

    func estimateLabel(_ prefix: String) -> String? {
        if prefix.count == 6 && months[prefix] != nil { return nil }
        let matches = estimates.keys.filter { $0.hasPrefix(prefix) && days[$0] == nil }
        guard !matches.isEmpty else { return nil }
        let seconds = matches.reduce(0) { $0 + (coverage[$1] ?? 0) }
        let span: String
        if seconds < 60 { span = "\(seconds) с" }
        else if seconds < 3600 { span = "\(seconds / 60) мин" }
        else { span = "\(seconds / 3600) ч \(seconds / 60 % 60) мин" }
        let origin = matches.allSatisfy { serverDates.contains($0) } ? "сервер" :
            matches.allSatisfy { !serverDates.contains($0) } ? "iPhone" : "сервер и iPhone"
        return "Оценка по мощности за \(span) · \(origin)"
    }

    func priceText(day: String, watts: Double?) -> String {
        guard let tariff else { return "Задать тариф" }
        if let total = dayTotal(day) {
            return (days[day] == nil ? "≈ " : "") + Self.rubles(total * tariff)
        }
        // While waiting for two distinct samples a rate is meaningful,
        // pretending to have already metered an entire day would not be.
        if let watts { return Self.rubles(watts * tariff / 1000) + "/ч" }
        return Self.format(tariff, max: 4) + " ₽/кВт·ч"
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    static func key(_ date: Date, period: SmartLifeEnergyPeriod) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let yearMonth = String(format: "%04d%02d", c.year ?? 0, c.month ?? 0)
        return period == .day ? yearMonth + String(format: "%02d", c.day ?? 0) : yearMonth
    }

    func monthTotal(_ month: Date, today: Date) -> Double? {
        let key = Self.key(month, period: .month)
        let current = Self.key(today, period: .month)
        guard key <= current else { return nil }
        if let total = months[key] { return total }
        let cal = Self.calendar
        guard let count = cal.range(of: .day, in: .month, for: month)?.count else { return nil }
        let last = key == current ? cal.component(.day, from: today) : count
        var sum = 0.0
        var partial = false
        var estimated = false
        for day in 1...last {
            let date = key + String(format: "%02d", day)
            guard let value = dayTotal(date) else { partial = true; continue }
            if days[date] == nil { estimated = true }
            sum += value
        }
        // A partial archive is always presented with the recorded duration.
        return partial && !estimated ? nil : sum
    }

    static func parseTariff(_ text: String) -> Double? {
        let s = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        let pieces = s.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(pieces.count), pieces[0].count <= 6,
              pieces.count == 1 || pieces[1].count <= 4,
              pieces.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let value = Double(s), value.isFinite else { return nil }
        return value
    }

    static func format(_ value: Double, min: Int = 0, max: Int = 3) -> String {
        value.formatted(.number.locale(Locale(identifier: "ru_RU")).precision(.fractionLength(min...max)))
    }

    static func kWh(_ value: Double) -> String { format(value) + " кВт·ч" }
    static func rubles(_ amount: Double) -> String { format(amount, min: 2, max: 2) + " ₽" }
}

struct SmartLifePlugState {
    var values: [SmartLifeStatus] = []
    var schema = SmartLifePlugSchema(status: [], functions: [])
    var received: Date?
    var loading = false
    var saving = false
    var issue: String?
    var commandIssue: String?
    var ticket = UUID()

    func value(_ code: String) -> SmartLifeValue? { values.first { $0.code == code }?.value }
    func flag(_ code: String) -> Bool? {
        if case .bool(let state) = value(code) { return state }
        return nil
    }
    func option(_ code: String) -> String? {
        if case .string(let text) = value(code) { return text }
        return nil
    }

    // Only the primary gang of a socket. Never guess a channel from the order of the DPs.
    var relayCode: String? { ["switch_1", "switch"].first { flag($0) != nil } }
    var relay: Bool? { relayCode.flatMap(flag) }
    var timerCode: String? {
        guard let relayCode else { return nil }
        let candidates = relayCode == "switch_1" ? ["countdown_1", "countdown"] : ["countdown", "countdown_1"]
        return candidates.first { seconds($0) != nil }
    }
    func seconds(_ code: String) -> Int? {
        guard case .number(let raw) = value(code), raw >= 0 else { return nil }
        return Int(exactly: raw)
    }

    var readings: [SmartLifeReading] { SmartLifeReadings.rows(status: values, specifications: schema.status) }

    func reading(_ code: String) -> String {
        readings.first { $0.id == "\(code)#0" }?.value ?? "—"
    }

    // Use the device's declared scale, never infer a decimal point from the magnitude.
    func meter(_ code: String) -> String {
        guard let field = schema.status.first(where: { $0.code == code }), let json = field.values,
              let meta = try? JSONDecoder().decode([String: SmartLifeValue].self, from: Data(json.utf8))
        else { return "—" }
        let scale: Int?
        switch meta["scale"] {
        case .number(let n): scale = Int(exactly: n)
        case .string(let s): scale = Int(s)
        default: scale = nil
        }
        let raw: Double?
        switch value(code) {
        case .number(let x): raw = x
        case .string(let s): raw = Double(s)
        default: raw = nil
        }
        guard let scale, (0...12).contains(scale), let raw, raw.isFinite else { return "—" }
        let scaled = raw / pow(10, Double(scale))
        var unit = ""
        if case .string(let s) = meta["unit"] { unit = s.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) }
        let format = SmartLifeEnergySnapshot.format
        switch (code, unit) {
        case ("cur_power", "w"), ("cur_power", "вт"), ("cur_power", "瓦"), ("cur_power", "ватт"):
            return format(scaled, 1, 3) + " Вт"
        case ("cur_voltage", "v"), ("cur_voltage", "в"), ("cur_voltage", "伏"):
            return format(scaled, 1, 3) + " В"
        case ("cur_current", "ma"), ("cur_current", "ма"), ("cur_current", "毫安"):
            return format(scaled / 1000, 3, 5) + " А"
        case ("cur_current", "a"), ("cur_current", "а"), ("cur_current", "安"):
            return format(scaled, 3, 5) + " А"
        case ("add_ele", "wh"), ("add_ele", "w·h"):
            return SmartLifeEnergySnapshot.kWh(scaled / 1000)
        case ("add_ele", "kwh"), ("add_ele", "kw·h"), ("add_ele", "квт·ч"), ("add_ele", "千瓦时"):
            return SmartLifeEnergySnapshot.kWh(scaled)
        case ("add_ele", "") where scale == 3: return SmartLifeEnergySnapshot.kWh(scaled)
        case ("cur_power", "") where scale == 1: return format(scaled, 1, 3) + " Вт"
        case ("cur_voltage", "") where scale == 1: return format(scaled, 1, 3) + " В"
        case ("cur_current", "") where scale == 0: return format(scaled / 1000, 3, 5) + " А"
        default: return unit.isEmpty ? "—" : reading(code)
        }
    }

    func command(for code: String, value: SmartLifeValue) -> SmartLifePlugCommand? {
        let command = SmartLifePlugCommand(code: code, value: value)
        return schema.allows(command) ? command : nil
    }

    var toggle: SmartLifePlugCommand? {
        guard let code = relayCode, let relay else { return nil }
        return command(for: code, value: .bool(!relay))
    }

    static func duration(_ seconds: Int) -> String {
        if seconds == 0 { return "Не активен" }
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}
