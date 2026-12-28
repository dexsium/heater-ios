import SwiftUI

private let sensorMuted = Color(red: 0.69, green: 0.74, blue: 0.81)
private let sensorGreen = Color(red: 0.47, green: 0.85, blue: 0.39)

struct SmartLifeSensorSummary: View {
    let state: SmartLifeSensorState

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 5, verticalSpacing: 6) {
            reading(.temperature, state.temperature)
            reading(.humidity, state.humidity)
        }
        .font(.subheadline.weight(.semibold))
        .monospacedDigit()
        .lineLimit(1).minimumScaleFactor(0.75)
    }

    private func reading(_ metric: SmartLifeSensorMetric, _ value: Double?) -> some View {
        GridRow {
            Image(systemName: metric.symbol).foregroundStyle(metric.tint)
                .frame(width: 16).accessibilityHidden(true)
            Text(metric.text(value)).foregroundStyle(.white)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(metric.title))
        .accessibilityValue(Text(value == nil ? "Нет данных" : metric.text(value)))
    }
}

private struct SensorHeading: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title).font(.title3.bold()).foregroundStyle(Color(red: 0.82, green: 0.86, blue: 0.93))
            .padding(.leading, 5).padding(.bottom, 12).accessibilityAddTraits(.isHeader)
    }
}

private struct SensorUpdates: ViewModifier {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .heaterPageBackground()
            .refreshable { await store.readSensor(id: deviceID, force: true) }
            .task(id: phase) {
                guard phase == .active else { return }
                while !Task.isCancelled {
                    await store.readSensor(id: deviceID)
                    do { try await Task.sleep(for: .seconds(30)) } catch { return }
                }
            }
    }
}

