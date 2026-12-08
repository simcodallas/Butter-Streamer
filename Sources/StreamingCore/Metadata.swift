import Foundation

public struct SongMetadata: Equatable, Sendable, Codable {
    public var artist: String
    public var title: String
    public var album: String
    public var artworkURL: String?

    public init(artist: String = "", title: String = "", album: String = "", artworkURL: String? = nil) {
        self.artist = artist
        self.title = title
        self.album = album
        self.artworkURL = artworkURL
    }

    enum CodingKeys: String, CodingKey {
        case artist, title, album, song
        case artworkURL = "artwork_url"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        let title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        let album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        let art = try c.decodeIfPresent(String.self, forKey: .artworkURL)
        let song = try c.decodeIfPresent(String.self, forKey: .song)
        if artist.isEmpty && title.isEmpty, let song, !song.isEmpty {
            let parsed = SongMetadata.parse(line: song)
            self.artist = parsed.artist
            self.title = parsed.title
            self.album = album
            self.artworkURL = art
        } else {
            self.artist = artist
            self.title = title
            self.album = album
            self.artworkURL = art
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(artist, forKey: .artist)
        try c.encode(title, forKey: .title)
        try c.encode(album, forKey: .album)
        try c.encodeIfPresent(artworkURL, forKey: .artworkURL)
        try c.encode(displayLine, forKey: .song)
    }

    /// "Artist - Title", or just the piece that is present.
    public var displayLine: String {
        let a = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !a.isEmpty && !t.isEmpty { return "\(a) - \(t)" }
        if !t.isEmpty { return t }
        return a
    }

    public static func parse(line: String) -> SongMetadata {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = trimmed.range(of: " - ") {
            let artist = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let title = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            return SongMetadata(artist: artist, title: title)
        }
        return SongMetadata(artist: "", title: trimmed)
    }
}

public struct MetadataTemplate: Equatable, Sendable, Codable {
    /// Tokens: `{artist}` `{title}` `{album}`. Applied only when that field is used.
    public var pattern: String
    public var prefix: String
    public var suffix: String
    public var encoding: MetadataCharacterEncoding

    public init(pattern: String = "{artist} - {title}", prefix: String = "", suffix: String = "", encoding: MetadataCharacterEncoding = .utf8) {
        self.pattern = pattern
        self.prefix = prefix
        self.suffix = suffix
        self.encoding = encoding
    }

    public func format(_ song: SongMetadata) -> String {
        var text = pattern
        text = text.replacingOccurrences(of: "{artist}", with: song.artist)
        text = text.replacingOccurrences(of: "{title}", with: song.title)
        text = text.replacingOccurrences(of: "{album}", with: song.album)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Avoid a dangling separator when the pattern is the default and one side is empty.
        if pattern == "{artist} - {title}" {
            text = song.displayLine
        }
        while text.contains("  ") {
            text = text.replacingOccurrences(of: "  ", with: " ")
        }
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " -"))
        return prefix + text + suffix
    }
}

public enum MetadataDebounceAction: Equatable, Sendable {
    case send(SongMetadata)
    case hold(until: TimeInterval, latest: SongMetadata)
}

/// Sends the first update immediately and collapses bursts to the latest song.
public struct MetadataDebouncer: Equatable, Sendable {
    public var minimumInterval: TimeInterval
    public private(set) var lastSentAt: TimeInterval?
    public private(set) var pending: SongMetadata?
    public private(set) var pendingReadyAt: TimeInterval?

    public init(minimumInterval: TimeInterval = 5) {
        self.minimumInterval = minimumInterval
        self.lastSentAt = nil
        self.pending = nil
        self.pendingReadyAt = nil
    }

    public mutating func submit(_ song: SongMetadata, at time: TimeInterval) -> MetadataDebounceAction {
        let interval = max(0, minimumInterval)
        if let last = lastSentAt, time - last < interval {
            pending = song
            pendingReadyAt = last + interval
            return .hold(until: last + interval, latest: song)
        }
        lastSentAt = time
        pending = nil
        pendingReadyAt = nil
        return .send(song)
    }

