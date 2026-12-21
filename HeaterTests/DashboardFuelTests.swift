import Foundation
import XCTest
@testable import Heater

final class DashboardFuelTests: XCTestCase {
    func testGaugeColorUsesProportionAndInterpolatesInSRGB() throws {
        XCTAssertEqual(FuelTint.at(1), FuelTint(red: 82, green: 212, blue: 154))
        XCTAssertEqual(FuelTint.at(0.50), FuelTint(red: 255, green: 190, blue: 88))
        XCTAssertEqual(FuelTint.at(0.25), FuelTint(red: 255, green: 138, blue: 61))
        XCTAssertEqual(FuelTint.at(0.10), FuelTint(red: 240, green: 68, blue: 68))
        XCTAssertEqual(FuelTint.at(0.05), FuelTint.at(0))
        let sample = FuelTint.at(try XCTUnwrap(DashboardFuel.demo.fraction))
        XCTAssertEqual(sample.red, 255)
        XCTAssertEqual(sample.green, 185.84, accuracy: 0.01)
        XCTAssertEqual(sample.blue, 85.84, accuracy: 0.01)
        XCTAssertEqual(sample, FuelTint.at(try XCTUnwrap(DashboardFuel(remaining: 1.92, capacity: 4).fraction)))
        for step in 1...100 {
            let next = FuelTint.at(Double(step) / 100)
            let prior = FuelTint.at(Double(step - 1) / 100)
            XCTAssertGreaterThanOrEqual(next.green, prior.green)
            XCTAssertLessThan(abs(next.green - prior.green), 5)
        }
    }

