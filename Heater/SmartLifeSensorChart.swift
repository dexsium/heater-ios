import SwiftUI
import Charts

enum SmartLifeSensorMetric: String {
    case temperature, humidity

    var title: String { self == .temperature ? "Температура" : "Влажность" }
    var symbol: String { self == .temperature ? "thermometer.medium" : "drop" }
    var tint: Color {
        self == .temperature ? Color(red: 1, green: 0.69, blue: 0.28)
                             : Color(red: 0.41, green: 0.75, blue: 1)
    }
    var unit: String { self == .temperature ? "°C" : "%" }

    func number(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return String(format: "%.1f", locale: Locale(identifier: "ru_RU"), abs(value) < 0.05 ? 0 : value)
            .replacingOccurrences(of: "-", with: "−")
    }

    func text(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return number(value) + " " + unit
    }
}

private let sensorDay: TimeInterval = 24 * 60 * 60

private struct SensorChartWindow {
    struct Sample {
        let time: Date
        let value: Double
        let position: Double
    }

    let interval: DateInterval
    let series: SensorSeries
    let ticks: [Double]
    let samples: [Sample]
    let mean: Double?

    init(_ points: [SensorArchivePoint], window: DateInterval, metric: SmartLifeSensorMetric) {
        let field: SensorMetric = metric == .temperature ? .temperature : .humidity
        let rows = points.compactMap { point -> SensorReading? in
            let time = Date(timeIntervalSince1970: TimeInterval(point.at))
            guard window.start <= time, time <= window.end else { return nil }
            return SensorReading(time: time, temperature: point.temperature, humidity: point.humidity)
        }.sorted { $0.time < $1.time }
        // Keep missing values in the plot to split the line, but never offer
        // them for selection or include them in the mean.
        interval = window
        let plot = SensorSeries(rows, day: window, metric: field, gap: 10 * 60)
        series = plot
        // Keep the relative humidity axis inside its physical bounds.
        if metric == .humidity {
            let step = plot.ticks[1] - plot.ticks[0]
            let lower = max(0, min(plot.ticks[0], 100 - 3 * step))
            ticks = step > 33 ? [0, 25, 50, 75, 100] : (0...3).map { lower + Double($0) * step }
        } else {
            ticks = plot.ticks
        }
        let measured = rows.compactMap { row -> Sample? in
            guard let value = field.value(row) else { return nil }
            return Sample(time: row.time, value: value,
                          position: row.time.timeIntervalSince(window.start) / window.duration)
        }
        samples = measured
        mean = measured.isEmpty ? nil : measured.reduce(0.0) { $0 + $1.value } / Double(measured.count)
    }

    func nearest(_ time: Date?) -> Int? {
        guard let time else { return samples.indices.last }
        return samples.indices.min {
            abs(samples[$0].time.timeIntervalSince(time)) < abs(samples[$1].time.timeIntervalSince(time))
        }
    }
}

struct SmartLifeSensorChart: View {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String
    let metric: SmartLifeSensorMetric
    @Environment(\.scenePhase) private var phase
    @Environment(\.timeZone) private var zone
    @State private var now = Date()
    @State private var chosenDay: Date?
    @State private var selected: Date?
    @State private var report: Report?
    @State private var issue: String?

    private struct Request: Equatable {
        let account: UUID?
        let device: String
        let metric: SmartLifeSensorMetric
        let registered: Bool
        let day: DateInterval?
    }

    private struct Report {
        let request: Request
        let window: SensorChartWindow
        let background: Bool
    }

    private var request: Request {
        Request(account: store.plugNamespace, device: deviceID, metric: metric,
                registered: store.sensorArchives[deviceID]?.enabled == true,
                day: chosenDay.flatMap { calendar.dateInterval(of: .day, for: $0) })
    }

    private var calendar: Calendar {
        var local = Calendar(identifier: .gregorian)
        local.locale = Locale(identifier: "ru_RU")
        local.timeZone = zone
        return local
    }

    private var earliestDay: Date { calendar.startOfDay(for: Date(timeIntervalSince1970: 0)) }

