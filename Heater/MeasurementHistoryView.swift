import SwiftUI
import Charts

private enum HistoryStyle {
    static let text = Color(red: 0.953, green: 0.969, blue: 1)
    static let muted = Color(red: 0.643, green: 0.718, blue: 0.808)
    static let line = Color(red: 0.149, green: 0.255, blue: 0.357)
    static let blue = Color(red: 0.392, green: 0.788, blue: 1)
    static let mint = Color(red: 0.439, green: 0.878, blue: 0.69)
    static func date(_ value: Date, _ format: String, _ calendar: Calendar) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = format
        return f.string(from: value)
    }
}

private extension SensorMetric {
    var color: Color { self == .temperature ? HistoryStyle.blue : HistoryStyle.mint }
    var title: String { self == .temperature ? "Температура" : "Влажность" }
    func text(_ value: Double?) -> String {
        guard let value else { return "—" }
        let rounded = abs(value) < 0.05 ? 0 : value
        let format = self == .humidity && rounded == rounded.rounded() ? "%.0f" : "%.1f"
        return String(format: format, locale: Locale(identifier: "ru_RU"), rounded)
            + (self == .temperature ? " °C" : " %")
    }
}

struct MeasurementHistoryView: View {
    enum Source {
        case device(SavedDevice, HeaterStore)
        case demo
    }
    let source: Source
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @Environment(\.dynamicTypeSize) private var type
    @State private var calendar = Calendar.current
    @State private var today = Date()
    @State private var chosen: Date?
    @State private var snapshot: MeasurementDay?
    @State private var selection: Date?
    @State private var problem: String?
    @State private var refresh = 0
    @State private var queue: SHTArchiveStatus?
    private var day: DateInterval { calendar.dateInterval(of: .day, for: chosen ?? today)! }
    private var isToday: Bool { calendar.isDate(day.start, inSameDayAs: today) }
    private var demo: Bool { if case .demo = source { return true }; return false }

