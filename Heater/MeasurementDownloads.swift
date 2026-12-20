import Foundation
import Observation

/// Scheduled from the app root, independent of the selected screen and RF state.
@MainActor @Observable final class MeasurementDownloads {
    struct Progress {
        var loading = false
        var fraction: Double?
        var revision = 0
        var issue: String?
    }

    private(set) var devices: [UUID: Progress] = [:]

    func run(_ store: HeaterStore) async {
        let targets = store.devices.filter { $0.cloudDeviceID != nil && $0.cloudBaseURL != nil }
        guard !targets.isEmpty else { return }
        // A slow or offline device must not hold up the others.
        await withTaskGroup(of: Void.self) { group in
            for device in targets {
                group.addTask {
                    while !Task.isCancelled {
                        await self.update(device, store: store)
                        let retry = await self.devices[device.id]?.issue != nil
                        try? await Task.sleep(for: .seconds(retry ? 20 : 120))
                    }
                }
            }
        }
    }

    func update(_ device: SavedDevice, store: HeaterStore) async {
        let key = device.id
        guard device.cloudDeviceID != nil, device.cloudBaseURL != nil,
              devices[key]?.loading != true, !Task.isCancelled else { return }
        var state = devices[key] ?? Progress()
        state.loading = true
        state.fraction = nil
        state.issue = nil
        devices[key] = state
        defer {
            devices[key]?.loading = false
            devices[key]?.revision += 1
        }
        do {
            guard let (client, id) = try store.cloudClient(for: device) else { return }
            try await store.measurements.synchronize(key, advanced: { count, total in
                await self.advance(key, count: count, total: total)
            }) { request in
                try await client.measurements(deviceID: id, page: request)
            }
        } catch {
            if !Task.isCancelled {
                devices[key]?.issue = "Архив не обновился. Доступны сохранённые показания."
            }
        }
    }

    private func advance(_ key: UUID, count: Int, total: Int) {
        let fraction = Double(count) / Double(total)
        // Limit chart rebuilds when importing a long archive.
        if let previous = devices[key]?.fraction, fraction - previous < 0.05 { return }
        devices[key]?.fraction = fraction
        devices[key]?.revision += 1
    }
}
