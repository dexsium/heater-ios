import SwiftUI

struct WiFiScanResponse: Decodable {
    let networks: [String]
    var visible: [String] {
        var seen = Set<String>()
        return networks.filter {
            (1...32).contains($0.utf8.count) && !$0.contains("\0") &&
                $0 != "Diesel-Pilot" && seen.insert($0).inserted
        }
    }
}

extension ModuleInfo {
    var firmwareDescription: String? {
        guard let version else { return nil }
        return firmwareBuild.map { "\(version) (сборка \($0))" } ?? version
    }

    var wifiProblem: String? {
        switch wifiError {
        case "no_ap": return "ESP32 не видит выбранную сеть. Проверьте, что роутер раздаёт Wi‑Fi 2,4 ГГц."
        case "auth": return "Не прошла авторизация Wi‑Fi. Проверьте пароль и режим защиты роутера."
        case "association": return "Роутер не принял подключение. Проверьте ограничения на подключение устройств."
        case "timeout": return "ESP32 не успела подключиться и получить IP. Проверьте сигнал и выдачу адресов на роутере."
        case "storage": return "Не удалось сохранить параметры в памяти модуля."
        default: return nil
        }
    }

    func connectionProblem(expectedID: String?, ssid: String) -> String? {
        if let expectedID, moduleID != expectedID { return "Найден другой модуль. Проверьте адрес." }
        if wifiState == "connecting" { return "ESP32 подключается к роутеру. Дождитесь получения IP." }
        if wifiState == "joined" { return "Роутер выдал адрес. Подключите iPhone к выбранной сети." }
        if let wifiProblem { return wifiProblem }
        guard wifiMode == "STA" else {
            return wifiMode == "AP"
                ? "ESP32 отвечает в сети Diesel-Pilot. Подключение к роутеру не подтверждено. Адрес 192.168.4.1 относится к точке настройки."
                : "Нет подтверждения подключения к домашней сети."
        }
        if let wifiSSID, !ssid.isEmpty, !wifiSSID.utf8.elementsEqual(ssid.utf8) {
            return "Модуль подключён к другой сети. Повторите настройку Wi‑Fi."
        }
        return nil
    }
}

enum ModuleWiFi {
    static let hotspot = "192.168.4.1"
    struct Target {
        let host: String
        let info: ModuleInfo
    }
    enum Failure: LocalizedError {
        case unreachable, mismatch, busy
        var errorDescription: String? {
            switch self {
            case .unreachable: return "Нет связи с ESP32. Подключите iPhone к Diesel-Pilot или к сети модуля и обновите список."
            case .mismatch: return "Ответил другой модуль. Проверьте сеть и адрес. Настройки не отправлены."
            case .busy: return "Модуль уже подключается к сети. Дождитесь результата."
            }
        }
    }
    static func bonjourName(_ id: String?) -> String? {
        guard let id, id.count == 12, id.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { return nil }
        return "dieselpilot-\(id.suffix(8).lowercased()).local"
    }
    static func resolve(api: any HeaterAPI, host: String, expectedID: String?) async throws -> Target {
        var hosts = [host]
        if expectedID != nil {
            if host != hotspot { hosts.append(hotspot) }
            if let mdns = bonjourName(expectedID), !hosts.contains(mdns) { hosts.append(mdns) }
        }
        var mismatch = false
        for address in hosts {
            try Task.checkCancellation()
            guard let info = try? await api.probe(host: address) else { continue }
            if let expectedID, info.moduleID != expectedID { mismatch = true; continue }
            if address == hotspot && host != hotspot && info.wifiMode != "AP" { continue }
            guard info.wifiMode == "STA" || info.wifiMode == "AP" else { continue }
            return Target(host: address, info: info)
        }
        try Task.checkCancellation()
        throw mismatch ? Failure.mismatch : Failure.unreachable
    }

