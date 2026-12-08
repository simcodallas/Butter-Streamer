#if canImport(AudioToolbox)
import XCTest
@testable import StreamingCore

/// Runs on macOS CI only. Encodes two seconds of a sine and checks for ADTS frames.
final class AppleAACTests: XCTestCase {
    func testAACProducesADTSFrames() throws {
        for (rate, channels, bitrate) in [(44100, 2, 128), (48000, 2, 64), (44100, 1, 64)] {
            let encoder = try AppleAACEncoder(sampleRate: rate, channels: channels, bitrate: bitrate, he: false)
            var out = Data()
            var phase = 0.0
            for _ in 0..<100 {
                let frames = rate / 50
                var chunk = [Float](repeating: 0, count: frames * channels)
                for frame in 0..<frames {
                    let value = Float(sin(phase) * 0.3)
                    phase += 2 * Double.pi * 440 / Double(rate)
                    for c in 0..<channels { chunk[frame * channels + c] = value }
                }
                out.append(try encoder.encode(interleaved: chunk))
            }
            let bytes = [UInt8](out)
            XCTAssertGreaterThan(bytes.count, 1000, "\(rate) Hz \(channels) ch")
            XCTAssertEqual(bytes.first, 0xFF)
            XCTAssertEqual(bytes.count > 1 ? bytes[1] & 0xF6 : 0, 0xF0)
            // Walk the ADTS frame chain to check each header's length field is consistent.
            var index = 0
            var frameCount = 0
            while index + 7 <= bytes.count {
                XCTAssertEqual(bytes[index], 0xFF, "sync at \(index)")
                let length = (Int(bytes[index + 3] & 0x3) << 11) | (Int(bytes[index + 4]) << 3) | (Int(bytes[index + 5]) >> 5)
                XCTAssertGreaterThan(length, 7)
                index += length
                frameCount += 1
            }
            XCTAssertEqual(index, bytes.count)
            // 2 s of audio is ~86–94 AAC frames; allow for encoder priming.
            XCTAssertGreaterThan(frameCount, 70, "\(rate) Hz \(channels) ch")
        }
    }
}
#endif
