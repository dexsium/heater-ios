import SwiftUI

struct AddHeaterView: View {
    @EnvironmentObject private var store: HeaterStore
    @Environment(\.dismiss) private var dismiss
    private var modules: [SavedDevice] { store.devices.filter { !$0.isSecond } }

    var body: some View {
        NavigationStack {
            HeaterList {
                Section {
                    if modules.isEmpty {
                        Text("Сначала подключите модуль ESP32 или восстановите устройства на этом iPhone.")
                    }
                    ForEach(modules) { device in
                        NavigationLink {
                            HeaterPairingPage(device: device, finish: { dismiss() })
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Label(device.name, systemImage: "cpu")
                                Text(device.moduleID.map { "ESP32 · \($0)" } ?? "Идентификатор модуля неизвестен")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("pairModule-\(device.id.uuidString)")
                    }
                } header: {
                    Text("Выберите модуль ESP32")
                } footer: {
                    if !modules.isEmpty {
                        Text("Подключите iPhone к домашней сети Wi‑Fi выбранного модуля. Модуль сам назначит следующему отопителю свободный номер.")
                    }
                }
            }
            .navigationTitle("Добавить отопитель")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Закрыть") { dismiss() } } }
        }
    }
}

private struct HeaterPairingPage: View {
    @EnvironmentObject private var store: HeaterStore
    @EnvironmentObject private var updates: FirmwareTracker
    @Environment(\.scenePhase) private var scene
    let device: SavedDevice
    let finish: () -> Void
    @State private var proposal: HeaterEnrollment?
    @State private var confirm = false
    @State private var message: String?
    @State private var progress: String?
    @State private var pairingTask: Task<Void, Never>?
    @State private var retry = 0
    @State private var paired = false

    private var canUseModule: Bool {
        !device.isSecond && scene == .active && !updates.pending(device.id) &&
            !updates.submittingCommand(device.id) && store.devices.contains { $0.sameAddress(as: device) }
    }

    var body: some View {
        HeaterList {
            Section("Модуль") {
                LabeledContent("Устройство", value: device.name)
                LabeledContent("ESP32", value: device.moduleID ?? "Нет данных")
                if let proposal {
                    LabeledContent("Уже привязано", value: "\(proposal.count) из \(proposal.capacity)")
                }
            }
            if let progress {
                Section {
                    ProgressView(progress)
                    if let pairingTask {
                        Button("Отменить ожидание") { pairingTask.cancel() }
                    }
                }
            } else if let proposal, !paired {
                Section("Отопитель №\(proposal.next) · V1") {
                    Text("Остановите все отопители на этом модуле, дождитесь окончания продувки и отключите климат-контроль. Включите режим привязки только на новом отопителе.")
                    Button("Добавить отопитель №\(proposal.next)") { confirm = true }
                        .disabled(!canUseModule || store.busy)
                        .accessibilityIdentifier("pairHeaterSlot\(proposal.next)")
                }
            }
            if let message {
                Section {
                    Text(message)
                    if paired {
                        Button("Готово", action: finish)
                    } else {
                        Button("Проверить ещё раз") { retry += 1 }
                            .disabled(progress != nil)
                    }
                }
            }
        }
        .navigationTitle("Привязка отопителя")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Привязать отопитель №\(proposal?.next ?? 0)?", isPresented: $confirm,
                            titleVisibility: .visible, presenting: proposal) { target in
            Button("Начать привязку") { begin(target) }
            Button("Отмена", role: .cancel) {}
        } message: { _ in
            Text("Проверьте, что в режиме привязки только новый отопитель. Существующие номера сохранятся.")
        }
        .task(id: retry) {
            guard !paired, pairingTask == nil else { return }
            proposal = nil
            message = nil
            progress = "Проверяем привязки"
            defer { progress = nil }
            do {
                let target = try await inspect()
                try Task.checkCancellation()
                proposal = target
            } catch {
                if !Task.isCancelled { message = RadioPairing.message(error) }
            }
        }
        .onDisappear { pairingTask?.cancel() }
        .onChange(of: scene) { _, phase in
            if phase != .active { confirm = false; pairingTask?.cancel() }
        }
    }

