import SwiftUI

extension SavedDevice {
    // Includes all additional heaters. Treat damaged child records as cloud-only
    // even when one side of the saved association is missing.
    var isSecond: Bool { parentCloudID != nil || cloudDeviceID.map(HeaterRoute.hasSlotSuffix) == true }

    var heaterNumber: Int? {
        guard isSecond else { return 1 }
        guard let parentCloudID, let cloudDeviceID else { return nil }
        return HeaterRoute.childSlot(cloudDeviceID, parent: parentCloudID)
    }

    var validTarget: Bool {
        !isSecond || (heaterNumber != nil && cloudBaseURL != nil && moduleID?.isEmpty == false)
    }

    func child(_ remoteID: String) -> SavedDevice? {
        guard !isSecond, let parent = cloudDeviceID, let cloudBaseURL,
              let moduleID, !moduleID.isEmpty,
              let number = HeaterRoute.childSlot(remoteID, parent: parent) else { return nil }
        return SavedDevice(name: "Отопитель №\(number)", host: "", cloudDeviceID: remoteID,
                           cloudBaseURL: cloudBaseURL, moduleID: moduleID,
                           moduleName: moduleName, parentCloudID: parent)
    }

    func second(_ remoteID: String) -> SavedDevice? {
        guard let card = child(remoteID), card.heaterNumber == 2 else { return nil }
        return card
    }

    func belongsTo(_ first: SavedDevice) -> Bool {
        isSecond && validTarget && !first.isSecond && parentCloudID == first.cloudDeviceID &&
            moduleID == first.moduleID && cloudBaseURL == first.cloudBaseURL
    }

    func sameAddress(as other: SavedDevice) -> Bool {
        id == other.id && moduleID == other.moduleID && host == other.host &&
        cloudDeviceID == other.cloudDeviceID && cloudBaseURL == other.cloudBaseURL &&
        parentCloudID == other.parentCloudID
    }
}

extension CloudDeviceStatus {
    var attachedIDs: [String] {
        heaterIDs ?? secondDeviceID.map { [$0] } ?? []
    }

    func belongs(to id: String) -> Bool {
        if HeaterRoute.hasSlotSuffix(id) {
            guard let slot, let parentID, secondDeviceID == nil, attachedIDs.isEmpty else { return false }
            return HeaterRoute.childSlot(id, parent: parentID) == slot
        }
        guard !id.isEmpty, (slot == nil || slot == 1), parentID == nil,
              attachedIDs.count < HeaterRoute.maxSlot,
              secondDeviceID == nil || secondDeviceID == attachedIDs.first else { return false }
        return attachedIDs.enumerated().allSatisfy { index, child in
            HeaterRoute.childSlot(child, parent: id) == index + 2
        }
    }
}

extension HeaterStore {
    func children(of first: SavedDevice) -> [SavedDevice] {
        devices.filter { $0.belongsTo(first) }.sorted { ($0.heaterNumber ?? 0) < ($1.heaterNumber ?? 0) }
    }

    // Also guard maintenance when a child is temporarily missing from a partial restore.
    func hasChildren(_ first: SavedDevice) -> Bool {
        guard !first.isSecond else { return false }
        return devices.contains { card in
            card.isSecond && ((first.moduleID != nil && first.moduleID == card.moduleID) ||
                (first.cloudDeviceID != nil && first.cloudDeviceID == card.parentCloudID &&
                 first.cloudBaseURL == card.cloudBaseURL))
        }
    }

    func secondDevice(for first: SavedDevice) -> SavedDevice? {
        devices.first { $0.heaterNumber == 2 && $0.belongsTo(first) }
    }

    func discoverSecond(_ remoteID: String, on first: SavedDevice) {
        guard first.second(remoteID) != nil else { return }
        discoverChildren([remoteID], on: first)
    }

