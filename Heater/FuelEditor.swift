import SwiftUI

struct FuelEditor: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: HeaterStore
    let device: SavedDevice
    let onSaved: (FuelReport) -> Void
    @State private var draft: FuelDraft
    @State private var selected: String
    @State private var volume = ""
    @State private var minutes = ""
    @State private var saving = false
    @State private var warning: String?
    @State private var conflict = false
    @FocusState private var typing: Bool

    init(device: SavedDevice, report: FuelReport, mode: FuelEdit, onSaved: @escaping (FuelReport) -> Void) {
        self.device = device
        self.onSaved = onSaved
        _draft = State(initialValue: FuelDraft(report: report, mode: mode))
        _selected = State(initialValue: report.current.flatMap { FuelReport.phases.contains($0) ? $0 : nil } ?? "H1")
    }

    private var pendingMeasurement: Bool {
        draft.mode == .rates && (!volume.isEmpty || !minutes.isEmpty)
    }

    var body: some View {
        NavigationStack {
            HeaterForm {
                switch draft.mode {
                case .rates: calibration
                case .tank: tank
                case .refill: refill
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .disabled(saving || conflict)
            .navigationTitle(draft.mode.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }.disabled(saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() }
                    else {
                        Button(draft.mode == .refill ? "Добавить" : "Сохранить") {
                            guard let change = draft.change else { return }
                            typing = false
                            saving = true
                            Task { await save(change) }
                        }.disabled(conflict || pendingMeasurement || draft.change == nil)
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Готово") { typing = false }
                }
            }
            .alert("Топливо", isPresented: Binding(get: { warning != nil }, set: { if !$0 { warning = nil } })) {
                Button("Понятно") { if conflict { dismiss() } }
            } message: { Text(warning ?? "") }
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(saving)
    }

    private func field(_ title: String, _ input: Binding<String>, _ unit: String, hint: String = "—") -> some View {
        HStack {
            Text(title).layoutPriority(1)
            Spacer(minLength: 6)
            TextField(hint, text: input)
                .keyboardType(.decimalPad)
                .focused($typing)
                .multilineTextAlignment(.trailing)
                .monospacedDigit()
                .frame(minWidth: 72, maxWidth: 120)
                .accessibilityLabel("\(title), \(unit)")
            Text(unit).foregroundStyle(.secondary).font(.subheadline)
        }
    }

    private func rateField(_ key: String) -> some View {
        let value = Binding(get: { draft.rates[key] ?? "" }, set: { draft.rates[key] = $0 })
        let invalid = !value.wrappedValue.isEmpty && FuelNumbers.parse(value.wrappedValue, range: 1...10000) == nil
        return field(FuelReport.title(key), value, "л/ч")
            .foregroundStyle(invalid ? Color.orange : Color.primary)
    }

    @ViewBuilder private var calibration: some View {
        Section {
            ForEach(FuelReport.levels, id: \.self) { key in
                rateField(key).accessibilityIdentifier("fuelRate\(key)")
            }
        } header: { Text("Ступени мощности") } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("Для калибровки H1 дождитесь, пока частота насоса установится на 1,4 Гц. Начиная с прошивки 40 сервер учитывает временно повышенную подачу топлива при снижении мощности до H1.")
                Text("Введите расход от 0,001 до 10 л/ч с точностью до 0,001. Пустая строка отключает расчёт для ступени. Изменения действуют на новые показания.")
            }
        }
        Section {
            rateField("START")
            rateField("AUTO")
        } header: { Text("Отдельные средние значения") } footer: {
            Text("В штатном AUTO известна заданная температура, а ступень не передаётся. Укажите средний расход за типичный период AUTO или оставьте поле пустым. Наш климат-контроль учитывает подтверждённые H1–H6.")
        }
        Section {
            Picker("Режим замера", selection: $selected) {
                ForEach(FuelReport.phases, id: \.self) { key in
                    Text(FuelReport.title(key)).tag(key)
                }
            }
            field("Израсходовано", $volume, "л", hint: "0,125")
            field("Длительность", $minutes, "мин")
            if let rate = FuelNumbers.measuredRate(liters: volume, minutes: minutes) {
                let formatted = FuelNumbers.format(Double(rate) / 1000)
                Button("Вставить \(formatted) л/ч · \(FuelReport.title(selected))") {
                    draft.rates[selected] = formatted
                    volume = ""
                    minutes = ""
                    typing = false
                }
            } else if !volume.isEmpty && !minutes.isEmpty {
                Text("Проверьте объём и время замера.").foregroundStyle(.orange)
            }
            if pendingMeasurement {
                Button("Очистить замер") {
                    volume = ""
                    minutes = ""
                    typing = false
                }
            }
        } header: { Text("Рассчитать по замеру") } footer: {
            Text("Для H1–H6 берите время и расход при одной стабильной мощности без запуска и прогрева. После подстановки нажмите «Сохранить».")
        }
    }

    @ViewBuilder private var tank: some View {
        Section {
            field("Объём бака", $draft.capacity, "л")
            if let balance = draft.report.balance {
                LabeledContent("По расчёту", value: FuelNumbers.liters(balance))
                Toggle("Уточнить остаток", isOn: $draft.adjustBalance)
            }
            if draft.adjustBalance { field("Фактически в баке", $draft.balance, "л") }
            field("Цена дизеля", $draft.price, "₽/л", hint: "Не задана")
        } header: { Text("Параметры бака") } footer: {
            Text("Остаток указывайте по фактическому уровню в баке. Новая цена применяется только к дальнейшему расходу. Можно указать до трёх знаков для литров и два для цены.")
        }
        Section {
            field("Предупредить при", $draft.threshold, "л", hint: "Выкл.")
        } header: { Text("Мало топлива") } footer: {
            Text("Уведомление появится, когда расчётный остаток достигнет порога. Для доставки через Apple включите «Мало топлива» в настройках уведомлений. Чтобы отключить порог, очистите поле.")
        }
        if !draft.capacity.isEmpty && draft.change == nil {
            Text("Проверьте цену, объём бака, остаток и порог. Остаток и порог не могут превышать объём бака.").foregroundStyle(.orange)
        }
    }

    @ViewBuilder private var refill: some View {
        if let capacity = draft.report.capacity, let balance = draft.report.balance {
            Section {
                LabeledContent("Остаток по расчёту", value: FuelNumbers.liters(balance))
                LabeledContent("Свободно", value: FuelNumbers.liters(max(0, Double(capacity) - balance)))
                field("Добавлено", $draft.amount, "л")
                if let add = draft.change?.amount {
                    LabeledContent("После заправки", value: FuelNumbers.liters(balance + Double(add)))
                } else if !draft.amount.isEmpty {
                    Text("Проверьте объём заправки.").foregroundStyle(.orange)
                }
            } footer: {
                Text("Добавьте только объём заправки. Для замены остатка по фактическому уровню используйте «Бак и цена».")
            }
        }
    }

    @MainActor private func save(_ change: FuelChange) async {
        defer { saving = false }
        do {
            guard let (client, id) = try store.cloudClient(for: device) else { throw CloudClient.Failure.notFound }
            let result = try await client.fuel(deviceID: id, change: change)
            onSaved(result)
            dismiss()
        } catch CloudClient.Failure.conflict {
            conflict = true
            warning = "На сервере уже есть изменения. Закройте окно и проверьте обновлённые данные."
        } catch {
            warning = "Сервер не подтвердил сохранение. Можно повторить отправку с той же версией данных или закрыть окно и проверить результат."
        }
    }
}
