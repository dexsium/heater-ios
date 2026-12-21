import SwiftUI

// All live values are re-read for this device. The demo never opens a transport.
struct ClimateControlView: View {
    let device: SavedDevice?
    @EnvironmentObject private var store: HeaterStore
    @EnvironmentObject private var updates: FirmwareTracker
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var latest: HeaterStatus?
    @State private var demoValue = ClimateControlState([1, 1, 22, 2, 0, 0, 0])
    @State private var mode = 1
    @State private var target = 22
    @State private var gap = 2
    @State private var loaded: Int?
    @State private var fetching = false
    @State private var saving = false
    @State private var didRead = false
    @State private var confirmation: ClimateChange?
    @State private var message: String?

    private var demo: Bool { device == nil }
    private var live: ClimateControlState? { demo ? demoValue : latest?.climateControl }
    private var active: Bool { live?.enabled == true }
    private var sensor: String { demo ? "18,5 °C" : latest?.controllerClimate?.temperatureText ?? "—" }
    private var orange: Color { DashboardLayout.orange }

    private func reason(_ reading: HeaterStatus?) -> String? {
        guard let device else { return nil }
        guard let reading else { return didRead ? "Нет связи с пультом. Состояние автоматики неизвестно." : "Получаем показания…" }
        if reading.version == "V2" { return "Климат-контроль доступен для отопителей V1." }
        guard let control = reading.climateControl else {
            return "Нужны прошивка 30 или новее и свежий ответ пульта V1."
        }
        if control.enabled { return nil }
        if updates.pending(device.id) || updates.submittingCommand(device.id) { return "Дождитесь завершения операции." }
        guard reading.controllerClimate != nil else { return "Нет свежих показаний SHT31. Проверьте подключение датчика пульта." }
        guard reading.fresh, (reading.radioAgeMs ?? .max) < 10000 else { return "Ждём свежий ответ отопителя." }
        guard reading.errorName == "NORMAL" else { return "Проверьте ошибки отопителя." }
        if !reading.stablePower { return "Дождитесь окончания запуска или продувки." }
        if reading.state == "RUNNING" && reading.adjustment == nil { return "Ждём подтверждения режима V1." }
        return nil
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = DashboardLayout(size: proxy.size)
            VStack(spacing: 0) {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Закрыть климат-контроль")
                    Text("Климат-контроль").font(.title3.bold()).frame(maxWidth: .infinity)
                    Button { Task { await refresh() } } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 44, height: 44)
                    }.disabled(demo || saving || fetching).accessibilityLabel("Обновить показания")
                }.buttonStyle(.plain).padding(.horizontal, 8)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if demo { Text("ДЕМО · Без подключения к отопителю").foregroundStyle(orange).font(.footnote.bold()) }
                        if let device, device.isSecond || store.secondDevice(for: device) != nil {
                            Text("«\(device.name)» · настройки действуют только для этого отопителя. Датчик SHT31 общий и измеряет температуру рядом с ESP32. Для регулировки по датчику в другой комнате используйте режим «По температуре» на главном экране соответствующего отопителя.")
                                .font(.subheadline).foregroundStyle(DashboardLayout.hint)
                        }
                        readings(layout)
                        modes(layout).disabled(active || saving)
                        degrees(layout).disabled(active || saving)
                        if let hint = reason(latest) {
                            Text(hint).font(.subheadline).foregroundStyle(DashboardLayout.hint)
                        }
                        if let message { Text(message).font(.subheadline).accessibilityIdentifier("climateMessage") }
                        submitButton
                        Text(active
                            ? "Отключение автоматики не останавливает отопитель. Последняя мощность может сохраниться. Для изменения настроек сначала отключите автоматику."
                            : "Пульт регулирует нагрев без телефона и интернета. Обычная остановка сохраняет режим. Изменение мощности вручную, потеря датчика или радиосвязи, ошибка и перезагрузка отключают автоматику. Отопитель при этом может продолжать работу.")
                            .font(.footnote).foregroundStyle(DashboardLayout.hint)
                    }.padding(16)
                }
            }.foregroundStyle(.white).heaterPageBackground()
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(saving)
        .task(id: scene) {
            guard scene == .active, !demo else { return }
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .alert("Включить климат-контроль?", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), presenting: confirmation) { change in
            Button("Отмена", role: .cancel) {}
            Button(change.mode == 2 ? "Разрешить автозапуск" : "Включить") {
                Task { await apply(change) }
            }
        } message: { change in
            Text((device?.isSecond == true ? "Будет использован общий датчик у ESP32. " : "") + (change.mode == 2
                ? "Остановка при \(change.target) °C, повторный пуск при \(change.target - change.gap) °C или ниже. Даже после ручной остановки отопитель может запуститься без телефона. Чтобы отменить автозапуск, отключите климат-контроль. Проверьте, что ваша модель и условия установки допускают автоматический запуск."
                : "Пульт перейдёт к регулировке мощности по своему датчику. Запуск и остановка останутся ручными."))
        }
    }

    private func readings(_ layout: DashboardLayout) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Наш пульт · SHT31", systemImage: "thermometer.medium").font(.headline)
            Text(sensor).font(.system(size: 42, weight: .bold, design: .rounded)).monospacedDigit()
            if let live {
                Label(live.description, systemImage: active ? "checkmark.circle.fill" : "pause.circle")
                    .foregroundStyle(active ? Color.green : DashboardLayout.hint).font(.subheadline.weight(.medium))
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18).background { DashboardGlass(layout: layout) }
    }

    private func modes(_ layout: DashboardLayout) -> some View {
        VStack(spacing: 0) {
            choice(1, "Только мощность", "Пульт меняет мощность от H1 до H6. При избытке тепла остаётся H1.")
            Divider().overlay(Color.white.opacity(0.2))
            choice(2, "Мощность и автозапуск", "Пульт остановит нагрев при достижении цели. После остывания снова запустит отопитель, даже если вы остановили его вручную.")
        }.padding(.horizontal, 16).background { DashboardGlass(layout: layout) }
    }

    private func choice(_ id: Int, _ name: String, _ detail: String) -> some View {
        Button {
            mode = id
            message = nil
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: mode == id ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(mode == id ? orange : DashboardLayout.hint)
                VStack(alignment: .leading, spacing: 4) {
                    Text(name).font(.headline)
                    Text(detail).font(.subheadline).foregroundStyle(DashboardLayout.hint)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.vertical, 16).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(mode == id ? .isSelected : [])
    }

    private func degrees(_ layout: DashboardLayout) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Stepper(value: $target, in: 8...35) {
                Text("Цель · \(target) °C").font(.title3.bold()).monospacedDigit()
            }
            if mode == 2 {
                Divider()
                Stepper(value: $gap, in: 1...5) { Text("Снижение на \(gap) °C") }
                Text("Повторный пуск при \(target-gap) °C").font(.headline).foregroundStyle(orange)
                Text("После подтверждения «Выключен» пульт ждёт минимум 5 минут. Температура должна оставаться на пороге пуска или ниже 30 секунд.")
                    .font(.footnote).foregroundStyle(DashboardLayout.hint)
            }
        }.padding(18).background { DashboardGlass(layout: layout) }
    }

    private var submitButton: some View {
        Button {
            guard let old = live, let change = ClimateChange(old, enable: !old.enabled,
                mode: mode, target: target, gap: gap, running: demo || latest?.state == "RUNNING") else { return }
            message = nil
            if change.enable { confirmation = change }
            else { Task { await apply(change) } }
        } label: {
            Text(saving ? "Ждём подтверждение…" : (active ? "Отключить автоматику" : "Включить климат-контроль"))
                .font(.headline).frame(maxWidth: .infinity, minHeight: 56)
                .background(orange, in: RoundedRectangle(cornerRadius: 18))
        }.buttonStyle(.plain)
            .disabled(saving || live == nil || reason(latest) != nil)
            .opacity(live == nil || reason(latest) != nil ? 0.5 : 1)
            .accessibilityIdentifier("climateSubmit")
    }

    private func display(_ reading: HeaterStatus?) {
        latest = reading
        didRead = true
        if let current = reading?.climateControl, loaded != current.revision {
            mode = current.mode
            target = current.target
            gap = current.gap
            loaded = current.revision
            message = nil
        }
    }

    @MainActor private func refresh() async {
        guard let device, !saving, !fetching, !store.busy else { return }
        fetching = true
        defer { fetching = false }
        let result = try? await store.readStatus(for: device)
        guard !Task.isCancelled, !saving else { return }
        display(result)
    }

    @MainActor private func apply(_ change: ClimateChange) async {
        guard !saving, scene == .active else { return }
        guard let device else {
            if let current = demoValue {
                demoValue = ClimateControlState([current.next, change.mode, change.target, change.gap,
                                                change.enable ? 1 : 0, change.enable ? 1 : 0, 0])
            }
            return
        }
        saving = true
        defer { saving = false }
        let result = await store.changeClimate(device, change: change) { status in
            scene == .active && (!change.enable || reason(status) == nil)
        }
        display(result.reading)
        message = result.message
    }
}

