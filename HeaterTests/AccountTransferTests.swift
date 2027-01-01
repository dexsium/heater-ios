import XCTest
@testable import Heater

final class AccountTransferTests: XCTestCase {
    private let raw = String(repeating: "-_", count: 21) + "w"
    private let owner = String(repeating: "A", count: 43)
    private var qr: String { "HeaterTransfer1." + raw }

    @MainActor func testServerRelinkRequiresMatchingHeaterAndPreservesExistingKeyOnFailure() async throws {
        let code = try XCTUnwrap(AccountTransferCode(qr))
        var saved: String? = "old-token"
        var ids: Set<String> = ["heater-one"]
        var flow = ServerRelink(deviceIDs: { ids }, load: { saved }, save: { saved = $0 },
                                exchange: { _ in "new-token" },
                                fetch: { _ in [CloudDeviceSummary(deviceID: "other", moduleID: nil, slot: 1, parentID: nil)] })
        do { try await flow.run(using: code); XCTFail("Expected mismatch") }
        catch RestoreFailure.differentDevices {}
        XCTAssertEqual(saved, "old-token")
        flow.fetch = { _ in ids = ["changed"]; return [CloudDeviceSummary(deviceID: "heater-one", moduleID: nil, slot: 1, parentID: nil)] }
        do { try await flow.run(using: code); XCTFail("Expected changed cards") }
        catch RestoreFailure.existingOwner {}
        XCTAssertEqual(saved, "old-token")
        ids = ["heater-one"]
        flow.fetch = { _ in [CloudDeviceSummary(deviceID: "heater-one", moduleID: nil, slot: 1, parentID: nil)] }
        try await flow.run(using: code)
        XCTAssertEqual(saved, "new-token")
        XCTAssertEqual(ids, ["heater-one"])
    }

