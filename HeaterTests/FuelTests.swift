import Foundation
import XCTest
@testable import Heater

final class FuelTests: XCTestCase {
    private func sample() throws -> FuelReport {
        let data = Data("""
            {"revision":4,"rates":{"H1":140,"H5":350},"price":7510,"capacity":5000,
             "balance":2050.5,"threshold":500,"low":false,"active":true,"uncertain":false,
             "autoUsed":false,"current":"H5","started":12345.5,"since":12300,
             "periods":{"day":{"seconds":90,"known":60,"ml":5,"pricedMl":3,"kopecks":20,
             "autoSeconds":30,"gaps":0}},"details":{}}
            """.utf8)
        return try JSONDecoder().decode(FuelReport.self, from: data)
    }

    func testHoursRemainCompatibleWithLegacyHistory() throws {
        let old = Data(#"{"seconds":610,"revision":0,"points":[],"events":[],"jobs":[]}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(HeaterActivity.self, from: old).hours)
        let data = Data("""
            {"seconds":4200,"revision":0,"points":[],"events":[],"jobs":[],
             "hours":{"legacy":600,"running":3600,"starts":3,"gaps":1,"stored":true,
             "at":1800000000,"milliseconds":{"H1":600000,"H3":1750000,"AUTO":1250000,
             "START":25000,"WARM":55000,"PURGE":20000}}}
            """.utf8)
        let activity = try JSONDecoder().decode(HeaterActivity.self, from: data)
        let hours = try XCTUnwrap(activity.hours)
        XCTAssertEqual(hours.running + hours.legacy, activity.seconds)
        XCTAssertEqual(hours.preparation, 80)
        XCTAssertEqual(hours.duration("H1"), "10 мин 0 с")
        XCTAssertEqual(hours.duration("H6"), "0 с")
        XCTAssertEqual(hours.starts, 3)
    }

    func testHoursCountEachPhaseOnceWithoutChangingFuelBuckets() throws {
        let data = Data("""
            {"seconds":90,"revision":0,"points":[],"events":[],"jobs":[],
             "hours":{"legacy":30,"running":60,"starts":1,"gaps":1,"stored":true,
             "at":1800000000,"journalSeconds":120,"awaitingStatus":true,
             "milliseconds":{"H1":20500,"H2":40000,"START":10500,"WARM":18000,"PURGE":34000}}}
            """.utf8)
        let hours = try XCTUnwrap(JSONDecoder().decode(HeaterActivity.self, from: data).hours)
        XCTAssertEqual(hours.measuredMilliseconds, 123000)
        XCTAssertEqual(hours.cycleSeconds, 273)
        XCTAssertEqual(hours.running, 60)
        XCTAssertEqual(hours.duration("WARM"), "18 с")
        XCTAssertEqual(hours.duration("PURGE"), "34 с")
        XCTAssertEqual(HeaterActivity.Hours.clock(3724), "1 ч 02 мин 04 с")
    }

    func testMeasuredRateAndRussianDecimalInput() {
        XCTAssertEqual(FuelNumbers.measuredRate(ml: "125", minutes: "30"), 250)
        XCTAssertEqual(FuelNumbers.measuredRate(ml: "52,5", minutes: "10.5"), 300)
        XCTAssertNil(FuelNumbers.measuredRate(ml: "1", minutes: "0"))
        XCTAssertNil(FuelNumbers.measuredRate(ml: "300", minutes: "-1"))
        XCTAssertEqual(FuelNumbers.format(0.12), "0,120")
        for bad in ["", "-0,1", "1,0.1", "NaN", "0,0011", "1e3", "10.001", "0"] {
            XCTAssertNil(FuelNumbers.parse(bad, range: 1...10000))
        }
    }

    func testPerLevelCalibrationAndIndependentAuto() throws {
        let report = try sample()
        var draft = FuelDraft(report: report, mode: .rates)
        for (offset, key) in FuelReport.levels.enumerated() {
            draft.rates[key] = "0,\(offset + 1)"
        }
        let rates = try XCTUnwrap(draft.change?.rates)
        XCTAssertEqual(rates.count, 6)
        for i in 1...6 { XCTAssertEqual(rates["H\(i)"], 100 * i) }
        draft.rates["H4"] = ""
        draft.rates["AUTO"] = "0,252"
        draft.rates["START"] = "0.32"
        XCTAssertNil(draft.change?.rates?["H4"])
        XCTAssertEqual(draft.change?.rates?["AUTO"], 252)
        XCTAssertEqual(draft.change?.rates?["START"], 320)
        draft.rates["H6"] = "-3"
        XCTAssertNil(draft.change)
    }

    func testTotalsTimeAndPartialCosts() throws {
        let report = try sample()
        let day = try XCTUnwrap(report.periods["day"])
        XCTAssertEqual(day.missing, 30)
        XCTAssertTrue(day.partial)
        XCTAssertTrue(day.partialPrice)
        XCTAssertEqual(try XCTUnwrap(day.average), 300, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(report.hoursLeft), 2050.5 / 350, accuracy: 0.001)
    }

    func testTankDoesNotOverwriteLiveBalanceOrExceedCapacity() throws {
        let report = try sample()
        var tank = FuelDraft(report: report, mode: .tank)
        tank.price = "70,05"
        let change = try XCTUnwrap(tank.change)
        XCTAssertNil(change.balance)
        XCTAssertEqual(change.price, 7005)
        XCTAssertEqual(change.threshold, 500)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(change)) as? [String: Any])
        XCTAssertNil(body["balance"])
        tank.adjustBalance = true
        XCTAssertNil(tank.change)
        tank.balance = "1,3"
        XCTAssertEqual(tank.change?.balance, 1300)
        tank.threshold = "6"
        XCTAssertNil(tank.change)
        var refill = FuelDraft(report: report, mode: .refill)
        refill.amount = "2,950"
        XCTAssertNil(refill.change)
        refill.amount = "2.949"
        XCTAssertEqual(refill.change?.amount, 2949)
        XCTAssertEqual(refill.change?.revision, 4)
    }

    func testLocalMondayAndNotice() throws {
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 6 * 3600))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-12-20T19:00:00Z"))
        let query = FuelReport.calendarQuery(now: now, zone: zone)
        XCTAssertEqual(query.first { $0.name == "day" }?.value, String(Int(now.timeIntervalSince1970) - 3600))
        XCTAssertEqual(query.first { $0.name == "week" }?.value, query.first { $0.name == "day" }?.value)
        XCTAssertEqual(NoticeKind.classify("Мало топлива · расчётный остаток 0,90 л"), .lowFuel)
    }
}