    /// Call from the wall-clock tick. Returns a song when a held update is due.
    public mutating func flush(at time: TimeInterval) -> SongMetadata? {
        guard let ready = pendingReadyAt, time >= ready, let song = pending else { return nil }
        pending = nil
        pendingReadyAt = nil
        lastSentAt = time
        return song
    }
}

public enum SongFileSelection: String, Codable, Sendable {
    case entireFile
    case firstLine
    case lastLine
}

public enum SongFileReader {
    public static func extract(text: String, selection: SongFileSelection) -> String {
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
        let nonEmpty = lines.filter { !$0.isEmpty }
        switch selection {
        case .entireFile:
            return nonEmpty.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        case .firstLine:
            return nonEmpty.first ?? ""
        case .lastLine:
            return nonEmpty.last ?? ""
        }
    }

    public static func metadata(text: String, selection: SongFileSelection) -> SongMetadata {
        SongMetadata.parse(line: extract(text: text, selection: selection))
    }
}

/// Shoutcast / ICY in-band metadata block inserted every `interval` audio bytes.
public enum ICYMetadata {
    public static func block(streamTitle: String, streamURL: String = "") -> Data {
        var payload = "StreamTitle='\(escaped(streamTitle))';"
        if !streamURL.isEmpty {
            payload += "StreamUrl='\(escaped(streamURL))';"
        }
        let raw = Array(payload.utf8)
        let lengthUnits = (raw.count + 15) / 16
        let clamped = min(255, lengthUnits)
        var bytes = [UInt8(clamped)]
        bytes.append(contentsOf: raw.prefix(clamped * 16))
        if bytes.count < 1 + clamped * 16 {
            bytes.append(contentsOf: repeatElement(0, count: 1 + clamped * 16 - bytes.count))
        }
        return Data(bytes)
    }

    public static func insert(audio: Data, interval: Int, pendingAudioBytes: inout Int, metadata: Data) -> Data {
        guard interval > 0 else { return audio }
        var output = Data()
        var input = audio
        while !input.isEmpty {
            let room = interval - pendingAudioBytes
            if room <= 0 {
                output.append(metadata)
                pendingAudioBytes = 0
                continue
            }
            let take = min(room, input.count)
            output.append(input.prefix(take))
            input.removeFirst(take)
            pendingAudioBytes += take
            if pendingAudioBytes >= interval {
                output.append(metadata)
                pendingAudioBytes = 0
            }
        }
        return output
    }

    private static func escaped(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "’")
    }
}

/// Ogg CRC-32 (polynomial 0x04C11DB7, not reflected). Used for Opus/Vorbis pages.
public enum OggCRC {
    public static let table: [UInt32] = {
        var table = [UInt32](repeating: 0, count: 256)
        for i in 0..<256 {
            var r = UInt32(i) << 24
            for _ in 0..<8 {
                if r & 0x8000_0000 != 0 {
                    r = (r << 1) ^ 0x04C1_1DB7
                } else {
                    r <<= 1
                }
            }
            table[i] = r
        }
        return table
    }()

    public static func checksum(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0
        for byte in bytes {
            let index = Int(((crc >> 24) ^ UInt32(byte)) & 0xFF)
            crc = (crc << 8) ^ table[index]
        }
        return crc
    }
}

public struct OggPage {
    public var headerType: UInt8
    public var granule: UInt64
    public var serial: UInt32
    public var sequence: UInt32
    public var packets: [Data]

    public static let continued: UInt8 = 0x01
    public static let beginning: UInt8 = 0x02
    public static let ending: UInt8 = 0x04

