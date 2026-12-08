import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public protocol AudioEncoder: AnyObject {
    var contentType: String { get }
    var sampleRate: Int { get }
    var channels: Int { get }
    func encode(interleaved: [Float]) throws -> Data
    func flush() throws -> Data
    func updateComment(_ song: SongMetadata)
}

extension AudioEncoder {
    public func updateComment(_ song: SongMetadata) {}
}

public enum EncoderFactory {
    public static func make(_ settings: EncoderSettings) throws -> AudioEncoder {
        switch settings.codec {
        case .mp3:
            guard LAMELibrary.shared.available else {
                throw StreamIOError("MP3 encoding needs libmp3lame. On a Mac: brew install lame. On Linux: install libmp3lame.")
            }
            return try LAMEEncoder(sampleRate: settings.sampleRate, channels: settings.channels, bitrate: settings.bitrate, quality: settings.quality)
        case .aac, .aacHE:
            #if canImport(AudioToolbox)
            return try AppleAACEncoder(sampleRate: settings.sampleRate, channels: settings.channels, bitrate: settings.bitrate, he: settings.codec == .aacHE)
            #else
            throw StreamIOError("AAC encoding uses Apple's AudioToolbox and is available in the Mac and iOS app.")
            #endif
        case .opus:
            guard OpusLibrary.shared.available else {
                throw StreamIOError("Opus encoding needs libopus (brew install opus, or libopus0 on Linux).")
            }
            return try OpusOggEncoder(channels: settings.channels, comment: SongMetadata())
        case .vorbis:
            throw StreamIOError("Ogg Vorbis encoding is not linked. Use MP3, AAC, or Opus. Vorbis comment pages can still be built for tests.")
        case .flac:
            throw StreamIOError("FLAC encoding is not linked. Record WAV for a lossless copy, or stream MP3 or AAC.")
        }
    }
}

// MARK: - Dynamic libraries

private func loadLibrary(_ candidates: [String]) -> UnsafeMutableRawPointer? {
    for path in candidates {
        if let handle = dlopen(path, RTLD_NOW) {
            return handle
        }
    }
    return nil
}

private func loadSymbol<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, as type: T.Type) -> T? {
    guard let handle, let sym = dlsym(handle, name) else { return nil }
    return unsafeBitCast(sym, to: type)
}

private func codecCandidates(_ names: [String]) -> [String] {
    var paths = names
    if let exe = Bundle.main.executableURL?.deletingLastPathComponent() {
        for name in names where !name.contains("/") {
            paths.insert(exe.appendingPathComponent(name).path, at: 0)
            paths.insert(exe.appendingPathComponent("../Frameworks/\(name)").path, at: 0)
        }
    }
    return paths
}

final class LAMELibrary {
    static let shared = LAMELibrary()
    let handle: UnsafeMutableRawPointer?
    let lameInit: (@convention(c) () -> OpaquePointer?)?
    let setInt: (@convention(c) (OpaquePointer?, Int32) -> Int32)?
    let initParams: (@convention(c) (OpaquePointer?) -> Int32)?
    let encodeInterleaved: (@convention(c) (OpaquePointer?, UnsafeMutablePointer<Int16>?, Int32, UnsafeMutablePointer<UInt8>?, Int32) -> Int32)?
    let encodeBuffer: (@convention(c) (OpaquePointer?, UnsafeMutablePointer<Int16>?, UnsafeMutablePointer<Int16>?, Int32, UnsafeMutablePointer<UInt8>?, Int32) -> Int32)?
    let flush: (@convention(c) (OpaquePointer?, UnsafeMutablePointer<UInt8>?, Int32) -> Int32)?
    let close: (@convention(c) (OpaquePointer?) -> Int32)?

    var available: Bool { lameInit != nil && encodeInterleaved != nil && initParams != nil }

