import SwiftUI
import UserNotifications

struct SettingsHomeView: View {
    @State private var showClimateControl = false
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.scenePhase) private var scenePhase
    let deviceID: UUID
    private var device: SavedDevice? { store.devices.first { $0.id == deviceID } }
    var body: some View {
        List {
            if let device {
                Section {
                    VStack(spacing: 10) {
                        HeaterGlyph().frame(width: 75, height: 75)
                        Text(device.name).font(.headline)
                        Label(store.moduleOnline ? "Связь с ESP32 · Есть" : (store.connectionIssue?.label ?? "Связь с ESP32 · Нет"), systemImage: "circle.fill").foregroundStyle(store.moduleOnline ? Color.green : Color.secondary)
                        Label(store.status?.fresh == true ? "Отопитель · Отвечает" : "Отопитель · Нет ответа", systemImage: "circle.fill").foregroundStyle(store.status?.fresh == true ? Color.green : Color.secondary)
                    }.frame(maxWidth: .infinity).padding()
                }
                Section {
                    NavigationLink { DeviceDetailsView(deviceID: deviceID) } label: { Label("Устройство", systemImage: "cpu") }
                    NavigationLink { ConnectionDetailsView(deviceID: deviceID) } label: { Label("Подключение", systemImage: "wifi") }
                    Button { showClimateControl = true } label: {
                        HStack {
                            Label("Климат-контроль", systemImage: "thermometer.medium")
                            Spacer()
                            if store.moduleOnline, let climate = store.status?.climateControl {
                                Text(climate.enabled ? "\(climate.target) °C" : "Выкл.").foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                        }
                    }.accessibilityIdentifier("climateControlLink")
                    NavigationLink { RadioDetailsView(deviceID: deviceID) } label: { Label("Радиосвязь", systemImage: "link") }
                    NavigationLink { DiagnosticsView(deviceID: deviceID) } label: { Label("Диагностика", systemImage: "waveform.path.ecg") }
                    if device.cloudDeviceID != nil {
                        NavigationLink { FuelView(device: device) } label: { Label("Топливо", systemImage: "fuelpump.fill") }
                        NavigationLink { ActivityView(device: device, scheduling: false) } label: { Label("История и графики", systemImage: "chart.xyaxis.line") }
                        NavigationLink { ActivityView(device: device, scheduling: true) } label: { Label("Таймер и расписание", systemImage: "clock") }
                    }
                    NavigationLink { NotificationSettingsView(deviceID: deviceID) } label: { Label("Уведомления", systemImage: "bell") }
                    NavigationLink { ServiceView(deviceID: deviceID) } label: { Label("Обслуживание", systemImage: "wrench") }
                }
            } else { Text("Устройство удалено") }
        }.heaterPageBackground().navigationTitle("Настройки")
            .sheet(isPresented: $showClimateControl) {
                if let device { ClimateControlView(device: device) }
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    guard let device else { return }
                    await store.refresh(device)
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                }
            }
    }
}

private struct DeviceDetailsView: View {
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.dismiss) private var dismiss
    let deviceID: UUID
    @State private var draft = ""
    @State private var version: String?
    private var device: SavedDevice? { store.devices.first { $0.id == deviceID } }
    var body: some View {
        Form {
            Section("Имя устройства") { TextField("Название", text: $draft) }
            Section {
                LabeledContent("Имя модуля", value: device?.moduleName ?? "Нет данных")
                LabeledContent("Идентификатор", value: device?.moduleID ?? "Нет данных")
                LabeledContent("Версия прошивки", value: version ?? "Нет данных")
                DeviceFirmwareLink(deviceID: deviceID)
            }
            Button("Сохранить") {
                guard let index = store.devices.firstIndex(where: { $0.id == deviceID }) else { return }
                store.devices[index].name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                dismiss()
            }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.heaterPageBackground().navigationTitle("Устройство").task {
            guard let device else { return }
            draft = device.name
            if let (client, id) = try? store.cloudClient(for: device),
               let report = try? await client.firmware(deviceID: id), let installed = report.installed {
                version = installed.label
                return
            }
            let local = try? await ModuleWiFi.resolve(api: store.api, host: device.host, expectedID: device.moduleID)
            version = local?.info.firmwareDescription
        }
    }
}

