import Foundation
import CommonCrypto
import CryptoKit

// A personal project is linked to an existing Smart Life user in Tuya's console.
// Hosts and supported device operations are fixed by the app.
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
        case .centralEurope: return "Центральная Европа"
        case .westernEurope: return "Западная Европа"
        case .westernUS: return "Западная Америка"
        case .easternUS: return "Восточная Америка"
        case .china: return "Китай"
        case .india: return "Индия"
        case .singapore: return "Сингапур"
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

// Manufacturer metadata can be returned in Chinese regardless of the phone's locale.
// Format only at the UI boundary. Raw codes and values still identify the readings.
enum SmartLifeRussian {
    static func hasHan(_ text: String) -> Bool {
        text.unicodeScalars.contains {
            switch $0.value {
            case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
                 0x20000...0x2FFFF, 0x30000...0x323AF: return true
            default: return false
            }
        }
    }

    static func hasRussian(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) }
    }

    // Work on complete words, not substrings: e.g. a socket and a socket switch
    // are not interchangeable. Keep recognizable model numbers and room suffixes.
    static func standardProduct(_ text: String) -> String? { products[text.lowercased()] }

    static func product(_ text: String) -> String? {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        if let translated = standardProduct(clean) { return translated }
        let pieces = clean.split(whereSeparator: { $0.isWhitespace })
        let localized = pieces.map { products[$0.lowercased()] ?? String($0) }.joined(separator: " ")
        if hasHan(localized) { return nil }
        return localized
    }

    private static let products = [
        "温湿度传感器": "Датчик температуры и влажности", "温湿度计": "Термогигрометр",
        "温湿度": "Температура и влажность", "温度传感器": "Датчик температуры",
        "温控器": "Термостат", "智能温控器": "Умный термостат", "温控阀": "Термостатический клапан",
        "插座": "Розетка", "智能插座": "Умная розетка", "计量插座": "Розетка с измерением мощности",
        "智能开关": "Умный выключатель", "开关": "Выключатель", "断路器": "Автоматический выключатель",
        "智能断路器": "Умный автоматический выключатель", "电表": "Электросчётчик",
        "门磁": "Датчик открытия", "门磁传感器": "Датчик открытия", "人体传感器": "Датчик движения",
        "水浸传感器": "Датчик протечки", "烟雾报警器": "Датчик дыма", "网关": "Шлюз",
        "摄像头": "Камера", "智能灯泡": "Умная лампа", "智能灯": "Умный светильник",
        "temperature humidity sensor": "Датчик температуры и влажности",
        "temperature and humidity": "Температура и влажность",
        "temperature & humidity": "Температура и влажность",
        "temperature and humidity sensor": "Датчик температуры и влажности",
        "temperature & humidity sensor": "Датчик температуры и влажности", "thermostat": "Термостат",
        "smart plug": "Умная розетка", "smart socket": "Умная розетка", "socket": "Розетка",
        "smart switch": "Умный выключатель", "switch": "Выключатель", "sensor": "Датчик",
        "door sensor": "Датчик открытия", "motion sensor": "Датчик движения", "camera": "Камера"
    ]
}

// Imported devices are independent of every ESP32 and heater channel.
struct SmartLifeDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let category: String
    let online: Bool?
    let productName: String?
    let status: [SmartLifeStatus]

    // Keep the account's original names in the catalog, including user-defined names.
    var displayName: String {
        let custom = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty && !SmartLifeRussian.hasHan(custom) &&
            (productName == nil || custom != productName) {
            return SmartLifeRussian.standardProduct(custom) ?? custom
        }
        return SmartLifeRussian.product(custom) ?? displayProductName ?? displayCategory ?? "Устройство Smart Life"
    }

    var isPlug: Bool { category.lowercased() == "cz" }

    var displayProductName: String? { productName.flatMap(SmartLifeRussian.product) }

    var displayCategory: String? {
        switch category.lowercased() {
        case "wsdcg", "wsdcgq": return "Датчик температуры и влажности"
        case "wk": return "Термостат"
        case "wkf": return "Термостатический клапан"
        case "cz": return "Розетка"
        case "pc": return "Сетевой фильтр"
        case "kg", "wxkg": return "Выключатель"
        case "dlq": return "Автоматический выключатель"
        case "dj", "dd", "xdd", "fwd": return "Освещение"
        case "mcs": return "Датчик открытия"
        case "ms": return "Замок"
        case "pir": return "Датчик движения"
        case "sp": return "Камера"
        case "sj": return "Датчик протечки"
        case "wg", "zigbee": return "Шлюз"
        default: return nil
        }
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
    func plugSchema(id: String) async throws -> SmartLifePlugSchema
    func sendPlug(id: String, command: SmartLifePlugCommand) async throws
    func sensorSchema(id: String) async throws -> SmartLifePlugSchema
    func sendSensor(id: String, command: SmartLifePlugCommand) async throws
    func plugEnergy(id: String, period: SmartLifeEnergyPeriod, start: String, end: String) async throws -> [String: Double]
}

extension SmartLifeServing {
    func sensorSchema(id: String) async throws -> SmartLifePlugSchema {
        SmartLifePlugSchema(status: try await specifications(id: id), functions: [])
    }
    func sendSensor(id: String, command: SmartLifePlugCommand) async throws {
        throw URLError(.unsupportedURL)
    }
    func plugSchema(id: String) async throws -> SmartLifePlugSchema {
        SmartLifePlugSchema(status: try await specifications(id: id), functions: [])
    }
    func sendPlug(id: String, command: SmartLifePlugCommand) async throws {
        throw URLError(.unsupportedURL)
    }
    func plugEnergy(id: String, period: SmartLifeEnergyPeriod, start: String, end: String) async throws -> [String: Double] {
        throw URLError(.unsupportedURL)
    }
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