    private init() {
        let handle = loadLibrary(codecCandidates([
            "libmp3lame.so.0",
            "libmp3lame.so",
            "libmp3lame.dylib",
            "libmp3lame.0.dylib",
            "/usr/lib/x86_64-linux-gnu/libmp3lame.so.0",
            "/usr/lib/libmp3lame.so.0",
            "/opt/homebrew/lib/libmp3lame.dylib",
            "/usr/local/lib/libmp3lame.dylib",
        ]))
        self.handle = handle
        func sym<T>(_ name: String, _ type: T.Type) -> T? { loadSymbol(handle, name, as: type) }
        lameInit = sym("lame_init", (@convention(c) () -> OpaquePointer?).self)
        setInt = sym("lame_set_in_samplerate", (@convention(c) (OpaquePointer?, Int32) -> Int32).self)
        // setInt is rebound per call; we also keep named pointers.
        initParams = sym("lame_init_params", (@convention(c) (OpaquePointer?) -> Int32).self)
        encodeInterleaved = sym("lame_encode_buffer_interleaved", (@convention(c) (OpaquePointer?, UnsafeMutablePointer<Int16>?, Int32, UnsafeMutablePointer<UInt8>?, Int32) -> Int32).self)
        encodeBuffer = sym("lame_encode_buffer", (@convention(c) (OpaquePointer?, UnsafeMutablePointer<Int16>?, UnsafeMutablePointer<Int16>?, Int32, UnsafeMutablePointer<UInt8>?, Int32) -> Int32).self)
        flush = sym("lame_encode_flush", (@convention(c) (OpaquePointer?, UnsafeMutablePointer<UInt8>?, Int32) -> Int32).self)
        close = sym("lame_close", (@convention(c) (OpaquePointer?) -> Int32).self)
        _ = setInt
    }

    func setter(_ name: String) -> (@convention(c) (OpaquePointer?, Int32) -> Int32)? {
        loadSymbol(handle, name, as: (@convention(c) (OpaquePointer?, Int32) -> Int32).self)
    }
}

public final class LAMEEncoder: AudioEncoder {
    public let contentType = "audio/mpeg"
    public let sampleRate: Int
    public let channels: Int
    private let flags: OpaquePointer
    private let lib = LAMELibrary.shared

    public init(sampleRate: Int, channels: Int, bitrate: Int, quality: Int) throws {
        guard let initFn = lib.lameInit, let flags = initFn() else {
            throw StreamIOError("lame_init failed")
        }
        self.flags = flags
        self.sampleRate = sampleRate
        self.channels = max(1, min(2, channels))
        func set(_ name: String, _ value: Int32) {
            _ = lib.setter(name)?(flags, value)
        }
        set("lame_set_in_samplerate", Int32(sampleRate))
        set("lame_set_num_channels", Int32(self.channels))
        set("lame_set_brate", Int32(bitrate))
        set("lame_set_quality", Int32(max(0, min(9, quality))))
        // STEREO = 0, JOINT_STEREO = 1, MONO = 3
        set("lame_set_mode", self.channels == 1 ? 3 : 1)
        set("lame_set_bWriteVbrTag", 0)
        guard lib.initParams?(flags) == 0 else {
            _ = lib.close?(flags)
            throw StreamIOError("lame_init_params rejected \(bitrate) kbps / \(sampleRate) Hz / \(self.channels) ch")
        }
    }

    deinit { _ = lib.close?(flags) }

    public func encode(interleaved: [Float]) throws -> Data {
        let ch = channels
        guard ch > 0, !interleaved.isEmpty else { return Data() }
        let frames = interleaved.count / ch
        var pcm = [Int16](repeating: 0, count: frames * ch)
        for i in 0..<frames * ch {
            let s = max(-1, min(1, interleaved[i]))
            pcm[i] = Int16(s * 32767)
        }
        let outSize = max(8192, frames * ch * 2 + 7200)
        var mp3 = [UInt8](repeating: 0, count: outSize)
        let written: Int32 = pcm.withUnsafeMutableBufferPointer { pcmBuf in
            mp3.withUnsafeMutableBufferPointer { mp3Buf in
                if ch == 2 {
                    return lib.encodeInterleaved?(flags, pcmBuf.baseAddress, Int32(frames), mp3Buf.baseAddress, Int32(outSize)) ?? -1
                }
                return lib.encodeBuffer?(flags, pcmBuf.baseAddress, pcmBuf.baseAddress, Int32(frames), mp3Buf.baseAddress, Int32(outSize)) ?? -1
            }
        }
        if written < 0 { throw StreamIOError("LAME encode failed (\(written))") }
        return Data(mp3.prefix(Int(written)))
    }

    public func flush() throws -> Data {
        var mp3 = [UInt8](repeating: 0, count: 7200)
        let written = mp3.withUnsafeMutableBufferPointer { buf in
            lib.flush?(flags, buf.baseAddress, Int32(buf.count)) ?? 0
        }
        if written < 0 { return Data() }
        return Data(mp3.prefix(Int(written)))
    }
}

final class OpusLibrary {
    static let shared = OpusLibrary()
    let handle: UnsafeMutableRawPointer?
    let create: (@convention(c) (Int32, Int32, Int32, UnsafeMutablePointer<Int32>) -> OpaquePointer?)?
    let encode: (@convention(c) (OpaquePointer?, UnsafePointer<Int16>?, Int32, UnsafeMutablePointer<UInt8>?, Int32) -> Int32)?
    let destroy: (@convention(c) (OpaquePointer?) -> Void)?
    var available: Bool { create != nil && encode != nil }

