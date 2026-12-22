import SwiftUI

struct HeaterEnrollment: Equatable {
    let count, capacity: Int
    var next: Int { count + 1 }

    init(info: ModuleInfo, first: HeaterStatus) throws {
        guard info.heaterRegistryValid != false else { throw RadioExchange.Failure("registry") }
        guard info.radioApi == 1, let radio = first.radio, radio.chip == "ready" else {
            throw RadioExchange.Failure("module_unknown")
        }
        guard !radio.searching else { throw RadioExchange.Failure("busy") }
        if radio.paired {
            guard first.version == "V1" else { throw RadioExchange.Failure("protected") }
            guard (info.firmwareBuild ?? 0) >= 44, info.dualV1 == true,
                  info.secondPaired != nil else { throw RadioExchange.Failure("dual_required") }
        } else if info.dualV1 == true || info.secondPaired == true {
            throw RadioExchange.Failure("protected")
        }
        if (info.firmwareBuild ?? 0) >= 48 {
            guard info.heaterRegistryValid == true, let count = info.heaterCount, let limit = info.heaterCapacity,
                  (1...HeaterRoute.maxSlot).contains(limit), (0...limit).contains(count),
                  radio.paired == (count > 0), info.secondPaired == (count >= 2) else {
                throw RadioExchange.Failure("module_unknown")
            }
            guard count < limit else { throw RadioExchange.Failure("capacity") }
            self.count = count
            capacity = limit
        } else {
            guard info.secondPaired != true else { throw RadioExchange.Failure("upgrade") }
            count = radio.paired ? 1 : 0
            capacity = (info.firmwareBuild ?? 0) >= 44 ? 2 : 1
        }
        if count > 0 {
            guard info.cloudConnected == true else { throw RadioExchange.Failure("cloud") }
            guard first.fresh, first.state == "OFF", first.climateControl?.enabled != true,
                  first.errorName == nil || first.errorName == "NORMAL" || first.errorName == "STANDBY"
            else { throw RadioExchange.Failure("first_off") }
        }
    }
}

enum RadioPairing {
    static func message(_ error: Error) -> String {
        if let failure = error as? RadioExchange.Failure { return failure.localizedDescription }
        if case ModuleWiFi.Failure.mismatch = error { return RadioExchange.explain("different_module") }
        return RadioExchange.explain("unreachable")
    }

    @MainActor static func run(api: any HeaterAPI, host: String, expectedID: String?, version: String,
                               slot: Int? = nil, allowed: () -> Bool = { true },
                               progress: (String) -> Void) async throws -> (host: String, version: String) {
        let target = try await ModuleWiFi.resolve(api: api, host: host, expectedID: expectedID)
        try Task.checkCancellation()
        let address = target.host
        let number = slot ?? 1
        let additional = number > 1
        if let slot {
            guard let expectedID, expectedID == target.info.moduleID, version == "V1",
                  (1...HeaterRoute.maxSlot).contains(slot), allowed() else { throw RadioExchange.Failure("invalid") }
            let first = try await api.status(host: address)
            let current = try HeaterEnrollment(info: target.info, first: first)
            guard current.next == slot else { throw RadioExchange.Failure("sync") }
            try Task.checkCancellation()
        }
        if !additional, target.info.dualV1 == true || target.info.secondPaired == true ||
            target.info.heaterRegistryValid == false || (target.info.heaterCount ?? 0) > 0 {
            throw RadioExchange.Failure("protected")
        }
        if target.info.radioApi == nil {
            guard version == "V1" || version == "V2" else { throw RadioExchange.Failure("legacy") }
            if let previous = try? await api.status(host: address), previous.fresh && previous.state != "OFF" {
                throw RadioExchange.Failure("running")
            }
            try Task.checkCancellation()
            progress("Поиск \(version) на старой прошивке. Отмена прервёт только ожидание.")
            guard let data = try? await api.request(host: address, path: "/api/pair/auto",
                    query: [URLQueryItem(name: "version", value: version)], timeout: 75) else {
                throw RadioExchange.Failure("interrupted")
            }
            guard String(decoding: data, as: UTF8.self).hasPrefix("\(version) Paired") else {
                throw RadioExchange.Failure("no_signal")
            }
            for _ in 0..<7 {
                try Task.checkCancellation()
                if let sample = try? await api.status(host: address), sample.fresh, sample.version == version {
                    try Task.checkCancellation()
                    return (address, version)
                }
                try await Task.sleep(for: .seconds(3))
            }
            throw RadioExchange.Failure("verify")
        }

        guard target.info.radioApi == 1, let id = target.info.moduleID, ModuleWiFi.bonjourName(id) != nil else {
            throw RadioExchange.Failure("invalid")
        }
        let attempt = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let path = "/api/v1/radio/pair"
        progress("Проверяем CC1101")
        do {
            let ticket = additional ? ["attempt": attempt, "slot": String(number)] : ["attempt": attempt]
            guard allowed() else { throw RadioExchange.Failure("sync") }
            let confirmed = try await RadioExchange.perform(version: version, slot: number, start: {
                var fields = ticket
                fields["module"] = id
                fields["version"] = version
                return try await api.radioPost(host: address, path: additional ? path + "-second" : path, fields: fields)
            }, poll: {
                let query = ticket.map { URLQueryItem(name: $0.key, value: $0.value) }
                return try await api.request(host: address, path: path, query: query, timeout: 4)
            }, reading: {
                try await api.status(host: address)
            }, progress: progress)
            if additional {
                guard let info = try? await api.probe(host: address), info.moduleID == id,
                      info.dualV1 == true, info.secondPaired == true,
                      info.heaterRegistryValid != false,
                      (info.firmwareBuild ?? 0) >= 48 ? info.heaterCount == number : number == 2
                else { throw RadioExchange.Failure("second_verify") }
            }
            try Task.checkCancellation()
            return (address, confirmed)
        } catch {
            if Task.isCancelled {
                // An independent task can send the cancellation even when the view has disappeared.
                Task {
                    let ticket = additional ? ["attempt": attempt, "slot": String(number)] : ["attempt": attempt]
                    _ = try? await api.radioPost(host: address, path: "/api/v1/radio/cancel", fields: ticket)
                }
                throw CancellationError()
            }
            throw error
        }
    }
}