extension HeaterStore {
    // Both the settings page and the dashboard wait for the device revision.
    // No fallback send on a second route if submission becomes ambiguous.
    func changeClimate(_ device: SavedDevice, change: ClimateChange,
                       allowed: (HeaterStatus) -> Bool) async -> (reading: HeaterStatus?, message: String?) {
        guard !busy else { return (nil, "Дождитесь завершения команды.") }
        busy = true
        defer { busy = false }
        var submitted = false
        do {
            let route = try await commandRoute(device)
            let current = route.status
            guard !Task.isCancelled, allowed(current),
                  devices.contains(where: { $0.id == device.id && $0.cloudDeviceID == device.cloudDeviceID && $0.host == device.host }),
                  let state = current.climateControl, state.revision == change.revision,
                  state.enabled != change.enable,
                  !change.enable || (current.state == "RUNNING") == change.running
            else { return (current, "Состояние изменилось. Проверьте режим и показания.") }
            submitted = true
            if let (client, id) = route.cloud {
                try await client.configureClimate(deviceID: id, action: change.action)
            } else if let lan = route.lan {
                try await lan.send(change.action, target: false, mode: nil, id: UUID())
            } else { return (current, "Нужна авторизованная связь с пультом.") }

            let clock = ContinuousClock()
            let limit = clock.now.advanced(by: .seconds(12))
            while clock.now < limit {
                try await Task.sleep(for: .milliseconds(1200))
                guard let result = try? await readStatus(for: device),
                      let live = result.climateControl, live.revision != change.revision else { continue }
                return (result, change.confirmed(live) ? nil : "Пульт вернул другие настройки. Проверьте текущий режим.")
            }
        } catch CloudClient.Failure.conflict {
            return (nil, "Пульт занят или данные изменились. Проверьте показания.")
        } catch { }
        return (nil, submitted
            ? "Нет подтверждения. Автоматика может оставаться включённой. Обновите показания перед новой командой."
            : "Не удалось проверить пульт. Настройки не отправлены.")
    }
}

