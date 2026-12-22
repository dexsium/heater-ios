import XCTest
@testable import Heater

// Scripted replies only. A test failure cannot fall back to a real network call.
private actor EnergyFixture {
    private var bodies: [String]
    private(set) var requests = [URLRequest]()

    init(_ statistics: [String], attributes: String = #"{"unit":"kW·h","scale":3}"#) {
        bodies = [
            #"{"success":true,"result":{"access_token":"sample","expire_time":3600}}"#,
            #"{"success":true,"result":[{"id":"socket","category":"cz","online":false},{"id":"lamp","category":"dj"}]}"#,
            #"{"success":true,"result":{"status":[{"code":"add_ele","type":"Integer","values":\#(attributes)}]}}"#
        ] + statistics
    }

    func respond(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        guard !bodies.isEmpty, let url = request.url, request.httpMethod == "GET",
              let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
        else { throw URLError(.badServerResponse) }
        return (Data(bodies.removeFirst().utf8), response)
    }
}

final class SmartLifeEnergyAPITests: XCTestCase {
    private func client(_ fixture: EnergyFixture) -> any SmartLifeServing {
        let account = SmartLifeAccount(region: .centralEurope, clientID: "test", secret: "example", uid: "user")
        return SmartLifeAPI(account: account) { try await fixture.respond($0) }
    }

    func testUnsubscribedStatisticsDoesNotSayExpired() async throws {
        let fixture = EnergyFixture([#"{"success":false,"code":28841101}"#])
        do {
            _ = try await client(fixture).plugEnergy(id: "socket", period: .day, start: "20250201", end: "20250202")
            XCTFail("Missing subscription expected")
        } catch {
            XCTAssertTrue(SmartLifeAPI.statisticsUnavailable(error))
            XCTAssertTrue(error.localizedDescription.contains("не подключён"))
            XCTAssertFalse(error.localizedDescription.contains("срок"))
        }
    }

    func testCalendarKeysAndDecimalEnergyDoNotDependOnLiveStatusOrOnlineFlag() async throws {
        let fixture = EnergyFixture([
            #"{"success":true,"result":{"days":{"20240228":"0","20240229":"2.341","20240301":4.5}}}"#,
            #"{"success":true,"result":{"months":{"202401":30,"202402":"17.85","202403":"0"}}}"#
        ])
        let service = client(fixture)
        let days = try await service.plugEnergy(id: "socket", period: .day, start: "20240228", end: "20240229")
        let months = try await service.plugEnergy(id: "socket", period: .month, start: "202401", end: "202403")
        XCTAssertEqual(days, ["20240228": 0, "20240229": 2.341])
        XCTAssertEqual(months, ["202401": 30, "202402": 17.85, "202403": 0])
        let requests = await fixture.requests
        let base = "https://openapi.tuyaeu.com/v1.0/devices/socket/statistics/"
        XCTAssertEqual(requests.count, 5)
        XCTAssertEqual(requests.suffix(2).compactMap { $0.url?.absoluteString }, [
            base + "days?code=add_ele&end_day=20240229&start_day=20240228&stat_type=sum",
            base + "months?code=add_ele&end_month=202403&start_month=202401"
        ])
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" && $0.httpBody == nil })
    }

    func testUnavailableReadingsRemainMissingAndZerosStayVisible() async throws {
        let fixture = EnergyFixture([
            #"{"success":true,"result":{"days":{"20250201":0,"20250202":"NaN","20250203":null,"20250204":true,"20250205":-9,"20250206":"","20250229":6,"20250301":"1.75"}}}"#,
            #"{"success":true,"result":{"days":{}}}"#,
            #"{"success":true,"result":{"months":{"202502":9}}}"#
        ], attributes: #"{"unit":"","scale":"3"}"#)
        let service = client(fixture)
        let values = try await service.plugEnergy(id: "socket", period: .day, start: "20250201", end: "20250301")
        XCTAssertEqual(values, ["20250201": 0, "20250301": 1.75])
        let empty = try await service.plugEnergy(id: "socket", period: .day, start: "20250211", end: "20250211")
        XCTAssertTrue(empty.isEmpty)
        do {
            _ = try await service.plugEnergy(id: "socket", period: .day, start: "20250201", end: "20250228")
            XCTFail("Monthly values must not be used as daily totals")
        } catch {}
    }

    func testUnitConversionAndUnsupportedMeter() async throws {
        let history = #"{"success":true,"result":{"months":{"202601":"1250"}}}"#
        let wattHours = EnergyFixture([history], attributes: #"{"unit":"Wh","scale":0}"#)
        let values = try await client(wattHours).plugEnergy(id: "socket", period: .month, start: "202601", end: "202601")
        XCTAssertEqual(values["202601"], 1.25)
        for attributes in [#"{"unit":"W","scale":3}"#, #"{"unit":"","scale":0}"#, "{}"] {
            let fixture = EnergyFixture([history], attributes: attributes)
            do {
                _ = try await client(fixture).plugEnergy(id: "socket", period: .month, start: "202601", end: "202601")
                XCTFail("A power or unknown unit cannot be treated as kWh")
            } catch {}
            let requests = await fixture.requests
            XCTAssertEqual(requests.count, 3)
        }
    }

    func testRangeAndMembershipGuardsPrecedeHistoryRequests() async {
        let fixture = EnergyFixture([])
        let service = client(fixture)
        let ranges: [(SmartLifeEnergyPeriod, String, String)] = [
            (.day, "20260229", "20260301"), (.day, "20260302", "20260301"),
            (.day, "20260101&foo=x", "20260102"), (.month, "202512", "202601"),
            (.month, "202600", "202613"), (.month, "20260101", "20260201")
        ]
        for (period, start, end) in ranges {
            do {
                _ = try await service.plugEnergy(id: "socket", period: period, start: start, end: end)
                XCTFail("Unexpectedly accepted a malformed range")
            } catch {}
        }
        let initial = await fixture.requests
        XCTAssertTrue(initial.isEmpty)
        for id in ["lamp", "another", "../other"] {
            do {
                _ = try await service.plugEnergy(id: id, period: .month, start: "202601", end: "202602")
                XCTFail("Unexpectedly requested statistics for a different product or account")
            } catch {}
        }
        let final = await fixture.requests
        XCTAssertEqual(final.count, 2)
    }

    func testTransportOnlyAllowsCanonicalStatisticsPathsForSelectedDevice() {
        let path = "/v1.0/devices/socket/statistics/days?code=add_ele&end_day=20240315&start_day=20240301&stat_type=sum"
        XCTAssertTrue(SmartLifeEnergyPeriod.permits(path: path, id: "socket"))
        XCTAssertFalse(SmartLifeEnergyPeriod.permits(path: path, id: "other"))
        XCTAssertFalse(SmartLifeEnergyPeriod.permits(path: path + "&code=cur_power", id: "socket"))
        XCTAssertFalse(SmartLifeEnergyPeriod.permits(path: path.replacingOccurrences(of: "sum", with: "avg"), id: "socket"))
    }
}