private struct ConnectionDetailsView: View {
    @EnvironmentObject private var store: HeaterStore
    let deviceID: UUID
    private var device: SavedDevice? { store.devices.first { $0.id == deviceID } }
    @State private var local: ModuleWiFi.Target?
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        List {
            if let local {
                LabeledContent("Модуль", value: local.info.wifiMode == "STA" ? "В домашней сети" : "Точка Diesel-Pilot")
                if let connected = local.info.cloudConnected, device?.cloudDeviceID != nil {
                    LabeledContent("Связь с сервером", value: connected ? "Есть" : "Нет соединения")
                }
                if let problem = local.info.wifiProblem { Text(problem).foregroundStyle(.orange) }
            } else {
                LabeledContent("Модуль", value: store.moduleOnline ? "В сети" : "Нет ответа")
            }
            if let current = local?.info.wifiSSID {
                LabeledContent("Сеть Wi‑Fi", value: current)
            } else {
                LabeledContent("Ранее указанная сеть", value: device?.enteredSSID ?? "Нет данных")
            }
            LabeledContent("Сохранённый адрес", value: device?.host ?? "Нет данных")
            if let local, let ip = local.info.ip, ip != device?.host {
                LabeledContent("Текущий IP", value: ip)
                if local.info.wifiMode == "STA", let id = device?.moduleID,
                   local.info.moduleID == id, DieselPilotAPI.allowedHost(ip) {
                    Button("Сохранить текущий IP") {
                        guard let index = store.devices.firstIndex(where: { $0.id == deviceID }) else { return }
                        store.devices[index].host = ip
                        store.devices[index].enteredSSID = local.info.wifiSSID ?? device?.enteredSSID
                        store.status = nil
                        store.moduleOnline = false
                    }
                }
            }
            NavigationLink("Изменить адрес") { AddressChangeView(deviceID: deviceID) }
            NavigationLink("Сменить сеть") { ReconfigureView(deviceID: deviceID) }
        }.heaterPageBackground().navigationTitle("Подключение")
            .task(id: scenePhase) {
                guard scenePhase == .active, let device else { return }
                local = nil
                let result = try? await ModuleWiFi.resolve(api: store.api, host: device.host, expectedID: device.moduleID)
                if !Task.isCancelled { local = result }
            }
    }
}

private struct RadioDetailsView: View {
    @EnvironmentObject private var store: HeaterStore
    let deviceID: UUID
    @State private var version = "AUTO"
    @State private var pairingTask: Task<Void, Never>?
    @State private var message: String?
    private var device: SavedDevice? { store.devices.first { $0.id == deviceID } }
    var body: some View {
        Form {
            Section {
                NavigationLink { RemoteMeterView(deviceID: deviceID) } label: {
                    Label("Проверить брелок", systemImage: "waveform")
                }.disabled(pairingTask != nil || device == nil)
            }
            Section("Привязка отопителя") {
                RadioProtocolPicker(version: $version).disabled(pairingTask != nil)
                Text("Подключите iPhone к сети пульта. Убедитесь, что отопитель остановлен, и включите режим привязки на его панели.")
                    .font(.footnote).foregroundStyle(.secondary)
                if let message { Text(message) }
                if pairingTask != nil {
                    ProgressView()
                    Button("Отменить привязку", role: .cancel) {
                        pairingTask?.cancel()
                        message = "Ожидание отменено. Проверьте состояние привязки."
                    }
                } else {
                    Button(store.status?.radio?.paired == true ? "Привязать заново" : "Начать привязку") {
                        message = "Проверяем подключение к пульту…"
                        pairingTask = Task { await pair() }
                    }.disabled(device == nil || store.busy)
                }
            }
            DeviceRadioReadings(deviceID: deviceID)
        }.heaterPageBackground().navigationTitle("Радиосвязь")
            .onDisappear { pairingTask?.cancel() }
    }
    private func pair() async {
        defer { pairingTask = nil }
        guard let device else { return }
        do {
            let result = try await RadioPairing.run(api: store.api, host: device.host, expectedID: device.moduleID,
                                                     version: version) { message = $0 }
            try Task.checkCancellation()
            message = "Отопитель привязан. Получен свежий ответ \(result.version)."
            await store.refresh(device)
        } catch {
            if !Task.isCancelled { message = RadioPairing.message(error) }
        }
    }
}

