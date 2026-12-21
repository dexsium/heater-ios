import SwiftUI

extension SavedDevice {
    // The suffix is reserved by the server. Even a broken saved association
    // must not turn a secondary card into a route to the primary LAN endpoint.
    var isSecond: Bool { parentCloudID != nil || cloudDeviceID?.hasSuffix("_h2") == true }
    var validTarget: Bool {
        guard isSecond else { return true }
        guard let parentCloudID, !parentCloudID.isEmpty, !parentCloudID.hasSuffix("_h2"),
              cloudBaseURL != nil else { return false }
        return cloudDeviceID == parentCloudID + "_h2"
    }

    func second(_ remoteID: String) -> SavedDevice? {
        guard !isSecond, let parent = cloudDeviceID, let cloudBaseURL,
              let moduleID, !parent.isEmpty, remoteID == parent + "_h2" else { return nil }
        return SavedDevice(name: "Отопитель №2", host: "", cloudDeviceID: remoteID,
                           cloudBaseURL: cloudBaseURL, moduleID: moduleID,
                           moduleName: moduleName, parentCloudID: parent)
    }

    func belongsTo(_ first: SavedDevice) -> Bool {
        isSecond && validTarget && !first.isSecond && parentCloudID == first.cloudDeviceID &&
            moduleID != nil && moduleID == first.moduleID && cloudBaseURL == first.cloudBaseURL
    }
}

extension CloudDeviceStatus {
    func belongs(to id: String) -> Bool {
        if id.hasSuffix("_h2") {
            guard slot == 2, let parentID, !parentID.isEmpty, !parentID.hasSuffix("_h2") else { return false }
            return id == parentID + "_h2" && secondDeviceID == nil
        }
        return (slot == nil || slot == 1) && parentID == nil &&
            (secondDeviceID == nil || secondDeviceID == id + "_h2")
    }
}

extension HeaterStore {
    func secondDevice(for first: SavedDevice) -> SavedDevice? {
        devices.first { $0.belongsTo(first) }
    }

    func discoverSecond(_ remoteID: String, on first: SavedDevice) {
        guard let child = first.second(remoteID),
              let index = devices.firstIndex(where: { $0.id == first.id && child.belongsTo($0) }),
              !devices.contains(where: { $0.cloudDeviceID == remoteID && $0.cloudBaseURL == child.cloudBaseURL }) else { return }
        devices.insert(child, at: index + 1)
    }

    func restoreCards(_ remote: [CloudDeviceSummary]) {
        let base = CloudDefaults.address
        for item in remote where item.slot != 2 && item.parentID == nil && !item.deviceID.hasSuffix("_h2") {
            guard item.slot == nil || item.slot == 1,
                  !devices.contains(where: { $0.cloudDeviceID == item.deviceID && $0.cloudBaseURL == base }) else { continue }
            let suffix = item.moduleID.map { String($0.suffix(4)) } ?? String(item.deviceID.prefix(4))
            devices.append(SavedDevice(name: "Отопитель \(suffix)", host: "192.168.4.1",
                cloudDeviceID: item.deviceID, cloudBaseURL: base, moduleID: item.moduleID))
        }
        // A restored list may have either order and both cards share a module.
        for item in remote where item.slot == 2 {
            guard let parent = item.parentID,
                  let first = devices.first(where: { $0.cloudDeviceID == parent && $0.cloudBaseURL == base }),
                  first.moduleID == item.moduleID else { continue }
            discoverSecond(item.deviceID, on: first)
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
        guard !store.busy, second.belongsTo(first), scene == .active, !Task.isCancelled else { return }
        store.busy = true
        defer { store.busy = false; progress = nil; job = nil }
        var lines: [String] = []
        result = nil
        for device in [first, second] {
            let outcome: DualPower.Outcome
            if let (client, id) = try? store.cloudClient(for: device) {
                progress = "Проверяем «\(device.name)»"
                outcome = await DualPower.perform(start: desired, id: id, allowed: {
                    scene == .active && !updates.pending(first.id) && !updates.submittingCommand(first.id) &&
                    store.devices.contains { $0.id == first.id && second.belongsTo($0) } &&
                    store.devices.contains { $0.id == second.id && $0.belongsTo(first) }
                }, read: {
                    try await client.status(deviceID: id)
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