    // Only the local, identity-checked registry assigns the next slot.
    // Cloud discovery can restore a missing card but must never trigger pairing.
    @MainActor private func inspect() async throws -> HeaterEnrollment {
        guard canUseModule else { throw RadioExchange.Failure("busy") }
        guard let module = device.moduleID, ModuleWiFi.bonjourName(module) != nil else {
            throw RadioExchange.Failure("module_unknown")
        }
        let target = try await ModuleWiFi.resolve(api: store.api, host: device.host, expectedID: module)
        let first = try await store.api.status(host: target.host)
        try Task.checkCancellation()
        let next = try HeaterEnrollment(info: target.info, first: first)
        if device.cloudDeviceID == nil {
            guard next.count == 0, !store.hasChildren(device) else { throw RadioExchange.Failure("cloud") }
            return next
        }
        do {
            guard let (client, id) = try store.cloudClient(for: device),
                  try await client.existingDeviceID(moduleID: module) == id else {
                throw RadioExchange.Failure("different_module")
            }
            let primary = try await client.status(deviceID: id)
            try Task.checkCancellation()
            guard canUseModule else { throw RadioExchange.Failure("busy") }
            store.discoverChildren(primary.attachedIDs, on: device)
            guard primary.online, primary.commandPending == false else { throw RadioExchange.Failure("busy") }
            guard next.next <= 2 || primary.heaterIDs != nil else { throw RadioExchange.Failure("server_upgrade") }
            guard primary.attachedIDs.count == max(0, next.count - 1),
                  store.children(of: device).compactMap(\.cloudDeviceID) == primary.attachedIDs else {
                throw RadioExchange.Failure("sync")
            }
            for child in primary.attachedIDs {
                try Task.checkCancellation()
                let result = try await client.status(deviceID: child)
                guard result.commandPending == false, let status = try? result.onlineReading(),
                      status.version == "V1", status.fresh, status.state == "OFF",
                      status.climateControl?.enabled != true,
                      status.errorName == "NORMAL" || status.errorName == "STANDBY" else {
                    throw RadioExchange.Failure("first_off")
                }
            }
        } catch let failure as RadioExchange.Failure { throw failure }
        catch { throw RadioExchange.Failure("cloud") }
        return next
    }

    @MainActor private func begin(_ target: HeaterEnrollment) {
        guard proposal == target, canUseModule, !store.busy, pairingTask == nil else { return }
        store.busy = true
        progress = "Проверяем отопители"
        pairingTask = Task { @MainActor in
            defer { store.busy = false; pairingTask = nil; progress = nil; proposal = nil }
            do {
                guard try await inspect() == target else { throw RadioExchange.Failure("sync") }
                try Task.checkCancellation()
                let slot = target.next
                _ = try await RadioPairing.run(api: store.api, host: device.host, expectedID: device.moduleID,
                    version: "V1", slot: slot, allowed: { canUseModule && proposal == target }) { progress = $0 }
                try Task.checkCancellation()
                paired = true
                message = "Отопитель №\(slot) привязан."
                if slot > 1 {
                    progress = "Ждём подтверждения сервера"
                    message = "Привязка №\(slot) сохранена. Карточка появится после синхронизации с сервером. Повторять привязку не нужно."
                    for _ in 0..<6 {
                        guard !Task.isCancelled, canUseModule else { return }
                        if let (client, id) = try? store.cloudClient(for: device),
                           let current = try? await client.status(deviceID: id),
                           !Task.isCancelled, canUseModule, current.attachedIDs.count >= slot - 1 {
                            store.discoverChildren(current.attachedIDs, on: device)
                            if store.children(of: device).contains(where: { $0.heaterNumber == slot }) {
                                message = "Отопитель №\(slot) добавлен в «Мои устройства»."
                            }
                            return
                        }
                        try await Task.sleep(for: .seconds(2))
                    }
                }
            } catch {
                guard !paired else { return }
                message = Task.isCancelled ? "Ожидание отменено. Проверьте привязки перед новым поиском."
                    : RadioPairing.message(error)
            }
        }
    }
}
