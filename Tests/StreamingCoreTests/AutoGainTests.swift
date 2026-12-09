import XCTest
@testable import StreamingCore

final class AutoGainTests: XCTestCase {
    func testDesiredGainCapsBoostAndCutsTowardTheTarget() {
        var settings = AutoGainSettings.default
        settings.enabled = true
        settings.targetDBFS = -16
        settings.maxBoostDB = 12
        settings.gateDBFS = -50
        let controller = AutoGainController(settings: settings)
        XCTAssertEqual(controller.desiredGainDB(levelDBFS: -40), 12, accuracy: 0.001)
        XCTAssertEqual(controller.desiredGainDB(levelDBFS: -10), -6, accuracy: 0.001)
        XCTAssertEqual(controller.desiredGainDB(levelDBFS: -16), 0, accuracy: 0.001)
    }

    func testGateAndNonFiniteLevelsFreezeGain() {
        var settings = AutoGainSettings.default
        settings.enabled = true
        settings.maxBoostDB = 24
        settings.gateDBFS = -50
        var controller = AutoGainController(settings: settings)
        XCTAssertEqual(controller.desiredGainDB(levelDBFS: -80), 0, accuracy: 0.001)
        XCTAssertEqual(controller.desiredGainDB(levelDBFS: .nan), 0, accuracy: 0.001)
        _ = controller.process(
            interleaved: [Float](repeating: 0.1, count: 200),
            channels: 2,
            sampleRate: 48000
        )
        let held = controller.gainDB
        XCTAssertEqual(controller.desiredGainDB(levelDBFS: -90), held, accuracy: 0.001)
        settings.enabled = false
        controller.settings = settings
        XCTAssertEqual(controller.desiredGainDB(levelDBFS: -40), held, accuracy: 0.001)
    }

    func testAttackMovesFasterThanRelease() {
        let down = AutoGainController.smooth(currentDB: 0, desiredDB: -10, deltaSeconds: 0.1, attackSeconds: 0.1, releaseSeconds: 2)
        let up = AutoGainController.smooth(currentDB: 0, desiredDB: 10, deltaSeconds: 0.1, attackSeconds: 0.1, releaseSeconds: 2)
        XCTAssertEqual(down, -6.321, accuracy: 0.01)
        XCTAssertEqual(up, 0.488, accuracy: 0.01)
        XCTAssertGreaterThan(abs(down), abs(up))
        let held = AutoGainController.smooth(currentDB: 3, desiredDB: 3, deltaSeconds: 1, attackSeconds: 0.1, releaseSeconds: 2)
        XCTAssertEqual(held, 3, accuracy: 0.0001)
    }

    func testLimiterClampsAndLeavesQuietSamples() {
        let ceiling = BrickwallLimiter.linearCeiling(-1)
        XCTAssertEqual(Double(ceiling), pow(10, -1.0 / 20), accuracy: 0.0001)
        let limited = BrickwallLimiter.limit([2, -2, 0.1, -0.2], ceiling: ceiling)
        XCTAssertEqual(limited[0], ceiling, accuracy: 0.00001)
        XCTAssertEqual(limited[1], -ceiling, accuracy: 0.00001)
        XCTAssertEqual(limited[2], 0.1, accuracy: 0.00001)
        XCTAssertEqual(limited[3], -0.2, accuracy: 0.00001)
        XCTAssertLessThanOrEqual(limited.map { abs($0) }.max() ?? 0, ceiling + 0.00001)
    }

