import SwiftUI
import UserNotifications

private struct SettingsConnectionCard: View {
    let status: SettingsConnection.Display
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .callout) private var tileMinimum: CGFloat = 126
    private let amber = Color(red: 1, green: 0.70, blue: 0.41)

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Пульт отопителя")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 10)
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                if textSize < .accessibility1 {
                    HStack(spacing: 7) {
                        tile(module: true).frame(minWidth: tileMinimum)
                        tile(module: false).frame(minWidth: tileMinimum)
                    }
                }
                VStack(spacing: 8) {
                    tile(module: true)
                    tile(module: false)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tile(module: Bool) -> some View {
        let name = module ? "Связь с ESP32" : "Отопитель"
        let value = module ? status.module : status.heater
        return VStack(spacing: 0) {
            Group {
                if module {
                    Image(systemName: "cpu").font(.system(size: 36, weight: .regular)).foregroundStyle(amber)
                } else {
                    HeaterGlyph().frame(width: 54, height: 54).offset(y: 2)
                }
            }.frame(width: 56, height: 54).accessibilityHidden(true)
            Text(name).font(.callout.weight(.medium)).padding(.top, 4)
            HStack(spacing: 7) {
                Circle().fill(dot(value)).frame(width: 9, height: 9)
                Text(value).font(.subheadline)
            }.padding(.top, 7)
        }
        .foregroundStyle(.white)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 5).padding(.vertical, 17)
        .frame(maxWidth: .infinity, minHeight: 139)
        .background(Color(red: 0.057, green: 0.113, blue: 0.177),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: name))
        .accessibilityValue(Text(verbatim: value))
        .accessibilityIdentifier(module ? "settingsModuleTile" : "settingsHeaterTile")
    }

    private func dot(_ value: String) -> Color {
        switch value {
        case "Есть связь", "Отвечает": return .green
        case "Нет связи": return .red
        case "Нет ответа": return amber
        default: return .gray
        }
    }
}

struct SettingsHomeView: View {
    @State private var showClimateControl = false
    @State private var connection = SettingsConnection()
    @State private var currentReading: HeaterStatus?
    #if DEBUG && targetEnvironment(simulator)
    static var preview: Bool {
        let args = ProcessInfo.processInfo.arguments
        return ["-ui-mock-api", "-ui-test-device", "-ui-settings-preview"].allSatisfy { args.contains($0) }
    }
    #endif

