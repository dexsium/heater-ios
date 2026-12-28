import SwiftUI
import Charts

struct SmartLifeEnergyView: View {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String
    @Environment(\.scenePhase) private var phase
    @State private var byMonth = false
    @State private var selection: Date?
    @State private var today = Date()

    private let accent = Color(red: 1, green: 0.68, blue: 0.06)
    private let muted = DashboardLayout.hint
    private var calendar: Calendar { SmartLifeEnergySnapshot.calendar }

    private var selected: Date { min(selection ?? today, today) }
    private var period: Calendar.Component { byMonth ? .year : .month }
    private var unit: Calendar.Component { byMonth ? .month : .day }
    private var periodStart: Date { calendar.dateInterval(of: period, for: selected)?.start ?? selected }
    private var periodTitle: String { dateText(selected, byMonth ? "yyyy" : "LLLL yyyy") }
    private var selectionTitle: String { dateText(selected, byMonth ? "LLLL yyyy" : "d MMMM") }
    private var currentPeriod: Bool { calendar.isDate(selected, equalTo: today, toGranularity: period) }

    var body: some View {
        let snapshot = store.energySnapshot(id: deviceID)
        let month = SmartLifeEnergySnapshot.key(selected, period: .month)
        let year = String(month.prefix(4))
        let updated = byMonth ? snapshot.yearChecked[year] : snapshot.monthChecked[month]
        let hasReadings = byMonth ? snapshot.months.keys.contains { $0.hasPrefix(year) }
                                  : snapshot.days.keys.contains { $0.hasPrefix(month) }
        let retry = (!hasReadings && !snapshot.estimates.keys.contains { $0.hasPrefix(byMonth ? year : month) }) || snapshot.issue != nil
        let dayKey = SmartLifeEnergySnapshot.key(today, period: .day)
        let requestID = phase == .active ? "\(deviceID)-\(month)-\(dayKey)" : ""
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Группировка расхода", selection: $byMonth) {
                    Text("По дням").tag(false)
                    Text("По месяцам").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("plugEnergyPeriod")

                PlugPanel {
                    VStack(spacing: 12) {
                        HStack(spacing: 0) {
                            arrow(next: false, title: byMonth ? "Предыдущий год" : "Предыдущий месяц") { move(-1) }
                            Text(verbatim: periodTitle).font(.headline).multilineTextAlignment(.center)
                                .frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
                            arrow(next: true, title: byMonth ? "Следующий год" : "Следующий месяц") { move(1) }
                                .disabled(currentPeriod).opacity(currentPeriod ? 0.3 : 1)
                        }
                        graph(snapshot)
                        Divider().overlay(DashboardLayout.rule.opacity(0.55))
                        if byMonth {
                            Button {
                                byMonth = false
                            } label: {
                                Label("Открыть по дням", systemImage: "calendar")
                                    .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                            }
                            .foregroundStyle(accent)
                            .accessibilityHint(Text(verbatim: selectionTitle))
                        } else {
                            let day = SmartLifeEnergySnapshot.key(selected, period: .day)
                            reading(selectionTitle, energy: snapshot.dayTotal(day), tariff: snapshot.tariff, large: false, note: snapshot.estimateLabel(day))
                        }
                    }
                }

                PlugPanel {
                    VStack(alignment: .leading, spacing: 8) {
                        let total = snapshot.monthTotal(selected, today: today)
                        Label("Общий расход за месяц", systemImage: "bolt.fill")
                            .font(.headline).foregroundStyle(accent).accessibilityAddTraits(.isHeader)
                        reading(dateText(selected, "LLLL yyyy"), energy: total, tariff: snapshot.tariff, large: true, note: snapshot.estimateLabel(month))
                        if total == nil && !snapshot.loading {
                            Text("Нет месячного итога, а в данных по дням есть пропуски.")
                                .font(.footnote).foregroundStyle(muted)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }

                if let counter = snapshot.counter {
                    let parts = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(secondsFromGMT: 6 * 3600)!, from: selected)
                    let key = String(format: "%04d%02d", parts.year ?? 0, parts.month ?? 0)
                    if let period = counter.months[key] {
                        PlugPanel {
                            VStack(spacing: 0) {
                                PlugRow(title: "Начальное показание за период", value: "≈ " + SmartLifeEnergySnapshot.kWh(period.start), height: 44)
                                Divider()
                                PlugRow(title: "Конечное показание за период", value: "≈ " + SmartLifeEnergySnapshot.kWh(period.end), height: 44)
                                Divider()
                                PlugRow(title: "Расход за период", value: "≈ " + SmartLifeEnergySnapshot.kWh(period.energy), height: 44)
                                Text("Расчёт по сохранённой мощности, время Омска. Учитываются доступные интервалы после начального показания.")
                                    .font(.caption).foregroundStyle(muted).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }

                PlugArchivePanel(store: store, deviceID: deviceID)
                if let issue = snapshot.issue {
                    Label(issue, systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(accent)
                }
                HStack {
                    if let updated {
                        Text("Обновлено \(dateText(updated, "d MMM, HH:mm"))").font(.footnote).foregroundStyle(muted)
                    }
                    Spacer(minLength: 4)
                    if snapshot.loading {
                        ProgressView().tint(accent).accessibilityLabel("Обновление расхода")
                    } else {
                        Button {
                            Task { await reload(force: true) }
                        } label: {
                            Label(retry ? "Повторить" : "Обновить", systemImage: "arrow.clockwise")
                                .frame(minHeight: 44)
                        }
                        .foregroundStyle(accent)
                        .accessibilityIdentifier("plugEnergyRefresh")
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 24)
        }
        .heaterPageBackground()
        .navigationTitle("Расход энергии")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await reload(force: true) }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            today = Date()
        }
        .onChange(of: phase) { _, value in
            if value == .active { today = Date() }
        }
        .task(id: requestID) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                await reload(force: false)
                do { try await Task.sleep(for: .seconds(90)) } catch { return }
            }
        }
        .task(id: phase) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                today = Date()
                await store.liveRead(id: deviceID)
                do { try await Task.sleep(for: .seconds(store.liveInterval(deviceID))) } catch { return }
            }
        }
    }

    private func reload(force: Bool) async {
        await store.syncArchive(id: deviceID, action: .history, date: selected)
        guard !Task.isCancelled else { return }
        await store.loadEnergy(id: deviceID, month: selected, force: force)
    }

    private func reading(_ title: String, energy: Double?, tariff: Double?, large: Bool, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title).font(.subheadline).foregroundStyle(muted)
            Text(verbatim: energy.map { (note == nil ? "" : "≈ ") + SmartLifeEnergySnapshot.kWh($0) } ?? "Нет данных")
                .font(large ? .title.bold() : .title2.weight(.semibold)).monospacedDigit()
                .accessibilityIdentifier(large ? "plugEnergyMonthTotal" : "plugEnergyDayTotal")
            if let note { Text(note).font(.footnote).foregroundStyle(muted) }
            if let energy, let tariff {
                Text("По текущему тарифу — \(SmartLifeEnergySnapshot.rubles(energy * tariff))")
                    .monospacedDigit().foregroundStyle(muted).font(.subheadline)
            } else if large && tariff == nil {
                Text("Задайте тариф на странице розетки, чтобы видеть стоимость.")
                    .foregroundStyle(muted).font(.footnote)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    // Keep every calendar slot, including days without a report. A dot on the
    // baseline represents an explicit zero and an empty slot has no reading.
    private func graph(_ snapshot: SmartLifeEnergySnapshot) -> some View {
        let count = calendar.range(of: unit, in: period, for: selected)?.count ?? (byMonth ? 12 : 31)
        let last = currentPeriod ? calendar.component(unit, from: today) : count
        let current = calendar.component(unit, from: selected)
        let start = periodStart
        let values = (1...last).map { index -> Double? in
            guard let date = calendar.date(byAdding: unit, value: index - 1, to: start) else { return nil }
            if byMonth { return snapshot.monthTotal(date, today: today) }
            return snapshot.dayTotal(SmartLifeEnergySnapshot.key(date, period: .day))
        }
        let amount = values[current - 1].map(SmartLifeEnergySnapshot.kWh) ?? "Нет данных"
        let ticks: [Double] = byMonth ? [1, 3, 5, 7, 9, 11] : [1, 5, 10, 15, 20, 25, Double(count)]
        return VStack(alignment: .leading, spacing: 8) {
            if let highest = values.compactMap({ $0 }).max() {
                Text("кВт·ч").font(.caption).foregroundStyle(muted)
                Chart {
                    RuleMark(x: .value("Выбрано", Double(current)))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
                        .foregroundStyle(accent.opacity(0.65))
                    ForEach(1...last, id: \.self) { index in
                        let tint = index == current ? accent : Color(red: 0.31, green: 0.70, blue: 1)
                        if let value = values[index - 1] {
                            if value > 0 {
                                RectangleMark(
                                    xStart: .value("Начало", Double(index) - 0.36),
                                    xEnd: .value("Конец", Double(index) + 0.36),
                                    yStart: .value("Основание", 0.0),
                                    yEnd: .value("Расход", value)
                                ).cornerRadius(3).foregroundStyle(tint)
                            } else {
                                PointMark(x: .value("Период", Double(index)), y: .value("Расход", 0.0))
                                    .symbolSize(20).foregroundStyle(tint)
                            }
                        }
                    }
                }
                .chartXScale(domain: 0.5...(Double(count) + 0.5), range: .plotDimension(padding: 0))
                .chartYScale(domain: 0.0...(highest > 0 ? highest * 1.12 : 1.0))
                .chartXAxis {
                    AxisMarks(values: ticks) { value in
                        if let position = value.as(Double.self) {
                            AxisValueLabel {
                                Text(verbatim: tick(Int(position))).font(.caption2).foregroundStyle(muted)
                            }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { _ in
                        AxisGridLine().foregroundStyle(DashboardLayout.rule.opacity(0.32))
                        AxisValueLabel().foregroundStyle(muted)
                    }
                }
                .chartOverlay { proxy in
                    GeometryReader { geo in
                        Color.clear.contentShape(Rectangle()).onTapGesture { location in
                            guard let frame = proxy.plotFrame else { return }
                            let plot = geo[frame]
                            guard plot.contains(location), let x: Double = proxy.value(atX: location.x - plot.minX) else { return }
                            select(Int(x.rounded()), through: last)
                        }
                    }
                }
                .frame(height: 188)
                .environment(\.locale, Locale(identifier: "ru_RU"))
                .accessibilityElement(children: .ignore)
                .accessibilityIdentifier("plugEnergyChart")
                .accessibilityLabel(Text(byMonth ? "Расход по месяцам" : "Расход по дням"))
                .accessibilityValue(Text(verbatim: selectionTitle + ", " + amount))
                .accessibilityAdjustableAction { direction in
                    select(current + (direction == .increment ? 1 : -1), through: last)
                }
                Text("Коснитесь графика для выбора. Точка означает нулевой расход, пропуск — нет данных.")
                    .font(.caption).foregroundStyle(muted)
            } else {
                VStack(spacing: 12) {
                    if snapshot.loading {
                        ProgressView("Получаем расход…").tint(accent)
                    } else {
                        Image(systemName: "chart.bar").font(.largeTitle).accessibilityHidden(true)
                        Text("Нет данных за этот период").multilineTextAlignment(.center)
                    }
                }.foregroundStyle(muted).frame(maxWidth: .infinity, minHeight: 188)
            }
        }
    }

    private func tick(_ index: Int) -> String {
        guard byMonth, (1...12).contains(index) else { return String(index) }
        return ["янв", "фев", "мар", "апр", "май", "июн", "июл", "авг", "сен", "окт", "ноя", "дек"][index - 1]
    }

    private func select(_ index: Int, through last: Int) {
        guard (1...last).contains(index), let date = calendar.date(byAdding: unit, value: index - 1, to: periodStart) else { return }
        selection = date
    }

    private func move(_ step: Int) {
        guard let start = calendar.dateInterval(of: .month, for: selected)?.start,
              let date = calendar.date(byAdding: period, value: step, to: start) else { return }
        if date >= today || calendar.isDate(date, equalTo: today, toGranularity: .month) {
            selection = nil
        } else {
            selection = date
        }
    }

    private func arrow(next: Bool, title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: next ? "chevron.right" : "chevron.left")
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(accent).accessibilityLabel(Text(verbatim: title))
    }

    private func dateText(_ date: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = format
        let value = formatter.string(from: date)
        return value.prefix(1).uppercased() + value.dropFirst()
    }
}