    func testProcessorReachesTheCapThenTheLimiterHoldsTheCeiling() {
        var settings = AutoGainSettings.default
        settings.enabled = true
        settings.targetDBFS = -16
        settings.maxBoostDB = 24
        settings.attackSeconds = 10
        settings.releaseSeconds = 0.001
        settings.gateDBFS = -80
        settings.limiterCeilingDBFS = -1
        var controller = AutoGainController(settings: settings)
        let quiet = Float(pow(10.0, -40.0 / 20.0))
        let primed = controller.process(interleaved: [Float](repeating: quiet, count: 4800), channels: 2, sampleRate: 48000)
        XCTAssertGreaterThan(controller.gainDB, 20)
        XCTAssertEqual(primed.preGainDBFS, -40, accuracy: 0.05)
        let hot = controller.process(interleaved: [Float](repeating: 0.9, count: 4800), channels: 2, sampleRate: 48000)
        let ceiling = BrickwallLimiter.linearCeiling(-1)
        XCTAssertLessThanOrEqual(hot.samples.max() ?? 0, ceiling + 0.0001)
        XCTAssertGreaterThan(hot.samples.max() ?? 0, 0.8)
        XCTAssertEqual(hot.preGainDBFS, LevelMeter.dbfs(linear: 0.9), accuracy: 0.05)
    }

    func testManualGainIsUnchangedWhenAutoGainIsOff() {
        let engine = makeEngine(autoGain: .default, inputGain: 0.5)
        engine.submitPCM([Float](repeating: 1, count: 200), channels: 2, sampleRate: 44100, at: 0)
        engine.flush()
        let snap = engine.snapshot()
        XCTAssertFalse(snap.autoGainEnabled)
        XCTAssertEqual(snap.appliedGainDB, -6.02, accuracy: 0.05)
        XCTAssertEqual(snap.levels.controlDBFS, -6.02, accuracy: 0.05)
    }

    func testSilenceUsesTheLevelBeforeAutoGain() {
        var gain = AutoGainSettings.default
        gain.enabled = true
        gain.targetDBFS = -16
        gain.maxBoostDB = 24
        gain.attackSeconds = 0.01
        gain.releaseSeconds = 0.01
        gain.gateDBFS = -90
        gain.limiterCeilingDBFS = -1
        let engine = makeEngine(
            autoGain: gain,
            inputGain: 1,
            silence: SilenceDisconnectSettings(enabled: true, durationSeconds: 30, thresholdDBFS: -50)
        )
        engine.connect(at: 0)
        let quiet = Float(pow(10.0, -60.0 / 20.0))
        let block = [Float](repeating: quiet, count: 4800)
        engine.submitPCM(block, channels: 2, sampleRate: 48000, at: 0)
        engine.flush()
        engine.submitPCM(block, channels: 2, sampleRate: 48000, at: 0.05)
        engine.flush()
        let snap = engine.snapshot()
        XCTAssertNotNil(snap.silenceCountdown, "pre-gain −60 dBFS is silence even after the leveler")
        XCTAssertGreaterThan(snap.appliedGainDB, 15)
        XCTAssertGreaterThan(snap.levels.controlDBFS, -50, "meters show the boosted audio, which is not what silence watches")
        XCTAssertTrue(snap.autoGainEnabled)
        guard case .live = snap.phase else {
            return XCTFail("still inside the silence window, phase \(snap.phase)")
        }
    }

    private func makeEngine(
        autoGain: AutoGainSettings,
        inputGain: Double,
        silence: SilenceDisconnectSettings = SilenceDisconnectSettings(enabled: true, durationSeconds: 300, thresholdDBFS: -50)
    ) -> BroadcastEngine {
        let secrets = InMemorySecretStore()
        var config = AppConfiguration()
        let server = ServerProfile(name: "Ice", kind: .icecast, host: "127.0.0.1", port: 8000, mount: "/stream", username: "source")
        config.servers = [server]
        config.selectedServerID = server.id
        config.metadata.httpEnabled = false
        config.autoStart.enabled = false
        config.connection.autoReconnect = false
        config.audio.inputGain = inputGain
        config.autoGain = autoGain
        config.silence = silence
        try? secrets.setPassword("butter", account: server.secretAccount)
        return BroadcastEngine(configuration: config, secrets: secrets, dialer: ScriptedDialer())
    }
}
