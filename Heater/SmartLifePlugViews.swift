import SwiftUI

private let plugAmber = Color(red: 1, green: 0.66, blue: 0.025)
private let plugBlue = Color(red: 0.36, green: 0.69, blue: 1)
private let plugHint = Color(red: 0.78, green: 0.83, blue: 0.92)

struct PlugPanel<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 0) { content }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background {
                shape.fill(LinearGradient(
                    colors: [Color(red: 0.085, green: 0.177, blue: 0.26),
                             Color(red: 0.04, green: 0.105, blue: 0.165),
                             Color(red: 0.076, green: 0.15, blue: 0.22)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay { shape.strokeBorder(DashboardLayout.rule.opacity(0.55), lineWidth: 0.65) }
                    .allowsHitTesting(false)
            }
    }
}

struct PlugLine: View {
    var body: some View { Divider().overlay(DashboardLayout.rule.opacity(0.55)) }
}

struct PlugRow: View {
    let title: String
    var value: String = ""
    var arrow = false
    var accent: Color = .white
    var height: CGFloat = 38

    var body: some View {
        HStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    Text(verbatim: title).fixedSize()
                    Spacer(minLength: 0)
                    Text(verbatim: value).foregroundStyle(accent).fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: title)
                    if !value.isEmpty { Text(verbatim: value).foregroundStyle(accent) }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
            }
            if arrow { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).accessibilityHidden(true) }
        }
        .font(.body).monospacedDigit().multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: height).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct PlugPowerButton: View {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String
    let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let state = store.plugState(deviceID)
        let available = store.canControlPlug(deviceID) && state.toggle != nil
        let color = available || state.saving ? (state.relay == true ? plugAmber : plugBlue) : Color.gray
        let size: CGFloat = compact ? 46 : 134
        let label = state.saving ? "Проверяем…" : state.relay == nil ? "Нет данных" :
            state.relay == true ? "Выключить" : "Включить"
        Button {
            guard let command = state.toggle else { return }
            Task { await store.applyPlug(id: deviceID, command: command) }
        } label: {
            VStack(spacing: 5) {
                ZStack {
                    Circle().fill(RadialGradient(colors: [color.opacity(0.30), color.opacity(0.14)],
                                                 center: .center, startRadius: 0, endRadius: size * 0.56))
                    Circle().strokeBorder(color, lineWidth: compact ? 1.7 : 3.5)
                    if state.saving {
                        ProgressView().tint(color).controlSize(compact ? .regular : .large)
                    } else {
                        Image(systemName: "power").font(.system(size: size * 0.46, weight: .semibold))
                            .foregroundStyle(color).shadow(color: color.opacity(0.25), radius: 5)
                    }
                }
                .frame(width: size, height: size)
                .animation(reduced ? nil : .easeInOut(duration: 0.18), value: state.relay)
                if !compact { Text(label).font(.headline).foregroundStyle(.white) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!available)
        .accessibilityLabel(Text(verbatim: label + " · " + (store.socket(deviceID)?.displayName ?? "Розетка")))
        .accessibilityValue(Text(state.relay == nil ? "Состояние неизвестно" : state.relay == true ? "Включено" : "Выключено"))
        .accessibilityIdentifier(compact ? "plugQuickPower" : "plugPower")
    }
}

private struct PlugHeading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.headline).padding(.leading, 9).padding(.bottom, 7)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct PlugIssue: View {
    let state: SmartLifePlugState
    let listIssue: String?
    var body: some View {
        if let message = state.commandIssue ?? state.issue ?? listIssue {
            Label(message, systemImage: "exclamationmark.circle").font(.footnote)
                .foregroundStyle(plugAmber).fixedSize(horizontal: false, vertical: true)
        } else if state.received != nil && state.toggle == nil {
            Text("Tuya не предоставила управление реле этой розетки.").font(.footnote).foregroundStyle(plugHint)
        }
    }
}

struct SmartLifePlugView: View {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String
    @Environment(\.scenePhase) private var phase
    @State private var editTariff = false
    @State private var editTimer = false
    @State private var editCounter = false
    @State private var today = Date()

