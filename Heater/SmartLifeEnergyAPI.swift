import Foundation

// Tuya groups the readings into calendar keys. Keep those keys intact rather
// than parsing them as instants and shifting them into the phone's time zone.
enum SmartLifeEnergyPeriod: String, Sendable {
    case day, month

    private func validKey(_ key: String) -> Bool {
        guard key.utf8.count == (self == .day ? 8 : 6),
              key.utf8.allSatisfy({ (48...57).contains($0) }),
              let year = Int(key.prefix(4)), year > 0,
              let month = Int(key.dropFirst(4).prefix(2)), (1...12).contains(month) else { return false }
        let day = self == .day ? (Int(key.suffix(2)) ?? 0) : 1
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return DateComponents(year: year, month: month, day: day).isValidDate(in: calendar)
    }

    // Both the request builder and the authenticated transport use the same
    // canonical, sorted query. No arbitrary DP code or aggregation is accepted.
    fileprivate func path(id: String, start: String, end: String) throws -> String {
        guard validKey(start), validKey(end), start <= end,
              self == .day || start.prefix(4) == end.prefix(4) else { throw EnergyIssue.range }
        let base = "/v1.0/devices/\(id)/statistics/\(rawValue)s?code=add_ele"
        let dates = "&end_\(rawValue)=\(end)&start_\(rawValue)=\(start)"
        return base + dates + (self == .day ? "&stat_type=sum" : "")
    }

    static func permits(path: String, id: String) -> Bool {
        guard let items = URLComponents(string: path)?.queryItems else { return false }
        for period in [Self.day, .month] {
            guard let start = items.first(where: { $0.name == "start_\(period.rawValue)" })?.value,
                  let end = items.first(where: { $0.name == "end_\(period.rawValue)" })?.value,
                  let canonical = try? period.path(id: id, start: start, end: end) else { continue }
            if path == canonical { return true }
        }
        return false
    }

    fileprivate func values(_ response: EnergyStatistics, start: String, end: String,
                            factor: Double) throws -> [String: Double] {
        guard let records = (self == .day ? response.days : response.months) else { throw EnergyIssue.response }
        var result = [String: Double]()
        for (key, reading) in records where key >= start && key <= end && validKey(key) {
            let amount: Double
            switch reading {
            case .number(let value): amount = value
            case .string(let value):
                let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard clean.utf8.allSatisfy({ (48...57).contains($0) || $0 == 46 }),
                      let parsed = Double(clean) else { continue }
                amount = parsed
            default: continue
            }
            // Missing and malformed readings are gaps. An explicit zero is valid.
            guard amount.isFinite, amount >= 0 else { continue }
            result[key] = amount * factor
        }
        return result
    }
}

private struct EnergyStatistics: Decodable, Sendable {
    let days: [String: SmartLifeValue]?
    let months: [String: SmartLifeValue]?
}

private enum EnergyIssue: LocalizedError {
    case range, unsupported, response

    var errorDescription: String? {
        switch self {
        case .range: return "Проверьте выбранный период расхода."
        case .unsupported: return "Для этой розетки Tuya не указала поддерживаемые единицы расхода энергии."
        case .response: return "Tuya не вернула статистику за выбранный период."
        }
    }
}

extension SmartLifeAPI {
    // https://developer.tuya.com/en/docs/cloud/device-data-statistic?id=Ka7g7nvnad1rm
    // The statistics service returns decimal totals. The scale of the integer
    // add_ele status applies only to live reports, not a second time to totals.
    func plugEnergy(id: String, period: SmartLifeEnergyPeriod, start: String, end: String) async throws -> [String: Double] {
        let path = try period.path(id: id, start: start, end: end)
        let schema = try await plugSchema(id: id)
        let factor = try Self.energyFactor(schema.status)
        let statistics: EnergyStatistics = try await plugGET(id: id, path: path)
        return try period.values(statistics, start: start, end: end, factor: factor)
    }

    private static func energyFactor(_ fields: [SmartLifeSpecification]) throws -> Double {
        let matches = fields.filter { $0.code == "add_ele" }
        guard matches.count == 1, let spec = matches.first,
              spec.type.map({ ["integer", "number", "value"].contains($0.lowercased()) }) ?? true,
              let json = spec.values,
              let attributes = try? JSONDecoder().decode([String: SmartLifeValue].self, from: Data(json.utf8))
        else { throw EnergyIssue.unsupported }
        let unit: String
        switch attributes["unit"] {
        case .string(let value): unit = value.lowercased().filter { !$0.isWhitespace }
        case nil, .null: unit = ""
        default: throw EnergyIssue.unsupported
        }
        switch unit {
        case "kwh", "kw·h", "kw.h", "квтч", "квт·ч", "квт.ч", "千瓦时": return 1
        case "wh", "w·h", "w.h", "втч", "вт·ч", "вт.ч", "瓦时": return 0.001
        // Standard metering socket DP 17 (add_ele), sometimes missing the unit.
        case "" where attributes["scale"] == .number(3) || attributes["scale"] == .string("3"): return 1
        default: throw EnergyIssue.unsupported
        }
    }
}
