import XCTest
@testable import Heater

final class MeasurementHistoryTests: XCTestCase {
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
}
