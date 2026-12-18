import Foundation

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

    var controllerTemperature: String { controller?.temperatureText ?? "—" }
    var controllerHumidity: String { controller?.humidityText ?? "—" }
    var roomTemperature: String { room.map { "\($0) °C" } ?? "—" }
}
