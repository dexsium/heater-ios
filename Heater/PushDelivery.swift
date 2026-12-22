import UIKit
import Combine
import UserNotifications
import CryptoKit

@MainActor final class NotificationDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushDelivery.shared.registrationFinished(deviceToken.map { String(format: "%02x", $0) }.joined())
    }
    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        PushDelivery.shared.registrationFinished(nil)
    }
}

struct PushPermission {
    let authorization: UNAuthorizationStatus
    let alerts, lockScreen, sound, summary: UNNotificationSetting

    var canNotify: Bool {
        authorization == .authorized || authorization == .provisional || authorization == .ephemeral
    }

    var label: String {
        switch authorization {
        case .notDetermined: return "Разрешение не запрошено"
        case .denied: return "Запрещены"
        case .provisional: return "Тихие уведомления"
        case .ephemeral: return "Временно разрешены"
        case .authorized: return "Разрешены"
        @unknown default: return "Неизвестно"
        }
    }

    static func read() async -> Self {
        let value = await UNUserNotificationCenter.current().notificationSettings()
        return Self(authorization: value.authorizationStatus, alerts: value.alertSetting,
                    lockScreen: value.lockScreenSetting, sound: value.soundSetting,
                    summary: value.scheduledDeliverySetting)
    }
}

enum PushSubscription: Equatable {
    case disabled, paused, incompatible, subscribe, unsubscribe

    static func action(selected: Bool, wasActive: Bool, compatible: Bool, allowed: Bool) -> Self {
        if !selected && !wasActive { return .disabled }
        guard compatible else { return .incompatible }
        if selected && allowed { return .subscribe }
        if wasActive { return .unsubscribe }
        return .paused
    }
}

enum PushCheck: Equatable {
    case checking, scheduled, busy, unavailable, unregistered, failed

    init(result: String) {
        switch result {
        case "scheduled": self = .scheduled
        case "busy": self = .busy
        case "unavailable": self = .unavailable
        case "unregistered": self = .unregistered
        default: self = .failed
        }
    }

    var message: String {
        switch self {
        case .checking: return "Проверяем подписку…"
        case .scheduled: return "Сверните приложение. Сервер запланировал тестовое уведомление через 12 секунд."
        case .busy: return "Проверка доступна раз в минуту. Повторите позже."
        case .unavailable: return "Отправка через Apple сейчас недоступна на сервере."
        case .unregistered: return "Сервер не нашёл подписку этого iPhone. Синхронизируйте настройки."
        case .failed: return "Не удалось подтвердить проверку. Проверьте разрешение iPhone и состояние подписки."
        }
    }
}

@MainActor final class PushDelivery: ObservableObject {
    static let shared = PushDelivery()
    @Published private(set) var permission: PushPermission?
    @Published private(set) var permissionError: String?
    @Published private(set) var registered: Set<UUID> = []
    @Published private(set) var details: [UUID: String] = [:]
    @Published private(set) var checks: [UUID: PushCheck] = [:]
    private weak var store: HeaterStore?
    private var token: String?
    private var registration: Task<String?, Never>?
    private var registrationReply: CheckedContinuation<String?, Never>?
    private var syncing: [UUID: Task<Void, Never>] = [:]
    private var queued: Set<UUID> = []
    private var saves = 0
    private var background = UIBackgroundTaskIdentifier.invalid
    private var installation: String {
        if let value = UserDefaults.standard.string(forKey: "push.installation") { return value }
        let value = UUID().uuidString
        UserDefaults.standard.set(value, forKey: "push.installation")
        return value
    }
    func kinds(_ id: UUID, defaults: UserDefaults = .standard) -> [String] {
        NoticeKind.allCases.filter { defaults.bool(forKey: $0.key(for: id)) }.map(\.rawValue)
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
    func activate(_ store: HeaterStore) {
        self.store = store
        token = nil
        checks = checks.filter { $0.value == .checking }
        Task {
            await refreshPermission()
            syncAll(store)
        }
    }

    func refreshPermission(request: Bool = false) async {
        var current = await PushPermission.read()
        if request && current.authorization == .notDetermined {
            do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                permissionError = nil
            } catch {
                permissionError = "Не удалось запросить разрешение iPhone. Выбор событий сохранён."
            }
            current = await PushPermission.read()
        }
        if current.authorization != .notDetermined { permissionError = nil }
        permission = current
    }

    func set(_ kind: NoticeKind, enabled: Bool, for device: SavedDevice, store: HeaterStore) {
        // Persist intent before the permission sheet can interrupt or dismiss the settings view.
        UserDefaults.standard.set(enabled, forKey: kind.key(for: device.id))
        checks[device.id] = nil
        save(device, store: store, request: enabled)
    }

    func save(_ device: SavedDevice, store: HeaterStore, request: Bool) {
        finishInBackground { [self] in
            await refreshPermission(request: request)
            if device.cloudDeviceID != nil { await sync(device, store: store) }
        }
    }

    private func finishInBackground(_ operation: @escaping @MainActor () async -> Void) {
        saves += 1
        if background == .invalid {
            background = UIApplication.shared.beginBackgroundTask(withName: "Save notification preferences") { [weak self] in
                Task { @MainActor in self?.endBackgroundSave() }
            }
        }
        // The task belongs to the delivery service, not to the lifetime of a SwiftUI view.
        Task {
            defer {
                saves -= 1
                if saves == 0 { endBackgroundSave() }
            }
            await operation()
        }
    }

    private func endBackgroundSave() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    func registrationFinished(_ value: String?) {
        let changed = token != value
        token = value
        if let reply = registrationReply {
            registrationReply = nil
            reply.resume(returning: value)
        } else if changed, value != nil, let store {
            // APNs may rotate a token or answer after a timeout.
            syncAll(store)
        }
    }