struct ClimateControlBanner: View {
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.scenePhase) private var scene
    @State private var cancelling = false
    let control: ClimateControlState
    let device: SavedDevice
    let open: () -> Void
    let disabled: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: open) {
                VStack(alignment: .leading, spacing: 3) {
                    Label(control.enabled ? "\(control.mode == 2 ? "Автозапуск" : "Только мощность") · \(control.target) °C" : "Климат-контроль выключен",
                          systemImage: control.enabled ? "thermometer.medium" : "exclamationmark.triangle")
                        .font(.subheadline.bold()).foregroundStyle(DashboardLayout.orange)
                    Text(control.description).font(.footnote).foregroundStyle(DashboardLayout.hint)
                }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }.accessibilityIdentifier("climateBanner")
            if control.enabled {
                Button {
                    guard !cancelling, let request = ClimateChange(control, enable: false, mode: control.mode,
                        target: control.target, gap: control.gap, running: store.status?.state == "RUNNING") else { return }
                    cancelling = true
                    Task { @MainActor in
                        defer { cancelling = false }
                        let result = await store.changeClimate(device, change: request) { _ in scene == .active }
                        if let problem = result.message { store.message = problem }
                        await store.refresh(device)
                        if result.message == nil, result.reading?.climateControl?.enabled == false,
                           store.status?.climateControl?.enabled != true { disabled() }
                    }
                } label: {
                    Text(cancelling ? "Проверяем…" : "Отключить")
                        .font(.subheadline.bold()).padding(.horizontal, 12).frame(minHeight: 44)
                        .background(Color.white.opacity(0.12), in: Capsule())
                }.disabled(cancelling || store.busy)
                    .accessibilityLabel("Отключить климат-контроль")
                    .accessibilityHint("Работающий отопитель продолжит работу")
                    .accessibilityIdentifier("disableClimate")
            }
        }.buttonStyle(.plain).padding(.bottom, 6)
    }
}
