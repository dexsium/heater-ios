import Foundation
import XCTest
@testable import Heater

final class FuelTests: XCTestCase {
    private func sample(current: String = "H5", serverRate: Int? = nil, recovered: Double? = nil) throws -> FuelReport {
        let correction = serverRate.map { #","currentRateMlPerHour":\#($0)"# } ?? ""
        let recovery = recovered.map { #","recoveredMl":\#($0)"# } ?? ""
        let data = Data("""
            {"revision":4,"rates":{"H1":140,"H5":350},"price":7510,"capacity":5000,
             "balance":2050.5,"threshold":500,"low":false,"active":true,"uncertain":false,
             "autoUsed":false,"current":"\(current)"\(correction)\(recovery),"started":12345.5,"since":12300,
             "periods":{"day":{"seconds":90,"known":60,"ml":5,"pricedMl":3,"kopecks":20,
             "autoSeconds":30,"gaps":0}},"details":{}}
            """.utf8)
        return try JSONDecoder().decode(FuelReport.self, from: data)
    }

    func testAdjustedH1RateOnlyAffectsLiveRateAndRemainingTime() throws {
        let report = try sample(current: "H1", serverRate: 200)
        XCTAssertEqual(report.currentRate, 200)
        XCTAssertEqual(try XCTUnwrap(report.hoursLeft), 2050.5 / 200, accuracy: 0.001)
        XCTAssertEqual(report.rates["H1"], 140)
        XCTAssertEqual(FuelDraft(report: report, mode: .rates).rates["H1"], "0,140")
        XCTAssertEqual(try sample(current: "H1").currentRate, 140)
        XCTAssertEqual(try sample(current: "H1", serverRate: 0).currentRate, 140)
        XCTAssertEqual(try sample(current: "H5", serverRate: 200).currentRate, 350)
        XCTAssertEqual(try sample(current: "OFF", serverRate: 200).currentRate, 0)
        XCTAssertNil(try sample(current: "AUTO", serverRate: 200).currentRate)
    }

    func testEventPreviewKeepsFiveNewestAndPreservesEarlierEvents() {
        for count in [0, 1, 5, 6, 100] {
            let events = (0..<count).reversed().map {
                HeaterActivity.Event(id: $0, at: 1000, text: "Событие")
            }
            let activity = HeaterActivity(daily: nil, hours: nil, points: [], events: events,
                                          jobs: [], seconds: 0, revision: 0)
            let recent = activity.recentEvents.map(\.id)
            let earlier = activity.earlierEvents.map(\.id)
            XCTAssertEqual(recent.count, min(5, count))
            XCTAssertEqual(recent + earlier, events.map(\.id))
            XCTAssertEqual(activity.events.count, count)
        }
    }

    func testHoursRemainCompatibleWithLegacyHistory() throws {
        let old = Data(#"{"seconds":610,"revision":0,"points":[],"events":[],"jobs":[]}"#.utf8)
        let legacy = try JSONDecoder().decode(HeaterActivity.self, from: old)
        XCTAssertNil(legacy.hours)
        XCTAssertNil(legacy.daily)
        let data = Data("""
            {"seconds":4200,"revision":0,"points":[],"events":[],"jobs":[],
             "hours":{"legacy":600,"running":3600,"starts":3,"gaps":1,"stored":true,
             "at":1800000000,"milliseconds":{"H1":600000,"H3":1750000,"AUTO":1250000,
             "START":25000,"WARM":55000,"PURGE":20000}}}
            """.utf8)
        let activity = try JSONDecoder().decode(HeaterActivity.self, from: data)
        XCTAssertNil(activity.daily)
        let hours = try XCTUnwrap(activity.hours)
        XCTAssertEqual(hours.cycleSeconds, 4300)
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

    func testDailyCycleIsIndependentOfLifetimeAndSumsBeforeRounding() throws {
        let data = Data("""
            {"seconds":7242,"revision":0,"points":[],"events":[],"jobs":[],
             "hours":{"legacy":42,"running":7200,"starts":8,"gaps":2,"stored":true,
             "at":1800000000,"journalSeconds":33,"milliseconds":{"H1":7200000,
             "START":60000,"WARM":10000,"PURGE":15000}},
             "daily":{"start":1799964000,"end":1800050400,"partial":true,"legacy":7,
             "running":3,"starts":1,"gaps":1,"journalSeconds":4,
             "milliseconds":{"H1":2500,"AUTO":1250,"UNKNOWN":200,"START":650,"WARM":600,"PURGE":700}}}
            """.utf8)
        let activity = try JSONDecoder().decode(HeaterActivity.self, from: data)
        let day = try XCTUnwrap(activity.daily)
        XCTAssertEqual(day.start, 1799964000)
        XCTAssertEqual(day.end, 1800050400)
        XCTAssertTrue(day.partial)
        XCTAssertEqual(day.starts, 1)
        XCTAssertEqual(activity.hours?.starts, 8)
        XCTAssertEqual(day.gaps, 1)
        XCTAssertEqual(day.running, 3)
        XCTAssertEqual(day.journalSeconds, 4)
        // 3,950 с работы и 1,950 с остальных фаз дают 5 полных секунд.
        XCTAssertEqual(day.cycleSeconds, 7 + 5 + 4)
        XCTAssertEqual(activity.hours?.cycleSeconds, 7360)
        XCTAssertEqual(activity.seconds, 7242)
    }

    func testDailyCycleWithoutJournalOrRuns() throws {
        let data = Data("""
            {"seconds":4200,"revision":0,"points":[],"events":[],"jobs":[],
             "hours":{"legacy":0,"running":4200,"starts":2,"gaps":3,"stored":true,
             "at":1800000000,"journalSeconds":90,"milliseconds":{"H3":4200000}},
             "daily":{"start":1799964000,"end":1800050400,"partial":false,"legacy":0,
             "running":0,"starts":0,"gaps":0,"milliseconds":{}}}
            """.utf8)
        let activity = try JSONDecoder().decode(HeaterActivity.self, from: data)
        let day = try XCTUnwrap(activity.daily)
        XCTAssertEqual(activity.hours?.cycleSeconds, 4290)
        XCTAssertFalse(day.partial)
        XCTAssertNil(day.journalSeconds)
        XCTAssertEqual(day.cycleSeconds, 0)
    }

    private func checkDayQuery(zone identifier: String, at instant: String, from start: String, until end: String,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let zone = try XCTUnwrap(TimeZone(identifier: identifier))
        let formatter = ISO8601DateFormatter()
        let now = try XCTUnwrap(formatter.date(from: instant))
        let lower = try XCTUnwrap(formatter.date(from: start))
        let upper = try XCTUnwrap(formatter.date(from: end))
        let query = HeaterActivity.dayQuery(for: now, zone: zone)
        XCTAssertEqual(query.map(\.name).sorted(), ["day", "until"], file: file, line: line)
        XCTAssertEqual(query.first { $0.name == "day" }?.value, String(Int(lower.timeIntervalSince1970)), file: file, line: line)
        XCTAssertEqual(query.first { $0.name == "until" }?.value, String(Int(upper.timeIntervalSince1970)), file: file, line: line)
    }

    func testDailyQueryChangesAtMidnightInOmsk() throws {
        try checkDayQuery(zone: "Asia/Omsk", at: "2026-12-20T17:59:59Z",
                          from: "2026-12-19T18:00:00Z", until: "2026-12-20T18:00:00Z")
        try checkDayQuery(zone: "Asia/Omsk", at: "2026-12-20T18:00:00Z",
                          from: "2026-12-20T18:00:00Z", until: "2026-12-21T18:00:00Z")
    }

    func testDailyQueryUsesLocalMidnightsAcrossBothDSTChanges() throws {
        try checkDayQuery(zone: "Europe/Berlin", at: "2026-03-29T12:00:00Z",
                          from: "2026-03-28T23:00:00Z", until: "2026-03-29T22:00:00Z")
        try checkDayQuery(zone: "Europe/Berlin", at: "2026-10-25T12:00:00Z",
                          from: "2026-10-24T22:00:00Z", until: "2026-10-25T23:00:00Z")
    }

    func testRecoveredIntervalsAreInformationalAndNeverDeductedTwice() throws {
        let legacy = try sample()
        XCTAssertNil(legacy.recoveredMl)
        XCTAssertNil(legacy.recoveryNote)
        XCTAssertNil(try sample(recovered: 0).recoveryNote)
        let report = try sample(recovered: 83.75)
        XCTAssertEqual(report.recoveredMl, 83.75)
        XCTAssertTrue(try XCTUnwrap(report.recoveryNote).contains("примерно 0,084 л"))
        XCTAssertEqual(report.balance, legacy.balance)
        XCTAssertEqual(report.hoursLeft, legacy.hoursLeft)
        XCTAssertEqual(report.periods["day"]?.ml, legacy.periods["day"]?.ml)
        XCTAssertTrue(try XCTUnwrap(sample(recovered: 0.1).recoveryNote).contains("меньше 0,001 л"))
    }

    func testOnlyMissingUncalibratedRatesAreSuggested() throws {
        let data = Data("""
            {"revision":1,"rates":{"H1":140},"active":true,"uncertain":true,"autoUsed":false,
             "missingRates":["H1","H4","H4","START","AUTO","UNKNOWN"],"balance":1800,"capacity":4000,
             "low":false,"periods":{},"details":{}}
            """.utf8)
        var report = try JSONDecoder().decode(FuelReport.self, from: data)
        let note = try XCTUnwrap(report.uncertaintyNote)
        XCTAssertTrue(note.contains("«H4», «Запуск и прогрев», «Штатный AUTO»"))
        XCTAssertFalse(note.contains("H1"))
        XCTAssertFalse(note.contains("UNKNOWN"))
        XCTAssertTrue(note.contains("только на будущие расчёты"))
        report.missingRates = ["H1"]
        XCTAssertFalse(try XCTUnwrap(report.uncertaintyNote).contains("Калибровка"))
        report.missingRates = nil
        XCTAssertTrue(try XCTUnwrap(report.uncertaintyNote).contains("Бак и цена"))
        XCTAssertNil(try sample().uncertaintyNote)
    }

    func testLitresAreForDisplayOnly() throws {
        let report = try sample()
        let balance = try XCTUnwrap(report.balance)
        XCTAssertEqual(FuelNumbers.liters(balance), "2,051 л")
        XCTAssertEqual(report.balance, 2050.5)
        XCTAssertEqual(FuelNumbers.liters(5000), "5,000 л")
        XCTAssertEqual(FuelNumbers.liters(0), "0,000 л")
        XCTAssertEqual(FuelNumbers.liters(0.25), "< 0,001 л")
        XCTAssertEqual(FuelNumbers.liters(0.5), "0,001 л")
        XCTAssertEqual(FuelNumbers.liters(350, perHour: true), "0,350 л/ч")
        XCTAssertEqual(FuelNumbers.liters(-1), "—")
        XCTAssertEqual(FuelNumbers.liters(.nan), "—")
    }

    func testMeasuredRateAndRussianDecimalInput() {
        XCTAssertEqual(FuelNumbers.measuredRate(liters: "0,125", minutes: "30"), 250)
        XCTAssertEqual(FuelNumbers.measuredRate(liters: "0.0525", minutes: "10.5"), 300)
        XCTAssertEqual(FuelNumbers.measuredRate(liters: "0,375", minutes: "60"), 375)
        XCTAssertNil(FuelNumbers.measuredRate(liters: "125", minutes: "30"))
        XCTAssertNil(FuelNumbers.measuredRate(liters: "1", minutes: "0"))
        XCTAssertNil(FuelNumbers.measuredRate(liters: "0,3", minutes: "-1"))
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
        XCTAssertEqual(refill.refillSpace, 2949)
        XCTAssertEqual(FuelNumbers.liters(try XCTUnwrap(refill.refillSpace)), "2,949 л")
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