    private init() {
        let handle = loadLibrary(codecCandidates([
            "libopus.so.0",
            "libopus.so",
            "libopus.dylib",
            "libopus.0.dylib",
            "/usr/lib/x86_64-linux-gnu/libopus.so.0",
            "/opt/homebrew/lib/libopus.dylib",
            "/usr/local/lib/libopus.dylib",
        ]))
        self.handle = handle
        create = loadSymbol(handle, "opus_encoder_create", as: (@convention(c) (Int32, Int32, Int32, UnsafeMutablePointer<Int32>) -> OpaquePointer?).self)
        encode = loadSymbol(handle, "opus_encode", as: (@convention(c) (OpaquePointer?, UnsafePointer<Int16>?, Int32, UnsafeMutablePointer<UInt8>?, Int32) -> Int32).self)
        destroy = loadSymbol(handle, "opus_encoder_destroy", as: (@convention(c) (OpaquePointer?) -> Void).self)
    }
}

/// Opus in an Ogg container. Bitrate stays at libopus's default: the ctl call is variadic
/// and not safe to invoke through dlsym on Apple Silicon. AzuraCast's DJ input does not
/// require a specific Opus bitrate; MP3 and AAC are the station defaults.
public final class OpusOggEncoder: AudioEncoder {
    public let contentType = "audio/ogg"
    public let sampleRate = 48000
    public let channels: Int
    private let encoder: OpaquePointer
    private let lib = OpusLibrary.shared
    private var pending: [Float] = []
    private var sequence: UInt32 = 0
    private var granule: UInt64 = 0
    private let serial: UInt32
    private var headersSent = false
    private var vendorComments: [String: String]
    private var commentDirty = false
    private let frameSize = 960

    public init(channels: Int, comment: SongMetadata) throws {
        let ch = max(1, min(2, channels))
        self.channels = ch
        var err: Int32 = 0
        // OPUS_APPLICATION_AUDIO = 2049
        guard let create = lib.create, let enc = create(48000, Int32(ch), 2049, &err), err == 0 else {
            throw StreamIOError("opus_encoder_create failed (\(err))")
        }
        self.encoder = enc
        self.serial = UInt32.random(in: 1...UInt32.max)
        self.vendorComments = Self.comments(from: comment)
    }

    deinit { lib.destroy?(encoder) }

    public func updateComment(_ song: SongMetadata) {
        vendorComments = Self.comments(from: song)
        commentDirty = headersSent
    }

    public func encode(interleaved: [Float]) throws -> Data {
        pending.append(contentsOf: interleaved)
        var output = Data()
        if !headersSent {
            output.append(page(packets: [opusHead()], type: OggPage.beginning, granule: 0))
            output.append(page(packets: [OpusCommentPacket.make(comments: vendorComments)], type: 0, granule: 0))
            headersSent = true
            commentDirty = false
        } else if commentDirty {
            output.append(page(packets: [OpusCommentPacket.make(comments: vendorComments)], type: 0, granule: granule))
            commentDirty = false
        }
        let need = frameSize * channels
        while pending.count >= need {
            let frame = Array(pending.prefix(need))
            pending.removeFirst(need)
            var pcm = [Int16](repeating: 0, count: frame.count)
            for i in frame.indices {
                pcm[i] = Int16(max(-1, min(1, frame[i])) * 32767)
            }
            var packet = [UInt8](repeating: 0, count: 4000)
            let n = pcm.withUnsafeBufferPointer { buf in
                packet.withUnsafeMutableBufferPointer { out in
                    lib.encode?(encoder, buf.baseAddress, Int32(frameSize), out.baseAddress, Int32(out.count)) ?? -1
                }
            }
            if n < 0 { throw StreamIOError("opus_encode failed (\(n))") }
            granule += UInt64(frameSize)
            output.append(page(packets: [Data(packet.prefix(Int(n)))], type: 0, granule: granule))
        }
        return output
    }

    public func flush() throws -> Data {
        if pending.isEmpty { return Data() }
        let need = frameSize * channels
        if pending.count < need {
            pending.append(contentsOf: repeatElement(0, count: need - pending.count))
        }
        return try encode(interleaved: [])
    }

    private func page(packets: [Data], type: UInt8, granule: UInt64) -> Data {
        let page = OggPage(headerType: type, granule: granule, serial: serial, sequence: sequence, packets: packets)
        sequence += 1
        return page.encode()
    }

