import Foundation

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

    var isValid: Bool {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")
        return [clientID, uid].allSatisfy {
            (1...128).contains($0.utf8.count) && $0.unicodeScalars.allSatisfy(safe.contains)
        } && (1...256).contains(secret.utf8.count) && secret.utf8.allSatisfy { (33...126).contains($0) }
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
