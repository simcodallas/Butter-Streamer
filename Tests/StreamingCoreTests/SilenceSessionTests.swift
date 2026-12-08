import XCTest
@testable import StreamingCore

final class SilenceSessionTests: XCTestCase {
    func testSilenceCountdownAndDisconnectAtThreshold() {
        var monitor = SilenceMonitor(settings: SilenceDisconnectSettings(enabled: true, durationSeconds: 30, thresholdDBFS: -50))
        XCTAssertEqual(monitor.ingest(levelDBFS: -40, at: 0), .signal)
        XCTAssertNil(monitor.countdown(at: 0))

        // Exactly the threshold counts as silence.
        XCTAssertEqual(monitor.ingest(levelDBFS: -50, at: 10), .counting(remaining: 30))
        XCTAssertEqual(monitor.countdown(at: 25), 15)

        // A louder sample cancels the countdown.
        XCTAssertEqual(monitor.ingest(levelDBFS: -49.9, at: 26), .signal)
        XCTAssertNil(monitor.countdown(at: 26))

        XCTAssertEqual(monitor.ingest(levelDBFS: -80, at: 100), .counting(remaining: 30))
        if case .counting(let remaining) = monitor.ingest(levelDBFS: -80, at: 129.9) {
            XCTAssertEqual(remaining, 0.1, accuracy: 0.001)
        } else {
            XCTFail("expected counting")
        }
        XCTAssertEqual(monitor.ingest(levelDBFS: -80, at: 130), .disconnect)
        // Fires once.
        XCTAssertEqual(monitor.ingest(levelDBFS: -80, at: 200), .inactive)
        monitor.reset()
        XCTAssertEqual(monitor.ingest(levelDBFS: -80, at: 200), .counting(remaining: 30))
    }

    func testDisabledSilenceNeverDisconnects() {
        var monitor = SilenceMonitor(settings: SilenceDisconnectSettings(enabled: false, durationSeconds: 1, thresholdDBFS: -50))
        XCTAssertEqual(monitor.ingest(levelDBFS: -120, at: 0), .inactive)
        XCTAssertEqual(monitor.ingest(levelDBFS: -120, at: 50), .inactive)
        XCTAssertNil(monitor.countdown(at: 50))
    }

    func testZeroDurationDisconnectsOnFirstSilentSample() {
        var monitor = SilenceMonitor(settings: SilenceDisconnectSettings(enabled: true, durationSeconds: 0, thresholdDBFS: -50))
        XCTAssertEqual(monitor.ingest(levelDBFS: -50, at: 5), .disconnect)
    }

    func testNonFiniteLevelDoesNotResetOrAdvanceTheClock() {
        var monitor = SilenceMonitor(settings: SilenceDisconnectSettings(enabled: true, durationSeconds: 10, thresholdDBFS: -50))
        XCTAssertEqual(monitor.ingest(levelDBFS: -80, at: 0), .counting(remaining: 10))
        XCTAssertEqual(monitor.ingest(levelDBFS: .nan, at: 3), .counting(remaining: 7))
        XCTAssertEqual(monitor.ingest(levelDBFS: .infinity, at: 4), .counting(remaining: 6))
        XCTAssertEqual(monitor.countdown(at: 4), 6)
    }

    func testLevelMeterUsesTheLouderChannel() {
        var samples = [Float](repeating: 0, count: 8)
        samples[0] = 0 // left
        samples[1] = 0.1 // right, about -20 dBFS
        let levels = LevelMeter.measure(interleaved: samples, channels: 2)
        XCTAssertGreaterThan(levels.right.rmsDBFS, levels.left.rmsDBFS)
        XCTAssertEqual(levels.controlDBFS, levels.right.rmsDBFS)
        XCTAssertEqual(levels.controlDBFS, -26.02, accuracy: 0.05)
    }

    func testSilenceDisconnectDoesNotScheduleReconnect() {
        var session = makeSession(autoReconnect: true, autoStart: false)
        XCTAssertTrue(session.handle(.userConnect(at: 0)).contains(.connect))
        _ = session.handle(.connectionOpened(at: 1))
        if case .live = session.phase {} else { XCTFail("expected live") }

        let early = session.handle(.level(dbfs: -60, at: 1))
        XCTAssertFalse(early.contains(.disconnect))
        XCTAssertNotNil(session.silenceCountdown(at: 5))

        let done = session.handle(.timer(at: 11))
        XCTAssertTrue(done.contains(.disconnect))
        XCTAssertTrue(done.contains { effect in
            if case .log(let message) = effect { return message.contains("Auto-reconnect will not run") && message.contains("dBFS") }
            return false
        })
        XCTAssertEqual(session.phase, .idle)
        XCTAssertFalse(session.lastDisconnect?.allowsAutoReconnect ?? true)
        if case .silence = session.lastDisconnect {} else { XCTFail("reason should be silence") }

        let later = session.handle(.timer(at: 40))
        XCTAssertFalse(later.contains(.connect))
        XCTAssertEqual(session.phase, .idle)
    }

