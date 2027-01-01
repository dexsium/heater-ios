import SwiftUI
import Combine

@main struct HeaterApp: App {
    @UIApplicationDelegateAdaptor(NotificationDelegate.self) private var appDelegate
    @StateObject private var store: HeaterStore
    @Environment(\.scenePhase) private var appPhase
    init() {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-mock-api") {
            _store = StateObject(wrappedValue: HeaterStore(api: FixtureHeaterAPI()))
            return
        }
        #endif
        _store = StateObject(wrappedValue: HeaterStore())
    }
    var body: some Scene {
        WindowGroup { FirmwareHost().modifier(InboxOverlay()).environmentObject(store)
            .onChange(of: appPhase, initial: true) { _, phase in
                if phase == .active { PushDelivery.shared.activate(store) }
            }
            .onChange(of: store.devices.map(\.cloudDeviceID)) { _, _ in
                if appPhase == .active { PushDelivery.shared.activate(store) }
            }
            .task(id: appPhase == .active ? store.devices.map(\.id) : []) {
                if appPhase == .active { await store.downloads.run(store) }
            }
            .onChange(of: store.devices.map(\.id)) { previous, current in
                for removed in Set(previous).subtracting(current) {
                    WeatherStore.removeSavedPlace(for: removed)
                }
            }
            .preferredColorScheme(.dark).tint(amber).scrollBounceBehavior(.basedOnSize, axes: .vertical).scrollIndicators(.hidden, axes: .vertical) }
    }
}

private let amber = Color(red: 1, green: 0.70, blue: 0.41)

struct DeviceList: View {
    private static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    private static let appBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"

