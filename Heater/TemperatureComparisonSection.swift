import SwiftUI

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
        Section("Сверка температуры в помещении") {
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
