import XCTest
@testable import Heater

private actor PlugCommandTransport {
    private var responses: [String]
    private(set) var requests = [URLRequest]()

    init(_ responses: [String]) { self.responses = responses }

    func send(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        guard !responses.isEmpty else { throw URLError(.timedOut) }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data(responses.removeFirst().utf8), response)
    }
}

final class SmartLifeCommandsTests: XCTestCase {
    private let account = SmartLifeAccount(region: .centralEurope, clientID: "testclient",
                                           secret: "testsecret", uid: "synthetic")
    private let token = #"{"success":true,"result":{"access_token":"testtoken","expire_time":7200}}"#
    private let list = #"{"success":true,"result":[{"id":"fixture","category":"cz","online":true}]}"#
    private let schema = #"""
        {"success":true,"result":{
          "status":[{"code":"switch_1","type":"Boolean"},{"code":"cur_power","type":"Integer"}],
          "functions":[{"code":"switch_1","type":"Boolean","values":"{}"},
                       {"code":"relay_status","type":"Enum","values":{"range":["last","power_on","power_off"]}}]
        }}
        """#
    private let off = SmartLifePlugCommand(code: "switch_1", value: .bool(false))
    private let path = "/v1.0/iot-03/devices/fixture/commands"
    private let success = #"{"success":true,"result":true}"#

    private func api(_ transport: PlugCommandTransport) -> SmartLifeAPI {
        SmartLifeAPI(account: account) { try await transport.send($0) }
    }

    func testSignedCommandUsesExactBodyAndCachedCapabilityOfLinkedSocket() async throws {
        let transport = PlugCommandTransport([token, list, schema, success, success])
        let client = api(transport)
        let info = try await client.plugSchema(id: "fixture")
        XCTAssertEqual(info.status.map(\.code), ["switch_1", "cur_power"])
        XCTAssertEqual(info.options(for: "relay_status"), ["last", "power_on", "power_off"])
        try await client.sendPlug(id: "fixture", command: off)
        try await client.sendPlug(id: "fixture", command: .init(code: "relay_status", value: .string("last")))
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "GET", "POST", "POST"])
        let post = try XCTUnwrap(requests.dropFirst(3).first)
        XCTAssertEqual(post.url?.absoluteString, "https://openapi.tuyaeu.com\(path)")
        XCTAssertEqual(post.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(post.httpBody)
        XCTAssertEqual(String(decoding: body, as: UTF8.self), #"{"commands":[{"code":"switch_1","value":false}]}"#)
        let secondBody = try XCTUnwrap(requests.last?.httpBody)
        XCTAssertEqual(String(decoding: secondBody, as: UTF8.self),
                       #"{"commands":[{"code":"relay_status","value":"last"}]}"#)
        let stamp = try XCTUnwrap(post.value(forHTTPHeaderField: "t"))
        let nonce = try XCTUnwrap(post.value(forHTTPHeaderField: "nonce"))
        XCTAssertEqual(post.value(forHTTPHeaderField: "sign"),
                       SmartLifeAPI.signature(account: account, token: "testtoken", timestamp: stamp,
                                              nonce: nonce, path: path, body: body))
        // Independent test vector for this exact synthetic JSON body.
        let signature = SmartLifeAPI.signature(account: account, token: "testtoken",
                                              timestamp: "1700000000000", nonce: "abcd0123456789abcd0123456789abcd",
                                              path: path, body: body)
        XCTAssertEqual(signature, "0D7C71CE2A202ABD026A5205BAF0C625B8C932F6241489B780A0D6B8B7A92115")
    }

    func testOnlySupportedOptionsAndTypedWritableFieldsAreEnabled() {
        let fields = SmartLifePlugSchema(status: [.init(code: "switch_1", type: "Boolean")], functions: [
            .init(code: "switch", type: "Boolean"),
            .init(code: "child_lock", type: "bool"),
            .init(code: "overcharge_switch", type: "Boolean"),
            .init(code: "light_mode", type: "Enum", values: #"{"range":["relay","none","relay","unrecognized"]}"#),
            .init(code: "relay_status", type: "Enum", values: #"{"range":["on","off","memory"]}"#),
            .init(code: "countdown_1", type: "Integer", values: #"{"min":0,"max":3600,"unit":"s","scale":0,"step":30}"#),
            .init(code: "switch_2", type: "Boolean"),
            .init(code: "voltage_coe", type: "Integer")
        ])
        for code in ["switch", "child_lock", "overcharge_switch"] {
            XCTAssertTrue(fields.allows(.init(code: code, value: .bool(true))))
            XCTAssertFalse(fields.allows(.init(code: code, value: .string("true"))))
        }
        XCTAssertFalse(fields.allows(off))
        XCTAssertFalse(fields.allows(.init(code: "switch_2", value: .bool(true))))
        XCTAssertFalse(fields.allows(.init(code: "voltage_coe", value: .number(100))))
        XCTAssertEqual(fields.options(for: "light_mode"), ["relay", "none"])
        XCTAssertFalse(fields.allows(.init(code: "light_mode", value: .string("pos"))))
        XCTAssertFalse(fields.allows(.init(code: "light_mode", value: .string("unrecognized"))))
        XCTAssertFalse(fields.allows(.init(code: "relay_status", value: .string("last"))))
        XCTAssertTrue(fields.allows(.init(code: "relay_status", value: .string("memory"))))
        XCTAssertEqual(fields.countdownRange(for: "countdown_1")?.step, 30)
        for value in [0.0, 30, 3600] {
            XCTAssertTrue(fields.allows(.init(code: "countdown_1", value: .number(value))))
        }
        for value in [-30.0, 15, 30.5, 3630, Double.nan, Double.infinity] {
            XCTAssertFalse(fields.allows(.init(code: "countdown_1", value: .number(value))))
        }
    }

    func testMissingTypesDuplicateCodesAndInvalidTimerRangesDisableWrites() {
        let boolean = SmartLifeSpecification(code: "switch_1", type: "Boolean")
        let invalid: [[SmartLifeSpecification]] = [
            [boolean, boolean], [.init(code: "switch_1")], [.init(code: "switch_1", type: "Integer")]
        ]
        for fields in invalid {
            XCTAssertFalse(SmartLifePlugSchema(status: [boolean], functions: fields).allows(off))
        }
        for json in ["{}", #"{"min":0,"max":100,"step":0}"#, #"{"min":0,"max":100,"step":1,"scale":1}"#,
                     #"{"min":0,"max":100,"step":1,"unit":"min"}"#] {
            let bad = SmartLifeSpecification(code: "countdown", type: "Integer", values: json)
            XCTAssertNil(SmartLifePlugSchema(status: [], functions: [bad]).countdownRange(for: "countdown"))
        }
    }

    func testSensorSettingsRequireAnOnlineSensorAndDeclaredFunctions() async throws {
        let devices = #"""
            {"success":true,"result":[{"id":"sense","category":"wsdcg","online":true},
             {"id":"plug","category":"cz","online":true},{"id":"out","category":"wsdcgq","online":false}]}
            """#
        let fields = #"""
            {"success":true,"result":{"status":[{"code":"alarm_switch","type":"Boolean"}],
             "functions":[{"code":"alarm_switch","type":"Boolean"},{"code":"switch_1","type":"Boolean"}]}}
            """#
        let transport = PlugCommandTransport([token, devices, fields, #"{"success":true,"result":true}"#])
        let client = api(transport)
        let enable = SmartLifePlugCommand(code: "alarm_switch", value: .bool(true))
        for (id, command) in [("out", enable), ("plug", enable), ("sense", off)] {
            do {
                try await client.sendSensor(id: id, command: command)
                XCTFail("Forbidden change")
            } catch {}
        }
        try await client.sendSensor(id: "sense", command: enable)
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "GET", "POST"])
        XCTAssertEqual(requests.last?.url?.path, "/v1.0/iot-03/devices/sense/commands")
        XCTAssertEqual(requests.last?.httpBody, Data(#"{"commands":[{"code":"alarm_switch","value":true}]}"#.utf8))
    }

    func testOfflineUnlinkedNonSocketAndReadOnlyAreNeverCommanded() async {
        let devices = #"""
            {"success":true,"result":[{"id":"sensor","category":"wsdcg","online":true},
            {"id":"out","category":"cz","online":false},{"id":"fixture","category":"cz","online":true}]}
            """#
        let readOnly = #"{"success":true,"result":{"status":[{"code":"switch_1","type":"Boolean"}]}}"#
        let transport = PlugCommandTransport([token, devices, readOnly])
        let client = api(transport)
        for id in ["../other", "missing", "out", "sensor", "fixture"] {
            do {
                try await client.sendPlug(id: id, command: off)
                XCTFail("Unexpected success for \(id)")
            } catch {}
        }
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "GET"])
        XCTAssertEqual(requests.last?.url?.path, "/v1.0/iot-03/devices/fixture/specification")
    }

    func testRefreshingCatalogInvalidatesWritePermissionAndPreservesMeasurements() async throws {
        let changed = #"{"success":true,"result":{"status":[{"code":"cur_power"}],"functions":[{"bad":1}]}}"#
        let transport = PlugCommandTransport([token, list, schema, list, changed])
        let client = api(transport)
        let previous = try await client.plugSchema(id: "fixture")
        XCTAssertTrue(previous.allows(off))
        _ = try await client.devices()
        do {
            try await client.sendPlug(id: "fixture", command: off)
            XCTFail("Stale function definition reused")
        } catch {}
        let current = try await client.plugSchema(id: "fixture")
        XCTAssertFalse(current.allows(off))
        XCTAssertEqual(current.status.map(\.code), ["cur_power"])
        let requests = await transport.requests
        XCTAssertEqual(requests.count, 5)
        XCTAssertTrue(requests.allSatisfy { $0.httpMethod == "GET" })
    }

    func testUnavailableResponseOrRefusalNeverReplaysTheCommand() async {
        let failures: [[String]] = [
            [], [#"{"success":true,"result":false}"#], ["{}"],
            [#"{"success":false,"code":1106,"msg":"untrusted data"}"#],
            [#"{"success":false,"code":1010}"#]
        ]
        for response in failures {
            let transport = PlugCommandTransport([token, list, schema] + response)
            do {
                try await api(transport).sendPlug(id: "fixture", command: off)
                XCTFail("A command must be explicitly accepted")
            } catch {
                XCTAssertFalse(error.localizedDescription.contains("untrusted data"))
                XCTAssertFalse(error.localizedDescription.contains("testsecret"))
            }
            let requests = await transport.requests
            XCTAssertEqual(requests.map(\.httpMethod), ["GET", "GET", "GET", "POST"])
        }
    }
}
