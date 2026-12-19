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
    let points: [Point]
    let events: [Event]
    let jobs: [Job]
    let seconds, revision: Int
}

struct ActivityView: View {
    @EnvironmentObject private var store: HeaterStore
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
        List {
            if let warning { Text(warning).foregroundStyle(.orange) }
            if let activity {
                if scheduling { schedule(activity) } else { history(activity) }
            } else if warning == nil { ProgressView("Получаем данные") }
        }
        .navigationTitle(scheduling ? "Таймер и расписание" : "История")
        .task { await load() }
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
    @ViewBuilder private func history(_ data: HeaterActivity) -> some View {
        Section {
            LabeledContent("Подтверждённая работа", value: "\(data.seconds / 3600) ч \(data.seconds / 60 % 60) мин")
            Text("Считаем только время со свежими ответами в режиме «Работает». Пропуски связи не учитываются.").font(.footnote).foregroundStyle(.secondary)
        }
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
