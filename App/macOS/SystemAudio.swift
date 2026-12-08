import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Captures other apps' audio with ScreenCaptureKit (macOS 13+). This needs Screen Recording
/// permission. BlackHole or Loopback remains the fallback when permission is denied.
final class SystemAudioCapture: NSObject, AudioCapturing, SCStreamOutput, SCStreamDelegate {
    private var stream: SCStream?
    private var onPCM: (([Float], Int, Double) -> Void)?
    var onFailure: ((Error) -> Void)?

    func start(onPCM: @escaping ([Float], Int, Double) -> Void) throws {
        self.onPCM = onPCM
        Task { [weak self] in
            do {
                try await self?.attach()
            } catch {
                self?.onFailure?(error)
            }
        }
    }

    func stop() {
        let stream = stream
        self.stream = nil
        if let stream {
            Task { try? await stream.stopCapture() }
        }
    }

    private func attach() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else {
            throw StreamCaptureError("No display is available for system-audio capture.")
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        if #available(macOS 14.2, *) {
            config.excludesCurrentProcessAudio = true
        }
        config.sampleRate = 48000
        config.channelCount = 2
        config.width = 2
        config.height = 2
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: DispatchQueue(label: "butter.system-audio"))
        try await stream.startCapture()
        self.stream = stream
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio else { return }
        guard let parsed = Self.floats(from: sampleBuffer) else { return }
        onPCM?(parsed.samples, parsed.channels, parsed.rate)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onFailure?(error)
    }

    private static func floats(from sampleBuffer: CMSampleBuffer) -> (samples: [Float], channels: Int, rate: Double)? {
        guard let format = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else { return nil }
        let channels = Int(asbd.mChannelsPerFrame)
        let frames = CMSampleBufferGetNumSamples(sampleBuffer)
        guard channels > 0, frames > 0 else { return nil }
        var size = 0
        CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &size,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: kCFAllocatorNull,
            blockBufferMemoryAllocator: kCFAllocatorNull,
            flags: 0,
            blockBufferOut: nil
        )
        guard size > 0 else { return nil }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        var block: CMBlockBuffer?
        let err = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: raw.assumingMemoryBound(to: AudioBufferList.self),
            bufferListSize: size,
            blockBufferAllocator: kCFAllocatorNull,
            blockBufferMemoryAllocator: kCFAllocatorNull,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &block
        )
        guard err == noErr else { return nil }
        let buffers = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        var interleaved = [Float](repeating: 0, count: frames * channels)
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        if buffers.count <= 1, let data = buffers.first?.mData {
            copy(data, frames: frames * channels, isFloat: isFloat, into: &interleaved, stride: 1, channel: 0, channels: 1)
            if channels > 1 && buffers.count <= 1 {
                // Already interleaved in one buffer.
            }
        } else {
            for (channel, buffer) in buffers.enumerated() where channel < channels {
                guard let data = buffer.mData else { continue }
                copy(data, frames: frames, isFloat: isFloat, into: &interleaved, stride: channels, channel: channel, channels: channels)
            }
        }
        return (interleaved, channels, asbd.mSampleRate)
    }

    private static func copy(_ data: UnsafeMutableRawPointer, frames: Int, isFloat: Bool, into interleaved: inout [Float], stride: Int, channel: Int, channels: Int) {
        if isFloat {
            let source = data.assumingMemoryBound(to: Float.self)
            if stride == 1 && channels == 1 {
                for index in 0..<min(frames, interleaved.count) { interleaved[index] = source[index] }
            } else if stride == 1 {
                let count = min(frames, interleaved.count)
                for index in 0..<count { interleaved[index] = source[index] }
            } else {
                for frame in 0..<frames {
                    interleaved[frame * stride + channel] = source[frame]
                }
            }
        } else {
            let source = data.assumingMemoryBound(to: Int16.self)
            if stride == 1 {
                let count = min(frames, interleaved.count)
                for index in 0..<count { interleaved[index] = Float(source[index]) / 32767 }
            } else {
                for frame in 0..<frames {
                    interleaved[frame * stride + channel] = Float(source[frame]) / 32767
                }
            }
        }
    }
}

struct StreamCaptureError: Error, CustomStringConvertible {
    var message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
}
