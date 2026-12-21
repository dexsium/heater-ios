import XCTest
@testable import Heater

// Each test owns a scripted in-memory transport. No credentials or live network required.
private actor SmartLifeReplies {
    private var bodies: [String]
    private let origin: URL?
    private(set) var requests = [URLRequest]()

    init(_ bodies: [String], origin: URL? = nil) {
        self.bodies = bodies
        self.origin = origin
    }

    func send(_ request: URLRequest) throws -> (Data, URLResponse) {
        requests.append(request)
        guard !bodies.isEmpty else { throw URLError(.badServerResponse) }
        let http = HTTPURLResponse(url: origin ?? request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data(bodies.removeFirst().utf8), http)
    }
}

final class SmartLifeAPITests: XCTestCase {
    private let account = SmartLifeAccount(region: .centralEurope, clientID: "client_A", secret: "examplesecret", uid: "ay123")
    private let token = #"{"success":true,"result":{"access_token":"sampletoken","expire_time":7200}}"#
    private let denied = #"{"success":false,"code":28841105,"msg":"untrusted text"}"#
    private let single = #"{"success":true,"result":[{"id":"lamp","name":"Свет","category":"dj"}]}"#

    private func client(_ replies: SmartLifeReplies) -> SmartLifeAPI {
        SmartLifeAPI(account: account) { try await replies.send($0) }
    }

    func testGETSignaturesMatchIndependentHMACFixtures() {
        let stamp = "1700000000000"
        let nonce = "abcd0123456789abcd0123456789abcd"
        let first = SmartLifeAPI.signature(account: account, token: nil, timestamp: stamp, nonce: nonce,
                                           path: "/v1.0/token?grant_type=1")
        XCTAssertEqual(first, "69AF77389EE8BA39A40BBC8E4EB5ED3A5BAAB1F0EC82663DB4E9F3B5F0878CD1")
        let next = SmartLifeAPI.signature(account: account, token: "sampletoken", timestamp: stamp, nonce: nonce,
                                          path: "/v1.0/users/ay123/devices?page_no=1&page_size=50")
        XCTAssertEqual(next, "6AE35053935F395D9C907917B3C0FAA65FB6ADE09EE524400721847AA313E7A1")
    }

