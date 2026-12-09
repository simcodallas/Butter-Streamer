import XCTest
@testable import StreamingCore

final class OBSProtocolTests: XCTestCase {
    func testSHA256KnownAnswers() {
        XCTAssertEqual(SHA256.hex(SHA256.digest(Data())), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256.hex(SHA256.digest(Data("abc".utf8))), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        let longer = Data("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)
        XCTAssertEqual(SHA256.hex(SHA256.digest(longer)), "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }

    func testAuthenticationStringMatchesTheV5Recipe() {
        // Base64(SHA256(Base64(SHA256(password + salt)) + challenge))
        XCTAssertEqual(
            OBSAuthentication.string(password: "secret", salt: "PZ6Y0c6r", challenge: "abc"),
            "7sQ89aHP3eUc2IPkfZPwaebB2tlCuBWqqOj4x7PwIWw="
        )
        XCTAssertEqual(
            OBSAuthentication.string(password: "", salt: "salt", challenge: "challenge"),
            "5fmcrqR0I7snYOpUX/Ac22UdSA81TwCyHqCr6eFQyyI="
        )
        XCTAssertEqual(
            OBSAuthentication.string(password: "päss wörd", salt: "NaCl", challenge: "xyz123"),
            "64SqdG8gJioH9RJjxVm/N1qK3zgXsAUUHII+F7mmz54="
        )
    }

    func testHelloIdentifyAndStatusMessages() throws {
        let hello = """
        {"op":0,"d":{"obsWebSocketVersion":"5.5.4","rpcVersion":1,"authentication":{"challenge":"abc","salt":"PZ6Y0c6r"}}}
        """
        guard case .hello(let parsed) = OBSParser.parse(text: hello) else {
            return XCTFail("expected hello")
        }
        XCTAssertEqual(parsed.obsWebSocketVersion, "5.5.4")
        XCTAssertEqual(parsed.rpcVersion, 1)
        XCTAssertEqual(parsed.authentication?.salt, "PZ6Y0c6r")
        XCTAssertEqual(parsed.authentication?.challenge, "abc")

        let open = """
        {"op":0,"d":{"obsWebSocketVersion":"5.0.0","rpcVersion":1}}
        """
        guard case .hello(let noAuth) = OBSParser.parse(text: open) else {
            return XCTFail("expected hello without auth")
        }
        XCTAssertNil(noAuth.authentication)

        let auth = OBSAuthentication.string(password: "secret", salt: "PZ6Y0c6r", challenge: "abc")
        let identify = OBSMessages.identify(authentication: auth, rpcVersion: parsed.rpcVersion)
        let identifyObject = try JSONSerialization.jsonObject(with: Data(identify.utf8)) as? [String: Any]
        XCTAssertEqual(identifyObject?["op"] as? Int, 1)
        let identifyBody = identifyObject?["d"] as? [String: Any]
        XCTAssertEqual(identifyBody?["authentication"] as? String, auth)
        XCTAssertEqual(identifyBody?["eventSubscriptions"] as? Int, 64)
        XCTAssertEqual(identifyBody?["rpcVersion"] as? Int, 1)

        let anonymous = OBSMessages.identify(authentication: nil)
        let anonymousObject = try JSONSerialization.jsonObject(with: Data(anonymous.utf8)) as? [String: Any]
        let anonymousBody = anonymousObject?["d"] as? [String: Any]
        XCTAssertNil(anonymousBody?["authentication"])

        guard case .identified(let rpc) = OBSParser.parse(text: #"{"op":2,"d":{"negotiatedRpcVersion":1}}"#) else {
            return XCTFail("expected identified")
        }
        XCTAssertEqual(rpc, 1)

        let request = OBSMessages.request(type: "GetStreamStatus", id: "stream-status")
        let requestObject = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? [String: Any]
        XCTAssertEqual(requestObject?["op"] as? Int, 6)
        XCTAssertEqual((requestObject?["d"] as? [String: Any])?["requestType"] as? String, "GetStreamStatus")

        let control = OBSMessages.controlRequest(follow: .recording, start: true)
        let controlObject = try JSONSerialization.jsonObject(with: Data(control.utf8)) as? [String: Any]
        XCTAssertEqual((controlObject?["d"] as? [String: Any])?["requestType"] as? String, "StartRecord")
        let streamControl = OBSMessages.controlRequest(follow: .either, start: false)
        let streamObject = try JSONSerialization.jsonObject(with: Data(streamControl.utf8)) as? [String: Any]
        XCTAssertEqual((streamObject?["d"] as? [String: Any])?["requestType"] as? String, "StopStream")
    }

    func testStreamAndRecordEventsAndStatusResponses() {
        let started = """
        {"op":5,"d":{"eventType":"StreamStateChanged","eventIntent":64,"eventData":{"outputActive":true,"outputState":"OBS_WEBSOCKET_OUTPUT_STARTED"}}}
        """
        guard case .event(let start) = OBSParser.parse(text: started) else {
            return XCTFail("expected stream event")
        }
        XCTAssertEqual(start.output, .stream)
        XCTAssertEqual(start.outputActive, true)
        XCTAssertEqual(start.outputState, OBSOutputState.started)

        let stopped = """
        {"op":5,"d":{"eventType":"RecordStateChanged","eventIntent":64,"eventData":{"outputActive":false,"outputState":"OBS_WEBSOCKET_OUTPUT_STOPPED","outputPath":"/tmp/a.mkv"}}}
        """
        guard case .event(let stop) = OBSParser.parse(text: stopped) else {
            return XCTFail("expected record event")
        }
        XCTAssertEqual(stop.output, .record)
        XCTAssertEqual(stop.outputActive, false)
        XCTAssertEqual(stop.outputState, OBSOutputState.stopped)

        let status = """
        {"op":7,"d":{"requestType":"GetStreamStatus","requestId":"stream-status","requestStatus":{"result":true,"code":100},"responseData":{"outputActive":true,"outputReconnecting":false,"outputBytes":10}}}
        """
        guard case .response(let stream) = OBSParser.parse(text: status) else {
            return XCTFail("expected stream status")
        }
        XCTAssertTrue(stream.result)
        XCTAssertEqual(stream.code, 100)
        XCTAssertEqual(stream.outputActive, true)
        XCTAssertEqual(stream.requestId, "stream-status")

        let record = """
        {"op":7,"d":{"requestType":"GetRecordStatus","requestId":"record-status","requestStatus":{"result":false,"code":501,"comment":"no"},"responseData":{"outputActive":false}}}
        """
        guard case .response(let failed) = OBSParser.parse(text: record) else {
            return XCTFail("expected record status")
        }
        XCTAssertFalse(failed.result)
        XCTAssertEqual(failed.code, 501)
        XCTAssertEqual(failed.comment, "no")
        XCTAssertEqual(failed.outputActive, false)

        XCTAssertNil(OBSParser.parse(text: "not json"))
        XCTAssertNil(OBSParser.parse(text: #"{"d":{}}"#))
        guard case .other(let op) = OBSParser.parse(text: #"{"op":9,"d":{}}"#) else {
            return XCTFail("expected ignored opcode")
        }
        XCTAssertEqual(op, 9)
    }

    func testInitialSnapshotConnectsAndSilenceWaitsForTheNextStart() {
        var link = OBSLinkController()
        let live = OBSOutputObservation(output: .stream, active: true, state: nil, origin: .snapshot)
        XCTAssertEqual(link.observe(live), .connect)
        XCTAssertEqual(link.observe(live), nil)

        link.noteSilenceDisconnect()
        XCTAssertTrue(link.waitingForNextStart)
        XCTAssertNil(link.observe(live), "a status read while OBS is still live must not restart Butter")

        let reconnected = OBSOutputObservation(
            output: .stream,
            active: true,
            state: OBSOutputState.reconnected,
            origin: .event
        )
        XCTAssertNil(link.observe(reconnected), "OBS reconnecting its own output is not a new start")

        let started = OBSOutputObservation(
            output: .stream,
            active: true,
            state: OBSOutputState.started,
            origin: .event
        )
        XCTAssertEqual(link.observe(started), .connect)
        XCTAssertFalse(link.waitingForNextStart)
    }

    func testStopAndStartAndFollowTarget() {
        var link = OBSLinkController(follow: .streaming)
        XCTAssertEqual(link.observe(OBSOutputObservation(output: .record, active: true, state: OBSOutputState.started, origin: .event)), nil)
        XCTAssertFalse(link.followedIsActive)

        XCTAssertEqual(link.observe(OBSOutputObservation(output: .stream, active: true, state: OBSOutputState.started, origin: .event)), .connect)
        XCTAssertEqual(link.observe(OBSOutputObservation(output: .stream, active: false, state: OBSOutputState.stopped, origin: .event)), .disconnect)
        XCTAssertFalse(link.butterShouldBeLive)

        link.follow = .either
        XCTAssertEqual(link.observe(OBSOutputObservation(output: .record, active: true, state: OBSOutputState.started, origin: .event)), .connect)
        XCTAssertEqual(link.observe(OBSOutputObservation(output: .stream, active: false, state: OBSOutputState.stopped, origin: .event)), nil)
        XCTAssertTrue(link.followedIsActive)
        XCTAssertEqual(link.observe(OBSOutputObservation(output: .record, active: false, state: OBSOutputState.stopped, origin: .event)), .disconnect)

        var recording = OBSLinkController(follow: .recording)
        XCTAssertNil(recording.observe(OBSOutputObservation(output: .stream, active: false, state: nil, origin: .snapshot)))
        XCTAssertEqual(recording.observe(OBSOutputObservation(output: .record, active: true, state: nil, origin: .snapshot)), .connect)
        XCTAssertEqual(recording.setFollow(.streaming), .disconnect)
    }

    func testManualDisconnectAlsoWaitsForTheNextOBSStart() {
        var link = OBSLinkController()
        _ = link.observe(OBSOutputObservation(output: .stream, active: true, state: nil, origin: .snapshot))
        link.noteUserDisconnect()
        XCTAssertNil(link.observe(OBSOutputObservation(output: .stream, active: true, state: nil, origin: .snapshot)))
        link.noteUserConnect()
        XCTAssertFalse(link.waitingForNextStart)
        XCTAssertTrue(link.butterShouldBeLive)
    }

    func testReconnectDelaysDoNotCollapseToZero() {
        XCTAssertEqual(OBSReconnectSchedule.delay(afterFailures: 1), 1)
        XCTAssertEqual(OBSReconnectSchedule.delay(afterFailures: 2), 2)
        XCTAssertEqual(OBSReconnectSchedule.delay(afterFailures: 3), 4)
        XCTAssertEqual(OBSReconnectSchedule.delay(afterFailures: 4), 8)
        XCTAssertEqual(OBSReconnectSchedule.delay(afterFailures: 5), 15)
        XCTAssertEqual(OBSReconnectSchedule.delay(afterFailures: 9), 15)
        XCTAssertEqual(OBSReconnectSchedule.authFailureDelay, 15)
        XCTAssertEqual(OBSEndpoint.webSocketURL(host: "127.0.0.1", port: 4455)?.absoluteString, "ws://127.0.0.1:4455")
        XCTAssertNil(OBSEndpoint.webSocketURL(host: "  ", port: 4455))
        XCTAssertNil(OBSEndpoint.webSocketURL(host: "127.0.0.1", port: 0))
    }

    func testOBSSyncBlocksSignalAutoStart() {
        var session = SessionController(config: SessionConfig(
            connection: ConnectionSettings(autoReconnect: true, reconnectIntervalSeconds: 5),
            silence: SilenceDisconnectSettings(enabled: true, durationSeconds: 10, thresholdDBFS: -50),
            autoStart: SignalAutoStartSettings(enabled: true, thresholdDBFS: -45, holdSeconds: 0)
        ))
        session.automaticStartBlocked = true
        XCTAssertFalse(session.handle(.level(dbfs: -10, at: 5)).contains(.connect))
        session.automaticStartBlocked = false
        XCTAssertTrue(session.handle(.level(dbfs: -10, at: 6)).contains(.connect))
    }

    func testLegacySettingsWithoutOBSOrAutoGainStillLoad() throws {
        var config = AppConfiguration()
        config.streamInfo.name = "Rocket Radio"
        config.audio.applicationBundleID = "com.apple.Music"
        config.audio.applicationName = "Music"
        let exported = try SettingsDocument.export(config)
        var root = try JSONSerialization.jsonObject(with: exported) as! [String: Any]
        var configuration = root["configuration"] as! [String: Any]
        configuration.removeValue(forKey: "obs")
        configuration.removeValue(forKey: "autoGain")
        var audio = configuration["audio"] as! [String: Any]
        audio.removeValue(forKey: "applicationBundleID")
        audio.removeValue(forKey: "applicationName")
        configuration["audio"] = audio
        configuration["version"] = 1
        root["configuration"] = configuration
        let legacy = try JSONSerialization.data(withJSONObject: root)
        let loaded = try SettingsDocument.load(legacy)
        XCTAssertEqual(loaded.configuration.streamInfo.name, "Rocket Radio")
        XCTAssertEqual(loaded.configuration.servers.map(\.name), RocketRadioStation.all.map(\.displayName))
        XCTAssertEqual(loaded.configuration.obs, .default)
        XCTAssertFalse(loaded.configuration.obs.enabled)
        XCTAssertEqual(loaded.configuration.autoGain, .default)
        XCTAssertFalse(loaded.configuration.autoGain.enabled)
        XCTAssertNil(loaded.configuration.audio.applicationBundleID)
        XCTAssertEqual(loaded.configuration.version, 1)
    }
}