    public func encode() -> Data {
        var segments: [UInt8] = []
        var payload = Data()
        for packet in packets {
            let bytes = [UInt8](packet)
            if bytes.isEmpty {
                segments.append(0)
                continue
            }
            var offset = 0
            while offset < bytes.count {
                let n = min(255, bytes.count - offset)
                segments.append(UInt8(n))
                payload.append(contentsOf: bytes[offset..<(offset + n)])
                offset += n
            }
            // A packet whose length is a positive multiple of 255 needs a 0-length lacing value to end it.
            if bytes.count % 255 == 0 {
                segments.append(0)
            }
        }
        if segments.count > 255 {
            // Caller should not pack that many packets into one page. Truncate segments defensively.
            segments = Array(segments.prefix(255))
        }
        var page = [UInt8](repeating: 0, count: 27 + segments.count)
        page[0] = UInt8(ascii: "O")
        page[1] = UInt8(ascii: "g")
        page[2] = UInt8(ascii: "g")
        page[3] = UInt8(ascii: "S")
        page[4] = 0
        page[5] = headerType
        writeLE64(granule, into: &page, at: 6)
        writeLE32(serial, into: &page, at: 14)
        writeLE32(sequence, into: &page, at: 18)
        // CRC at 22 is zero while computing.
        page[26] = UInt8(segments.count)
        for (i, seg) in segments.enumerated() {
            page[27 + i] = seg
        }
        var all = page
        all.append(contentsOf: payload)
        let crc = OggCRC.checksum(all)
        writeLE32(crc, into: &all, at: 22)
        return Data(all)
    }

    private func writeLE32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
        bytes[offset] = UInt8(value & 0xFF)
        bytes[offset + 1] = UInt8((value >> 8) & 0xFF)
        bytes[offset + 2] = UInt8((value >> 16) & 0xFF)
        bytes[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    private func writeLE64(_ value: UInt64, into bytes: inout [UInt8], at offset: Int) {
        var v = value
        for i in 0..<8 {
            bytes[offset + i] = UInt8(v & 0xFF)
            v >>= 8
        }
    }
}

/// OpusTags packet so a later chained page can carry updated comments.
public enum OpusCommentPacket {
    public static func make(vendor: String = "ButterStreamer", comments: [String: String]) -> Data {
        var data = Data("OpusTags".utf8)
        func appendString(_ string: String) {
            let bytes = [UInt8](string.utf8)
            var n = UInt32(bytes.count).littleEndian
            withUnsafeBytes(of: &n) { data.append(contentsOf: $0) }
            data.append(contentsOf: bytes)
        }
        appendString(vendor)
        var count = UInt32(comments.count).littleEndian
        withUnsafeBytes(of: &count) { data.append(contentsOf: $0) }
        for (key, value) in comments.sorted(by: { $0.key < $1.key }) {
            appendString("\(key)=\(value)")
        }
        return data
    }
}

/// ADTS header for raw AAC frames from AudioToolbox, which Icecast and harbor expect as `audio/aac`.
public enum ADTSHeader {
    /// `profile` is the MPEG-4 object type minus one. AAC-LC is 1 (object type 2).
    public static func bytes(profile: Int = 1, sampleRate: Int, channels: Int, aacFrameLength: Int) -> [UInt8] {
        let frameLength = 7 + aacFrameLength
        let freq = sampleRateIndex(sampleRate)
        let chan = max(0, min(7, channels))
        let prof = max(0, min(3, profile))
        var header = [UInt8](repeating: 0, count: 7)
        header[0] = 0xFF
        header[1] = 0xF1 // MPEG-4, layer 0, protection absent
        header[2] = UInt8((prof << 6) | (freq << 2) | ((chan >> 2) & 0x1))
        header[3] = UInt8(((chan & 0x3) << 6) | ((frameLength >> 11) & 0x3))
        header[4] = UInt8((frameLength >> 3) & 0xFF)
        header[5] = UInt8(((frameLength & 0x7) << 5) | 0x1F)
        header[6] = 0xFC
        return header
    }

    public static func sampleRateIndex(_ sampleRate: Int) -> Int {
        let rates = [96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350]
        return rates.firstIndex(of: sampleRate) ?? 4
    }
}
