import Foundation
import Combine

@MainActor
final class SmartLifeStore: ObservableObject {
    @Published private(set) var devices = [SmartLifeDevice]()
    @Published private(set) var linked = false
    @Published private(set) var importing = false
    @Published private(set) var loading = false
    @Published private(set) var checked: Date?
    @Published private(set) var listError: String?
    @Published private(set) var detail = Detail()

    struct Detail {
        var id = ""
        var rows: [SmartLifeReading] = []
        var readAt: Date?
        var loading = false
        var issue: String?
        var rawUnits = false
    }

    @Published var sensors: [String: SmartLifeSensorState] = [:]
    @Published var sensorArchives: [String: SensorArchiveStatus] = [:]
    var recentSensorPoints = [String: [SensorArchivePoint]]()
    @Published var plugs: [String: SmartLifePlugState] = [:]
    @Published var energy: [String: SmartLifeEnergySnapshot] = [:]
    var plugClient: (any SmartLifeServing)? { service }
    var plugNamespace: UUID? { link?.namespace }
    var plugDefaults: UserDefaults = .standard
    var plugAccount: SmartLifeAccount? { link?.account }
    var archiveClient = PlugArchiveClient.live
    var automaticMetering = false
    var registration: Task<Void, Never>?
    var registrationRetry = [String: Date]()
    var archiveTickets = [String: UUID]()
    @Published var archiveChanges = Set<String>()

    private let vault: any SmartLifeSaving
    private let makeClient: (SmartLifeAccount) -> any SmartLifeServing
    private var service: (any SmartLifeServing)?
    private var link: SmartLifeLink?
    private var catalogID = UUID()
    private var importID = UUID()
    private var detailID = UUID()
    private var schemas = [String: [SmartLifeSpecification]]()

    init(vault: any SmartLifeSaving = SmartLifeVault(),
         makeClient: @escaping (SmartLifeAccount) -> any SmartLifeServing = { SmartLifeAPI(account: $0) }) {
        self.vault = vault
        self.makeClient = makeClient
    }

    func restore() {
        guard link == nil, !importing else { return }
        do {
            guard let restored = try vault.load() else { return }
            link = restored
            service = makeClient(restored.account)
            devices = unique(vault.catalog(for: restored))
            linked = true
            listError = nil
        } catch { listError = Self.storageFailure }
    }

    private static let storageFailure = "Не удалось открыть связку ключей. Разблокируйте iPhone и повторите."
    static func message(_ error: Error) -> String {
        if let message = (error as? LocalizedError)?.errorDescription, !(error is URLError) {
            return message
        }
        return "Не удалось связаться с Tuya. Проверьте интернет и повторите."
    }

    private func unique(_ list: [SmartLifeDevice]) -> [SmartLifeDevice] {
        var seen = Set<String>()
        return list.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
    }

    // Test a replacement in isolation. A failed import must not overwrite
    // either the previous keychain record or its cards.
    func connect(_ account: SmartLifeAccount) async -> String? {
        if let problem = account.validationError { return problem }
        guard !importing else { return "Импорт уже идёт." }
        let ticket = UUID()
        importID = ticket
        importing = true
        defer { if importID == ticket { importing = false } }
        let client = makeClient(account)
        let found: [SmartLifeDevice]
        do { found = unique(try await client.devices()) }
        catch { return Self.message(error) }
        guard importID == ticket, !Task.isCancelled else { return "Импорт отменён." }
        guard !found.isEmpty else {
            return "Для этого UID нет устройств. Проверьте регион, привязку Smart Life и список All Devices в проекте Tuya."
        }
        guard archiveChanges.isEmpty else { return "Дождитесь настройки учёта расхода." }
        if hasArchives && account != link?.account {
            return "Для смены аккаунта сначала отключите Smart Life в приложении."
        }
        let next = SmartLifeLink(account: account, namespace: link?.account == account ? (link?.namespace ?? UUID()) : UUID())
        do { try vault.save(next) } catch { return Self.storageFailure }
        reset()
        link = next
        service = client
        linked = true
        accept(found, for: next)
        return nil
    }

    func cancelImport() {
        importID = UUID()
        importing = false
    }

    func disconnect() -> Bool {
        guard !hasArchives && archiveChanges.isEmpty else { return false }
        do { try vault.forget() }
        catch { listError = Self.storageFailure; return false }
        cancelImport()
        reset()
        return true
    }

