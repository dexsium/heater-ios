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

struct SmartLifeSensorChart: View {
    @ObservedObject var store: SmartLifeStore
    let deviceID: String
    let metric: SmartLifeSensorMetric
    @Environment(\.scenePhase) private var phase
    @Environment(\.timeZone) private var zone
    @State private var now = Date()
    @State private var chosenDay: Date?
    @State private var report: Report?
    @State private var issue: String?

    private struct Request: Hashable {
        let account: UUID?
        let device: String
        let metric: SmartLifeSensorMetric
        let registered: Bool
        let day: DateInterval?
    }

    private struct Report {
        let request: Request
        let window: SensorChartWindow
        let drawing: SensorChartDrawing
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
                            if !window.series.points.isEmpty {
                                SensorHistoryPlot(metric: metric, window: window, drawing: report.drawing)
                                    .id(key)
                                Text("Коснитесь графика и проведите пальцем, чтобы посмотреть показания. Разрывы означают пропуски в записи.")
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
                if result.issue == nil || report?.request != key || report?.window.series.points.isEmpty == true {
                    // Calendar days can last 23 or 25 hours. Only the rolling
                    // view uses a fixed duration. Leave the future of today blank.
                    let period = key.day ?? DateInterval(start: until.addingTimeInterval(-sensorDay), end: until)
                    let field: SensorMetric = key.metric == .temperature ? .temperature : .humidity
                    let window = SensorChartWindow(result.points, window: period, metric: field)
                    report = Report(request: key, window: window,
                                    drawing: SensorChartDrawing(window, calendar: calendar),
                                    background: result.background)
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
        chosenDay = day.map { calendar.startOfDay(for: max(earliestDay, min(now, $0))) }
    }

    private func statistic(_ name: String, _ value: Double) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: name).foregroundStyle(DashboardLayout.hint)
            Spacer(minLength: 0)
            Text(verbatim: metric.text(value)).fontWeight(.semibold).monospacedDigit().fixedSize()
        }
        .frame(minHeight: 32).accessibilityElement(children: .combine)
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

/// Prepared once per archive refresh. The fill closes each individual line
/// against the lower tick. No segment or control point crosses a missing value.
private struct SensorChartDrawing {
    let line: Path
    let fill: Path
    let singletons: [CGPoint]
    let axisLabels: [Double: String]
    let timestamp: DateFormatter

    init(_ window: SensorChartWindow, calendar: Calendar) {
        let baseline = window.ticks[0]
        let top = window.ticks[window.ticks.count - 1]
        func point(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: x, y: (top - y) / (top - baseline))
        }
        var stroke = Path(), area = Path(), run = Path()
        var dots: [CGPoint] = []
        var firstX = 0.0
        for (i, sample) in window.series.points.enumerated() {
            if sample.isolated {
                dots.append(point(sample.x, sample.y))
                continue
            }
            if run.isEmpty {
                firstX = sample.x
                run.move(to: point(sample.x, sample.y))
            }
            if i < window.spans.count, let span = window.spans[i] {
                let third = (span.right.x - span.left.x) / 3
                run.addCurve(to: point(span.right.x, span.right.y),
                             control1: point(span.left.x + third, span.control1),
                             control2: point(span.right.x - third, span.control2))
            } else {
                stroke.addPath(run)
                run.addLine(to: point(sample.x, baseline))
                run.addLine(to: point(firstX, baseline))
                run.closeSubpath()
                area.addPath(run)
                run = Path()
            }
        }
        line = stroke
        fill = area
        singletons = dots

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru_RU")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        var labels = [Double: String]()
        for x in Self.axisPositions { labels[x] = formatter.string(from: window.time(at: x)) }
        axisLabels = labels
        formatter.dateFormat = "d MMMM, HH:mm:ss"
        timestamp = formatter
    }

    static let axisPositions = [0.125, 0.375, 0.625, 0.875]

