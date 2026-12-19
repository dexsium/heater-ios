import Foundation

enum V1RecordingTag: String, Codable, CaseIterable {
    case unspecified, priming, standby, start, running, cooling, other

    var title: String {
        switch self {
        case .unspecified: return "Без отметки"
        case .priming: return "Прокачка топлива"
        case .standby: return "Ожидание"
        case .start: return "Запуск"
        case .running: return "Работа"
        case .cooling: return "Продувка"
        case .other: return "Другое"
        }
    }
}

struct V1Recordings: Decodable {
    let availability: String
    let now: Int
    let sessions: [V1Recording]
    var active: V1Recording? { sessions.first(where: { $0.active }) }
    var canStart: Bool { availability == "ready" && active == nil }
    var reason: String? {
        switch availability {
        case "ready": return nil
        case "offline": return "Пульт не в сети. Записи на сервере доступны."
        case "protocol": return "Запись доступна только для протокола V1."
        case "firmware": return "Нужна прошивка 29 или новее с поддержкой записи V1."
        case "radio": return "Проверьте привязку и состояние радиомодуля."
        default: return active == nil ? "Пульт занят. Дождитесь обновления статуса." : nil
        }
    }
}

struct V1Recording: Decodable, Identifiable {
    let id, at, seconds, elapsed, received, lost, updated: Int
    let tag: V1RecordingTag
    let state: String
    var date: Date { Date(timeIntervalSince1970: Double(at) / 1000) }
    var active: Bool { ["pending", "recording", "uploading"].contains(state) }
    var title: String {
        switch state {
        case "pending": return "Ждём подтверждения пульта"
        case "recording": return "Идёт запись"
        case "uploading": return "Передача на сервер"
        case "complete": return received == 0 ? "Ответов не получено" : "Запись сохранена"
        case "partial": return "Есть пропущенные ответы"
        case "interrupted": return "Запись прервана"
        default: return "Статус неизвестен"
        }
    }
    var remaining: String {
        let left = max(0, seconds - elapsed / 1000)
        return String(format: "%02d:%02d", left / 60, left % 60)
    }
}

struct V1RecordingDetail: Decodable {
    struct Frame: Decodable {
        let ms: Int
        let raw: String
        var bytes: String { FaultJournal.Entry.bytes(raw) ?? "—" }
        var offset: String { String(format: "%02d:%02d.%03d", ms / 60000, ms / 1000 % 60, ms % 1000) }

        init(from decoder: Decoder) throws {
            var pair = try decoder.unkeyedContainer()
            ms = try pair.decode(Int.self)
            raw = try pair.decode(String.self)
            guard pair.isAtEnd, (0..<300000).contains(ms), FaultJournal.Entry.bytes(raw) != nil,
                  let type = UInt8(raw.prefix(2), radix: 16), (0x30...0x3b).contains(type) else {
                throw DecodingError.dataCorruptedError(in: pair, debugDescription: "Invalid V1 reply")
            }
        }
    }

    let session: V1Recording
    let rows: [Frame]
    private enum CodingKeys: CodingKey { case session, rows }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        session = try data.decode(V1Recording.self, forKey: .session)
        rows = try data.decode([Frame].self, forKey: .rows)
        guard ["pending", "recording", "uploading", "interrupted", "partial", "complete"].contains(session.state),
              [60, 180, 300].contains(session.seconds), rows.count == session.received,
              (0...session.seconds * 1000).contains(session.elapsed), session.lost >= 0,
              (rows.last?.ms ?? 0) <= session.elapsed, (rows.last?.ms ?? 0) < session.seconds * 1000,
              zip(rows, rows.dropFirst()).allSatisfy({ $0.0.ms <= $0.1.ms }) else {
            throw DecodingError.dataCorruptedError(forKey: .rows, in: data, debugDescription: "Incomplete V1 recording")
        }
    }

    // No identifiers, credentials or network metadata in the exported file.
    var csv: String {
        let time = session.date.ISO8601Format()
        var result = "number,elapsed_ms,reply,tag,requested_utc,duration_s,state,lost\r\n"
        for (index, row) in rows.enumerated() {
            result += "\(index+1),\(row.ms),\(row.bytes),\(session.tag.rawValue),\(time),\(session.seconds),\(session.state),\(session.lost)\r\n"
        }
        return result
    }
}
