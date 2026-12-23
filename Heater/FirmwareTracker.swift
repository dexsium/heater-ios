import SwiftUI
import Combine

// The relay reports bytes only during transfer. During restart there are two
// milestones: the target image first reports in, then the relay confirms boot.
// Elapsed time gives a labelled estimate between them, never a success signal.
struct FirmwareRestart: Codable, Equatable {
    let began: Date
    var online: Date? = nil

    func seconds(at time: Date) -> Int {
        Int(min(359999, max(0, time.timeIntervalSince(began))))
    }

    func estimate(at time: Date) -> Int {
        if let online {
            let t = max(0, time.timeIntervalSince(online))
            // The ESP32 requires at least 12 continuous seconds online.
            return 60 + Int(39 * t / (t + 3))
        }
        let t = max(0, time.timeIntervalSince(began))
        return 1 + Int(59 * t / (t + 6))
    }
}

struct FirmwareWatch: Codable {
    let attempt: String
    let target: FirmwareInfo.Release
    let started: Date
    var accepted: Bool
    var restart: FirmwareRestart? = nil
}

struct FirmwareNotice: Codable, Identifiable {
    let deviceID: UUID
    let attempt: String
    let target: FirmwareInfo.Release
    let failure: String?
    var id: String { deviceID.uuidString + attempt }
}

// Only small non-secret identifiers and release metadata live on the phone.
// The server and ESP32 continue the transfer without this process.
@MainActor final class FirmwareTracker: ObservableObject {
    private struct Journal: Codable {
        var watches: [UUID: FirmwareWatch] = [:]
        var notices: [FirmwareNotice] = []
        var seen: [UUID: String] = [:]
    }