    private func report(_ ml: Double?, capacity: Int? = 4000, threshold: Int? = nil,
                        low: Bool = false, uncertain: Bool = false) throws -> FuelReport {
        var fields: [String: Any] = ["revision": 3, "rates": [:] as [String: Int],
                                     "low": low, "uncertain": uncertain, "active": true,
                                     "autoUsed": false, "periods": [:] as [String: Any],
                                     "details": [:] as [String: Any]]
        if let ml { fields["balance"] = ml }
        if let capacity { fields["capacity"] = capacity }
        if let threshold { fields["threshold"] = threshold }
        return try JSONDecoder().decode(FuelReport.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    func testWireVolumesAndDemoAreIndependent() throws {
        let data = DashboardFuel(report: try report(2150.5))
        XCTAssertEqual(try XCTUnwrap(data.remaining), 2.1505, accuracy: 0.000001)
        XCTAssertEqual(data.capacity, 4)
        XCTAssertEqual(try XCTUnwrap(data.fraction), 2150.5 / 4000, accuracy: 0.000001)
        XCTAssertFalse(data.low)
        XCTAssertNil(data.warning)
        XCTAssertTrue(data.voiceOverValue.contains("2,2 л из 4,0 л"))
        XCTAssertEqual(DashboardFuel.demo, DashboardFuel(remaining: 2.4, capacity: 5))
        XCTAssertEqual(DashboardFuel.liters(2.4), "2,4 л")
        XCTAssertEqual(DashboardFuel.liters(5), "5,0 л")
    }

    func testMissingAndInvalidReadingsNeverPretendToBeEmptyOrFull() throws {
        XCTAssertEqual(DashboardFuel(report: try report(nil, capacity: nil)), .unknown)
        let sizeOnly = DashboardFuel(report: try report(nil, threshold: 700))
        XCTAssertNil(sizeOnly.remaining)
        XCTAssertEqual(sizeOnly.capacity, 4)
        XCTAssertNil(sizeOnly.fraction)
        XCTAssertNil(sizeOnly.warning)
        XCTAssertTrue(sizeOnly.voiceOverValue.contains("Остаток неизвестен"))
        let amountOnly = DashboardFuel(report: try report(1875, capacity: nil))
        XCTAssertEqual(amountOnly.remaining, 1.875)
        XCTAssertNil(amountOnly.capacity)
        XCTAssertNil(amountOnly.fraction)
        XCTAssertFalse(amountOnly.voiceOverValue.contains(" из "))
        for invalid in [Double.nan, .infinity, -.infinity, -1] {
            XCTAssertEqual(DashboardFuel(remaining: invalid, capacity: invalid), .unknown)
            XCTAssertEqual(DashboardFuel.liters(invalid), "—")
        }
        XCTAssertNil(DashboardFuel(remaining: 2, capacity: 0).fraction)
        XCTAssertEqual(DashboardFuel(remaining: 4, capacity: 4).fraction, 1)
        XCTAssertEqual(DashboardFuel(remaining: 4.1, capacity: 4).fraction, 1)
    }

    func testWarningUsesExactBalanceNotRoundedText() throws {
        let empty = DashboardFuel(report: try report(0, threshold: 0, low: true))
        XCTAssertEqual(empty.warning, "Бак пуст")
        XCTAssertEqual(empty.fraction, 0)
        XCTAssertTrue(empty.voiceOverValue.contains("Бак пуст"))
        XCTAssertEqual(DashboardFuel.liters(0), "0,0 л")
        let trace = DashboardFuel(report: try report(0.5))
        XCTAssertEqual(trace.warning, "Мало топлива")
        XCTAssertEqual(DashboardFuel.liters(try XCTUnwrap(trace.remaining)), "<0,1 л")
        XCTAssertTrue(trace.voiceOverValue.contains("меньше 0,1 л"))
        XCTAssertEqual(DashboardFuel.liters(0.05), "0,1 л")
        XCTAssertTrue(DashboardFuel(report: try report(400)).low)
        XCTAssertFalse(DashboardFuel(report: try report(400.1)).low)
        XCTAssertFalse(DashboardFuel(report: try report(250, threshold: 0)).low)
        XCTAssertFalse(DashboardFuel(report: try report(250, threshold: 100)).low)
        XCTAssertTrue(DashboardFuel(report: try report(800, threshold: 800)).low)
        XCTAssertTrue(DashboardFuel(report: try report(1900, threshold: 400, low: true)).low)
        let estimate = DashboardFuel(report: try report(2400, uncertain: true))
        XCTAssertTrue(estimate.uncertain)
        XCTAssertTrue(estimate.voiceOverValue.contains("может быть завышен"))
        XCTAssertFalse(DashboardFuel(report: try report(nil, uncertain: true)).uncertain)
    }

    private var first: SavedDevice {
        SavedDevice(name: "Первый", host: "", cloudDeviceID: "main",
                    cloudBaseURL: "https://example.invalid", moduleID: "112233AABBCC")
    }

    @MainActor func testLateResponseForSharedModuleCannotReplaceSecondTank() async throws {
        let primary = first
        let other = try XCTUnwrap(primary.second("main_h2"))
        let fuel = DashboardFuelStore()
        let a = try report(3800)
        let b = try report(310, capacity: 2000)
        var ids: [String] = []
        await fuel.refresh(for: primary, isCurrent: { true }) { id in
            ids.append(id)
            await fuel.refresh(for: other, isCurrent: { true }) { childID in
                ids.append(childID)
                return b
            }
            return a
        }
        XCTAssertEqual(ids, ["main", "main_h2"])
        XCTAssertEqual(fuel.value(for: other), DashboardFuel(report: b))
        XCTAssertEqual(fuel.value(for: primary), .unknown)
        var changedRoute = other
        changedRoute.cloudBaseURL = "https://another.invalid"
        XCTAssertEqual(fuel.value(for: changedRoute), .unknown)
    }

    @MainActor func testRefreshAfterConsumptionFailureAndDeletedDevice() async throws {
        let primary = first
        let fuel = DashboardFuelStore()
        let a = try report(1800)
        let b = try report(1550)
        await fuel.refresh(for: primary, isCurrent: { true }) { _ in
            await fuel.refresh(for: primary, isCurrent: { true }) { _ in
                XCTFail("Duplicate read for the same tank")
                return b
            }
            return a
        }
        XCTAssertEqual(fuel.value(for: primary), DashboardFuel(report: a))
        await fuel.refresh(for: primary, isCurrent: { true }) { _ in b }
        XCTAssertEqual(fuel.value(for: primary), DashboardFuel(report: b))
        await fuel.refresh(for: primary, isCurrent: { true }) { _ in throw URLError(.notConnectedToInternet) }
        XCTAssertEqual(fuel.value(for: primary), .unknown)
        var present = true
        await fuel.refresh(for: primary, isCurrent: { present }) { _ in
            present = false
            return a
        }
        XCTAssertEqual(fuel.value(for: primary), .unknown)
        var broken = try XCTUnwrap(primary.second("main_h2"))
        broken.cloudDeviceID = "main"
        for invalid in [broken, SavedDevice(name: "Локальный", host: "192.0.2.1")] {
            await fuel.refresh(for: invalid, isCurrent: { true }) { _ in
                XCTFail("Invalid device cannot use another heater's tank")
                return b
            }
            XCTAssertEqual(fuel.value(for: invalid), .unknown)
        }
    }
}
