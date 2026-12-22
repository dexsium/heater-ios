import Foundation
import CryptoKit

extension SmartLifeStore {
    func socket(_ id: String) -> SmartLifeDevice? { devices.first { $0.id == id && $0.isPlug } }

    func plugState(_ id: String) -> SmartLifePlugState {
        plugs[id] ?? SmartLifePlugState(values: socket(id)?.status ?? [])
    }

    func canControlPlug(_ id: String) -> Bool {
        guard let state = plugs[id], !state.saving, state.issue == nil, state.commandIssue == nil, !importing,
              let received = state.received, checked != nil, listError == nil, socket(id)?.online == true
        else { return false }
        return (0...180).contains(Date().timeIntervalSince(received))
    }

    func liveWatts(_ id: String) -> Double? {
        guard checked != nil, listError == nil, socket(id)?.online == true,
              let state = plugs[id], state.issue == nil, let date = state.received,
              (0...30).contains(Date().timeIntervalSince(date)) else { return nil }
        return state.watts
    }

    func powerLabel(_ id: String) -> String {
        liveWatts(id).map { SmartLifeEnergySnapshot.format($0, min: 1) + " Вт" } ?? "—"
    }

    func liveInterval(_ id: String) -> Int {
        guard socket(id)?.online == true, listError == nil, plugs[id]?.issue == nil else { return 30 }
        return 5
    }

    func liveRead(id: String) async {
        guard !Task.isCancelled, !importing, socket(id) != nil else { return }
        if listError != nil || checked == nil || Date().timeIntervalSince(checked ?? .distantPast) >= 60 {
            await refresh(force: true)
        }
        guard !Task.isCancelled, !loading, !importing, socket(id) != nil else { return }
        if listError != nil || socket(id)?.online != true {
            recordMeter(id: id)
            return
        }
        guard plugs[id]?.loading != true, plugs[id]?.saving != true else { return }
        if let date = plugs[id]?.received, (0..<3).contains(Date().timeIntervalSince(date)) { return }
        await readPlug(id: id, force: true)
    }

    func readPlug(id: String, force: Bool = false) async {
        guard let client = plugClient, let device = socket(id), !Task.isCancelled else { return }
        var state = plugState(id)
        guard !state.saving else { return }
        if !force, state.issue == nil, state.commandIssue == nil, let date = state.received, (0..<12).contains(Date().timeIntervalSince(date)) { return }
        if state.loading && !force { return }
        let ticket = UUID()
        state.ticket = ticket
        state.loading = true
        plugs[id] = state
        defer { if plugs[id]?.ticket == ticket { plugs[id]?.loading = false } }
        do {
            let schema = try await client.plugSchema(id: id)
            guard plugs[id]?.ticket == ticket, !Task.isCancelled else { return }
            plugs[id]?.schema = schema
            let status = try await client.status(id: id)
            guard plugs[id]?.ticket == ticket, !Task.isCancelled else { return }
            guard !status.isEmpty else { throw URLError(.zeroByteResource) }
            plugs[id]?.values = status
            plugs[id]?.received = Date()
            plugs[id]?.issue = nil
            plugs[id]?.commandIssue = nil
            recordMeter(id: id)
        } catch {
            guard plugs[id]?.ticket == ticket, !Task.isCancelled else { return }
            if state.received == nil { plugs[id]?.values = device.status }
            plugs[id]?.issue = Self.message(error)
            recordMeter(id: id)
        }
    }