    private var linked: Bool {
        guard case let .device(device, _) = source else { return false }
        return device.cloudDeviceID != nil && device.cloudBaseURL != nil
    }
    private var sync: MeasurementDownloads.Progress? {
        guard case let .device(device, store) = source else { return nil }
        return store.downloads.devices[device.id]
    }
    @MainActor private func syncNow() async {
        if case let .device(device, store) = source {
            await store.downloads.update(device, store: store)
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                HStack(spacing: 6) {
                    arrow("Назад", id: "historyBack") { dismiss() }
                    Text("История измерений").font(.title2.bold()).tracking(-0.5)
                        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
                        .accessibilityAddTraits(.isHeader)
                    Color.clear.frame(width: 44, height: 1)
                }.frame(minHeight: 48).padding(.bottom, 8)
                dateBar.padding(.bottom, 2)
                if linked, let note = queue?.note {
                    Label(note, systemImage: "externaldrive.badge.icloud")
                        .font(.footnote).foregroundStyle(HistoryStyle.muted)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("controllerArchive")
                }
                if let issue = sync?.issue {
                    HStack {
                        Text(issue).frame(maxWidth: .infinity, alignment: .leading)
                        Button("Повторить") { Task { await syncNow() } }
                            .foregroundStyle(HistoryStyle.blue).frame(minHeight: 44)
                    }.font(.footnote).foregroundStyle(HistoryStyle.muted).padding(.horizontal, 4)
                } else if sync?.loading == true {
                    ProgressView(value: sync?.fraction) { Text("Загружаем историю…").font(.footnote) }
                        .tint(HistoryStyle.blue).foregroundStyle(HistoryStyle.muted).padding(.horizontal, 4)
                }
                if let problem {
                    Text(problem).font(.footnote).foregroundStyle(HistoryStyle.muted)
                }
                if let data = snapshot, data.interval == day {
                    if let index = selection.flatMap({ data.nearest($0) }) ?? data.rows.indices.last {
                        summary(data.rows[index])
                        graph(.temperature, data, index)
                        graph(.humidity, data, index)
                        Text(demo ? "Коснитесь графика или проведите по нему пальцем. В демо показаны примеры измерений." :
                                linked ? "Коснитесь графика или проведите по нему пальцем. История пульта с сервера дополнена показаниями этого iPhone." :
                                "Коснитесь графика или проведите по нему пальцем. На этом iPhone сохранены локальные показания.")
                            .font(.footnote).foregroundStyle(HistoryStyle.muted)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
                    } else if sync?.loading == true {
                        Text("Проверяем записи за этот день…").foregroundStyle(HistoryStyle.muted)
                    } else {
                        Text(sync?.issue == nil ? "Нет измерений за этот день" : "На iPhone нет записей за этот день")
                            .frame(maxWidth: .infinity).padding(24).background { HeaterCardSurface() }
                            .accessibilityIdentifier("historyEmpty")
                    }
                } else if problem == nil { ProgressView().tint(HistoryStyle.blue).padding() }
            }.padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 28)
        }
        .foregroundStyle(HistoryStyle.text)
        .heaterPageBackground()
        .toolbar(.hidden, for: .navigationBar)
        .navigationBarBackButtonHidden()
        .task(id: day) { await load(day) }
        .task { await syncNow() }
        .task(id: sync?.revision) {
            if sync?.revision != nil { await load(day) }
        }
        .task(id: refresh) { if refresh > 0, isToday { await load(day) } }
        .task(id: phase) {
            guard phase == .active else { return }
            updateClock()
            guard case let .device(device, store) = source else { return }
            while !Task.isCancelled {
                guard store.devices.contains(where: { $0.id == device.id }) else { dismiss(); return }
                do {
                    let status = try await store.readStatus(for: device)
                    if Task.isCancelled { return }
                    store.observe(device: device, status: status)
                    let draining = (queue?.blocks ?? 0) > 0
                    queue = status.archiveStatus
                    if draining && (queue?.blocks == 0 || refresh.isMultiple(of: 5)) {
                        await syncNow()
                    }
                } catch {
                    queue = nil
                    if Task.isCancelled { return }
                    store.observe(device: device, status: nil)
                }
                refresh += 1
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in updateClock() }
    }

    private func updateClock() {
        let new = Calendar.current
        if new != calendar || !new.isDateInToday(today) {
            if let past = chosen, past > Date() { chosen = nil }
            selection = nil
        }
        calendar = new
        today = Date()
    }
    private func arrow(_ label: String, id: String, forward: Bool = false,
                       enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
                .font(.system(size: 20, weight: .medium)).frame(width: 44, height: 44)
                .background { HeaterCardSurface() }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled).opacity(enabled ? 1 : 0.3)
            .accessibilityLabel(Text(label)).accessibilityIdentifier(id)
    }
    private var dateBar: some View {
        HStack {
            arrow("Предыдущий день", id: "previousDay") { move(-1) }
            VStack(spacing: 2) {
                Text(HistoryStyle.date(day.start, calendar.isDate(day.start, equalTo: today, toGranularity: .year)
                    ? "d MMMM" : "d MMMM yyyy", calendar)).font(.headline)
                Text(isToday ? "Сегодня" : HistoryStyle.date(day.start, "EEEE", calendar))
                    .font(.caption).foregroundStyle(HistoryStyle.muted)
            }.multilineTextAlignment(.center).frame(maxWidth: .infinity)
            arrow("Следующий день", id: "nextDay", forward: true, enabled: !isToday) { move(1) }
        }.padding(.vertical, 8).padding(.horizontal, 10).background { HeaterCardSurface() }
    }
    private func move(_ step: Int) {
        guard let date = calendar.date(byAdding: .day, value: step, to: day.start), date <= today else { return }
        selection = nil
        problem = nil
        snapshot = nil
        chosen = calendar.isDate(date, inSameDayAs: today) ? nil : date
    }
    private func load(_ target: DateInterval) async {
        do {
            let data: MeasurementDay
            var warning: String?
            switch source {
            case .device(let device, let store):
                data = try await store.measurements.snapshot(device.id, day: target)
                if await store.measurements.writeFailed(device.id) { warning = "Не удалось сохранить новое измерение." }
            case .demo:
                data = demoDay(target)
            }
            guard !Task.isCancelled, day == target else { return }
            problem = warning
            snapshot = data
        } catch {
            guard !Task.isCancelled, day == target else { return }
            problem = "Не удалось прочитать историю на iPhone."
        }
    }
    private func summary(_ item: SensorReading) -> some View {
        let time = HistoryStyle.date(item.time, "HH:mm", calendar)
        let stacked = type.isAccessibilitySize
        let columns = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                              : AnyLayout(HStackLayout(spacing: 10))
        return columns {
            reading("Температура в " + time, .temperature, item.temperature)
            if stacked { Divider().overlay(HistoryStyle.line) }
            else { Rectangle().fill(HistoryStyle.line).frame(width: 1) }
            reading("Влажность", .humidity, item.humidity)
        }.fixedSize(horizontal: false, vertical: true).padding(14).background { HeaterCardSurface() }
            .accessibilityElement(children: .ignore).accessibilityIdentifier("historyReading")
            .accessibilityLabel("Показания в \(time)")
            .accessibilityValue(Text(time + ", " + SensorMetric.temperature.text(item.temperature) + ", "
                                      + SensorMetric.humidity.text(item.humidity)))
    }
    private func reading(_ title: String, _ metric: SensorMetric, _ value: Double?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(HistoryStyle.muted)
            Text(metric.text(value)).font(.title2.bold()).monospacedDigit().foregroundStyle(metric.color)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func graph(_ metric: SensorMetric, _ data: MeasurementDay, _ index: Int) -> some View {
        HistoryGraph(metric: metric, series: metric == .temperature ? data.temperature : data.humidity,
                     data: data, calendar: calendar, index: index) { selection = $0 }
    }

    // Only the explicitly opened demo uses simulated records. No store or device access.
    private func demoDay(_ target: DateInterval) -> MeasurementDay {
        let offset = calendar.dateComponents([.day], from: calendar.startOfDay(for: today), to: target.start).day ?? 0
        var rows: [SensorReading] = []
        if (-6...0).contains(offset) {
            for i in 0..<(offset == 0 ? 21 : 24) {
                if offset == -1 && (8...11).contains(i) { continue }
                let date = target.start.addingTimeInterval(Double(i) * 3600)
                guard date < target.end else { continue }
                let hour = Double(i)
                let wave = sin((hour - 9) * .pi / 12) * 2.4 + sin(hour * 0.7 + Double(offset)) * 0.55
                let temp = 17.7 + Double(offset) * 0.43 + wave
                let humidity = round(54 - (temp - 15) * 1.9 + cos(hour * 0.47) * 2)
                rows.append(SensorReading(time: date, temperature: temp,
                                          humidity: offset == -1 && i == 15 ? nil : humidity))
            }
        }
        return MeasurementDay(rows, day: target, gap: 3700)
    }
}