    @EnvironmentObject var store: HeaterStore
    @State private var adding = false
    @State private var addOptions = false
    @State private var addingHeater = false
    @State private var smartSetup = false
    @StateObject private var smart = SmartLifeStore.forDeviceList()
    @State private var showingDemo = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var previewSensor = false
    @State private var previewPlugPage: String?
    @State private var previewWeather = false
    @State private var previewSettings = false
    #endif
    @State private var restoring = false
    @State private var restoreMessage: String?
    @State private var scanningAccount = false
    @State private var scanningServerRelink = false
    @State private var transferCode: AccountTransferCode?
    @State private var confirmTransfer = false
    @State private var visible = true
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if store.devices.isEmpty && !smart.linked {
                        HeaterGlyph().frame(width: 92, height: 92).padding(.top, 70)
                        Text("Добавьте устройство").font(.title2.bold())
                        Text("Подключите пульт отопителя или импортируйте устройства из Smart Life.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    ForEach(store.devices) { device in
                        VStack(spacing: 6) {
                            NavigationLink { Dashboard(deviceID: device.id) } label: {
                                DeviceRow(device: device, enabled: visible && scenePhase == .active)
                            }.buttonStyle(.plain)
                            if !device.isSecond {
                                FirmwareBadge(deviceID: device.id)
                            } else if device.heaterNumber == 2,
                                      let primary = store.devices.first(where: { device.belongsTo($0) }),
                                      store.children(of: primary).count == 1 {
                                DualPowerControls(first: primary, second: device).padding(.top, 10)
                            }
                        }
                    }
                    SmartLifeCards(store: smart) { smartSetup = true }
                }.padding()
            }
            .refreshable { await smart.refresh(force: true) }
            .task(id: visible && scenePhase == .active) {
                guard visible && scenePhase == .active else { return }
                #if DEBUG
                let arguments = ProcessInfo.processInfo.arguments
                #if targetEnvironment(simulator)
                if arguments.contains("-ui-smartlife") && arguments.contains("-ui-test-empty") {
                    if arguments.contains("-ui-smartlife-setup") { smartSetup = true }
                    else {
                        await smart.refresh()
                        if let page = arguments.first(where: { $0.hasPrefix("-ui-smartlife-plug") }) {
                            await smart.readPlug(id: "previewPlug", force: true)
                            _ = smart.setTariff(id: "previewPlug", text: "5,45")
                            await smart.loadEnergy(id: "previewPlug", month: Date(), force: true)
                            previewPlugPage = page
                        }
                    }
                    return
                }
                #endif
                if arguments.contains("-ui-mock-api") || arguments.contains("-ui-test-empty") { return }
                #endif
                smart.restore()
                while !Task.isCancelled {
                    if smart.linked { await smart.refresh() }
                    do { try await Task.sleep(for: .seconds(150)) } catch { return }
                }
            }
            .heaterPageBackground().navigationTitle("Мои устройства")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) { InboxBell() }
                    #if DEBUG
                    ToolbarItem(placement: .topBarLeading) {
                        if ProcessInfo.processInfo.arguments.contains("-ui-test-empty") {
                            Button("Демо") { showingDemo = true }.accessibilityIdentifier("openDemo")
                        }
                    }
                    #endif
                }
                .safeAreaInset(edge: .bottom) {
                    VStack(spacing: 10) {
                        Button("Добавить устройство") { addOptions = true }.buttonStyle(ActionStyle())
                            .confirmationDialog("Добавить устройство", isPresented: $addOptions, titleVisibility: .visible) {
                                Button("Подключить модуль") { adding = true }
                                Button("Добавить отопитель") { addingHeater = true }
                                if store.devices.contains(where: { $0.cloudDeviceID != nil }) {
                                    Button("Восстановить связь с сервером") {
                                        scanningServerRelink = true
                                        scanningAccount = true
                                    }
                                }
                                Button("Отмена", role: .cancel) {}
                            }
                        if !smart.linked {
                            Button { smartSetup = true } label: {
                                Label("Импорт из Smart Life", systemImage: "square.and.arrow.down")
                                    .font(.body.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
                                    .contentShape(Rectangle())
                            }.accessibilityIdentifier("importSmartLife")
                        }
                        if store.devices.isEmpty {
                            if restoring {
                                ProgressView("Восстанавливаем…")
                            } else {
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: 16) { restoreActions }.fixedSize(horizontal: true, vertical: false)
                                    VStack(spacing: 0) { restoreActions }
                                }.font(.footnote)
                            }
                        }
                        Text("Версия приложения \(Self.appVersion) · сборка \(Self.appBuild)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("appVersion")
                    }.disabled(restoring).padding(.horizontal).padding(.bottom, 8).background(DashboardBackdrop.bottom)
                }
                .onAppear {
                    visible = true
                    #if DEBUG
                    let arguments = ProcessInfo.processInfo.arguments
                    if arguments.contains("-ui-preview-dashboard") && arguments.contains("-ui-test-empty")
                        && arguments.contains("-ui-mock-api") {
                        showingDemo = true
                    }
                    #endif
                }
                .onDisappear { visible = false }
                #if DEBUG && targetEnvironment(simulator)
                .onAppear {
                    previewWeather = WeatherSample.preview && !store.devices.isEmpty
                    previewSettings = SettingsHomeView.preview && !store.devices.isEmpty
                }
                .onChange(of: smart.devices.first?.id) { _, firstID in
                    let flags = ProcessInfo.processInfo.arguments
                    if firstID == "previewSensor" && flags.contains("-ui-smartlife-detail") && flags.contains("-ui-smartlife") {
                        previewSensor = true
                    }
                }
                .navigationDestination(item: $previewPlugPage) { page in
                    switch page {
                    case "-ui-smartlife-plug-info": SmartLifePlugInfo(store: smart, deviceID: "previewPlug")
                    case "-ui-smartlife-plug-chart": SmartLifeEnergyView(store: smart, deviceID: "previewPlug")
                    default: SmartLifePlugView(store: smart, deviceID: "previewPlug")
                    }
                }
                .navigationDestination(isPresented: $previewSensor) {
                    SmartLifeDetail(store: smart, deviceID: "previewSensor")
                }
                .navigationDestination(isPresented: $previewSettings) {
                    if let first = store.devices.first { SettingsHomeView(deviceID: first.id) }
                }
                .navigationDestination(isPresented: $previewWeather) {
                    if let first = store.devices.first { Dashboard(deviceID: first.id) }
                }
                #endif
                .sheet(isPresented: $adding) { SetupView() }
                .sheet(isPresented: $addingHeater) { AddHeaterView() }
                .sheet(isPresented: $smartSetup) { SmartLifeSetup(store: smart) }
                .fullScreenCover(isPresented: $showingDemo) { DemoView() }
                .fullScreenCover(isPresented: $scanningAccount, onDismiss: { confirmTransfer = transferCode != nil }) {
                    QRScanner(purpose: .heaterAccount) { transferCode = AccountTransferCode($0) }
                }
                .alert("Войти по QR-коду?", isPresented: $confirmTransfer, presenting: transferCode) { code in
                    Button("Войти") {
                        transferCode = nil
                        if scanningServerRelink {
                            scanningServerRelink = false
                            Task { await relinkServer(using: code) }
                        } else {
                            Task { await restoreDevices(using: code) }
                        }
                    }
                    Button("Отмена", role: .cancel) { transferCode = nil }
                } message: { _ in
                    Text("Этот iPhone получит доступ к управлению отопителями. Продолжайте, только если администратор выдал этот код лично вам.")
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .background { confirmTransfer = false; transferCode = nil }
                }
                .alert("Восстановление устройств", isPresented: Binding(get: { restoreMessage != nil }, set: { if !$0 { restoreMessage = nil } })) {
                    Button("Понятно") { restoreMessage = nil }
                } message: { Text(restoreMessage ?? "") }
        }
    }
    @ViewBuilder private var restoreActions: some View {
        Button {
            guard !restoring, store.devices.isEmpty else { return }
            do {
                try restoration.checkTransferAllowed()
                scanningServerRelink = false
                scanningAccount = true
            } catch { restoreMessage = ((error as? RestoreFailure) ?? .readKey).message }
        } label: {
            Label("Войти по QR-коду", systemImage: "qrcode.viewfinder").frame(minHeight: 44)
        }.accessibilityIdentifier("signInByQR")
        Button { Task { await restoreDevices() } } label: {
            Text("Восстановить устройства").frame(minHeight: 44)
        }
    }

    @MainActor private var restoration: DeviceRestoration {
        DeviceRestoration(isEmpty: { store.devices.isEmpty }, restore: store.restoreCards)
    }

    @MainActor private func restoreDevices(using code: AccountTransferCode? = nil) async {
        guard !restoring, store.devices.isEmpty else { return }
        restoring = true
        defer { restoring = false }
        do {
            let found = try await restoration.run(using: code)
            restoreMessage = found ? "Устройства восстановлены. Их можно переименовать в настройках." : "В этой учётной записи нет устройств."
        } catch { restoreMessage = ((error as? RestoreFailure) ?? .devices).message }
    }

    @MainActor private func relinkServer(using code: AccountTransferCode) async {
        guard !restoring else { return }
        restoring = true
        defer { restoring = false }
        let flow = ServerRelink(deviceIDs: { Set(store.devices.compactMap(\.cloudDeviceID)) })
        do {
            try await flow.run(using: code)
            PushDelivery.shared.activate(store)
            smart.registrationRetry.removeAll()
            smart.startMetering()
            restoreMessage = "Доступ к серверу восстановлен. Сохранённые устройства остались на месте."
        } catch { restoreMessage = ((error as? RestoreFailure) ?? .exchange).message }
    }
}

