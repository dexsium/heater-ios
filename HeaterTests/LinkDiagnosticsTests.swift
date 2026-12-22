import XCTest
@testable import Heater

private final class LinkReportStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.url?.path, "/v1/devices/room_h2/link-diagnostics")
        XCTAssertEqual(request.url?.query, "summary=1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer " + String(repeating: "x", count: 48))
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // The module is shared even if a channel does not carry its own link packet.
        let data = Data("""
        {"serverTimeMs":100000,"latest":{"build":46,"atMs":99000,"link":{}},
         "module":{"version":1,"boot":42,"reconnects":2,"dialFailures":3,"gatewayMissed":5},
         "events":[{"kind":"reconnect","boot":42,"number":2,"downMs":15400,"reason":"write_error"}]}
        """.utf8)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class LinkDiagnosticsTests: XCTestCase {
    func testSecondaryUsesItsOwnEndpointAndSharedModuleCounters() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LinkReportStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = try CloudClient(baseURL: XCTUnwrap(URL(string: "https://heater.example")),
                                     ownerToken: String(repeating: "x", count: 48), session: session)
        let result = try await client.linkDiagnostics(deviceID: "room_h2")
        XCTAssertEqual(result.counters?.reconnects, 2)
        XCTAssertEqual(result.counters?.dialFailures, 3)
        XCTAssertEqual(result.counters?.gatewayMissed, 5)
        XCTAssertEqual(result.lastReconnect?.cause, "Не удалось отправить данные")
        XCTAssertEqual(result.lastReconnect?.duration, "15,4 с")
        XCTAssertFalse(result.stale)
    }

    func testMissingAndUnsupportedCountersAreNotZero() throws {
        for data in [
            #"{"latest":null,"module":null,"events":[]}"#,
            #"{"latest":{"build":45,"atMs":42},"module":{},"events":[]}"#,
            #"{"latest":{"build":46,"atMs":42},"module":{},"events":[]}"#,
            #"{"latest":{"build":47,"atMs":42},"module":{"version":1,"boot":7,"reconnects":-1,"dialFailures":0,"gatewayMissed":0}}"#
        ] {
            let report = try JSONDecoder().decode(LinkDiagnostics.self, from: Data(data.utf8))
            XCTAssertNil(report.counters)
            XCTAssertNil(report.lastReconnect)
        }
    }

    func testDoesNotReusePreviousBootOrWrongEventNumber() throws {
        for count in [0, 1, 3] {
            let data = Data("""
            {"latest":{"build":47,"atMs":70000},"serverTimeMs":100000,
             "module":{"version":1,"boot":42,"reconnects":\(count),"dialFailures":0,"gatewayMissed":0},
             "events":[{"kind":"reconnect","boot":41,"number":\(count),"reason":"server_silent","downMs":1337},
                       {"kind":"reconnect","boot":42,"number":2,"reason":"read_error","downMs":120}]}
            """.utf8)
            let report = try JSONDecoder().decode(LinkDiagnostics.self, from: data)
            XCTAssertEqual(report.counters?.reconnects, UInt32(count))
            XCTAssertTrue(report.stale)
            XCTAssertNil(report.lastReconnect)
        }
    }
}
