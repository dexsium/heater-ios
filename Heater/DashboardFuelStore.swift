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

    @Published private var reading = DashboardFuel.unknown
    private var selected: Key?
    private var request: UUID?

    func value(for device: SavedDevice) -> DashboardFuel {
        selected == Key(device) ? reading : .unknown
    }

    // A newly visible dashboard starts a fresh read, including after editing
    // the tank. SwiftUI cancels this task when leaving or going inactive.
    func run(for device: SavedDevice, store: HeaterStore) async {
        guard !Task.isCancelled else { return }
        let key = Key(device)
        select(key)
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

    private func select(_ key: Key) {
        selected = key
        request = nil
        reading = .unknown
    }

    // Identical ESP32 IDs can have different tanks. Use the exact logical
    // device ID, and never let an old response overwrite a different visit.
    func refresh(for device: SavedDevice, isCurrent: () -> Bool,
                 fetch: (String) async throws -> FuelReport) async {
        guard !Task.isCancelled else { return }
        let key = Key(device)
        guard isCurrent(), device.validTarget, key.server != nil,
              let id = key.cloudID, !id.isEmpty else {
            if selected == key { select(key) }
            return
        }
        if selected != key { select(key) }
        guard request == nil else { return }
        let ticket = UUID()
        request = ticket
        let report = try? await fetch(id)
        guard request == ticket, selected == key else { return }
        request = nil
        guard !Task.isCancelled else { return }
        // Consumption can change the balance without changing the edit revision.
        reading = isCurrent() ? report.map(DashboardFuel.init(report:)) ?? .unknown : .unknown
    }
}