private struct HistoryGraph: View {
    let metric: SensorMetric
    let series: SensorSeries
    let data: MeasurementDay
    let calendar: Calendar
    let index: Int
    let select: (Date) -> Void
    @ScaledMetric(relativeTo: .caption2) private var tickSize: CGFloat = 10
    private var selected: SensorReading { data.rows[index] }
    private var marker: Double { fraction(selected.time) }
    private var range: String {
        guard let limits = series.limits else { return "Нет данных" }
        return metric.text(limits.lowerBound) + " — " + metric.text(limits.upperBound)
    }
    private func fraction(_ time: Date) -> Double {
        time.timeIntervalSince(data.interval.start) / data.interval.duration
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    heading.fixedSize()
                    Spacer(minLength: 4)
                    limits.fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) { heading; limits }
            }
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .trailing, spacing: 0) {
                    ForEach(series.ticks.reversed(), id: \.self) { tick in
                        if tick != series.ticks.last { Spacer(minLength: 0) }
                        Text(String(Int(tick))).frame(height: 12)
                    }
                }.frame(width: 30, height: 124, alignment: .trailing)
                VStack(spacing: 10) {
                    plot.frame(height: 112).padding(.top, 6)
                    GeometryReader { geo in
                        ForEach([0, 6, 12, 18, 23], id: \.self) { hour in
                            if let time = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: data.interval.start) {
                                Text(String(format: "%02d:00", hour)).fixedSize()
                                    .position(x: fraction(time) * geo.size.width, y: 7)
                            }
                        }
                    }.frame(height: 14)
                }
            }
            .font(.system(size: min(tickSize, 12))).monospacedDigit().foregroundStyle(HistoryStyle.muted)
            .padding(.horizontal, 6).padding(.trailing, 8)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier(metric.rawValue + "Chart")
            .accessibilityLabel(Text("График · " + metric.title))
            .accessibilityValue(Text(HistoryStyle.date(selected.time, "HH:mm", calendar) + ", " + metric.text(metric.value(selected))))
            .accessibilityAdjustableAction { direction in
                let next = index + (direction == .increment ? 1 : -1)
                if data.rows.indices.contains(next) { select(data.rows[next].time) }
            }
            if let limits = series.limits {
                let values = data.rows.compactMap { metric.value($0) }.filter(\.isFinite)
                if !values.isEmpty {
                    VStack(spacing: 8) {
                        statistic("Минимум", limits.lowerBound)
                        Divider()
                        statistic("Среднее по замерам", values.reduce(0, +) / Double(values.count))
                        Divider()
                        statistic("Максимум", limits.upperBound)
                    }.padding(.top, 4)
                }
            }
        }.padding(14).background { HeaterCardSurface() }
    }
    private func statistic(_ title: String, _ value: Double) -> some View {
        HStack {
            Text(title).foregroundStyle(HistoryStyle.muted)
            Spacer()
            Text(metric.text(value)).foregroundStyle(HistoryStyle.text).monospacedDigit()
        }.font(.subheadline)
    }
    private var heading: some View { Text(metric.title).font(.callout.bold()).foregroundStyle(metric.color) }
    private var limits: some View { Text(range).font(.caption2).monospacedDigit().foregroundStyle(HistoryStyle.muted) }

    private var plot: some View {
        Chart {
            ForEach(series.ticks, id: \.self) { tick in
                RuleMark(y: .value("Уровень", tick))
                    .lineStyle(StrokeStyle(lineWidth: 0.75))
                    .foregroundStyle(HistoryStyle.line)
            }
            ForEach(series.points) { point in
                if point.isolated {
                    PointMark(x: .value("Время", point.x), y: .value(metric.title, point.y))
                        .symbolSize(16).foregroundStyle(metric.color)
                } else {
                    AreaMark(x: .value("Время", point.x), yStart: .value("Основание", series.ticks[0]),
                             yEnd: .value(metric.title, point.y), series: .value("Участок", point.segment))
                        .foregroundStyle(LinearGradient(colors: [metric.color.opacity(0.28), metric.color.opacity(0.01)],
                                                        startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Время", point.x), y: .value(metric.title, point.y),
                             series: .value("Участок", point.segment))
                        .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(metric.color)
                }
            }
            RuleMark(x: .value("Выбрано", marker))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4])).foregroundStyle(HistoryStyle.text.opacity(0.8))
            if let y = metric.value(selected) {
                PointMark(x: .value("Время", marker), y: .value(metric.title, y))
                    .symbolSize(55).foregroundStyle(metric.color)
            }
        }
        .chartLegend(.hidden).chartXAxis(.hidden).chartYAxis(.hidden)
        .chartXScale(domain: 0.0...1.0, range: .plotDimension(padding: 0))
        .chartYScale(domain: series.ticks[0]...series.ticks[3], range: .plotDimension(padding: 0))
        .overlay {
            GeometryReader { geo in
                Color.clear.contentShape(Rectangle())
                    .onTapGesture { point in choose(point.x, width: geo.size.width) }
                    .simultaneousGesture(DragGesture(minimumDistance: 5).onChanged { drag in
                        if abs(drag.translation.width) >= abs(drag.translation.height) {
                            choose(drag.location.x, width: geo.size.width)
                        }
                    })
            }
        }
    }
    private func choose(_ x: CGFloat, width: CGFloat) {
        let progress = Double(min(1, max(0, x / max(1, width))))
        let date = data.interval.start.addingTimeInterval(progress * data.interval.duration)
        if let i = data.nearest(date) { select(data.rows[i].time) }
    }
}
