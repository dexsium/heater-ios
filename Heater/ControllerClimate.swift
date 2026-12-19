import Foundation

/// A partial response may contribute to history. Live control still requires both fields.
struct SHT31Sample: Codable, Equatable {
    let temperature, humidity: Double?
    let ageMs: UInt32

    private enum CodingKeys: String, CodingKey { case temperature, humidity, ageMs }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ageMs = try c.decode(UInt32.self, forKey: .ageMs)
        temperature = try? c.decode(Double.self, forKey: .temperature)
        humidity = try? c.decode(Double.self, forKey: .humidity)
    }
    var complete: ControllerClimate? {
        guard let temperature, let humidity else { return nil }
        return ControllerClimate(temperature: temperature, humidity: humidity, ageMs: ageMs)
    }
}

/// The sensor is wired to the controller. It has no dependency on the heater's radio link.
struct ControllerClimate: Codable, Equatable {
    let temperature: Double
    let humidity: Double
    let ageMs: UInt32

    func isFresh(after elapsed: TimeInterval) -> Bool {
        (-40...125).contains(temperature) && (0...100).contains(humidity)
            && elapsed >= 0 && Double(ageMs) + elapsed * 1000 < 15_000
    }

    private func display(_ value: Double, _ unit: String) -> String {
        String(format: "%.1f", locale: Locale(identifier: "ru_RU"), abs(value) < 0.05 ? 0 : value) + " " + unit
    }
    var temperatureText: String { display(temperature, "°C") }
    var humidityText: String { display(humidity, "%") }
}

/// A missing sensor or a stale radio frame affects only its own column.
struct DashboardClimate {
    let controller: ControllerClimate?
    let room: Int8?

    init(controller: ControllerClimate?, room: Int8?) {
        self.controller = controller
        self.room = room
    }

    init(status: HeaterStatus?) {
        controller = status?.controllerClimate
        room = status?.roomTemperature
    }

    // Match the one-decimal display, including the normalised zero.
    var showsFrost: Bool { controller.map { $0.temperature <= -0.05 } ?? false }
    var controllerTemperature: String { controller?.temperatureText ?? "—" }
    var controllerHumidity: String { controller?.humidityText ?? "—" }
    var roomTemperature: String { room.map { "\($0) °C" } ?? "—" }
}

struct ClimateControlState: Equatable {
    let revision, mode, target, gap, reason, remaining: Int
    let enabled: Bool
    init?(_ raw: [Int]?) {
        guard let v = raw, v.count == 7, (1...2147483647).contains(v[0]),
              (1...2).contains(v[1]), (8...35).contains(v[2]), (1...5).contains(v[3]),
              (0...1).contains(v[4]), (0...13).contains(v[5]), (0...300).contains(v[6]),
              (v[4] == 1) == (1...5).contains(v[5]) else { return nil }
        revision = v[0]; mode = v[1]; target = v[2]; gap = v[3]
        enabled = v[4] == 1; reason = v[5]; remaining = v[6]
    }
    var next: Int { revision == 2147483647 ? 1 : revision + 1 }
    var name: String { mode == 1 ? "Только мощность" : "Мощность и автозапуск" }
    var description: String {
        switch reason {
        case 1: return "Регулируем мощность"
        case 2: return mode == 1 ? "Ждём ручного запуска" : remaining > 0 ? "Пауза перед пуском · ещё \(remaining) с" : "Пуск при \(target - gap) °C и ниже"
        case 3: return "Идёт запуск"
        case 4: return "Продувка · ждём полной остановки"
        case 5: return "Ждём ответ отопителя"
        case 6: return "Отключён из-за потери датчика пульта"
        case 7: return "Отключён из-за потери радиосвязи"
        case 8: return "Отключён из-за ошибки отопителя"
        case 9: return "Ручное управление"
        case 10: return "Команда не подтверждена. Проверьте отопитель"
        case 11: return "Отключён на время обслуживания. Включите заново"
        case 12: return "Пульт перезапущен. Автоматика выключена"
        case 13: return "Отключён. Нет подтверждения режима V1"
        default: return "Выключен"
        }
    }
}

struct ClimateChange: Equatable {
    let revision, mode, target, gap: Int
    let enable, running: Bool
    init?(_ old: ClimateControlState, enable: Bool, mode: Int, target: Int, gap: Int, running: Bool) {
        guard old.enabled != enable, (1...2).contains(mode), (8...35).contains(target),
              (1...5).contains(gap) else { return nil }
        self.revision = old.revision
        self.mode = enable ? mode : old.mode
        self.target = enable ? target : old.target
        self.gap = enable ? gap : old.gap
        self.enable = enable
        self.running = running
    }
    var action: String { "cl.\(revision).\(mode).\(target).\(gap).\(enable ? 1 : 0).\(running ? 1 : 0)" }
    func confirmed(_ live: ClimateControlState) -> Bool {
        live.revision == (revision == 2147483647 ? 1 : revision + 1) &&
        live.enabled == enable && live.mode == mode && live.target == target && live.gap == gap &&
        (enable || live.reason == 0)
    }
}

/// Unit weights for the controller dial only. These never change a heating setpoint.
struct DialColors: Equatable {
    let cool, comfortable, warm: Double
    init(_ temperature: Double?) {
        guard let t = temperature, t.isFinite else {
            cool = 0; comfortable = 0; warm = 0
            return
        }
        cool = min(1, max(0, (20 - t) / 4))
        warm = min(1, max(0, (t - 24) / 4))
        comfortable = 1 - cool - warm
    }
}
