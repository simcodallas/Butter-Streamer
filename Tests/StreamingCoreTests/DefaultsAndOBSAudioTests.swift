import XCTest
@testable import StreamingCore

final class DefaultsAndOBSAudioTests: XCTestCase {
    func testFreshInstallDefaults() {
        let fresh = AppConfiguration()
        #if os(macOS)
        XCTAssertEqual(fresh.audio.mode, .systemAudio)
        #else
        XCTAssertEqual(fresh.audio.mode, .device)
        #endif
        XCTAssertTrue(fresh.obs.enabled)
        XCTAssertEqual(fresh.obs.follow, .streaming)
    }

    func testSavedSettingsKeepTheirAudioSourceAndOBSChoice() throws {
        var config = AppConfiguration()
        config.audio.mode = .device
        config.obs.enabled = false
        let saved = try SettingsDocument.export(config)
        let loaded = try SettingsDocument.load(saved)
        XCTAssertEqual(loaded.configuration.audio.mode, .device)
        XCTAssertFalse(loaded.configuration.obs.enabled)

        // A file with no audio block or OBS block keeps the pre-0.2.4 behavior.
        var root = try JSONSerialization.jsonObject(with: saved) as! [String: Any]
        var configuration = root["configuration"] as! [String: Any]
        configuration.removeValue(forKey: "audio")
        configuration.removeValue(forKey: "obs")
        root["configuration"] = configuration
        let stripped = try SettingsDocument.load(try JSONSerialization.data(withJSONObject: root))
        XCTAssertEqual(stripped.configuration.audio.mode, .device)
        XCTAssertFalse(stripped.configuration.obs.enabled)

        // An audio block without a mode also keeps the input device.
        configuration["audio"] = ["deviceID": "default"]
        root["configuration"] = configuration
        let noMode = try SettingsDocument.load(try JSONSerialization.data(withJSONObject: root))
        XCTAssertEqual(noMode.configuration.audio.mode, .device)
    }

    func testSavedSystemAudioAndFollowOBSSurvive() throws {
        var config = AppConfiguration()
        config.audio.mode = .applicationAudio
        config.audio.applicationBundleID = "com.obsproject.obs-studio"
        config.obs.enabled = true
        config.obs.follow = .recording
        let loaded = try SettingsDocument.load(try SettingsDocument.export(config))
        XCTAssertEqual(loaded.configuration.audio.mode, .applicationAudio)
        XCTAssertEqual(loaded.configuration.audio.applicationBundleID, "com.obsproject.obs-studio")
        XCTAssertTrue(loaded.configuration.obs.enabled)
        XCTAssertEqual(loaded.configuration.obs.follow, .recording)
    }

    func testButtImportKeepsInputDevice() {
        let (config, _) = ButtRCImporter.importConfig("[audio]\ndev_name=default\n")
        XCTAssertEqual(config.audio.mode, .device)
    }

    func testRequestWithDataAndResponseData() throws {
        let text = OBSMessages.request(type: "SetInputAudioMonitorType", id: "butter-1", data: [
            "inputName": "Mic/Aux",
            "monitorType": OBSMonitorType.monitorAndOutput,
        ])
        let sent = try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
        XCTAssertEqual(sent["op"] as? Int, 6)
        let d = sent["d"] as! [String: Any]
        XCTAssertEqual(d["requestId"] as? String, "butter-1")
        XCTAssertEqual((d["requestData"] as? [String: Any])?["monitorType"] as? String, "OBS_MONITORING_TYPE_MONITOR_AND_OUTPUT")

        let plain = OBSMessages.request(type: "GetInputList", id: "butter-2")
        let plainD = (try JSONSerialization.jsonObject(with: Data(plain.utf8)) as! [String: Any])["d"] as! [String: Any]
        XCTAssertNil(plainD["requestData"])

        let reply = #"{"op":7,"d":{"requestType":"GetInputList","requestId":"butter-2","requestStatus":{"result":true,"code":100},"responseData":{"inputs":[{"inputName":"Mic/Aux","inputKind":"coreaudio_input_capture","unversionedInputKind":"coreaudio_input_capture"},{"inputName":"Logo","inputKind":"image_source"},{"inputName":"Desktop","inputKind":"coreaudio_output_capture"}]}}}"#
        guard case .response(let response) = OBSParser.parse(text: reply) else {
            return XCTFail("expected a response")
        }
        XCTAssertEqual(response.requestId, "butter-2")
        let inputs = OBSAudioInputs.parseInputList(response.responseObject)
        XCTAssertEqual(inputs.map(\.name), ["Mic/Aux", "Logo", "Desktop"])
        XCTAssertTrue(OBSAudioInputs.mayHaveAudio(inputs[0]))
        XCTAssertFalse(OBSAudioInputs.mayHaveAudio(inputs[1]))
        XCTAssertFalse(OBSAudioInputs.capturesDesktopAudio(inputs[0]))
        XCTAssertTrue(OBSAudioInputs.capturesDesktopAudio(inputs[2]))
    }

    func testFailedResponseKeepsComment() {
        let reply = #"{"op":7,"d":{"requestType":"GetInputAudioMonitorType","requestId":"butter-3","requestStatus":{"result":false,"code":604,"comment":"The input does not support audio."}}}"#
        guard case .response(let response) = OBSParser.parse(text: reply) else {
            return XCTFail("expected a response")
        }
        XCTAssertFalse(response.result)
        XCTAssertEqual(response.code, 604)
        XCTAssertNil(response.responseData)
    }
}
