import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers

private struct V1CSV: Transferable {
    let value: V1RecordingDetail
    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { (file: V1CSV) in
            Data(file.value.csv.utf8)
        }.suggestedFileName("V1.csv")
    }
}

struct V1RecordingView: View {
    let device: SavedDevice?
    let demo: Bool
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var report: V1Recordings?
    @State private var seconds = 60
    @State private var tag = V1RecordingTag.unspecified
    @State private var selected: V1Recording?
    @State private var loading = false
    @State private var starting = false
    @State private var message: String?
    @State private var latest = UUID()
    @State private var sample: V1RecordingDetail?

    private var canStart: Bool { !demo && !starting && report?.canStart == true && message == nil }

    var body: some View {
        GeometryReader { proxy in
            let layout = DashboardLayout(size: proxy.size)
            VStack(spacing: 0) {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Закрыть записи")
                    Text("Запись ответов V1").font(.title3.bold()).frame(maxWidth: .infinity)
                    Button { Task { await fetch() } } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.disabled(loading || starting || demo).accessibilityLabel("Обновить записи")
                }.padding(9).buttonStyle(.plain)
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if demo {
                            Text("ДЕМО · Пример записи").font(.footnote.bold()).foregroundStyle(DashboardLayout.orange)
                        }
                        if let message {
                            Text(message).font(.subheadline).foregroundStyle(DashboardLayout.hint)
                        }
                        if let report {
                            if let active = report.active {
                                progress(active, report.now, layout)
                            } else {
                                setup(report, layout)
                            }
                            Text("Последние записи").font(.title2.bold()).padding(.leading, 4)
                            if report.sessions.isEmpty {
                                Text("Пока нет записей").foregroundStyle(DashboardLayout.hint)
                            }
                            ForEach(report.sessions) { session in
                                Button { selected = session } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "waveform").font(.title2).foregroundStyle(DashboardLayout.orange)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(session.tag.title).font(.headline)
                                            Text(session.date.formatted(date: .abbreviated, time: .standard))
                                            Text("\(session.seconds / 60) мин · Ответов на сервере \(session.received)")
                                            Text(session.title).foregroundStyle(session.lost > 0 ? DashboardLayout.orange : DashboardLayout.hint)
                                        }.font(.subheadline)
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right").foregroundStyle(DashboardLayout.hint)
                                    }.padding(16).background { DashboardGlass(layout: layout) }.contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityIdentifier("v1Recording-\(session.id)")
                            }
                            Text("Сервер хранит 10 последних записей этого пульта. Просматривать их можно и без связи с отопителем.")
                                .font(.footnote).foregroundStyle(DashboardLayout.hint)
                        } else if loading {
                            ProgressView("Загрузка записей").frame(maxWidth: .infinity)
                        }
                    }.frame(maxWidth: 560).padding(.horizontal, 14).padding(.bottom, 32)
                        .frame(maxWidth: .infinity)
                }.refreshable { await fetch() }
            }.foregroundStyle(.white).heaterPageBackground()
        }
        .preferredColorScheme(.dark)
        .sheet(item: $selected, onDismiss: { Task { await fetch() } }) { session in
            V1RecordingDetailView(device: device, id: session.id, demo: demo, sample: sample)
        }
        .task(id: scene) {
            guard scene == .active else { return }
            if demo {
                sample = Self.example()
                if let sample {
                    report = V1Recordings(availability: "demo", now: sample.session.updated, sessions: [sample.session])
                }
                return
            }
            while !Task.isCancelled {
                if selected == nil { await fetch() }
                guard device?.cloudDeviceID != nil else { return }
                for _ in 0..<5 {
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    if report?.active != nil || report?.availability == "busy" { break }
                }
            }
        }
    }

    private func setup(_ report: V1Recordings, _ layout: DashboardLayout) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Длительность").font(.headline)
            Picker("Длительность записи", selection: $seconds) {
                Text("1 мин").tag(60)
                Text("3 мин").tag(180)
                Text("5 мин").tag(300)
            }.pickerStyle(.segmented).disabled(starting)
            HStack {
                Text("Событие").font(.headline)
                Spacer()
                Picker("Событие", selection: $tag) {
                    ForEach(V1RecordingTag.allCases, id: \.self) { value in Text(value.title).tag(value) }
                }.labelsHidden().tint(DashboardLayout.orange).disabled(starting)
            }
            Text("Событие служит подписью. Запись не включает отопитель или насос. Пульт сам отправит принятые ответы на сервер.")
                .font(.subheadline).foregroundStyle(DashboardLayout.hint)
            if !demo, let reason = report.reason {
                Text(reason).font(.subheadline).foregroundStyle(DashboardLayout.orange)
            }
            Button {
                Task { await fetch(start: true) }
            } label: {
                Label(starting ? "Запрашиваем запись" : "Начать запись", systemImage: "record.circle")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 52)
                    .background(DashboardLayout.orange, in: RoundedRectangle(cornerRadius: 16))
            }.buttonStyle(.plain).disabled(!canStart).opacity(canStart ? 1 : 0.5)
                .accessibilityIdentifier("startV1Recording")
        }.padding(16).background { DashboardGlass(layout: layout) }
    }

    private func progress(_ item: V1Recording, _ now: Int, _ layout: DashboardLayout) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            let delayed = now - item.updated > 10000 || message != nil
            Label(delayed ? "Ждём связи с пультом" : item.title, systemImage: delayed ? "wifi.slash" : "waveform")
                .font(.headline).foregroundStyle(DashboardLayout.orange)
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                let timer = device.flatMap { store.recordingTimer(for: $0) }
                let same = timer?.current?.id == item.id
                let instant = ContinuousClock.now
                let left = same ? (timer?.remaining(at: instant) ?? item.seconds) : item.seconds
                VStack(spacing: 10) {
                    HStack {
                        Text(item.tag.title)
                        Spacer()
                        Text(same ? (timer?.timeText(at: instant) ?? item.remaining) : item.remaining)
                            .font(.title.bold().monospacedDigit())
                    }
                    ProgressView(value: Double(max(0, item.seconds - left)), total: Double(max(1, item.seconds)))
                        .tint(DashboardLayout.orange)
                }
            }
            Text("На сервере \(item.received) · Пропущено \(item.lost)")
            Text("После начала записи можно вернуться на главный экран. Там будет видно, сколько времени осталось. Пульт завершит запись по таймеру.")
                .font(.footnote).foregroundStyle(DashboardLayout.hint)
            Text("При потере интернета пульт держит до 1 024 ответов в памяти. До завершения передачи не перезагружайте пульт.")
                .font(.footnote).foregroundStyle(DashboardLayout.hint)
        }.padding(16).background { DashboardGlass(layout: layout) }
    }

    @MainActor private func fetch(start: Bool = false) async {
        guard !demo, !starting, !loading || start, !start || canStart else { return }
        guard let device, device.cloudDeviceID != nil else {
            message = "Для записи подключите пульт к серверу."
            return
        }
        let ticket = UUID()
        latest = ticket
        loading = true
        starting = start
        defer { if ticket == latest { loading = false; starting = false } }
        do {
            guard let (client, key) = try store.cloudClient(for: device) else { throw URLError(.cannotConnectToHost) }
            let next: V1Recordings
            if start {
                next = try await client.startRecording(deviceID: key, seconds: seconds, tag: tag)
            } else {
                next = try await client.recordings(deviceID: key)
            }
            guard ticket == latest, !Task.isCancelled else { return }
            store.showRecording(next, for: device)
            report = next
            message = nil
        } catch {
            guard ticket == latest, !Task.isCancelled else { return }
            message = start ? "Начало записи не подтверждено. Обновите список перед повтором."
                : "Сервер не вернул записи. Потяните вниз для повтора."
        }
    }

    private static func example() -> V1RecordingDetail? {
        let at = Int(Date().timeIntervalSince1970 * 1000) - 65000
        let json = #"{"session":{"id":1,"at":\#(at),"updated":\#(at + 60000),"seconds":60,"tag":"standby","elapsed":60000,"received":3,"lost":0,"state":"complete"},"rows":[[15,"3100068E0F"],[3015,"3100068E0F"],[6065,"3100068E0E"]]}"#
        return try? JSONDecoder().decode(V1RecordingDetail.self, from: Data(json.utf8))
    }
}

