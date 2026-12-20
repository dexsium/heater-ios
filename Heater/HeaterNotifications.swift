import Foundation
import UserNotifications

enum NoticeKind: String, CaseIterable, Codable {
    case started, stopping, stopped, error, lost, restored, lowVoltage, lowFuel, schedule
    var title: String {
        switch self {
        case .started: return "Запуск подтверждён"
        case .stopping: return "Остановка и продувка"
        case .stopped: return "Отопитель выключен"
        case .error: return "Ошибка отопителя"
        case .lost: return "Потеря связи"
        case .restored: return "Связь восстановлена"
        case .lowVoltage: return "Напряжение питания"
        case .lowFuel: return "Мало топлива"
        case .schedule: return "Таймер и расписание"
        }
    }
    func key(for id: UUID) -> String { "notice.\(id.uuidString).\(rawValue)" }
}

@MainActor final class HeaterNotifications: NSObject, UNUserNotificationCenterDelegate {
    private struct Observation {
        let connected: Bool
        let state: String?
        let error: String?
    }
    private var supplyWarnings: [UUID: SupplyWarning] = [:]
    private var previous: [UUID: Observation] = [:]

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func observe(device: SavedDevice, status: HeaterStatus?) {
        let connected = status?.fresh == true
        let state = connected ? status?.state : nil
        let error = status?.russianError != nil ? status?.errorName : nil
        let current = Observation(connected: connected, state: state, error: error)
        defer { previous[device.id] = current }
        let old = previous[device.id] ?? Observation(connected: connected, state: state, error: nil)
        if connected && !old.connected { send(.restored, device: device, body: "Отопитель снова отвечает.") }
        if let nominal = status?.supplyNominal { SupplyWarning.remember(nominal, for: device.id) }
        if let voltage = status?.displayVoltage {
            let nominal = SupplyWarning.profile(device.id)
            let last = supplyWarnings[device.id]
            if let warning = SupplyWarning.check(voltage, nominal: nominal) {
                if warning != last {
                    supplyWarnings[device.id] = warning
                    send(.lowVoltage, device: device, body: warning.rawValue + " · " + (status?.voltageText ?? ""))
                }
            } else if last != .low || voltage >= (nominal == 24 ? 19 : 12) {
                supplyWarnings[device.id] = nil
            }
        }
        let ending = ["SHUTDOWN", "SHUTTING", "COOLING"]
        if let prior = old.state, let state, ending.contains(state), !ending.contains(prior) {
            send(.stopping, device: device, body: "Идёт остановка и охлаждение.")
        }
        if let prior = old.state, prior != "OFF", state == "OFF" {
            send(.stopped, device: device, body: ending.contains(prior) ? "Продувка завершена. Отопитель выключен." : "Отопитель выключен.")
        }
        if old.connected && !connected { send(.lost, device: device, body: "Нет актуального ответа отопителя или модуля.") }
        if old.state == "OFF", let state, ["STARTUP", "WARMING", "WARM WAIT", "PRE-RUN", "RUNNING"].contains(state) {
            send(.started, device: device, body: "Отопитель подтвердил начало работы.")
        }
        if let error, !["NORMAL", "STANDBY", "UNKNOWN"].contains(error), error != old.error,
           let text = status?.russianError {
            send(.error, device: device, body: text)
        }
    }

    private func send(_ kind: NoticeKind, device: SavedDevice, body: String) {
        let system = UserDefaults.standard.bool(forKey: kind.key(for: device.id))
        NotificationInbox.shared.record(kind, device: device, text: body, announce: !system)
        guard !PushDelivery.shared.registered.contains(device.id),
              UserDefaults.standard.bool(forKey: kind.key(for: device.id)) else { return }
        let content = UNMutableNotificationContent()
        content.title = device.name
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil), withCompletionHandler: nil)
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}
