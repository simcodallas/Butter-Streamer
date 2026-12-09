import Foundation

/// Why the link to the server ended. Auto-reconnect is allowed only for
/// unexpected drops. A silence disconnect must NOT reconnect: on AzuraCast
/// that is what lets Liquidsoap fall back to AutoDJ.
public enum DisconnectReason: Equatable, Sendable {
    case user
    case silence(seconds: Double, thresholdDBFS: Double)
    case connectionLost(String)
    case rejected(String)
    case error(String)

    public var allowsAutoReconnect: Bool {
        switch self {
        case .connectionLost, .error:
            return true
        case .user, .silence, .rejected:
            return false
        }
    }

    public var logMessage: String {
        switch self {
        case .user:
            return "Disconnected by user. Auto-reconnect will not run."
        case .silence(let seconds, let threshold):
            let shown = seconds >= 10 ? String(format: "%.0f", seconds) : String(format: "%.1f", seconds)
            let db = String(format: "%.1f", threshold)
            return "Disconnected because the input stayed at or below \(db) dBFS for \(shown) seconds. Auto-reconnect will not run, so the server can resume AutoDJ. Reconnect with Connect, or enable auto-start on signal."
        case .connectionLost(let message):
            return "Connection lost (\(message))."
        case .rejected(let message):
            return "Server rejected the connection (\(message)). Auto-reconnect will not run."
        case .error(let message):
            return "Connection error (\(message))."
        }
    }
}

public enum SessionPhase: Equatable, Sendable {
    case idle
    case connecting
    case live(since: TimeInterval)
    case reconnectWaiting(attempt: Int, fireAt: TimeInterval)
}

public struct ConnectionSettings: Equatable, Sendable, Codable {
    public var autoReconnect: Bool
    /// Seconds between an unexpected drop and the next attempt.
    public var reconnectIntervalSeconds: Double
    /// 0 means unlimited.
    public var maxReconnectAttempts: Int

    public init(autoReconnect: Bool = true, reconnectIntervalSeconds: Double = 5, maxReconnectAttempts: Int = 0) {
        self.autoReconnect = autoReconnect
        self.reconnectIntervalSeconds = reconnectIntervalSeconds
        self.maxReconnectAttempts = maxReconnectAttempts
    }
}

public struct SessionConfig: Equatable, Sendable {
    public var connection: ConnectionSettings
    public var silence: SilenceDisconnectSettings
    public var autoStart: SignalAutoStartSettings

    public init(
        connection: ConnectionSettings = ConnectionSettings(),
        silence: SilenceDisconnectSettings = .default,
        autoStart: SignalAutoStartSettings = .default
    ) {
        self.connection = connection
        self.silence = silence
        self.autoStart = autoStart
    }
}

public enum SessionEvent: Equatable, Sendable {
    case userConnect(at: TimeInterval)
    case userDisconnect(at: TimeInterval)
    /// Handshake succeeded and audio may flow.
    case connectionOpened(at: TimeInterval)
    /// Handshake or later I/O failed. `retryable` is false for 401/403.
    case connectionFailed(at: TimeInterval, message: String, retryable: Bool)
    case level(dbfs: Double, at: TimeInterval)
    /// Wall clock advanced. Pass the last known level so silence keeps counting
    /// even if the device stops delivering buffers.
    case timer(at: TimeInterval)
}

public enum SessionEffect: Equatable, Sendable {
    case connect
    case disconnect
    case log(String)
}

/// Connection policy with no sockets. Silence disconnect and manual disconnect
/// never schedule a retry. Auto-start on signal is a separate path and is
/// allowed after silence, which is how the DJ returns after AutoDJ took over.
public struct SessionController: Equatable, Sendable {
    public var config: SessionConfig
    public private(set) var phase: SessionPhase
    public private(set) var silence: SilenceMonitor
    public private(set) var autoStart: SignalAutoStartGate
    public private(set) var reconnectAttempts: Int
    public private(set) var lastLevelDBFS: Double
    /// After the user hits Disconnect while the board is still hot, wait until
    /// the level falls below the auto-start threshold before arming again.
    /// Otherwise auto-start would immediately undo a manual disconnect.
    public private(set) var waitingForQuietBeforeAutoStart: Bool
    public private(set) var lastDisconnect: DisconnectReason?
    /// While OBS sync is on, auto-start must not put the station back on the
    /// air by itself. OBS start/stop (and the Connect button) are the paths.
    public var automaticStartBlocked: Bool

    public init(config: SessionConfig = SessionConfig()) {
        self.config = config
        self.phase = .idle
        self.silence = SilenceMonitor(settings: config.silence)
        self.autoStart = SignalAutoStartGate(settings: config.autoStart)
        self.reconnectAttempts = 0
        self.lastLevelDBFS = -120
        self.waitingForQuietBeforeAutoStart = false
        self.lastDisconnect = nil
        self.automaticStartBlocked = false
    }

    public mutating func applySettings(
        connection: ConnectionSettings,
        silence: SilenceDisconnectSettings,
        autoStart: SignalAutoStartSettings
    ) {
        config.connection = connection
        config.silence = silence
        config.autoStart = autoStart
        self.silence.settings = silence
        self.autoStart.settings = autoStart
    }

    public func silenceCountdown(at time: TimeInterval) -> TimeInterval? {
        guard case .live = phase else { return nil }
        return silence.countdown(at: time)
    }