    func discoverChildren(_ ids: [String], on first: SavedDevice) {
        guard let parent = devices.firstIndex(where: { $0.sameAddress(as: first) }) else { return }
        for remoteID in ids {
            guard let child = first.child(remoteID), let slot = child.heaterNumber,
                  !devices.contains(where: { $0.cloudDeviceID == remoteID && $0.cloudBaseURL == child.cloudBaseURL }) else { continue }
            let preceding = children(of: first).filter { ($0.heaterNumber ?? 0) < slot }.count
            devices.insert(child, at: min(parent + 1 + preceding, devices.count))
        }
    }

    // Upgrading a LAN-only card must preserve its UUID, custom name, address
    // and history. A different cloud registration cannot take over that card.
    @discardableResult
    func saveConnectedModule(_ card: SavedDevice) -> Bool {
        guard !card.isSecond, let id = card.cloudDeviceID, !id.isEmpty, id.utf8.count <= 128,
              let base = card.cloudBaseURL else { return false }
        if let existing = devices.first(where: { $0.cloudDeviceID == id && $0.cloudBaseURL == base }) {
            return !existing.isSecond && existing.moduleID == card.moduleID
        }
        if let module = card.moduleID, !module.isEmpty,
           let index = devices.firstIndex(where: { !$0.isSecond && $0.moduleID == module }) {
            guard devices[index].cloudDeviceID == nil, !hasChildren(devices[index]) else { return false }
            var upgraded = devices[index]
            upgraded.cloudDeviceID = id
            upgraded.cloudBaseURL = base
            devices[index] = upgraded
        } else {
            devices.append(card)
        }
        return true
    }

    func restoreCards(_ remote: [CloudDeviceSummary]) {
        let base = CloudDefaults.address
        for item in remote where item.parentID == nil && !HeaterRoute.hasSlotSuffix(item.deviceID) {
            guard item.slot == nil || item.slot == 1, !item.deviceID.isEmpty,
                  !devices.contains(where: { $0.cloudDeviceID == item.deviceID && $0.cloudBaseURL == base }) else { continue }
            let suffix = item.moduleID.map { String($0.suffix(4)) } ?? String(item.deviceID.prefix(4))
            saveConnectedModule(SavedDevice(name: "Отопитель \(suffix)", host: "192.168.4.1",
                cloudDeviceID: item.deviceID, cloudBaseURL: base, moduleID: item.moduleID))
        }
        // Restore in any server order without renumbering a gap or changing local names.
        for item in remote {
            guard let parent = item.parentID, let slot = item.slot,
                  HeaterRoute.childSlot(item.deviceID, parent: parent) == slot,
                  let first = devices.first(where: { $0.cloudDeviceID == parent && $0.cloudBaseURL == base }),
                  first.moduleID == item.moduleID else { continue }
            discoverChildren([item.deviceID], on: first)
        }
    }
}

enum DualPower {
    enum Outcome: Equatable {
        case already, confirmed(String), unavailable, rejected, unconfirmed, skipped
        var message: String {
            switch self {
            case .already: return "уже в нужном состоянии"
            case .confirmed(let state): return state
            case .unavailable: return "нет свежего подтверждения, команда не отправлена"
            case .rejected: return "команда отклонена"
            case .unconfirmed: return "нет подтверждения, проверьте состояние"
            case .skipped: return "команда не отправлена"
            }
        }
    }

    // One write at most per heater. A lost response is followed by reads
    // from that same logical device only. Never replay a power request.
    @MainActor static func perform(
        start: Bool, id: String, allowed: () -> Bool,
        read: () async throws -> CloudDeviceStatus,
        write: () async throws -> String,
        pause: () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }
    ) async -> Outcome {
        guard allowed(), !Task.isCancelled else { return .skipped }
        guard let snapshot = try? await read(), snapshot.belongs(to: id),
              snapshot.commandPending == false,
              let old = try? snapshot.onlineReading(), old.version == "V1",
              old.radioSeq != nil, old.stablePower, (old.radioAgeMs ?? .max) < 10_000 else { return .unavailable }
        if (old.state == "RUNNING") == start { return .already }
        guard allowed(), !Task.isCancelled else { return .skipped }
        if let result = try? await write(), result == "reject" { return .rejected }
        let deadline = ContinuousClock.now.advanced(by: .seconds(17))
        for _ in 0..<15 {
            do { try await pause() } catch { break }
            guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
            guard let fresh = try? await read(), fresh.belongs(to: id),
                  let next = try? fresh.onlineReading(),
                  next.confirms("power", from: old, desiredMode: nil) else { continue }
            return .confirmed(next.russianState)
        }
        return .unconfirmed
    }
}

