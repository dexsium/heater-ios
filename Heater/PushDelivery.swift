import UIKit
import Combine
import UserNotifications
import CryptoKit

@MainActor final class NotificationDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushDelivery.shared.token = deviceToken.map { String(format: "%02x", $0) }.joined()
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushDelivery.shared.failed = true
    }
}

@MainActor final class PushDelivery: ObservableObject {
    static let shared = PushDelivery()
    @Published var token = ""
    @Published var failed = false
    @Published private(set) var registered: Set<UUID> = []
    @Published private(set) var details: [UUID: String] = [:]
    private var syncing: Set<UUID> = []
    private var queued: Set<UUID> = []
    private var installation: String {
        if let value = UserDefaults.standard.string(forKey: "push.installation") { return value }
        let value = UUID().uuidString
        UserDefaults.standard.set(value, forKey: "push.installation")
        return value
    }
    func kinds(_ id: UUID) -> [String] {
        NoticeKind.allCases.filter { UserDefaults.standard.bool(forKey: $0.key(for: id)) }.map(\.rawValue)
    }
    // A re-signed build may belong to a different APNs topic or Apple team.
    // Avoid uploading a token for that build to the original provider.
    static let compatible: Bool = {
        guard Bundle.main.bundleIdentifier == "ru.heater.ios" else { return false }
        guard let profile = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") else { return true }
        guard let blob = try? Data(contentsOf: profile),
              let start = blob.range(of: Data("<?xml".utf8)),
              let end = blob.range(of: Data("</plist>".utf8)), start.lowerBound < end.upperBound,
              let data = try? PropertyListSerialization.propertyList(from: blob.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any],
              let teams = data["TeamIdentifier"] as? [String], let team = teams.first,
              let rights = data["Entitlements"] as? [String: Any],
              rights["aps-environment"] as? String == "production",
              rights["application-identifier"] as? String == team + ".ru.heater.ios" else { return false }
        return SHA256.hash(data: Data(team.utf8)).map { String(format: "%02x", $0) }.joined() ==
            "2c9e5ddeab8515fc5d6c1646e89e1c72431d0eb5f585a38bef15dd864d26fcb9"
    }()
    func registerIfNeeded(_ devices: [SavedDevice]) {
        guard devices.contains(where: { $0.cloudDeviceID != nil && !kinds($0.id).isEmpty }) else { return }
        failed = false
        UIApplication.shared.registerForRemoteNotifications()
    }
    func sync(_ device: SavedDevice, store: HeaterStore) async {
        let id = device.id
        guard Self.compatible else {
            registered.remove(id)
            details[id] = "Для этой подписи доступны уведомления внутри приложения. Пропущенные события загружаются при открытии."
            return
        }
        guard syncing.insert(id).inserted else { queued.insert(id); return }
        defer { syncing.remove(id) }
        repeat {
            queued.remove(id)
            let enabled = kinds(id)
            let previous = "push.active.\(id)"
            if enabled.isEmpty && !UserDefaults.standard.bool(forKey: previous) { return }
            if token.isEmpty && !enabled.isEmpty {
                details[id] = "Ждём регистрацию iPhone в Apple"
                registerIfNeeded([device])
                return
            }
            do {
                guard let (client, cloudID) = try store.cloudClient(for: device, unsubscribing: enabled.isEmpty) else { return }
                // Retry unsubscription on the next launch after a lost response.
                UserDefaults.standard.set(true, forKey: previous)
                let reply = try await client.notices(deviceID: cloudID, installation: installation,
                    token: token, kinds: enabled, name: device.name)
                if enabled.isEmpty {
                    UserDefaults.standard.removeObject(forKey: previous)
                    registered.remove(id)
                    details[id] = "Уведомления выключены"
                } else if reply.result == "registered" {
                    registered.insert(id)
                    details[id] = "Доставка через Apple подключена"
                } else {
                    registered.remove(id)
                    details[id] = "Сервер пока не подключён к Apple. Доступны локальные уведомления."
                }
            } catch {
                registered.remove(id)
                details[id] = "Сервер не подтвердил настройки уведомлений."
            }
        } while queued.contains(id)
    }
    func syncAll(_ store: HeaterStore) async {
        for device in store.devices where device.cloudDeviceID != nil { await sync(device, store: store) }
    }
}
