import Foundation

@main
struct CheckDeviceTelemetry {
    static func checkComponentPages() throws {
        func sample(_ page: Int, _ state: String, _ age: Int = 0, fault: String = "NORMAL") throws -> HeaterStatus {
            let input = #"{"online":true,"state":"\#(state)","version":"V1","radioAgeMs":\#(age),"radioValid":true,"errorName":"\#(fault)","v1Page":\#(page),"mode":"AUTO","ambient":1,"setpoint":35,"v1AgeMs":{"ambient":0,"control":0}}"#
            let data = Data(input.utf8)
            let direct = try JSONDecoder().decode(HeaterStatus.self, from: data)
            let cloud = try JSONDecoder().decode(CloudDeviceStatus.self, from: data).onlineReading()
            precondition(direct.v1Page == cloud.v1Page && direct.v1Page == UInt8(page))
            precondition(HeaterIndicators(direct).page == HeaterIndicators(cloud).page)
            return cloud
        }
        let start = try sample(0x2a, "STARTUP")
        let warming = try sample(0x2e, "WARMING")
        let running = try sample(0x2c, "RUNNING")
        let first = HeaterIndicators(start), second = HeaterIndicators(warming), third = HeaterIndicators(running)
        precondition(first.glowPlug.active && first.fan.active && !first.pump.active && !start.stablePower)
        precondition(second.glowPlug.active && second.fan.active && second.pump.active && !warming.stablePower)
        precondition(third.glowPlug == .glowOff && third.fan == .running && third.pump == .fuel)
        precondition(running.roomTemperature == 1 && running.v1Setting == "Задано 35 °C")
        precondition(running.stablePower && !running.completeTelemetry && running.pumpFrequencyText == nil)
        for missing in [try sample(0x2c, "RUNNING", 30000), try sample(0x2e, "RUNNING"),
                        try sample(0x2f, "RUNNING"), try sample(0x2c, "OFF")] {
            let panel = HeaterIndicators(missing)
            precondition(panel.page == nil && !panel.glowPlug.active && !panel.fan.active && !panel.pump.active)
        }
        let failed = HeaterIndicators(try sample(0x2e, "WARMING", fault: "SPARK PLUG"))
        precondition(failed.glowPlug == .fault && !failed.glowPlug.active)
        let cool = HeaterIndicators(try sample(0x60, "COOLING"))
        precondition(cool.fan.active && cool.purge.active && !cool.pump.active && !cool.glowPlug.active)
        print("V1 component indications passed: 2A, 2E, 2C, loss, fault, cooling")
    }

    static func checkClimateControl() throws {
        let json = #"{"online":true,"state":"OFF","version":"V1","radioValid":true,"radioAgeMs":400,"sht31":{"temperature":-2,"humidity":39,"ageMs":100},"thermostat":[50,2,22,2,1,2,300]}"#
        let raw = Data(json.utf8)
        let local = try JSONDecoder().decode(HeaterStatus.self, from: raw)
        let remote = try JSONDecoder().decode(CloudDeviceStatus.self, from: raw).onlineReading()
        let current = local.climateControl!
        precondition(remote.climateControl == current && current.enabled && current.remaining == 300)
        precondition(remote.controllerClimate?.temperature == -2 && current.target - current.gap == 20)
        let off = ClimateChange(current, enable: false, mode: 1, target: 18, gap: 1, running: false)!
        precondition(off.action == "cl.50.2.22.2.0.0" && !off.confirmed(current))
        let disabled = ClimateControlState([51,2,22,2,0,0,0])!
        precondition(off.confirmed(disabled))
        let on = ClimateChange(disabled, enable: true, mode: 2, target: 24, gap: 3, running: false)!
        precondition(on.action == "cl.51.2.24.3.1.0")
        precondition(!on.confirmed(ClimateControlState([52,2,24,3,0,6,0])!))
        precondition(on.confirmed(ClimateControlState([52,2,24,3,1,2,300])!))
        precondition(ClimateControlState([51,2,22,2,1,6,0]) == nil)
        precondition(ClimateControlState([51,2,22,2,1,2]) == nil)
        precondition(ClimateChange(disabled, enable: true, mode: 1, target: 36, gap: 2, running: true) == nil)
        precondition(ClimateChange(disabled, enable: true, mode: 1, target: 22, gap: 2, running: false)?.action == "cl.51.1.22.2.1.0")
    }

