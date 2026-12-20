import SwiftUI

struct ReconfigureView: View {
    @EnvironmentObject private var store: HeaterStore
    @StateObject private var discovery = ModuleDiscovery()
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    let deviceID: UUID
    @State private var ssid = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var newHost = ""
    @State private var sending = false
    @State private var sent = false
    @State private var acknowledged = false
    @State private var verified: ModuleWiFi.Target?
    @State private var issue: String?
    @State private var sourceHost = ""
    @State private var expectedID: String?
    @State private var checking = false
    @State private var verification: Task<Void, Never>?
    private var device: SavedDevice? { store.devices.first { $0.id == deviceID } }

    var body: some View {
        Form {
            if !sent {
                Section("Доступные сети 2,4 ГГц") {
                    if let device {
                        WiFiNetworkPicker(host: device.host, expectedID: device.moduleID,
                                          remembered: device.enteredSSID, ssid: $ssid)
                    }
                }
                Section("Домашняя сеть") {
                    TextField("Имя сети Wi‑Fi", text: $ssid).textInputAutocapitalization(.never).autocorrectionDisabled()
                    HStack {
                        Group {
                            if showPassword { TextField("Пароль", text: $password) }
                            else { SecureField("Пароль", text: $password) }
                        }.textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button { showPassword.toggle() } label: { Image(systemName: showPassword ? "eye.slash" : "eye") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(showPassword ? "Скрыть пароль" : "Показать пароль")
                    }
                    Button("Передать настройки") { Task { await send() } }
                        .disabled(ssid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Text("Выберите сеть выше или введите имя скрытой сети. Настраивайте модуль только в доверенной сети.").font(.footnote).foregroundStyle(.secondary)
                }
                if sending { ProgressView("Передача настроек…") }
            } else {
                Section("Подключение к роутеру") {
                    if acknowledged { Label("Модуль принял параметры", systemImage: "checkmark.circle") }
                    if let verified {
                        Label("Подключение подтверждено", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(verified.host)
                        if expectedID == nil { Text("Проверьте, что это ваш модуль.") }
                        Button("Это мой модуль — сохранить адрес") { save(verified) }
                    } else {
                        Text("После подключения ESP32 верните iPhone в сеть «\(ssid)». Приложение проверит модуль автоматически.")
                        if checking { ProgressView("Проверяем подключение…") }
                        TextField("IP или имя .local", text: $newHost).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Проверить адрес") { check(address: newHost) }.disabled(newHost.isEmpty)
                        Button(discovery.searching ? "Остановить поиск" : "Найти модули в сети") {
                            if discovery.searching { discovery.stop() } else { discover() }
                        }
                        ForEach(discovery.candidates) { candidate in
                            Button { newHost = candidate.host; check(address: candidate.host) } label: {
                                Label(candidate.name, systemImage: "wifi")
                            }
                        }
                        if !checking, issue == nil, let message = discovery.message {
                            Text(message).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let issue { Text(issue).foregroundStyle(.orange) }
            if sent {
                Button("Изменить параметры сети") {
                    stop()
                    verified = nil; issue = nil; sent = false
                }
            }
        }
        .disabled(sending)
        .heaterPageBackground()
        .navigationTitle("Сменить сеть")
        .onChange(of: ssid) { _, _ in password = ""; issue = nil }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && sent && verified == nil { discover() }
        }
        .onDisappear { stop(); password = "" }
    }

    private func send() async {
        guard let device, !sending else { return }
        sending = true
        issue = nil
        expectedID = device.moduleID
        sourceHost = device.host
        acknowledged = false
        defer { sending = false; password = "" }
        do {
            let target = try await ModuleWiFi.send(api: store.api, host: device.host,
                                                  expectedID: expectedID, ssid: ssid, password: password)
            expectedID = target.info.moduleID ?? expectedID
            sourceHost = target.host
            acknowledged = true
        } catch CloudProvisioner.Failure.wifiDeliveryUnknown {
            issue = ModuleWiFi.message(CloudProvisioner.Failure.wifiDeliveryUnknown)
        } catch {
            issue = ModuleWiFi.message(error)
            return
        }
        newHost = ""
        verified = nil
        sent = true
        discover()
    }

    private func stop() {
        verification?.cancel()
        verification = nil
        discovery.stop()
        checking = false
    }

    private func discover() {
        stop()
        discovery.start()
        guard let expectedID else { return }
        checking = true
        verification = Task { @MainActor in
            defer { if !Task.isCancelled { checking = false } }
            var assignedIP: String?
            let deadline = Date().addingTimeInterval(65)
            while !Task.isCancelled && Date() < deadline {
                do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return }
                if !discovery.searching { discovery.start() }
                var seen = Set<String>()
                let candidates = [assignedIP, sourceHost, ModuleWiFi.bonjourName(expectedID), ModuleWiFi.hotspot].compactMap { $0 }
                    + discovery.candidates.map(\.host)
                for address in candidates where seen.insert(address).inserted {
                    guard !Task.isCancelled else { return }
                    guard let info = try? await store.api.probe(host: address),
                          info.moduleID == expectedID else { continue }
                    guard !Task.isCancelled else { return }
                    if let ip = info.homeIP, DieselPilotAPI.allowedHost(ip) { assignedIP = ip }
                    if let problem = info.connectionProblem(expectedID: expectedID, ssid: ssid) {
                        issue = problem
                        if info.wifiError != nil { discovery.stop(); return }
                        if info.wifiState == "connecting" || info.wifiState == "joined" { break }
                    } else {
                        verified = .init(host: address, info: info)
                        issue = nil; discovery.stop()
                        return
                    }
                }
            }
            if !Task.isCancelled {
                discovery.stop()
                issue = "Подключение не подтверждено. Проверьте Wi‑Fi на iPhone и повторите поиск. Если модуль вернулся в Diesel-Pilot, подключитесь к этой сети и проверьте параметры."
            }
        }
    }

    private func check(address: String) {
        stop()
        let candidate = address.trimmingCharacters(in: .whitespacesAndNewlines)
        checking = true
        issue = nil
        verification = Task { @MainActor in
            defer { if !Task.isCancelled { checking = false } }
            do {
                let info = try await store.api.info(host: candidate)
                guard !Task.isCancelled, candidate == newHost.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
                if let problem = info.connectionProblem(expectedID: expectedID, ssid: ssid) {
                    issue = problem
                    return
                }
                verified = .init(host: candidate, info: info)
            } catch {
                if !Task.isCancelled { issue = "Модуль не ответил. Проверьте адрес и подключение к сети." }
            }
        }
    }

    private func save(_ target: ModuleWiFi.Target) {
        guard let index = store.devices.firstIndex(where: { $0.id == deviceID }),
              target.info.connectionProblem(expectedID: store.devices[index].moduleID, ssid: ssid) == nil else { return }
        store.devices[index].host = target.host
        store.devices[index].moduleID = target.info.moduleID ?? expectedID
        store.devices[index].enteredSSID = target.info.wifiSSID ?? (acknowledged ? ssid : nil)
        store.status = nil
        store.moduleOnline = false
        dismiss()
    }
}