    func testUnexpectedDropDoesReconnectUntilSilenceOrManual() {
        var session = makeSession(autoReconnect: true, autoStart: false)
        _ = session.handle(.userConnect(at: 0))
        _ = session.handle(.connectionOpened(at: 0))
        let dropped = session.handle(.connectionFailed(at: 5, message: "reset by peer", retryable: true))
        XCTAssertTrue(dropped.contains(.disconnect))
        guard case .reconnectWaiting(let attempt, let fireAt) = session.phase else {
            return XCTFail("expected reconnect wait, got \(session.phase)")
        }
        XCTAssertEqual(attempt, 1)
        XCTAssertEqual(fireAt, 10, accuracy: 0.001)
        let retry = session.handle(.timer(at: 10))
        XCTAssertTrue(retry.contains(.connect))
        XCTAssertEqual(session.phase, .connecting)
    }

    func testAuthRejectionDoesNotReconnect() {
        var session = makeSession(autoReconnect: true, autoStart: false)
        _ = session.handle(.userConnect(at: 0))
        let failed = session.handle(.connectionFailed(at: 1, message: "HTTP 401", retryable: false))
        XCTAssertFalse(failed.contains(.connect))
        XCTAssertEqual(session.phase, .idle)
        XCTAssertFalse(session.handle(.timer(at: 30)).contains(.connect))
    }

    func testManualDisconnectSuppressesReconnectAndHotAutoStart() {
        var session = makeSession(autoReconnect: true, autoStart: true)
        _ = session.handle(.userConnect(at: 0))
        _ = session.handle(.connectionOpened(at: 0))
        _ = session.handle(.level(dbfs: -10, at: 1))
        let stopped = session.handle(.userDisconnect(at: 2))
        XCTAssertTrue(stopped.contains(.disconnect))
        XCTAssertFalse(stopped.contains(.connect))
        XCTAssertEqual(session.phase, .idle)
        // Still hot, so auto-start must wait until the board goes quiet.
        XCTAssertFalse(session.handle(.level(dbfs: -10, at: 3)).contains(.connect))
        XCTAssertFalse(session.handle(.timer(at: 20)).contains(.connect))
        _ = session.handle(.level(dbfs: -80, at: 21))
        // Signal must hold, not fire on the first loud sample when hold is 2s.
        XCTAssertFalse(session.handle(.level(dbfs: -10, at: 22)).contains(.connect))
        let start = session.handle(.level(dbfs: -10, at: 24))
        XCTAssertTrue(start.contains(.connect))
    }

    func testAutoStartAfterSilenceDisconnect() {
        var session = makeSession(autoReconnect: true, autoStart: true)
        _ = session.handle(.userConnect(at: 0))
        _ = session.handle(.connectionOpened(at: 0))
        _ = session.handle(.level(dbfs: -70, at: 0))
        let stopped = session.handle(.timer(at: 10))
        XCTAssertTrue(stopped.contains(.disconnect))
        XCTAssertFalse(stopped.contains(.connect))
        XCTAssertEqual(session.phase, .idle)
        XCTAssertFalse(session.handle(.timer(at: 15)).contains(.connect))
        XCTAssertFalse(session.handle(.level(dbfs: -20, at: 20)).contains(.connect))
        let again = session.handle(.level(dbfs: -20, at: 22))
        XCTAssertTrue(again.contains(.connect))
        XCTAssertTrue(again.contains { effect in
            if case .log(let message) = effect { return message.contains("Auto-start") }
            return false
        })
    }

    func testAutoStartDisabledStaysIdleAfterSilence() {
        var session = makeSession(autoReconnect: true, autoStart: false)
        _ = session.handle(.userConnect(at: 0))
        _ = session.handle(.connectionOpened(at: 0))
        _ = session.handle(.timer(at: 10))
        XCTAssertFalse(session.handle(.level(dbfs: 0, at: 30)).contains(.connect))
        XCTAssertFalse(session.handle(.timer(at: 40)).contains(.connect))
    }

    private func makeSession(autoReconnect: Bool, autoStart: Bool) -> SessionController {
        SessionController(config: SessionConfig(
            connection: ConnectionSettings(autoReconnect: autoReconnect, reconnectIntervalSeconds: 5, maxReconnectAttempts: 0),
            silence: SilenceDisconnectSettings(enabled: true, durationSeconds: 10, thresholdDBFS: -50),
            autoStart: SignalAutoStartSettings(enabled: autoStart, thresholdDBFS: -45, holdSeconds: 2)
        ))
    }
}

