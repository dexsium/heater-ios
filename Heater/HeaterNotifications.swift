import Foundation
import UserNotifications

enum NoticeKind: String, CaseIterable {
    case started, error, lost
    var title: String {
        switch self { case .started: return "Запуск подтверждён"; case .error: return "Ошибка отопителя"; case .lost: return "Потеря связи" }
    }
    func key(for id: UUID) -> String { "notice.\(id.uuidString).\(rawValue)" }
}

@MainActor final class HeaterNotifications: NSObject, UNUserNotificationCenterDelegate {
    private struct Observation {
        let connected: Bool
        let state: String?
        let error: String?
    }
    private var previous: [UUID: Observation] = [:]

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func observe(device: SavedDevice, status: HeaterStatus?) {
        let connected = status?.fresh == true
        let state = connected ? status?.state : nil
        let error = status?.completeTelemetry == true ? status?.errorName : nil
        let current = Observation(connected: connected, state: state, error: error)
        defer { previous[device.id] = current }
        guard let old = previous[device.id] else { return }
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
        guard UserDefaults.standard.bool(forKey: kind.key(for: device.id)) else { return }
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
