import Foundation

/// Settings for "go quiet → leave the server so AutoDJ can resume".
///
/// Silence is `levelDBFS <= thresholdDBFS`. 0 dBFS is full scale; −50 is a
/// quiet board. The countdown is the time remaining before disconnect.
public struct SilenceDisconnectSettings: Equatable, Sendable, Codable {
    public var enabled: Bool
    /// How long the input must stay at or under the threshold before disconnect.
    public var durationSeconds: Double
    /// Levels at or below this value count as silence. Default −50 dBFS.
    public var thresholdDBFS: Double

    public init(enabled: Bool, durationSeconds: Double, thresholdDBFS: Double) {
        self.enabled = enabled
        self.durationSeconds = durationSeconds
        self.thresholdDBFS = thresholdDBFS
    }

    public static let `default` = SilenceDisconnectSettings(
        enabled: true,
        durationSeconds: 300,
        thresholdDBFS: -50
    )

    public var clampedDuration: Double { max(0, durationSeconds) }
}

/// Pure silence timer. Feed it levels with your own clock so tests don't sleep.
public struct SilenceMonitor: Equatable, Sendable {
    public var settings: SilenceDisconnectSettings
    public private(set) var silenceStartedAt: TimeInterval?
    public private(set) var hasTriggered: Bool
    public private(set) var lastFiniteLevelDBFS: Double

    public init(settings: SilenceDisconnectSettings = .default) {
        self.settings = settings
        self.silenceStartedAt = nil
        self.hasTriggered = false
        self.lastFiniteLevelDBFS = -120
    }

    public mutating func reset() {
        silenceStartedAt = nil
        hasTriggered = false
    }

    /// Remaining seconds while silence is counting, otherwise nil.
    /// A triggered or disabled monitor has no countdown.
    public func countdown(at time: TimeInterval) -> TimeInterval? {
        guard settings.enabled, !hasTriggered, let start = silenceStartedAt else { return nil }
        return max(0, settings.clampedDuration - (time - start))
    }

    public enum Tick: Equatable, Sendable {
        /// Feature is off.
        case inactive
        /// Level is above the threshold (or a non-finite sample was ignored and we were not counting).
        case signal
        case counting(remaining: TimeInterval)
        /// Duration elapsed. Fired once until `reset()`.
        case disconnect
    }

    public mutating func ingest(levelDBFS: Double, at time: TimeInterval) -> Tick {
        if !levelDBFS.isFinite {
            if let remaining = countdown(at: time) {
                return .counting(remaining: remaining)
            }
            return settings.enabled ? .signal : .inactive
        }
        lastFiniteLevelDBFS = levelDBFS
        guard settings.enabled else {
            silenceStartedAt = nil
            return .inactive
        }
        if hasTriggered {
            return .inactive
        }
        // At the threshold counts as silence, so a board sitting on the line still drops.
        let silent = levelDBFS <= settings.thresholdDBFS
        if !silent {
            silenceStartedAt = nil
            return .signal
        }
        if silenceStartedAt == nil {
            silenceStartedAt = time
        }
        let elapsed = time - (silenceStartedAt ?? time)
        if elapsed >= settings.clampedDuration {
            hasTriggered = true
            silenceStartedAt = nil
            return .disconnect
        }
        return .counting(remaining: max(0, settings.clampedDuration - elapsed))
    }
}

public struct SignalAutoStartSettings: Equatable, Sendable, Codable {
    public var enabled: Bool
    /// Must be strictly louder than this to count as "signal".
    public var thresholdDBFS: Double
    public var holdSeconds: Double

    public init(enabled: Bool, thresholdDBFS: Double, holdSeconds: Double) {
        self.enabled = enabled
        self.thresholdDBFS = thresholdDBFS
        self.holdSeconds = holdSeconds
    }

    public static let `default` = SignalAutoStartSettings(
        enabled: false,
        thresholdDBFS: -45,
        holdSeconds: 2
    )
}

