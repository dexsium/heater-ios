import SwiftUI

@MainActor
struct ScheduleView: View {
    let device: SavedDevice
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.timeZone) private var zone
    @StateObject private var model = ScheduleModel()
    @State private var minutes = 30
    @State private var kind = "start"
    @State private var weekly = false
    @State private var once = Date.now.addingTimeInterval(3600)
    @State private var weeklyTime = Date.now.addingTimeInterval(3600)
    @State private var weekdays: Set<Int> = []
    @State private var pending: Confirmation?

    // Never replace the action or its revision with values from a later poll.
    private struct Confirmation {
        let action: ScheduleAction
        let revision: Int
        let button: String
        let detail: String
        var removing: Bool = false
    }

    private let accent = Color(red: 0.42, green: 0.78, blue: 1)
    private let dayNames = ["Понедельник", "Вторник", "Среда", "Четверг", "Пятница", "Суббота", "Воскресенье"]
    private let shortDays = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]
    private let caution = "Нужна связь сервера с пультом и отопителем. Таймер не гарантирует остановку. Климат-контроль с автозапуском может снова включить отопитель."
    private var blocked: Bool { model.saving || model.offline }

    var body: some View {
        HeaterList {
            if let snapshot = model.snapshot {
                current(snapshot)
                timer(snapshot)
                schedule(snapshot)
            } else if model.offline {
                Text("Не удалось получить задания. Потяните вниз, чтобы обновить список.")
            } else {
                ProgressView("Получаем задания…")
            }
        }
        .navigationTitle("Таймер и расписание")
        .navigationBarTitleDisplayMode(.inline)
        .tint(accent)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await model.refresh(store, device) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.saving)
                .accessibilityLabel("Обновить задания")
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.saving || model.offline || model.message != nil {
                Group {
                    if model.saving {
                        ProgressView("Сохраняем…")
                    } else {
                        Text(model.message ?? "Нет связи с сервером. Список заданий может быть устаревшим.")
                            .foregroundStyle(model.offline ? DashboardLayout.orange : Color.white)
                    }
                }
                .font(.subheadline).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity).padding().background(DashboardBackdrop.bottom)
                .accessibilityIdentifier("scheduleMessage")
            }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await model.observe(store, device) }
        }
        .refreshable { await model.refresh(store, device) }
        .task(id: model.message) {
            guard model.message != nil else { return }
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            model.clearMessage()
        }
        .confirmationDialog("Подтвердите действие для «\(device.name)»",
            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
            titleVisibility: .visible, presenting: pending
        ) { choice in
            Button(choice.button, role: choice.removing ? .destructive : nil) {
                guard !blocked else { return }
                Task {
                    await model.submit(choice.action, revision: choice.revision, store: store, device: device)
                }
            }.disabled(blocked).accessibilityIdentifier("confirmSchedule")
            Button("Назад", role: .cancel) {}
        } message: { choice in
            Text(choice.detail + "\n\n" + (choice.removing
                ? "Удаление задания не изменит текущий режим отопителя." : caution))
        }
    }

    private func current(_ snapshot: ScheduleSnapshot) -> some View {
        Section("Активные задания") {
            if snapshot.jobs.isEmpty {
                Text("Заданий нет").foregroundStyle(DashboardLayout.hint)
            }
            ForEach(snapshot.jobs) { job in
                let title = job.mode == "timer" ? "Таймер остановки" : (job.kind == "start" ? "Запуск" : "Остановка")
                let detail = description(job)
                HStack(spacing: 12) {
                    Image(systemName: job.mode == "timer" ? "timer" : (job.mode == "weekly" ? "repeat" : "calendar"))
                        .font(.title3).foregroundStyle(accent).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(title).font(.headline)
                        Text(detail).font(.subheadline).foregroundStyle(DashboardLayout.hint)
                            .fixedSize(horizontal: false, vertical: true)
                        if job.mode == "timer" {
                            countdown(until: job.at, serverNow: snapshot.now)
                        }
                    }.accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                    Button(role: .destructive) {
                        pending = Confirmation(action: .cancel(job), revision: snapshot.revision,
                                               button: "Удалить задание", detail: "\(title)\n\(detail)", removing: true)
                    } label: {
                        Image(systemName: "trash").foregroundStyle(.red)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(blocked)
                    .accessibilityLabel("Удалить задание. \(title). \(detail)")
                    .accessibilityIdentifier("removeSchedule-\(job.id)")
                }
            }
        }
    }

    @ViewBuilder private func countdown(until deadline: Int, serverNow: Int) -> some View {
        if model.offline {
            Text("Нет связи с сервером. Остаток времени неизвестен.")
                .font(.footnote).foregroundStyle(DashboardLayout.orange)
        } else {
            let received = model.receivedAt
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                let elapsed = max(0, Int(tick.date.timeIntervalSince(received)))
                let left = max(0, deadline - serverNow - elapsed)
                if left == 0 {
                    Text("Проверяем результат…").font(.subheadline).foregroundStyle(accent)
                } else {
                    let clock = String(format: "%02d:%02d:%02d", left / 3600, left / 60 % 60, left % 60)
                    Text("Осталось \(clock)").font(.subheadline.weight(.semibold)).monospacedDigit()
                        .foregroundStyle(accent)
                        .accessibilityLabel("Осталось \(left / 3600) ч \(left / 60 % 60) мин \(left % 60) с")
                }
            }
        }
    }

    private func timer(_ snapshot: ScheduleSnapshot) -> some View {
        Section {
            VStack(spacing: 8) {
                Stepper("Через \(minutes) мин", value: $minutes, in: 1...720)
                    .monospacedDigit().accessibilityIdentifier("scheduleMinutes")
                HStack(spacing: 8) {
                    ForEach([30, 60, 120], id: \.self) { preset in
                        Button { minutes = preset } label: {
                            Text("\(preset) мин").font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(minutes == preset ? Color.blue : Color.blue.opacity(0.15), in: Capsule())
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(minutes == preset ? .isSelected : [])
                        .accessibilityIdentifier("schedulePreset-\(preset)")
                    }
                }
                Slider(value: Binding(get: { Double(minutes) }, set: { minutes = Int($0) }),
                       in: 1...720, step: 1)
                    .accessibilityLabel("Длительность таймера")
                    .accessibilityValue("\(minutes) мин")
            }.disabled(blocked)
            if !snapshot.canTimeStop {
                Text(snapshot.reason ?? "Таймер доступен, когда отопитель работает.")
                    .font(.footnote).foregroundStyle(DashboardLayout.hint)
            }
            Button {
                let target = Date(timeIntervalSince1970: Double(snapshot.now + minutes * 60))
                let detail = "Остановка через \(minutes) мин после подтверждения.\nПримерно \(dateText(target, in: zone))"
                pending = Confirmation(action: .timer(minutes), revision: snapshot.revision,
                                       button: "Поставить таймер", detail: detail)
            } label: {
                Label("Поставить таймер", systemImage: "timer")
            }
            .disabled(blocked || !snapshot.canTimeStop)
            .accessibilityIdentifier("setStopTimer")
        } header: {
            Text("Таймер остановки")
        } footer: {
            Text("От 1 минуты до 12 часов. \(caution)")
        }
    }

    private func schedule(_ snapshot: ScheduleSnapshot) -> some View {
        let date = Date(timeIntervalSince1970: floor(once.timeIntervalSince1970 / 60) * 60)
        let valid = weekly ? !weekdays.isEmpty : (60...604800).contains(Int(date.timeIntervalSince1970) - snapshot.now)
        let actionName = kind == "start" ? "Запланировать запуск" : "Запланировать остановку"
        return Section {
            if snapshot.canAdd {
                Picker("Действие", selection: $kind) {
                    Text("Запуск").tag("start")
                    Text("Остановка").tag("stop")
                }.pickerStyle(.segmented).accessibilityIdentifier("scheduleKind")
                Picker("Повтор", selection: $weekly) {
                    Text("Один раз").tag(false)
                    Text("По дням недели").tag(true)
                }.pickerStyle(.segmented).accessibilityIdentifier("scheduleRepeat")
                if weekly {
                    DatePicker("Время", selection: $weeklyTime, displayedComponents: .hourAndMinute)
                    ViewThatFits(in: .horizontal) {
                        days(1...7)
                        VStack(spacing: 6) { days(1...4); days(5...7) }
                    }.frame(maxWidth: .infinity)
                } else {
                    DatePicker("Дата и время", selection: $once, displayedComponents: [.date, .hourAndMinute])
                }
                if !valid {
                    Text(weekly ? "Выберите хотя бы один день недели." : "Выберите время от 1 минуты до 7 дней от текущего момента.")
                        .font(.footnote).foregroundStyle(DashboardLayout.orange)
                }
                Button(actionName) {
                    let action: ScheduleAction
                    let detail: String
                    if weekly {
                        var calendar = Calendar(identifier: .gregorian)
                        calendar.timeZone = zone
                        let hour = calendar.component(.hour, from: weeklyTime)
                        let minute = calendar.component(.minute, from: weeklyTime)
                        let selected = weekdays.sorted()
                        action = .weekly(kind: kind, days: selected, hour: hour, minute: minute, zone: zone.identifier)
                        detail = weeklyText(selected, hour, minute) + "\n" + zone.identifier
                    } else {
                        action = .once(kind: kind, date: date, zone: zone.identifier)
                        detail = dateText(date, in: zone)
                    }
                    pending = Confirmation(action: action, revision: snapshot.revision, button: actionName,
                                           detail: (kind == "start" ? "Запуск" : "Остановка") + "\n" + detail)
                }.disabled(!valid).accessibilityIdentifier("addSchedule")
            } else if snapshot.jobs.contains(where: { $0.mode == "legacy" }) {
                Text("Дождитесь выполнения задания из предыдущей версии или удалите его, чтобы создать новое.")
                    .foregroundStyle(DashboardLayout.hint)
            } else {
                Text("Достигнут лимит заданий. Чтобы добавить новое, удалите одно из текущих.")
                    .foregroundStyle(DashboardLayout.hint)
            }
        } header: {
            Text("Новое задание")
        } footer: {
            Text("Часовой пояс iPhone · \(zone.identifier). Задания хранятся на сервере и сохраняют выбранный часовой пояс. Приложение можно закрыть.")
        }.disabled(blocked)
    }

    private func days(_ range: ClosedRange<Int>) -> some View {
        HStack(spacing: 2) {
            ForEach(range, id: \.self) { day in
                let selected = weekdays.contains(day)
                Button {
                    if selected { weekdays.remove(day) } else { weekdays.insert(day) }
                } label: {
                    Text(shortDays[day - 1]).font(.subheadline.weight(.semibold))
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .frame(width: 44, height: 44)
                        .background(selected ? Color.blue : Color.clear, in: Circle())
                        .overlay { Circle().strokeBorder(DashboardLayout.edge) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(dayNames[day - 1]))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("scheduleWeekday-\(day)")
            }
        }
    }

    private func weeklyText(_ days: [Int], _ hour: Int, _ minute: Int) -> String {
        let names = days.filter { (1...7).contains($0) }.sorted().map { shortDays[$0 - 1] }
        let label = names.count == 7 ? "Ежедневно" : names.joined(separator: ", ")
        return label + String(format: " · %02d:%02d", hour, minute)
    }

    private func dateText(_ date: Date, in zone: TimeZone) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "ru_RU")
        format.timeZone = zone
        format.dateFormat = "d MMM yyyy, HH:mm"
        return format.string(from: date) + " · " + zone.identifier
    }

    private func description(_ job: ScheduleJob) -> String {
        let saved = TimeZone(identifier: job.zone) ?? zone
        let next = dateText(Date(timeIntervalSince1970: Double(job.at)), in: saved)
        if job.mode == "weekly" {
            return weeklyText(job.days, job.hour, job.minute) + "\nБлижайшее время · " + next
        }
        return next
    }
}
