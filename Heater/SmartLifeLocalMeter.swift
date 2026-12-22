import Foundation

// Keep one checkpoint per account and socket. Only power samples define
// intervals. Tuya can return the very same add_ele report many times.
struct SmartLifeLocalMeter {
    let defaults: UserDefaults
    let key: String

    private struct Day: Codable {
        var kWh = 0.0
        var seconds = 0.0
    }

    private struct Checkpoint: Codable {
        var time: Date?
        var watts: Double?
        var days = [String: Day]()
    }

    private var checkpoint: Checkpoint {
        guard let data = defaults.data(forKey: key),
              let saved = try? PropertyListDecoder().decode(Checkpoint.self, from: data)
        else { return Checkpoint() }
        return saved
    }

    // SmartLifeStore serializes calls on the main actor. Persist the timestamp,
    // power and totals together so reopening the app cannot replay an interval.
    func sample(at time: Date, watts: Double?) {
        guard time.timeIntervalSinceReferenceDate.isFinite else { return }
        var saved = checkpoint
        if let previous = saved.time, time <= previous { return }
        let current = watts.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        if let previous = saved.time, let initial = saved.watts, let current,
           time.timeIntervalSince(previous) <= 30 {
            let elapsed = time.timeIntervalSince(previous)
            let calendar = SmartLifeEnergySnapshot.calendar
            var start = previous
            var left = initial
            // Split the trapezoid at the actual local midnight, including DST.
            while start < time, let day = calendar.dateInterval(of: .day, for: start), day.end > start {
                let end = min(day.end, time)
                let fraction = end.timeIntervalSince(previous) / elapsed
                let right = end == time ? current : initial + (current - initial) * fraction
                let seconds = end.timeIntervalSince(start)
                let name = SmartLifeEnergySnapshot.key(start, period: .day)
                var total = saved.days[name] ?? Day()
                total.kWh += (left * 0.5 + right * 0.5) * (seconds / 3_600_000)
                total.seconds += seconds
                if total.kWh.isFinite { saved.days[name] = total }
                start = end
                left = right
            }
        }
        saved.time = time
        saved.watts = current
        if let encoded = try? PropertyListEncoder().encode(saved) {
            defaults.set(encoded, forKey: key)
        }
    }

    func history() -> (days: [String: Double], seconds: [String: Int]) {
        let days = checkpoint.days
        return (days.mapValues(\.kWh), days.mapValues { Int($0.seconds) })
    }
}

extension SmartLifePlugState {
    // Read numeric DP metadata directly to preserve the precision of small
    // loads, even when the on-screen reading has been rounded.
    private func measurement(_ code: String) -> (value: Double, scale: Int, unit: String)? {
        let specs = schema.status.filter { $0.code == code }
        guard specs.count == 1, let json = specs.first?.values,
              let meta = try? JSONDecoder().decode([String: SmartLifeValue].self, from: Data(json.utf8))
        else { return nil }
        let scale: Int?
        switch meta["scale"] {
        case .number(let n): scale = Int(exactly: n)
        case .string(let s): scale = Int(s)
        default: return nil
        }
        let raw: Double?
        switch value(code) {
        case .number(let n): raw = n
        case .string(let s): raw = Double(s)
        default: return nil
        }
        guard let scale, (0...12).contains(scale), let raw, raw.isFinite, raw >= 0 else { return nil }
        let unit: String
        switch meta["unit"] {
        case .string(let s): unit = s.lowercased().filter { !$0.isWhitespace }
        case nil, .null: unit = ""
        default: return nil
        }
        return (raw / pow(10, Double(scale)), scale, unit)
    }

    var watts: Double? {
        // A single-channel socket may keep its last power reading after
        // switching off. Never zero a whole power strip based on channel 1.
        if relay == false, let primary = relayCode {
            let codes = values.map(\.code) + schema.status.map(\.code) + schema.functions.map(\.code)
            if !codes.contains(where: { $0 != primary && ($0 == "switch" || $0.hasPrefix("switch_")) }) {
                return 0
            }
        }
        guard let power = measurement("cur_power") else { return nil }
        switch power.unit {
        case "w", "вт", "瓦", "ватт": return power.value
        case "" where power.scale == 1: return power.value
        default: return nil
        }
    }

    var incrementKWh: Double? {
        guard let energy = measurement("add_ele") else { return nil }
        switch energy.unit {
        case "kwh", "kw·h", "kw.h", "квтч", "квт·ч", "квт.ч", "千瓦时": return energy.value
        case "wh", "w·h", "w.h", "втч", "вт·ч", "вт.ч", "瓦时": return energy.value / 1000
        case "" where energy.scale == 3: return energy.value
        default: return nil
        }
    }
}