    private var showsServerRows: Bool {
        #if DEBUG && targetEnvironment(simulator)
        if Self.preview { return true }
        #endif
        return device?.cloudDeviceID != nil
    }
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.scenePhase) private var scenePhase
    let deviceID: UUID
    private var device: SavedDevice? { store.devices.first { $0.id == deviceID } }
    var body: some View {
        HeaterList {
            if let device {
                Section {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        SettingsConnectionCard(status: connection.display(at: ProcessInfo.processInfo.systemUptime))
                    }
                    .listRowInsets(EdgeInsets(top: 14, leading: 10, bottom: 11, trailing: 10))
                    .listRowBackground(Color(red: 0.097, green: 0.163, blue: 0.227))
                }
                Section {
                    NavigationLink { DeviceDetailsView(deviceID: deviceID) } label: { Label("Устройство", systemImage: "cpu") }
                    if !device.isSecond {
                        NavigationLink { ConnectionDetailsView(deviceID: deviceID) } label: { Label("Подключение", systemImage: "wifi") }
                    }
                    Button { showClimateControl = true } label: {
                        HStack {
                            Label("Климат-контроль", systemImage: "thermometer.medium")
                            Spacer()
                            if let climate = currentReading?.climateControl {
                                Text(climate.enabled ? "\(climate.target) °C" : "Выкл.").foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.secondary)
                        }
                    }.accessibilityIdentifier("climateControlLink")
                    NavigationLink { RadioDetailsView(deviceID: deviceID) } label: { Label("Радиосвязь", systemImage: "link") }
                    NavigationLink { DiagnosticsView(deviceID: deviceID) } label: { Label("Диагностика", systemImage: "waveform.path.ecg") }
                    if showsServerRows {
                        NavigationLink { FuelView(device: device) } label: { Label("Топливо", systemImage: "fuelpump.fill") }
                        NavigationLink { ActivityView(device: device) } label: { Label("История и графики", systemImage: "chart.xyaxis.line") }
                        NavigationLink { ScheduleView(device: device) } label: { Label("Таймер и расписание", systemImage: "clock") }
                    }
                    NavigationLink { NotificationSettingsView(deviceID: deviceID) } label: { Label("Уведомления", systemImage: "bell") }
                    NavigationLink { ServiceView(deviceID: deviceID) } label: { Label("Обслуживание", systemImage: "wrench") }
                }
            } else { Text("Устройство удалено") }
        }.navigationTitle("Настройки")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showClimateControl) {
                if let device { ClimateControlView(device: device) }
            }
            .task(id: scenePhase) {
                connection = SettingsConnection()
                currentReading = nil
                guard scenePhase == .active else { return }
                // Navigation deselects the dashboard. Read the selected device
                // directly without changing its command route or reusing another tile.
                while !Task.isCancelled, let selected = device {
                    do {
                        let reading = try await store.readStatus(for: selected)
                        guard !Task.isCancelled, device?.id == selected.id else { return }
                        connection.receive(reading, at: ProcessInfo.processInfo.systemUptime)
                        currentReading = reading
                    } catch {
                        guard !Task.isCancelled else { return }
                        connection.failed()
                        currentReading = nil
                    }
                    do { try await Task.sleep(for: .seconds(SettingsConnection.pollInterval)) }
                    catch { return }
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
        HeaterForm {
            Section("Имя устройства") { TextField("Название", text: $draft) }
            Section {
                LabeledContent("Имя модуля", value: device?.moduleName ?? "Нет данных")
                LabeledContent("Идентификатор", value: device?.moduleID ?? "Нет данных")
                if device?.isSecond == true {
                    LabeledContent("Канал", value: "2 · V1")
                    Text("Общий пульт обновляется из карточки первого отопителя.").font(.footnote)
                } else {
                    LabeledContent("Версия прошивки", value: version ?? "Нет данных")
                    DeviceFirmwareLink(deviceID: deviceID)
                }
            }
            Button("Сохранить") {
                guard let index = store.devices.firstIndex(where: { $0.id == deviceID }) else { return }
                store.devices[index].name = draft.trimmingCharacters(in: .whitespacesAndNewlines)
                dismiss()
            }.disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }.navigationTitle("Устройство").task {
            guard let device else { return }
            draft = device.name
            guard !device.isSecond else { return }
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
        HeaterList {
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
        }.navigationTitle("Подключение")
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
    @Environment(\.scenePhase) private var scene
    let deviceID: UUID
    @State private var version = "AUTO"
    @State private var pairingTask: Task<Void, Never>?
    @State private var message: String?
    @State private var latest: HeaterStatus?
    @State private var confirm = false
    @State private var isLocal = false
    @State private var bindingRecorded = false
    private var device: SavedDevice? { store.devices.first { $0.id == deviceID } }

    var body: some View {
        HeaterForm {
            if let device {
                if device.isSecond {
                    Section("Второй отопитель V1") {
                        Text("Канал 2. Настройки общей платы и Wi‑Fi доступны в карточке первого отопителя. Управление вторым идёт через сервер.")
                    }
                } else {
                    Section {
                        NavigationLink { RemoteMeterView(deviceID: deviceID) } label: {
                            Label("Проверить брелок", systemImage: "waveform")
                        }.disabled(pairingTask != nil)
                    }
                    if device.cloudDeviceID != nil, device.moduleID != nil {
                        Section("Два отопителя на одном пульте") {
                            if let child = store.secondDevice(for: device) {
                                Label("Канал 2 · \(child.name)", systemImage: "checkmark.circle")
                                Text("Обе карточки доступны на экране «Мои устройства».").font(.footnote)
                            } else if bindingRecorded {
                                Text("Привязка сохранена. Ждём подтверждения на сервере. Повторять привязку не нужно.")
                            } else {
                                Button { confirm = true } label: {
                                    Label("Добавить второй отопитель V1", systemImage: "plus.circle")
                                }.disabled(pairingTask != nil || store.busy)
                                    .accessibilityIdentifier("addSecondV1")
                                Text("Нужна прошивка 44 или новее. Подключите iPhone к сети Wi‑Fi пульта. Выключите оба отопителя, дождитесь окончания продувки и отключите климат-контроль. Включите режим привязки только на втором отопителе.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if latest?.radio?.paired != true && store.secondDevice(for: device) == nil && !bindingRecorded {
                        Section("Первичная привязка") {
                            RadioProtocolPicker(version: $version).disabled(pairingTask != nil)
                            Button("Начать привязку") { begin(second: false) }
                                .disabled(store.busy || pairingTask != nil)
                        }
                    }
                    if message != nil || pairingTask != nil {
                        Section {
                            if let message { Text(message) }
                            if pairingTask != nil {
                                ProgressView()
                                Button("Отменить ожидание", role: .cancel) {
                                    pairingTask?.cancel()
                                    message = "Ожидание отменено. Проверьте состояние привязки."
                                }
                            }
                        }
                    }
                }
                RadioReadings(status: latest, isLocal: isLocal, device: device)
            }
        }.navigationTitle("Радиосвязь")
            .confirmationDialog("Привязать второй отопитель V1?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Подтверждаю, в режиме привязки только второй") { begin(second: true) }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Первая привязка на ESP32 сохранится. Не включайте привязку на первом отопителе. У второго может измениться связь со штатным брелоком.")
            }
            .task(id: scene) {
                guard scene == .active else { return }
                while !Task.isCancelled, let current = device {
                    if pairingTask == nil {
                        var reading = try? await store.readStatus(for: current)
                        var fromLocal = false
                        if reading?.radio == nil && !current.isSecond {
                            if let local = await DeviceRadioReadings.localFallback(for: current, store: store) {
                                reading = local
                                fromLocal = true
                            }
                        }
                        guard !Task.isCancelled, device?.id == current.id else { return }
                        latest = reading
                        isLocal = fromLocal
                    }
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                }
            }
            .onDisappear { pairingTask?.cancel() }
    }

    @MainActor private func begin(second: Bool) {
        guard pairingTask == nil, scene == .active, !store.busy, let device, !device.isSecond else { return }
        message = "Проверяем подключение к пульту…"
        pairingTask = Task {
            defer { pairingTask = nil }
            do {
                if second {
                    guard let (client, id) = try store.cloudClient(for: device) else {
                        throw RadioExchange.Failure("dual_required")
                    }
                    let cloud = try await client.status(deviceID: id)
                    if let childID = cloud.secondDeviceID {
                        store.discoverSecond(childID, on: device)
                        throw RadioExchange.Failure("second_saved")
                    }
                    guard cloud.online, cloud.commandPending == false else { throw RadioExchange.Failure("busy") }
                }
                try Task.checkCancellation()
                guard scene == .active else { return }
                let result = try await RadioPairing.run(api: store.api, host: device.host, expectedID: device.moduleID,
                    version: second ? "V1" : version, second: second) { message = $0 }
                try Task.checkCancellation()
                if second {
                    bindingRecorded = true
                    message = "Второй отопитель ответил. Первая привязка сохранена."
                    _ = try? await store.readStatus(for: device)
                } else {
                    message = "Отопитель привязан. Получен свежий ответ \(result.version)."
                }
            } catch {
                if !Task.isCancelled { message = RadioPairing.message(error) }
            }
        }
    }
}

private struct DiagnosticsView: View {
    let deviceID: UUID
    @State private var showRecordings = false
    @State private var status: HeaterStatus?
    @State private var localRadio: HeaterStatus?
    @Environment(\.scenePhase) private var scenePhase
    @EnvironmentObject private var store: HeaterStore
    private var device: SavedDevice? { store.devices.first { $0.id == deviceID } }
    private var needsLocalRadio: Bool {
        scenePhase == .active && device?.isSecond != true && status != nil && status?.radio == nil &&
        device?.cloudDeviceID != nil && device?.moduleID != nil
    }
    var body: some View {
        HeaterList {
            if let status, status.version == "V1" {
                LabeledContent("Отопитель", value: status.fresh ? status.russianState : "Нет ответа")
                Text(status.v1Detail).font(.footnote).foregroundStyle(.secondary)
                LabeledContent("В помещении", value: status.roomTemperature.map { "\($0) °C" } ?? "Нет данных")
            }
            LabeledContent("Питание", value: status?.voltageText ?? "Нет данных")
            LabeledContent("Теплообменник", value: status?.caseTemperatureDiagnosticText ?? "Нет данных")
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Теплообменник")
                .accessibilityValue(status?.caseTemperatureDiagnosticText ?? "Нет данных")
                .accessibilityIdentifier("diagnosticsHeatExchanger")
            ComponentDiagnostics(status: status)
            LabeledContent("Последний ответ", value: status?.fresh == true ? status?.radioAgeMs.map { "\($0 / 1000) с назад" } ?? "Нет данных" : "Нет актуальных данных")
            LabeledContent("Ошибки", value: status?.russianError ?? "Нет данных об ошибках")
            if let device, device.cloudDeviceID != nil, status?.version != "V2" {
                if !device.isSecond {
                    Button { showRecordings = true } label: {
                        Label("Запись ответов V1", systemImage: "waveform")
                    }.accessibilityIdentifier("diagnosticV1Recordings")
                }
                InternetTemperatureSection(device: device)
                if !device.isSecond, device.moduleID != nil { TemperatureComparisonSection(device: device) }
            }
            ControllerClimateDiagnostics(status: status)
            RadioReadings(status: needsLocalRadio ? localRadio ?? status : status,
                          isLocal: needsLocalRadio && localRadio != nil, device: device)
        }.navigationTitle("Диагностика")
        .task(id: scenePhase) {
            // The dashboard is deselected during navigation. Keep this read-only
            // poll on the screen, independent of which list rows are visible.
            status = nil
            guard scenePhase == .active else { return }
            while !Task.isCancelled, let selected = device {
                let reading = try? await store.readStatus(for: selected)
                guard !Task.isCancelled, device?.id == selected.id else { return }
                status = reading
                do { try await Task.sleep(for: .seconds(SettingsConnection.pollInterval)) }
                catch { return }
            }
        }
        .task(id: needsLocalRadio) {
            localRadio = nil
            guard needsLocalRadio, let device else { return }
            while !Task.isCancelled {
                let reading = await DeviceRadioReadings.localFallback(for: device, store: store)
                guard !Task.isCancelled else { return }
                localRadio = reading
                do { try await Task.sleep(for: .seconds(reading == nil ? 10 : 3)) }
                catch { return }
            }
        }
        .sheet(isPresented: $showRecordings) {
            V1RecordingView(device: device, demo: false)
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
        HeaterForm {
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
        }.navigationTitle("Уведомления")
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
        HeaterList {
            if let device, !device.isSecond {
                DeviceFirmwareLink(deviceID: deviceID).disabled(working)
            }
            Group {
                if let device, !device.isSecond, store.secondDevice(for: device) == nil {
                    Button("Перезагрузить модуль") { confirmReboot = true }.disabled(working)
                }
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
                if let device, !device.isSecond {
                    Section {
                        Button("Удалить из приложения", role: .destructive) { confirmDelete = true }
                            .disabled(working || store.busy)
                    } footer: {
                        Text(store.secondDevice(for: device) == nil
                             ? "Удаляет запись только с этого iPhone. Настройки пульта сохранятся."
                             : "Обе карточки будут удалены только с этого iPhone. Обе привязки сохранятся в пульте.")
                    }
                    if store.secondDevice(for: device) == nil {
                        Section {
                            Button("Полный сброс", role: .destructive) { confirmReset = true }
                                .disabled(working || store.busy)
                                .accessibilityIdentifier("factoryReset")
                        } footer: {
                            Text("Подключитесь к Wi‑Fi модуля или к его домашней сети. Привязанный отопитель должен быть выключен. Для облачной привязки нужен интернет.")
                        }
                    }
                } else if device?.isSecond == true {
                    Text("Для обслуживания общей платы откройте карточку первого отопителя.").font(.footnote)
                }
                if working { ProgressView("Подождите…") }
                if let message { Text(message).foregroundStyle(.orange) }
            }.disabled(updates.pending(deviceID))
        }.navigationTitle("Обслуживание")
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
            .confirmationDialog(device.flatMap({ store.secondDevice(for: $0) }) == nil ? "Удалить устройство из приложения?" : "Удалить обе карточки с этого iPhone?", isPresented: $confirmDelete, titleVisibility: .visible) {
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
        guard let device, !device.isSecond, store.secondDevice(for: device) == nil, !store.busy else { return }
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
                    .accessibilityValue(indicators.pump.spokenValue)
                LabeledContent("Вентилятор", value: indicators.fan.label)
                    .accessibilityValue(indicators.fan.spokenValue)
                LabeledContent("Свеча накала", value: indicators.glowPlug.label)
                LabeledContent("Продувка", value: indicators.purge.label)
                if let note = indicators.explanation {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
    }
}