    // One writer per physical socket. Invalidate older polls and never infer
    // "on" from a successful HTTP response: wait for a matching device status.
    @discardableResult
    func applyPlug(id: String, command: SmartLifePlugCommand) async -> Bool {
        guard let client = plugClient, var state = plugs[id], !state.saving else { return false }
        guard canControlPlug(id), state.schema.allows(command), state.value(command.code) != nil else {
            plugs[id]?.commandIssue = "Обновите показания и проверьте доступность этой настройки."
            return false
        }
        let ticket = UUID()
        state.ticket = ticket
        state.saving = true
        state.loading = false
        state.commandIssue = nil
        plugs[id] = state
        defer { if plugs[id]?.ticket == ticket { plugs[id]?.saving = false } }
        do {
            try await client.sendPlug(id: id, command: command)
            let start = Date()
            for delay in [0, 400, 900, 1600] {
                guard plugs[id]?.ticket == ticket else { return false }
                if delay > 0 { try await Task.sleep(for: .milliseconds(delay)) }
                guard plugs[id]?.ticket == ticket else { return false }
                let values = try await client.status(id: id)
                guard plugs[id]?.ticket == ticket else { return false }
                if !values.isEmpty {
                    plugs[id]?.values = values
                    plugs[id]?.received = Date()
                }
                let actual = values.first { $0.code == command.code }?.value
                if actual == command.value { recordMeter(id: id); return true }
                if ["countdown", "countdown_1"].contains(command.code),
                   case .number(let target) = command.value, target > 0,
                   case .number(let remaining) = actual, remaining > 0, remaining <= target,
                   target - remaining <= max(0, Date().timeIntervalSince(start)) + 1 { return true }
            }
            plugs[id]?.commandIssue = "Розетка не подтвердила изменение. Обновите показания перед повтором."
        } catch {
            guard plugs[id]?.ticket == ticket else { return false }
            plugs[id]?.commandIssue = Self.message(error)
            // A lost response does not imply the relay stayed unchanged.
            if let fresh = try? await client.status(id: id), !fresh.isEmpty, plugs[id]?.ticket == ticket {
                plugs[id]?.values = fresh
                plugs[id]?.received = Date()
                if state.value(command.code) != command.value,
                   fresh.first(where: { $0.code == command.code })?.value == command.value {
                    plugs[id]?.commandIssue = nil
                    recordMeter(id: id)
                    return true
                }
            } else if plugs[id]?.ticket == ticket {
                plugs[id]?.received = nil
            }
        }
        return false
    }

    private func tariffKey(_ id: String) -> String? {
        guard let namespace = plugNamespace, socket(id) != nil else { return nil }
        let hash = SHA256.hash(data: Data((namespace.uuidString + "/" + id).utf8))
        return "smartlife.rate.v1." + Data(hash).base64EncodedString()
    }

    func localMeter(id: String) -> SmartLifeLocalMeter? {
        guard let key = tariffKey(id) else { return nil }
        return SmartLifeLocalMeter(defaults: plugDefaults, key: "history." + key)
    }

    func recordMeter(id: String, at: Date = Date()) {
        guard let meter = localMeter(id: id) else { return }
        let state = plugState(id)
        let valid = checked != nil && listError == nil && state.issue == nil && socket(id)?.online == true
        meter.sample(at: at, watts: valid ? state.watts : nil)
        var snapshot = energySnapshot(id: id)
        let history = meter.history()
        for (day, amount) in history.days where !snapshot.serverDates.contains(day) {
            snapshot.estimates[day] = amount
            snapshot.coverage[day] = history.seconds[day]
        }
        energy[id] = snapshot
        if (valid || socket(id)?.online == false), archives(id), let token = plugNamespace {
            Task { [weak self] in
                guard let self, self.plugNamespace == token else { return }
                await self.syncArchive(id: id, action: .sample)
            }
        }
    }

    func energySnapshot(id: String) -> SmartLifeEnergySnapshot {
        if let snapshot = energy[id] { return snapshot }
        var snapshot = SmartLifeEnergySnapshot()
        if let key = tariffKey(id) { snapshot.tariff = plugDefaults.object(forKey: key) as? Double }
        if let history = localMeter(id: id)?.history() {
            snapshot.estimates = history.days
            snapshot.coverage = history.seconds
        }
        return snapshot
    }

