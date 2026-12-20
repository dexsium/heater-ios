import XCTest
@testable import Heater

final class MeasurementHistoryTests: XCTestCase {
    func testFrostNeedsANegativeDisplayedTemperatureFromController() {
        func dial(_ t: Double?) -> DashboardClimate {
            DashboardClimate(controller: t.map { ControllerClimate(temperature: $0, humidity: 22, ageMs: 0) }, room: -12)
        }
        XCTAssertFalse(dial(nil).showsFrost)
        XCTAssertFalse(dial(0).showsFrost)
        XCTAssertFalse(dial(-0.01).showsFrost)
        XCTAssertTrue(dial(-0.1).showsFrost)
        XCTAssertTrue(dial(-40).showsFrost)
    }

    func testDialTransitionsAndMissing() {
        XCTAssertEqual(DialColors(-30).cool, 1)
        XCTAssertEqual(DialColors(15.99).cool, 1)
        XCTAssertEqual(DialColors(18).comfortable, 0.5)
        XCTAssertEqual(DialColors(20).comfortable, 1)
        XCTAssertEqual(DialColors(23.7).comfortable, 1)
        XCTAssertEqual(DialColors(25.2).warm, 0.3, accuracy: 0.0001)
        XCTAssertEqual(DialColors(29).warm, 1)
        XCTAssertEqual(DialColors(nil).comfortable, 0)
        XCTAssertEqual(DialColors(nil), DialColors(.nan))
    }

