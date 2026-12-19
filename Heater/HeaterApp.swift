import SwiftUI
import Combine

@main struct HeaterApp: App {
    @UIApplicationDelegateAdaptor(NotificationDelegate.self) private var appDelegate
    @ObservedObject private var pushes = PushDelivery.shared
    @StateObject private var store: HeaterStore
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
            .task(id: pushes.token) { await pushes.syncAll(store) }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                Task { await pushes.syncAll(store) }
            }.preferredColorScheme(.dark).tint(amber).scrollBounceBehavior(.basedOnSize, axes: .vertical).scrollIndicators(.hidden, axes: .vertical) }
    }
}

private let amber = Color(red: 1, green: 0.70, blue: 0.41)
private let panel = Color(white: 0.12)

struct DeviceList: View {
    private static let appVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    private static let appBuild = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"

    @EnvironmentObject var store: HeaterStore
    @State private var adding = false
    @State private var showingDemo = false
    @State private var restoring = false
    @State private var restoreMessage: String?
    @State private var visible = true
    @Environment(\.scenePhase) private var scenePhase
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if store.devices.isEmpty {
                        HeaterGlyph().frame(width: 92, height: 92).padding(.top, 70)
                        Text("Добавьте отопитель").font(.title2.bold())
                        Text("Подключите модуль ESP32, чтобы управлять отопителем.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    ForEach(store.devices) { device in
                        VStack(spacing: 6) {
                            NavigationLink { Dashboard(deviceID: device.id) } label: {
                                DeviceRow(device: device, enabled: visible && scenePhase == .active)
                            }.buttonStyle(.plain)
                            FirmwareBadge(deviceID: device.id)
                        }
                    }
                }.padding()
            }.background(Color.black).navigationTitle("Мои устройства")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { InboxBell() }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button { showingDemo = true } label: {
                            Text("Демо")
                                .font(.body.weight(.semibold))
                                .padding(.horizontal, 6)
                                .frame(minWidth: 56, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("openDemo")
                        .accessibilityHint("Открывает демонстрацию без управления вашим отопителем")
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    VStack(spacing: 10) {
                        Button("Добавить устройство") { adding = true }.buttonStyle(ActionStyle())
                        if store.devices.isEmpty {
                            Button(restoring ? "Восстанавливаем…" : "Восстановить устройства") {
                                Task { await restoreDevices() }
                            }.disabled(restoring)
                                .font(.footnote)
                        }
                        Text("Версия приложения \(Self.appVersion) · сборка \(Self.appBuild)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("appVersion")
                    }.padding(.horizontal).padding(.bottom, 8).background(Color.black)
                }
                .onAppear { visible = true }
                .onDisappear { visible = false }
                .sheet(isPresented: $adding) { SetupView() }
                .fullScreenCover(isPresented: $showingDemo) { DemoView() }
                .alert("Восстановление устройств", isPresented: Binding(get: { restoreMessage != nil }, set: { if !$0 { restoreMessage = nil } })) {
                    Button("Понятно") { restoreMessage = nil }
                } message: { Text(restoreMessage ?? "") }
        }
    }
    @MainActor private func restoreDevices() async {
        guard !restoring else { return }
        restoring = true
        defer { restoring = false }
        do {
            guard let token = try CloudTokenStore.load(account: CloudDefaults.address),
                  let url = URL(string: CloudDefaults.address) else {
                restoreMessage = "Ключ не найден. Проверьте ту же учётную запись Apple и связку ключей iCloud на обоих iPhone."
                return
            }
            let client = try CloudClient(baseURL: url, ownerToken: token)
            let remote = try await client.devices()
            for item in remote where !store.devices.contains(where: { $0.cloudDeviceID == item.deviceID }) {
                let suffix = item.moduleID.map { String($0.suffix(4)) } ?? String(item.deviceID.prefix(4))
                store.devices.append(SavedDevice(name: "Отопитель \(suffix)", host: "192.168.4.1",
                    cloudDeviceID: item.deviceID, cloudBaseURL: CloudDefaults.address, moduleID: item.moduleID))
            }
            restoreMessage = remote.isEmpty ? "В этой учётной записи нет устройств." : "Устройства восстановлены. Их можно переименовать в настройках."
        } catch { restoreMessage = "Не удалось восстановить устройства. Проверьте подключение к интернету и повторите." }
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
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let value = status?.roomTemperature { Text("\(value)°C").foregroundStyle(amber) }
            Image(systemName: "chevron.right").foregroundStyle(.secondary)
        }.padding().background(panel, in: RoundedRectangle(cornerRadius: 18))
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
        return status.russianState
    }
}