private struct DiagnosticsView: View {
    let deviceID: UUID
    @State private var showRecordings = false
    @EnvironmentObject private var store: HeaterStore
    var body: some View {
        List {
            if let status = store.status, status.version == "V1" {
                LabeledContent("Отопитель", value: status.fresh ? status.russianState : "Нет ответа")
                Text(status.v1Detail).font(.footnote).foregroundStyle(.secondary)
                LabeledContent("В помещении", value: status.roomTemperature.map { "\($0) °C" } ?? "Нет данных")
            }
            LabeledContent("Питание", value: store.status?.voltageText ?? "Нет данных")
            LabeledContent("Теплообменник", value: store.status?.caseTemperatureDiagnosticText ?? "Нет данных")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Теплообменник")
                .accessibilityValue(store.status?.caseTemperatureDiagnosticText ?? "Нет данных")
                .accessibilityIdentifier("diagnosticsHeatExchanger")
            ComponentDiagnostics(status: store.moduleOnline ? store.status : nil)
            LabeledContent("Последний ответ", value: store.status?.fresh == true ? store.status?.radioAgeMs.map { "\($0 / 1000) с назад" } ?? "Нет данных" : "Нет актуальных данных")
            LabeledContent("Ошибки", value: store.status?.russianError ?? "Нет данных об ошибках")
            if let device = store.devices.first(where: { $0.id == deviceID }),
               device.cloudDeviceID != nil, store.status?.version != "V2" {
                Button { showRecordings = true } label: {
                    Label("Запись ответов V1", systemImage: "waveform")
                }.accessibilityIdentifier("diagnosticV1Recordings")
                InternetTemperatureSection(device: device)
                if device.moduleID != nil { TemperatureComparisonSection(device: device) }
            }
            ControllerClimateDiagnostics(status: store.moduleOnline ? store.status : nil)
            DeviceRadioReadings(deviceID: deviceID)
        }.heaterPageBackground().navigationTitle("Диагностика")
        .sheet(isPresented: $showRecordings) {
            V1RecordingView(device: store.devices.first { $0.id == deviceID }, demo: false)
        }
    }
}