    private func reset() {
        catalogID = UUID()
        detailID = UUID()
        service = nil
        link = nil
        devices = []
        linked = false
        loading = false
        checked = nil
        listError = nil
        detail = Detail()
        schemas.removeAll()
        sensors.removeAll()
        sensorArchives.removeAll()
        recentSensorPoints.removeAll()
        plugs.removeAll()
        energy.removeAll()
        registration?.cancel()
        registration = nil
        registrationRetry.removeAll()
        archiveTickets.removeAll()
    }

    private func accept(_ newDevices: [SmartLifeDevice], for link: SmartLifeLink) {
        let cleaned = unique(newDevices)
        let ids = Set(cleaned.map(\.id))
        if !ids.contains(detail.id) {
            detailID = UUID()
            detail = Detail()
        }
        schemas = schemas.filter { ids.contains($0.key) }
        let sockets = Set(cleaned.filter(\.isPlug).map(\.id))
        let climate = Set(cleaned.filter(\.isClimateSensor).map(\.id))
        sensors = sensors.filter { climate.contains($0.key) }
        sensorArchives = sensorArchives.filter { climate.contains($0.key) }
        recentSensorPoints = recentSensorPoints.filter { climate.contains($0.key) }
        plugs = plugs.filter { sockets.contains($0.key) }
        energy = energy.filter { sockets.contains($0.key) }
        archiveTickets = archiveTickets.filter { sockets.contains($0.key) || climate.contains($0.key) || archiveChanges.contains($0.key) }
        if cleaned.map(\.id) != devices.map(\.id) ||
            zip(cleaned, devices).contains(where: {
                $0.0.name != $0.1.name || $0.0.category != $0.1.category || $0.0.productName != $0.1.productName
            }) {
            vault.remember(cleaned, for: link)
        }
        devices = cleaned
        listError = nil
        checked = Date()
        startMetering()
    }

    func refresh(force: Bool = false) async {
        if link == nil { restore() }
        guard !importing, !loading, let service, let link else { return }
        if !force, listError == nil, let checked, (0..<120).contains(Date().timeIntervalSince(checked)) { return }
        let ticket = UUID()
        catalogID = ticket
        loading = true
        defer { if ticket == catalogID { loading = false } }
        do {
            let list = try await service.devices()
            guard ticket == catalogID, !Task.isCancelled else { return }
            accept(list, for: link)
        } catch {
            guard ticket == catalogID, !Task.isCancelled else { return }
            listError = Self.message(error)
        }
    }

    func read(id: String) async {
        guard let service, devices.contains(where: { $0.id == id }) else { return }
        guard detail.id != id || !detail.loading else { return }
        let ticket = UUID()
        detailID = ticket
        if detail.id != id { detail = Detail(id: id) }
        detail.loading = true
        defer { if detailID == ticket { detail.loading = false } }
        do {
            let values = try await service.status(id: id)
            guard ticket == detailID, !Task.isCancelled else { return }
            if schemas[id] == nil, let fields = try? await service.specifications(id: id),
               !fields.isEmpty, ticket == detailID, !Task.isCancelled { schemas[id] = fields }
            guard ticket == detailID, !Task.isCancelled else { return }
            if values.isEmpty {
                if useListStatus(id: id) {
                    detail.issue = "В ответе устройства нет показаний. Показаны данные из списка Tuya."
                } else if !detail.rows.isEmpty {
                    detail.issue = "Обновление не содержит показаний. Сохранены предыдущие данные."
                } else {
                    detail.issue = nil
                }
                return
            }
            detail.rows = SmartLifeReadings.rows(status: values, specifications: schemas[id] ?? [])
            detail.rawUnits = schemas[id]?.isEmpty != false
            detail.readAt = Date()
            detail.issue = nil
        } catch {
            guard ticket == detailID, !Task.isCancelled else { return }
            // Some categories expose their state only in the user device list.
            _ = useListStatus(id: id)
            detail.issue = Self.message(error)
        }
    }

    private func useListStatus(id: String) -> Bool {
        guard let checked, let device = devices.first(where: { $0.id == id }),
              !device.status.isEmpty else { return false }
        if let when = detail.readAt, when > checked { return false }
        detail.rows = SmartLifeReadings.rows(status: device.status, specifications: schemas[id] ?? [])
        detail.rawUnits = schemas[id]?.isEmpty != false
        detail.readAt = checked
        return true
    }
}
