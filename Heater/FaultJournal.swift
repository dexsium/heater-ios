import Foundation

struct FaultJournal: Decodable {
    let nominal: Int
    let entries: [Entry]

    // Count separate episodes in this device's history, never radio retransmissions.
    // The prefix is only a way to find similar observations, not a decoder.
    func comparison(for entry: Entry) -> String? {
        guard let prefix = entry.prefix else { return nil }
        let similar = entries.filter { $0.prefix == prefix }
        guard similar.count > 1 else { return nil }
        let codes = Dictionary(grouping: similar.compactMap(\.panelCode), by: { $0 })
        var lines = ["Записей с такими же первыми тремя байтами — \(similar.count)."]
        if codes.isEmpty {
            lines.append("Отметок с панели пока нет.")
        } else {
            lines.append("Отметки с панели  " + codes.keys.sorted().map {
                "\($0) × \(codes[$0]?.count ?? 0)"
            }.joined(separator: " · "))
            if codes.count > 1 { lines.append("Коды различаются. Совпадения трёх байтов недостаточно для вывода.") }
        }
        return lines.joined(separator: "\n")
    }

    struct Entry: Decodable, Identifiable {
        fileprivate var prefix: String? {
            guard kind == "unknown", version == "V1", let raw, Self.bytes(raw) != nil else { return nil }
            return String(raw.prefix(6)).uppercased()
        }

        let id, at, last: Int
        let kind, version: String
        let build: Int?
        let name: String?
        let voltage: Double?
        let hits: Int
        let raw, prior, following: String?
        let panel: Int?

        var date: Date { Date(timeIntervalSince1970: TimeInterval(at)) }
        var end: Date { Date(timeIntervalSince1970: TimeInterval(last)) }
        var isVoltage: Bool { kind == "low" || kind == "high" }
        var title: String {
            switch kind {
            case "low": return "Низкое напряжение"
            case "high": return "Высокое напряжение"
            case "fault": return name.flatMap(HeaterFault.reported)?.title ?? "Ошибка отопителя"
            default: return "Неизвестный ответ"
            }
        }
        var panelCode: String? { panel.flatMap { HeaterFault(rawValue: $0)?.code } }
        var voltageText: String? {
            voltage.map { String(format: "%.1f В", locale: Locale(identifier: "ru_RU"), $0) }
        }
        static func bytes(_ raw: String?) -> String? {
            guard let raw, raw.utf8.count == 10, raw.allSatisfy({ $0.isHexDigit }) else { return nil }
            let chars = Array(raw)
            return stride(from: 0, to: 10, by: 2).map { String(chars[$0...($0 + 1)]) }.joined(separator: " ")
        }
        // Deliberately exclude device identifiers, location, owner and network data.
        var export: String {
            var lines = [title, "\(version) · \(date.ISO8601Format())"]
            if let build { lines.append("Сборка \(build)") }
            if let raw = Self.bytes(raw) {
                if let prior = Self.bytes(prior) { lines.append("До  \(prior)") }
                lines.append("Ответ  \(raw) × \(hits)")
                if let following = Self.bytes(following) { lines.append("После  \(following)") }
                lines.append("Последний ответ  \(end.ISO8601Format())")
                lines.append("Код на панели  " + (panelCode ?? "не указан"))
            }
            if let voltageText { lines.append("Питание  \(voltageText)") }
            return lines.joined(separator: "\n")
        }
    }
}