    var body: some View {
        let key = request
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Picker("Период", selection: Binding(
                    get: { chosenDay != nil },
                    set: { move(to: $0 ? now : nil) }
                )) {
                    Text("Последние 24 ч").tag(false)
                    Text("За день").tag(true)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("sensorChartPeriod")
                PlugPanel {
                    VStack(spacing: 12) {
                        periodBar
                        if let report, report.request == key {
                            let window = report.window
                            if let index = window.nearest(selected) {
                                reading(window.samples[index])
                                plot(window, index: index)
                                Text("Коснитесь графика, чтобы выбрать показание. Разрывы означают пропуски в записи.")
                                    .font(.caption).foregroundStyle(DashboardLayout.hint)
                            } else {
                                Label(issue == nil ? "За эти сутки нет показаний" : "Показания недоступны",
                                      systemImage: "chart.xyaxis.line")
                                    .multilineTextAlignment(.center).foregroundStyle(DashboardLayout.hint)
                                    .frame(minHeight: 180)
                            }
                        } else {
                            ProgressView("Получаем показания…").tint(metric.tint).frame(minHeight: 180)
                        }
                    }
                }

                if let report, report.request == key {
                    let window = report.window
                    if let limits = window.series.limits, let mean = window.mean {
                        PlugPanel {
                            VStack(spacing: 8) {
                                statistic("Минимум", limits.lowerBound)
                                Divider()
                                statistic("Среднее по замерам", mean)
                                Divider()
                                statistic("Максимум", limits.upperBound)
                            }
                        }
                    }
                    if let issue {
                        Label(issue, systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                    } else if !report.background {
                        Label("Фоновая запись пока недоступна", systemImage: "icloud.slash")
                            .foregroundStyle(DashboardLayout.hint)
                    }
                }
            }
            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 24)
        }
        .navigationTitle(metric.title)
        .navigationBarTitleDisplayMode(.inline)
        .heaterPageBackground()
        .environment(\.locale, Locale(identifier: "ru_RU"))
        .environment(\.calendar, calendar)
        .task(id: phase == .active ? key : nil) {
            guard phase == .active else { return }
            while !Task.isCancelled {
                now = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970))
                let until = key.day.map { min(now, $0.end.addingTimeInterval(-1)) } ?? now
                let result = await store.sensorHistory(id: key.device, endingAt: until, startingAt: key.day?.start)
                guard !Task.isCancelled, request == key else { return }
                issue = result.issue
                // A failed refresh must not wipe the last successful chart.
                if result.issue == nil || report?.request != key || report?.window.samples.isEmpty == true {
                    // Calendar days can last 23 or 25 hours. Only the rolling
                    // view uses a fixed duration. Leave the future of today blank.
                    let period = key.day ?? DateInterval(start: until.addingTimeInterval(-sensorDay), end: until)
                    let window = SensorChartWindow(result.points, window: period, metric: key.metric)
                    if let selected, selected < window.interval.start { self.selected = nil }
                    report = Report(request: key, window: window, background: result.background)
                }
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
            }
        }
    }

    @ViewBuilder private var periodBar: some View {
        if let chosenDay {
            HStack(spacing: 0) {
                arrow(next: false).disabled(chosenDay <= earliestDay).opacity(chosenDay <= earliestDay ? 0.3 : 1)
                DatePicker("Дата показаний", selection: Binding(get: { chosenDay }, set: { move(to: $0) }),
                           in: earliestDay...now, displayedComponents: .date)
                    .datePickerStyle(.compact).labelsHidden().tint(metric.tint)
                    .frame(maxWidth: .infinity).accessibilityIdentifier("sensorChartDate")
                let today = calendar.isDate(chosenDay, inSameDayAs: now)
                arrow(next: true).disabled(today).opacity(today ? 0.3 : 1)
            }
        } else {
            let end = report?.request == request ? report?.window.interval.end ?? now : now
            Text(verbatim: date(end.addingTimeInterval(-sensorDay), "d MMM, HH:mm") +
                 " – " + date(end, "d MMM, HH:mm"))
                .font(.subheadline).monospacedDigit().foregroundStyle(DashboardLayout.hint)
                .multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
        }
    }

    private func arrow(next: Bool) -> some View {
        Button {
            if let date = calendar.date(byAdding: .day, value: next ? 1 : -1, to: chosenDay ?? now) {
                move(to: date)
            }
        } label: {
            Image(systemName: next ? "chevron.right" : "chevron.left")
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(metric.tint)
        .accessibilityLabel(Text(next ? "Следующие сутки" : "Предыдущие сутки"))
    }

    private func move(to day: Date?) {
        selected = nil
        chosenDay = day.map { calendar.startOfDay(for: max(earliestDay, min(now, $0))) }
    }

    private func reading(_ sample: SensorChartWindow.Sample) -> some View {
        VStack(spacing: 4) {
            HStack(spacing: 10) {
                Image(systemName: metric.symbol).foregroundStyle(metric.tint).accessibilityHidden(true)
                Text(verbatim: metric.text(sample.value)).monospacedDigit()
            }
            .font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.65)
            Text(verbatim: date(sample.time, "d MMMM, HH:mm:ss"))
                .font(.subheadline).monospacedDigit().foregroundStyle(DashboardLayout.hint)
        }.accessibilityElement(children: .combine)
    }

    private func statistic(_ name: String, _ value: Double) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: name).foregroundStyle(DashboardLayout.hint)
            Spacer(minLength: 0)
            Text(verbatim: metric.text(value)).fontWeight(.semibold).monospacedDigit().fixedSize()
        }
        .frame(minHeight: 32).accessibilityElement(children: .combine)
    }

    private func plot(_ window: SensorChartWindow, index: Int) -> some View {
        let chosen = window.samples[index]
        let ticks = window.ticks
        let baseline = ticks[0]
        let top = ticks[ticks.count - 1]
        return Chart {
            ForEach(window.series.points) { point in
                if point.isolated {
                    PointMark(x: .value("Время", point.x), y: .value(metric.title, point.y))
                        .symbolSize(24).foregroundStyle(metric.tint)
                } else {
                    AreaMark(x: .value("Время", point.x), yStart: .value("Основание", baseline),
                             yEnd: .value(metric.title, point.y), series: .value("Участок", point.segment))
                        .foregroundStyle(LinearGradient(colors: [metric.tint.opacity(0.26), .clear],
                                                        startPoint: .top, endPoint: .bottom))
                    LineMark(x: .value("Время", point.x), y: .value(metric.title, point.y),
                             series: .value("Участок", point.segment))
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .foregroundStyle(metric.tint)
                }
            }
            RuleMark(x: .value("Выбрано", chosen.position))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4])).foregroundStyle(.white.opacity(0.7))
            PointMark(x: .value("Время", chosen.position), y: .value(metric.title, chosen.value))
                .symbolSize(84).foregroundStyle(.white)
            PointMark(x: .value("Время", chosen.position), y: .value(metric.title, chosen.value))
                .symbolSize(42).foregroundStyle(metric.tint)
        }
        .chartLegend(.hidden)
        .chartXScale(domain: 0.0...1.0, range: .plotDimension(padding: 6))
        .chartYScale(domain: baseline...top, range: .plotDimension(padding: 6))
        .chartXAxis {
            AxisMarks(values: [0.125, 0.375, 0.625, 0.875]) { tick in
                AxisGridLine().foregroundStyle(DashboardLayout.rule.opacity(0.22))
                if let x = tick.as(Double.self) {
                    AxisValueLabel {
                        Text(verbatim: date(window.interval.start.addingTimeInterval(x * window.interval.duration), "HH:mm"))
                            .font(.caption2).monospacedDigit().foregroundStyle(DashboardLayout.hint)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: ticks) { tick in
                AxisGridLine().foregroundStyle(DashboardLayout.rule.opacity(0.4))
                AxisValueLabel().foregroundStyle(DashboardLayout.hint)
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                Color.clear.contentShape(Rectangle()).onTapGesture { location in
                    guard let frame = proxy.plotFrame else { return }
                    let plot = geo[frame]
                    guard plot.contains(location), let x: Double = proxy.value(atX: location.x - plot.minX) else { return }
                    let requested = window.interval.start.addingTimeInterval(x * window.interval.duration)
                    if let nearest = window.nearest(requested) {
                        selected = nearest == window.samples.count - 1 ? nil : window.samples[nearest].time
                    }
                }
            }
        }
        .frame(height: 222)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("sensorChart-" + metric.rawValue)
        .accessibilityLabel(Text("График. " + metric.title))
        .accessibilityValue(Text(date(chosen.time, "d MMMM, HH:mm:ss") + ", " + metric.text(chosen.value)))
        .accessibilityAdjustableAction { direction in
            let next = index + (direction == .increment ? 1 : -1)
            if window.samples.indices.contains(next) { selected = window.samples[next].time }
        }
    }

    private func date(_ value: Date, _ format: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.calendar = calendar
        formatter.timeZone = zone
        formatter.dateFormat = format
        return formatter.string(from: value)
    }
}