struct SmartLifeSensorView: View {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .largeTitle) private var valueSize: CGFloat = 44

    var body: some View {
        let state = store.sensorState(deviceID)
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SensorHeading("Показания")
                PlugPanel {
                    if typeSize.isAccessibilitySize {
                        reading(.temperature, state.temperature)
                        PlugLine()
                        reading(.humidity, state.humidity)
                    } else {
                        HStack(spacing: 0) {
                            reading(.temperature, state.temperature)
                            Divider().overlay(DashboardLayout.rule.opacity(0.55)).padding(.vertical, 3)
                            reading(.humidity, state.humidity)
                        }.fixedSize(horizontal: false, vertical: true)
                    }
                }
                Text(receivedText(state))
                    .font(.subheadline).foregroundStyle(sensorMuted).monospacedDigit()
                    .frame(maxWidth: .infinity).padding(.top, 10)
                if let issue = state.issue ?? store.listError {
                    Text(issue).font(.footnote).foregroundStyle(SmartLifeSensorMetric.temperature.tint)
                        .padding(.top, 8)
                }
                SensorHeading("Состояние устройства").padding(.top, 22)
                statusPanel(state)
                NavigationLink {
                    SmartLifeSensorInfo(store: store, deviceID: deviceID)
                } label: {
                    PlugPanel { PlugRow(title: "Сведения об устройстве", arrow: true, height: 32) }
                }
                .buttonStyle(.plain).padding(.top, 26).accessibilityIdentifier("sensorInfo")
            }
            .padding(.horizontal, 18).padding(.top, 26).padding(.bottom, 24)
        }
        .navigationTitle("Датчик температуры и влажности")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Датчик температуры\nи влажности").font(.headline)
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .modifier(SensorUpdates(store: store, deviceID: deviceID))
    }

    private func reading(_ metric: SmartLifeSensorMetric, _ value: Double?) -> some View {
        NavigationLink {
            SmartLifeSensorChart(store: store, deviceID: deviceID, metric: metric)
        } label: {
            VStack(spacing: 11) {
                HStack(spacing: 7) {
                    Image(systemName: metric.symbol).font(.title3).foregroundStyle(metric.tint)
                    Text(metric.title).font(.body).foregroundStyle(sensorMuted)
                }
                .lineLimit(1).minimumScaleFactor(0.67)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(metric.number(value)).font(.system(size: valueSize, weight: .bold)).monospacedDigit()
                    if value != nil { Text(metric.unit).font(.system(size: valueSize * 0.6, weight: .semibold)) }
                }.lineLimit(1).minimumScaleFactor(0.54).foregroundStyle(.white)
            }
            .padding(.vertical, 8).padding(.horizontal, 5)
            .frame(maxWidth: .infinity, minHeight: 104).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(metric.title))
        .accessibilityValue(Text(value == nil ? "Нет данных" : metric.text(value)))
        .accessibilityHint("Открывает график с выбором даты")
        .accessibilityIdentifier(metric == .temperature ? "sensorTemperature" : "sensorHumidity")
    }

    private func receivedText(_ state: SmartLifeSensorState) -> String {
        guard let date = state.received else { return state.loading ? "Получаем показания…" : "Нет данных" }
        let ru = Locale(identifier: "ru_RU")
        let day = Calendar.current.isDateInToday(date) ? "сегодня" :
            date.formatted(.dateTime.day().month(.wide).year().locale(ru))
        let time = date.formatted(.dateTime.hour().minute().second().locale(ru))
        return "Получено \(day) в \(time)"
    }

    private func statusPanel(_ state: SmartLifeSensorState) -> some View {
        let online = store.listError == nil && store.checked != nil ? store.sensor(deviceID)?.online : nil
        let color = online == true ? sensorGreen : online == false ? Color.red : sensorMuted
        return PlugPanel {
            HStack(spacing: 8) {
                Text("Связь").foregroundStyle(sensorMuted)
                Spacer(minLength: 4)
                Circle().fill(color).frame(width: 10, height: 10).accessibilityHidden(true)
                Text(online == true ? "В сети" : online == false ? "Не в сети" : "Нет данных").foregroundStyle(color)
            }.frame(minHeight: 38).accessibilityElement(children: .combine)
            PlugLine()
            HStack(spacing: 8) {
                Text("Заряд батареи").foregroundStyle(sensorMuted)
                Spacer(minLength: 4)
                if let charge = state.battery {
                    let level = Int((charge / 25).rounded()) * 25
                    Image(systemName: "battery.\(level)percent")
                        .foregroundStyle(charge <= 10 ? Color.red : charge <= 25 ? SmartLifeSensorMetric.temperature.tint : sensorGreen)
                        .accessibilityHidden(true)
                }
                Text(state.batteryText).monospacedDigit()
            }.frame(minHeight: 38).accessibilityElement(children: .combine)
        }
    }
}

private struct SmartLifeSensorInfo: View {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String
    @State private var numericSetting: SmartLifeSensorSetting?