    @discardableResult
    func setTariff(id: String, text: String) -> Bool {
        guard let key = tariffKey(id) else { return false }
        var snapshot = energySnapshot(id: id)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            plugDefaults.removeObject(forKey: key)
            snapshot.tariff = nil
        } else {
            guard let rate = SmartLifeEnergySnapshot.parseTariff(text) else { return false }
            plugDefaults.set(rate, forKey: key)
            snapshot.tariff = rate
        }
        energy[id] = snapshot
        return true
    }

    func loadEnergy(id: String, month: Date, force: Bool) async {
        guard let client = plugClient, socket(id) != nil, !Task.isCancelled else { return }
        let now = Date()
        let cal = SmartLifeEnergySnapshot.calendar
        let key = SmartLifeEnergySnapshot.key(month, period: .month)
        let current = SmartLifeEnergySnapshot.key(now, period: .month)
        guard key <= current, let count = cal.range(of: .day, in: .month, for: month)?.count else { return }
        let year = String(key.prefix(4))
        let end = key == current ? SmartLifeEnergySnapshot.key(now, period: .day) : key + String(count)
        var snapshot = energySnapshot(id: id)
        if !force, let retry = snapshot.retryStatisticsAfter, now < retry { return }
        func due(_ date: Date?) -> Bool {
            guard !force, let date, cal.isDate(now, inSameDayAs: date) else { return true }
            return now.timeIntervalSince(date) >= 300
        }
        let fetchDays = due(snapshot.monthChecked[key])
        let fetchMonths = due(snapshot.yearChecked[year])
        guard fetchDays || fetchMonths else {
            if !snapshot.loading { energy[id]?.issue = nil }
            return
        }
        let ticket = UUID()
        snapshot.ticket = ticket
        snapshot.loading = true
        snapshot.issue = nil
        snapshot.retryStatisticsAfter = nil
        energy[id] = snapshot
        defer { if energy[id]?.ticket == ticket { energy[id]?.loading = false } }
        var issues = [String]()
        // The instantaneous add_ele value is an increment, never today's total.
        // Overwrite calendar buckets from Tuya, including corrections and zeroes.
        if fetchDays {
            do {
                let days = try await client.plugEnergy(id: id, period: .day, start: key + "01", end: end)
                guard energy[id]?.ticket == ticket, !Task.isCancelled else { return }
                energy[id]?.days = (energy[id]?.days ?? [:]).filter { !$0.key.hasPrefix(key) }
                    .merging(days) { _, new in new }
                energy[id]?.monthChecked[key] = now
                energy[id]?.updated = now
            } catch {
                guard energy[id]?.ticket == ticket, !Task.isCancelled else { return }
                issues.append(Self.message(error))
                if SmartLifeAPI.statisticsUnavailable(error) {
                    energy[id]?.issue = issues[0]
                    energy[id]?.retryStatisticsAfter = now.addingTimeInterval(6 * 3600)
                    return
                }
            }
        }
        if fetchMonths {
            do {
                let months = try await client.plugEnergy(id: id, period: .month, start: year + "01", end: min(year + "12", current))
                guard energy[id]?.ticket == ticket, !Task.isCancelled else { return }
                energy[id]?.months = (energy[id]?.months ?? [:]).filter { !$0.key.hasPrefix(year) }
                    .merging(months) { _, new in new }
                energy[id]?.yearChecked[year] = now
                energy[id]?.updated = now
            } catch {
                guard energy[id]?.ticket == ticket, !Task.isCancelled else { return }
                if fetchDays, energy[id]?.monthChecked[key] == now {
                    energy[id]?.months.removeValue(forKey: key)
                }
                if SmartLifeAPI.statisticsUnavailable(error) {
                    energy[id]?.retryStatisticsAfter = now.addingTimeInterval(6 * 3600)
                }
                let message = Self.message(error)
                if !issues.contains(message) { issues.append(message) }
            }
        }
        if !issues.isEmpty {
            energy[id]?.issue = issues.joined(separator: "\n")
            if energy[id]?.retryStatisticsAfter == nil { energy[id]?.retryStatisticsAfter = now.addingTimeInterval(90) }
        }
    }
}