struct HeaterGlyph: View {
    var body: some View {
        GeometryReader { geometry in
            let size = min(geometry.size.width, geometry.size.height)
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.1)
                    .stroke(amber, style: StrokeStyle(lineWidth: size * 0.045, lineCap: .round))
                    .frame(width: size * 0.78, height: size * 0.34).offset(y: size * 0.18)
                Path { path in
                    path.move(to: CGPoint(x: size * 0.19, y: size * 0.68))
                    path.addLine(to: CGPoint(x: size * 0.81, y: size * 0.68))
                    for x in [CGFloat(0.35), 0.5, 0.65] {
                        path.move(to: CGPoint(x: size * x, y: size * 0.43))
                        path.addCurve(to: CGPoint(x: size * x, y: size * 0.08), control1: CGPoint(x: size * (x - 0.10), y: size * 0.32), control2: CGPoint(x: size * (x + 0.10), y: size * 0.2))
                    }
                }.stroke(amber, style: StrokeStyle(lineWidth: size * 0.04, lineCap: .round))
            }.frame(width: size, height: size)
        }.accessibilityHidden(true)
    }
}

private struct DeviceRow: View {
    @EnvironmentObject private var store: HeaterStore
    let device: SavedDevice
    let enabled: Bool
    @State private var status: HeaterStatus?
    @State private var connected = false
    @State private var attempted = false
    @State private var issue: DeviceConnectionIssue?
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "heater.vertical").font(.title2).foregroundStyle(amber)
            VStack(alignment: .leading, spacing: 5) {
                Text(device.name).font(.headline)
                if let number = device.heaterNumber {
                    Text("№\(number) · ESP32\(device.moduleID.map { " " + String($0.suffix(4)) } ?? "")")
                        .font(.caption.weight(.semibold)).foregroundStyle(amber)
                }
                HStack(spacing: 5) {
                    if let stateColor {
                        Circle().fill(stateColor).frame(width: 7, height: 7).accessibilityHidden(true)
                    }
                    Text(detail).foregroundStyle(stateColor ?? .secondary)
                }.font(.caption)
            }
            Spacer()
            if let climate = status?.controllerClimate {
                Grid(alignment: .trailing, horizontalSpacing: 5, verticalSpacing: 6) {
                    GridRow {
                        Image(systemName: SmartLifeSensorMetric.temperature.symbol)
                            .foregroundStyle(SmartLifeSensorMetric.temperature.tint)
                            .frame(width: 16).accessibilityHidden(true)
                        Text(climate.temperatureText)
                    }
                    GridRow {
                        Image(systemName: SmartLifeSensorMetric.humidity.symbol)
                            .foregroundStyle(SmartLifeSensorMetric.humidity.tint)
                            .frame(width: 16).accessibilityHidden(true)
                        Text(climate.humidityText)
                    }
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .monospacedDigit()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Наш пульт, температура \(climate.temperatureText), влажность \(climate.humidityText)")
            }
            Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }.padding().background { HeaterCardSurface() }
        .contentShape(Rectangle())
        .task(id: enabled) {
            guard enabled else { return }
            while !Task.isCancelled {
                do {
                    let current = try await store.readStatus(for: device)
                    guard !Task.isCancelled else { return }
                    issue = nil
                    status = current; connected = true; attempted = true
                    store.observe(device: device, status: current)
                } catch {
                    guard !Task.isCancelled else { return }
                    issue = error as? DeviceConnectionIssue
                    status = nil; connected = false; attempted = true
                    store.observe(device: device, status: nil)
                }
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }
    private var detail: String {
        guard attempted else { return "Проверка связи…" }
        guard connected else { return issue?.label ?? "Модуль недоступен" }
        guard let status, status.fresh else { return "Модуль в сети · Нет ответа отопителя" }
        if status.state == "OFF" { return "В ожидании" }
        return status.russianState
    }
    private var stateColor: Color? {
        guard connected, let status, status.fresh else { return nil }
        switch status.state {
        case "RUNNING": return .green
        case "OFF": return .blue
        default: return nil
        }
    }
}