    func curves(in rect: CGRect, color: Color) -> some View {
        Canvas { context, _ in
            let scale = CGAffineTransform(a: rect.width, b: 0, c: 0, d: rect.height,
                                          tx: rect.minX, ty: rect.minY)
            context.fill(fill.applying(scale), with: .linearGradient(
                Gradient(colors: [color.opacity(0.26), .clear]),
                startPoint: CGPoint(x: rect.midX, y: rect.minY),
                endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
            context.stroke(line.applying(scale), with: .color(color),
                           style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            for dot in singletons {
                let center = dot.applying(scale)
                let bounds = CGRect(x: center.x - 2.75, y: center.y - 2.75, width: 5.5, height: 5.5)
                context.fill(Path(ellipseIn: bounds), with: .color(color))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Keep touch updates local to the plot. A change of device, metric or period
/// creates a new plot; a background refresh preserves the selected instant.
private struct SensorHistoryPlot: View {
    let metric: SmartLifeSensorMetric
    let window: SensorChartWindow
    let drawing: SensorChartDrawing
    @State private var selected: Date?

    var body: some View {
        if let chosen = window.selection(at: selected) {
            let time = drawing.timestamp.string(from: chosen.time)
            let value = chosen.value.map { (chosen.estimated ? "≈" : "") + metric.text($0) } ?? "Нет данных"
            VStack(spacing: 12) {
                VStack(spacing: 4) {
                    HStack(spacing: 10) {
                        Image(systemName: metric.symbol).foregroundStyle(metric.tint).accessibilityHidden(true)
                        Text(verbatim: value).monospacedDigit()
                    }
                    .font(.largeTitle.bold()).lineLimit(1).minimumScaleFactor(0.65)
                    Text(verbatim: time)
                        .font(.subheadline).monospacedDigit().foregroundStyle(DashboardLayout.hint)
                }.accessibilityElement(children: .combine)
                plot(chosen)
                    .accessibilityElement(children: .ignore)
                    .accessibilityIdentifier("sensorChart-" + metric.rawValue)
                    .accessibilityLabel(Text("График. " + metric.title))
                    .accessibilityValue(Text(verbatim: time + ", " + value))
                    .accessibilityAdjustableAction { direction in
                        if let next = window.adjacentSample(to: chosen.time, forward: direction == .increment) {
                            selected = next
                        }
                    }
            }
            .transaction { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
            .onChange(of: window.interval) { _, interval in
                if let selected, selected < interval.start || selected > interval.end { self.selected = nil }
            }
        }
    }

    private func plot(_ chosen: SensorChartWindow.Selection) -> some View {
        let ticks = window.ticks
        let baseline = ticks[0], top = ticks[ticks.count - 1]
        return Chart {
            RuleMark(x: .value("Выбрано", chosen.position))
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4])).foregroundStyle(.white.opacity(0.7))
            if let value = chosen.value {
                PointMark(x: .value("Время", chosen.position), y: .value(metric.title, value))
                    .symbolSize(84).foregroundStyle(.white)
                PointMark(x: .value("Время", chosen.position), y: .value(metric.title, value))
                    .symbolSize(42).foregroundStyle(metric.tint)
            }
        }
        .chartLegend(.hidden)
        .chartXScale(domain: 0.0...1.0, range: .plotDimension(padding: 6))
        .chartYScale(domain: baseline...top, range: .plotDimension(padding: 6))
        .chartXAxis {
            AxisMarks(values: SensorChartDrawing.axisPositions) { tick in
                AxisGridLine().foregroundStyle(DashboardLayout.rule.opacity(0.22))
                if let x = tick.as(Double.self), let label = drawing.axisLabels[x] {
                    AxisValueLabel {
                        Text(verbatim: label)
                            .font(.caption2).monospacedDigit().foregroundStyle(DashboardLayout.hint)
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: ticks) { _ in
                AxisGridLine().foregroundStyle(DashboardLayout.rule.opacity(0.4))
                AxisValueLabel().foregroundStyle(DashboardLayout.hint)
            }
        }
        .chartBackground { proxy in
            GeometryReader { geo in
                if let anchor = proxy.plotFrame,
                   let left = proxy.position(forX: 0.0), let right = proxy.position(forX: 1.0),
                   let upper = proxy.position(forY: top), let lower = proxy.position(forY: baseline) {
                    let frame = geo[anchor]
                    drawing.curves(in: CGRect(x: frame.minX + left, y: frame.minY + upper,
                                              width: right - left, height: lower - upper), color: metric.tint)
                }
            }
        }
        .chartOverlay { proxy in
            GeometryReader { geo in
                if let anchor = proxy.plotFrame,
                   let left = proxy.position(forX: 0.0), let right = proxy.position(forX: 1.0), right > left {
                    let frame = geo[anchor]
                    SensorChartScrubber { x in
                        selected = window.time(at: Double((x - left) / (right - left)))
                    }
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                }
            }
        }
        .frame(height: 222)
    }
}