private struct V1RecordingDetailView: View {
    let device: SavedDevice?
    let id: Int
    let demo: Bool
    let sample: V1RecordingDetail?
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var detail: V1RecordingDetail?
    @State private var message: String?
    @State private var busy = false

    var body: some View {
        GeometryReader { proxy in
            let layout = DashboardLayout(size: proxy.size)
            VStack(spacing: 0) {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Назад к записям")
                    Text("Ответы V1").font(.title3.bold()).frame(maxWidth: .infinity)
                    Button { Task { await load() } } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Обновить ответы").disabled(busy || demo)
                }.padding(9).buttonStyle(.plain)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if let message { Text(message).foregroundStyle(DashboardLayout.orange) }
                        if let detail {
                            summary(detail, layout)
                            Text("Время от начала · Пять байтов ответа")
                                .font(.footnote.bold()).foregroundStyle(DashboardLayout.hint).padding(.top, 6)
                            ForEach(detail.rows.indices, id: \.self) { index in
                                let row = detail.rows[index]
                                HStack(spacing: 6) {
                                    Text(row.offset).foregroundStyle(DashboardLayout.hint)
                                    Spacer(minLength: 0)
                                    if row.isExtra {
                                        Image(systemName: "plus.circle").accessibilityLabel("Дополнительный ответ")
                                    }
                                    Text(row.bytes).textSelection(.enabled)
                                }.font(.system(.subheadline, design: .monospaced)).lineLimit(1)
                                    .minimumScaleFactor(0.7).padding(.vertical, 4)
                            }
                            if detail.rows.isEmpty {
                                Text("Нет сохранённых ответов").foregroundStyle(DashboardLayout.hint)
                            }
                        } else if busy {
                            ProgressView("Получаем ответы").frame(maxWidth: .infinity)
                        }
                    }.frame(maxWidth: 560).padding(.horizontal, 16).padding(.bottom, 36)
                        .frame(maxWidth: .infinity)
                }.refreshable { await load() }
            }.foregroundStyle(.white).heaterPageBackground()
        }
        .preferredColorScheme(.dark)
        .task(id: scene) {
            guard scene == .active else { return }
            if demo { detail = sample; return }
            while !Task.isCancelled {
                await load()
                guard detail?.session.active == true else { return }
                do { try await Task.sleep(for: .seconds(4)) } catch { return }
            }
        }
    }

    private func summary(_ detail: V1RecordingDetail, _ layout: DashboardLayout) -> some View {
        let session = detail.session
        return VStack(alignment: .leading, spacing: 10) {
            Text(demo ? "ДЕМО · Пример записи" : session.title).font(.headline)
            Text(session.date.formatted(date: .abbreviated, time: .standard) + " · \(session.seconds / 60) мин")
                .foregroundStyle(DashboardLayout.hint)
            Text("Сохранено \(session.received) · Пропущено \(session.lost)")
            if let extra = session.extraReceived {
                Label("Из них дополнительных ответов — \(extra)", systemImage: "plus.circle")
                    .font(.subheadline).foregroundStyle(DashboardLayout.hint)
            }
            if session.lost > 0 || session.state == "interrupted" {
                Text("Запись неполная. Показаны только ответы, полученные сервером.")
                    .foregroundStyle(DashboardLayout.orange).font(.subheadline)
            }
            Menu {
                ForEach(V1RecordingTag.allCases, id: \.self) { tag in
                    Button(tag.title) { Task { await load(tag) } }
                }
            } label: {
                Label(session.tag.title, systemImage: "tag").frame(minHeight: 38)
            }.disabled(busy || demo).foregroundStyle(DashboardLayout.orange)
            if !demo && !session.active && !detail.rows.isEmpty {
                ShareLink(item: V1CSV(value: detail), preview: SharePreview("Ответы V1.csv")) {
                    Label("Поделиться CSV", systemImage: "square.and.arrow.up").frame(minHeight: 44)
                }.foregroundStyle(DashboardLayout.orange)
                Text("В CSV входят только принятые ответы без отправленных команд.")
                    .font(.footnote).foregroundStyle(DashboardLayout.hint)
            }
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background { DashboardGlass(layout: layout) }
    }

    @MainActor private func load(_ tag: V1RecordingTag? = nil) async {
        guard !demo, !busy, let device else { return }
        busy = true
        defer { busy = false }
        do {
            guard let (client, key) = try store.cloudClient(for: device) else { throw URLError(.cannotConnectToHost) }
            let value = try await client.recording(deviceID: key, id: id, tag: tag)
            guard !Task.isCancelled, value.session.id == id else { return }
            detail = value
            message = nil
        } catch {
            if !Task.isCancelled {
                message = tag == nil ? "Не удалось обновить ответы." : "Изменение отметки не подтверждено."
            }
        }
    }
}