struct ActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle()).foregroundStyle(.black).background(amber.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct Dashboard: View {
    @EnvironmentObject var store: HeaterStore
    @EnvironmentObject private var updates: FirmwareTracker
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var showSettings = false
    @State private var showFaultGuide = false
    @State private var showClimate = false
    @State private var showHistory = false
    @State private var showFuel = false
    @State private var showWeather = false
    @StateObject private var fuel = DashboardFuelStore()
    @StateObject private var weather: WeatherStore
    @State private var climateDisabledUntil = Date.distantPast
    @State private var heartbeat = Date()
    let deviceID: UUID
    init(deviceID: UUID) {
        self.deviceID = deviceID
        _weather = StateObject(wrappedValue: WeatherStore.forDashboard(deviceID))
    }
    var device: SavedDevice? { store.devices.first { $0.id == deviceID } }
    var body: some View {
        Group {
            if let device {
                GeometryReader { proxy in
                    let _ = heartbeat
                    let recording = store.recordingTimer(for: device)?.label()
                    let status = online ? store.status : nil
                    let tank = fuel.value(for: device, status: status)
                    let layout = DashboardLayout(size: proxy.size, recording: recording != nil,
                                                 fuelLines: tank.detailLines)
                    let indicators = HeaterIndicators(status)
                    DashboardPanel(
                        layout: layout, heaterNumber: device.isSecond || store.hasChildren(device) ? device.heaterNumber : nil,
                        deviceName: device.name, state: title,
                        online: online, local: online && store.localRoute,
                        climate: DashboardClimate(status: status),
                        exchanger: status?.validCaseTemperature == nil ? nil : status?.caseTemperatureText,
                        fuel: tank,
                        controls: controls(layout, device),
                        grid: DashboardGrid(layout: layout, pump: indicators.pump, fan: indicators.fan,
                                            glowPlug: indicators.glowPlug, purge: indicators.purge),
                        voltage: status?.voltageText,
                        supplyWarning: SupplyWarning.check(status?.displayVoltage, nominal: SupplyWarning.profile(device.id)),
                        fault: HeaterFaultState(status: status),
                        openFaultGuide: { showFaultGuide = true },
                        back: { dismiss() }, settings: { showSettings = true }, attach: attachTestSensor,
                        openHistory: { showHistory = true }, openFuel: { showFuel = true }, recordingText: recording,
                        notice: {
                            if !device.isSecond { FirmwareBadge(deviceID: deviceID) }
                            if let control = status?.climateControl, control.enabled || [6,7,8,10,11,12,13].contains(control.reason) {
                                ClimateControlBanner(control: control, device: device, open: { showClimate = true },
                                                     disabled: { climateDisabledUntil = Date().addingTimeInterval(5) })
                            } else if heartbeat < climateDisabledUntil, status?.climateControl?.enabled == false {
                                Label("Климат-контроль отключён", systemImage: "checkmark.circle")
                                    .font(.subheadline).foregroundStyle(.green)
                            }
                            if !online {
                                Text(store.connectionIssue?.explanation ?? "Проверьте подключение к сети.")
                                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            } else if let status, status.version == "V1", status.state == "RUNNING",
                                      status.fresh, status.adjustment == nil {
                                Text(status.v1Setting ?? (status.v1Control == true
                                     ? "Ждём свежую настройку отопителя" : "Регулировка V1 недоступна"))
                                    .font(.footnote).foregroundStyle(.secondary).accessibilityIdentifier("v1Readings")
                            }
                            if let progress = store.commandProgress {
                                ProgressView(progress).font(.subheadline).accessibilityIdentifier("commandProgress")
                            }
                        }, power: { power(device, layout) },
                        weather: weather.dashboardWeather, onWeather: { showWeather = true }
                    )
                }
                .refreshable {
                    let clock = ContinuousClock()
                    let until = clock.now.advanced(by: .milliseconds(500))
                    async let updateFuel: Void = fuel.refresh(for: device, store: store)
                    await store.refreshManually(device)
                    await updateFuel
                    try? await clock.sleep(until: until)
                }
                .navigationTitle(device.name).navigationBarTitleDisplayMode(.inline)
                    .toolbar(.hidden, for: .navigationBar)
                    .navigationDestination(isPresented: $showHistory) {
                        MeasurementHistoryView(source: .device(device, store))
                    }
                    .navigationDestination(isPresented: $showSettings) { SettingsHomeView(deviceID: deviceID) }
                    .navigationDestination(isPresented: $showFuel) { FuelView(device: device) }
                // A sheet keeps the dashboard's single status poll alive while reading the guide.
                .sheet(isPresented: $showClimate) { ClimateControlView(device: device) }
                .sheet(isPresented: $showWeather) { WeatherSettings(weather: weather) }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    #if DEBUG && targetEnvironment(simulator)
                    if WeatherSample.preview {
                        await weather.selectCity(WeatherSample.city)
                        if ProcessInfo.processInfo.arguments.contains("-ui-weather-sheet") {
                            try? await Task.sleep(for: .seconds(1))
                            if !Task.isCancelled { showWeather = true }
                        }
                        return
                    }
                    #endif
                    await weather.runWhileVisible()
                }
                .sheet(isPresented: $showFaultGuide) {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let reading = online ? store.status : nil
                        FaultGuideView(state: HeaterFaultState(status: reading), v1: reading?.version == "V1",
                                       device: device, voltage: reading?.displayVoltage)
                    }
                    .presentationDetents([.large])
                }
                .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { heartbeat = $0 }
                .task(id: scenePhase == .active && !showSettings ? DashboardFuelStore.Key(device) : nil) {
                    guard scenePhase == .active, !showSettings else { return }
                    await fuel.run(for: device, store: store)
                }
                .task(id: scenePhase == .active ? V1RecordingKey(device) : nil) {
                    guard scenePhase == .active else { return }
                    await store.monitorRecording(device)
                }
                .onAppear { store.activate(deviceID) }
                .onDisappear { store.deselect(deviceID) }
                .task(id: scenePhase) {
                    guard !Task.isCancelled else { return }
                    guard scenePhase == .active else { store.deselect(deviceID); return }
                    store.select(deviceID)
                    store.connectionIssue = nil
                    store.moduleOnline = false
                    while !Task.isCancelled {
                        await store.refresh(device)
                        #if DEBUG
                        if ProcessInfo.processInfo.arguments.contains("-ui-manual-refresh") { return }
                        #endif
                        try? await Task.sleep(for: .seconds(3))
                    }
                }
            } else {
                Text("Устройство удалено").frame(maxWidth: .infinity, maxHeight: .infinity)
                    .heaterPageBackground().onAppear { dismiss() }
            }
        }.alert("Внимание", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) { Button("Понятно") { store.message = nil } } message: { Text(store.message ?? "") }
    }
    private var online: Bool { store.isSelected(deviceID) && store.moduleOnline }
    private var transitionMessage: String {
        guard online, let status = store.status, status.fresh else { return "Нет подтверждённых данных о состоянии" }
        switch status.state {
        case "STARTUP", "WARMING", "WARM WAIT", "PRE-RUN": return "Идёт запуск. Для остановки используйте штатную панель."
        case "SHUTDOWN", "SHUTTING", "COOLING": return "Дождитесь окончания продувки"
        default: return "Нет подтверждённых данных о состоянии"
        }
    }
    var title: String {
        guard online else { return store.connectionIssue?.label ?? "Модуль недоступен" }
        guard let status = store.status, status.fresh else { return "Нет ответа отопителя" }
        return status.state == "OFF" ? "В режиме ожидания" : status.russianState
    }
    var canAdjust: Bool {
        guard online, !updates.pending(deviceID), let status = store.status, status.adjustment != nil, !store.busy else { return false }
        return true
    }
    var adjustmentValue: String {
        guard let status = store.status, status.adjustment != nil else { return "—" }
        if status.version == "V1", status.mode == "MANUAL", let level = status.powerLevel { return "H\(level)" }
        if status.mode == "AUTO", let value = status.setpoint, let degrees = Int(exactly: value) { return "\(degrees) °C" }
        if status.mode == "MANUAL", let value = status.pumpFrequencyText { return value }
        return "—"
    }
    private var attachTestSensor: (() -> Void)? {
        #if DEBUG
        if online && ProcessInfo.processInfo.arguments.contains("-ui-mock-attach-climate") {
            return { Task { await (store.api as? FixtureHeaterAPI)?.attachSensor() } }
        }
        #endif
        return nil
    }

    private func controls(_ layout: DashboardLayout, _ device: SavedDevice) -> DashboardAdjustment {
        let status = online ? store.status : nil
        let mode = status?.adjustment == nil ? nil : status?.mode
        return DashboardAdjustment(
            layout: layout, automatic: mode.map { $0 == "AUTO" },
            standby: status?.fresh == true && status?.state == "OFF",
            value: mode == nil ? "—" : adjustmentValue, enabled: canAdjust,
            decrease: status?.allowsStep(false) == true, increase: status?.allowsStep(true) == true,
            choose: { automatic in
                guard canAdjust else { return }
                Task { await store.command("mode", device: device, desiredMode: automatic ? "AUTO" : "MANUAL") }
            },
            change: { step in
                guard canAdjust, store.status?.allowsStep(step > 0) == true else { return }
                Task { await store.command(step > 0 ? "up" : "down", device: device) }
            }
        )
    }

    @ViewBuilder private func power(_ device: SavedDevice, _ layout: DashboardLayout) -> some View {
        if let request = store.powerRequest, request.deviceID == deviceID {
            PowerHoldButton(layout: layout, stop: !request.turnOn, pending: request.label) {}
                .disabled(true)
        } else if updates.pending(deviceID) && !canStopWhileUpdating {
            Group {
                if updates.errors[deviceID] != nil {
                    Text("Проверяем связь с сервером")
                } else if let restart = updates.restart(deviceID) {
                    FirmwareRestartLabel(restart: restart)
                } else {
                    Text("Обновляется прошивка пульта")
                }
            }.font(.headline).foregroundStyle(amber)
                .frame(maxWidth: .infinity, minHeight: layout.action)
                .background { DashboardGlass(layout: layout) }
        } else if online, let status = store.status, status.stablePower {
            let stop = status.state == "RUNNING"
            PowerHoldButton(layout: layout, stop: stop, device: device) {
                guard online, !powerBlocked, store.status?.stablePower == true,
                      store.status?.state == (stop ? "RUNNING" : "OFF"),
                      !updates.pending(deviceID) || canStopWhileUpdating else { return }
                Task { await store.command("power", device: device, desiredPower: !stop) }
            }.disabled(powerBlocked)
        } else {
            Text(transitionMessage)
                .font(.headline).foregroundStyle(.secondary)
                .multilineTextAlignment(.center).padding(.horizontal, 6)
                .frame(maxWidth: .infinity, minHeight: layout.action)
                .background { DashboardGlass(layout: layout) }
                .accessibilityIdentifier("unknownHeaterState")
        }
    }

    private var powerBlocked: Bool {
        store.busy || store.message != nil || showSettings || showFuel || showClimate ||
            showFaultGuide || showHistory || showWeather || scenePhase != .active
    }

    private var canStopWhileUpdating: Bool {
        guard updates.states[deviceID]?.allowsStop == true, let status = store.status,
              status.fresh, status.state == "RUNNING", let age = status.radioAgeMs else { return false }
        return Double(age) + max(0, status.pulseAge) * 1000 < 10_000
    }

}
