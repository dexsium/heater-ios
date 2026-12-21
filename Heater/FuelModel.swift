import Foundation

/// Volumes and rates use ml and ml/hour on the wire. Money is in kopecks.
struct FuelUsage: Decodable {
    let seconds, known, ml, pricedMl, kopecks, autoSeconds: Double
    let gaps: Int

    var missing: Double { max(0, seconds - known) }
    var partial: Bool { gaps > 0 || missing > 0.000001 }
    var average: Double? { known > 0 ? ml * 3600 / known : nil }
    var partialPrice: Bool { ml - pricedMl > 0.000001 }
}

struct FuelReport: Decodable {
    let revision: Int
    let rates: [String: Int]
    let price, capacity, threshold: Int?
    let balance, started, since: Double?
    let low, uncertain, autoUsed, active: Bool
    let current: String?
    let currentRateMlPerHour: Int?
    let periods, details: [String: FuelUsage]
    // Already deducted from balance by the server. Absent on older releases.
    var recoveredMl: Double? = nil
    var missingRates: [String]? = nil

    var recoveryNote: String? {
        guard let recoveredMl, recoveredMl.isFinite, recoveredMl > 0 else { return nil }
        let amount = recoveredMl < 0.5 ? "меньше 1 мл" : "примерно " + FuelNumbers.volumePair(recoveredMl).milliliters
        return "В расчёт включено " + amount + " по восстановленным интервалам H1–H6 с момента ручной установки остатка."
    }

    var uncertaintyNote: String? {
        guard uncertain else { return nil }
        let missing = Set(missingRates ?? [])
        let names = Self.phases.filter { missing.contains($0) && rates[$0] == nil }
            .map { "«" + Self.title($0) + "»" }
        var text = "Часть расхода неизвестна. Остаток может быть завышен."
        if !names.isEmpty {
            text += " В разделе «Калибровка» укажите расход для " + names.joined(separator: ", ") + "."
            text += " Калибровка повлияет только на будущие расчёты."
        }
        return text + " Сверьте остаток в разделе «Бак и цена»."
    }

    static let levels = (1...6).map { "H\($0)" }
    static let phases = levels + ["START", "AUTO"]
    static func title(_ key: String) -> String {
        switch key {
        case "START": return "Запуск и прогрев"
        case "AUTO": return "Штатный AUTO"
        case "UNKNOWN": return "Мощность неизвестна"
        case "OFF": return "Без нагрева"
        default: return key
        }
    }

    var currentRate: Int? {
        guard let current else { return nil }
        if current == "H1", let currentRateMlPerHour, currentRateMlPerHour > 0 {
            return currentRateMlPerHour
        }
        return current == "OFF" ? 0 : rates[current]
    }

    var hoursLeft: Double? {
        guard !uncertain, let balance, let current, current != "START",
              let rate = currentRate, rate > 0 else { return nil }
        return balance / Double(rate)
    }

    static func calendarQuery(now: Date = .now, zone: TimeZone = .current) -> [URLQueryItem] {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        cal.firstWeekday = 2
        let units: [(String, Calendar.Component)] = [("day", .day), ("week", .weekOfYear), ("month", .month)]
        return units.compactMap { key, unit in
            guard let start = cal.dateInterval(of: unit, for: now)?.start else { return nil }
            return URLQueryItem(name: key, value: String(Int(start.timeIntervalSince1970)))
        }
    }
}

struct FuelChange: Encodable {
    let revision: Int
    let action: String
    var rates: [String: Int]? = nil
    var capacity: Int? = nil
    var balance: Int? = nil
    var threshold: Int? = nil
    var price: Int? = nil
    var amount: Int? = nil
}

