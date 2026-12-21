import Combine
import Foundation

extension DashboardFuel {
    init(report: FuelReport) {
        // Convert the server's ml once, before formatting or rendering.
        self.init(remaining: report.balance.map { $0 / 1000 },
                  capacity: report.capacity.map { Double($0) / 1000 },
                  low: report.low, uncertain: report.uncertain,
                  threshold: report.threshold.map { Double($0) / 1000 })
    }
}

@MainActor final class DashboardFuelStore: ObservableObject {
    struct Key: Equatable {
        let id: UUID
        let server, cloudID, moduleID, parentID: String?

        init(_ device: SavedDevice) {
            id = device.id
            server = device.cloudBaseURL
            cloudID = device.cloudDeviceID
            moduleID = device.moduleID
            parentID = device.parentCloudID
        }
    }

    private struct Snapshot {
        let report: FuelReport
        let received: Date
        var stale = false
    }

    @Published private var snapshot: Snapshot?
    private var selected: Key?
    private var request: UUID?
    private let clock: () -> Date

    init(clock: @escaping () -> Date = Date.init) {
        self.clock = clock
    }

    func value(for device: SavedDevice, status: HeaterStatus? = nil) -> DashboardFuel {
        guard selected == Key(device), let snapshot else { return .unknown }
        let report = snapshot.report
        var reading = DashboardFuel(report: report)
        // One 30 s polling period plus the request timeout and a short grace
        // period. A failed read makes the estimate stale immediately.
        let age = clock().timeIntervalSince(snapshot.received)
        guard !snapshot.stale, (0.0..<45.0).contains(age) else {
            if reading.remaining != nil || reading.capacity != nil { reading.lastKnown = snapshot.received }
            return reading
        }
        // Reuse the dashboard's V1 validation (RUNNING, radio age, confirmed
        // control page, normal status and valid level or setpoint). Never
        // translate a temperature setpoint into a power or a consumption rate.
        guard let status, status.version == "V1", status.adjustment != nil else { return reading }
        let phase: String
        switch status.mode {
        case "MANUAL":
            guard let level = status.powerLevel, (1...6).contains(level) else { return reading }
            phase = "H\(level)"
        case "AUTO":
            phase = "AUTO"
        default:
            return reading
        }
        // A transient H1 correction belongs to H1 only. After a level change
        // the newly confirmed heater page can precede the next fuel report.
        let rate = report.current == phase ? report.currentRate : report.rates[phase]
        guard let rate, rate > 0 else { return reading }
        return reading.withRate(rate)
    }

    #if os(iOS)
    // A newly visible dashboard starts a fresh read, including after editing
    // the tank. SwiftUI cancels this task when leaving or going inactive.
    func run(for device: SavedDevice, store: HeaterStore) async {
        guard !Task.isCancelled else { return }
        let key = Key(device)
        if selected != key {
            select(key)
        } else {
            // We may be returning from a tank edit. Retain the amount with
            // its old date, but require a new GET before showing runtime.
            request = nil
            snapshot?.stale = true
        }
        while !Task.isCancelled, selected == key {
            await refresh(for: device, store: store)
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
        }
    }

    func refresh(for device: SavedDevice, store: HeaterStore) async {
        let key = Key(device)
        await refresh(for: device, isCurrent: {
            store.devices.contains { Key($0) == key }
        }) { id in
            guard let (client, target) = try store.cloudClient(for: device),
                  target == id else { throw CloudClient.Failure.invalidDevice }
            return try await client.fuel(deviceID: target)
        }
    }
    #endif

    private func select(_ key: Key?) {
        selected = key
        request = nil
        snapshot = nil
    }

    // Identical ESP32 IDs can have different tanks. Use the exact logical
    // device ID, and never let an old response overwrite a different visit.
    func refresh(for device: SavedDevice, isCurrent: () -> Bool,
                 fetch: (String) async throws -> FuelReport) async {
        guard !Task.isCancelled else { return }
        let key = Key(device)
        guard isCurrent() else {
            if selected == key { select(nil) }
            return
        }
        guard device.validTarget, key.server != nil, let id = key.cloudID, !id.isEmpty else {
            select(nil)
            return
        }
        if selected != key { select(key) }
        guard request == nil else { return }
        let ticket = UUID()
        request = ticket
        let report = try? await fetch(id)
        guard request == ticket, selected == key else { return }
        request = nil
        guard isCurrent() else { select(nil); return }
        guard !Task.isCancelled else { return }
        // Consumption can change the balance without changing the edit revision.
        if let report {
            snapshot = Snapshot(report: report, received: clock())
        } else {
            snapshot?.stale = true
        }
    }
}