    private func sensor(_ t: Double, _ h: Double, _ age: Int) throws -> SHT31Sample {
        try JSONDecoder().decode(SHT31Sample.self, from:
            Data(#"{"temperature":\#(t),"humidity":\#(h),"ageMs":\#(age)}"#.utf8))
    }

    func testStoreAfterReopeningAcrossMidnight() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let first = UUID(), second = UUID()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Omsk"))
        let day = try XCTUnwrap(calendar.dateInterval(of: .day, for: Date()))
        let start = day.start
        let store = MeasurementStore(root: root)
        await store.record(try sensor(-2, 48, 0), device: first, received: start.addingTimeInterval(-2))
        await store.record(try sensor(-2, 48, 2000), device: first, received: start)
        await store.record(try sensor(-2, 48, 0), device: first, received: start.addingTimeInterval(1))
        await store.record(try sensor(-2, 48, 0), device: first, received: start.addingTimeInterval(4))
        await store.record(try sensor(0, 0, 15_000), device: first, received: start.addingTimeInterval(7))
        await store.record(try sensor(-41, 101, 0), device: first, received: start.addingTimeInterval(10))
        await store.record(try sensor(23, 0, 0), device: second, received: start)
        await store.record(try sensor(25, 100, 0), device: second, received: day.end)
        let reopened = MeasurementStore(root: root)
        let a = try await reopened.load(first, day: day)
        let b = try await reopened.load(second, day: day)
        let empty = try await reopened.load(UUID(), day: day)
        XCTAssertEqual(a.map(\.temperature), [-2, -2])
        XCTAssertEqual(a.first?.time, start.addingTimeInterval(1))
        XCTAssertEqual(b.map(\.humidity), [0])
        XCTAssertTrue(empty.isEmpty)
    }

    func testPartialCloudSampleIsHistoryOnly() throws {
        let data = Data(#"{"online":true,"state":"OFF","ambient":18,"case":130,"sht31":{"temperature":-1.5,"ageMs":20}}"#.utf8)
        let status = try JSONDecoder().decode(CloudDeviceStatus.self, from: data).onlineReading()
        XCTAssertNil(status.controllerClimate)
        XCTAssertEqual(status.sht31?.temperature, -1.5)
        XCTAssertNil(status.sht31?.humidity)
    }

    func testDayAtThreeSecondCadencePreservesPeaksAndSelection() {
        let midnight = Date(timeIntervalSince1970: 0)
        var rows = [SensorReading]()
        for i in 0..<28800 {
            let t = i == 1081 ? -12.3 : (i == 1084 ? 29.7 : 17.0)
            rows.append(SensorReading(time: midnight.addingTimeInterval(Double(i) * 3),
                                      temperature: t, humidity: 45))
        }
        let day = MeasurementDay(rows, day: DateInterval(start: midnight, duration: 86400))
        XCTAssertLessThanOrEqual(day.temperature.points.count, 410 * 4)
        XCTAssertEqual(day.temperature.points.map(\.y).min(), -12.3)
        XCTAssertEqual(day.temperature.points.map(\.y).max(), 29.7)
        XCTAssertEqual(day.nearest(midnight.addingTimeInterval(3 * 1337 + 0.4)), 1337)
    }

    func testBothFractionalExtremesStayInBounds() {
        let start = Date()
        let data = MeasurementDay([
            SensorReading(time: start, temperature: 0, humidity: nil),
            SensorReading(time: start.addingTimeInterval(3), temperature: 2.4, humidity: nil)
        ], day: DateInterval(start: start, duration: 86400))
        XCTAssertLessThanOrEqual(data.temperature.ticks[0], 0)
        XCTAssertGreaterThanOrEqual(data.temperature.ticks[3], 2.4)
        XCTAssertNil(data.humidity.limits)
    }

    func testSpringClockChangeGapsAndNearest() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        let date = try XCTUnwrap(calendar.date(from: DateComponents(year: 2025, month: 3, day: 30)))
        let interval = try XCTUnwrap(calendar.dateInterval(of: .day, for: date))
        XCTAssertEqual(interval.duration, 23 * 3600)
        let day = MeasurementDay([
            SensorReading(time: date, temperature: -2, humidity: 33),
            SensorReading(time: date.addingTimeInterval(3), temperature: 4, humidity: nil),
            SensorReading(time: date.addingTimeInterval(6), temperature: 2, humidity: 38),
            SensorReading(time: date.addingTimeInterval(3600), temperature: nil, humidity: 40)
        ], day: interval)
        XCTAssertEqual(day.temperature.limits, -2.0...4.0)
        XCTAssertEqual(day.temperature.points.map(\.segment), [1,1,1])
        XCTAssertEqual(day.humidity.points.map(\.segment), [1,2,3])
        XCTAssertEqual(day.humidity.points.last?.x ?? 0, 1.0 / 23, accuracy: 0.000001)
        XCTAssertEqual(day.nearest(date.addingTimeInterval(4)), 1)
        XCTAssertEqual(day.nearest(date.addingTimeInterval(1900)), 3)
        XCTAssertNil(MeasurementDay([], day: interval).nearest(date))
    }

    private let series = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
    private let startMS: Int64 = 1_800_000_000_000
    private var day: DateInterval {
        DateInterval(start: Date(timeIntervalSince1970: Double(startMS) / 1000), duration: 86400)
    }

    func testNewPhoneBackfillThenOnlyNewCloudSamples() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let device = UUID(), second = UUID()
        let store = MeasurementStore(root: root)
        var requests = [MeasurementRequest]()
        let newest = MeasurementPage(series: series, first: 3, latest: 4,
            rows: [[startMS+6000, -125, 3750], [startMS+9000, 0, 10000]])
        let first = MeasurementPage(series: series, first: 1, latest: 4,
            rows: [[startMS, -275, 0], [startMS+3000, -275, 0]])
        // A LAN sample overlaps the cloud. Another was taken without internet.
        await store.record(try sensor(-1.25, 37.5, 2500), device: device, received: day.start.addingTimeInterval(8.8))
        await store.record(try sensor(5, 62, 0), device: device, received: day.start.addingTimeInterval(220))
        try await store.synchronize(device) { request in
            requests.append(request)
            if request == .newest { return newest }
            guard request == .before(3) else { throw URLError(.badServerResponse) }
            return first
        }
        XCTAssertEqual(requests, [.newest, .before(3)])
        let reopened = MeasurementStore(root: root)
        try await reopened.synchronize(device) { request in
            XCTAssertEqual(request, .after(4))
            return MeasurementPage(series: self.series, first: 5, latest: 5,
                                   rows: [[self.startMS+12000, 150, 3840]])
        }
        let sample = try await reopened.snapshot(device, day: day)
        XCTAssertEqual(sample.rows.map(\.temperature), [-2.75, -2.75, -1.25, 0, 1.5, 5])
        XCTAssertEqual(sample.rows.map(\.humidity), [0, 0, 37.5, 100, 38.4, 62])
        XCTAssertEqual(sample.rows[2].time, day.start.addingTimeInterval(6))
        XCTAssertEqual(sample.temperature.points.last?.segment, 2)
        let missing = try await reopened.load(second, day: day)
        XCTAssertTrue(missing.isEmpty)
        try await reopened.synchronize(device) { request in
            XCTAssertEqual(request, .after(5))
            return MeasurementPage(series: self.series, first: 0, latest: 5, rows: [])
        }
        let again = try await reopened.load(device, day: day)
        XCTAssertEqual(again, sample.rows)
    }