struct ActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle()).foregroundStyle(.black).background(amber.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 14))
    }
}
struct StopStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle()).foregroundStyle(.white).background(Color(red: 0.53, green: 0.20, blue: 0.17).opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct Dashboard: View {
    @EnvironmentObject var store: HeaterStore
    @EnvironmentObject private var updates: FirmwareTracker
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.dismiss) private var dismiss
    @State private var showSettings = false
    @State private var heartbeat = Date()
    let deviceID: UUID
    var device: SavedDevice? { store.devices.first { $0.id == deviceID } }
    var body: some View {
        Group {
            if let device {
                AdaptiveVerticalScroll {
                    VStack(spacing: 8) {
                        FirmwareBadge(deviceID: deviceID)
                        VStack(spacing: 6) {
                            HStack(spacing: 8) {
                                Circle().fill(store.status?.fresh == true && store.status?.state != "OFF" ? Color.green : Color.gray).frame(width: 11, height: 11)
                                Text(title).font(.title2.bold())
                            }
                            if store.moduleOnline {
                                HStack(spacing: 8) {
                                    #if DEBUG
                                    if ProcessInfo.processInfo.arguments.contains("-ui-mock-attach-climate") {
                                        Button("Модуль в сети") {
                                            Task { await (store.api as? FixtureHeaterAPI)?.attachSensor() }
                                        }.accessibilityIdentifier("attachTestSensor")
                                    } else { Text("Модуль в сети") }
                                    #else
                                    Text("Модуль в сети")
                                    #endif
                                    if let dbm = store.status?.radioSignal {
                                        Label("\(dbm) дБм", systemImage: "antenna.radiowaves.left.and.right")
                                            .accessibilityLabel("Сигнал отопителя \(dbm) дБм")
                                            .foregroundStyle(.secondary)
                                    }
                                }.foregroundStyle(.green).font(.subheadline)
                            } else {
                                Text(store.connectionIssue?.explanation ?? "Проверьте подключение к сети.")
                                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                            }
                            TimelineView(.periodic(from: .now, by: 1)) { _ in
                                DashboardClimateView(climate: DashboardClimate(
                                    status: store.moduleOnline ? store.status : nil
                                ))
                            }
                        }.frame(maxWidth: .infinity).padding(12).background { DashboardCardBackground(color: panel, accent: amber) }
                            .accessibilityElement(children: .contain).accessibilityIdentifier("ambientTemperatureCard")
                            .accessibilityAction(named: "Обновить состояние") {
                                Task { await store.refreshManually(device) }
                            }
                        HeatExchangerCard(value: store.status?.caseTemperatureText ?? "— °C", hasData: store.status?.validCaseTemperature != nil)
                        if let status = store.status, status.version == "V1", status.adjustment == nil {
                            HStack(spacing: 12) {
                                Text("V1").font(.headline).foregroundStyle(amber)
                                Text(status.v1Detail)
                                    .font(status.v1Setting == nil ? .subheadline : .headline)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.padding(12).background(panel, in: RoundedRectangle(cornerRadius: 14))
                                .overlay { RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.13), lineWidth: 1) }
                                .accessibilityElement(children: .combine)
                                .accessibilityIdentifier("v1Readings")
                        } else {
                            HStack {
                                    Text(store.status?.mode == "MANUAL" ? (store.status?.version == "V1" ? "Мощность" : "Частота насоса") : "Заданная температура").frame(maxWidth: 120, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                                    Spacer()
                                    Button("−") { Task { await store.command("down", device: device) } }.buttonStyle(AdjustmentButtonStyle()).accessibilityLabel("Уменьшить").disabled(!canAdjust || store.status?.allowsStep(false) != true)
                                    Text(adjustmentValue).font(.title2.bold()).foregroundStyle(amber)
                                    Button("+") { Task { await store.command("up", device: device) } }.buttonStyle(AdjustmentButtonStyle()).accessibilityLabel("Увеличить").disabled(!canAdjust || store.status?.allowsStep(true) != true)
                            }.padding(12).background(panel, in: RoundedRectangle(cornerRadius: 14))
                                .overlay { RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.13), lineWidth: 1) }
                            HStack(spacing: 0) {
                                modeButton("По температуре", value: "AUTO", device: device)
                                modeButton("По мощности", value: "MANUAL", device: device)
                            }.padding(4).background(panel, in: Capsule())
                        }
                        Text("Работа отопителя").font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading)
                        if store.localRoute {
                            Label("Управление по Wi-Fi", systemImage: "wifi").font(.subheadline).foregroundStyle(amber)
                        }
                        if let progress = store.commandProgress {
                            ProgressView(progress).font(.subheadline).accessibilityIdentifier("commandProgress")
                        }
                        LiveIndicatorGrid(status: store.moduleOnline ? store.status : nil)
                        if updates.pending(deviceID) && !canStopWhileUpdating {
                            Group {
                                if updates.errors[deviceID] != nil {
                                    Text("Проверяем связь с сервером")
                                } else if let restart = updates.restart(deviceID) {
                                    FirmwareRestartLabel(restart: restart)
                                } else {
                                    Text("Обновляется прошивка пульта")
                                }
                            }.font(.headline).foregroundStyle(amber)
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .background(panel, in: RoundedRectangle(cornerRadius: 14))
                        } else if store.status?.fresh == true && store.status?.state == "OFF" {
                            Button("Запустить отопитель") { Task { await store.command("power", device: device, desiredPower: true) } }.buttonStyle(ActionStyle()).disabled(store.status?.stablePower != true || store.busy)
                        } else if store.status?.fresh == true && store.status?.state == "RUNNING" {
                            Button { Task { await store.command("power", device: device, desiredPower: false) } } label: { Label("Остановить отопитель", systemImage: "stop") }.buttonStyle(StopStyle()).disabled(store.status?.stablePower != true || store.busy)
                        } else {
                            Text(transitionMessage)
                                .font(.headline).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, minHeight: 50)
                                .background(panel, in: RoundedRectangle(cornerRadius: 14))
                                .accessibilityIdentifier("unknownHeaterState")
                        }
                        DashboardFooter(voltage: store.status?.voltageText ?? "Нет данных о напряжении", error: store.status?.russianError ?? "Нет данных об ошибках")
                    }.padding(.horizontal, 12).padding(.vertical, 6)
                }
                .refreshable {
                    let clock = ContinuousClock()
                    let until = clock.now.advanced(by: .milliseconds(500))
                    await store.refreshManually(device)
                    try? await clock.sleep(until: until)
                }
                .navigationTitle(device.name).navigationBarTitleDisplayMode(.inline)
                    .toolbar(.hidden, for: .navigationBar)
                    .safeAreaInset(edge: .top, spacing: 0) { DashboardHeader(title: device.name, back: { dismiss() }, settings: { showSettings = true }).background(Color.black) }
                    .navigationDestination(isPresented: $showSettings) { SettingsHomeView(deviceID: deviceID) }
                .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { heartbeat = $0 }
                .onAppear { store.activate(deviceID) }
                .onDisappear { store.deselect(deviceID) }
                .task(id: scenePhase) {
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
            } else { Text("Устройство удалено").onAppear { dismiss() } }
        }.background(Color.black).alert("Внимание", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) { Button("Понятно") { store.message = nil } } message: { Text(store.message ?? "") }
    }
    private var transitionMessage: String {
        guard let status = store.status, status.fresh else { return "Нет подтверждённых данных о состоянии" }
        switch status.state {
        case "STARTUP", "WARMING", "WARM WAIT", "PRE-RUN": return "Идёт запуск. Для остановки используйте штатную панель."
        case "SHUTDOWN", "SHUTTING", "COOLING": return "Дождитесь окончания продувки"
        default: return "Нет подтверждённых данных о состоянии"
        }
    }
    var title: String {
        guard store.moduleOnline else { return store.connectionIssue?.label ?? "Модуль недоступен" }
        guard let status = store.status, status.fresh else { return "Нет ответа отопителя" }
        return status.russianState
    }
    var canAdjust: Bool {
        guard !updates.pending(deviceID), let status = store.status, status.adjustment != nil, !store.busy else { return false }
        return true
    }
    var adjustmentValue: String {
        guard let status = store.status, status.adjustment != nil else { return "—" }
        if status.version == "V1", status.mode == "MANUAL", let level = status.powerLevel { return "H\(level)" }
        if status.mode == "AUTO", let value = status.setpoint { return "\(Int(value)) °C" }
        if status.mode == "MANUAL", let value = status.pump { return String(format: "%.1f Гц", value) }
        return "—"
    }
    func modeButton(_ label: String, value: String, device: SavedDevice) -> some View {
        let current = canAdjust ? store.status?.mode : nil
        let known = current == "AUTO" || current == "MANUAL"
        return Button {
            if known && current != value { Task { await store.command("mode", device: device, desiredMode: value) } }
        } label: {
            Text(label).font(.subheadline.bold()).frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
                .foregroundStyle(current == value ? Color.black : Color.white)
                .background(current == value ? amber : Color.clear, in: Capsule())
        }.disabled(!known || store.busy)
    }
    private var canStopWhileUpdating: Bool {
        guard let info = updates.states[deviceID], info.runningTransfer == true,
              info.phase == "sending", info.progress < 99 else { return false }
        return store.status?.fresh == true && store.status?.state == "RUNNING"
    }

}

private struct LiveIndicatorGrid: View {
    let status: HeaterStatus?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let indicators = HeaterIndicators(status)
            VStack(spacing: 8) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 8) {
                    tile("Насос", indicators.pump, "fuelpump")
                    tile("Вентилятор", indicators.fan, "fan")
                    tile("Свеча накала", indicators.glowPlug, "bolt")
                }
                HStack {
                    tile("Прокачка топлива", .notReported, "priming", horizontal: true)
                    tile("Продувка", indicators.purge, "wind", horizontal: true)
                }
                if let note = indicators.explanation {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func tile(_ title: String, _ reading: HeaterIndicators.Reading, _ icon: String,
                      horizontal: Bool = false) -> some View {
        IndicatorTile(title: title, detail: reading.label, symbol: icon,
                      accent: amber, background: panel, active: reading.active,
                      spinning: reading.active, horizontal: horizontal)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("component-" + icon)
    }
}
