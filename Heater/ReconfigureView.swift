import SwiftUI

struct ReconfigureView: View {
    @EnvironmentObject private var store: HeaterStore
    @StateObject private var discovery = ModuleDiscovery()
    @Environment(\.dismiss) private var dismiss
    let deviceID: UUID
    @State private var ssid = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var newHost = ""
    @State private var sending = false
    @State private var sent = false
    @State private var matched = false
    @State private var issue: String?
    private var device: SavedDevice? { store.devices.first { $0.id == deviceID } }

    var body: some View {
        Form {
            if !sent {
                Section("Домашняя сеть 2,4 ГГц") {
                    TextField("Имя сети Wi‑Fi", text: $ssid).textInputAutocapitalization(.never).autocorrectionDisabled()
                    HStack {
                        Group {
                            if showPassword { TextField("Пароль", text: $password) }
                            else { SecureField("Пароль", text: $password) }
                        }.textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button { showPassword.toggle() } label: { Image(systemName: showPassword ? "eye.slash" : "eye") }
                            .accessibilityLabel(showPassword ? "Скрыть пароль" : "Показать пароль")
                    }
                }
                Section {
                    Text("Выполняйте настройку в доверенной локальной сети.").font(.footnote).foregroundStyle(.secondary)
                    Text("Если модуль недоступен в домашней сети, подключите iPhone к сети Diesel-Pilot и повторите настройку.").font(.footnote).foregroundStyle(.secondary)
                    Button("Передать настройки") { Task { await send() } }.disabled(ssid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || sending)
                }
            } else {
                Section("Проверьте модуль") {
                    Text("Подключите iPhone к новой сети и укажите адрес платы из настроек роутера. Запрос мог оборваться во время перезагрузки.")
                    TextField("IP или имя .local", text: $newHost).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("Проверить адрес") { Task { await check() } }.disabled(newHost.isEmpty || sending)
                    Button(discovery.searching ? "Остановить поиск" : "Найти модули в сети") {
                        if discovery.searching { discovery.stop() } else { discovery.start() }
                    }.disabled(sending)
                    if let message = discovery.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                    ForEach(discovery.candidates) { candidate in
                        Button { newHost = candidate.host; discovery.stop(); Task { await check() } } label: {
                            Label(candidate.name, systemImage: "wifi")
                        }.disabled(sending)
                    }
                }
                if matched {
                    Section {
                        Text(device?.moduleID == nil ? "Модуль ответил. Убедитесь, что это ваша плата." : "Идентификатор модуля совпадает с сохранённым.")
                        Button("Это мой модуль — сохранить адрес") {
                            guard let index = store.devices.firstIndex(where: { $0.id == deviceID }) else { return }
                            store.devices[index].host = newHost.trimmingCharacters(in: .whitespacesAndNewlines)
                            store.devices[index].enteredSSID = ssid.isEmpty ? nil : ssid
                            store.status = nil
                            store.moduleOnline = false
                            dismiss()
                        }
                    }
                }
                Button("Изменить параметры сети") { sent = false; matched = false; issue = nil }
            }
            if sending { ProgressView("Ожидание ответа…") }
            if let issue { Text(issue).foregroundStyle(.orange) }
        }.navigationTitle("Сменить сеть")
            .onChange(of: newHost) { _, _ in matched = false }
            .onDisappear { discovery.stop() }
    }
    private func send() async {
        guard let device else { return }
        sending = true
        defer { sending = false; password = "" }
        do {
            var targetHost = device.host
            let info: ModuleInfo
            do { info = try await store.api.info(host: targetHost) }
            catch {
                guard let expected = device.moduleID, targetHost != "192.168.4.1" else { throw error }
                let fallback = try await store.api.info(host: "192.168.4.1")
                guard fallback.moduleID == expected, fallback.wifiMode == "AP" else {
                    issue = "Точка доступа принадлежит другому модулю. Настройки не отправлены."
                    return
                }
                targetHost = "192.168.4.1"
                info = fallback
            }
            if let expected = device.moduleID, info.moduleID != expected {
                issue = "По сохранённому адресу найден другой модуль. Настройки не отправлены."
                return
            }
            try await store.api.configureWiFi(host: targetHost, ssid: ssid, password: password, deviceName: info.hostname ?? "DieselPilot")
            issue = nil
        } catch CloudProvisioner.Failure.secureWiFiUnavailable {
            issue = "Защищённая настройка недоступна. Проверьте связь с модулем и обновите его прошивку."
            return
        } catch CloudProvisioner.Failure.invalidWiFi {
            issue = "Проверьте длину имени сети и пароля Wi‑Fi."
            return
        } catch { issue = "Не удалось подтвердить отправку. Проверьте модуль в новой сети." }
        newHost = ""
        sent = true
    }
    private func check() async {
        sending = true; defer { sending = false }
        let candidate = newHost
        do {
            let info = try await store.api.info(host: candidate)
            guard candidate == newHost else { return }
            guard info.wifiMode == "STA" else { matched = false; issue = "Модуль пока не подключён к домашней сети."; return }
            if let expected = device?.moduleID, info.moduleID != expected {
                matched = false; issue = "Найден другой модуль. Проверьте адрес."; return
            }
            matched = true; issue = nil
        } catch { matched = false; issue = "Модуль не найден. Проверьте адрес и подключение к сети." }
    }
}
