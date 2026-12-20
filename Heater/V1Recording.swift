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
    var build: Int? = nil
    var extraReceived: Int? = nil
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

// The server and iPhone may have different wall clocks. Project the last
// confirmed elapsed time onto a continuous clock, including time asleep.
struct V1RecordingCountdown {
    private(set) var serverTime = -1
    private(set) var current: V1Recording?
    private var deadline: ContinuousClock.Instant?
    private var lastUpdate: ContinuousClock.Instant?

    mutating func accept(_ report: V1Recordings, at instant: ContinuousClock.Instant = .now) {
        guard report.now >= 0, report.now >= serverTime else { return }
        if let session = report.active {
            guard [60, 180, 300].contains(session.seconds),
                  (0...session.seconds * 1000).contains(session.elapsed),
                  session.updated >= 0 else { return }
            let same = current?.id == session.id && current?.at == session.at
            if same, let old = current, (session.elapsed < old.elapsed ||
                (session.state == "pending" && old.state != "pending") ||
                (old.state == "uploading" && session.state != "uploading")) { return }
            if session.state == "pending" {
                deadline = nil
            } else {
                let total = session.seconds * 1000
                let age = min(total, max(0, report.now - session.updated))
                let left = session.state == "uploading" ? 0 : max(0, total - session.elapsed - age)
                let end = instant.advanced(by: .milliseconds(left))
                // Retransmitting an older packet must never extend this timer.
                deadline = same ? min(deadline ?? end, end) : end
            }
            lastUpdate = instant.advanced(by: .milliseconds(-min(60000, max(0, report.now - session.updated))))
            current = session
        } else {
            current = nil
            deadline = nil
            lastUpdate = nil
        }
        serverTime = report.now
    }

    func remaining(at instant: ContinuousClock.Instant = .now) -> Int {
        guard let current else { return 0 }
        guard let deadline else { return current.seconds }
        let parts = max(Duration.zero, instant.duration(to: deadline)).components
        return min(current.seconds, Int(parts.seconds) + (parts.attoseconds > 0 ? 1 : 0))
    }
    func timeText(at instant: ContinuousClock.Instant = .now) -> String {
        let left = remaining(at: instant)
        return String(format: "%02d:%02d", left / 60, left % 60)
    }
    func label(at instant: ContinuousClock.Instant = .now) -> String? {
        guard let current else { return nil }
        let delayed = lastUpdate.map { $0.duration(to: instant) > .seconds(10) } ?? false
        if current.state == "pending" { return "Запись V1 · ждём пульт" }
        if remaining(at: instant) == 0 {
            return delayed ? "Запись V1 · ждём сервер" : "Сохраняем запись V1…"
        }
        return "Запись V1 · \(timeText(at: instant))"
    }
}

struct V1RecordingKey: Hashable {
    let localID: UUID
    let cloudID, server: String
    init?(_ device: SavedDevice) {
        guard let id = device.cloudDeviceID, let base = device.cloudBaseURL else { return nil }
        localID = device.id
        cloudID = id
        server = CloudDefaults.migrated(base)
    }
}

struct V1RecordingDetail: Decodable {
    struct Frame: Decodable {
        let ms: Int
        let raw: String
        private let page: UInt16
        var isExtra: Bool { !(0x3000...0x3BFF).contains(page) }
        var bytes: String { FaultJournal.Entry.bytes(raw) ?? "—" }
        var offset: String { String(format: "%02d:%02d.%03d", ms / 60000, ms / 1000 % 60, ms % 1000) }

        init(from decoder: Decoder) throws {
            var pair = try decoder.unkeyedContainer()
            ms = try pair.decode(Int.self)
            raw = try pair.decode(String.self)
            guard pair.isAtEnd, (0..<300000).contains(ms), raw.utf8.count == 10,
                  raw.allSatisfy({ $0.isASCII && $0.isHexDigit }),
                  let page = UInt16(raw.prefix(4), radix: 16) else {
                throw DecodingError.dataCorruptedError(in: pair, debugDescription: "Invalid V1 reply")
            }
            self.page = page
        }

        fileprivate func accepted(by build: Int) -> Bool {
            if !isExtra || build >= 38 { return true }
            return build == 37 && ((0x3C00...0x3FFF).contains(page) || (0xB000...0xBFFF).contains(page)
                || page == 0x803C || page == 0x003C)
        }
    }

    let session: V1Recording
    let rows: [Frame]
    // The server separates RX from transmissions. Even identical bytes can
    // occur in both directions, so only decode the ordered RX array.
    private enum CodingKeys: CodingKey { case session, rows }

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        session = try data.decode(V1Recording.self, forKey: .session)
        rows = try data.decode([Frame].self, forKey: .rows)
        let build = session.build ?? 0
        guard ["pending", "recording", "uploading", "interrupted", "partial", "complete"].contains(session.state),
              [60, 180, 300].contains(session.seconds), rows.count == session.received,
              rows.allSatisfy({ $0.accepted(by: build) }),
              rows.lazy.filter(\.isExtra).count == (session.extraReceived ?? 0),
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
