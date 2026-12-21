import Foundation

struct SavedDevice: Codable, Identifiable {
    var id = UUID()
    var name: String
    var host: String
    var cloudDeviceID: String? = nil
    var cloudBaseURL: String? = nil
    var moduleID: String? = nil
    var moduleName: String? = nil
    var enteredSSID: String? = nil
    // Absent on all pre-0.23.0 cards, including the existing first heater.
    var parentCloudID: String? = nil
}

enum CloudDefaults {
    static let address = "https://heater-45-92-160-227.sslip.io:10444"
    // Migration only. The previous host is never used as a network fallback.
    static let legacyAddress = "https://heater-162-35-229-162.sslip.io:10444"
    static let previousAccounts = [legacyAddress, legacyAddress + "/",
        "https://162.35.229.162:10443", "https://162.35.229.162:10443/"]
    static func migrated(_ value: String) -> String {
        previousAccounts.contains(value) ? address : value
    }

    static func migrateDevices(_ devices: inout [SavedDevice]) -> Bool {
        var changed = false
        for index in devices.indices {
            guard let old = devices[index].cloudBaseURL, migrated(old) != old else { continue }
            devices[index].cloudBaseURL = address
            changed = true
        }
        return changed
    }
}

enum DeviceConnectionIssue: Error {
    case offline, ownerKey, server, enrollment

    var label: String {
        switch self {
        case .offline: return "Модуль недоступен"
        case .ownerKey: return "Нет доступа к ключу владельца"
        case .server: return "Нет связи с сервером"
        case .enrollment: return "Привязка не найдена"
        }
    }

    var explanation: String {
        switch self {
        case .offline: return "Сервер доступен. Пульт не в сети."
        case .ownerKey: return "Проверьте связку ключей и подпись приложения. Сбрасывать пульт не нужно."
        case .server: return "Проверьте интернет на iPhone. Состояние пульта пока неизвестно."
        case .enrollment: return "Пульт не найден в этой учётной записи. Проверьте доступ владельца."
        }
    }
}