/// Fires once when audio stays strictly above the threshold for the hold time.
/// Dropping back to silence rearms it, which is how a DJ who went quiet (and
/// was disconnected) comes back on the air when the board opens up again.
public struct SignalAutoStartGate: Equatable, Sendable {
    public var settings: SignalAutoStartSettings
    public private(set) var aboveSince: TimeInterval?
    public private(set) var latched: Bool

    public init(settings: SignalAutoStartSettings = .default) {
        self.settings = settings
        self.aboveSince = nil
        self.latched = false
    }

    public mutating func reset() {
        aboveSince = nil
        latched = false
    }

    /// Seconds of signal still required, if currently counting up to a start.
    public func holdRemaining(at time: TimeInterval) -> TimeInterval? {
        guard settings.enabled, !latched, let start = aboveSince else { return nil }
        return max(0, max(0, settings.holdSeconds) - (time - start))
    }

    public mutating func ingest(levelDBFS: Double, at time: TimeInterval) -> Bool {
        guard settings.enabled, levelDBFS.isFinite else { return false }
        let hot = levelDBFS > settings.thresholdDBFS
        if !hot {
            aboveSince = nil
            latched = false
            return false
        }
        if latched { return false }
        if aboveSince == nil { aboveSince = time }
        if time - (aboveSince ?? time) >= max(0, settings.holdSeconds) {
            latched = true
            return true
        }
        return false
    }
}

public struct ChannelLevels: Equatable, Sendable {
    public var rmsDBFS: Double
    public var peakDBFS: Double

    public init(rmsDBFS: Double, peakDBFS: Double) {
        self.rmsDBFS = rmsDBFS
        self.peakDBFS = peakDBFS
    }

    public static let silence = ChannelLevels(rmsDBFS: -120, peakDBFS: -120)
}

public struct StereoLevels: Equatable, Sendable {
    public var left: ChannelLevels
    public var right: ChannelLevels

    public init(left: ChannelLevels, right: ChannelLevels) {
        self.left = left
        self.right = right
    }

    /// Loudest channel RMS. Silence detection uses this so one hot side keeps the link up.
    public var controlDBFS: Double { max(left.rmsDBFS, right.rmsDBFS) }

    public static let silence = StereoLevels(left: .silence, right: .silence)
}

public enum LevelMeter {
    public static let floorDB: Double = -120

    public static func dbfs(linear: Double) -> Double {
        guard linear.isFinite, linear > 0 else { return floorDB }
        return max(floorDB, 20 * log10(linear))
    }

    public static func measure(interleaved: [Float], channels: Int) -> StereoLevels {
        let ch = max(1, channels)
        if interleaved.isEmpty {
            return .silence
        }
        var sumL = 0.0
        var sumR = 0.0
        var peakL = 0.0
        var peakR = 0.0
        var frames = 0
        var i = 0
        while i + ch - 1 < interleaved.count {
            let l = Double(interleaved[i])
            let r = ch == 1 ? l : Double(interleaved[i + 1])
            sumL += l * l
            sumR += r * r
            peakL = max(peakL, abs(l))
            peakR = max(peakR, abs(r))
            frames += 1
            i += ch
        }
        guard frames > 0 else { return .silence }
        let left = ChannelLevels(
            rmsDBFS: dbfs(linear: (sumL / Double(frames)).squareRoot()),
            peakDBFS: dbfs(linear: peakL)
        )
        let right = ChannelLevels(
            rmsDBFS: dbfs(linear: (sumR / Double(frames)).squareRoot()),
            peakDBFS: dbfs(linear: peakR)
        )
        return StereoLevels(left: left, right: right)
    }
}

public enum Gain {
    public static func decibels(linear: Double) -> Double {
        guard linear.isFinite, linear > 0 else { return LevelMeter.floorDB }
        return 20 * log10(linear)
    }

    public static func apply(_ samples: [Float], linearGain: Float) -> [Float] {
        if linearGain == 1 { return samples }
        var out = samples
        for i in out.indices {
            let v = out[i] * linearGain
            if v > 1 { out[i] = 1 }
            else if v < -1 { out[i] = -1 }
            else { out[i] = v }
        }
        return out
    }
}