    var body: some View {
        let state = store.plugState(deviceID)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                PlugPowerButton(store: store, deviceID: deviceID, compact: false)
                    .frame(maxWidth: .infinity).padding(.top, 12).padding(.bottom, 18)
                PlugIssue(state: state, listIssue: store.listError)
                PlugHeading("Показания").padding(.top, 8)
                meter(state, energy: store.energySnapshot(id: deviceID))
                readingTime(state)
                PlugHeading("Счётчик электроэнергии").padding(.top, 12)
                Button { editCounter = true } label: {
                    PlugPanel {
                        if let counter = store.energySnapshot(id: deviceID).counter {
                            VStack(spacing: 0) {
                                PlugRow(title: "Начальное показание", value: SmartLifeEnergySnapshot.kWh(counter.reading), arrow: true, height: 44)
                                Text(Date(timeIntervalSince1970: TimeInterval(counter.at)), format: .dateTime.day().month().year().hour().minute())
                                    .environment(\.timeZone, TimeZone(secondsFromGMT: 6 * 3600)!)
                                    .font(.caption).foregroundStyle(plugHint).frame(maxWidth: .infinity, alignment: .leading)
                                PlugLine()
                                PlugRow(title: "Текущее показание", value: counter.covered > 0 ? "≈ " + SmartLifeEnergySnapshot.kWh(counter.current) : "Нет данных", height: 44)
                                PlugLine()
                                PlugRow(title: "Расход с начального показания", value: counter.covered > 0 ? "≈ " + SmartLifeEnergySnapshot.kWh(counter.energy) : "Нет данных", height: 44)
                                Text("Расчёт по мощности розетки. Учтено \(counter.covered / 60) из \(counter.elapsed / 60) мин · время Омска.")
                                    .font(.caption).foregroundStyle(plugHint).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        } else {
                            PlugRow(title: "Задать начальное показание", arrow: true, height: 44)
                        }
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("plugCounter")
                PlugHeading("Устройство").padding(.top, 6)
                devicePanel(state)
                NavigationLink {
                    SmartLifePlugInfo(store: store, deviceID: deviceID)
                } label: {
                    PlugPanel { PlugRow(title: "Сведения об устройстве", arrow: true, height: 24) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(.top, 18).accessibilityIdentifier("plugInfo")
                PlugArchivePanel(store: store, deviceID: deviceID).padding(.top, 16)
            }.padding(.horizontal, 16).padding(.bottom, 24)
        }
        .heaterPageBackground()
        .navigationTitle(store.socket(deviceID)?.displayName ?? "Умная розетка")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await update(force: true) }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                today = Date()
                await store.liveRead(id: deviceID)
                do { try await Task.sleep(for: .seconds(store.liveInterval(deviceID))) } catch { return }
            }
        }
        .task(id: phase == .active ? SmartLifeEnergySnapshot.key(today, period: .day) : "") {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await store.syncArchive(id: deviceID, action: .history)
                guard !Task.isCancelled else { return }
                await store.loadEnergy(id: deviceID, month: Date(), force: false)
                do { try await Task.sleep(for: .seconds(90)) } catch { return }
            }
        }
        .sheet(isPresented: $editTariff) { PlugTariffSheet(store: store, deviceID: deviceID) }
        .sheet(isPresented: $editCounter) { PlugCounterSheet(store: store, deviceID: deviceID) }
        .sheet(isPresented: $editTimer) { PlugTimerSheet(store: store, deviceID: deviceID) }
    }

    private func update(force: Bool) async {
        today = Date()
        await store.refresh(force: force)
        guard !Task.isCancelled else { return }
        await store.readPlug(id: deviceID, force: true)
        guard !Task.isCancelled else { return }
        await store.loadEnergy(id: deviceID, month: today, force: force)
    }

    private func meter(_ state: SmartLifePlugState, energy: SmartLifeEnergySnapshot) -> some View {
        let key = SmartLifeEnergySnapshot.key(today, period: .day)
        let daily = energy.dayTotal(key)
        let estimate = energy.estimateLabel(key)
        let watts = store.liveWatts(deviceID)
        let price = energy.priceText(day: key, watts: watts)
        return PlugPanel {
            HStack(spacing: 10) {
                Image(systemName: "bolt").font(.title2.weight(.medium)).foregroundStyle(plugAmber)
                Text("Мощность").foregroundStyle(plugHint)
                Spacer(minLength: 0)
                Text(verbatim: store.powerLabel(deviceID)).monospacedDigit()
                    .font(.title.bold()).lineLimit(1).minimumScaleFactor(0.65).layoutPriority(1)
            }.padding(.bottom, 5).accessibilityElement(children: .combine)
            PlugLine()
            HStack(spacing: 16) {
                metric("Напряжение", value: state.meter("cur_voltage"))
                Divider().overlay(DashboardLayout.rule.opacity(0.6))
                metric("Ток", value: state.meter("cur_current"))
            }.padding(.vertical, 6).fixedSize(horizontal: false, vertical: true)
            PlugLine()
            Button { editTariff = true } label: {
                PlugRow(title: daily == nil ? "Стоимость" : "Стоимость за сутки", value: price,
                        arrow: true, accent: energy.tariff == nil ? plugAmber : .white, height: 44)
            }.buttonStyle(.plain).accessibilityHint("Стоимость за сегодня. Изменить тариф за киловатт-час")
                .accessibilityIdentifier("plugTariff")
            PlugLine()
            NavigationLink {
                SmartLifeEnergyView(store: store, deviceID: deviceID)
            } label: {
                PlugRow(title: "Расход за сутки", value: daily.map { (estimate == nil ? "" : "≈ ") + SmartLifeEnergySnapshot.kWh($0) } ??
                        (watts != nil ? "Идёт расчёт" : energy.loading ? "Загрузка…" : "Нет данных"), arrow: true, height: 44)
            }.buttonStyle(.plain).accessibilityHint("График по дням и месяцам").accessibilityIdentifier("plugHistory")
            if let estimate {
                Text(verbatim: estimate).font(.caption).foregroundStyle(plugHint).frame(maxWidth: .infinity, alignment: .leading)
            } else if let problem = energy.issue, daily == nil && watts == nil {
                Text(problem).font(.caption).foregroundStyle(plugAmber).frame(maxWidth: .infinity, alignment: .leading)
            }
            if let tariff = energy.tariff, let watts, daily != nil {
                Text("Сейчас \(SmartLifeEnergySnapshot.rubles(watts * tariff / 1000))/ч при тарифе \(SmartLifeEnergySnapshot.format(tariff, max: 4)) ₽/кВт·ч")
                    .font(.caption).foregroundStyle(plugHint).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }
        }
    }

    private func metric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.subheadline).foregroundStyle(plugHint)
            Text(verbatim: value).font(.title3.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.67)
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func readingTime(_ state: SmartLifePlugState) -> some View {
        Group {
            if let when = state.received {
                let time = when.formatted(.dateTime.hour().minute().second().locale(Locale(identifier: "ru_RU")))
                Text("Получено в \(time)").monospacedDigit()
            } else {
                Text(state.loading ? "Получаем показания…" : "Нет свежих данных")
            }
        }
        .font(.subheadline)
        .padding(.horizontal, 8)
        .padding(.top, 10)
    }

    private func devicePanel(_ state: SmartLifePlugState) -> some View {
        let online = store.listError == nil && store.checked != nil ? store.socket(deviceID)?.online : nil
        let timer = state.timerCode
        let seconds = timer.flatMap(state.seconds)
        let editable = timer.flatMap { state.schema.countdownRange(for: $0) } != nil
        return PlugPanel {
            HStack {
                Text("Подключение")
                Spacer(minLength: 6)
                let color = online == true ? Color.green : online == false ? Color.red : Color.secondary
                Circle().fill(color).frame(width: 10, height: 10).accessibilityHidden(true)
                Text(online == true ? "В сети" : online == false ? "Не в сети" : "Нет данных").foregroundStyle(color)
            }.frame(minHeight: 32).accessibilityElement(children: .combine)
            PlugLine()
            PlugRow(title: "Реле", value: state.relay.map { $0 ? "Включено" : "Выключено" } ?? "—")
            PlugLine()
            Button { editTimer = true } label: {
                PlugRow(title: "Таймер", value: seconds.map(SmartLifePlugState.duration) ?? "Недоступен",
                        arrow: editable, height: 40)
            }.buttonStyle(.plain).disabled(!editable || !store.canControlPlug(deviceID))
        }
    }
}