    var body: some View {
        let state = store.sensorState(deviceID)
        let settings = state.settings
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let device = store.sensor(deviceID) {
                    SensorHeading("Об устройстве")
                    PlugPanel {
                        PlugRow(title: "Название", value: device.displayName)
                        PlugLine()
                        PlugRow(title: "Категория", value: device.displayCategory ?? "Датчик температуры и влажности")
                        PlugLine()
                        PlugRow(title: "Идентификатор", value: "…\(device.id.suffix(6))")
                    }
                    SensorHeading("Параметры").padding(.top, 24)
                    PlugPanel {
                        if settings.isEmpty {
                            Text(state.loading ? "Получаем параметры…" : "У датчика нет доступных параметров.")
                                .foregroundStyle(sensorMuted).frame(maxWidth: .infinity, alignment: .leading)
                        }
                        ForEach(settings) { item in
                            if item.id != settings.first?.id { PlugLine() }
                            parameter(item)
                        }
                    }
                    if settings.contains(where: { !$0.editable }) {
                        Text("Параметры без стрелки доступны только для просмотра.")
                            .font(.footnote).foregroundStyle(sensorMuted).padding(.top, 8)
                    }
                    if state.saving { ProgressView("Проверяем изменение…").padding(.top, 10) }
                    if let issue = state.commandIssue ?? state.issue ?? store.listError {
                        Text(issue).font(.footnote).foregroundStyle(SmartLifeSensorMetric.temperature.tint)
                            .padding(.top, 8)
                    }
                    archiveInfo
                } else {
                    Text("Датчик больше не доступен в этом аккаунте.")
                }
            }.padding(.horizontal, 18).padding(.vertical, 22)
        }
        .navigationTitle("Сведения об устройстве").navigationBarTitleDisplayMode(.inline)
        .modifier(SensorUpdates(store: store, deviceID: deviceID))
        .sheet(item: $numericSetting) { item in
            if let range = item.numeric {
                SensorNumberSheet(store: store, deviceID: deviceID, item: item, range: range)
            }
        }
    }

    @ViewBuilder private var archiveInfo: some View {
        let status = store.sensorArchives[deviceID]
        SensorHeading("История на сервере").padding(.top, 24)
        PlugPanel {
            PlugRow(title: "Запись", value: status?.background == true ? "Круглосуточно" :
                        status?.enabled == true ? "С телефона" : status?.issue == nil ? "Подключаем…" : "Нет связи")
            if let date = status?.lastAt {
                PlugLine()
                PlugRow(title: "Последний замер", value: date.formatted(.dateTime.day().month().hour().minute().locale(Locale(identifier: "ru_RU"))))
            }
        }
        if let message = status?.issue {
            Text(message).font(.footnote).foregroundStyle(SmartLifeSensorMetric.temperature.tint).padding(.top, 8)
        }
    }

    @ViewBuilder private func parameter(_ item: SmartLifeSensorSetting) -> some View {
        if item.numeric != nil {
            Button { numericSetting = item } label: {
                parameterLabel(item)
            }.buttonStyle(.plain).disabled(!store.canEditSensor(deviceID))
        } else if !item.options.isEmpty {
            Menu {
                ForEach(item.options) { option in
                    Button {
                        guard option.value != item.current else { return }
                        Task { await store.applySensor(id: deviceID, setting: item, value: option.value) }
                    } label: {
                        if option.value == item.current { Label(option.title, systemImage: "checkmark") }
                        else { Text(option.title) }
                    }
                }
            } label: {
                parameterLabel(item)
            }
            .buttonStyle(.plain).disabled(!store.canEditSensor(deviceID))
            .accessibilityHint("Открывает список вариантов")
        } else {
            PlugRow(title: item.title, value: item.text, accent: sensorMuted, height: 44)
        }
    }

    private func parameterLabel(_ item: SmartLifeSensorSetting) -> some View {
        HStack(spacing: 8) {
            PlugRow(title: item.title, value: item.text, height: 44)
            Image(systemName: "chevron.down").font(.footnote.weight(.semibold))
                .foregroundStyle(sensorMuted).accessibilityHidden(true)
        }.contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

private struct SensorNumberSheet: View {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String
    let item: SmartLifeSensorSetting
    let range: SmartLifeSensorRange
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @FocusState private var focused: Bool

    var body: some View {
        let value = range.value(input)
        let state = store.sensorState(deviceID)
        let changed = state.value(item.code) != item.current
        let valid = value.flatMap { state.command(for: item.code, value: $0) } != nil
        NavigationStack {
            HeaterForm {
                Section {
                    Text(item.title).font(.headline)
                    HStack {
                        TextField("Значение", text: $input).keyboardType(.numbersAndPunctuation)
                            .monospacedDigit().focused($focused)
                        Text(range.unit).foregroundStyle(sensorMuted)
                    }
                } footer: {
                    Text(range.hint)
                    if changed { Text("Показание изменилось. Откройте параметр заново.").foregroundStyle(.orange) }
                    else if value == nil { Text("Проверьте диапазон и шаг.").foregroundStyle(.orange) }
                }
            }
            .navigationTitle("Изменить значение").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") {
                        guard let value else { return }
                        dismiss()
                        Task { await store.applySensor(id: deviceID, setting: item, value: value) }
                    }
                    .disabled(changed || !valid || !store.canEditSensor(deviceID))
                }
            }
            .onAppear { input = range.input; focused = true }
        }
        .presentationDetents([.medium, .large])
    }
}
