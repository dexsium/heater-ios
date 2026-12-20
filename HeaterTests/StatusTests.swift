import XCTest
@testable import Heater

private final class RecordingArchiveStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = "/v1/devices/test/v1-recordings"
        guard let url = request.url, url.query == "extended=1",
              url.path == path || url.path == path + "/7" else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let tag = request.httpMethod == "POST" ? "running" : "standby"
        let session = #"{"id":7,"at":1000,"seconds":60,"elapsed":60000,"received":1,"lost":0,"tag":"\#(tag)","updated":61000,"state":"complete","build":37,"extraReceived":1}"#
        let body = url.path == path
            ? #"{"availability":"ready","now":61000,"sessions":[\#(session)]}"#
            : #"{"session":\#(session),"rows":[[12,"803C010203"]]}"#
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class StatusTests: XCTestCase {
    private func adjustmentSample(_ level: Int, seq: Int, age: Int = 0) -> String {
        #"{"online":true,"commandPending":false,"state":"RUNNING","version":"V1","mode":"MANUAL","powerLevel":\#(level),"radioValid":true,"radioAgeMs":30,"radioSeq":\#(seq),"v1Control":true,"v1AgeMs":{"control":\#(age)},"errorName":"NORMAL"}"#
    }

    func testAdjustmentWaitIncludesAllExpectedFieldsAndRefusesExpiredSettings() throws {
        func body(_ raw: String) throws -> [String: Any] {
            let reading = try JSONDecoder().decode(HeaterStatus.self, from: Data(raw.utf8))
            let data = try CloudClient.adjustmentBody(commandID: UUID(), action: "up", targetMode: nil, expected: reading)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        }
        let v1 = try body(adjustmentSample(5, seq: 100))
        XCTAssertEqual(v1["expected_mode"] as? String, "MANUAL")
        XCTAssertEqual(v1["expected_version"] as? String, "V1")
        XCTAssertEqual(v1["expected_value"] as? Int, 5)
        XCTAssertEqual(v1["wait_ms"] as? Int, 2200)
        XCTAssertThrowsError(try body(adjustmentSample(5, seq: 100, age: 30_000))) { error in
            guard case CloudClient.Failure.conflict = error else { return XCTFail("Expected a conflict") }
        }
        let v2 = try body(#"{"state":"RUNNING","version":"V2","mode":"AUTO","setpoint":23,"radioValid":true,"radioAgeMs":10}"#)
        XCTAssertNil(v2["wait_ms"])
        XCTAssertEqual(v2["expected_value"] as? Int, 23)
    }

    func testEmbeddedV1ConfirmationRequiresFreshOnlineExactStepAndNewFrame() throws {
        let old = try JSONDecoder().decode(HeaterStatus.self, from: Data(adjustmentSample(5, seq: 100).utf8))
        func check(_ sample: String, result: String = "sent_unconfirmed") throws -> HeaterStatus? {
            let raw = #"{"result":"\#(result)","status":\#(sample)}"#
            let response = try JSONDecoder().decode(CloudPowerResponse.self, from: Data(raw.utf8))
            return response.confirmedV1Adjustment("up", from: old, desiredMode: nil, sentSetting: 5)
        }
        let fresh = adjustmentSample(6, seq: 101)
        XCTAssertEqual(try check(fresh)?.powerLevel, 6)
        XCTAssertNil(try check(fresh, result: "reject"))
        XCTAssertNil(try check(adjustmentSample(6, seq: 100)))
        XCTAssertNil(try check(adjustmentSample(5, seq: 101)))
        XCTAssertNil(try check(adjustmentSample(6, seq: 101, age: 30_000)))
        XCTAssertNil(try check(fresh.replacingOccurrences(of: #""online":true"#, with: #""online":false"#)))
        XCTAssertNil(try check(fresh.replacingOccurrences(of: #""commandPending":false"#, with: #""commandPending":true"#)))
        let legacy = try JSONDecoder().decode(CloudPowerResponse.self, from: Data(#"{"result":"sent_unconfirmed"}"#.utf8))
        XCTAssertNil(legacy.confirmedV1Adjustment("up", from: old, desiredMode: nil, sentSetting: 5))
    }

    func testFaultGuideUsesNamesForLocalAndCloudReports() throws {
        let fields = ["UNDERVOLTAGE", "OVERVOLTAGE", "SPARK PLUG", "OIL PUMP", "OVERHEAT",
                      "MOTOR", "DISCONNECT", "EXTINGUISHED", "SENSOR", "IGNITION"]
        let decoder = JSONDecoder()
        XCTAssertEqual(HeaterFault.allCases.map(\.code), (1...12).map { String(format: "E-%02d", $0) })
        for fault in HeaterFault.allCases {
            XCTAssertFalse(fault.guide.cause.isEmpty)
            XCTAssertFalse(fault.guide.action.isEmpty)
        }
        for (index, name) in fields.enumerated() {
            let version = [2, 3, 7, 8].contains(index) ? "V1" : "V2"
            let data = Data(#"{"online":true,"state":"OFF","version":"\#(version)","radioValid":true,"radioAgeMs":1,"errorName":"\#(name)","errorCode":12}"#.utf8)
            let local = try decoder.decode(HeaterStatus.self, from: data)
            let remote = try decoder.decode(CloudDeviceStatus.self, from: data).onlineReading()
            let expected = HeaterFault.allCases[index]
            for sample in [local, remote] {
                let state = HeaterFaultState(status: sample)
                XCTAssertEqual(state, .fault(expected))
                XCTAssertEqual(state.buttonTitle, "Есть ошибка")
                XCTAssertEqual(sample.russianError, expected.title)
            }
        }
    }

    func testRecordingKeepsRepeatedRowsInOrderAndExportsOnlyTelemetry() throws {
        let payload = #"{"session":{"id":941781,"at":1800000000123,"seconds":60,"elapsed":60000,"received":3,"lost":2,"tag":"priming","updated":1800000060123,"state":"partial"},"rows":[[30,"3100068E0F"],[30,"3100068E0F"],[59999,"3B00068E0F"]]}"#
        func decode(_ input: String) throws -> V1RecordingDetail {
            try JSONDecoder().decode(V1RecordingDetail.self, from: Data(input.utf8))
        }
        let detail = try decode(payload)
        XCTAssertEqual(detail.rows.map(\.offset), ["00:00.030", "00:00.030", "00:59.999"])
        XCTAssertEqual(detail.session.tag, .priming)
        XCTAssertEqual(detail.session.lost, 2)
        XCTAssertEqual(detail.session.remaining, "00:00")
        XCTAssertFalse(detail.session.active)
        XCTAssertTrue(detail.csv.contains("1,30,31 00 06 8E 0F,priming"))
        XCTAssertTrue(detail.csv.contains("2,30,31 00 06 8E 0F,priming"))
        XCTAssertTrue(detail.csv.contains(",60,partial,2"))
        XCTAssertFalse(detail.csv.contains("941781"))
        for invalid in ["-1", "12", "60000"] {
            XCTAssertThrowsError(try decode(payload.replacingOccurrences(of: "59999", with: invalid)))
        }
        XCTAssertThrowsError(try decode(payload.replacingOccurrences(of: "3B00068E0F", with: "2B00068E0F")))
        XCTAssertThrowsError(try decode(payload.replacingOccurrences(of: "3B00068E0F", with: "3B00068E0F00")))
    }

    func testRecordingDoesNotDeclareStartBeforeTheControllerAcknowledges() throws {
        let json = #"{"availability":"ready","now":1800000000000,"sessions":[{"id":2,"at":1800000000000,"seconds":300,"elapsed":0,"received":0,"lost":0,"tag":"other","updated":1800000000000,"state":"pending"}]}"#
        let index = try JSONDecoder().decode(V1Recordings.self, from: Data(json.utf8))
        XCTAssertFalse(index.canStart)
        XCTAssertEqual(index.active?.title, "Ждём подтверждения пульта")
        XCTAssertEqual(index.active?.remaining, "05:00")
        XCTAssertFalse(V1Recordings(availability: "offline", now: 0, sessions: []).canStart)
        XCTAssertTrue(V1Recordings(availability: "ready", now: 0, sessions: []).canStart)
    }

    func testAllRecordingRequestsAskForExtendedReplies() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RecordingArchiveStub.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = try CloudClient(baseURL: XCTUnwrap(URL(string: "https://heater.example")),
                                     ownerToken: String(repeating: "x", count: 48), session: session)
        let index = try await client.recordings(deviceID: "test")
        let started = try await client.startRecording(deviceID: "test", seconds: 60, tag: .running)
        let detail = try await client.recording(deviceID: "test", id: 7)
        let marked = try await client.recording(deviceID: "test", id: 7, tag: .running)
        XCTAssertEqual(index.sessions.first?.build, 37)
        XCTAssertEqual(index.sessions.first?.tag, .standby)
        XCTAssertEqual(started.sessions.first?.tag, .running)
        XCTAssertEqual(started.sessions.first?.extraReceived, 1)
        XCTAssertEqual(detail.session.tag, .standby)
        XCTAssertEqual(marked.session.tag, .running)
        XCTAssertEqual(detail.rows.first?.raw, "803C010203")
        XCTAssertEqual(marked.rows.first?.raw, detail.rows.first?.raw)
    }

    func testRecordingReplyFamiliesAndDirectionByBuild() throws {
        func decode(_ code: String, build: Int?, extras: Int = 1) throws -> V1RecordingDetail {
            let version = build.map { "," + #""build":\#($0)"# } ?? ""
            let json = #"{"session":{"id":72191,"at":1000,"seconds":60,"elapsed":60000,"received":2,"lost":0,"tag":"running","updated":61000,"state":"complete","extraReceived":\#(extras)\#(version)},"rows":[[12,"312C01100F"],[12,"\#(code)"]],"transmissions":[[8,"2900000000"],[12,"2BAA800000"]],"adjustments":[{"action":"down"}]}"#
            return try JSONDecoder().decode(V1RecordingDetail.self, from: Data(json.utf8))
        }
        for code in ["3C00000000", "3FFFFFFFFF", "B000000000", "BFFFFFFFFF", "803C112233", "003C445566"] {
            XCTAssertThrowsError(try decode(code, build: nil))
            XCTAssertThrowsError(try decode(code, build: 36))
            let detail = try decode(code, build: 37)
            XCTAssertEqual(detail.rows.map(\.raw), ["312C01100F", code])
            XCTAssertEqual(detail.rows.map(\.isExtra), [false, true])
            XCTAssertEqual(detail.session.received, 2)
            XCTAssertEqual(detail.session.extraReceived, 1)
            XCTAssertTrue(detail.csv.contains("2,12,\(detail.rows[1].bytes),running"))
        }
        for code in ["0000000000", "003D112233", "803B112233", "4000000000", "AFFFFFFFFF",
                     "C000000000", "FFFFFFFFFF", "2900000000"] {
            XCTAssertThrowsError(try decode(code, build: 37))
            XCTAssertNoThrow(try decode(code, build: 38))
        }
        XCTAssertThrowsError(try decode("3100068E0F", build: 38, extras: 1))
        XCTAssertThrowsError(try decode("803C112233", build: 37, extras: 0))
        for malformed in ["RFF00000000", "FF000000", "FF0000000G", "FF00000000AA", "FF00000１"] {
            XCTAssertThrowsError(try decode(malformed, build: 38))
        }
        // One incoming echo also occurs in TX. Only the received copy belongs in the CSV.
        let echo = try decode("2900000000", build: 38)
        XCTAssertEqual(echo.rows.map(\.ms), [12, 12])
        XCTAssertEqual(echo.csv.components(separatedBy: "29 00 00 00 00").count, 2)
        XCTAssertFalse(echo.csv.contains("2B AA 80 00 00"))
        XCTAssertFalse(echo.csv.contains("down"))
        XCTAssertFalse(echo.csv.contains("72191"))
    }

    func testV1CountdownOnlyEndsWhenServerFinishes() {
        let start = ContinuousClock.now
        for duration in [60, 180, 300] {
            var timer = V1RecordingCountdown()
            func report(_ state: String, _ elapsed: Int, _ stamp: Int, lag: Int = 0) -> V1Recordings {
                let entry = V1Recording(id: 17, at: 1000, seconds: duration, elapsed: elapsed, received: 0,
                                        lost: 0, updated: stamp - lag, tag: .running, state: state)
                return V1Recordings(availability: "busy", now: stamp, sessions: [entry])
            }
            XCTAssertNil(timer.label(at: start))
            timer.accept(report("pending", 0, 1000), at: start)
            XCTAssertEqual(timer.label(at: start), "Запись V1 · ждём пульт")
            XCTAssertEqual(timer.remaining(at: start.advanced(by: .seconds(3))), duration)
            timer.accept(report("recording", 1000, 3000, lag: 1000), at: start)
            XCTAssertEqual(timer.remaining(at: start), duration - 2)
            XCTAssertEqual(timer.timeText(at: start), String(format: "%02d:58", duration / 60 - 1))
            let later = start.advanced(by: .seconds(11))
            XCTAssertEqual(timer.remaining(at: later), duration - 13)
            timer.accept(report("recording", 1000, 3100), at: later)
            XCTAssertEqual(timer.remaining(at: later), duration - 13)
            let end = start.advanced(by: .seconds(duration))
            XCTAssertEqual(timer.remaining(at: end), 0)
            XCTAssertNotNil(timer.label(at: end))
            timer.accept(report("uploading", duration * 1000, 400000), at: end)
            XCTAssertEqual(timer.label(at: end), "Сохраняем запись V1…")
            timer.accept(report("complete", duration * 1000, 400100), at: end)
            XCTAssertNil(timer.label(at: end))
            timer.accept(report("recording", 10000, 30000), at: end)
            XCTAssertNil(timer.label(at: end))
        }
    }

    func testV1CountdownReattachAndInterrupt() {
        let now = ContinuousClock.now
        var timer = V1RecordingCountdown()
        var item = V1Recording(id: 2, at: 1000, seconds: 180, elapsed: 89100, received: 23,
                               lost: 0, updated: 90200, tag: .other, state: "recording")
        timer.accept(V1Recordings(availability: "ready", now: 91200, sessions: [item]), at: now)
        XCTAssertEqual(timer.label(at: now), "Запись V1 · 01:30")
        XCTAssertEqual(timer.label(at: now.advanced(by: .seconds(5))), "Запись V1 · 01:25")
        for state in ["partial", "interrupted"] {
            let ended = V1Recording(id: item.id, at: item.at, seconds: item.seconds, elapsed: item.elapsed,
                                    received: 23, lost: 1, updated: 92000, tag: .other, state: state)
            var copy = timer
            copy.accept(V1Recordings(availability: "ready", now: 92000, sessions: [ended]), at: now)
            XCTAssertNil(copy.label(at: now))
        }
        item = V1Recording(id: 3, at: 95000, seconds: 300, elapsed: 0, received: 0,
                           lost: 0, updated: 95000, tag: .other, state: "recording")
        timer.accept(V1Recordings(availability: "busy", now: 95000, sessions: [item]), at: now)
        XCTAssertEqual(timer.timeText(at: now), "05:00")
    }

    func testV1JournalKeepsPanelLabelSeparateFromRecognition() throws {
        let packet = #"{"nominal":12,"entries":[{"id":42,"at":1230,"last":1231,"kind":"unknown","version":"V1","build":29,"hits":2,"raw":"3100658E0E","prior":"3100068E0F","following":"3100068E0E","panel":12,"device":"not-exported"}]}"#
        let journal = try JSONDecoder().decode(FaultJournal.self, from: Data(packet.utf8))
        XCTAssertEqual(journal.nominal, 12)
        let entry = try XCTUnwrap(journal.entries.first)
        XCTAssertEqual(entry.panelCode, "E-12")
        XCTAssertEqual(entry.title, "Неизвестный ответ")
        XCTAssertNil(entry.name)
        XCTAssertTrue(entry.export.contains("31 00 65 8E 0E × 2"))
        XCTAssertTrue(entry.export.contains("31 00 06 8E 0F"))
        XCTAssertTrue(entry.export.contains("31 00 06 8E 0E"))
        XCTAssertTrue(entry.export.contains("E-12"))
        XCTAssertFalse(entry.export.contains("not-exported"))
        XCTAssertNil(FaultJournal.Entry.bytes("3100658E0E11"))
        XCTAssertNil(FaultJournal.Entry.bytes("3100ZZ8E0E"))
    }

    func testRepeatedV1EpisodesDoNotSilentlyAssignCodes() throws {
        func event(_ id: Int, _ raw: String, _ panel: Int?) -> FaultJournal.Entry {
            .init(id: id, at: 100, last: 120, kind: "unknown", version: "V1", build: 29,
                  name: nil, voltage: nil, hits: 88, raw: raw, prior: nil, following: nil, panel: panel)
        }
        let first = event(1, "3100658E00", nil)
        let other = event(2, "3168658E00", 3)
        XCTAssertNil(FaultJournal(nominal: 0, entries: [first, other]).comparison(for: first))
        let journal = FaultJournal(nominal: 0, entries: [first, other, event(3, "3100658E09", 5),
                                                        event(4, "3100650E01", 5), event(5, "3100650EFF", 11)])
        let text = try XCTUnwrap(journal.comparison(for: first))
        XCTAssertTrue(text.contains("E-05 × 2"))
        XCTAssertTrue(text.contains("E-11 × 1"))
        XCTAssertTrue(text.contains("Коды различаются"))
        XCTAssertFalse(text.contains("E-03"))
        XCTAssertNil(first.panelCode)
        XCTAssertEqual(first.title, "Неизвестный ответ")
    }

    func testVoltageAdviceDoesNotInventAFault() throws {
        let json = #"{"online":true,"state":"OFF","version":"V1","radioValid":true,"radioAgeMs":1,"errorName":"NORMAL","voltage":18,"v1AgeMs":{"voltage":0},"supplyNominal":12}"#
        let status = try JSONDecoder().decode(CloudDeviceStatus.self, from: Data(json.utf8)).onlineReading()
        XCTAssertEqual(status.supplyNominal, 12)
        XCTAssertEqual(SupplyWarning.check(status.displayVoltage, nominal: 12), .high)
        XCTAssertEqual(HeaterFaultState(status: status), .clear)
        XCTAssertNil(SupplyWarning.check(18, nominal: 0))
        XCTAssertNil(SupplyWarning.check(18, nominal: 24))
        XCTAssertNil(SupplyWarning.check(32, nominal: 24))
        XCTAssertEqual(SupplyWarning.check(33, nominal: 24), .high)
        XCTAssertEqual(SupplyWarning.check(17, nominal: 24), .low)
        XCTAssertEqual(SupplyWarning.check(11, nominal: 0), .low)
        XCTAssertNil(SupplyWarning.check(11.5, nominal: 12))
        XCTAssertNil(SupplyWarning.check(17, nominal: 12))
        XCTAssertNil(SupplyWarning.check(nil, nominal: 12))
        XCTAssertNil(SupplyWarning.check(.nan, nominal: 12))
    }

    func testFaultButtonRequiresFreshConfirmedReading() throws {
        func reading(_ name: String?, age: Int = 0, valid: Bool = true,
                     version: String = "V1", searching: Bool = false) throws -> HeaterFaultState {
            var data: [String: Any] = ["state": "OFF", "version": version, "radioAgeMs": age,
                                       "radioValid": valid, "errorCode": 12,
                                       "radio": ["chip": "ready", "paired": true, "searching": searching]]
            data["errorName"] = name
            let sample = try JSONDecoder().decode(HeaterStatus.self, from: JSONSerialization.data(withJSONObject: data))
            return HeaterFaultState(status: sample)
        }
        XCTAssertEqual(HeaterFaultState(status: nil).buttonTitle, "Нет данных")
        XCTAssertEqual(try reading("NORMAL").buttonTitle, "Нет ошибок")
        XCTAssertEqual(try reading("OIL PUMP"), .fault(.pump))
        XCTAssertEqual(try reading("OIL PUMP", age: 30_000), .unavailable)
        XCTAssertEqual(try reading("NORMAL", valid: false), .unavailable)
        XCTAssertEqual(try reading("NORMAL", searching: true), .unavailable)
        XCTAssertEqual(try reading("NORMAL", version: "V3"), .unavailable)
        XCTAssertEqual(try reading(nil), .unavailable)
        XCTAssertEqual(try reading("UNKNOWN"), .unknown)
        XCTAssertEqual(try reading("FUTURE_ERROR"), .unknown)
        XCTAssertEqual(try reading("STANDBY", version: "V2"), .clear)
    }

    func testV1PagesDoNotRenewEachOther() throws {
        func packet(_ ages: String, valid: Bool = true) throws -> HeaterStatus {
            let json = #"{"online":true,"version":"V1","state":"RUNNING","radioValid":\#(valid),"radioAgeMs":0,"errorName":"NORMAL","ambient":19,"case":126,"voltage":12,"mode":"AUTO","setpoint":35,"v1AgeMs":\#(ages)}"#
            return try JSONDecoder().decode(CloudDeviceStatus.self, from: Data(json.utf8)).onlineReading()
        }
        let partial = try packet(#"{"ambient":30000,"heat":0,"voltage":false,"control":200}"#)
        XCTAssertNil(partial.roomTemperature)
        XCTAssertNil(partial.displayVoltage)
        XCTAssertEqual(partial.caseTemperatureText, "126 °C")
        XCTAssertEqual(partial.caseTemperatureDiagnosticText, partial.caseTemperatureText)
        XCTAssertEqual(partial.v1Setting, "Задано 35 °C")
        XCTAssertFalse(partial.completeTelemetry)
        let lost = try packet(#"{"heat":0}"#, valid: false)
        XCTAssertNil(lost.validCaseTemperature)
        XCTAssertNil(lost.russianError)
        let restored = try packet(#"{"voltage":100,"ambient":0}"#)
        XCTAssertNil(restored.v1Setting)
        XCTAssertNil(restored.validCaseTemperature)
        XCTAssertEqual(restored.displayVoltage, 12)
        XCTAssertEqual(restored.roomTemperature, 19)
    }

    func testV1StandbyShowsFreshReadingsAndKeepsHeaterOff() throws {
        let data = Data(#"{"online":true,"state":"OFF","version":"V1","radioAgeMs":100,"radioValid":true,"errorName":"NORMAL","ambient":-2,"voltage":13,"case":0,"v1AgeMs":{"ambient":100,"voltage":100,"heat":30000,"control":30000}}"#.utf8)
        let decoder = JSONDecoder()
        let local = try decoder.decode(HeaterStatus.self, from: data)
        let remote = try decoder.decode(CloudDeviceStatus.self, from: data).onlineReading()
        for status in [local, remote] {
            XCTAssertEqual(status.russianState, "Выключен")
            XCTAssertEqual(status.roomTemperature, -2)
            XCTAssertEqual(status.displayVoltage, 13)
            XCTAssertEqual(status.v1Detail, "Режим ожидания")
            XCTAssertNil(status.validCaseTemperature)
            XCTAssertNil(status.v1Setting)
        }
    }

    func testV1StandbyWithoutMeasurements() throws {
        let data = Data(#"{"state":"OFF","version":"V1","radioAgeMs":0,"radioValid":true,"errorName":"SENSOR","ambient":0,"voltage":0,"case":0,"v1AgeMs":{}}"#.utf8)
        let status = try JSONDecoder().decode(HeaterStatus.self, from: data)
        XCTAssertEqual(status.russianState, "Выключен")
        XCTAssertEqual(status.russianError, "Ошибка датчика")
        XCTAssertNil(status.roomTemperature)
        XCTAssertNil(status.displayVoltage)
        XCTAssertNil(status.validCaseTemperature)
        XCTAssertTrue(status.v1Detail.contains("ожидания"))
    }

    func testControllerIndependentOfRadioAndCloudRoundTrip() throws {
        let packet = Data(#"{"online":true,"state":"UNKNOWN","radioValid":false,"sht31":{"temperature":-3.4,"humidity":0,"ageMs":900}}"#.utf8)
        let cloud = try JSONDecoder().decode(CloudDeviceStatus.self, from: packet)
        for data in [packet, try JSONEncoder().encode(cloud)] {
            let status = try JSONDecoder().decode(HeaterStatus.self, from: data)
            let reading = try XCTUnwrap(status.controllerClimate)
            XCTAssertEqual(reading.temperatureText, "-3,4 °C")
            XCTAssertEqual(reading.humidityText, "0,0 %")
            XCTAssertFalse(reading.isFresh(after: 14.1))
            XCTAssertFalse(status.stablePower)
            XCTAssertNil(status.ambient)
            XCTAssertNil(status.validCaseTemperature)
        }
    }

    func testUnavailableControllerDoesNotInvalidateHeater() throws {
        for input in ["null", "{}", "false", #"{"temperature":0,"humidity":101,"ageMs":0}"#,
                      #"{"temperature":126,"humidity":55,"ageMs":0}"#,
                      #"{"temperature":"0","humidity":55,"ageMs":0}"#,
                      #"{"temperature":0,"humidity":55,"ageMs":15000}"#] {
            let data = Data(#"{"state":"OFF","radioValid":true,"radioAgeMs":0,"sht31":\#(input)}"#.utf8)
            let status = try JSONDecoder().decode(HeaterStatus.self, from: data)
            XCTAssertTrue(status.stablePower)
            XCTAssertNil(status.controllerClimate)
        }
    }

    func testPumpFrequencyRequiresFreshV2Telemetry() throws {
        let decoder = JSONDecoder()
        let fresh = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"RUNNING","version":"V2","radioValid":true,"radioAgeMs":1,"pump":3.2}"#.utf8))
        XCTAssertEqual(fresh.pumpFrequencyText, "3,2 Гц")
        let stale = try decoder.decode(HeaterStatus.self, from: Data(#"{"state":"RUNNING","version":"V2","radioValid":true,"radioAgeMs":30000,"pump":3.2}"#.utf8))
        XCTAssertNil(stale.pumpFrequencyText)
    }
    func testOldSavedDeviceCanStillBeRead() throws {
        let saved = try JSONDecoder().decode(SavedDevice.self, from: Data(#"{"id":"2399C92A-5A40-494F-BEB2-50A9BA1516E9","name":"Отопитель","host":"192.168.1.1"}"#.utf8))
        XCTAssertNil(saved.moduleID)
        XCTAssertNil(saved.enteredSSID)
    }
    func testCaseTemperatureUsesOnlyValidFreshV2Frames() throws {
        let decoder = JSONDecoder()
        func read(_ field: String, valid: Bool = true, age: Int = 0, version: String = "V2") throws -> HeaterStatus {
            try decoder.decode(HeaterStatus.self, from: Data("{\"state\":\"RUNNING\",\"version\":\"\(version)\",\"radioValid\":\(valid),\"radioAgeMs\":\(age)\(field)}".utf8))
        }
        let fresh = try read(",\"case\":126")
        XCTAssertEqual(fresh.caseTemperatureText, "126 °C")
        XCTAssertEqual(fresh.caseTemperatureDiagnosticText, fresh.caseTemperatureText)
        XCTAssertEqual(try read(",\"case\":0").caseTemperatureText, "0 °C")
        for field in ["", ",\"case\":null", ",\"case\":\"bad\"", ",\"case\":-1", ",\"case\":256", ",\"case\":2.5"] {
            let status = try read(field)
            XCTAssertEqual(status.caseTemperatureText, "— °C")
            XCTAssertEqual(status.caseTemperatureDiagnosticText, "Нет данных")
        }
        XCTAssertEqual(try read(",\"case\":126", valid: false).caseTemperatureText, "— °C")
        XCTAssertEqual(try read(",\"case\":126", age: 30000).caseTemperatureText, "— °C")
        XCTAssertEqual(try read(",\"case\":126", version: "V1").caseTemperatureText, "— °C")
        XCTAssertEqual(try read(",\"case\":126").caseTemperatureText, "126 °C") // connection restored
    }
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
    func testOnlyLocalAddressesAccepted() {
        for value in ["192.168.4.1", "10.1.2.3", "172.31.0.4", "100.64.0.1", "heater.local"] {
            XCTAssertTrue(DieselPilotAPI.allowedHost(value), value)
        }
        for value in ["8.8.8.8", "172.32.0.1", "example.com", "heater.local.evil.com", "010.1.2.3", "192.168.1.1:80", "user@heater.local"] {
            XCTAssertFalse(DieselPilotAPI.allowedHost(value), value)
        }
    }
    func testFreshnessExpiresWithoutAnotherPoll() async throws {
        let value = try JSONDecoder().decode(HeaterStatus.self, from: Data(#"{"state":"OFF","radioValid":true,"radioAgeMs":29990}"#.utf8))
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(value.fresh)
    }
    func testKnownStagesAndUnknownFutureState() throws {
        let values = ["OFF": "Выключен", "STARTUP": "Запуск", "WARMING": "Прогрев", "WARM WAIT": "Ожидание прогрева", "PRE-RUN": "Подготовка к работе", "RUNNING": "Работает", "SHUTDOWN": "Остановка", "SHUTTING": "Завершение работы", "COOLING": "Охлаждение", "FUTURE": "Неизвестное состояние"]
        for (raw, expected) in values {
            let data = try JSONSerialization.data(withJSONObject: ["state": raw])
            XCTAssertEqual(try JSONDecoder().decode(HeaterStatus.self, from: data).russianState, expected)
        }
    }

}
