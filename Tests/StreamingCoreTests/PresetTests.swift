import XCTest
@testable import StreamingCore

final class PresetTests: XCTestCase {
    func testRocketRadioUsesDefaultStationsAndKeepsSilence() throws {
        var current = AppConfiguration()
        current.servers[0].port = 8007
        current.audio.mode = .device
        current.obs.enabled = false
        current.metadata.httpToken = "private-token"
        current.silence = SilenceDisconnectSettings.default
        let preset = ButterPreset.rocketRadio(current: current)
        XCTAssertEqual(preset.name, "Rocket Radio")
        XCTAssertEqual(preset.configuration.servers.map(\.port), [8005, 8015, 8025])
        XCTAssertEqual(preset.configuration.servers.map(\.name), ["Rocket Radio", "Rocket Radio Latino", "El Rancho de Dallas"])
        for server in preset.configuration.servers {
            XCTAssertEqual(server.host, "radio.myrocketradio.com")
            XCTAssertEqual(server.username, "studio")
            XCTAssertEqual(server.mount, "/")
        }
        #if os(macOS)
        XCTAssertEqual(preset.configuration.audio.mode, .systemAudio)
        #endif
        XCTAssertTrue(preset.configuration.obs.enabled)
        XCTAssertEqual(preset.configuration.obs.follow, .streaming)
        XCTAssertEqual(preset.configuration.silence, current.silence)
        XCTAssertTrue(preset.passwords.isEmpty)
        XCTAssertEqual(preset.configuration.metadata.httpToken, "")
        XCTAssertEqual(try ButterPreset.decode(preset.encoded()), preset)
    }

    func testRocketRadioKeepsCustomSilence() {
        var current = AppConfiguration()
        current.silence.durationSeconds = 42
        XCTAssertEqual(ButterPreset.rocketRadio(current: current).configuration.silence.durationSeconds, 42)
    }

    func testSaveRenameDeleteAndImport() throws {
        var library = PresetLibrary()
        var config = AppConfiguration()
        config.metadata.httpToken = "private-token"
        let saved = try library.save(name: "Evening", configuration: config)
        XCTAssertEqual(saved.configuration.metadata.httpToken, "")
        XCTAssertThrowsError(try library.save(name: "evening", configuration: config))
        XCTAssertThrowsError(try library.save(name: "  ", configuration: config))
        try library.rename(id: saved.id, to: "Late show")
        XCTAssertEqual(library.presets[0].name, "Late show")

        var shared = library.presets[0]
        let account = config.servers[0].secretAccount
        shared.passwords[account] = "secret"
        let decoded = try ButterPreset.decode(shared.encoded())
        XCTAssertEqual(decoded.passwords[account], "secret")
        let imported = try library.addImported(decoded)
        XCTAssertEqual(imported.name, "Late show 2")
        XCTAssertTrue(imported.passwords.isEmpty)

        try library.delete(id: saved.id)
        XCTAssertEqual(library.presets.count, 1)
        XCTAssertThrowsError(try library.delete(id: ButterPreset.rocketRadioID))
    }

    func testRejectsInvalidPresets() throws {
        XCTAssertThrowsError(try ButterPreset.decode(Data("{}".utf8)))
        var preset = ButterPreset(name: "Test", configuration: AppConfiguration())
        preset.passwords["unrelated-account"] = "secret"
        XCTAssertThrowsError(try ButterPreset.decode(preset.encoded()))
        preset.passwords = [:]
        preset.configuration.servers[0].port = 0
        XCTAssertThrowsError(try ButterPreset.decode(preset.encoded()))
    }

    func testReadsOBSSavedConnection() throws {
        let data = Data("""
        {"server_port":4466,"server_password":"test-password","auth_required":true,"server_enabled":false}
        """.utf8)
        let saved = try OBSSavedConnection.parse(data)
        XCTAssertEqual(saved.port, 4466)
        XCTAssertEqual(saved.password, "test-password")
        XCTAssertTrue(saved.authRequired)
        XCTAssertFalse(saved.serverEnabled)
        XCTAssertThrowsError(try OBSSavedConnection.parse(Data("{}".utf8)))
    }

    func testOBSHardwareAudioClassification() {
        XCTAssertTrue(OBSAudioInputs.isAudioCapture(OBSInputInfo(name: "Mic", kind: "coreaudio_input_capture")))
        XCTAssertTrue(OBSAudioInputs.isAudioCapture(OBSInputInfo(name: "Desktop", kind: "coreaudio_output_capture")))
        XCTAssertFalse(OBSAudioInputs.isAudioCapture(OBSInputInfo(name: "Alerts", kind: "browser_source")))
        XCTAssertFalse(OBSAudioInputs.isAudioCapture(OBSInputInfo(name: "Music", kind: "ffmpeg_source")))
        XCTAssertFalse(OBSAudioInputs.isAudioCapture(OBSInputInfo(name: "Camera", kind: "macos-avcapture")))
    }
}
