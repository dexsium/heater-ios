import Foundation
import XCTest
@testable import Heater

private final class PlugTestVault: SmartLifeSaving {
    var link: SmartLifeLink?
    var cards = [SmartLifeDevice]()
    func load() throws -> SmartLifeLink? { link }
    func save(_ link: SmartLifeLink) throws { self.link = link }
    func forget() throws { link = nil; cards = [] }
    func catalog(for link: SmartLifeLink) -> [SmartLifeDevice] { cards }
    func remember(_ devices: [SmartLifeDevice], for link: SmartLifeLink) { cards = devices }
}

@MainActor private final class PlugGate {
    let started = XCTestExpectation(description: "Fixture waiting for release")
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false

    func pause() async {
        guard !released else { return }
        await withCheckedContinuation {
            continuation = $0
            started.fulfill()
        }
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

@MainActor private final class PlugTestClient: SmartLifeServing {
    var list = ["left", "right"].map {
        SmartLifeDevice(id: $0, name: "Розетка", category: "cz", online: true, productName: nil, status: [])
    }
    var readings: [SmartLifeStatus] = [
        .init(code: "switch_1", value: .bool(false)), .init(code: "countdown_1", value: .number(0)),
        .init(code: "add_ele", value: .number(750))
    ]
    var commands: [(String, SmartLifePlugCommand)] = []
    var writesFail = false
    var writeGate: PlugGate?
    var dayGate: PlugGate?
    var historyCalls: [String] = []
    var days = ["20240201": 2.5, "20240202": 0.0]
    var months = ["202402": 4.0]
    var historyFails = false
    var reads = 0

    func devices() async throws -> [SmartLifeDevice] { list }
    func specifications(id: String) async throws -> [SmartLifeSpecification] { [] }
    func status(id: String) async throws -> [SmartLifeStatus] {
        reads += 1
        return readings
    }
    func plugSchema(id: String) async throws -> SmartLifePlugSchema {
        SmartLifePlugSchema(status: [.init(code: "add_ele", values: #"{"scale":3,"unit":"kWh"}"#)], functions: [
            .init(code: "switch_1", type: "Boolean"),
            .init(code: "countdown_1", type: "Integer", values: #"{"min":0,"max":86400,"step":1,"unit":"s"}"#)
        ])
    }
    func sendPlug(id: String, command: SmartLifePlugCommand) async throws {
        commands.append((id, command))
        await writeGate?.pause()
        if writesFail { throw URLError(.timedOut) }
    }
    func plugEnergy(id: String, period: SmartLifeEnergyPeriod, start: String, end: String) async throws -> [String: Double] {
        historyCalls.append("\(id)/\(start)/\(end)")
        if historyFails { throw URLError(.notConnectedToInternet) }
        if period == .day { await dayGate?.pause() }
        return period == .day ? days : months
    }
}

final class SmartLifePlugStoreTests: XCTestCase {
    private typealias Snapshot = SmartLifeEnergySnapshot
    private let account = SmartLifeAccount(region: .centralEurope, clientID: "test", secret: "demo", uid: "first")
    private let other = SmartLifeAccount(region: .centralEurope, clientID: "test", secret: "demo", uid: "second")
    private let turnOn = SmartLifePlugCommand(code: "switch_1", value: .bool(true))

    private func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        Snapshot.calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    func testRussianTariffParsingAndPresentation() {
        XCTAssertEqual(Snapshot.parseTariff(" 6,1250\n"), 6.125)
        XCTAssertEqual(Snapshot.parseTariff("0"), 0)
        XCTAssertEqual(Snapshot.parseTariff("9.01"), 9.01)
        for value in ["", "-1", "3,2.1", "1,", ".9", "2e5", "NaN", "1,00001", "1234567", "3 ₽"] {
            XCTAssertNil(Snapshot.parseTariff(value), value)
        }
        XCTAssertEqual(Snapshot.kWh(0.625), "0,625 кВт·ч")
        XCTAssertEqual(Snapshot.rubles(6.125 * 4), "24,50 ₽")
    }

    func testSocketUsesItsOwnMeterScaleAndPrimaryChannel() {
        var state = SmartLifePlugState()
        state.values = [
            .init(code: "switch_2", value: .bool(true)), .init(code: "switch_1", value: .bool(false)),
            .init(code: "countdown_1", value: .number(65)), .init(code: "cur_voltage", value: .number(2295)),
            .init(code: "cur_current", value: .number(1525)), .init(code: "cur_power", value: .string("3500")),
            .init(code: "add_ele", value: .number(625))
        ]
        XCTAssertNil(state.toggle)
        XCTAssertEqual(state.meter("cur_power"), "—")
        state.schema = SmartLifePlugSchema(status: [
            .init(code: "cur_power", values: #"{"scale":1,"unit":"W"}"#),
            .init(code: "cur_voltage", values: #"{"scale":"1","unit":"V"}"#),
            .init(code: "cur_current", values: #"{"scale":0,"unit":"mA"}"#),
            .init(code: "add_ele", values: #"{"scale":3}"#)
        ], functions: [.init(code: "switch_1", type: "Boolean")])
        XCTAssertEqual(state.toggle, turnOn)
        XCTAssertEqual(state.timerCode, "countdown_1")
        XCTAssertEqual(state.seconds("countdown_1"), 65)
        XCTAssertEqual(SmartLifePlugState.duration(65), "00:01:05")
        XCTAssertEqual(SmartLifePlugState.duration(0), "Не активен")
        XCTAssertEqual(state.meter("cur_power"), "350,0 Вт")
        XCTAssertEqual(state.meter("cur_voltage"), "229,5 В")
        XCTAssertEqual(state.meter("cur_current"), "1,525 А")
        XCTAssertEqual(state.meter("add_ele"), "0,625 кВт·ч")
        state.values.removeAll { $0.code == "switch_1" }
        XCTAssertNil(state.relay)
        XCTAssertNil(state.toggle)
        XCTAssertNil(state.timerCode)
    }

    func testMissingDayNeverBecomesZeroAndOfficialTotalsAreNotAddedTwice() {
        let february = date(2024, 2, 1)
        let march = date(2024, 3, 3)
        var snapshot = Snapshot()
        for index in 1...28 { snapshot.days[Snapshot.key(date(2024, 2, index), period: .day)] = 1 }
        XCTAssertNil(snapshot.monthTotal(february, today: march))
        snapshot.days["20240229"] = 0
        XCTAssertEqual(snapshot.monthTotal(february, today: march), 28)
        snapshot.months["202402"] = 31.5
        XCTAssertEqual(snapshot.monthTotal(february, today: march), 31.5)
        snapshot.days["20240301"] = 2
        snapshot.days["20240302"] = 3
        XCTAssertNil(snapshot.monthTotal(march, today: march))
        snapshot.days["20240303"] = 0.25
        XCTAssertEqual(snapshot.monthTotal(march, today: march), 5.25)
        XCTAssertNil(snapshot.monthTotal(date(2024, 4, 1), today: march))
        XCTAssertEqual(Snapshot.key(date(2023, 12, 31), period: .month), "202312")
        XCTAssertEqual(Snapshot.key(date(2024, 1, 1), period: .day), "20240101")
    }

    @MainActor func testHistoryReplacesBucketsWithoutBillingLastReportAgain() async throws {
        let suite = "test.plug.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = PlugTestClient()
        let store = SmartLifeStore(vault: PlugTestVault()) { _ in client }
        store.plugDefaults = defaults
        _ = await store.connect(account)
        let month = date(2024, 2, 1)
        XCTAssertTrue(store.setTariff(id: "left", text: "6,125"))
        await store.readPlug(id: "left")
        await store.loadEnergy(id: "left", month: month, force: false)
        await store.loadEnergy(id: "left", month: month, force: false)
        XCTAssertEqual(client.historyCalls, ["left/20240201/20240229", "left/202401/202412"])
        await store.loadEnergy(id: "left", month: month, force: true)
        let snapshot = store.energySnapshot(id: "left")
        let monthly = try XCTUnwrap(snapshot.monthTotal(month, today: date(2024, 3, 1)))
        let rate = try XCTUnwrap(snapshot.tariff)
        XCTAssertEqual(monthly * rate, 24.5)
        XCTAssertEqual(snapshot.days["20240201"], 2.5)
        XCTAssertEqual(snapshot.days["20240202"], 0)
        XCTAssertNil(snapshot.days["20240203"])
        XCTAssertNil(snapshot.issue)
        client.days = ["20240201": 1.5]
        await store.loadEnergy(id: "left", month: month, force: true)
        XCTAssertEqual(store.energySnapshot(id: "left").days, ["20240201": 1.5])
        client.historyFails = true
        await store.loadEnergy(id: "left", month: month, force: true)
        XCTAssertEqual(store.energySnapshot(id: "left").days, ["20240201": 1.5])
        XCTAssertNotNil(store.energySnapshot(id: "left").issue)
        XCTAssertFalse(store.energySnapshot(id: "left").loading)
    }

    @MainActor func testTariffPersistsPerDeviceAndStopsAtAccountBoundary() async throws {
        let suite = "test.plug.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = PlugTestClient()
        let vault = PlugTestVault()
        let store = SmartLifeStore(vault: vault) { _ in client }
        store.plugDefaults = defaults
        _ = await store.connect(account)
        XCTAssertTrue(store.setTariff(id: "left", text: "7,82"))
        XCTAssertTrue(store.setTariff(id: "right", text: "4"))
        XCTAssertFalse(store.setTariff(id: "left", text: "4,2,1"))
        XCTAssertFalse(store.setTariff(id: "missing", text: "3"))
        let restored = SmartLifeStore(vault: vault) { _ in client }
        restored.plugDefaults = defaults
        restored.restore()
        XCTAssertEqual(restored.energySnapshot(id: "left").tariff, 7.82)
        XCTAssertEqual(restored.energySnapshot(id: "right").tariff, 4)
        XCTAssertTrue(restored.setTariff(id: "right", text: ""))
        XCTAssertNil(restored.energySnapshot(id: "right").tariff)
        let previous = restored.plugNamespace
        _ = await restored.connect(other)
        XCTAssertNotEqual(restored.plugNamespace, previous)
        XCTAssertNil(restored.energySnapshot(id: "left").tariff)
    }

    @MainActor func testCommandIsSingleFlightAndOnlyConfirmedByStatus() async {
        let client = PlugTestClient()
        let store = SmartLifeStore(vault: PlugTestVault()) { _ in client }
        _ = await store.connect(account)
        XCTAssertFalse(store.canControlPlug("left"))
        await store.readPlug(id: "left")
        let gate = PlugGate()
        client.writeGate = gate
        let pending = Task { await store.applyPlug(id: "left", command: turnOn) }
        await fulfillment(of: [gate.started], timeout: 3)
        XCTAssertFalse(store.canControlPlug("left"))
        XCTAssertEqual(store.plugState("left").relay, false)
        let repeated = await store.applyPlug(id: "left", command: turnOn)
        XCTAssertFalse(repeated)
        client.readings[0] = .init(code: "switch_1", value: .bool(true))
        gate.release()
        let confirmed = await pending.value
        XCTAssertTrue(confirmed)
        XCTAssertEqual(client.commands.map { $0.0 }, ["left"])
        XCTAssertEqual(client.commands.map { $0.1 }, [turnOn])
        XCTAssertEqual(store.plugState("left").relay, true)
        XCTAssertFalse(store.plugState("left").saving)
        XCTAssertNil(store.plugState("left").commandIssue)
        client.readings[1] = .init(code: "countdown_1", value: .number(59))
        let timer = SmartLifePlugCommand(code: "countdown_1", value: .number(60))
        let accepted = await store.applyPlug(id: "left", command: timer)
        XCTAssertTrue(accepted)
        XCTAssertEqual(store.plugState("left").seconds("countdown_1"), 59)
    }

    @MainActor func testTimedOutWriteIsNotReplayedAndOfflineOrStaleCommandsAreRejected() async {
        let client = PlugTestClient()
        let store = SmartLifeStore(vault: PlugTestVault()) { _ in client }
        _ = await store.connect(account)
        await store.readPlug(id: "left")
        client.writesFail = true
        let failed = await store.applyPlug(id: "left", command: turnOn)
        XCTAssertFalse(failed)
        XCTAssertEqual(client.commands.count, 1)
        XCTAssertEqual(client.reads, 2)
        XCTAssertEqual(store.plugState("left").relay, false)
        XCTAssertNotNil(store.plugState("left").commandIssue)
        XCTAssertFalse(store.plugState("left").saving)
        await store.readPlug(id: "left", force: true)
        store.plugs["left"]?.received = Date().addingTimeInterval(-3600)
        let stale = await store.applyPlug(id: "left", command: turnOn)
        XCTAssertFalse(stale)
        client.list = [.init(id: "left", name: "Розетка", category: "cz", online: false, productName: nil, status: [])]
        await store.refresh(force: true)
        await store.readPlug(id: "left", force: true)
        let offline = await store.applyPlug(id: "left", command: turnOn)
        XCTAssertFalse(offline)
        XCTAssertEqual(client.commands.count, 1)
    }

    @MainActor func testCloudAcceptanceDoesNotReplaceDeviceConfirmation() async {
        let client = PlugTestClient()
        let store = SmartLifeStore(vault: PlugTestVault()) { _ in client }
        _ = await store.connect(account)
        await store.readPlug(id: "right")
        // The transport accepts the request, but all subsequent reads still say "off".
        let confirmed = await store.applyPlug(id: "right", command: turnOn)
        XCTAssertFalse(confirmed)
        XCTAssertEqual(client.commands.map { $0.0 }, ["right"])
        XCTAssertGreaterThan(client.reads, 1)
        XCTAssertEqual(store.plugState("right").relay, false)
        XCTAssertNotNil(store.plugState("right").commandIssue)
        XCTAssertFalse(store.plugState("right").saving)
    }

    @MainActor func testDelayedResultsCannotCrossAccountsOrResurrectRemovedSockets() async throws {
        let suite = "test.plug.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = PlugTestClient()
        let new = PlugTestClient()
        let store = SmartLifeStore(vault: PlugTestVault()) { $0.uid == "first" ? old : new }
        store.plugDefaults = defaults
        _ = await store.connect(account)
        await store.readPlug(id: "left")
        let month = date(2024, 2, 1)
        let write = PlugGate()
        let history = PlugGate()
        old.writeGate = write
        old.dayGate = history
        let sending = Task { await store.applyPlug(id: "left", command: turnOn) }
        let fetching = Task { await store.loadEnergy(id: "left", month: month, force: true) }
        await fulfillment(of: [write.started, history.started], timeout: 3)
        _ = await store.connect(other)
        new.days = ["20240201": 8.5]
        await store.readPlug(id: "left")
        await store.loadEnergy(id: "left", month: month, force: true)
        write.release()
        history.release()
        let sent = await sending.value
        await fetching.value
        XCTAssertFalse(sent)
        XCTAssertEqual(store.energySnapshot(id: "left").days, new.days)
        XCTAssertEqual(old.historyCalls.count, 1)
        XCTAssertTrue(new.commands.isEmpty)
        XCTAssertFalse(store.plugState("left").saving)
        let removal = PlugGate()
        new.dayGate = removal
        let pending = Task { await store.loadEnergy(id: "left", month: month, force: true) }
        await fulfillment(of: [removal.started], timeout: 3)
        new.list.removeAll { $0.id == "left" }
        await store.refresh(force: true)
        removal.release()
        await pending.value
        XCTAssertNil(store.socket("left"))
        XCTAssertNil(store.plugs["left"])
        XCTAssertNil(store.energy["left"])
        XCTAssertNotNil(store.socket("right"))
        XCTAssertFalse(store.canControlPlug("left"))
    }

    func testTariffBeforeEnergyAndFallbackDoNotDoubleBill() {
        var energy = Snapshot()
        let key = "20250303"
        energy.tariff = 5
        XCTAssertEqual(energy.priceText(day: key, watts: 1200), "6,00 ₽/ч")
        XCTAssertEqual(energy.priceText(day: key, watts: nil), "5 ₽/кВт·ч")
        energy.estimates[key] = 0.02
        energy.coverage[key] = 60
        XCTAssertEqual(energy.priceText(day: key, watts: 1200), "≈ 0,10 ₽")
        XCTAssertEqual(energy.monthTotal(date(2025, 3, 3), today: date(2025, 3, 4)), 0.02)
        XCTAssertNotNil(energy.estimateLabel("202503"))
        energy.days[key] = 0
        XCTAssertEqual(energy.priceText(day: key, watts: 1200), "0,00 ₽")
        XCTAssertNil(energy.estimateLabel(key))
        energy.months["202503"] = 0.5
        XCTAssertNil(energy.estimateLabel("202503"))
        XCTAssertEqual(energy.monthTotal(date(2025, 3, 3), today: date(2025, 3, 4)), 0.5)
    }

    func testCredentialsOnlyInBackgroundRegistration() throws {
        for action in [PlugArchiveRequest.Action.history, .sample, .forget, .disable, .enable] {
            let item = PlugArchiveRequest(action, account: account, id: "socket-id", year: 2026,
                                          allowBackground: action != .enable, watts: 175, increment: 0.3)
            let data = try JSONEncoder().encode(item)
            let text = String(decoding: data, as: UTF8.self)
            for value in ["secret", "demo", "socket-id", "clientID", "first"] {
                XCTAssertFalse(text.contains(value))
            }
            XCTAssertEqual(item.meter.count, 64)
            XCTAssertNotEqual(item.scope, PlugArchiveRequest(.history, account: other, id: "socket-id", year: 2026).scope)
        }
        let allowed = PlugArchiveRequest(.enable, account: account, id: "socket-id", year: 2026, allowBackground: true)
        XCTAssertEqual(allowed.tuya?.deviceID, "socket-id")
        XCTAssertEqual(allowed.tuya?.secret, account.secret)
    }

    @MainActor func testDisablingArchiveKeepsTariffAndLocalHistory() async throws {
        let suite = "test.plug.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = PlugTestClient()
        let store = SmartLifeStore(vault: PlugTestVault()) { _ in client }
        store.plugDefaults = defaults
        _ = await store.connect(account)
        XCTAssertEqual(store.liveInterval("left"), 5)
        await store.liveRead(id: "left")
        await store.liveRead(id: "left")
        XCTAssertEqual(client.reads, 1)
        XCTAssertEqual(store.liveWatts("left"), 0)
        XCTAssertTrue(store.setTariff(id: "left", text: "5,45"))
        let stamp = date(2025, 3, 3)
        let meter = try XCTUnwrap(store.localMeter(id: "left"))
        defaults.removeObject(forKey: meter.key)
        meter.sample(at: stamp, watts: 1200)
        meter.sample(at: stamp.addingTimeInterval(30), watts: 1200)
        var calls: [PlugArchiveRequest.Action] = []
        store.archiveClient = PlugArchiveClient { request in
            calls.append(request.action)
            return PlugArchiveResponse(enabled: request.action != .disable, background: false,
                                       days: ["20250303": 1.5], seconds: ["20250303": 3600], code: nil)
        }
        await store.syncArchive(id: "left", action: .history, date: stamp)
        XCTAssertTrue(calls.isEmpty)
        await store.syncArchive(id: "left", action: .enable, date: stamp)
        await store.syncArchive(id: "left", action: .history, date: stamp)
        XCTAssertTrue(store.archives("left"))
        XCTAssertFalse(store.archives("right"))
        XCTAssertEqual(store.energySnapshot(id: "left").dayTotal("20250303"), 1.5)
        await store.syncArchive(id: "left", action: .disable, date: stamp)
        XCTAssertEqual(calls, [.enable, .history, .disable])
        XCTAssertFalse(store.archives("left"))
        XCTAssertEqual(store.energySnapshot(id: "left").tariff, 5.45)
        XCTAssertEqual(store.energySnapshot(id: "left").dayTotal("20250303"), 0.01)
    }

    @MainActor func testAutoRegistersPlugAndClimateSensorOnceAndRetainsControls() async throws {
        let suite = "test.plug.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = PlugTestClient()
        client.list = Array(client.list.prefix(1)) + [
            .init(id: "sensor", name: "Датчик", category: "wsdcg", online: true, productName: nil, status: []),
            .init(id: "door", name: "Дверь", category: "mcs", online: true, productName: nil, status: [])
        ]
        let store = SmartLifeStore(vault: PlugTestVault()) { _ in client }
        store.plugDefaults = defaults
        store.automaticMetering = true
        var sent = [PlugArchiveRequest]()
        store.archiveClient = PlugArchiveClient { request in
            sent.append(request)
            return PlugArchiveResponse(enabled: true, background: true, days: [:], seconds: [:], code: nil)
        }
        _ = await store.connect(account)
        await store.registration?.value
        await store.refresh(force: true)
        await store.registration?.value
        XCTAssertEqual(sent.compactMap { $0.tuya?.deviceID }, ["left", "sensor"])
        XCTAssertEqual(sent.filter { $0.climate }.compactMap { $0.tuya?.deviceID }, ["sensor"])
        XCTAssertTrue(store.energySnapshot(id: "left").background)
        XCTAssertTrue(store.archives("sensor"))
        XCTAssertTrue(store.sensorArchives["sensor"]?.background == true)
        XCTAssertFalse(store.archives("door"))
        XCTAssertNil(store.energy["sensor"])
        await store.liveRead(id: "left")
        XCTAssertTrue(store.canControlPlug("left"))
        XCTAssertNotNil(store.plugState("left").toggle)
        XCTAssertTrue(client.commands.isEmpty)
        try await store.forgetArchives()
        XCTAssertTrue(store.disconnect())
    }

    func testClimateRequestsCarryOnlyTheSelectedMeasurementFields() throws {
        let sample = PlugArchiveRequest(.sample, account: account, id: "room", year: 2026,
            allowBackground: true, climate: true, temperature: -4.9, humidity: nil)
        let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sample)) as? [String: Any]
        XCTAssertEqual(fields?["kind"] as? String, "climate")
        XCTAssertEqual(fields?["temperature"] as? Double, -4.9)
        XCTAssertTrue(fields?["humidity"] is NSNull)
        for key in ["watts", "increment", "tuya", "endingAt"] { XCTAssertNil(fields?[key]) }
        let plug = PlugArchiveRequest(.history, account: account, id: "plug", year: 2026)
        let legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(plug)) as? [String: Any]
        XCTAssertNil(legacy?["kind"])
        XCTAssertEqual(plug.scope, sample.scope)
        XCTAssertNotEqual(plug.meter, sample.meter)
    }

    @MainActor func testSensorDayFiltersByDateKeepsGapsAndSeparatesDevices() async throws {
        let suite = "test.sensor.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let client = PlugTestClient()
        client.list = ["room", "other"].map {
            SmartLifeDevice(id: $0, name: "Датчик", category: "wsdcgq", online: true, productName: nil, status: [])
        }
        let store = SmartLifeStore(vault: PlugTestVault()) { _ in client }
        store.plugDefaults = defaults
        var sent = [PlugArchiveRequest]()
        let end = 1_700_000_000
        store.archiveClient = PlugArchiveClient { request in
            sent.append(request)
            var reply = PlugArchiveResponse(enabled: true, background: true, days: [:], seconds: [:], code: nil)
            reply.points = [
                SensorArchivePoint(at: end - 86_400, temperature: 99, humidity: 1),
                SensorArchivePoint(at: end, temperature: -2, humidity: 40),
                SensorArchivePoint(at: end - 200, temperature: nil, humidity: nil),
                SensorArchivePoint(at: end - 300, temperature: 0, humidity: 0),
                SensorArchivePoint(at: end + 1, temperature: 99, humidity: 100)
            ]
            return reply
        }
        _ = await store.connect(account)
        await store.syncArchive(id: "room", action: .enable, background: true)
        let date = Date(timeIntervalSince1970: TimeInterval(end))
        let report = await store.sensorHistory(id: "room", endingAt: date, startingAt: date.addingTimeInterval(-86_399))
        XCTAssertEqual(sent.last?.endingAt, end)
        XCTAssertNil(sent.last?.tuya)
        XCTAssertTrue(report.background)
        XCTAssertEqual(report.points.map(\.at), [end - 300, end - 200, end])
        XCTAssertEqual(report.points.map(\.temperature), [0, nil, -2])
        XCTAssertEqual(report.points.map(\.humidity), [0, nil, 40])
        let other = await store.sensorHistory(id: "other", endingAt: date)
        XCTAssertTrue(other.points.isEmpty)
        XCTAssertEqual(sent.count, 2)
        _ = await store.sensorHistory(id: "room", endingAt: date, startingAt: date.addingTimeInterval(-89_999))
        XCTAssertEqual(sent.suffix(2).compactMap(\.endingAt), [end, end - 86_401])
        try await store.forgetArchives()
        XCTAssertTrue(store.sensorArchives.isEmpty)
        XCTAssertFalse(store.hasArchives)
    }

    func testKnownOfflineIsExplicitGapNotZero() throws {
        let item = PlugArchiveRequest(.sample, account: account, id: "socket", year: 2026)
        let fields = try JSONSerialization.jsonObject(with: JSONEncoder().encode(item)) as? [String: Any]
        XCTAssertTrue(fields?["watts"] is NSNull)
        XCTAssertNil(fields?["tuya"])
    }
}