    private let defaults: UserDefaults
    private let key = "firmware-journal-v1"
    @Published private var journal: Journal
    @Published private(set) var states: [UUID: FirmwareInfo] = [:]
    @Published private(set) var errors: [UUID: String] = [:]
    @Published private(set) var submitting: Set<UUID> = []
    @Published private(set) var savingAutoUpdate: [UUID: Bool] = [:]
    @Published private(set) var autoUpdateErrors: [UUID: String] = [:]
    @Published var resumedID: UUID?
    private var firstRead = Set<UUID>()
    private var reads = Set<UUID>()
    private var lastSubmission: [UUID: String] = [:]
    private var checked: [UUID: Date] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let data = defaults.data(forKey: "firmware-journal-v1") ?? Data()
        journal = (try? JSONDecoder().decode(Journal.self, from: data)) ?? Journal()
    }

    var notice: FirmwareNotice? { journal.notices.first }
    func pending(_ id: UUID) -> Bool { journal.watches[id] != nil || states[id]?.installing == true }
    func restart(_ id: UUID) -> FirmwareRestart? { journal.watches[id]?.restart }
    func submittingCommand(_ id: UUID) -> Bool { submitting.contains(id) }

    private func save() {
        if let data = try? JSONEncoder().encode(journal) { defaults.set(data, forKey: key) }
    }

    func acknowledge(_ notice: FirmwareNotice) {
        journal.seen[notice.deviceID] = notice.attempt
        journal.notices.removeAll { $0.id == notice.id }
        save()
    }

    private func finish(_ id: UUID, attempt: String, target: FirmwareInfo.Release, failure: String?) {
        journal.watches.removeValue(forKey: id)
        let notice = FirmwareNotice(deviceID: id, attempt: attempt, target: target, failure: failure)
        if journal.seen[id] != attempt && !journal.notices.contains(where: { $0.id == notice.id }) {
            journal.notices.append(notice)
        }
        save()
    }

    func receive(_ state: FirmwareInfo, for id: UUID, now: Date = Date()) {
        checked[id] = now
        errors[id] = nil
        if autoUpdateErrors[id] != nil, let confirmed = state.autoUpdate, confirmed != states[id]?.autoUpdate {
            autoUpdateErrors[id] = nil
        }
        states[id] = state
        let watch = journal.watches[id]
        let reopening = firstRead.remove(id) != nil
        if state.installing {
            let startedOnServer = state.autoUpdate == true && watch == nil
            if (reopening || startedOnServer) && !submitting.contains(id) && resumedID == nil {
                resumedID = id
            }
            guard let target = state.target ?? watch?.target ?? state.latest else { return }
            let attempt = state.attempt ?? watch?.attempt ?? "legacy-\(target.build)"
            let same = watch?.attempt == attempt && watch?.target == target && watch?.accepted == true
            var restart = same ? watch?.restart : nil
            if state.phase == "rebooting" {
                if restart == nil { restart = FirmwareRestart(began: now) }
                if restart?.online == nil, state.installed == target, state.reason != "offline" {
                    restart?.online = now
                }
            } else {
                restart = nil
            }
            if !same || restart != watch?.restart {
                journal.watches[id] = FirmwareWatch(attempt: attempt, target: target,
                    started: same ? (watch?.started ?? now) : now, accepted: true, restart: restart)
                save()
            }
            return
        }
        defer { if resumedID == id { resumedID = nil } }
        if let watch, let attempt = state.attempt, attempt != watch.attempt {
            // A stale GET may describe the preceding attempt while POST is in transit.
            if now.timeIntervalSince(watch.started) > 30 {
                finish(id, attempt: watch.attempt, target: watch.target, failure: "not_accepted")
            }
            return
        }
        // A stored image is a terminal result, but only a verified boot is an installation.
        if state.phase == "downloaded", let watch, state.attempt == watch.attempt,
           state.target == nil || state.target == watch.target {
            journal.watches.removeValue(forKey: id)
            save()
            return
        }
        if let target = state.target ?? watch?.target, let attempt = state.attempt ?? watch?.attempt {
            if state.confirmedInstallation, (watch == nil || watch?.target == target), state.installed == target {
                finish(id, attempt: attempt, target: target, failure: nil)
                return
            }
            if state.phase == "failed" {
                finish(id, attempt: attempt, target: target, failure: state.failure ?? "interrupted")
                return
            }
        }
        if let watch, now.timeIntervalSince(watch.started) > 30 {
            finish(id, attempt: watch.attempt, target: watch.target, failure: watch.accepted ? "unconfirmed" : "not_accepted")
        }
    }

    private var polling: Task<Void, Never>?
    private var monitored: [String]?

    // A full-screen presentation can hide the list and cancel a SwiftUI .task.
    // Only scene changes and changes to the registered devices control polling.
    func setMonitoring(active: Bool, store: HeaterStore) {
        let devices = store.devices.filter { !$0.isSecond }
        let key = active ? devices.map { $0.id.uuidString + ($0.cloudDeviceID ?? "") } : nil
        guard key != monitored else { return }
        let returning = monitored == nil
        monitored = key
        polling?.cancel()
        polling = nil
        guard active else { return }
        if returning { firstRead = Set(devices.map(\.id)) }
        polling = Task { [weak self, weak store] in
            guard let store, !Task.isCancelled else { return }
            await self?.monitor(devices, store: store)
        }
    }

    private func monitor(_ devices: [SavedDevice], store: HeaterStore) async {
        let ids = Set(devices.map(\.id))
        if let resumedID, !ids.contains(resumedID) { self.resumedID = nil }
        journal.watches = journal.watches.filter { ids.contains($0.key) }
        journal.seen = journal.seen.filter { ids.contains($0.key) }
        journal.notices.removeAll { !ids.contains($0.deviceID) }
        states = states.filter { ids.contains($0.key) }
        autoUpdateErrors = autoUpdateErrors.filter { ids.contains($0.key) }
        save()
        checked.removeAll()
        while !Task.isCancelled {
            for device in devices where device.cloudDeviceID != nil || simulated {
                let id = device.id
                let automatic = states[id]?.autoUpdate == true && states[id]?.moduleOTA == true
                let interval: TimeInterval = pending(id) ? 2 : (automatic || errors[id] != nil ? 15 : 60)
                if Date().timeIntervalSince(checked[id] ?? .distantPast) >= interval {
                    Task { await self.refresh(device, store: store) }
                }
            }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }

    func refresh(_ device: SavedDevice, store: HeaterStore) async {
        guard !device.isSecond else { return }
        let id = device.id
        guard !submitting.contains(id), reads.insert(id).inserted else { return }
        defer { reads.remove(id) }
        let previous = journal.watches[id]?.attempt
        let submission = lastSubmission[id]
        do {
            let state = try await query(device, store: store, build: nil, attempt: nil)
            guard submission == lastSubmission[id], previous == journal.watches[id]?.attempt, !submitting.contains(id),
                  store.devices.contains(where: { $0.id == id && $0.cloudDeviceID == device.cloudDeviceID }) else { return }
            receive(state, for: id)
        } catch {
            guard !Task.isCancelled, !submitting.contains(id), submission == lastSubmission[id],
                  previous == journal.watches[id]?.attempt else { return }
            checked[id] = Date()
            errors[id] = describe(error, pending: pending(id))
        }
    }

    func setAutoUpdate(_ enabled: Bool, for device: SavedDevice, store: HeaterStore) async {
        guard !device.isSecond, !simulated, store.devices.contains(where: { $0.sameAddress(as: device) }) else { return }
        await saveAutoUpdate(enabled, for: device.id) {
            guard let (client, id) = try store.cloudClient(for: device) else {
                throw URLError(.userAuthenticationRequired)
            }
            try await client.setFirmwareAutoUpdate(deviceID: id, enabled: enabled)
            guard store.devices.contains(where: { $0.sameAddress(as: device) }) else { throw CancellationError() }
        }
    }

    // Keep progress polling active during PUT. Only the switch shows the pending choice.
    func saveAutoUpdate(_ enabled: Bool, for id: UUID, persist: @MainActor () async throws -> Void) async {
        guard let current = states[id]?.autoUpdate, current != enabled,
              savingAutoUpdate[id] == nil, !submitting.contains(id), errors[id] == nil else { return }
        savingAutoUpdate[id] = enabled
        autoUpdateErrors[id] = nil
        defer {
            // A GET already in flight must not replace the result of this write.
            lastSubmission[id] = UUID().uuidString
            savingAutoUpdate[id] = nil
            checked[id] = nil
        }
        do {
            try await persist()
            states[id]?.autoUpdate = enabled
        } catch {
            autoUpdateErrors[id] = "Не удалось подтвердить настройку на сервере. Проверьте подключение и повторите попытку."
        }
    }

    // Called only from the user's recovery button. Reconciliation checks the
    // latest device state and never resends power or requests an installation.
    func restoreForUpdate(_ device: SavedDevice, store: HeaterStore) async -> String {
        let id = device.id
        guard !pending(id), !submitting.contains(id), states[id]?.needsRecovery == true,
              errors[id] == nil else { return "Проверьте доступность обновления ещё раз." }
        #if DEBUG
        if simulated {
            simulatedRecovery = true
            await refresh(device, store: store)
            return "Управление восстановлено."
        }
        #endif
        let message = await store.recoverCloudCommand(device: device)
        await refresh(device, store: store)
        return message
    }

    func install(_ proposal: FirmwareInfo.Proposal, on device: SavedDevice, store: HeaterStore) async {
        let id = device.id
        let release = proposal.release
        guard !device.isSecond, !pending(id), !submitting.contains(id), savingAutoUpdate[id] == nil else { return }
        guard errors[id] == nil, states[id]?.proposal == proposal else {
            errors[id] = "Условия установки изменились. Проверьте состояние пульта."
            checked[id] = nil
            return
        }
        submitting.insert(id)
        defer { submitting.remove(id) }
        let attempt = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        lastSubmission[id] = attempt
        journal.watches[id] = FirmwareWatch(attempt: attempt, target: release, started: Date(), accepted: false)
        errors[id] = nil
        save()
        do {
            let info = try await query(device, store: store, build: release.build, attempt: attempt,
                                       live: proposal.live, downloadOnly: proposal.downloadOnly)
            receive(info, for: id)
        } catch CloudClient.Failure.conflict {
            finish(id, attempt: attempt, target: release, failure: "conflict")
            // Do not offer a rejected snapshot again until a new GET succeeds.
            states[id] = nil
            checked[id] = nil
            do {
                let current = try await query(device, store: store, build: nil, attempt: nil)
                receive(current, for: id)
            } catch {
                errors[id] = describe(error, pending: false)
            }
        } catch CloudClient.Failure.notFound {
            finish(id, attempt: attempt, target: release, failure: "not_found")
        } catch let error as URLError where error.code == .userAuthenticationRequired {
            finish(id, attempt: attempt, target: release, failure: "authentication")
        } catch {
            // An interrupted HTTP response cannot tell us whether POST was accepted.
            // Reconcile with GET only. Never send a second install automatically.
            errors[id] = describe(error, pending: true)
            checked[id] = nil
        }
    }

    private func describe(_ error: Error, pending: Bool) -> String {
        if case CloudClient.Failure.notFound = error { return FirmwareInfo.problem("not_found") }
        if let urlError = error as? URLError, urlError.code == .userAuthenticationRequired {
            return FirmwareInfo.problem("authentication")
        }
        if error is DecodingError { return "Не удалось прочитать ответ сервера об обновлении." }
        if case CloudClient.Failure.response = error { return "Сервер не подтвердил состояние обновления. Проверка продолжится автоматически." }
        return pending ? "Ждём ответ сервера о ходе установки. Повторно запускать обновление не нужно."
                       : "Сервер пока не ответил. Проверка продолжится автоматически."
    }

    #if DEBUG
    private var advancedStarted: Date?
    private var simulatedRecovery = false
    #endif
    private var simulated: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-ui-ota-fixture")
        #else
        return false
        #endif
    }

    private func query(_ device: SavedDevice, store: HeaterStore, build: Int?, attempt: String?,
                       live: Bool = false, downloadOnly: Bool = false) async throws -> FirmwareInfo {
        #if DEBUG
        if simulated {
            let target = FirmwareInfo.Release(version: "1.5.0", build: 6)
            let old = FirmwareInfo.Release(version: "1.5.0", build: 5)
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-ui-ota-blocked"), !simulatedRecovery {
                return FirmwareInfo(installed: old, latest: target, phase: "installed", reason: "busy",
                                    canInstall: false, progress: 0, commandPending: true)
            }
            let recorded = defaults.string(forKey: "test-ota-attempt")
            if let attempt { defaults.set(attempt, forKey: "test-ota-attempt") }
            let failed = args.contains("-ui-ota-failed")
            let finished = args.contains("-ui-ota-complete")
            let active = (attempt ?? recorded) != nil
            if args.contains("-ui-ota-reboot"), active {
                return FirmwareInfo(installed: target, latest: target, phase: "rebooting", reason: nil,
                                    canInstall: false, progress: 100, attempt: recorded, target: target)
            }
            let advanced = args.contains("-ui-ota-advanced")
            if advanced && advancedStarted == nil { advancedStarted = Date() }
            let advancedValue = Date().timeIntervalSince(advancedStarted ?? Date()) >= 12 ? 82 : 73
            return FirmwareInfo(installed: finished ? target : old, latest: target,
                                phase: failed ? "failed" : finished ? "installed" : active ? "sending" : "idle",
                                reason: finished ? "current" : nil, canInstall: !active || failed, progress: advanced ? advancedValue : 46,
                                attempt: attempt ?? recorded, target: active ? target : nil,
                                failure: failed ? "disconnected" : nil)
        }
        #endif
        guard let (client, identifier) = try store.cloudClient(for: device) else {
            throw URLError(.userAuthenticationRequired)
        }
        var info = try await client.firmware(deviceID: identifier, install: build, attempt: attempt,
                                             live: live, downloadOnly: downloadOnly)
        if build == nil, info.newer != nil, info.reason == "busy", info.commandPending == nil, !info.installing {
            let status = try? await client.status(deviceID: identifier)
            info.commandPending = status?.commandPending
        }
        return info
    }
}
