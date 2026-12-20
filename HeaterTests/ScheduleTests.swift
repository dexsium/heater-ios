import Foundation
import XCTest
@testable import Heater

final class ScheduleTests: XCTestCase {
    private func snapshot(_ revision: Int = 3, canStop: Bool = true, canAdd: Bool = true,
                          jobs: [ScheduleJob] = []) -> ScheduleSnapshot {
        ScheduleSnapshot(now: 1800000000, revision: revision, canAdd: canAdd,
                         canTimeStop: canStop, reason: nil, jobs: jobs)
    }

    private func object(_ action: ScheduleAction) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: action.request(revision: 3)) as? [String: Any])
    }

    func testActionsUseAuthoritativeTimeAndIDs() throws {
        let json = """
            {"now":1800000000,"revision":3,"canAdd":true,"canTimeStop":false,"reason":"Таймер уже установлен",
             "jobs":[{"kind":"stop","at":1800001800,"mode":"timer","id":"first","zone":"Asia/Omsk","days":[],"hour":1,"minute":0},
                     {"kind":"stop","at":1800088200,"mode":"weekly","id":"second","zone":"Asia/Omsk","days":[2,4],"hour":1,"minute":0}]}
            """
        let state = try JSONDecoder().decode(ScheduleSnapshot.self, from: Data(json.utf8))
        XCTAssertEqual(Set(state.jobs.map(\.id)).count, 2)
        let remove = try object(.cancel(state.jobs[1]))
        XCTAssertEqual(remove["cancel"] as? String, "second")
        XCTAssertEqual(remove["confirmed"] as? Bool, true)
        XCTAssertEqual(remove["revision"] as? Int, 3)
        XCTAssertNil(remove["kind"])
        let timer = try object(.timer(30))
        XCTAssertEqual(timer["minutes"] as? Int, 30)
        XCTAssertEqual(timer["kind"] as? String, "stop")
        XCTAssertNil(timer["at"])
        XCTAssertFalse(ScheduleAction.timer(30).available(in: state))
        XCTAssertTrue(ScheduleAction.cancel(state.jobs[0]).available(in: state))
    }

    func testBothKindsCanBeScheduledBeforeStart() throws {
        let state = snapshot(canStop: false)
        for kind in ["start", "stop"] {
            let date = Date(timeIntervalSince1970: 1800000600)
            let once = ScheduleAction.once(kind: kind, date: date, zone: "Asia/Omsk")
            XCTAssertTrue(once.available(in: state))
            XCTAssertEqual(try object(once)["at"] as? Int, 1800000600)
            let weekly = ScheduleAction.weekly(kind: kind, days: [7, 1], hour: 21, minute: 15, zone: "Asia/Omsk")
            XCTAssertTrue(weekly.available(in: state))
            let payload = try object(weekly)
            XCTAssertEqual(payload["days"] as? [Int], [1,7])
            XCTAssertEqual(payload["zone"] as? String, "Asia/Omsk")
            XCTAssertEqual(payload["kind"] as? String, kind)
            XCTAssertNil(payload["at"])
        }
        XCTAssertFalse(ScheduleAction.timer(0).available(in: snapshot()))
        XCTAssertFalse(ScheduleAction.timer(721).available(in: snapshot()))
        XCTAssertTrue(ScheduleAction.timer(720).available(in: snapshot()))
        XCTAssertFalse(ScheduleAction.weekly(kind: "start", days: [], hour: 1, minute: 0,
                                             zone: "UTC").available(in: state))
    }

    @MainActor func testPollChangesPermissionAndRejectsStaleDialog() async throws {
        let model = ScheduleModel()
        await model.poll { _ in self.snapshot(canStop: false) }
        XCTAssertFalse(try XCTUnwrap(model.snapshot).canTimeStop)
        await model.poll { _ in self.snapshot(4) }
        XCTAssertTrue(try XCTUnwrap(model.snapshot).canTimeStop)
        await model.commit(.timer(30), revision: 3) { _ in XCTFail("Old dialog"); return self.snapshot() }
        XCTAssertNotNil(model.message)
        await model.commit(.timer(30), revision: 4) { body in
            XCTAssertNotNil(body)
            return self.snapshot(5, canStop: false)
        }
        XCTAssertEqual(model.snapshot?.revision, 5)
        XCTAssertFalse(model.saving)
        await model.poll { _ in throw URLError(.notConnectedToInternet) }
        XCTAssertTrue(model.offline)
        await model.commit(.timer(1), revision: 5) { _ in XCTFail("Offline"); return self.snapshot() }
        await model.poll { _ in self.snapshot(6) }
        XCTAssertFalse(model.offline)
    }

    @MainActor func testAmbiguousWriteOnlyReconcilesWithGet() async throws {
        let model = ScheduleModel()
        await model.poll { _ in self.snapshot() }
        var calls: [String] = []
        await model.commit(.timer(30), revision: 3) { body in
            calls.append(body == nil ? "GET" : "POST")
            if body != nil { throw URLError(.timedOut) }
            return self.snapshot(4, canStop: false)
        }
        XCTAssertEqual(calls, ["POST", "GET"])
        XCTAssertEqual(model.snapshot?.revision, 4)
        XCTAssertNotNil(model.message)
        XCTAssertFalse(model.offline)
    }

    @MainActor func testLateReadCannotUndoPost() async throws {
        let model = ScheduleModel()
        await model.poll { _ in self.snapshot() }
        await model.poll { _ in
            await model.commit(.timer(15), revision: 3) { _ in self.snapshot(4, canStop: false) }
            return self.snapshot(3)
        }
        XCTAssertEqual(model.snapshot?.revision, 4)
        XCTAssertEqual(model.snapshot?.canTimeStop, false)
    }
}