struct DualPowerControls: View {
    let first: SavedDevice
    let second: SavedDevice
    @EnvironmentObject private var store: HeaterStore
    @EnvironmentObject private var updates: FirmwareTracker
    @Environment(\.scenePhase) private var scene
    @State private var confirm = false
    @State private var start = false
    @State private var progress: String?
    @State private var result: String?
    @State private var job: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Управление двумя отопителями", systemImage: "square.stack.3d.up")
                .font(.headline)
            HStack(spacing: 12) {
                action(true)
                action(false)
            }
            .disabled(store.busy || updates.pending(first.id) || updates.submittingCommand(first.id))
            if let progress { ProgressView(progress).font(.footnote) }
            if let result {
                Text(result).font(.footnote).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("groupPowerResult")
            }
        }.padding().frame(maxWidth: .infinity, alignment: .leading)
            .background { HeaterCardSurface() }
            .confirmationDialog(start ? "Запустить оба отопителя?" : "Остановить оба отопителя?",
                                isPresented: $confirm, titleVisibility: .visible) {
                Button(start ? "Запустить оба" : "Остановить оба", role: .destructive) {
                    let desired = start
                    job = Task { await send(desired) }
                }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Сначала «\(first.name)», затем «\(second.name)». Для каждого проверим ответ отдельно. Команда может выполниться только для одного отопителя. Настройки автозапуска сохраняются.")
            }
            .onDisappear { job?.cancel() }
            .onChange(of: scene) { _, value in if value != .active { job?.cancel() } }
    }

    private func action(_ on: Bool) -> some View {
        Button {
            start = on
            confirm = true
        } label: {
            Text(on ? "Запустить оба" : "Остановить оба")
                .font(.subheadline.weight(.semibold)).multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle(.white)
                .background(on ? Color.blue : Color.red.opacity(0.82), in: RoundedRectangle(cornerRadius: 14))
        }.buttonStyle(.plain)
    }

    @MainActor private func send(_ desired: Bool) async {
        guard !store.busy, second.heaterNumber == 2, second.belongsTo(first), scene == .active,
              !Task.isCancelled, store.children(of: first).count == 1 else { return }
        store.busy = true
        defer { store.busy = false; progress = nil; job = nil }
        var lines: [String] = []
        result = nil
        guard let (server, parent) = try? store.cloudClient(for: first),
              let child = second.cloudDeviceID,
              let verified = try? await server.status(deviceID: parent),
              verified.attachedIDs == [child] else {
            result = "Не удалось подтвердить состав группы. Откройте нужную карточку отдельно."
            return
        }
        for device in [first, second] {
            let outcome: DualPower.Outcome
            if let (client, id) = try? store.cloudClient(for: device) {
                progress = "Проверяем «\(device.name)»"
                outcome = await DualPower.perform(start: desired, id: id, allowed: {
                    scene == .active && !updates.pending(first.id) && !updates.submittingCommand(first.id) &&
                    store.devices.contains { $0.sameAddress(as: first) } &&
                    store.children(of: first).count == 1 &&
                    store.devices.contains { $0.sameAddress(as: second) }
                }, read: {
                    let current = try await client.status(deviceID: id)
                    if id == parent && current.attachedIDs != [child] { throw DeviceConnectionIssue.enrollment }
                    return current
                }, write: {
                    progress = "Ждём ответ «\(device.name)»"
                    let response = try await client.requestPower(deviceID: id, commandID: UUID(), desiredOn: desired)
                    return response.result
                })
            } else { outcome = .skipped }
            lines.append("\(device.name) — \(outcome.message)")
            result = lines.joined(separator: "\n")
        }
    }
}