    func testOnlyCanonicalAccountCodesReachTheFixedEndpoint() throws {
        let code = try XCTUnwrap(AccountTransferCode(qr))
        for bad in [raw, "HSL1." + raw, "https://example.com/" + qr, qr + "=", qr + "\n", " " + qr,
                    qr.lowercased(), String(qr.dropLast()), String(qr.dropLast()) + "x",
                    qr.replacingOccurrences(of: "_", with: "/"), qr.replacingOccurrences(of: "-", with: "+")] {
            XCTAssertNil(AccountTransferCode(bad))
        }
        XCTAssertFalse(QRScanner.Purpose.smartLife.accepts(qr))
        XCTAssertFalse(QRScanner.Purpose.heaterAccount.accepts("HSL1." + raw))
        let request = try code.request()
        XCTAssertEqual(request.url?.absoluteString, CloudDefaults.address + "/v1/accounts/transfer")
        XCTAssertEqual(request.url?.scheme, "https")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        let json = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(request.httpBody))
        XCTAssertEqual(json, ["code": raw])
    }

    func testOnlySuccessfulResponseFromSameURLWithFreshCredentialIsAccepted() throws {
        let code = try XCTUnwrap(AccountTransferCode(qr))
        let endpoint = try XCTUnwrap(code.request().url)
        func decode(_ status: Int, token: String, url: URL? = nil) throws -> String {
            let http = try XCTUnwrap(HTTPURLResponse(url: url ?? endpoint, statusCode: status,
                                                     httpVersion: nil, headerFields: nil))
            return try code.ownerToken(data: JSONEncoder().encode(["owner_token": token]), response: http)
        }
        XCTAssertEqual(try decode(200, token: owner), owner)
        XCTAssertThrowsError(try decode(200, token: owner, url: URL(string: "https://example.com")))
        for invalid in [raw, "too-short", owner + "=", String(owner.dropLast()) + "B"] {
            XCTAssertThrowsError(try decode(200, token: invalid))
        }
        let failures: [(Int, RestoreFailure)] = [(307, .exchange), (401, .rejected), (410, .rejected),
                                                 (429, .rateLimited), (503, .exchange)]
        for (status, expected) in failures {
            XCTAssertThrowsError(try decode(status, token: owner)) {
                XCTAssertEqual($0 as? RestoreFailure, expected)
            }
        }
    }

    func testInsertOnlyPreservesKeychainItemOnSignedDevice() throws {
        // A unique, non-synchronising test key never touches the production account.
        let account = "pending:transfer-test-\(UUID().uuidString)"
        defer { try? CloudTokenStore.remove(account: account) }
        do { try CloudTokenStore.save("original", account: account, replaceExisting: false) }
        catch let error as NSError {
            #if targetEnvironment(simulator)
            if error.domain == NSOSStatusErrorDomain && error.code == -34018 {
                throw XCTSkip("Симулятор без доступа к связке ключей.")
            }
            #endif
            throw error
        }
        XCTAssertThrowsError(try CloudTokenStore.save("replacement", account: account, replaceExisting: false))
        XCTAssertEqual(try CloudTokenStore.load(account: account), "original")
    }

    @MainActor func testSuccessfulSignInSavesCredentialAndRestoresCards() async throws {
        let code = try XCTUnwrap(AccountTransferCode(qr))
        var saved: String?
        var cards: [String] = []
        let token = owner
        let flow = DeviceRestoration(isEmpty: { cards.isEmpty }, restore: { cards = $0.map(\.deviceID) },
            load: { saved }, save: { saved = $0 }, exchange: { _ in token },
            fetch: { key in
                XCTAssertEqual(key, token)
                XCTAssertEqual(saved, token)
                return [CloudDeviceSummary(deviceID: "one", moduleID: nil, slot: 1, parentID: nil)]
            })
        let found = try await flow.run(using: code)
        XCTAssertTrue(found)
        XCTAssertEqual(cards, ["one"])
    }

    @MainActor func testOfflineAfterSavingOnlyRetriesDeviceRead() async throws {
        let code = try XCTUnwrap(AccountTransferCode(qr))
        var saved: String?
        var cards: [String] = []
        var exchanges = 0
        let token = owner
        var flow = DeviceRestoration(isEmpty: { cards.isEmpty }, restore: { cards = $0.map(\.deviceID) },
            load: { saved }, save: { saved = $0 }, exchange: { _ in exchanges += 1; return token },
            fetch: { key in
                XCTAssertEqual(key, saved)
                throw URLError(.notConnectedToInternet)
            })
        do { _ = try await flow.run(using: code); XCTFail("Expected failure") }
        catch RestoreFailure.devices {}
        XCTAssertEqual(saved, token)
        XCTAssertTrue(cards.isEmpty)
        XCTAssertThrowsError(try flow.checkTransferAllowed())
        flow.fetch = { _ in [CloudDeviceSummary(deviceID: "one", moduleID: nil, slot: nil, parentID: nil)] }
        let found = try await flow.run(using: nil)
        XCTAssertTrue(found)
        XCTAssertEqual(cards, ["one"])
        XCTAssertEqual(exchanges, 1)
    }

    @MainActor func testConflictsBeforeDuringAndAfterExchangeNeverReplaceKeysOrCards() async throws {
        let code = try XCTUnwrap(AccountTransferCode(qr))
        var empty = true
        var saved: String? = "existing"
        let token = owner
        var flow = DeviceRestoration(isEmpty: { empty }, restore: { _ in XCTFail("Unexpected restore") },
            load: { saved }, save: { _ in XCTFail("Unexpected save") },
            exchange: { _ in XCTFail("Unexpected exchange"); return token },
            fetch: { _ in XCTFail("Unexpected fetch"); return [] })
        do { _ = try await flow.run(using: code); XCTFail() } catch RestoreFailure.existingOwner {}
        saved = nil
        empty = false
        do { _ = try await flow.run(using: code); XCTFail() } catch RestoreFailure.existingDevices {}
        empty = true
        flow.exchange = { _ in saved = "synced"; return token }
        do { _ = try await flow.run(using: code); XCTFail() } catch RestoreFailure.existingOwner {}
        saved = nil
        flow.exchange = { _ in empty = false; return token }
        do { _ = try await flow.run(using: code); XCTFail() } catch RestoreFailure.existingDevices {}
        empty = true
        flow.exchange = { _ in token }
        flow.save = { _ in throw URLError(.cannotWriteToFile) }
        do { _ = try await flow.run(using: code); XCTFail() } catch RestoreFailure.saveKey {}
        flow.save = { saved = $0 }
        flow.fetch = { _ in empty = false; return [] }
        do { _ = try await flow.run(using: code); XCTFail() } catch RestoreFailure.existingDevices {}
        empty = true
        flow.fetch = { _ in saved = "changed"; return [] }
        do { _ = try await flow.run(using: nil); XCTFail() } catch RestoreFailure.existingOwner {}
    }
}