    func testInterruptedArchiveResumesWithoutSkippingANewArrival() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let device = UUID()
        let store = MeasurementStore(root: root)
        do {
            try await store.synchronize(device) { request in
                guard request == .newest else { throw URLError(.networkConnectionLost) }
                return MeasurementPage(series: self.series, first: 2, latest: 2,
                                       rows: [[self.startMS+3000, 2000, 4400]])
            }
            XCTFail("Interrupted transfer")
        } catch let error as URLError { XCTAssertEqual(error.code, .networkConnectionLost) }
        let reopened = MeasurementStore(root: root)
        let cached = try await reopened.load(device, day: day)
        XCTAssertEqual(cached.count, 1)
        var requests = [MeasurementRequest]()
        try await reopened.synchronize(device) { request in
            requests.append(request)
            switch request {
            case .after(2):
                return MeasurementPage(series: self.series, first: 3, latest: 3,
                                       rows: [[self.startMS+6000, 2100, 4000]])
            case .before(2):
                return MeasurementPage(series: self.series, first: 1, latest: 3,
                                       rows: [[self.startMS, 1900, 4500]])
            default: throw URLError(.badServerResponse)
            }
        }
        XCTAssertEqual(requests, [.after(2), .before(2)])
        let combined = try await reopened.load(device, day: day)
        XCTAssertEqual(combined.map(\.temperature), [19, 20, 21])
    }

    func testMalformedPageAndReplayNeverAdvanceCursor() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let device = UUID()
        let store = MeasurementStore(root: root)
        let encoded = Data(#"{"series":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","first":1,"latest":1,"rows":[[1800000000000,-125,0]]}"#.utf8)
        let first = try JSONDecoder().decode(MeasurementPage.self, from: encoded)
        try await store.synchronize(device) { _ in first }
        for bad in [first, MeasurementPage(series: series, first: 2, latest: 2, rows: [[startMS, 0, -1]]),
                    MeasurementPage(series: series, first: 3, latest: 3, rows: [[startMS, 0, 0]]),
                    MeasurementPage(series: series, first: 2, latest: 2, rows: [[]])] {
            do {
                try await store.synchronize(device) { request in
                    XCTAssertEqual(request, .after(1))
                    return bad
                }
                XCTFail("Invalid page")
            } catch {}
        }
        let rows = try await store.load(device, day: day)
        XCTAssertEqual(rows.map(\.temperature), [-1.25])
        XCTAssertTrue(MeasurementRequest.newest.query.isEmpty)
        XCTAssertEqual(MeasurementRequest.after(1).query, [URLQueryItem(name: "after", value: "1")])
        XCTAssertEqual(MeasurementRequest.before(8).query, [URLQueryItem(name: "before", value: "8")])
    }

    func testCrossMidnightAndRecreatedCloudArchive() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let device = UUID()
        let store = MeasurementStore(root: root)
        await store.record(try sensor(-2, 44, 2200), device: device, received: day.start.addingTimeInterval(1))
        try await store.synchronize(device) { _ in
            MeasurementPage(series: self.series, first: 1, latest: 1, rows: [[self.startMS-1100, -200, 4400]])
        }
        let updated = String(repeating: "b", count: 32)
        try await store.synchronize(device) { request in
            if request == .after(1) { return MeasurementPage(series: updated, first: 0, latest: 1, rows: []) }
            guard request == .newest else { throw URLError(.badServerResponse) }
            return MeasurementPage(series: updated, first: 1, latest: 1, rows: [[self.startMS+3000, 500, 5600]])
        }
        let old = try await store.load(device, day: DateInterval(start: day.start.addingTimeInterval(-86400), duration: 86400))
        let new = try await store.load(device, day: day)
        XCTAssertEqual(old.map(\.temperature), [-2])
        XCTAssertEqual(new.map(\.temperature), [5])
    }
}