    static func send(api: any HeaterAPI, host: String, expectedID: String?, ssid: String, password: String) async throws -> Target {
        let target = try await resolve(api: api, host: host, expectedID: expectedID)
        guard !["connecting", "joined"].contains(target.info.wifiState ?? "") else { throw Failure.busy }
        try Task.checkCancellation()
        try await api.configureWiFi(host: target.host, ssid: ssid, password: password,
                                    deviceName: target.info.hostname ?? "DieselPilot")
        return target
    }

    static func message(_ error: Error) -> String {
        switch error {
        case let failure as Failure: return failure.localizedDescription
        case CloudProvisioner.Failure.invalidWiFi:
            return "Проверьте длину имени сети и пароля Wi‑Fi."
        case CloudProvisioner.Failure.secureWiFiUnavailable:
            return "Не удалось начать защищённую настройку. Проверьте связь с ESP32. Пароль не отправлен."
        case CloudProvisioner.Failure.response:
            return "Модуль отклонил параметры Wi‑Fi. Повторите настройку."
        case CloudProvisioner.Failure.wifiDeliveryUnknown:
            return "Ответ на отправку потерян. Проверяем подключение без повторной отправки пароля."
        default: return "Не удалось подготовить защищённую передачу. Обновите список сетей и повторите попытку."
        }
    }
}

// Both the initial wizard and network change use the ESP32's 2.4 GHz radio.
struct WiFiNetworkPicker: View {
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.scenePhase) private var scenePhase
    let host: String
    let expectedID: String?
    var remembered: String? = nil
    @Binding var ssid: String
    @State private var networks: [String] = []
    @State private var scanning = false
    @State private var note: String?
    @State private var generation = 0
    @State private var expanded = false
    @State private var loadedGeneration: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if scanning { ProgressView("Поиск сетей Wi‑Fi…") }
            if let remembered, !remembered.isEmpty, remembered != "Diesel-Pilot", !networks.contains(remembered) {
                Button { ssid = remembered } label: {
                    Label("Ранее выбрана · \(remembered)", systemImage: "clock")
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
            }
            ForEach(expanded ? networks : Array(networks.prefix(4)), id: \.self) { network in
                Button { ssid = network; expanded = false } label: {
                    Label(network, systemImage: ssid == network ? "checkmark.circle.fill" : "wifi")
                        .frame(minHeight: 40)
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
            }
            if networks.count > 4 {
                Button(expanded ? "Свернуть список" : "Все сети (\(networks.count))") { expanded.toggle() }
            }
            if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
            Button("Обновить список сетей") { generation += 1 }
                .disabled(scanning)
        }
        .buttonStyle(.borderless)
        .task(id: generation) {
            guard loadedGeneration != generation else { return }
            await scan()
            if !Task.isCancelled { loadedGeneration = generation }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { generation += 1 }
        }
    }

    private func scan() async {
        scanning = true
        networks = []
        expanded = false
        note = nil
        defer { if !Task.isCancelled { scanning = false } }
        do {
            let target = try await ModuleWiFi.resolve(api: store.api, host: host, expectedID: expectedID)
            let data: Data
            do {
                data = try await store.api.request(host: target.host, path: "/api/wifi/networks", query: [], timeout: 15)
            } catch {
                guard !Task.isCancelled else { return }
                note = target.info.wifiScan == true
                    ? "ESP32 не завершила поиск. Обновите список через несколько секунд."
                    : "Список Wi‑Fi недоступен. Проверьте прошивку ESP32 или введите имя вручную."
                return
            }
            let result = try JSONDecoder().decode(WiFiScanResponse.self, from: data)
            guard !Task.isCancelled else { return }
            networks = result.visible
            if let prior = target.info.wifiSSID ?? remembered, let index = networks.firstIndex(of: prior) {
                let first = networks.remove(at: index)
                networks.insert(first, at: 0)
            }
            note = networks.isEmpty ? "Сети 2,4 ГГц не найдены. Обновите список или введите имя вручную." : nil
        } catch {
            guard !Task.isCancelled else { return }
            note = (error as? ModuleWiFi.Failure)?.localizedDescription ?? "Не удалось прочитать список сетей. Повторите поиск."
        }
    }
}
