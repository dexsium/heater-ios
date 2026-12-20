import SwiftUI
import Charts

struct HeaterActivity: Decodable {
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
    struct Hours: Decodable {
        let legacy, running, starts, gaps, at: Int
        let stored: Bool
        let journalSeconds: Int?
        let awaitingStatus: Bool?
        let milliseconds: [String: Int]
        var preparation: Int { ((milliseconds["START"] ?? 0) + (milliseconds["WARM"] ?? 0)) / 1000 }
        // Sum the disjoint phases before rounding. Neither the archived estimate
        // nor time from earlier firmware belongs to a specific power level.
        var measuredMilliseconds: Int {
            let levels = (FuelReport.levels + ["AUTO", "UNKNOWN"]).reduce(0) { $0 + (milliseconds[$1] ?? 0) }
            let active = levels / 1000 == running ? levels : running * 1000
            return ["START", "WARM", "PURGE"].reduce(active) { $0 + (milliseconds[$1] ?? 0) }
        }
        var cycleSeconds: Int { legacy + measuredMilliseconds / 1000 + (journalSeconds ?? 0) }
        static func clock(_ seconds: Int) -> String {
            if seconds < 3600 { return FuelNumbers.duration(Double(seconds)) }
            return String(format: "%d ч %02d мин %02d с", seconds / 3600, seconds / 60 % 60, seconds % 60)
        }
        func duration(_ name: String) -> String {
            FuelNumbers.duration(Double(milliseconds[name] ?? 0) / 1000)
        }
    }
    let hours: Hours?
    let points: [Point]
    let events: [Event]
    let jobs: [Job]
    let seconds, revision: Int
}

