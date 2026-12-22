import Foundation
import CryptoKit

enum FactoryReset {
    struct Message: Codable {
        let module_id: String
        let device_id: String
        let nonce: String
        var receipt: String? = nil
        var authorization: String? = nil

        func matches(moduleID: String, cloudID: String?) -> Bool {
            module_id == moduleID && module_id.utf8.count == 12 &&
            module_id.allSatisfy { $0.isASCII && $0.isHexDigit } &&
            (cloudID.map { $0 == device_id } ?? (UUID(uuidString: device_id) != nil)) &&
            nonce.utf8.count == 32 && nonce.allSatisfy { $0.isASCII && $0.isHexDigit } &&
            authorization == nil
        }

        func mac(_ purpose: String, key: String) -> String {
            let bytes = Data("heater-reset-v1|\(purpose)|\(module_id)|\(device_id)|\(nonce)".utf8)
            let secret = SymmetricKey(data: SHA256.hash(data: Data(key.utf8)))
            return HMAC<SHA256>.authenticationCode(for: bytes, using: secret)
                .map { String(format: "%02x", $0) }.joined()
        }
    }

    struct Authorization: Decodable {
        let result: String
        let authorization: String?
    }

    enum Failure: LocalizedError {
        case unavailable, wrongDevice, unsafe, noKey, server, unknown, incomplete, busy
        var errorDescription: String? {
            switch self {
            case .unavailable: return "Подключите iPhone к сети модуля. Для полного сброса нужна прошивка ESP32 с поддержкой сброса."
            case .wrongDevice: return "Идентификатор модуля или его привязка не совпадает. Сброс отменён."
            case .unsafe: return "Дождитесь полного выключения отопителя и свежего ответа по радио. Для модуля без радиопривязки ответ не требуется."
            case .noKey: return "На этом iPhone нет ключа сброса. Используйте телефон, на котором настраивали модуль."
            case .server: return "Сервер не подтвердил права на сброс. Проверьте интернет и поддержку сброса на сервере."
            case .unknown: return "Нет подтверждения от ESP32. Если появилась сеть Diesel-Pilot, подключитесь к ней и повторите проверку."
            case .incomplete: return "Сервер ещё не подтвердил отвязку. Подключитесь к интернету и повторите. Запись сохранена."
            case .busy: return "Дождитесь завершения текущего действия."
            }
        }
    }

    static func localAccount(_ id: String) -> String { "pending:local-reset:\(id)" }

    static func exchange(host: String, step: String, message: Message? = nil) async throws -> Message {
        let data = try await CloudProvisioner.request(moduleHost: host, path: "/api/reset/\(step)",
            method: "POST", body: try message.map { try JSONEncoder().encode($0) } ?? Data("{}".utf8))
        if let reply = try? JSONDecoder().decode(Message.self, from: data) { return reply }
        let result = try JSONDecoder().decode(Authorization.self, from: data).result
        switch result {
        case "unsafe": throw Failure.unsafe
        case "busy": throw Failure.busy
        case "no_key": throw Failure.noKey
        default: throw Failure.unavailable
        }
    }