private struct PlugCounterSheet: View {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String
    @Environment(\.dismiss) private var dismiss
    @State private var reading = ""
    @State private var at = Date()
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("Показание, кВт·ч", text: $reading).keyboardType(.decimalPad)
                DatePicker("Дата и время · Омск", selection: $at, in: ...Date())
                    .environment(\.timeZone, TimeZone(secondsFromGMT: 6 * 3600)!)
                if let error { Text(error).foregroundStyle(.red) }
                Button("Сохранить") {
                    guard let value = SmartLifeEnergySnapshot.parseTariff(reading) else {
                        error = "Введите корректное показание."; return
                    }
                    saving = true
                    Task {
                        do { try await store.savePlugCounter(id: deviceID, reading: value, at: at); dismiss() }
                        catch { self.error = "Не удалось сохранить показание на сервере." }
                        saving = false
                    }
                }.disabled(saving)
            }
            .navigationTitle("Начальное показание")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } } }
            .onAppear {
                if let counter = store.energySnapshot(id: deviceID).counter {
                    reading = String(format: "%.4f", locale: Locale(identifier: "ru_RU"), counter.reading)
                    at = Date(timeIntervalSince1970: TimeInterval(counter.at))
                }
            }
        }
    }
}

struct SmartLifePlugInfo: View {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let state = store.plugState(deviceID)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let device = store.socket(deviceID) {
                    PlugHeading("Об устройстве")
                    PlugPanel {
                        PlugRow(title: "Модель", value: device.displayProductName ?? "—")
                        PlugLine()
                        PlugRow(title: "Категория Tuya", value: device.displayCategory ?? "—")
                        PlugLine()
                        PlugRow(title: "ID устройства", value: "…\(device.id.suffix(6))")
                    }
                    PlugHeading("Параметры").padding(.top, 24)
                    PlugPanel {
                        selection("После подачи питания", code: "relay_status", state: state)
                        PlugLine()
                        selection("Индикатор", code: "light_mode", state: state)
                        PlugLine()
                        binary("Защита от перезаряда", code: "overcharge_switch", state: state)
                        PlugLine()
                        binary("Защита от детей", code: "child_lock", state: state)
                    }
                    if state.saving { ProgressView("Проверяем изменение…").tint(plugAmber).padding(.top, 10) }
                    PlugIssue(state: state, listIssue: store.listError).padding(.top, 8)
                    if state.received != nil && !state.saving && !editableSettings(state) {
                        Text("Для части параметров Tuya разрешает только просмотр.")
                            .foregroundStyle(plugHint).font(.footnote).padding(.top, 5)
                    }
                    PlugHeading("Диагностика").padding(.top, 24)
                    PlugPanel {
                        PlugRow(title: "Код ошибки", value: state.reading("fault"))
                        PlugLine()
                        NavigationLink {
                            PlugDiagnostics(store: store, deviceID: deviceID)
                        } label: {
                            PlugRow(title: "Калибровка и служебные данные", arrow: true, height: 44)
                        }.buttonStyle(.plain)
                    }
                    Text("Только чтение").font(.footnote).foregroundStyle(plugHint)
                        .padding(.leading, 9).padding(.top, 8)
                } else {
                    Text("Розетка больше не доступна в этом аккаунте.")
                }
            }.padding(.horizontal, 16).padding(.vertical, 16)
        }
        .navigationTitle("Сведения об устройстве").navigationBarTitleDisplayMode(.inline)
        .heaterPageBackground()
        .refreshable {
            await store.refresh(force: true)
            await store.readPlug(id: deviceID, force: true)
        }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await store.refresh()
                await store.readPlug(id: deviceID)
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    private func editableSettings(_ state: SmartLifePlugState) -> Bool {
        ["relay_status", "light_mode"].allSatisfy { !state.schema.options(for: $0).isEmpty } &&
        ["overcharge_switch", "child_lock"].allSatisfy { state.command(for: $0, value: .bool(true)) != nil }
    }

    private func label(for option: String, code: String) -> String {
        switch (code, option) {
        case ("relay_status", "memory"), ("relay_status", "last"): return "Как было"
        case ("relay_status", "on"), ("relay_status", "power_on"): return "Включать"
        case ("relay_status", "off"), ("relay_status", "power_off"): return "Не включать"
        case ("light_mode", "none"), ("light_mode", "off"): return "Всегда выключен"
        case ("light_mode", "on"): return "Всегда включён"
        case ("light_mode", "relay"): return "По реле"
        case ("light_mode", "pos"), ("light_mode", "position"): return "Обратно реле"
        default: return "Неизвестный режим"
        }
    }

    @ViewBuilder private func selection(_ title: String, code: String, state: SmartLifePlugState) -> some View {
        let options = state.schema.options(for: code)
        let current = state.option(code)
        let text = current.map { label(for: $0, code: code) } ?? "Нет данных"
        if let current, !options.isEmpty {
            settingMenu(title, code: code, current: current, options: options,
                        name: { label(for: $0, code: code) }, value: SmartLifeValue.string)
        } else {
            PlugRow(title: title, value: text, accent: plugHint, height: 44)
        }
    }

    @ViewBuilder private func binary(_ title: String, code: String, state: SmartLifePlugState) -> some View {
        if let current = state.flag(code), state.command(for: code, value: .bool(true)) != nil {
            settingMenu(title, code: code, current: current, options: [true, false],
                        name: { $0 ? "Вкл." : "Выкл." }, value: SmartLifeValue.bool)
        } else {
            PlugRow(title: title, value: state.reading(code), accent: plugHint, height: 44)
        }
    }

    private func settingMenu<Choice: Hashable>(
        _ title: String, code: String, current: Choice, options: [Choice],
        name: @escaping (Choice) -> String, value: @escaping (Choice) -> SmartLifeValue
    ) -> some View {
        Menu {
            ForEach(options, id: \.self) { option in
                Button {
                    guard option != current else { return }
                    let target = value(option)
                    Task {
                        let latest = store.plugState(deviceID)
                        guard store.canControlPlug(deviceID), latest.value(code) == value(current),
                              let command = latest.command(for: code, value: target) else { return }
                        await store.applyPlug(id: deviceID, command: command)
                    }
                } label: {
                    if option == current { Label(name(option), systemImage: "checkmark") }
                    else { Text(name(option)) }
                }
            }
        } label: {
            HStack(spacing: 8) {
                PlugRow(title: title, value: name(current), height: 44)
                Image(systemName: "chevron.down").font(.footnote.weight(.semibold))
                    .foregroundStyle(plugHint).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!store.canControlPlug(deviceID))
        .accessibilityLabel(Text(title))
        .accessibilityValue(Text(name(current)))
        .accessibilityHint("Открывает список вариантов")
    }
}

