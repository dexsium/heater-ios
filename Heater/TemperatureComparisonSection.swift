import SwiftUI
import UIKit

/// Explicit, read-only comparison. Never feed an HTTP sample into cloud controls.
struct TemperatureComparisonSection: View {
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.scenePhase) private var scenePhase
    let device: SavedDevice
    @State private var runID: UUID?
    @State private var results: [V1TemperatureCheck] = []
    @State private var problem: String?
    private let count = 3

    var body: some View {
        Section("Сверка по домашнему Wi‑Fi") {
            if runID != nil {
                HStack {
                    ProgressView()
                    Text("Сверяем показания · \(results.count) из \(count)")
                }
                Button("Отменить") { clear() }
            } else {
                Button(results.isEmpty ? "Сверить с пультом" : "Сверить ещё раз") {
                    results = []
                    problem = nil
                    runID = UUID()
                }
                .accessibilityIdentifier("compareV1Temperature")
            }
            if let problem {
                Text(problem).foregroundStyle(.secondary)
            } else if results.isEmpty {
                Text("Подключите iPhone и пульт к одной сети Wi‑Fi. Приложение сравнит три пары показаний напрямую и через сервер.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                if results.count == count {
                    Text(summary).font(.subheadline.weight(.semibold))
                }
                ForEach(results.indices, id: \.self) { index in
                    let pair = results[index]
                    VStack(alignment: .leading, spacing: 5) {
                        Text(pair.time.formatted(date: .omitted, time: .standard))
                            .font(.caption).foregroundStyle(.secondary)
                        LabeledContent("По Wi‑Fi", value: pair.local?.text ?? "Нет данных")
                        LabeledContent("Сервер", value: pair.cloud?.text ?? "Нет данных")
                    }.monospacedDigit()
                }
                Text("После температуры указан возраст показания в секундах на момент сверки. Замеры не обновляются автоматически.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .task(id: runID) {
            guard let id = runID else { return }
            await compare(id)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active && runID != nil { clear() }
        }
        .onDisappear { clear() }
    }

    private var summary: String {
        let differences = results.compactMap(\.difference)
        guard differences.count == count else {
            return "Для сравнения нужны свежие данные V1 в одном режиме работы."
        }
        if differences.allSatisfy({ $0 == 0 }) { return "Показания совпали во всех трёх замерах." }
        if let delta = differences.first, differences.allSatisfy({ $0 == delta }) {
            let direction = delta > 0 ? "выше" : "ниже"
            return "На сервере температура \(direction) на \(abs(delta)) °C во всех трёх замерах."
        }
        return "Разница менялась. Сравните возраст показаний."
    }

    private func clear() {
        runID = nil
        problem = nil
        results = []
    }

    @MainActor private func compare(_ id: UUID) async {
        defer { if runID == id { runID = nil } }
        guard let module = device.moduleID,
              let (client, cloudID) = try? store.cloudClient(for: device) else {
            problem = "Не удалось открыть подключение к серверу."
            return
        }
        do {
            let linked = try await client.existingDeviceID(moduleID: module)
            guard !Task.isCancelled, runID == id else { return }
            guard linked == cloudID else {
                problem = "Сервер не подтвердил привязку этого пульта. Сверка отменена."
                return
            }
        } catch {
            if !Task.isCancelled && runID == id { problem = "Не удалось проверить пульт на сервере." }
            return
        }
        let api = store.api
        let target = try? await ModuleWiFi.resolve(api: api, host: device.host, expectedID: module)
        guard !Task.isCancelled, runID == id else { return }
        guard let target, target.info.wifiMode == "STA" else {
            problem = "Пульт не найден в домашней сети. Проверьте Wi‑Fi и доступ к локальной сети."
            return
        }
        for index in 0..<count {
            // Span more than one 3 s firmware reporting interval.
            if index > 0 {
                do { try await Task.sleep(for: .milliseconds(3500)) } catch { return }
            }
            guard !Task.isCancelled, runID == id else { return }
            async let direct = try? api.status(host: target.host)
            async let remote = try? client.status(deviceID: cloudID).onlineReading()
            let (local, cloud) = await (direct, remote)
            guard !Task.isCancelled, runID == id else { return }
            results.append(V1TemperatureCheck(local: local, cloud: cloud))
        }
    }
}

/// Read-only mobile diagnostics. Never query a LAN address or send a heater command.
struct InternetTemperatureSection: View {
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.scenePhase) private var phase
    let device: SavedDevice
    @State private var run: UUID?
    @State private var samples: [RemoteRoomSample] = []
    @State private var minimum: String?
    @State private var issue: String?
    @State private var copied = false

    var body: some View {
        Section("Температура через интернет") {
            if run == nil {
                Button {
                    samples = []
                    minimum = nil
                    issue = nil
                    copied = false
                    run = UUID()
                } label: {
                    Label(samples.isEmpty ? "Проверить через интернет" : "Проверить ещё раз",
                          systemImage: "antenna.radiowaves.left.and.right")
                }.accessibilityIdentifier("checkRoomOverInternet")
            } else {
                HStack {
                    ProgressView()
                    Text("Получено \(samples.count) из 3").monospacedDigit()
                    Spacer()
                    Button("Отменить") { run = nil }.buttonStyle(.borderless)
                }
            }
            if let issue { Text(issue).foregroundStyle(.secondary).font(.footnote) }
            if let minimum {
                LabeledContent("Минимум за сутки", value: minimum).monospacedDigit()
            }
            ForEach(samples.indices, id: \.self) { index in
                let row = samples[index]
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(row.timestamp) · \(row.mode)").font(.subheadline.weight(.semibold))
                    LabeledContent("Сервер", value: row.serverText)
                    LabeledContent("На карточке", value: row.dashboard)
                    Text(row.details).font(.caption).foregroundStyle(.secondary)
                }.monospacedDigit()
            }
            if run == nil, !samples.isEmpty {
                Button {
                    let lines = ["Температура V1", minimum.map { "Минимум за сутки " + $0 }].compactMap { $0 }
                    UIPasteboard.general.string = (lines + samples.map(\.report)).joined(separator: "\n")
                    copied = true
                } label: {
                    Label(copied ? "Скопировано" : "Скопировать замеры",
                          systemImage: copied ? "checkmark" : "doc.on.doc")
                }
            }
            Text(samples.isEmpty
                 ? "Получим три ответа сервера. Подключаться к Wi‑Fi пульта не нужно."
                 : "Сравниваем ответ сервера и текст карточки для одного замера. Показания штатного брелока через интернет недоступны.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .task(id: run) {
            guard let id = run else { return }
            await measure(id)
        }
        .onChange(of: phase) { _, phase in if phase != .active { run = nil } }
        .onDisappear { run = nil }
    }

    @MainActor private func measure(_ id: UUID) async {
        defer { if run == id { run = nil } }
        guard let (client, cloudID) = try? store.cloudClient(for: device) else {
            issue = "Не удалось подключиться к серверу. Проверьте привязку."
            return
        }
        func current() -> Bool {
            !Task.isCancelled && run == id &&
                store.devices.contains { $0.id == device.id && $0.cloudDeviceID == cloudID }
        }
        async let history = try? client.activity(deviceID: cloudID)
        for index in 0..<3 {
            if index > 0 {
                do { try await Task.sleep(for: .milliseconds(3500)) } catch { return }
            }
            guard current() else { return }
            let reply = try? await client.status(deviceID: cloudID)
            guard current() else { return }
            if let reply {
                samples.append(RemoteRoomSample(reply))
            } else {
                issue = "Не все ответы получены. Проверьте доступ к серверу."
            }
        }
        let data = await history
        guard current() else { return }
        if let lowest = data?.points.compactMap({ point -> (Int, Int)? in
            guard let value = point.ambient, let degrees = Int8(exactly: value) else { return nil }
            return (Int(degrees), point.at)
        }).min(by: { $0.0 < $1.0 }) {
            let time = Date(timeIntervalSince1970: Double(lowest.1)).formatted(date: .omitted, time: .shortened)
            minimum = "\(lowest.0) °C · \(time)"
        } else {
            minimum = "Нет данных"
        }
    }
}