    static func perform(device: SavedDevice, api: any HeaterAPI, cloud: CloudClient?) async throws {
        guard !device.isSecond, let moduleID = device.moduleID, !moduleID.isEmpty else { throw Failure.wrongDevice }
        let cloudID = device.cloudDeviceID
        guard (cloudID == nil) == (cloud == nil) else { throw Failure.noKey }
        let cache = "pending:reset-receipt:\(device.id.uuidString)"
        // Retry only the server step when the board has already erased its settings.
        if let cloud, let text = try CloudTokenStore.load(account: cache),
           let saved = try? JSONDecoder().decode(Message.self, from: Data(text.utf8)),
           saved.matches(moduleID: moduleID, cloudID: cloudID), saved.receipt != nil {
            try await complete(saved, cloud: cloud, cache: cache)
            return
        }
        guard let target = try? await ModuleWiFi.resolve(api: api, host: device.host, expectedID: moduleID)
        else { throw Failure.unavailable }
        guard target.info.singleHeaterOnly else { throw Failure.unsafe }
        let start: Message
        do { start = try await exchange(host: target.host, step: "start") }
        catch let failure as Failure { throw failure }
        catch { throw Failure.unavailable }
        guard start.matches(moduleID: moduleID, cloudID: cloudID) else { throw Failure.wrongDevice }
        var receipt = start
        var localKey: String?
        if cloud == nil {
            localKey = try CloudTokenStore.load(account: localAccount(start.device_id))
            if localKey == nil { throw Failure.noKey }
        }
        if start.receipt == nil {
            var command = start
            if let cloud {
                guard let permit = try? await cloud.authorizeReset(start) else { throw Failure.server }
                if permit.result == "busy" { throw Failure.busy }
                guard permit.result == "authorized", let proof = permit.authorization,
                      proof.utf8.count == 64 else { throw Failure.server }
                command.authorization = proof
            } else if let localKey {
                command.authorization = start.mac("authorize", key: localKey)
            }
            try Task.checkCancellation()
            do { receipt = try await exchange(host: target.host, step: "confirm", message: command) }
            catch let failure as Failure { throw failure }
            catch { throw Failure.unknown }
        }
        guard receipt.matches(moduleID: moduleID, cloudID: cloudID),
              receipt.device_id == start.device_id, receipt.nonce == start.nonce,
              let proof = receipt.receipt, proof.count == 64,
              proof.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw Failure.unknown }
        if let cloud {
            let encoded = try JSONEncoder().encode(receipt)
            try? CloudTokenStore.save(String(decoding: encoded, as: UTF8.self), account: cache)
            try await complete(receipt, cloud: cloud, cache: cache)
        } else {
            guard let localKey, proof == receipt.mac("done", key: localKey) else { throw Failure.unknown }
            try? CloudTokenStore.remove(account: localAccount(receipt.device_id))
        }
    }

    private static func complete(_ receipt: Message, cloud: CloudClient, cache: String) async throws {
        guard let result = try? await cloud.completeReset(receipt) else { throw Failure.incomplete }
        if result.result == "invalid" {
            try? CloudTokenStore.remove(account: cache)
            throw Failure.unknown
        }
        guard result.result == "reset" else { throw Failure.incomplete }
        try? CloudTokenStore.remove(account: cache)
    }
}

extension HeaterStore {
    func rebootSingle(_ device: SavedDevice) async throws {
        guard !busy, !device.isSecond, !hasChildren(device),
              let module = device.moduleID, ModuleWiFi.bonjourName(module) != nil,
              devices.contains(where: { $0.sameAddress(as: device) }) else { throw FactoryReset.Failure.busy }
        busy = true
        defer { busy = false }
        let target = try await ModuleWiFi.resolve(api: api, host: device.host, expectedID: module)
        guard target.info.singleHeaterOnly else { throw FactoryReset.Failure.unsafe }
        let current = try await api.status(host: target.host)
        try Task.checkCancellation()
        guard current.fresh, current.state == "OFF", !hasChildren(device),
              devices.contains(where: { $0.sameAddress(as: device) }) else { throw FactoryReset.Failure.unsafe }
        _ = try await api.request(host: target.host, path: "/api/reboot", query: [], timeout: 10)
    }

    func resetDevice(_ device: SavedDevice) async throws {
        guard !device.isSecond, !hasChildren(device), !busy, devices.contains(where: { $0.sameAddress(as: device) }) else { throw FactoryReset.Failure.busy }
        busy = true
        defer { busy = false }
        let cloud = try cloudClient(for: device)?.0
        try await FactoryReset.perform(device: device, api: api, cloud: cloud)
        if let address = device.cloudBaseURL, let module = device.moduleID {
            try? PendingCloudRegistrationStore.remove(address: address, moduleID: module)
        }
        removeFromPhone(device.id)
    }

    func removeFromPhone(_ id: UUID) {
        if let parent = devices.first(where: { $0.id == id }), !parent.isSecond {
            for child in children(of: parent) { removeFromPhone(child.id) }
        }
        if let device = devices.first(where: { $0.id == id }), let cloudID = device.cloudDeviceID {
            try? CloudTokenStore.remove(account: LANSession.account(cloudID))
            Task { await PushDelivery.shared.sync(device, store: self) }
        }
        NotificationInbox.shared.remove(id)
        devices.removeAll { $0.id == id }
        for kind in NoticeKind.allCases { UserDefaults.standard.removeObject(forKey: kind.key(for: id)) }
        status = nil
        moduleOnline = false
    }
}

private extension ModuleInfo {
    var singleHeaterOnly: Bool {
        guard secondPaired != true, (heaterCount ?? 0) <= 1, heaterRegistryValid != false else { return false }
        if (firmwareBuild ?? 0) >= 48 {
            return heaterRegistryValid == true && (heaterCount == 0 || heaterCount == 1) && secondPaired == false
        }
        return (firmwareBuild ?? 0) < 44 || secondPaired == false
    }
}
