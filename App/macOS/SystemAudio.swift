import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

struct AudioAppChoice: Identifiable, Hashable {
    var bundleID: String
    var name: String
    var id: String { bundleID }
}

enum ScreenAudioCatalog {
    static var authorized: Bool { CGPreflightScreenCaptureAccess() }

    @discardableResult
    static func requestAccess() -> Bool { CGRequestScreenCaptureAccess() }

    static let deniedMessage = "Screen Recording permission is off, so Butter cannot capture system audio or another app. Allow Butter Streamer in System Settings → Privacy & Security → Screen & System Audio Recording (macOS 13 and 14 call this Screen Recording), then quit and reopen Butter."

    static func describe(_ error: Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        let lower = text.lowercased()
        if lower.contains("permission") || lower.contains("declined") || lower.contains("not authorized") || lower.contains("tcc") || lower.contains("3801") {
            return deniedMessage
        }
        return text
    }

    static func applications() async throws -> [AudioAppChoice] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let own = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        return content.applications.compactMap { app -> AudioAppChoice? in
            let bundle = app.bundleIdentifier
            let name = app.applicationName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bundle.isEmpty, !name.isEmpty, bundle != own, seen.insert(bundle).inserted else { return nil }
            return AudioAppChoice(bundleID: bundle, name: name)
        }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

/// Captures system audio, or one application's audio, with ScreenCaptureKit (macOS 13+).
/// No virtual audio driver. Screen Recording permission is required.
final class SystemAudioCapture: NSObject, AudioCapturing, SCStreamOutput, SCStreamDelegate {
    enum Target {
        case system
        case application(bundleID: String, name: String)
    }

    private let streamLock = NSLock()
    private var stream: SCStream?
    private var onPCM: (([Float], Int, Double) -> Void)?
    private let target: Target
    var onFailure: ((Error) -> Void)?

    init(target: Target = .system) {
        self.target = target
    }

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
        streamLock.lock()
        let stream = self.stream
        self.stream = nil
        streamLock.unlock()
        if let stream {
            Task { try? await stream.stopCapture() }
        }
    }

    private func attach() async throws {
        guard ScreenAudioCatalog.authorized else {
            throw StreamCaptureError(ScreenAudioCatalog.deniedMessage)
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            throw StreamCaptureError("No display is available for audio capture.")
        }
        let filter: SCContentFilter
        switch target {
        case .system:
            // Leave Butter's own audio out, so nothing Butter plays can feed back.
            // excludesCurrentProcessAudio below does this on macOS 14.2 and later;
            // excluding Butter's application covers macOS 13 through 14.1 as well.
            let own = Bundle.main.bundleIdentifier
            let mine = content.applications.filter { !$0.bundleIdentifier.isEmpty && $0.bundleIdentifier == own }
            if mine.isEmpty {
                filter = SCContentFilter(display: display, excludingWindows: [])
            } else {
                filter = SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: [])
            }
        case .application(let bundleID, let name):
            guard let app = content.applications.first(where: { $0.bundleIdentifier == bundleID }) else {
                throw StreamCaptureError("\(name) is not running, or ScreenCaptureKit cannot see it yet. Open it, then choose it again in Audio.")
            }
            filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
        }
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
        streamLock.lock()
        self.stream = stream
        streamLock.unlock()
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

struct StreamCaptureError: Error, CustomStringConvertible, LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
    var errorDescription: String? { message }
}
