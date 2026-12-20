import Foundation

/// A successful device read is evidence about the module only. Keep the
/// radio deadline separate, including while the settings view is on screen.
struct SettingsConnection {
    struct Display: Equatable {
        let module, heater: String
    }

    static let pollInterval: TimeInterval = 3
    // Same local status timeout and polling interval used by the existing reader.
    private static let moduleLifetime = 10 + pollInterval
    private static let radioLifetime: TimeInterval = 30
    private var moduleAt: TimeInterval?
    private var radioDeadline: TimeInterval?
    private var confirmed = false
    private var disconnected = false

    mutating func receive(_ status: HeaterStatus, at now: TimeInterval) {
        if let last = moduleAt, now - last >= Self.moduleLifetime { radioDeadline = nil }
        moduleAt = now
        disconnected = false
        let paired = status.radio.map { $0.chip == "ready" && $0.paired && !$0.searching } ?? true
        let known = ["OFF", "STARTUP", "WARMING", "WARM WAIT", "PRE-RUN", "RUNNING",
                     "SHUTDOWN", "SHUTTING", "COOLING"].contains(status.state)
        confirmed = status.fresh && paired && known
        if confirmed, let age = status.radioAgeMs {
            radioDeadline = now + Self.radioLifetime - Double(age) / 1000 - max(0, status.pulseAge)
        } else {
            // A repeated status GET without a radio sample cannot renew the deadline.
            let age = min(Self.radioLifetime, Double(status.radioAgeMs ?? 0) / 1000)
            let limit = now + Self.radioLifetime - age
            radioDeadline = min(radioDeadline ?? limit, limit)
        }
    }

    mutating func failed() {
        self = SettingsConnection()
        disconnected = true
    }

    func display(at now: TimeInterval) -> Display {
        if disconnected { return Display(module: "Нет связи", heater: "Нет данных") }
        guard let moduleAt else { return Display(module: "Проверяем…", heater: "Нет данных") }
        guard (0..<Self.moduleLifetime).contains(now - moduleAt) else {
            return Display(module: "Нет связи", heater: "Нет данных")
        }
        let expired = now >= (radioDeadline ?? .infinity)
        return Display(module: "Есть связь", heater: expired ? "Нет ответа" : (confirmed ? "Отвечает" : "Нет данных"))
    }
}
