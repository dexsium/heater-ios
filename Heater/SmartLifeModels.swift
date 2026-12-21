import Foundation
import CommonCrypto
import CryptoKit

// A personal project is linked to an existing Smart Life user in Tuya's console.
// The app never accepts a user-supplied host, an arbitrary endpoint or a command.
enum SmartLifeRegion: String, CaseIterable, Codable, Sendable {
    case centralEurope, westernEurope, westernUS, easternUS, china, india, singapore

    var host: String {
        switch self {
        case .centralEurope: return "openapi.tuyaeu.com"
        case .westernEurope: return "openapi-weaz.tuyaeu.com"
        case .westernUS: return "openapi.tuyaus.com"
        case .easternUS: return "openapi-ueaz.tuyaus.com"
        case .china: return "openapi.tuyacn.com"
        case .india: return "openapi.tuyain.com"
        case .singapore: return "openapi-sg.iotbing.com"
        }
    }

    var title: String {
        switch self {
        case .centralEurope: return "Central Europe"
        case .westernEurope: return "Western Europe"
        case .westernUS: return "Western America"
        case .easternUS: return "Eastern America"
        case .china: return "China"
        case .india: return "India"
        case .singapore: return "Singapore"
        }
    }
}

struct SmartLifeAccount: Codable, Equatable, Sendable {
    let region: SmartLifeRegion
    let clientID: String
    let secret: String
    let uid: String

    var isValid: Bool { validationError == nil }

    var validationError: String? {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        for (name, value) in [("Client ID", clientID), ("UID", uid)] {
            if !(1...128).contains(value.utf8.count) || !value.unicodeScalars.allSatisfy(safe.contains) {
                return "Проверьте поле \(name). Скопируйте значение без подписи и пробелов."
            }
        }
        if ["***", "•••", "●●●", "＊＊＊"].contains(where: { secret.contains($0) }) {
            return "Вместо Client Secret вставлены скрывающие его символы. Используйте кнопку копирования в Overview."
        }
        guard (1...256).contains(secret.utf8.count), secret.utf8.allSatisfy({ (33...126).contains($0) }) else {
            return "Проверьте поле Client Secret. Возможны пробелы или невидимые символы."
        }
        return nil
    }
}

// Intentionally has no ESP32 identity, channel or control methods.
struct SmartLifeDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let category: String
    let online: Bool?
    let productName: String?
    let status: [SmartLifeStatus]

    var displayName: String {
        if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return name }
        if let productName, !productName.isEmpty { return productName }
        return "Устройство Smart Life"
    }

    var symbol: String {
        switch category.lowercased() {
        case "wsdcg", "wk", "wkf", "wsdcgq": return "thermometer.medium"
        case "cz", "pc", "cwwsq": return "powerplug"
        case "kg", "wxkg", "dlq": return "switch.2"
        case "dj", "dd", "xdd", "fwd": return "lightbulb"
        case "mcs": return "door.left.hand.closed"
        case "ms": return "lock"
        case "pir": return "sensor"
        case "sp": return "video"
        case "sj": return "drop"
        case "wg", "zigbee": return "network"
        default: return "square.grid.2x2"
        }
    }
}

protocol SmartLifeServing: Sendable {
    func devices() async throws -> [SmartLifeDevice]
    func status(id: String) async throws -> [SmartLifeStatus]
    func specifications(id: String) async throws -> [SmartLifeSpecification]
}

// Local desktop transfer. The QR contains only the salt, nonce, ciphertext
// and authentication tag. The separately displayed digits never enter Tuya.
enum SmartLifeTransfer {
    enum Issue: LocalizedError {
        case format, digits, unlock, expired, clock, account

        var errorDescription: String? {
            switch self {
            case .format: return "Сканируйте код из окна переноса Smart Life на компьютере."
            case .digits: return "Введите все 20 цифр, включая нули в начале."
            case .unlock: return "Не удалось открыть данные. Сверьте цифры с тем же окном на компьютере."
            case .expired: return "Срок переноса истёк. Создайте новый QR-код на компьютере."
            case .clock: return "Проверьте время на телефоне и компьютере."
            case .account: return "В коде нет подходящих данных проекта Smart Life."
            }
        }
    }

    private struct Contents: Decodable {
        let region, clientID, secret, uid: String
        let expires: Int64
    }

    static func open(_ input: String, digits: String, now: Date = Date()) throws -> SmartLifeAccount {
        guard input.hasPrefix("HSL1."), input.utf8.count <= 2048,
              let data = Data(base64Encoded: String(input.dropFirst(5))),
              data.count > 16 + 12 + 16 else { throw Issue.format }
        guard digits.utf8.count == 20,
              digits.utf8.allSatisfy({ (48...57).contains($0) }) else { throw Issue.digits }
        let salt = [UInt8](data.prefix(16))
        var bytes = [UInt8](repeating: 0, count: 32)
        defer { for index in bytes.indices { bytes[index] = 0 } }
        let status = digits.withCString { password in
            CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), password, 20, salt, salt.count,
                                  CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &bytes, 32)
        }
        guard status == 0 else { throw Issue.unlock }
        var plain: Data
        do {
            let box = try AES.GCM.SealedBox(combined: Data(data.dropFirst(16)))
            plain = try AES.GCM.open(box, using: SymmetricKey(data: bytes), authenticating: Data("HSL1".utf8))
        } catch { throw Issue.unlock }
        defer { plain.resetBytes(in: 0..<plain.count) }
        guard let item = try? JSONDecoder().decode(Contents.self, from: plain),
              item.region == SmartLifeRegion.centralEurope.rawValue else { throw Issue.account }
        let remaining = TimeInterval(item.expires) - now.timeIntervalSince1970
        guard remaining > 0 else { throw Issue.expired }
        guard remaining <= 330 else { throw Issue.clock }
        let account = SmartLifeAccount(region: .centralEurope, clientID: item.clientID, secret: item.secret, uid: item.uid)
        guard account.isValid else { throw Issue.account }
        return account
    }
}