struct RadioProtocolPicker: View {
    @Binding var version: String
    var body: some View {
        Picker("Протокол", selection: $version) {
            Text("Авто").tag("AUTO")
            Text("V2").tag("V2")
            Text("V1").tag("V1")
        }.pickerStyle(.segmented)
        Text(instructions).font(.footnote).foregroundStyle(.secondary)
    }
    private var instructions: String {
        switch version {
        case "V1": return "Сначала включите привязку на панели отопителя, затем запустите её в приложении. V1 сразу передаёт код и может заменить штатный пульт."
        case "V2": return "Пульт дождётся сигнала привязки V2 и проверит ответ отопителя."
        default: return "Пульт слушает V2 и V1 до минуты. Для V2 проверит ответ автоматически. Если распознает V1, предложит выбрать его вручную."
        }
    }
}

struct RadioReadings: View {
    let status: HeaterStatus?
    var isLocal = false
    var device: SavedDevice? = nil
    private var data: RadioDiagnostics? { status?.radio }
    var body: some View {
        Section("Радиосвязь с отопителем") {
            if isLocal { Text("Диагностика по локальной сети").font(.footnote) }
            LabeledContent("CC1101", value: data?.label ?? "Нет данных")
            if let data {
                if let revision = data.revision, data.chip == "ready" {
                    LabeledContent("Ревизия чипа", value: String(format: "0x%02X", Int(revision)))
                }
                LabeledContent("Привязка", value: data.searching ? "Идёт поиск" : data.paired ? "Сохранена" : "Нет")
                if data.chip == "ready" {
                    Text("Ответ по SPI подтверждает связь с чипом. Приём по антенне проверяется по ответу отопителя.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if ["timeout", "identity", "config"].contains(data.chip) {
                    Text(RadioExchange.explain(data.chip)).font(.footnote).foregroundStyle(.orange)
                }
            } else if status != nil {
                Text("Для диагностики требуется прошивка 1.7.0 (20) или новее и поддержка на сервере либо связь по локальной сети.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            LabeledContent("Сигнал отопителя", value: status?.radioSignal.map(RadioDiagnostics.strength) ?? "Нет данных")
            LabeledContent("Протокол", value: status?.fresh == true ? status?.version ?? "Нет данных" : "Нет подтверждения")
        }
        if let data {
            Section("Сеть пульта с момента включения") {
                LabeledContent("Сигнал Wi‑Fi", value: data.wifiSignal.map { "\($0) дБм" } ?? "Нет данных")
                if let value = data.drops { LabeledContent("Обрывы Wi‑Fi", value: String(value)) }
                if let value = data.recoveries { LabeledContent("Восстановления Wi‑Fi", value: String(value)) }
                if let value = data.repairs { LabeledContent("Принудительные переподключения к Wi‑Fi", value: String(value)) }
                if let value = data.restarts { LabeledContent("Перезапуски службы связи", value: String(value)) }
                if let code = data.reason, code > 0 { LabeledContent("Код обрыва Wi‑Fi", value: String(code)) }
            }
        }
        if let device, device.validTarget, let server = device.cloudBaseURL, let id = device.cloudDeviceID {
            ServerConnectionSection(device: device)
                .id([device.id.uuidString, server, id])
        }
    }
}

private struct ServerConnectionSection: View {
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.scenePhase) private var scene
    let device: SavedDevice
    @State private var report: LinkDiagnostics?
    @State private var failed = false

    var body: some View {
        Section {
            if let report, let counters = report.counters {
                LabeledContent("Переподключения к серверу", value: String(counters.reconnects))
                    .accessibilityIdentifier("serverReconnects")
                LabeledContent("Неудачные попытки подключения", value: String(counters.dialFailures))
                LabeledContent("Пропущенные ответы роутера", value: String(counters.gatewayMissed))
                if let event = report.lastReconnect {
                    LabeledContent("Причина последнего разрыва", value: event.cause)
                    LabeledContent("Время восстановления", value: event.duration)
                }
                if let sample = report.latest {
                    LabeledContent("Последний отчёт") {
                        Text(sample.date, format: .dateTime.day().month().hour().minute().second())
                    }
                }
                if report.stale {
                    Label("Показаны последние сохранённые данные.", systemImage: "clock")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } else if let build = report?.latest?.build, build < 46 {
                Text("Для подробной диагностики связи нужна прошивка 46 или новее.")
                    .foregroundStyle(.secondary)
            } else if failed || report != nil {
                Text("Нет данных о подключении пульта к серверу.").foregroundStyle(.secondary)
            } else {
                ProgressView("Получаем данные о связи")
            }
        } header: {
            Text("Связь с сервером с момента включения")
                .task(id: scene) { await observe() }
        } footer: {
            if report?.counters != nil {
                Text("Соединение с сервером (WebSocket) может восстановиться без обрыва Wi‑Fi и перезапуска службы связи.")
            }
        }
    }

    @MainActor private func observe() async {
        guard scene == .active else { return }
        report = nil
        failed = false
        while !Task.isCancelled {
            do {
                guard let (client, id) = try store.cloudClient(for: device) else {
                    failed = true
                    return
                }
                let result = try await client.linkDiagnostics(deviceID: id)
                guard !Task.isCancelled else { return }
                report = result
                failed = false
                if let build = result.latest?.build, build < 46 { return }
            } catch {
                guard !Task.isCancelled else { return }
                report = nil
                failed = true
                if case CloudClient.Failure.notFound = error { return }
            }
            do { try await Task.sleep(for: .seconds(failed ? 30 : 10)) }
            catch { return }
        }
    }
}

// Observe the same cloud status as the dashboard. While an older relay omits radio,
// obtain the extra read-only data only from the matching module on the same LAN.
struct DeviceRadioReadings: View {
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.scenePhase) private var scenePhase
    let deviceID: UUID
    @State private var local: HeaterStatus?

    @MainActor static func localFallback(for device: SavedDevice, store: HeaterStore) async -> HeaterStatus? {
        guard !device.isSecond, device.cloudDeviceID != nil, let id = device.moduleID,
              let target = try? await ModuleWiFi.resolve(api: store.api, host: device.host, expectedID: id),
              target.info.radioApi == 1, !Task.isCancelled else { return nil }
        return try? await store.readStatus(host: target.host)
    }

    var body: some View {
        RadioReadings(status: store.status?.radio != nil ? store.status : local ?? store.status,
                      isLocal: local != nil && store.status?.radio == nil,
                      device: store.devices.first { $0.id == deviceID })
        .task(id: scenePhase) {
            guard scenePhase == .active else { local = nil; return }
            while !Task.isCancelled {
                guard let device = store.devices.first(where: { $0.id == deviceID }) else { return }
                await store.refresh(device)
                var delay = 3
                if store.status?.radio == nil && device.cloudDeviceID != nil, device.moduleID != nil {
                    local = await Self.localFallback(for: device, store: store)
                    if local == nil { delay = 10 }
                } else { local = nil }
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }
}