    @MainActor static func main() async throws {
        try checkClimateControl()
        let custom = "https://example.com"
        for origin in CloudDefaults.previousAccounts {
            let item = SavedDevice(name: "Гараж", host: "192.0.2.10", cloudDeviceID: "device-one", cloudBaseURL: origin, moduleID: "0123456789AB", enteredSSID: "test")
            var values = [item, SavedDevice(name: "Локальный", host: "192.0.2.11"),
                          SavedDevice(name: "Личный", host: "192.0.2.12", cloudBaseURL: custom)]
            precondition(CloudDefaults.migrateDevices(&values))
            precondition(!CloudDefaults.migrateDevices(&values))
            precondition(values[0].id == item.id && values[0].cloudDeviceID == item.cloudDeviceID)
            precondition(values[0].moduleID == item.moduleID && values[0].enteredSSID == item.enteredSSID)
            precondition(values[0].cloudBaseURL == CloudDefaults.address)
            precondition(values[1].cloudBaseURL == nil && values[2].cloudBaseURL == custom)
            precondition(CloudDefaults.migrated(origin + "other") == origin + "other")
        }
        print("Migration passed")
        let decoder = JSONDecoder()
        func cloud(_ json: String) throws -> HeaterStatus {
            try decoder.decode(CloudDeviceStatus.self, from: Data(json.utf8)).onlineReading()
        }
        let idlePacket = #"{"online":true,"state":"OFF","version":"V1","ambient":-2,"voltage":13,"radioValid":true,"radioAgeMs":20,"v1AgeMs":{"ambient":20,"voltage":20}}"#
        let idleStatus = try cloud(idlePacket)
        precondition(idleStatus.v1Detail == "Режим ожидания" && idleStatus.roomTemperature == -2 && idleStatus.displayVoltage == 13)
        precondition(idleStatus.state == "OFF" && idleStatus.v1Setting == nil && idleStatus.validCaseTemperature == nil)
        // Check the exact text shown on the right, not just the received number.
        for mode in ["OFF", "STARTUP", "WARMING", "RUNNING"] {
            for degrees in -29...4 {
                let input = idlePacket.replacingOccurrences(of: "OFF", with: mode)
                    .replacingOccurrences(of: #""ambient":-2"#, with: #""ambient":\#(degrees).0"#)
                let local = try decoder.decode(HeaterStatus.self, from: Data(input.utf8))
                let reply = try decoder.decode(CloudDeviceStatus.self, from: Data(input.utf8))
                let probe = RemoteRoomSample(reply)
                precondition(probe.server == degrees && probe.dashboard == probe.serverText)
                precondition(probe.report.contains("\(degrees) °C"))
                for value in [local, try cloud(input)] {
                    let dashboard = DashboardClimate(status: value)
                    precondition(dashboard.roomTemperature == "\(degrees) °C")
                    precondition(dashboard.controllerTemperature == "—")
                }
                let stale = try cloud(input.replacingOccurrences(of: #""ambient":20,"voltage""#, with: #""ambient":30000,"voltage""#))
                precondition(DashboardClimate(status: stale).roomTemperature == "—")
                let offline = input.replacingOccurrences(of: #""online":true"#, with: #""online":false"#)
                let noReading = RemoteRoomSample(try decoder.decode(CloudDeviceStatus.self, from: Data(offline.utf8)))
                precondition(noReading.dashboard == "—" && noReading.server == nil)
            }
        }
        print("V1 signed room readings, zero and stale readings passed locally and through relay JSON")
        // A 31/00 idle reading verified on the original remote and the ESP32.
        let ten = #"{"online":true,"state":"OFF","version":"V1","ambient":10.0,"voltage":13.0,"radioValid":true,"radioAgeMs":50,"v1AgeMs":{"ambient":50,"voltage":50}}"#
        let directTen = try decoder.decode(HeaterStatus.self, from: Data(ten.utf8))
        let cloudTen = try cloud(ten)
        for reading in [directTen, cloudTen] {
            precondition(reading.roomTemperature == 10 && reading.displayVoltage == 13)
            precondition(DashboardClimate(status: reading).roomTemperature == "10 °C")
        }
        let same = V1TemperatureCheck(local: directTen, cloud: cloudTen)
        precondition(same.difference == 0 && same.local!.ageMs >= 50 && same.cloud!.ageMs >= 50)
        let eleven = try cloud(ten.replacingOccurrences(of: "10.0", with: "11.0"))
        let offset = V1TemperatureCheck(local: directTen, cloud: eleven)
        precondition(offset.difference == 1 && offset.local?.degrees == 10 && offset.cloud?.degrees == 11)
        precondition(V1TemperatureCheck(local: eleven, cloud: directTen).difference == -1)
        precondition(DashboardClimate(status: eleven).roomTemperature == "11 °C")
        precondition(V1TemperatureCheck(local: idleStatus, cloud: idleStatus).difference == 0)
        let changedState = try cloud(ten.replacingOccurrences(of: "OFF", with: "RUNNING"))
        precondition(V1TemperatureCheck(local: directTen, cloud: changedState).difference == nil)
        for json in [ten.replacingOccurrences(of: #""ambient":50"#, with: #""ambient":30000"#),
                     ten.replacingOccurrences(of: #""radioValid":true"#, with: #""radioValid":false"#),
                     ten.replacingOccurrences(of: "10.0", with: "10.5"),
                     ten.replacingOccurrences(of: "V1", with: "V2")] {
            let comparison = V1TemperatureCheck(local: directTen, cloud: try cloud(json))
            precondition(comparison.cloud == nil && comparison.difference == nil)
        }
        print("V1 standby dashboard and temperature comparison passed")
        try checkComponentPages()
        // Retain the same fresh settings while changing only the heater phase.
        for proto in ["V1", "V2"] {
            for mode in ["AUTO", "MANUAL"] {
                for state in ["OFF","STARTUP","WARMING","WARM WAIT","PRE-RUN","RUNNING","SHUTDOWN","SHUTTING","COOLING","UNKNOWN"] {
                    let json = #"{"online":true,"version":"\#(proto)","state":"\#(state)","radioValid":true,"radioAgeMs":2,"mode":"\#(mode)","v1Control":true,"v1AgeMs":{"control":2},"errorName":"NORMAL","setpoint":24,"powerLevel":3,"pump":2.4}"#
                    for status in [try cloud(json), try decoder.decode(HeaterStatus.self, from: Data(json.utf8))] {
                        let running = state == "RUNNING"
                        precondition((status.adjustment != nil) == running)
                        precondition(status.allowsStep(false) == running && status.allowsStep(true) == running)
                    }
                }
            }
        }
        print("V1 and V2 adjustments require RUNNING for LAN and cloud")
        let v1Packet = #"{"online":true,"state":"RUNNING","radioValid":true,"radioAgeMs":10,"version":"V1","ambient":19,"case":0,"voltage":12,"pump":3,"powerLevel":3,"mode":"MANUAL","errorName":"NORMAL","v1AgeMs":{"ambient":0,"voltage":100,"heat":0,"control":14}}"#
        let localV1 = try decoder.decode(HeaterStatus.self, from: Data(v1Packet.utf8))
        for v1 in [localV1, try cloud(v1Packet)] {
            precondition(v1.roomTemperature == 19 && v1.caseTemperatureText == "0 °C" && v1.displayVoltage == 12)
            precondition(v1.v1Setting == "Мощность H3" && v1.pumpFrequencyText == nil && !v1.completeTelemetry)
            precondition(v1.russianError == "Нет ошибок")
        }
        let expiredV1 = try cloud(v1Packet.replacingOccurrences(of: "\"heat\":0", with: "\"heat\":30000"))
        precondition(expiredV1.validCaseTemperature == nil && expiredV1.roomTemperature == 19)
        let rf = #"{"online":true,"state":"OFF","radioValid":true,"radioAgeMs":10,"version":"V2","radio":{"chip":"ready","paired":true,"searching":false,"rssi":-82,"wifiRssi":-47,"drops":4}}"#
        let ok = try cloud(rf)
        let direct = try decoder.decode(HeaterStatus.self, from: Data(rf.utf8))
        precondition(direct.radio == ok.radio && ok.radioSignal == -82 && ok.radio?.wifiSignal == -47)
        for (from, to) in [("ready","timeout"), ("-82","0"), ("-82","-139"), ("-82","true"),
                           ("Ms\":10","Ms\":30000"), ("paired\":true","paired\":false"), ("searching\":false","searching\":true")] {
            let rejected = try cloud(rf.replacingOccurrences(of: from, with: to))
            precondition(rejected.radioSignal == nil)
        }
        let staleRF = try cloud(rf.replacingOccurrences(of: "Ms\":10", with: "Ms\":30000"))
        precondition(staleRF.radio?.wifiSignal == -47 && !staleRF.stablePower)
        var starts = 0, polls = 0
        let done = Data(#"{"phase":"paired","protocol":"V2"}"#.utf8)
        let chosen = try await RadioExchange.perform(version: "AUTO", start: {
            starts += 1
            throw URLError(.timedOut)
        }, poll: {
            polls += 1
            if polls == 1 { return Data(#"{"phase":"listening","protocol":"V1"}"#.utf8) }
            if polls == 2 { return Data(#"{"phase":"confirming","protocol":"V2"}"#.utf8) }
            return done
        }, reading: { ok }, progress: { _ in }, pause: {})
        precondition(chosen == "V2" && starts == 1 && polls == 3)
        for phase in ["timeout", "identity", "config", "busy", "running", "invalid_frame",
                      "v1_detected", "no_signal", "no_reply", "storage", "different_module", "paired"] {
            do {
                _ = try await RadioExchange.perform(version: "AUTO", start: {
                    Data(#"{"phase":"\#(phase)","protocol":"V2"}"#.utf8)
                }, poll: { fatalError() }, reading: { staleRF }, progress: { _ in }, pause: {})
                fatalError("unexpected pairing")
            } catch let error as RadioExchange.Failure {
                precondition(error.code == (phase == "paired" ? "verify" : phase))
                precondition(error.localizedDescription != RadioExchange.explain("unknown"))
            }
        }
        print("Radio, stale samples and pairing passed")
        let first = try cloud(#"{"online":true,"state":null,"radioValid":false,"sht31":{"temperature":-3.4,"humidity":0,"ageMs":500}}"#)
        precondition(!first.stablePower && first.validCaseTemperature == nil && first.ambient == nil)
        precondition(first.controllerClimate?.temperature == -3.4)
        precondition(first.controllerClimate?.humidity == 0)
        precondition(first.controllerClimate?.isFresh(after: 14.5) == false)
        let unpaired = DashboardClimate(status: first)
        precondition(unpaired.roomTemperature == "—")
        precondition(unpaired.controllerTemperature == "-3,4 °C" && unpaired.controllerHumidity == "0,0 %")
        let empty = DashboardClimate(status: nil)
        precondition(empty.controllerTemperature == "—" && empty.controllerHumidity == "—" && empty.roomTemperature == "—")
        let controllerAbsent = #"{"online":true,"state":"RUNNING","radioValid":true,"radioAgeMs":20,"version":"V2","ambient":9}"#
        let valid = #"{"online":true,"state":"OFF","radioValid":true,"radioAgeMs":1,"version":"V2","case":126,"ambient":9,"sht31":{"temperature":0,"humidity":100,"ageMs":5}}"#
        for viaCloud in [false, true] {
            func card(_ json: String) throws -> DashboardClimate {
                let reading = try viaCloud ? cloud(json) : decoder.decode(HeaterStatus.self, from: Data(json.utf8))
                return DashboardClimate(status: reading)
            }
            let before = try card(controllerAbsent)
            precondition(before.controllerTemperature == "—" && before.controllerHumidity == "—")
            precondition(before.roomTemperature == "9 °C")
            let attached = try card(valid)
            precondition(attached.controllerTemperature == "0,0 °C" && attached.controllerHumidity == "100,0 %")
            precondition(attached.roomTemperature == before.roomTemperature)
            let stale = try card(valid.replacingOccurrences(of: #""radioAgeMs":1"#, with: #""radioAgeMs":30000"#))
            precondition(stale.roomTemperature == "—" && stale.controllerHumidity == attached.controllerHumidity)
            for field in ["null", "true", "128", "-129", "1.5", #""error""#] {
                let malformed = try card(valid.replacingOccurrences(of: #""ambient":9"#, with: #""ambient":\#(field)"#))
                precondition(malformed.roomTemperature == "—" && malformed.controllerHumidity == attached.controllerHumidity)
            }
            let zero = try card(valid.replacingOccurrences(of: #""ambient":9"#, with: #""ambient":0"#))
            precondition(zero.roomTemperature == "0 °C")
            let lost = try card(valid.replacingOccurrences(of: #""ageMs":5"#, with: #""ageMs":15000"#))
            precondition(lost.controllerHumidity == "—" && lost.controllerTemperature == "—" && lost.roomTemperature == "9 °C")
            let recovered = try card(valid)
            precondition(recovered.controllerTemperature == attached.controllerTemperature && recovered.roomTemperature == "9 °C")
        }
        print("Split dashboard passed for local and cloud telemetry")
        for sample in [try cloud(valid), try decoder.decode(HeaterStatus.self, from: Data(valid.utf8))] {
            precondition(sample.ambient == 9 && sample.validCaseTemperature == 126 && sample.stablePower)
            precondition(sample.controllerClimate?.temperature == 0 && sample.controllerClimate?.humidity == 100)
        }
        for value in ["null", "true", "{}", #"{"temperature":-99,"humidity":0,"ageMs":0}"#,
                      #"{"temperature":20,"humidity":101,"ageMs":0}"#, #"{"temperature":0,"humidity":0,"ageMs":15000}"#] {
            let invalid = try cloud(#"{"online":true,"state":"RUNNING","radioValid":true,"radioAgeMs":3,"sht31":\#(value)}"#)
            precondition(invalid.controllerClimate == nil && invalid.stablePower)
        }
        do {
            _ = try cloud(#"{"online":false,"state":null}"#)
            preconditionFailure("Offline controller unexpectedly accepted")
        } catch DeviceConnectionIssue.offline { }
        print("Online, offline, RF-independent climate, invalid data and freshness passed")
    }
}
