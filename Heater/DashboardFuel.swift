import Foundation

/// Volumes on the dashboard are in litres. Missing values are independent:
/// a known tank size is not a reading of the amount left.
struct DashboardFuel: Equatable {
    let remaining: Double?
    let capacity: Double?
    let low: Bool
    let uncertain: Bool
    var lastKnown: Date?
    private(set) var runtime: String?

    var detailLines: Int {
        let warningLines = warning != nil && remaining != nil ? 1 : 0
        return warningLines + (runtime != nil || lastKnown != nil ? 1 : 0)
    }

    func withRate(_ rate: Int?) -> Self {
        var result = self
        result.runtime = nil
        guard lastKnown == nil, let remaining, remaining > 0,
              let rate, rate > 0 else { return result }
        // Use the unrounded balance. Rounding litres first loses up to 50 ml.
        let minutes = remaining * 60_000 / Double(rate)
        guard minutes.isFinite, minutes < Double(Int.max) else { return result }
        let total = Int(minutes)
        let hours = total / 60
        let rest = total % 60
        let duration = hours > 0 ? "\(hours) ч" + (rest > 0 ? " \(rest) мин" : "")
                                  : (total > 0 ? "\(rest) мин" : "меньше минуты")
        if total == 0 {
            result.runtime = "Осталось меньше минуты"
        } else {
            result.runtime = (uncertain ? "По оценке до " : "Хватит примерно на ") + duration
        }
        return result
    }

    static func milliliters(_ value: Double) -> String {
        FuelNumbers.volumePair(value * 1000).milliliters
    }

    var lastKnownText: String? {
        guard let lastKnown else { return nil }
        return "Данные на " + lastKnown.formatted(.dateTime.day().month().hour().minute().locale(Locale(identifier: "ru_RU")))
    }

    static let unknown = DashboardFuel(remaining: nil, capacity: nil)
    static let demo = DashboardFuel(remaining: 2.4, capacity: 5)

    init(remaining: Double?, capacity: Double?, low: Bool = false,
         uncertain: Bool = false, threshold: Double? = nil) {
        let balance = remaining.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let size = capacity.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        self.remaining = balance
        self.capacity = size
        self.uncertain = uncertain && balance != nil
        // A configured zero threshold is meaningful. The default is a visual
        // warning only and never changes the server's notification preferences.
        let limit = threshold.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil } ?? size.map { $0 / 10 }
        if let balance, let limit {
            self.low = low || balance <= limit
        } else {
            self.low = low
        }
    }

    var fraction: Double? {
        guard let remaining, let capacity else { return nil }
        return min(1, max(0, remaining / capacity))
    }

    var warning: String? {
        if remaining == 0 { return "Бак пуст" }
        return low ? "Мало топлива" : nil
    }

    static func liters(_ value: Double) -> String {
        guard value.isFinite && value >= 0 else { return "—" }
        if value > 0 && value < 0.05 { return "<0,1 л" }
        let rounded = value == 0 ? 0.0 : (value * 10).rounded() / 10
        guard rounded.isFinite else { return "—" }
        return String(format: "%.1f", locale: Locale(identifier: "ru_RU"), rounded) + " л"
    }

    var voiceOverValue: String {
        func amount(_ value: Double) -> String {
            Self.liters(value).replacingOccurrences(of: "<", with: "меньше ")
        }
        var parts: [String] = []
        if let remaining {
            let total = capacity.map { " из " + amount($0) } ?? ""
            parts.append("Расчётный остаток " + amount(remaining) + total)
            parts.append(Self.milliliters(remaining).replacingOccurrences(of: "< ", with: "меньше "))
        } else {
            parts.append("Остаток неизвестен")
            if let capacity { parts.append("Объём бака " + amount(capacity)) }
        }
        if uncertain { parts.append("Часть расхода неизвестна, остаток может быть завышен") }
        if let warning { parts.append(warning) }
        if let detail = lastKnownText ?? runtime { parts.append(detail) }
        return parts.joined(separator: ". ")
    }
}