private struct PlugDiagnostics: View {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String
    private let displayed: Set<String> = ["switch", "switch_1", "countdown", "countdown_1", "relay_status",
        "light_mode", "overcharge_switch", "child_lock", "cur_voltage", "cur_power", "cur_current", "add_ele", "fault"]

    var body: some View {
        let state = store.plugState(deviceID)
        let rows = state.readings.filter { !displayed.contains(String($0.id.split(separator: "#").first ?? "")) }
        HeaterList {
            Section {
                if rows.isEmpty { Text("Нет дополнительных данных.") }
                ForEach(rows) { item in
                    PlugRow(title: item.title, value: item.value)
                }
            } footer: {
                Text("Коэффициенты калибровки и служебные данные розетки доступны только для чтения.")
            }
        }
        .navigationTitle("Калибровка и данные").navigationBarTitleDisplayMode(.inline)
        .refreshable { await store.readPlug(id: deviceID, force: true) }
    }
}

private struct PlugTariffSheet: View {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            HeaterForm {
                Section {
                    HStack {
                        TextField("Цена за 1 кВт·ч", text: $input).keyboardType(.decimalPad)
                            .monospacedDigit().focused($focused)
                        Text("₽/кВт·ч").foregroundStyle(plugHint)
                    }
                } footer: {
                    if !input.isEmpty && SmartLifeEnergySnapshot.parseTariff(input) == nil {
                        Text("Введите неотрицательную цену, до четырёх знаков после запятой.").foregroundStyle(plugAmber)
                    } else {
                        Text("Тариф сохраняется для этой розетки на iPhone. Стоимость за сегодня и за выбранный период рассчитывается по текущему тарифу.")
                    }
                }
                if store.energySnapshot(id: deviceID).tariff != nil {
                    Button("Убрать тариф", role: .destructive) {
                        if store.setTariff(id: deviceID, text: "") { dismiss() }
                    }
                }
            }
            .navigationTitle("Тариф на электроэнергию").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        if store.setTariff(id: deviceID, text: input) { dismiss() }
                    }.disabled(SmartLifeEnergySnapshot.parseTariff(input) == nil)
                }
            }
            .onAppear {
                if let rate = store.energySnapshot(id: deviceID).tariff {
                    input = rate.formatted(.number.locale(Locale(identifier: "ru_RU")).grouping(.never).precision(.fractionLength(0...4)))
                }
                focused = true
            }
        }.presentationDetents([.medium, .large])
    }
}

