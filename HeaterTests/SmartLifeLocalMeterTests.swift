import Foundation
import XCTest
@testable import Heater

final class SmartLifeLocalMeterTests: XCTestCase {
    private let suite = "test.local-meter.\(UUID().uuidString)"
    private var start: Date {
        SmartLifeEnergySnapshot.calendar.date(from: DateComponents(year: 2025, month: 1, day: 1))!
    }

    private func meter(_ key: String = "first") -> SmartLifeLocalMeter {
        SmartLifeLocalMeter(defaults: UserDefaults(suiteName: suite)!, key: key)
    }

    override func tearDown() {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testFractionalSamplesSurviveRestartAndDoNotMixSockets() throws {
        let first = meter()
        first.sample(at: start, watts: 900)
        XCTAssertTrue(first.history().days.isEmpty)
        for i in 1...8 {
            meter().sample(at: start.addingTimeInterval(Double(i) / 8), watts: 900)
        }
        let history = first.history()
        XCTAssertEqual(history.seconds, ["20250101": 1])
        XCTAssertEqual(try XCTUnwrap(history.days["20250101"]), 0.00025, accuracy: 1e-12)
        XCTAssertTrue(meter("second").history().days.isEmpty)
    }

    func testLinearlyChangingLoadCrossesLocalMidnight() throws {
        let meter = self.meter()
        meter.sample(at: start.addingTimeInterval(-10), watts: 0)
        meter.sample(at: start.addingTimeInterval(10), watts: 3600)
        let history = meter.history()
        XCTAssertEqual(history.seconds, ["20241231": 10, "20250101": 10])
        XCTAssertEqual(try XCTUnwrap(history.days["20241231"]), 0.0025, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(history.days["20250101"]), 0.0075, accuracy: 1e-12)
    }

    func testDuplicateLateOfflineAndInvalidSamplesAreNotBilled() throws {
        let meter = self.meter()
        func add(_ offset: Double, _ watts: Double?) {
            meter.sample(at: start.addingTimeInterval(offset), watts: watts)
        }
        add(0, 1200)
        add(0, 8000)
        add(-1, 2000)
        add(30, 1200)
        add(60.25, 1200)
        add(61, nil)
        add(60.5, 1200)
        add(62, 1200)
        add(63, .nan)
        add(64, 1200)
        add(65, -1)
        add(66, 1200)
        add(67, .infinity)
        add(68, 0)
        add(70, 0)
        let history = meter.history()
        XCTAssertEqual(history.seconds, ["20250101": 32])
        XCTAssertEqual(try XCTUnwrap(history.days["20250101"]), 0.01, accuracy: 1e-12)
    }

    func testMetadataScaleAndUnitsDriveNumericReadings() throws {
        var state = SmartLifePlugState()
        state.values = [.init(code: "cur_power", value: .string("14986")),
                        .init(code: "add_ele", value: .number(251))]
        XCTAssertNil(state.watts)
        XCTAssertNil(state.incrementKWh)
        state.schema = SmartLifePlugSchema(status: [
            .init(code: "cur_power", values: #"{"scale":"1","unit":" Вт "}"#),
            .init(code: "add_ele", values: #"{"scale":0,"unit":"Wh"}"#)
        ], functions: [])
        XCTAssertEqual(state.watts, 1498.6)
        XCTAssertEqual(state.incrementKWh, 0.251)
        state.schema = SmartLifePlugSchema(status: [
            .init(code: "cur_power", values: #"{"scale":1}"#),
            .init(code: "add_ele", values: #"{"scale":3}"#)
        ], functions: [])
        XCTAssertEqual(state.watts, 1498.6)
        XCTAssertEqual(state.incrementKWh, 0.251)
        state.schema = SmartLifePlugSchema(status: [
            .init(code: "cur_power", values: #"{"scale":1,"unit":"VA"}"#),
            .init(code: "add_ele", values: #"{"scale":-1,"unit":"kWh"}"#)
        ], functions: [])
        XCTAssertNil(state.watts)
        XCTAssertNil(state.incrementKWh)
    }

    func testOffRelayDoesNotZeroOtherChannelsAndReportIsNotRepeated() throws {
        var state = SmartLifePlugState()
        state.values = [.init(code: "switch_1", value: .bool(false)),
                        .init(code: "cur_power", value: .number(1200)),
                        .init(code: "add_ele", value: .number(700))]
        state.schema = SmartLifePlugSchema(status: [
            .init(code: "cur_power", values: #"{"scale":0,"unit":"W"}"#),
            .init(code: "add_ele", values: #"{"scale":3,"unit":"кВт·ч"}"#)
        ], functions: [])
        XCTAssertEqual(state.watts, 0)
        state.values.append(.init(code: "switch_2", value: .bool(true)))
        XCTAssertEqual(state.watts, 1200)
        let meter = self.meter()
        for i in 0...3 {
            XCTAssertEqual(state.incrementKWh, 0.7)
            meter.sample(at: start.addingTimeInterval(Double(i) * 10), watts: state.watts)
        }
        XCTAssertEqual(try XCTUnwrap(meter.history().days["20250101"]), 0.01, accuracy: 1e-12)
    }
}
