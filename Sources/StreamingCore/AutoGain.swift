import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Slow leveler plus a hard ceiling in front of the encoder.
///
/// The target is RMS dBFS, chosen near −16 LUFS for typical speech and music.
/// It is not an ITU-R BS.1770 meter. Gain falls on `attackSeconds` when the
/// block is hotter than the target and rises on `releaseSeconds` when it is
/// quieter, so a short pause does not pump the level up. Below `gateDBFS` the
/// gain freezes. The caller must run silence detection on the samples *before*
/// this processor: a boosted noise floor would otherwise sit above the silence
/// threshold and keep the link up.
public struct AutoGainSettings: Equatable, Sendable, Codable {
    public var enabled: Bool
    /// Desired pre-limiter RMS, in dBFS. Default −16.
    public var targetDBFS: Double
    /// Largest positive gain the leveler may apply.
    public var maxBoostDB: Double
    /// Time constant used when gain needs to come down.
    public var attackSeconds: Double
    /// Time constant used when gain needs to come up.
    public var releaseSeconds: Double
    /// At or below this pre-gain level, gain holds still.
    public var gateDBFS: Double
    /// Hard clip after gain, in dBFS. Default −1 so the encoder never sees full scale.
    public var limiterCeilingDBFS: Double

    public init(
        enabled: Bool = false,
        targetDBFS: Double = -16,
        maxBoostDB: Double = 12,
        attackSeconds: Double = 0.15,
        releaseSeconds: Double = 2,
        gateDBFS: Double = -50,
        limiterCeilingDBFS: Double = -1
    ) {
        self.enabled = enabled
        self.targetDBFS = targetDBFS
        self.maxBoostDB = maxBoostDB
        self.attackSeconds = attackSeconds
        self.releaseSeconds = releaseSeconds
        self.gateDBFS = gateDBFS
        self.limiterCeilingDBFS = limiterCeilingDBFS
    }

    public static let `default` = AutoGainSettings()

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = AutoGainSettings()
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? fallback.enabled
        targetDBFS = try container.decodeIfPresent(Double.self, forKey: .targetDBFS) ?? fallback.targetDBFS
        maxBoostDB = try container.decodeIfPresent(Double.self, forKey: .maxBoostDB) ?? fallback.maxBoostDB
        attackSeconds = try container.decodeIfPresent(Double.self, forKey: .attackSeconds) ?? fallback.attackSeconds
        releaseSeconds = try container.decodeIfPresent(Double.self, forKey: .releaseSeconds) ?? fallback.releaseSeconds
        gateDBFS = try container.decodeIfPresent(Double.self, forKey: .gateDBFS) ?? fallback.gateDBFS
        limiterCeilingDBFS = try container.decodeIfPresent(Double.self, forKey: .limiterCeilingDBFS) ?? fallback.limiterCeilingDBFS
    }
}

public struct AutoGainResult: Equatable, Sendable {
    public var samples: [Float]
    public var preGainDBFS: Double
    public var appliedGainDB: Double
    public var appliedLinear: Float

    public init(samples: [Float], preGainDBFS: Double, appliedGainDB: Double, appliedLinear: Float) {
        self.samples = samples
        self.preGainDBFS = preGainDBFS
        self.appliedGainDB = appliedGainDB
        self.appliedLinear = appliedLinear
    }
}

public enum BrickwallLimiter {
    public static func linearCeiling(_ dbfs: Double) -> Float {
        let db = min(0, dbfs)
        guard db.isFinite else { return 1 }
        return Float(pow(10, db / 20))
    }

    public static func limit(_ samples: [Float], ceiling: Float) -> [Float] {
        let limit = abs(ceiling)
        var out = samples
        for index in out.indices {
            let sample = out[index]
            if sample > limit { out[index] = limit }
            else if sample < -limit { out[index] = -limit }
        }
        return out
    }
}

public struct AutoGainController: Equatable, Sendable {
    public var settings: AutoGainSettings
    /// Smoothed gain in dB. 0 is unity. Positive is boost.
    public private(set) var gainDB: Double

    public init(settings: AutoGainSettings = .default) {
        self.settings = settings
        self.gainDB = 0
    }

    /// Gain the leveler wants for this block, before the attack/release smoother.
    /// Below the gate the current gain is held, which is what stops a quiet
    /// board from being turned all the way up to `maxBoostDB`.
    public func desiredGainDB(levelDBFS: Double) -> Double {
        guard settings.enabled, levelDBFS.isFinite else { return gainDB }
        if levelDBFS <= settings.gateDBFS { return gainDB }
        let raw = settings.targetDBFS - levelDBFS
        return min(settings.maxBoostDB, raw)
    }

    public static func smooth(currentDB: Double, desiredDB: Double, deltaSeconds: Double, attackSeconds: Double, releaseSeconds: Double) -> Double {
        let tau = desiredDB < currentDB ? max(0.001, attackSeconds) : max(0.001, releaseSeconds)
        let dt = max(0, deltaSeconds)
        let alpha = 1 - exp(-dt / tau)
        return currentDB + (desiredDB - currentDB) * alpha
    }

    public static func linear(decibels: Double) -> Double {
        guard decibels.isFinite else { return 1 }
        return pow(10, decibels / 20)
    }

    public mutating func process(interleaved: [Float], channels: Int, sampleRate: Double) -> AutoGainResult {
        let channelCount = max(1, channels)
        let pre = LevelMeter.measure(interleaved: interleaved, channels: channelCount)
        guard settings.enabled, !interleaved.isEmpty else {
            return AutoGainResult(samples: interleaved, preGainDBFS: pre.controlDBFS, appliedGainDB: gainDB, appliedLinear: Float(Self.linear(decibels: gainDB)))
        }
        let frames = interleaved.count / channelCount
        let dt = sampleRate > 0 ? Double(frames) / sampleRate : 0
        let desired = desiredGainDB(levelDBFS: pre.controlDBFS)
        let startDB = gainDB
        let endDB = Self.smooth(
            currentDB: startDB,
            desiredDB: desired,
            deltaSeconds: dt,
            attackSeconds: settings.attackSeconds,
            releaseSeconds: settings.releaseSeconds
        )
        gainDB = endDB
        let startLinear = Self.linear(decibels: startDB)
        let endLinear = Self.linear(decibels: endDB)
        let ceiling = BrickwallLimiter.linearCeiling(settings.limiterCeilingDBFS)
        var out = interleaved
        let span = max(1, frames - 1)
        var frame = 0
        var index = 0
        while index < out.count {
            let t = frames <= 1 ? 1.0 : Double(frame) / Double(span)
            let gain = Float(startLinear + (endLinear - startLinear) * t)
            for _ in 0..<channelCount where index < out.count {
                var sample = out[index] * gain
                if sample > ceiling { sample = ceiling }
                else if sample < -ceiling { sample = -ceiling }
                out[index] = sample
                index += 1
            }
            frame += 1
        }
        return AutoGainResult(
            samples: out,
            preGainDBFS: pre.controlDBFS,
            appliedGainDB: endDB,
            appliedLinear: Float(endLinear)
        )
    }
}