struct ActivityView: View {
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.scenePhase) private var scene
    let device: SavedDevice
    let scheduling: Bool
    @State private var activity: HeaterActivity?
    @State private var time = Date.now.addingTimeInterval(3600)
    @State private var minutes = 30
    @State private var editing = false
    @State private var warning: String?
    @State private var confirm: String?
    @State private var chosen: Date?
    var body: some View {
        HeaterList {
            if let warning { Text(warning).foregroundStyle(.orange) }
            if let activity {
                if scheduling { schedule(activity) } else { history(activity) }
            } else if warning == nil { ProgressView("Получаем данные") }
        }
        .navigationTitle(scheduling ? "Таймер и расписание" : "История")
        .task(id: scene) {
            guard scene == .active else { return }
            repeat {
                await load()
                if scheduling { return }
                try? await Task.sleep(for: .seconds(10))
            } while !Task.isCancelled
        }
        .refreshable { await load() }
        .confirmationDialog("Подтвердите действие для «\(device.name)»",
            isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
            titleVisibility: .visible, presenting: confirm) { kind in
                Button(chosen == nil ? "Отменить задание" : (kind == "start" ? "Запланировать запуск" : "Поставить таймер"),
                       role: .destructive) {
                    let date = chosen
                    Task { await load(kind, at: date) }
                }
                Button("Назад", role: .cancel) {}
            } message: { _ in
                if let chosen {
                    Text("Время на iPhone \(chosen.formatted(date: .abbreviated, time: .shortened)). Потребуется связь с сервером и отопителем. Проверьте условия работы и возможность остановки на месте.")
                }
            }
    }
    @ViewBuilder private func schedule(_ data: HeaterActivity) -> some View {
        Section("Активные задания") {
            if data.jobs.isEmpty { Text("Заданий нет").foregroundStyle(.secondary) }
            ForEach(data.jobs) { job in
                LabeledContent(job.kind == "start" ? "Запуск" : "Остановка") {
                    Text(Date(timeIntervalSince1970: Double(job.at)), format: .dateTime.day().month().hour().minute())
                }
                Button("Отменить задание", role: .destructive) { chosen = nil; confirm = job.kind }.disabled(editing)
            }
        }
        if data.jobs.isEmpty {
            Section("Таймер остановки") {
                Stepper("Через \(minutes) мин", value: $minutes, in: 5...720, step: 5)
                Button("Настроить остановку") {
                    chosen = Date.now.addingTimeInterval(Double(minutes * 60))
                    confirm = "stop"
                }.disabled(editing || store.status?.state != "RUNNING" || store.status?.fresh != true)
            }
            Section("Разовый запуск") {
                DatePicker("Местное время", selection: $time, in: Date.now...Date.now.addingTimeInterval(604800))
                Button("Настроить запуск") { chosen = time; confirm = "start" }
                    .disabled(editing || store.status?.state != "OFF" || store.status?.fresh != true || time.timeIntervalSinceNow < 60)
            }
        }
        Section {
            Text("Задание хранится на сервере. Телефон можно закрыть. При потере связи или смене режима задание может быть пропущено. Повторной отправки не будет. Таймер не гарантирует остановку.").font(.footnote)
        }
    }
    @ViewBuilder private func runtime(_ data: HeaterActivity) -> some View {
        Section("Моточасы") {
            VStack(alignment: .leading, spacing: 6) {
                Text(HeaterActivity.Hours.clock(data.hours?.cycleSeconds ?? data.seconds))
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.72)
                Text(data.hours == nil ? "Подтверждённая работа" : "От запуска до режима ожидания")
                    .font(.subheadline).foregroundStyle(.secondary)
                if data.hours?.awaitingStatus == true {
                    Label("Ждём свежий статус. Показано последнее сохранённое время.", systemImage: "clock")
                        .font(.footnote).foregroundStyle(.orange)
                }
            }
            if let hours = data.hours {
                LabeledContent("Запуски с прошивки 31", value: String(hours.starts))
                if hours.legacy > 0 {
                    LabeledContent("До перехода на счётчик пульта", value: FuelNumbers.duration(Double(hours.legacy)))
                }
                if hours.legacy > 0 || (hours.journalSeconds ?? 0) > 0 {
                    LabeledContent("По счётчику пульта", value: HeaterActivity.Hours.clock(hours.measuredMilliseconds / 1000))
                }
                if let credit = hours.journalSeconds, credit > 0 {
                    VStack(alignment: .leading, spacing: 5) {
                        LabeledContent("По журналу · оценка", value: HeaterActivity.Hours.clock(credit))
                        Text("Включено в моточасы один раз. Не распределяется по этапам, мощности и расходу топлива.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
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
                    Text("Пропущенных интервалов за всё время · \(hours.gaps). Сюда входят и пропуски старых прошивок.")
                        .font(.footnote).foregroundStyle(.orange)
                }
            } else {
                Text("Пока считаем по ответам на сервере. После установки прошивки 31 пульт будет накапливать время и без интернета.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        if let hours = data.hours {
            Section {
                ForEach(FuelReport.levels + ["AUTO", "UNKNOWN"], id: \.self) { key in
                    let elapsed = hours.milliseconds[key] ?? 0
                    VStack(alignment: .leading, spacing: 5) {
                        LabeledContent(FuelReport.title(key), value: hours.duration(key))
                        if elapsed > 0 {
                            ProgressView(value: Double(elapsed), total: max(Double(elapsed), Double(hours.running) * 1000))
                                .tint(key == "UNKNOWN" ? .orange : .cyan)
                        }
                    }
                }
            } header: { Text("Работа по режимам") } footer: {
                Text("Разбивка доступна с прошивки 31. В штатном AUTO пульт получает заданную температуру. При работе нашего климат-контроля учитываются подтверждённые ступени H1–H6.")
            }
            Section {
                phaseRow("Запуск", hours.milliseconds["START"] ?? 0, hours, .orange)
                phaseRow("Прогрев", hours.milliseconds["WARM"] ?? 0, hours, .yellow)
                phaseRow("Работа", hours.running * 1000, hours, .mint)
                phaseRow("Продувка", hours.milliseconds["PURGE"] ?? 0, hours, .cyan)
            } header: { Text("Время по этапам") } footer: {
                Text("Каждый этап входит в моточасы один раз. Ожидание не учитывается. Разбивка ведётся с прошивки 31.")
            }
        }
        Section {
            NavigationLink { FuelView(device: device) } label: { Label("Топливо", systemImage: "fuelpump.fill") }
        }
    }
    private func phaseRow(_ title: String, _ ms: Int, _ hours: HeaterActivity.Hours, _ color: Color) -> some View {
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
            ForEach(data.events) { event in
                VStack(alignment: .leading) {
                    Text(event.text)
                    Text(Date(timeIntervalSince1970: Double(event.at)), format: .dateTime.day().month().hour().minute().second())
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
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
    @MainActor private func load(_ kind: String? = nil, at: Date? = nil) async {
        guard !editing else { return }
        editing = true
        defer { editing = false }
        do {
            guard let (client, id) = try store.cloudClient(for: device) else { throw URLError(.cannotConnectToHost) }
            if let kind, let revision = activity?.revision {
                activity = try await client.schedule(deviceID: id, kind: kind, at: at, revision: revision)
            } else { activity = try await client.activity(deviceID: id) }
            warning = nil
        } catch {
            warning = kind == nil ? "Нет ответа сервера. Потяните вниз для обновления." :
                "Изменение не подтверждено. Обновите список заданий и проверьте состояние отопителя."
        }
    }
}
