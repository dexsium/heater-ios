import SwiftUI

@main struct HeaterApp: App {
    @StateObject private var store = HeaterStore()
    var body: some Scene {
        WindowGroup { DeviceList().environmentObject(store).preferredColorScheme(.dark) }
    }
}

private let amber = Color(red: 1, green: 0.70, blue: 0.41)
private let panel = Color(white: 0.12)

struct DeviceList: View {
    @EnvironmentObject var store: HeaterStore
    @State private var adding = false
    @State private var showingDemo = false
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if store.devices.isEmpty {
                        Image(systemName: "heater.vertical").font(.system(size: 62)).foregroundStyle(amber).padding(.top, 70)
                        Text("Добавьте отопитель").font(.title2.bold())
                        Text("Подключите модуль ESP32, чтобы управлять отопителем.").foregroundStyle(.secondary).multilineTextAlignment(.center)
                    }
                    ForEach(store.devices) { device in
                        NavigationLink { Dashboard(deviceID: device.id) } label: {
                            HStack { Image(systemName: "heater.vertical").foregroundStyle(amber); Text(device.name).font(.headline); Spacer(); Image(systemName: "chevron.right") }.padding().background(panel, in: RoundedRectangle(cornerRadius: 18))
                        }.buttonStyle(.plain)
                    }
                    Button("Добавить устройство") { adding = true }.buttonStyle(ActionStyle())
                    if store.devices.isEmpty {
                        Button("Демо") { showingDemo = true }
                            .frame(maxWidth: .infinity, minHeight: 50)
                            .foregroundStyle(amber)
                            .overlay(RoundedRectangle(cornerRadius: 14).stroke(amber))
                            .accessibilityIdentifier("openDemo")
                    }
                }.padding()
            }.background(Color.black).navigationTitle("Мои устройства")
                .sheet(isPresented: $adding) { SetupView() }
                .fullScreenCover(isPresented: $showingDemo) { DemoView() }
        }
    }
}

struct ActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.headline).frame(maxWidth: .infinity, minHeight: 50).foregroundStyle(.black).background(amber.opacity(configuration.isPressed ? 0.7 : 1), in: RoundedRectangle(cornerRadius: 14))
    }
}

struct Dashboard: View {
    @EnvironmentObject var store: HeaterStore
    @Environment(\.scenePhase) var scenePhase
    let deviceID: UUID
    var device: SavedDevice? { store.devices.first { $0.id == deviceID } }
    var body: some View {
        Group {
            if let device {
                ScrollView {
                    VStack(spacing: 16) {
                        VStack(spacing: 8) {
                            Text(title).font(.title2.bold())
                            Text(store.moduleOnline ? "Модуль в сети" : "Модуль недоступен").foregroundStyle(store.moduleOnline ? Color.green : Color.secondary)
                            Text(store.status?.completeTelemetry == true ? store.status?.ambient.map { "\(Int($0))°" } ?? "—°" : "—°").font(.system(size: 90, weight: .bold)).foregroundStyle(amber)
                            Text("В помещении").foregroundStyle(.secondary)
                            HStack {
                                Text("Заданная температура")
                                Spacer()
                                Button("−") { Task { await store.command("down", device: device) } }.font(.title).frame(width: 44, height: 44)
                                Text(store.status?.completeTelemetry == true && store.status?.mode == "AUTO" ? store.status?.setpoint.map { "\(Int($0)) °C" } ?? "—" : "—").font(.title2.bold()).foregroundStyle(amber)
                                Button("+") { Task { await store.command("up", device: device) } }.font(.title).frame(width: 44, height: 44)
                            }.padding().background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14))
                        }.padding().background(panel, in: RoundedRectangle(cornerRadius: 20))
                        Button("Режим: \(store.status?.completeTelemetry == true ? (store.status?.mode == "AUTO" ? "по температуре" : "по мощности") : "нет данных")") { Task { await store.command("mode", device: device) } }.buttonStyle(ActionStyle()).disabled(store.status?.completeTelemetry != true || store.busy)
                        Text("Работа отопителя").font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading)
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                            tile("Насос", "Нет данных", "fuelpump")
                            tile("Вентилятор", "Нет данных", "fan")
                            tile("Свеча накала", "Нет данных", "bolt")
                            tile("Прокачка топлива", "Нет данных", "drop")
                            tile("Продувка", store.status?.fresh == true && store.status?.state == "COOLING" ? "Охлаждение" : "Нет данных", "wind")
                        }
                        Button(store.status?.state == "OFF" ? "Запустить отопитель" : "Остановить отопитель") { Task { await store.command("power", device: device) } }.buttonStyle(ActionStyle()).disabled(store.status?.stablePower != true || store.busy)
                        HStack { Text(store.status?.completeTelemetry == true ? store.status?.voltage.map { String(format: "%.1f В", locale: Locale(identifier: "ru_RU"), $0) } ?? "Нет данных о напряжении" : "Нет данных о напряжении"); Spacer(); Text(store.status?.russianError ?? "Нет данных об ошибках") }.font(.footnote)
                    }.padding()
                }.navigationTitle(device.name).navigationBarTitleDisplayMode(.inline).toolbar { NavigationLink { SettingsHomeView(deviceID: deviceID) } label: { Image(systemName: "gearshape") } }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    store.status = nil
                    store.moduleOnline = false
                    while !Task.isCancelled { await store.refresh(device); try? await Task.sleep(nanoseconds: 3_000_000_000) }
                }
            } else { Text("Устройство удалено") }
        }.background(Color.black).alert("Внимание", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) { Button("Понятно") { store.message = nil } } message: { Text(store.message ?? "") }
    }
    var title: String {
        guard store.moduleOnline else { return "Модуль недоступен" }
        guard let status = store.status, status.fresh else { return "Нет ответа отопителя" }
        switch status.state { case "OFF": return "Выключен"; case "RUNNING": return "Работает"; case "COOLING": return "Охлаждение"; case "STARTUP": return "Запуск"; default: return "Переходное состояние" }
    }
    func tile(_ title: String, _ detail: String, _ icon: String) -> some View {
        VStack(spacing: 8) { Image(systemName: icon).font(.title).foregroundStyle(amber); Text(title).font(.headline); Text(detail).font(.caption).foregroundStyle(.secondary) }.frame(maxWidth: .infinity, minHeight: 110).background(panel, in: RoundedRectangle(cornerRadius: 16))
    }
}
