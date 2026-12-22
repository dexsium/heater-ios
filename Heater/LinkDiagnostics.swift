import Foundation

/// Both heater cards share the same ESP32 and WebSocket. The radio status
/// of either heater is independent of these counters.
struct LinkDiagnostics: Decodable {
    struct Counters: Decodable {
        let version, boot, reconnects, dialFailures, gatewayMissed: UInt32
    }

    struct Sample: Decodable {
        let atMs: Int64
        let build: Int?
        var date: Date { Date(timeIntervalSince1970: Double(atMs) / 1000) }
    }

    struct Reconnect: Decodable {
        let boot, number, downMs: UInt32
        let kind, reason: String

        var cause: String {
            switch reason {
            case "server_silent": return "Сервер не ответил вовремя"
            case "write_error": return "Не удалось отправить данные"
            case "poll_error": return "Ошибка проверки соединения"
            case "read_error": return "Ошибка приёма данных"
            case "peer_close": return "Сервер закрыл соединение"
            case "wifi_restart": return "Переподключение к Wi‑Fi"
            case "transport_restart": return "Перезапуск связи с сервером"
            case "capture_write_error": return "Ошибка отправки записи"
            case "worker_stop": return "Служба связи остановлена"
            default: return "Причина неизвестна"
            }
        }

        var duration: String {
            if downMs < 100 { return "\(downMs) мс" }
            return String(format: "%.1f с", locale: Locale(identifier: "ru_RU"), Double(downMs) / 1000)
        }
    }

    let latest: Sample?
    let counters: Counters?
    let lastReconnect: Reconnect?
    let stale: Bool

    private enum CodingKeys: CodingKey { case latest, module, events, serverTimeMs }
    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        latest = try data.decodeIfPresent(Sample.self, forKey: .latest)
        let serverTime = try data.decodeIfPresent(Int64.self, forKey: .serverTimeMs)
        if let latest, let serverTime, latest.atMs >= 0, serverTime >= latest.atMs {
            stale = serverTime - latest.atMs >= 30_000
        } else {
            stale = true
        }
        // Firmware before 46 sends no link frame. Never invent zeroes from
        // an empty object or reuse counters from older history samples.
        guard let latest, (latest.build ?? 0) >= 46,
              let current = try? data.decode(Counters.self, forKey: .module),
              current.version == 1, current.boot != 0 else {
            counters = nil
            lastReconnect = nil
            return
        }
        counters = current
        // Sequence numbers restart on reboot. Older servers return a mixed
        // journal with no boot identifier, so no cause can be attributed.
        let events = try? data.decode([Reconnect].self, forKey: .events)
        lastReconnect = events?.first {
            $0.kind == "reconnect" && $0.boot == current.boot &&
            $0.number > 0 && $0.number == current.reconnects
        }
    }
}