private struct PlugTimerSheet: View {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String
    @Environment(\.dismiss) private var dismiss
    @State private var hours = 0
    @State private var minutes = 15
    @State private var seconds = 0

    var body: some View {
        let state = store.plugState(deviceID)
        let duration = hours * 3600 + minutes * 60 + seconds
        NavigationStack {
            HeaterForm {
                if let code = state.timerCode, let limits = state.schema.countdownRange(for: code) {
                    Section {
                        Picker("Часы", selection: $hours) { ForEach(0...(limits.max / 3600), id: \.self) { Text("\($0)") } }
                        Picker("Минуты", selection: $minutes) { ForEach(0..<60, id: \.self) { Text("\($0)") } }
                        Picker("Секунды", selection: $seconds) { ForEach(0..<60, id: \.self) { Text("\($0)") } }
                    } footer: {
                        Text("Таймер выполняет сама розетка. Максимум \(SmartLifePlugState.duration(limits.max)), шаг \(limits.step) с.")
                    }
                    let command = state.command(for: code, value: .number(Double(duration)))
                    Section {
                        Button(state.relay == true ? "Выключить через \(SmartLifePlugState.duration(duration))" :
                                "Включить через \(SmartLifePlugState.duration(duration))") {
                            if let command { submit(command) }
                        }.disabled(command == nil || duration == 0 || state.relay == nil || !store.canControlPlug(deviceID))
                        if (state.seconds(code) ?? 0) > 0, let cancel = state.command(for: code, value: .number(0)) {
                            Button("Отменить таймер", role: .destructive) { submit(cancel) }.disabled(!store.canControlPlug(deviceID))
                        }
                    }
                    if state.saving { ProgressView("Проверяем таймер…") }
                    if let issue = state.commandIssue { Text(issue).foregroundStyle(plugAmber) }
                } else {
                    Text("Настройка таймера недоступна для этой розетки.")
                }
            }
            .navigationTitle("Таймер розетки").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
        }.presentationDetents([.medium, .large])
    }