    private func opusHead() -> Data {
        var data = Data("OpusHead".utf8)
        data.append(1)
        data.append(UInt8(channels))
        var preskip = UInt16(312).littleEndian
        withUnsafeBytes(of: &preskip) { data.append(contentsOf: $0) }
        var rate = UInt32(48000).littleEndian
        withUnsafeBytes(of: &rate) { data.append(contentsOf: $0) }
        var gain = Int16(0).littleEndian
        withUnsafeBytes(of: &gain) { data.append(contentsOf: $0) }
        data.append(0)
        return data
    }

    private static func comments(from song: SongMetadata) -> [String: String] {
        var comments: [String: String] = [:]
        if !song.artist.isEmpty { comments["ARTIST"] = song.artist }
        if !song.title.isEmpty { comments["TITLE"] = song.title }
        if !song.album.isEmpty { comments["ALBUM"] = song.album }
        comments["DESCRIPTION"] = song.displayLine
        return comments
    }
}

public struct LinearResampler {
    public let channels: Int
    public let step: Double
    private var held: [Float]
    private var position: Double

    public init(fromRate: Double, toRate: Double, channels: Int) {
        self.channels = max(1, channels)
        if fromRate > 0, toRate > 0 {
            self.step = fromRate / toRate
        } else {
            self.step = 1
        }
        self.held = []
        self.position = 0
    }

    public mutating func process(_ input: [Float]) -> [Float] {
        let ch = channels
        if abs(step - 1) < 0.000_001 { return input }
        var source = held
        source.append(contentsOf: input)
        let frames = source.count / ch
        guard frames >= 2 else {
            held = source
            return []
        }
        var out: [Float] = []
        var pos = position
        while pos + 1 < Double(frames) {
            let index = Int(pos)
            let frac = Float(pos - Double(index))
            let base = index * ch
            let next = base + ch
            if next + ch - 1 >= source.count { break }
            for c in 0..<ch {
                let a = source[base + c]
                let b = source[next + c]
                out.append(a + (b - a) * frac)
            }
            pos += step
        }
        let consumed = min(Int(pos), frames - 1)
        if consumed > 0 {
            held = Array(source[(consumed * ch)...])
            position = pos - Double(consumed)
        } else {
            held = source
            position = pos
        }
        return out
    }
}

public enum ChannelMixer {
    public static func convert(_ input: [Float], from: Int, to: Int) -> [Float] {
        if from == to || from <= 0 || to <= 0 { return input }
        if from == 1 && to == 2 {
            var out: [Float] = []
            out.reserveCapacity(input.count * 2)
            for sample in input {
                out.append(sample)
                out.append(sample)
            }
            return out
        }
        if to == 1 {
            var out: [Float] = []
            var index = 0
            while index + from <= input.count {
                var sum: Float = 0
                for c in 0..<from { sum += input[index + c] }
                out.append(sum / Float(from))
                index += from
            }
            return out
        }
        var out: [Float] = []
        var index = 0
        while index + from <= input.count {
            for c in 0..<to {
                out.append(input[index + min(c, from - 1)])
            }
            index += from
        }
        return out
    }
}

#if canImport(AudioToolbox)
import AudioToolbox

public final class AppleAACEncoder: AudioEncoder {
    public let contentType = "audio/aac"
    public let sampleRate: Int
    public let channels: Int
    private var converter: AudioConverterRef?
    private var pending = [Float]()
    private let framesPerPacket: Int
    private let profile: Int

