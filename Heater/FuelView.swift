import SwiftUI

struct FuelView: View {
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.scenePhase) private var scene
    @Environment(\.dynamicTypeSize) private var typeSize
    let device: SavedDevice
    @State private var report: FuelReport?
    @State private var editor: FuelEdit?
    @State private var warning: String?
    @State private var loading = false
    @State private var period = "day"

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                if let warning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                        .font(.subheadline).foregroundStyle(.orange)
                    Button("Попробовать снова") { Task { await refresh() } }
                }
                if let report {
                    tank(report)
                    live(report)
                    summary(report)
                    breakdown(report)
                } else if warning == nil {
                    ProgressView("Получаем данные о топливе")
                        .multilineTextAlignment(.center)
                        .padding(.top, 60)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(16)
        }
        .heaterPageBackground()
        .preferredColorScheme(.dark)
        .navigationTitle("Топливо")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await refresh() }
        .task(id: scene) {
            guard scene == .active else { return }
            while !Task.isCancelled {
                await refresh()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .sheet(item: $editor, onDismiss: { Task { await refresh() } }) { mode in
            if let report {
                FuelEditor(device: device, report: report, mode: mode) { updated in
                    self.report = updated
                    warning = nil
                }
            }
        }
    }

    @MainActor private func refresh() async {
        guard !loading, editor == nil else { return }
        loading = true
        defer { loading = false }
        let revision = report?.revision
        do {
            guard let (client, id) = try store.cloudClient(for: device) else { throw CloudClient.Failure.notFound }
            let fresh = try await client.fuel(deviceID: id)
            guard !Task.isCancelled, editor == nil, revision == report?.revision else { return }
            report = fresh
            warning = nil
        } catch {
            guard !Task.isCancelled, editor == nil, revision == report?.revision else { return }
            if case CloudClient.Failure.notFound = error {
                warning = "Учёт топлива на этом сервере пока недоступен."
            } else {
                warning = "Не удалось обновить данные. Проверьте подключение к серверу."
            }
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 13, content: content)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(17)
            .background { HeaterCardSurface() }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(DashboardLayout.hint).fixedSize(horizontal: false, vertical: true)
    }

    private func volume(_ ml: Double, font: Font = .body, prefix: String = "", perHour: Bool = false) -> some View {
        let pair = FuelNumbers.volumePair(ml, perHour: perHour)
        let primary = Text(verbatim: prefix + pair.liters).font(font)
        let secondary = Text(verbatim: pair.milliliters).font(.footnote).foregroundStyle(DashboardLayout.hint)
        let spoken = (prefix + pair.liters + (pair.milliliters.isEmpty ? "" : ", или " + pair.milliliters))
            .replacingOccurrences(of: "< ", with: "меньше ")
            .replacingOccurrences(of: "≈ ", with: "примерно ")
            .replacingOccurrences(of: "/ч", with: " в час")
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                primary
                if !pair.milliliters.isEmpty {
                    Text("·").foregroundStyle(DashboardLayout.hint)
                    secondary
                }
            }.fixedSize()
            VStack(alignment: .leading, spacing: 2) {
                primary
                if !pair.milliliters.isEmpty { secondary }
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
    }

    private func tank(_ data: FuelReport) -> some View {
        card {
            HStack {
                Label("Бак", systemImage: "fuelpump.fill").font(.headline)
                Spacer()
                Button(data.capacity == nil ? "Настроить бак" : "Бак и цена") { editor = .tank }
                    .disabled(warning != nil)
            }
            if let capacity = data.capacity, let balance = data.balance {
                let fraction = min(1, max(0, balance / Double(capacity)))
                let layout = typeSize >= .xxLarge
                    ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                    : AnyLayout(HStackLayout(spacing: 18))
                layout {
                    ZStack {
                        Circle().stroke(.white.opacity(0.1), lineWidth: 8)
                        Circle().trim(from: 0, to: CGFloat(fraction))
                            .stroke(data.low ? Color.orange : Color.cyan, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .animation(.easeInOut, value: fraction)
                        Text("\(Int(fraction * 100))%").font(.title3.bold()).monospacedDigit()
                    }.frame(width: 83, height: 83).padding(5)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Остаток по расчёту").font(.subheadline).foregroundStyle(DashboardLayout.hint)
                        volume(balance, font: .system(.title, design: .rounded, weight: .bold))
                        volume(Double(capacity), font: .footnote, prefix: "из ")
                            .foregroundStyle(DashboardLayout.hint)
                    }
                }
                if data.low {
                    Label("Мало топлива", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                if let recovery = data.recoveryNote { note(recovery) }
                if let uncertainty = data.uncertaintyNote {
                    Text(uncertainty).foregroundStyle(.orange).font(.footnote)
                }
                if warning == nil, let key = data.current, FuelReport.levels.contains(key) || key == "AUTO",
                   let time = DashboardFuel(report: data).withRate(data.currentRate).runtime {
                    Label(time, systemImage: "clock").font(.subheadline).monospacedDigit()
                }
                if data.autoUsed { note("В остатке учтён средний расход штатного AUTO.") }
                Button { editor = .refill } label: {
                    Label("Добавить топливо", systemImage: "plus").bold()
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(DashboardLayout.blue, in: RoundedRectangle(cornerRadius: 14))
                }.buttonStyle(.plain).disabled(warning != nil || Double(capacity) - balance < 1)
            } else {
                note("Укажите объём бака и текущий остаток, чтобы видеть запас топлива, время работы и получать предупреждения.")
            }
        }
    }

    private func live(_ data: FuelReport) -> some View {
        card {
            HStack {
                Text("Сейчас").font(.headline)
                Spacer()
                Button("Калибровка") { editor = .rates }.disabled(warning != nil)
            }
            if warning == nil, let key = data.current {
                LabeledContent(FuelReport.title(key)) {
                    if let rate = data.currentRate {
                        let estimated = key == "AUTO" || key == "H1" && data.currentRateMlPerHour != nil
                        volume(Double(rate), font: .title3.bold(), prefix: estimated ? "≈ " : "", perHour: true)
                    } else { Text("—").foregroundStyle(.secondary) }
                }
                if key == "AUTO" {
                    note(data.currentRate == nil
                         ? "Штатный AUTO сообщает заданную температуру. Без отдельного замера среднего расхода учитываем только время."
                         : "Оценка по вашему среднему расходу AUTO. Фактическая мощность в этом режиме неизвестна.")
                } else if key == "H1", let rate = data.currentRateMlPerHour,
                          let calibrated = data.rates["H1"], rate > calibrated {
                    note("После снижения до H1 насос временно подаёт больше топлива. Сервер уже учитывает это в расчёте.")
                } else if key == "UNKNOWN" {
                    note("Нет подтверждённой ступени. Это время отобразится без расхода.")
                } else if data.currentRate == nil {
                    note("Укажите расход для этого режима в калибровке. Пока сохраняется только время.")
                }
            } else {
                note("Нет свежего ответа пульта.")
            }
            let count = FuelReport.levels.filter { data.rates[$0] != nil }.count
            Text("Откалибровано ступеней · \(count) из 6").font(.footnote).foregroundStyle(DashboardLayout.hint)
        }
    }

    private func summary(_ data: FuelReport) -> some View {
        card {
            Text("Расход топлива").font(.headline)
            Picker("Период", selection: $period) {
                Text("Пуск").tag("cycle")
                Text("День").tag("day")
                Text("Нед.").tag("week")
                Text("Мес.").tag("month")
                Text("Всё").tag("all")
            }.pickerStyle(.segmented)
            if let entry = data.periods[period] {
                Text(periodName(data)).font(.subheadline).foregroundStyle(DashboardLayout.hint)
                if entry.seconds > 0 || entry.gaps > 0 {
                    let totalFont = Font.system(.largeTitle, design: .rounded, weight: .bold)
                    if entry.known > 0 {
                        volume(entry.ml, font: totalFont)
                    } else {
                        Text("Нет расчёта").font(totalFont)
                    }
                    if entry.partial {
                        Text("Итог неполный").foregroundStyle(.orange).font(.subheadline.bold())
                    }
                    if let average = entry.average {
                        LabeledContent("Среднее за учтённое время") { volume(average, perHour: true) }
                    }
                    if entry.pricedMl > 0 {
                        LabeledContent(entry.partialPrice ? "Стоимость части топлива" : "Стоимость",
                                       value: FuelNumbers.format(entry.kopecks / 100, digits: 2) + " ₽")
                    }
                    LabeledContent("С расчётом", value: FuelNumbers.duration(entry.known))
                    if entry.missing > 0.000001 {
                        LabeledContent("Без расчёта", value: FuelNumbers.duration(entry.missing)).foregroundStyle(.orange)
                    }
                    if entry.gaps > 0 { note("Нет подтверждения для части периода. Расход за это время в итог не вошёл.") }
                    if entry.autoSeconds > 0 {
                        note("Штатный AUTO · \(FuelNumbers.duration(entry.autoSeconds)). Литры учитываются только при заданном среднем расходе AUTO.")
                    }
                } else {
                    note("За этот период пока нет учтённых интервалов работы.")
                }
            }
            note("Расчёт по данным пульта. Границы периодов определяются по времени iPhone.")
        }
    }

    private func periodName(_ data: FuelReport) -> String {
        switch period {
        case "cycle":
            guard let start = data.started else {
                if data.active { return "Запуск · время начала неизвестно" }
                return (data.periods["cycle"]?.seconds ?? 0) > 0 ? "Последний запуск" : "Пусков ещё нет"
            }
            let title = data.active && data.current != nil && warning == nil ? "Текущий запуск" : "Последний запуск"
            return title + " · " + Date(timeIntervalSince1970: start).formatted(date: .abbreviated, time: .shortened)
        case "day": return "Сегодня"
        case "week": return "С понедельника"
        case "month": return "С начала месяца"
        default:
            guard let start = data.since else { return "За всё время" }
            return "С " + Date(timeIntervalSince1970: start).formatted(date: .abbreviated, time: .shortened)
        }
    }

    private func breakdown(_ data: FuelReport) -> some View {
        card {
            Text("По режимам за всё время").font(.headline)
            ForEach(FuelReport.phases + ["UNKNOWN"], id: \.self) { key in
                if let item = data.details[key], item.seconds > 0 {
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent(FuelReport.title(key)) {
                            if item.known > 0 { volume(item.ml) } else { Text("—") }
                        }
                        HStack {
                            note(FuelNumbers.duration(item.seconds))
                            if item.missing > 0.000001 {
                                Spacer()
                                note("Без расчёта " + FuelNumbers.duration(item.missing))
                            }
                        }
                        ProgressView(value: item.seconds, total: max(item.seconds, data.periods["all"]?.seconds ?? 0))
                            .tint(item.known == 0 ? .orange : .cyan)
                    }
                }
            }
            note("Время по ступеням H1–H6 учитывается и при работе климат-контроля нашего пульта. Продувка и ожидание исключены.")
        }
    }
}