    private func submit(_ command: SmartLifePlugCommand) {
        Task { if await store.applyPlug(id: deviceID, command: command) { dismiss() } }
    }
}

struct PlugArchivePanel: View {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String

    var body: some View {
        let snapshot = store.energySnapshot(id: deviceID)
        let busy = store.archiveChanges.contains(deviceID)
        PlugPanel {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Учёт на сервере", systemImage: "externaldrive.connected.to.line.below")
                        .foregroundStyle(plugAmber).font(.headline)
                    Spacer(minLength: 4)
                    if busy { ProgressView().tint(plugAmber) }
                }
                if let issue = snapshot.serverIssue {
                    Text(issue).font(.footnote).foregroundStyle(plugAmber)
                }
                if snapshot.background {
                    Text("Учёт работает и при закрытом приложении. Сутки по Омску.")
                } else if snapshot.serverEnabled {
                    Text("Пока записываются показания с iPhone. Проверим фоновый доступ автоматически.")
                } else {
                    Text("Подключаем запись. До подключения расход рассчитывает iPhone.")
                }
                if let at = snapshot.serverLast {
                    let stamp = at.formatted(.dateTime.day().month().hour().minute().second().locale(Locale(identifier: "ru_RU")))
                    Text(snapshot.serverHasPower ? "Последняя запись · \(stamp)" : "Нет показаний · \(stamp)")
                        .monospacedDigit()
                }
                Text("Сервер использует ключ проекта Tuya для чтения мощности. Управление идёт с iPhone.")
                    .font(.caption)
            }.font(.footnote).foregroundStyle(plugHint).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