    public mutating func handle(_ event: SessionEvent) -> [SessionEffect] {
        switch event {
        case .userConnect(let time):
            return beginUserConnect(at: time)
        case .userDisconnect(let time):
            return beginUserDisconnect(at: time)
        case .connectionOpened(let time):
            return noteOpened(at: time)
        case .connectionFailed(let time, let message, let retryable):
            return noteFailed(at: time, message: message, retryable: retryable)
        case .level(let dbfs, let time):
            return noteLevel(dbfs, at: time)
        case .timer(let time):
            return noteTimer(at: time)
        }
    }

    private mutating func beginUserConnect(at time: TimeInterval) -> [SessionEffect] {
        switch phase {
        case .live, .connecting:
            return [.log("Already connecting or live.")]
        case .idle, .reconnectWaiting:
            phase = .connecting
            waitingForQuietBeforeAutoStart = false
            reconnectAttempts = 0
            return [.log("Connecting."), .connect]
        }
    }

    private mutating func beginUserDisconnect(at time: TimeInterval) -> [SessionEffect] {
        let hot = lastLevelDBFS > config.autoStart.thresholdDBFS
        switch phase {
        case .idle:
            waitingForQuietBeforeAutoStart = hot
            return []
        case .connecting, .live, .reconnectWaiting:
            phase = .idle
            silence.reset()
            autoStart.reset()
            waitingForQuietBeforeAutoStart = hot
            let reason = DisconnectReason.user
            lastDisconnect = reason
            return [.disconnect, .log(reason.logMessage)]
        }
    }

    private mutating func noteOpened(at time: TimeInterval) -> [SessionEffect] {
        phase = .live(since: time)
        silence.reset()
        // Start the silence clock from "now" using the latest level, so a
        // board that is already quiet shows the countdown immediately.
        _ = silence.ingest(levelDBFS: lastLevelDBFS, at: time)
        return [.log("Connected. Streaming.")]
    }

    private mutating func noteFailed(at time: TimeInterval, message: String, retryable: Bool) -> [SessionEffect] {
        let reason: DisconnectReason = retryable
            ? .connectionLost(message)
            : .rejected(message)
        let socketOpen: Bool
        switch phase {
        case .live, .connecting: socketOpen = true
        case .idle, .reconnectWaiting: socketOpen = false
        }
        return finish(reason: reason, at: time, closeSocket: socketOpen)
    }

    private mutating func noteLevel(_ level: Double, at time: TimeInterval) -> [SessionEffect] {
        if level.isFinite {
            lastLevelDBFS = level
        }
        var effects: [SessionEffect] = []
        if case .live = phase {
            let tick = silence.ingest(levelDBFS: level, at: time)
            if case .disconnect = tick {
                let reason = DisconnectReason.silence(
                    seconds: config.silence.clampedDuration,
                    thresholdDBFS: config.silence.thresholdDBFS
                )
                effects.append(contentsOf: finish(reason: reason, at: time, closeSocket: true))
            }
            return effects
        }
        if waitingForQuietBeforeAutoStart {
            if level.isFinite, level <= config.autoStart.thresholdDBFS {
                waitingForQuietBeforeAutoStart = false
                autoStart.reset()
            }
            return effects
        }
        if automaticStartBlocked {
            return effects
        }
        if case .idle = phase, autoStart.ingest(levelDBFS: level, at: time) {
            phase = .connecting
            effects.append(.log("Signal detected. Auto-start connecting."))
            effects.append(.connect)
        }
        return effects
    }

    private mutating func noteTimer(at time: TimeInterval) -> [SessionEffect] {
        if case .reconnectWaiting(_, let fireAt) = phase, time >= fireAt {
            phase = .connecting
            return [.log("Reconnecting."), .connect]
        }
        if case .live = phase {
            return noteLevel(lastLevelDBFS, at: time)
        }
        if case .idle = phase {
            return noteLevel(lastLevelDBFS, at: time)
        }
        return []
    }

    private mutating func finish(reason: DisconnectReason, at time: TimeInterval, closeSocket: Bool) -> [SessionEffect] {
        lastDisconnect = reason
        silence.reset()
        var effects: [SessionEffect] = []
        if closeSocket {
            effects.append(.disconnect)
        }
        effects.append(.log(reason.logMessage))
        if reason.allowsAutoReconnect && config.connection.autoReconnect {
            let nextAttempt = reconnectAttempts + 1
            let cap = config.connection.maxReconnectAttempts
            if cap > 0 && nextAttempt > cap {
                phase = .idle
                reconnectAttempts = 0
                effects.append(.log("Auto-reconnect stopped after \(cap) attempts."))
                return effects
            }
            reconnectAttempts = nextAttempt
            let interval = max(0.5, config.connection.reconnectIntervalSeconds)
            phase = .reconnectWaiting(attempt: nextAttempt, fireAt: time + interval)
            effects.append(.log(String(format: "Auto-reconnect attempt %d in %.0f seconds.", nextAttempt, interval)))
            return effects
        }
        phase = .idle
        reconnectAttempts = 0
        if case .silence = reason {
            // Already quiet, so auto-start may arm as soon as the signal returns.
            waitingForQuietBeforeAutoStart = false
            autoStart.reset()
        }
        return effects
    }
}