private struct NotificationSettingsView: View {
    @EnvironmentObject private var store: HeaterStore
    @ObservedObject private var pushes = PushDelivery.shared
    let deviceID: UUID
    @State private var choices: [String: Bool] = [:]
    @State private var inbox: [String: Bool] = [:]
    @State private var warning: String?
    var body: some View {
        Form {
            Section("В приложении") {
                ForEach(NoticeKind.allCases, id: \.rawValue) { kind in
                    Toggle(kind.title, isOn: Binding(get: { inbox[kind.rawValue] ?? kind.enabled(deviceID) }, set: { enabled in
                        inbox[kind.rawValue] = enabled
                        UserDefaults.standard.set(enabled, forKey: kind.inboxKey(deviceID))
                    }))
                }
                Text("Колокольчик на экране «Мои устройства» открывает список уведомлений. События с сервера появятся и после перезапуска приложения.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Уведомления iPhone") {
                ForEach(NoticeKind.allCases, id: \.rawValue) { kind in
                    Toggle(kind.title, isOn: Binding(get: { choices[kind.rawValue] ?? false }, set: { enabled in
                        if !enabled {
                            choices[kind.rawValue] = false
                            UserDefaults.standard.set(false, forKey: kind.key(for: deviceID))
                        } else { Task { await enable(kind) } }
                    }))
                }
            }
            Section {
                Text("Предупреждение о питании срабатывает ниже 11,5 В для системы 12 В.").font(.footnote)
                if let device = store.devices.first(where: { $0.id == deviceID }), device.cloudDeviceID != nil {
                    Text(pushes.failed ? "Apple не зарегистрировала приложение. Проверьте подпись и разрешения." :
                         (pushes.details[deviceID] ?? "Выберите события для доставки через Apple.")).font(.footnote)
                    Button("Синхронизировать") { Task { await pushes.sync(device, store: store) } }
                } else { Text("Локальные уведомления работают при открытом приложении.").font(.footnote) }
                if let warning { Text(warning).foregroundStyle(.orange) }
            }
        }.heaterPageBackground().navigationTitle("Уведомления")
        .onChange(of: choices) { _, _ in
            if let device = store.devices.first(where: { $0.id == deviceID }), device.cloudDeviceID != nil {
                Task { await pushes.sync(device, store: store) }
            }
        }.onAppear {
            for kind in NoticeKind.allCases { choices[kind.rawValue] = UserDefaults.standard.bool(forKey: kind.key(for: deviceID)) }
        }
    }
    private func enable(_ kind: NoticeKind) async {
        do {
            let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            choices[kind.rawValue] = allowed
            UserDefaults.standard.set(allowed, forKey: kind.key(for: deviceID))
            warning = allowed ? nil : "Разрешите уведомления в настройках iPhone."
        } catch { warning = "Не удалось запросить разрешение на уведомления." }
    }
}

private struct ServiceView: View {
    @EnvironmentObject private var updates: FirmwareTracker
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.dismiss) private var dismiss
    let deviceID: UUID
    @State private var confirmDelete = false
    @State private var confirmReset = false
    @State private var confirmReboot = false
    @State private var working = false
    @State private var message: String?
    private var device: SavedDevice? { store.devices.first { $0.id == deviceID } }
    var body: some View {
        List {
            DeviceFirmwareLink(deviceID: deviceID).disabled(working)
            Group {
                Button("Перезагрузить модуль") { confirmReboot = true }.disabled(working)
                if let device, device.cloudDeviceID != nil {
                    Button("Восстановить управление") {
                        Task {
                            working = true
                            message = await store.recoverCloudCommand(device: device)
                            await updates.refresh(device, store: store)
                            working = false
                        }
                    }.disabled(working)
                }
                Section {
                    Button("Удалить из приложения", role: .destructive) { confirmDelete = true }
                        .disabled(working || store.busy || device == nil)
                } footer: {
                    Text("Удаляет запись только с этого iPhone. Настройки пульта сохранятся.")
                }
                Section {
                    Button("Полный сброс", role: .destructive) { confirmReset = true }
                        .disabled(working || store.busy || device == nil)
                        .accessibilityIdentifier("factoryReset")
                } footer: {
                    Text("Подключитесь к Wi‑Fi модуля или к его домашней сети. Привязанный отопитель должен быть выключен. Для облачной привязки нужен интернет.")
                }
                if working { ProgressView("Подождите…") }
                if let message { Text(message).foregroundStyle(.orange) }
            }.disabled(updates.pending(deviceID))
        }.heaterPageBackground().navigationTitle("Обслуживание")
            .interactiveDismissDisabled(working)
            .navigationBarBackButtonHidden(working)
            .alert("Сбросить «\(device?.name ?? "Отопитель")»?", isPresented: $confirmReset) {
                Button("Стереть настройки и отвязать", role: .destructive) {
                    guard !working, let device else { return }
                    working = true
                    message = nil
                    Task { await reset(device) }
                }
                Button("Отмена", role: .cancel) { confirmReset = false }
            } message: {
                Text("Пульт забудет Wi‑Fi, привязку отопителя и настройки. Устройство будет удалено из учётной записи и с этого iPhone. Для повторной настройки подключитесь к Diesel-Pilot. Отменить сброс нельзя.")
            }
            .confirmationDialog("Перезагрузить модуль?", isPresented: $confirmReboot) { Button("Перезагрузить", role: .destructive) { Task { await reboot() } } }
            .confirmationDialog("Удалить устройство из приложения?", isPresented: $confirmDelete) {
                Button("Удалить", role: .destructive) {
                    store.removeFromPhone(deviceID)
                    dismiss()
                }
            }
    }
    private func reset(_ device: SavedDevice) async {
        defer { working = false }
        do {
            try await store.resetDevice(device)
            dismiss()
        } catch let failure as FactoryReset.Failure {
            message = failure.errorDescription
        } catch {
            message = "Сброс не подтверждён. Устройство сохранено в приложении."
        }
    }
    private func reboot() async {
        guard let device, !store.busy else { return }
        working = true; store.busy = true
        defer { working = false; store.busy = false }
        do {
            let current = try await store.readStatus(host: device.host)
            guard current.fresh, current.state == "OFF" else { message = "Перезагрузка доступна только при подтверждённом выключенном отопителе."; return }
            _ = try await store.api.request(host: device.host, path: "/api/reboot", query: [], timeout: 10)
            message = "Команда перезагрузки отправлена."
        } catch { message = "Не удалось подтвердить перезагрузку модуля." }
    }
}

struct ComponentDiagnostics: View {
    let status: HeaterStatus?
    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let indicators = HeaterIndicators(status)
            VStack(alignment: .leading, spacing: 9) {
                if let page = indicators.page {
                    LabeledContent("Ответ V1", value: String(format: "31 %02X", Int(page)))
                }
                LabeledContent("Насос", value: indicators.pump.label)
                LabeledContent("Вентилятор", value: indicators.fan.label)
                LabeledContent("Свеча накала", value: indicators.glowPlug.label)
                LabeledContent("Продувка", value: indicators.purge.label)
                if let note = indicators.explanation {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}