final class EngineSilenceTests: XCTestCase {
    func testEngineSilenceDisconnectDoesNotReconnectButAutoStartCan() {
        let dialer = ScriptedDialer()
        let secrets = InMemorySecretStore()
        var config = AppConfiguration()
        let server = ServerProfile(
            name: "Harbor",
            kind: .azuraCast,
            host: "127.0.0.1",
            port: 18005,
            mount: "/",
            username: "studio",
            useTLS: false,
            sourceMethod: .put,
            metadataAuth: .sourceCredentials
        )
        config.servers = [server]
        config.selectedServerID = server.id
        config.silence = SilenceDisconnectSettings(enabled: true, durationSeconds: 10, thresholdDBFS: -50)
        config.connection.autoReconnect = true
        config.connection.reconnectIntervalSeconds = 5
        config.autoStart = SignalAutoStartSettings(enabled: true, thresholdDBFS: -45, holdSeconds: 2)
        config.metadata.httpEnabled = false
        try? secrets.setPassword("secret", account: server.secretAccount)

        let engine = BroadcastEngine(configuration: config, secrets: secrets, dialer: dialer)
        engine.connect(at: 0)
        XCTAssertEqual(dialer.transports.count, 1)
        XCTAssertTrue(engine.snapshot().log.contains { $0.contains("Connected") })

        engine.submitPCM([Float](repeating: 0, count: 200), channels: 2, sampleRate: 44100, at: 0)
        engine.tick(at: 9)
        let counting = engine.snapshot()
        XCTAssertNotNil(counting.silenceCountdown)
        XCTAssertLessThan(counting.silenceCountdown ?? 99, 2)
        if case .live = counting.phase {} else { XCTFail("still live while counting, phase \(counting.phase)") }

        engine.tick(at: 10)
        let dropped = engine.snapshot()
        XCTAssertEqual(dropped.phase, .idle)
        XCTAssertNil(dropped.silenceCountdown)
        XCTAssertTrue(dropped.log.contains { $0.contains("Auto-reconnect will not run") && $0.contains("-50.0 dBFS") })
        XCTAssertEqual(dialer.transports.count, 1)
        XCTAssertTrue(dialer.transports[0].closed)

        engine.tick(at: 25)
        XCTAssertEqual(dialer.transports.count, 1, "auto-reconnect must not dial again after silence")

        let hot = [Float](repeating: 0.5, count: 200)
        engine.submitPCM(hot, channels: 2, sampleRate: 44100, at: 40)
        engine.tick(at: 42)
        XCTAssertEqual(dialer.transports.count, 2, "auto-start on signal may connect again")
        if case .live = engine.snapshot().phase {} else {
            XCTFail("expected live after auto-start, phase \(engine.snapshot().phase) log \(engine.snapshot().log)")
        }
    }

    func testManualDisconnectDoesNotReconnect() {
        let dialer = ScriptedDialer()
        let secrets = InMemorySecretStore()
        var config = AppConfiguration()
        let server = ServerProfile(name: "Ice", kind: .icecast, host: "127.0.0.1", port: 8000, mount: "/stream", username: "source")
        config.servers = [server]
        config.selectedServerID = server.id
        config.connection.autoReconnect = true
        config.autoStart.enabled = false
        config.metadata.httpEnabled = false
        try? secrets.setPassword("butter", account: server.secretAccount)
        let engine = BroadcastEngine(configuration: config, secrets: secrets, dialer: dialer)
        engine.connect(at: 0)
        engine.disconnect(at: 3)
        engine.tick(at: 30)
        XCTAssertEqual(dialer.transports.count, 1)
        XCTAssertEqual(engine.snapshot().phase, .idle)
        XCTAssertTrue(engine.snapshot().log.contains { $0.contains("Disconnected by user") })
    }
}

final class ScriptedDialer: TransportDialer {
    var transports: [ScriptedTransport] = []

    func connect(host: String, port: Int, tls: Bool, timeout: TimeInterval) throws -> ByteTransport {
        let body = Data("HTTP/1.0 200 OK\r\n\r\n".utf8)
        let transport = ScriptedTransport(reads: [body])
        transports.append(transport)
        return transport
    }
}

final class ScriptedTransport: ByteTransport {
    var written = Data()
    var reads: [Data]
    var closed = false

    init(reads: [Data]) { self.reads = reads }

    func write(_ data: Data) throws { written.append(data) }
    func read(max: Int, timeout: TimeInterval) throws -> Data {
        if reads.isEmpty { return Data() }
        return reads.removeFirst()
    }
    func close() { closed = true }
}
