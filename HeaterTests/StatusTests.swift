import XCTest
@testable import Heater

final class StatusTests: XCTestCase {
    func testFreshnessRequiresRadioEvidence() throws {
        let decoder = JSONDecoder()
        let stock = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"OFF"}"#.utf8))
        XCTAssertFalse(stock.fresh)
        let fresh = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"OFF","radioValid":true,"radioAgeMs":1000}"#.utf8))
        XCTAssertTrue(fresh.stablePower)
        let stale = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"OFF","radioValid":true,"radioAgeMs":30000}"#.utf8))
        XCTAssertFalse(stale.fresh)
        XCTAssertFalse(stale.stablePower)
    }
    func testTransitionCannotTogglePower() throws {
        let status = try JSONDecoder().decode(HeaterStatus.self, from: Data(#"{"state":"COOLING","radioValid":true,"radioAgeMs":1}"#.utf8))
        XCTAssertFalse(status.stablePower)
    }
    func testUnknownAndStaleErrorsNeverBecomeNoError() throws {
        let decoder = JSONDecoder()
        let unknown = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"OFF","version":"V2","radioValid":true,"radioAgeMs":1,"errorName":"FUTURE_ERROR"}"#.utf8))
        XCTAssertNil(unknown.russianError)
        let normal = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"OFF","version":"V2","radioValid":true,"radioAgeMs":1,"errorName":"NORMAL"}"#.utf8))
        XCTAssertEqual(normal.russianError, "Нет ошибок")
        let stale = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"OFF","version":"V2","radioValid":true,"radioAgeMs":30000,"errorName":"NORMAL"}"#.utf8))
        XCTAssertNil(stale.russianError)
    }
}
