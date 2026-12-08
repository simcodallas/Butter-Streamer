#if canImport(AVFoundation)
import AVFoundation

enum PCMPull {
    static func floats(from buffer: AVAudioPCMBuffer) -> [Float] {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0, let channelsData = buffer.floatChannelData else { return [] }
        var interleaved = [Float](repeating: 0, count: frames * channels)
        for channel in 0..<channels {
            let samples = channelsData[channel]
            for frame in 0..<frames {
                interleaved[frame * channels + channel] = samples[frame]
            }
        }
        return interleaved
    }
}
#endif