    func testUserPagesDeduplicateAndReadOnlySelectedDevice() async throws {
        let rows = (1...50).map { #"{"id":"d\#($0)"}"# }.joined(separator: ",")
        let replies = SmartLifeReplies([
            token, #"{"success":true,"result":[\#(rows)]}"#,
            #"{"success":true,"result":[{"id":"d50"},{"id":"lamp","name":"Свет","category":"dj","online":true,"product_name":"LED","local_key":"omitted","status":[{"code":"switch_led","value":false}]}]}"#,
            #"{"success":true,"result":[{"code":"switch_led","value":true}]}"#,
            #"{"success":true,"result":{"functions":[{"code":"ignore"}],"status":[{"code":"switch_led","type":"Boolean","values":"{}"}]}}"#
        ])
        let api = client(replies)
        let devices = try await api.devices()
        XCTAssertEqual(devices.count, 51)
        let lamp = try XCTUnwrap(devices.last)
        XCTAssertEqual(lamp.id, "lamp")
        XCTAssertEqual(lamp.productName, "LED")
        XCTAssertEqual(lamp.online, true)
        XCTAssertEqual(lamp.status, [SmartLifeStatus(code: "switch_led", value: .bool(false))])
        let states = try await api.status(id: lamp.id)
        let specs = try await api.specifications(id: lamp.id)
        XCTAssertEqual(states, [SmartLifeStatus(code: "switch_led", value: .bool(true))])
        XCTAssertEqual(specs.map(\.code), ["switch_led"])
        let requests = await replies.requests
        let host = "https://openapi.tuyaeu.com"
        XCTAssertEqual(requests.compactMap { $0.url?.absoluteString }, [
            host + "/v1.0/token?grant_type=1",
            host + "/v1.0/users/ay123/devices?page_no=1&page_size=50",
            host + "/v1.0/users/ay123/devices?page_no=2&page_size=50",
            host + "/v1.0/iot-03/devices/lamp/status",
            host + "/v1.0/iot-03/devices/lamp/specification"
        ])
        for (index, request) in requests.enumerated() {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertNil(request.httpBody)
            XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
            XCTAssertEqual(request.value(forHTTPHeaderField: "client_id"), account.clientID)
            XCTAssertEqual(request.value(forHTTPHeaderField: "access_token"), index == 0 ? nil : "sampletoken")
            XCTAssertEqual(request.value(forHTTPHeaderField: "sign_method"), "HMAC-SHA256")
            XCTAssertEqual(request.value(forHTTPHeaderField: "sign")?.count, 64)
            XCTAssertEqual(request.value(forHTTPHeaderField: "t")?.count, 13)
            XCTAssertFalse(request.allHTTPHeaderFields?.values.contains(account.secret) ?? true)
        }
    }

    func testCursorFallbackAlwaysScopesToSameUIDAndEscapesNextPageKey() async throws {
        let replies = SmartLifeReplies([
            token, denied,
            #"{"success":true,"result":{"list":[{"id":"one"}],"has_more":true,"last_row_key":"a+/=&"}}"#,
            #"{"success":true,"result":{"list":[{"id":"two","online":false}],"has_more":false}}"#
        ])
        let devices = try await client(replies).devices()
        XCTAssertEqual(devices.map(\.id), ["one", "two"])
        XCTAssertNil(devices.first?.online)
        XCTAssertEqual(devices.last?.online, false)
        let requests = await replies.requests
        let base = "https://openapi.tuyaeu.com/v1.2/iot-03/devices?"
        let scope = "page_size=200&source_id=ay123&source_type=tuyaUser"
        XCTAssertEqual(requests.dropFirst(2).compactMap { $0.url?.absoluteString },
                       [base + scope, base + "last_row_key=a%2B%2F%3D%26&" + scope])
    }

    func testMissingAndRepeatedCursorNeverReturnPartialCatalog() async {
        let page = #"{"success":true,"result":{"list":[{"id":"one"}],"has_more":true,"last_row_key":"abc"}}"#
        let noKey = #"{"success":true,"result":{"list":[{"id":"two"}],"has_more":true}}"#
        for last in [page, noKey] {
            let replies = SmartLifeReplies([token, denied, page, last])
            do {
                _ = try await client(replies).devices()
                XCTFail("Incomplete list accepted")
            } catch {}
            let requests = await replies.requests
            XCTAssertEqual(requests.count, 4)
        }
    }

    func testEarlyExpiryRenewsTokenAndRetriesSameRequestOnce() async throws {
        let expired = #"{"success":false,"code":"1010","result":false}"#
        let renewed = #"{"success":true,"result":{"access_token":"replacement","expire_time":7200}}"#
        let replies = SmartLifeReplies([token, expired, renewed, single])
        let devices = try await client(replies).devices()
        XCTAssertEqual(devices.map(\.id), ["lamp"])
        let requests = await replies.requests
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "access_token") },
                       [nil, "sampletoken", nil, "replacement"])
        XCTAssertEqual(requests.first?.url, requests.dropFirst(2).first?.url)
        XCTAssertEqual(requests.dropFirst().first?.url, requests.last?.url)

        let failed = SmartLifeReplies([token, expired, renewed, expired])
        do {
            _ = try await client(failed).devices()
            XCTFail("Unexpected success")
        } catch {}
        let attempts = await failed.requests
        XCTAssertEqual(attempts.count, 4)
    }

    func testInitialAuthFailureDoesNotTryOtherEndpointsOrExposeErrorBody() async {
        let replies = SmartLifeReplies([#"{"success":false,"code":1004,"msg":"client_A examplesecret ay123"}"#])
        do {
            _ = try await client(replies).devices()
            XCTFail("Unexpected success")
        } catch {
            for value in [account.clientID, account.secret, account.uid] {
                XCTAssertFalse(error.localizedDescription.contains(value))
            }
        }
        let requests = await replies.requests
        XCTAssertEqual(requests.count, 1)
    }

    func testExpiringTokenIsNotReusedForNextRead() async throws {
        let replies = SmartLifeReplies([
            #"{"success":true,"result":{"access_token":"almost-expired","expire_time":10}}"#,
            single, token, #"{"success":true,"result":[]}"#
        ])
        let api = client(replies)
        _ = try await api.devices()
        _ = try await api.status(id: "lamp")
        let requests = await replies.requests
        XCTAssertEqual(requests.map { $0.value(forHTTPHeaderField: "access_token") },
                       [nil, "almost-expired", nil, "sampletoken"])
    }

    func testInvalidUIDNeverProducesAnUnscopedRequest() async {
        let replies = SmartLifeReplies([])
        for uid in ["", "../other", "x&source_type=asset"] {
            let invalid = SmartLifeAccount(region: .centralEurope, clientID: account.clientID, secret: account.secret, uid: uid)
            let api = SmartLifeAPI(account: invalid) { try await replies.send($0) }
            do {
                _ = try await api.devices()
                XCTFail("Invalid UID accepted")
            } catch {}
        }
        let requests = await replies.requests
        XCTAssertTrue(requests.isEmpty)
    }

    func testRejectsInvalidUnlinkedAndRemovedIDsBeforeReading() async throws {
        let replies = SmartLifeReplies([token, single, #"{"success":true,"result":[]}"#,
            #"{"success":true,"result":{"list":[],"has_more":false}}"#])
        let api = client(replies)
        for id in ["", "..", "../lamp", "lamp?query", "%2F", "lamp\n"] {
            do {
                _ = try await api.status(id: id)
                XCTFail("Unsafe path accepted")
            } catch {}
        }
        let initial = await replies.requests
        XCTAssertTrue(initial.isEmpty)
        do {
            _ = try await api.status(id: "another")
            XCTFail("Unlinked device accepted")
        } catch {}
        _ = try await api.devices()
        do {
            _ = try await api.specifications(id: "lamp")
            XCTFail("Removed device accepted")
        } catch {}
        let requests = await replies.requests
        XCTAssertEqual(requests.count, 4)
        // The last call may enumerate this same UID with IoT Core, but no
        // per-device status request is allowed before confirming membership.
        XCTAssertEqual(requests.compactMap { $0.url?.absoluteString }, [
            "https://openapi.tuyaeu.com/v1.0/token?grant_type=1",
            "https://openapi.tuyaeu.com/v1.0/users/ay123/devices?page_no=1&page_size=50",
            "https://openapi.tuyaeu.com/v1.0/users/ay123/devices?page_no=1&page_size=50",
            "https://openapi.tuyaeu.com/v1.2/iot-03/devices?page_size=200&source_id=ay123&source_type=tuyaUser"
        ])
    }

    func testRejectsChangedResponseOriginAndRedactsTransportErrors() async {
        let replies = SmartLifeReplies([token, single], origin: URL(string: "https://example.invalid/"))
        let broken = SmartLifeAPI(account: account) { _ in
            throw URLError(.badURL, userInfo: [NSLocalizedDescriptionKey: "client_A ay123"])
        }
        for api in [client(replies), broken] {
            do {
                _ = try await api.devices()
                XCTFail("Unexpected success")
            } catch {
                XCTAssertTrue(error is LocalizedError)
                XCTAssertFalse(error.localizedDescription.contains("ay123"))
            }
        }
        let attempts = await replies.requests
        XCTAssertEqual(attempts.count, 1)
    }

    func testTokenFailureReportsStageAndCodeWithoutRetryOrCredentials() async {
        for code in [1001, 1004, 1005, 1008, 1010, 1106, 1112, 1114, 2007, 28841105, 99999] {
            let replies = SmartLifeReplies([
                #"{"success":false,"code":"\#(code)","msg":"exampleSensitiveData","result":false}"#
            ])
            do {
                _ = try await client(replies).devices()
                XCTFail("Unexpected success")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("Вход в Tuya · код \(code)"))
                XCTAssertFalse(error.localizedDescription.contains("exampleSensitiveData"))
                XCTAssertFalse(error.localizedDescription.contains("Проверьте Client ID, Client Secret"))
            }
            let requests = await replies.requests
            XCTAssertEqual(requests.count, 1)
        }
    }

    func testHTTPForbiddenWithoutResponseBodyDoesNotBlameSecret() async {
        let api = SmartLifeAPI(account: account) { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!)
        }
        do {
            _ = try await api.devices()
            XCTFail("Unexpected success")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Вход в Tuya · HTTP 403"))
            XCTAssertFalse(error.localizedDescription.contains("Client Secret"))
        }
    }

    func testNumericStringTokenLifetimeAndEmptyHomeUseSameLinkedUID() async throws {
        for first in [#"{"success":true,"result":[]}"#, #"{"success":false,"code":2002}"#] {
            let replies = SmartLifeReplies([
                #"{"success":true,"result":{"access_token":"sampletoken","expire_time":"7200"}}"#,
                first, #"{"success":true,"result":{"list":[{"id":"a"},{"id":"b"}],"has_more":false}}"#
            ])
            let devices = try await client(replies).devices()
            XCTAssertEqual(devices.map(\.id), ["a","b"])
            let requests = await replies.requests
            XCTAssertEqual(requests.count, 3)
            XCTAssertTrue(requests.last?.url?.query?.contains("source_id=ay123&source_type=tuyaUser") == true)
        }
    }

    func testBadTokenJSONAndListSignatureAreDifferentStages() async {
        for (input, message) in [
            ([#"{"success":true,"result":{"expire_time":1}}"#], "Вход в Tuya · HTTP 200"),
            ([token, #"{"success":false,"code":1004}"#], "Список Smart Life · код 1004"),
            ([token, denied, denied], "Список IoT Core · код 28841105")
        ] {
            do {
                _ = try await client(SmartLifeReplies(input)).devices()
                XCTFail("Unexpected success")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(message), "\(error.localizedDescription)")
            }
        }
    }

    func testMaskedSecretCannotBeSent() async {
        let replies = SmartLifeReplies([])
        for masked in ["*********", "xxx•••", "●●●", "＊＊＊"] {
            let invalid = SmartLifeAccount(region: .centralEurope, clientID: "test", secret: masked, uid: "test")
            XCTAssertTrue(invalid.validationError?.contains("скрывающие") == true)
            let api = SmartLifeAPI(account: invalid) { try await replies.send($0) }
            do {
                _ = try await api.devices()
                XCTFail("Mask accepted")
            } catch {}
        }
        let requests = await replies.requests
        XCTAssertTrue(requests.isEmpty)
    }

    // Generated by the local desktop helper using synthetic values only.
    private let desktopQR = "HSL1.AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaG7izDupna+Puci4dAOeC7v2jPiUEzYh0WHWMsE3" +
            "9yxDyTYc7pPjR5QgJKICXxnVJsesHtf51WMe51Dtg8Rqs0GulsQvU+gEByQVhOp4SPmZhzve2c2xjNbh" +
            "gUGuTay5p8waOkYRXD4Qpy+SP8xz7eOOJRabawqaXKIgLAeMWBe1duYU="

    func testDesktopTransferOpensAndPreservesLeadingZeros() throws {
        let linked = try SmartLifeTransfer.open(desktopQR, digits: "00001234567890123456",
            now: Date(timeIntervalSince1970: 1700000010))
        XCTAssertEqual(linked, SmartLifeAccount(region: .centralEurope, clientID: "fixture_client",
                                                secret: "sampleKey", uid: "linked123"))
    }

    func testDesktopTransferRejectsWrongCodeExpiredOrModifiedPayload() {
        let digits = "00001234567890123456"
        let modified = String(desktopQR.prefix(65)) + "!!" + String(desktopQR.dropFirst(67))
        let changed = String(desktopQR.prefix(36)) + (desktopQR.dropFirst(36).first == "A" ? "B" : "A")
            + String(desktopQR.dropFirst(37))
        for (code, number, time) in [(desktopQR, "0", 1700000010), (desktopQR, "10001234567890123456", 1700000010),
            (desktopQR, digits, 1700000300), (desktopQR, digits, 1699999500),
            (modified, digits, 1700000010), (changed, digits, 1700000010),
            ("https://example.invalid", digits, 1700000010)] {
            XCTAssertThrowsError(try SmartLifeTransfer.open(code, digits: number,
                now: Date(timeIntervalSince1970: Double(time)))) { error in
                XCTAssertFalse(error.localizedDescription.contains("sampleKey"))
                XCTAssertFalse(error.localizedDescription.contains(number.count == 20 ? number : "linked123"))
            }
        }
    }
}