    public init(sampleRate: Int, channels: Int, bitrate: Int, he: Bool) throws {
        self.sampleRate = sampleRate
        self.channels = max(1, min(2, channels))
        self.framesPerPacket = he ? 2048 : 1024
        self.profile = 1 // AAC-LC object type 2 → ADTS profile 1. HE falls back to LC if needed.
        var inputDesc = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate),
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
            mBytesPerPacket: UInt32(self.channels * 4),
            mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(self.channels * 4),
            mChannelsPerFrame: UInt32(self.channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        var outputDesc = AudioStreamBasicDescription(
            mSampleRate: Float64(sampleRate),
            mFormatID: he ? kAudioFormatMPEG4AAC_HE : kAudioFormatMPEG4AAC,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(framesPerPacket),
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(self.channels),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var converter: AudioConverterRef?
        var status = AudioConverterNew(&inputDesc, &outputDesc, &converter)
        if status != noErr || converter == nil {
            outputDesc.mFormatID = kAudioFormatMPEG4AAC
            outputDesc.mFramesPerPacket = 1024
            status = AudioConverterNew(&inputDesc, &outputDesc, &converter)
        }
        guard status == noErr, let converter else {
            throw StreamIOError("AudioConverter could not open AAC (\(status))")
        }
        self.converter = converter
        var br = UInt32(max(8, bitrate) * 1000)
        AudioConverterSetProperty(converter, kAudioConverterEncodeBitRate, UInt32(MemoryLayout<UInt32>.size), &br)
    }

    deinit {
        if let converter { AudioConverterDispose(converter) }
    }

    public func encode(interleaved: [Float]) throws -> Data {
        pending.append(contentsOf: interleaved)
        guard let converter else { return Data() }
        var output = Data()
        let packetFrames = framesPerPacket
        let maxPacketBytes = 1536 * channels
        while pending.count / channels >= packetFrames {
            // Hand the converter exactly the frames we have. When it asks for more than that,
            // the input proc answers aacNoMoreInput and the converter keeps what it already took.
            let box = AACInput(samples: pending, channels: channels)
            let user = Unmanaged.passUnretained(box).toOpaque()
            var packets: UInt32 = 1
            var packetDescription = AudioStreamPacketDescription()
            let out = UnsafeMutableRawPointer.allocate(byteCount: maxPacketBytes, alignment: 16)
            defer { out.deallocate() }
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(maxPacketBytes), mData: out)
            )
            let status = AudioConverterFillComplexBuffer(converter, aacInputProc, user, &packets, &list, &packetDescription)
            if (status == noErr || status == aacNoMoreInput) && packets > 0 {
                let produced = Int(packetDescription.mDataByteSize > 0 ? packetDescription.mDataByteSize : list.mBuffers.mDataByteSize)
                if produced > 0, let data = list.mBuffers.mData {
                    let header = ADTSHeader.bytes(profile: profile, sampleRate: sampleRate, channels: channels, aacFrameLength: produced)
                    output.append(contentsOf: header)
                    output.append(data.assumingMemoryBound(to: UInt8.self).advanced(by: Int(packetDescription.mStartOffset)), count: produced)
                }
            }
            let consumed = min(pending.count, box.consumedFrames * channels)
            if consumed > 0 {
                pending.removeFirst(consumed)
            }
            if status != noErr && status != aacNoMoreInput {
                throw StreamIOError("AAC encoder failed (\(status))")
            }
            if consumed == 0 && packets == 0 { break }
        }
        return output
    }

    public func flush() throws -> Data { Data() }
}

/// Returned by the input proc when it has handed over everything it holds. Any non-zero
/// value works; the converter stops this call and keeps the frames it has already buffered.
private let aacNoMoreInput: OSStatus = 0x6E6F_6D6F // 'nomo'

/// Owns a stable copy of the PCM for one fill call, so the pointer given to the converter
/// stays valid for as long as the converter may read it.
private final class AACInput {
    let storage: UnsafeMutablePointer<Float>
    let frames: Int
    let channels: Int
    var consumedFrames = 0

    init(samples: [Float], channels: Int) {
        self.channels = max(1, channels)
        self.frames = samples.count / self.channels
        storage = UnsafeMutablePointer<Float>.allocate(capacity: max(1, samples.count))
        samples.withUnsafeBufferPointer { buffer in
            if let base = buffer.baseAddress { storage.initialize(from: base, count: samples.count) }
        }
    }

    deinit { storage.deallocate() }
}

private func aacInputProc(
    _ converter: AudioConverterRef,
    _ ioNumberDataPackets: UnsafeMutablePointer<UInt32>,
    _ ioData: UnsafeMutablePointer<AudioBufferList>,
    _ outDataPacketDescription: UnsafeMutablePointer<UnsafeMutablePointer<AudioStreamPacketDescription>?>?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userData else {
        ioNumberDataPackets.pointee = 0
        return aacNoMoreInput
    }
    let box = Unmanaged<AACInput>.fromOpaque(userData).takeUnretainedValue()
    let available = box.frames - box.consumedFrames
    let frames = min(Int(ioNumberDataPackets.pointee), max(0, available))
    if frames <= 0 {
        ioNumberDataPackets.pointee = 0
        return aacNoMoreInput
    }
    let start = box.consumedFrames * box.channels
    box.consumedFrames += frames
    ioData.pointee.mNumberBuffers = 1
    ioData.pointee.mBuffers.mNumberChannels = UInt32(box.channels)
    ioData.pointee.mBuffers.mDataByteSize = UInt32(frames * box.channels * MemoryLayout<Float>.size)
    ioData.pointee.mBuffers.mData = UnsafeMutableRawPointer(box.storage + start)
    ioNumberDataPackets.pointee = UInt32(frames)
    return noErr
}
#endif