enum FuelNumbers {
    /// Accept a single decimal separator and refuse silently rounded calibration input.
    static func parse(_ text: String, decimals: Int = 3, range: ClosedRange<Int>) -> Int? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
        let parts = cleaned.components(separatedBy: ".")
        guard cleaned.count <= 16, parts.count <= 2,
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return nil }
        let fraction = parts.count == 2 ? parts[1] : ""
        guard fraction.count <= decimals,
              let value = Int(parts[0] + fraction + String(repeating: "0", count: decimals - fraction.count)),
              range.contains(value) else { return nil }
        return value
    }

    static func format(_ value: Double, digits: Int = 3) -> String {
        String(format: "%.*f", locale: Locale(identifier: "en_US_POSIX"), digits, value)
            .replacingOccurrences(of: ".", with: ",")
    }

    static func liters(_ ml: Double) -> String {
        if ml > 0 && ml < 0.5 { return "< 0,001 л" }
        return format(ml / 1000) + " л"
    }

    /// Both labels use the same rounded millilitre. Keep the original
    /// server value for calculations, refills and calibration.
    static func volumePair(_ ml: Double, perHour: Bool = false) -> (liters: String, milliliters: String) {
        guard ml.isFinite, ml >= 0 else { return ("—", "") }
        let suffix = perHour ? "/ч" : ""
        if ml > 0 && ml < 0.5 {
            return ("< 0,001 л" + suffix, "< 1 мл" + suffix)
        }
        let rounded = ml == 0 ? 0.0 : ml.rounded()
        return (liters(rounded) + suffix, format(rounded, digits: 0) + " мл" + suffix)
    }

    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds)
        if total < 60 { return total == 0 && seconds > 0 ? "< 1 с" : "\(total) с" }
        if total < 3600 { return "\(total / 60) мин \(total % 60) с" }
        return "\(total / 3600) ч \(total % 3600 / 60) мин"
    }

    static func measuredRate(ml: String, minutes: String) -> Int? {
        guard let volume = parse(ml, range: 1...1_000_000_000),
              let time = parse(minutes, range: 1...100_000_000) else { return nil }
        let result = Int((Double(volume) * 60 / Double(time)).rounded())
        return (1...10000).contains(result) ? result : nil
    }
}

enum FuelEdit: String, Identifiable {
    case rates = "Калибровка расхода"
    case tank = "Бак и цена"
    case refill = "Добавить топливо"
    var id: String { rawValue }
}

struct FuelDraft {
    let report: FuelReport
    let mode: FuelEdit
    var rates: [String: String]
    var capacity, threshold, price: String
    var balance = ""
    var amount = ""
    var adjustBalance: Bool

    init(report: FuelReport, mode: FuelEdit) {
        self.report = report
        self.mode = mode
        rates = report.rates.mapValues { FuelNumbers.format(Double($0) / 1000) }
        capacity = report.capacity.map { FuelNumbers.format(Double($0) / 1000) } ?? ""
        threshold = report.threshold.map { FuelNumbers.format(Double($0) / 1000) } ?? ""
        price = report.price.map { FuelNumbers.format(Double($0) / 100, digits: 2) } ?? ""
        adjustBalance = report.balance == nil
    }

    var change: FuelChange? {
        switch mode {
        case .rates:
            var values: [String: Int] = [:]
            for (key, value) in rates where !value.isEmpty {
                guard let rate = FuelNumbers.parse(value, range: 1...10000) else { return nil }
                values[key] = rate
            }
            return FuelChange(revision: report.revision, action: "rates", rates: values)
        case .tank:
            guard let total = FuelNumbers.parse(capacity, range: 1...1_000_000) else { return nil }
            var update = FuelChange(revision: report.revision, action: "tank", capacity: total)
            if adjustBalance {
                guard let value = FuelNumbers.parse(balance, range: 0...total) else { return nil }
                update.balance = value
            } else if (report.balance ?? .infinity) > Double(total) { return nil }
            if !threshold.isEmpty {
                guard let value = FuelNumbers.parse(threshold, range: 0...total) else { return nil }
                update.threshold = value
            }
            if !price.isEmpty {
                guard let value = FuelNumbers.parse(price, decimals: 2, range: 1...1_000_000) else { return nil }
                update.price = value
            }
            return update
        case .refill:
            guard let total = report.capacity, let existing = report.balance,
                  let add = FuelNumbers.parse(amount, range: 1...1_000_000),
                  existing + Double(add) <= Double(total) + 1e-7 else { return nil }
            return FuelChange(revision: report.revision, action: "refill", amount: add)
        }
    }
}
