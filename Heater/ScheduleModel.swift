import Foundation
import Combine

struct ScheduleJob: Decodable, Identifiable {
    let id, mode, kind: String
    let at: Int
    let days: [Int]
    let hour, minute: Int
    let zone: String
}

struct ScheduleSnapshot: Decodable {
    let now, revision: Int
    let canAdd, canTimeStop: Bool
    let reason: String?
    let jobs: [ScheduleJob]
}

enum ScheduleAction {
    case timer(Int)
    case once(kind: String, date: Date, zone: String)
    case weekly(kind: String, days: [Int], hour: Int, minute: Int, zone: String)
    case cancel(ScheduleJob)

    func request(revision: Int) throws -> Data {
        var body: [String: Any] = ["confirmed": true, "revision": revision]
        switch self {
        case .timer(let minutes):
            body["kind"] = "stop"
            body["mode"] = "timer"
            body["minutes"] = minutes
            body["zone"] = TimeZone.current.identifier
        case .once(let kind, let date, let zone):
            body["kind"] = kind
            body["mode"] = "once"
            body["at"] = Int(date.timeIntervalSince1970)
            body["zone"] = zone
        case .weekly(let kind, let days, let hour, let minute, let zone):
            body["kind"] = kind
            body["mode"] = "weekly"
            body["days"] = days.sorted()
            body["hour"] = hour
            body["minute"] = minute
            body["zone"] = zone
        case .cancel(let job):
            body["cancel"] = job.id
        }
        return try JSONSerialization.data(withJSONObject: body)
    }

    func available(in snapshot: ScheduleSnapshot) -> Bool {
        switch self {
        case .timer(let minutes):
            return snapshot.canTimeStop && (1...720).contains(minutes)
        case .once(let kind, let date, _):
            let delay = Int(date.timeIntervalSince1970) - snapshot.now
            return snapshot.canAdd && ["start", "stop"].contains(kind) && (30...604800).contains(delay)
        case .weekly(let kind, let days, let hour, let minute, _):
            return snapshot.canAdd && ["start", "stop"].contains(kind) && !days.isEmpty &&
                Set(days).count == days.count && days.allSatisfy { (1...7).contains($0) } &&
                (0...23).contains(hour) && (0...59).contains(minute)
        case .cancel(let job):
            return snapshot.jobs.contains { $0.id == job.id }
        }
    }
}

@MainActor final class ScheduleModel: ObservableObject {
    typealias Request = @MainActor (Data?) async throws -> ScheduleSnapshot
    enum Rejection: Error { case conflict }
    @Published private(set) var snapshot: ScheduleSnapshot?
    @Published private(set) var saving = false
    @Published private(set) var offline = false
    @Published private(set) var message: String?
    private(set) var receivedAt = Date.now
    private var generation = 0
    private var reading = false

    func clearMessage() { message = nil }

    private func accept(_ result: ScheduleSnapshot) {
        receivedAt = .now
        snapshot = result
        offline = false
    }

    func poll(_ request: Request) async {
        guard !saving, !reading else { return }
        reading = true
        defer { reading = false }
        let ticket = generation
        do {
            let result = try await request(nil)
            guard !Task.isCancelled, generation == ticket else { return }
            accept(result)
        } catch {
            guard !Task.isCancelled, generation == ticket else { return }
            offline = true
            message = nil
        }
    }

    func commit(_ action: ScheduleAction, revision: Int, request: Request) async {
        guard !saving, !offline, let current = snapshot else { return }
        guard current.revision == revision, action.available(in: current) else {
            message = "Условия изменились. Проверьте список и время задания."
            return
        }
        // An earlier GET can finish during or after this write.
        generation += 1
        saving = true
        defer { saving = false }
        message = nil
        do {
            let result = try await request(action.request(revision: revision))
            accept(result)
            // The list in the POST response is authoritative. Do not infer that
            // the heater itself has changed state from a saved schedule.
            switch action {
            case .cancel: message = "Задание удалено."
            case .timer: message = "Таймер установлен. Отсчёт начался."
            case .weekly, .once: message = "Задание сохранено на сервере."
            }
            return
        } catch Rejection.conflict {
            message = "Задание не изменено. Проверьте список, совпадение времени и состояние отопителя."
        } catch {
            message = "Сервер не подтвердил изменение. Сверьте список заданий."
        }
        // Never repeat a POST with an ambiguous outcome.
        do { accept(try await request(nil)) }
        catch { offline = true }
    }
}

extension ScheduleModel {
    private func transport(_ store: HeaterStore, _ device: SavedDevice) -> Request {
        { body in
            guard let (client, id) = try store.cloudClient(for: device) else {
                throw URLError(.userAuthenticationRequired)
            }
            do {
                return try await client.schedule(deviceID: id, body: body)
            } catch CloudClient.Failure.conflict {
                throw Rejection.conflict
            }
        }
    }

    func observe(_ store: HeaterStore, _ device: SavedDevice) async {
        while !Task.isCancelled {
            await refresh(store, device)
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    func refresh(_ store: HeaterStore, _ device: SavedDevice) async {
        await poll(transport(store, device))
    }

    func submit(_ action: ScheduleAction, revision: Int, store: HeaterStore, device: SavedDevice) async {
        await commit(action, revision: revision, request: transport(store, device))
    }
}
