import SwiftUI
import Charts

protocol ActivityTime {
    var milliseconds: [String: Int] { get }
    var running: Int { get }
    var legacy: Int { get }
    var journalSeconds: Int? { get }
}

extension ActivityTime {
    var runningMilliseconds: Int {
        let levels = (FuelReport.levels + ["AUTO", "UNKNOWN"]).reduce(0) { $0 + (milliseconds[$1] ?? 0) }
        return levels / 1000 == running ? levels : running * 1000
    }
    var measuredMilliseconds: Int {
        ["START", "WARM", "PURGE"].reduce(runningMilliseconds) { $0 + (milliseconds[$1] ?? 0) }
    }
    var cycleSeconds: Int { legacy + measuredMilliseconds / 1000 + (journalSeconds ?? 0) }
    func duration(_ name: String) -> String {
        FuelNumbers.duration(Double(milliseconds[name] ?? 0) / 1000)
    }
}

struct HeaterActivity: Decodable {
    struct Day: Decodable, ActivityTime {
        let start, end, legacy, running, starts, gaps: Int
        let milliseconds: [String: Int]
        let journalSeconds: Int?
        let partial: Bool
        let available: Bool?
    }
    let daily: Day?

    static func dayQuery(for date: Date, zone: TimeZone = .current) -> [URLQueryItem] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        guard let interval = calendar.dateInterval(of: .day, for: date) else { return [] }
        return [URLQueryItem(name: "day", value: String(Int(interval.start.timeIntervalSince1970))),
                URLQueryItem(name: "until", value: String(Int(interval.end.timeIntervalSince1970)))]
    }

    struct Point: Decodable, Identifiable {
        let at: Int
        let ambient, voltage: Double?
        var id: Int { at }
        var date: Date { Date(timeIntervalSince1970: Double(at)) }
    }
    struct Event: Decodable, Identifiable {
        let id, at: Int
        let text: String
    }
    struct Job: Decodable, Identifiable {
        let kind: String
        let at: Int
        var id: String { kind }
    }
    struct Hours: Decodable, ActivityTime {
        let legacy, running, starts, gaps, at: Int
        let stored: Bool
        let journalSeconds: Int?
        let awaitingStatus: Bool?
        let milliseconds: [String: Int]
        var preparation: Int { ((milliseconds["START"] ?? 0) + (milliseconds["WARM"] ?? 0)) / 1000 }
        static func clock(_ seconds: Int) -> String {
            if seconds < 3600 { return FuelNumbers.duration(Double(seconds)) }
            return String(format: "%d ч %02d мин %02d с", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
    }
    let hours: Hours?
    let points: [Point]
    let events: [Event]
    let jobs: [Job]
    let seconds, revision: Int

    // The activity API returns newest IDs first, including events in the same second.
    var recentEvents: ArraySlice<Event> { events.prefix(5) }
    var earlierEvents: ArraySlice<Event> { events.dropFirst(recentEvents.count) }
}

struct ActivityView: View {
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.scenePhase) private var scene
    let device: SavedDevice
    @State private var activity: HeaterActivity?
    @State private var pinnedDay: Date?
    @State private var today = Date.now
    @State private var showLifetime = false
    @State private var showEarlierEvents = false
    @State private var requestID: UUID?
    @State private var warning: String?
    @Environment(\.timeZone) private var timeZone

    private var selectedDay: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.startOfDay(for: pinnedDay ?? today)
    }

    private struct Request: Equatable {
        let date: Date
        let scene: ScenePhase
        let zone: TimeZone
    }

    private var dateSelection: Binding<Date> {
        Binding(get: { selectedDay }, set: { date in
            today = .now
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            pinnedDay = calendar.isDate(date, inSameDayAs: today) ? nil : date
            showLifetime = false
        })
    }
    var body: some View {
        HeaterList {
            if let warning { Text(warning).foregroundStyle(.orange) }
            if let activity {
                history(activity)
            } else if warning == nil { ProgressView("Получаем данные") }
        }
        .navigationTitle("История")
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in today = .now }
        .onChange(of: scene) { _, phase in
            if phase == .active { today = .now }
        }
        .task(id: Request(date: selectedDay, scene: scene, zone: timeZone)) {
            guard scene == .active else { return }
            repeat {
                await load()
                try? await Task.sleep(for: .seconds(10))
            } while !Task.isCancelled
        }
        .refreshable { await load() }
    }
    @ViewBuilder private func runtime(_ data: HeaterActivity) -> some View {
        let matching: HeaterActivity.Day? = data.daily.flatMap { $0.start == Int(selectedDay.timeIntervalSince1970) ? $0 : nil }
        let day = matching?.available == false ? nil : matching
        Section("Моточасы") {
            DatePicker("Дата", selection: dateSelection, in: Date(timeIntervalSince1970: 86400)...Date.now,
                       displayedComponents: .date)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(pinnedDay == nil ? "За сегодня" : "За выбранные сутки")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    if pinnedDay != nil {
                        Button("Сегодня") { dateSelection.wrappedValue = .now }
                            .buttonStyle(.borderless)
                    }
                }
                if let day {
                    Text(HeaterActivity.Hours.clock(day.cycleSeconds))
                        .font(.system(.largeTitle, design: .rounded, weight: .bold))
                        .monospacedDigit()
                        .minimumScaleFactor(0.72)
                    if data.hours != nil {
                        Text("Запусков за сутки · \(day.starts)").font(.subheadline).foregroundStyle(.secondary)
                        if day.gaps > 0 {
                            Label("Пропущено интервалов за сутки · \(day.gaps)", systemImage: "antenna.radiowaves.left.and.right.slash")
                                .font(.footnote).foregroundStyle(.orange)
                            Text("Пульт не получил достаточно радиоответов, чтобы подтвердить это время.")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else if !day.partial {
                            Text("За сутки без пропусков").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                    if day.partial && day.gaps == 0 {
                        Label("За эти сутки сохранилась только часть данных.", systemImage: "clock")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                } else if matching == nil && data.daily != nil && warning == nil {
                    ProgressView("Получаем данные за сутки")
                } else {
                    Text(data.daily == nil ? "Сервер пока не передаёт данные по суткам" : "Нет данных за эту дату")
                        .foregroundStyle(.secondary)
                }
                if pinnedDay == nil && data.hours?.awaitingStatus == true {
                    Label("Ждём свежий статус. Показано последнее сохранённое время.", systemImage: "clock")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            if let day, let credit = day.journalSeconds, credit > 0 {
                VStack(alignment: .leading, spacing: 5) {
                    LabeledContent("По журналу · оценка", value: HeaterActivity.Hours.clock(credit))
                        .monospacedDigit()
                    Text("Уже входит в итог за выбранные сутки и за всё время. Не влияет на расход топлива и разбивку по этапам.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            LabeledContent("Моточасы за всё время",
                           value: HeaterActivity.Hours.clock(data.hours?.cycleSeconds ?? data.seconds))
                .font(.headline).monospacedDigit()
            if let hours = data.hours {
                DisclosureGroup("Общий счётчик") {
                    meterDetails(hours)
                }
            } else {
                Text("Пока нет данных счётчика пульта. Моточасы рассчитаны по ответам, полученным сервером.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        if let hours = data.hours {
            Section {
                Picker("Период разбивки", selection: $showLifetime) {
                    Text("За сутки").tag(false)
                    Text("За всё время").tag(true)
                }.pickerStyle(.segmented)
            } header: { Text("Разбивка моточасов") }
            if showLifetime {
                breakdown(hours)
            } else if let day {
                breakdown(day)
            }
        }
        Section {
            NavigationLink { FuelView(device: device) } label: { Label("Топливо", systemImage: "fuelpump.fill") }
        }
    }

    @ViewBuilder private func meterDetails(_ hours: HeaterActivity.Hours) -> some View {
        LabeledContent("Запуски с начала учёта", value: String(hours.starts))
        if hours.legacy > 0 {
            LabeledContent("До перехода на счётчик пульта", value: FuelNumbers.duration(Double(hours.legacy)))
            LabeledContent("По счётчику пульта", value: HeaterActivity.Hours.clock(hours.measuredMilliseconds / 1000))
        }
        HStack {
            Label("Синхронизация", systemImage: "arrow.triangle.2.circlepath")
            Spacer()
            Text(Date(timeIntervalSince1970: Double(hours.at)), format: .dateTime.day().month().hour().minute())
                .foregroundStyle(.secondary)
        }
        if !hours.stored {
            Label("Пульт не смог сохранить последнюю запись в памяти. При отключении питания часть данных может потеряться.", systemImage: "exclamationmark.triangle")
                .font(.footnote).foregroundStyle(.orange)
        }
        if hours.gaps > 0 {
            LabeledContent("Пропуски за всё время", value: String(hours.gaps))
            Text("Сюда входят пропуски старых прошивок. Число показывает количество интервалов, а не потерянные секунды.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func breakdown(_ hours: any ActivityTime) -> some View {
        Section {
            ForEach(FuelReport.levels + ["AUTO", "UNKNOWN"], id: \.self) { key in
                let elapsed = hours.milliseconds[key] ?? 0
                VStack(alignment: .leading, spacing: 5) {
                    LabeledContent(FuelReport.title(key), value: hours.duration(key))
                    if elapsed > 0 {
                        ProgressView(value: Double(elapsed), total: max(Double(elapsed), Double(hours.runningMilliseconds)))
                            .tint(key == "UNKNOWN" ? .orange : .cyan)
                    }
                }
            }
        } header: { Text("Работа по режимам") } footer: {
            Text("В штатном AUTO пульт получает заданную температуру. При работе нашего климат-контроля учитываются подтверждённые ступени H1–H6.")
        }
        Section {
            phaseRow("Запуск", hours.milliseconds["START"] ?? 0, hours, .orange)
            phaseRow("Прогрев", hours.milliseconds["WARM"] ?? 0, hours, .yellow)
            phaseRow("Работа", hours.runningMilliseconds, hours, .mint)
            phaseRow("Продувка", hours.milliseconds["PURGE"] ?? 0, hours, .cyan)
        } header: { Text("Время по этапам") } footer: {
            Text("Каждый этап входит в моточасы один раз. Ожидание не учитывается.")
        }
    }
    private func phaseRow(_ title: String, _ ms: Int, _ hours: any ActivityTime, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(title, value: ms > 0 && ms < 1000 ? "< 1 с" : HeaterActivity.Hours.clock(ms / 1000))
            ProgressView(value: Double(ms), total: Double(max(1, hours.measuredMilliseconds)))
                .tint(color).accessibilityHidden(true)
        }.padding(.vertical, 3)
    }
    @ViewBuilder private func history(_ data: HeaterActivity) -> some View {
        runtime(data)
        Section("За последние сутки") {
            graph("Температура в помещении, °C", data.points, \.ambient)
            graph("Напряжение, В", data.points, \.voltage)
        }
        Section("События") {
            if data.events.isEmpty { Text("Пока нет событий").foregroundStyle(.secondary) }
            ForEach(data.recentEvents) { event in eventRow(event) }
            if !data.earlierEvents.isEmpty {
                DisclosureGroup("Предыдущие события (\(data.earlierEvents.count))", isExpanded: $showEarlierEvents) {
                    ForEach(data.earlierEvents) { event in eventRow(event) }
                }
            }
        }
    }
    private func eventRow(_ event: HeaterActivity.Event) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(event.text)
            Text(Date(timeIntervalSince1970: Double(event.at)), format: .dateTime.day().month().hour().minute().second())
                .font(.caption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func graph(_ title: String, _ points: [HeaterActivity.Point], _ key: KeyPath<HeaterActivity.Point, Double?>) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.subheadline)
            if points.contains(where: { $0[keyPath: key] != nil }) {
                Chart(points) { point in
                    if let number = point[keyPath: key] {
                        PointMark(x: .value("Время", point.date), y: .value(title, number))
                            .symbolSize(9).foregroundStyle(.orange)
                    }
                }.frame(height: 154)
            } else { Text("Пока нет показаний").foregroundStyle(.secondary) }
        }
    }
    @MainActor private func load() async {
        let token = UUID()
        let date = selectedDay
        let zone = timeZone
        requestID = token
        do {
            guard let (client, id) = try store.cloudClient(for: device) else { throw URLError(.cannotConnectToHost) }
            let result = try await client.activity(deviceID: id, date: date, zone: zone)
            guard !Task.isCancelled, requestID == token, selectedDay == date, zone == timeZone else { return }
            activity = result
            warning = nil
        } catch {
            guard requestID == token, selectedDay == date, zone == timeZone else { return }
            if !Task.isCancelled { warning = "Нет ответа сервера. Потяните вниз для обновления." }
        }
    }
}