    private func currentToken() async -> String? {
        if let token { return token }
        if let registration { return await registration.value }
        // All cards share a single APNs registration and one retry.
        let task = Task<String?, Never> {
            defer { registration = nil }
            for attempt in 0...1 {
                if attempt == 1 { try? await Task.sleep(for: .seconds(1)) }
                if let token { return token }
                let timeout = Task {
                    do { try await Task.sleep(for: .seconds(5)) } catch { return }
                    self.registrationFinished(nil)
                }
                let result: String? = await withCheckedContinuation { reply in
                    registrationReply = reply
                    UIApplication.shared.registerForRemoteNotifications()
                }
                timeout.cancel()
                if let result { return result }
            }
            return nil
        }
        registration = task
        return await task.value
    }

    func sync(_ device: SavedDevice, store: HeaterStore) async {
        let id = device.id
        if let job = syncing[id] {
            queued.insert(id)
            await job.value
            return
        }
        let job = Task {
            defer { syncing[id] = nil }
            repeat {
                queued.remove(id)
                await syncOnce(device, store: store)
            } while queued.contains(id)
        }
        syncing[id] = job
        await job.value
    }

    private func syncOnce(_ device: SavedDevice, store: HeaterStore) async {
        let id = device.id
        let selected = kinds(id)
        let previous = "push.active.\(id)"
        let action = PushSubscription.action(selected: !selected.isEmpty, wasActive: UserDefaults.standard.bool(forKey: previous),
                                             compatible: Self.compatible, allowed: permission?.canNotify == true)
        let enabled: [String]
        let deviceToken: String
        switch action {
        case .disabled, .paused, .incompatible:
            registered.remove(id)
            if action == .disabled { details[id] = "События для iPhone не выбраны." }
            if action == .paused { details[id] = "Подписка приостановлена до разрешения iPhone. Выбор сохранён." }
            if action == .incompatible { details[id] = "Подпись этой сборки не поддерживает доставку через Apple." }
            return
        case .unsubscribe:
            enabled = []
            deviceToken = ""
        case .subscribe:
            if token == nil { details[id] = "Ждём регистрацию iPhone в Apple…" }
            guard let value = await currentToken() else {
                registered.remove(id)
                details[id] = "Apple не подтвердила регистрацию iPhone. Проверьте связь и повторите синхронизацию."
                return
            }
            deviceToken = value
            enabled = selected
        }
        guard !queued.contains(id) else { return }
        details[id] = "Синхронизация с сервером…"
        do {
            guard let (client, cloudID) = try store.cloudClient(for: device, unsubscribing: enabled.isEmpty) else {
                throw CloudClient.Failure.invalidDevice
            }
            // Persist before the POST in case its reply is lost. Empty kinds remove the subscription.
            UserDefaults.standard.set(true, forKey: previous)
            let reply = try await Self.sendSubscription {
                guard !self.queued.contains(id) else { throw CancellationError() }
                return try await client.notices(deviceID: cloudID, installation: self.installation,
                                                token: deviceToken, kinds: enabled, name: device.name)
            }
            if enabled.isEmpty && reply.result == "disabled" {
                UserDefaults.standard.removeObject(forKey: previous)
                registered.remove(id)
                details[id] = selected.isEmpty ? "Подписка отключена." : "Подписка приостановлена. Выбор событий сохранён."
            } else if !enabled.isEmpty && reply.result == "registered" {
                registered.insert(id)
                details[id] = "Сервер принял подписку. Доставка на iPhone не проверена."
            } else {
                registered.remove(id)
                details[id] = reply.result == "unavailable" ? PushCheck.unavailable.message : "Сервер не подтвердил подписку."
            }
        } catch {
            registered.remove(id)
            details[id] = enabled.isEmpty ? "Сервер не подтвердил отключение подписки." : "Сервер не подтвердил подписку."
        }
    }

    // Only the idempotent preference update is safe to repeat automatically.
    static func sendSubscription(retryDelay: Duration = .seconds(2),
                                 send: @MainActor () async throws -> CloudPowerResponse) async throws -> CloudPowerResponse {
        do { return try await send() }
        catch {
            if let network = error as? URLError {
                guard [.timedOut, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost,
                       .notConnectedToInternet, .dnsLookupFailed].contains(network.code) else { throw error }
            } else {
                // CloudClient maps temporary HTTP failures to this case.
                guard let failure = error as? CloudClient.Failure, case .response = failure else { throw error }
            }
            try await Task.sleep(for: retryDelay)
            return try await send()
        }
    }

    private func syncAll(_ store: HeaterStore) {
        for device in store.devices where device.cloudDeviceID != nil {
            Task { await sync(device, store: store) }
        }
    }

    func test(_ device: SavedDevice, store: HeaterStore) {
        let id = device.id
        guard checks[id] != .checking, !kinds(id).isEmpty, Self.compatible else { return }
        checks[id] = .checking
        finishInBackground { [self] in
            await refreshPermission(request: true)
            await sync(device, store: store)
            do {
                guard permission?.canNotify == true, registered.contains(id), let token,
                      !kinds(id).isEmpty, checks[id] == .checking,
                      let (client, cloudID) = try store.cloudClient(for: device) else {
                    if checks[id] == .checking { checks[id] = .failed }
                    return
                }
                let reply = try await client.testNotice(deviceID: cloudID, installation: installation, token: token)
                guard checks[id] == .checking else { return }
                let result = PushCheck(result: reply.result)
                checks[id] = result
                if result == .unavailable || result == .unregistered {
                    registered.remove(id)
                    details[id] = result.message
                }
            } catch {
                if checks[id] == .checking { checks[id] = .failed }
            }
        }
    }
}
