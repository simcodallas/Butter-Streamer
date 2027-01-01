import Foundation

public enum MetadataAuthMode: String, Codable, Sendable {
    /// DJ / source user. This is what AzuraCast harbor expects on the DJ port.
    case sourceCredentials
    /// Icecast `/admin/metadata` with the admin user. The password is stored beside the source password.
    case adminUser
}

public struct ServerProfile: Equatable, Sendable, Codable, Identifiable {
    public var id: UUID
    public var name: String
    public var kind: ServerKind
    public var host: String
    public var port: Int
    public var mount: String
    public var username: String
    public var useTLS: Bool
    public var sourceMethod: SourceMethod
    public var shoutcastStreamID: Int
    public var metadataAuth: MetadataAuthMode
    public var adminUsername: String
    public var publicNowPlayingURL: String
    public var stationShortName: String
    public var publicPageURL: String

    public init(
        id: UUID = UUID(),
        name: String,
        kind: ServerKind,
        host: String,
        port: Int,
        mount: String = "/stream",
        username: String = "source",
        useTLS: Bool = false,
        sourceMethod: SourceMethod = .put,
        shoutcastStreamID: Int = 1,
        metadataAuth: MetadataAuthMode = .adminUser,
        adminUsername: String = "admin",
        publicNowPlayingURL: String = "",
        stationShortName: String = "",
        publicPageURL: String = ""
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.host = host
        self.port = port
        self.mount = mount
        self.username = username
        self.useTLS = useTLS
        self.sourceMethod = sourceMethod
        self.shoutcastStreamID = shoutcastStreamID
        self.metadataAuth = metadataAuth
        self.adminUsername = adminUsername
        self.publicNowPlayingURL = publicNowPlayingURL
        self.stationShortName = stationShortName
        self.publicPageURL = publicPageURL
    }

    public static func azuraCast(_ station: RocketRadioStation) -> ServerProfile {
        ServerProfile(
            id: station.profileID,
            name: station.displayName,
            kind: .azuraCast,
            host: station.host,
            port: station.djPort,
            mount: "/",
            username: station.username,
            useTLS: false,
            sourceMethod: .put,
            shoutcastStreamID: 1,
            metadataAuth: .sourceCredentials,
            adminUsername: station.username,
            publicNowPlayingURL: station.nowPlayingURL,
            stationShortName: station.shortName,
            publicPageURL: station.publicPageURL
        )
    }

    public var secretAccount: String { "server.\(id.uuidString)" }
    public var adminSecretAccount: String { "server.\(id.uuidString).admin" }
}

public enum AudioInputMode: String, Codable, Sendable {
    case device
    case systemAudio
    /// One application's audio, via ScreenCaptureKit. macOS only.
    case applicationAudio
    case testTone
}

public struct AudioSettings: Equatable, Sendable, Codable {
    public var mode: AudioInputMode
    public var deviceID: String
    public var sampleRate: Double
    public var channels: Int
    /// Linear multiplier. 1 is unity. Used when auto gain is off.
    public var inputGain: Double
    /// Bundle id of the app captured when `mode` is `applicationAudio`.
    public var applicationBundleID: String?
    public var applicationName: String?

    /// Fresh installs on the Mac capture system audio, so a DJ does not have to know
    /// which input their sound comes from. iPhone and iPad have no system-audio mode.
    public static var defaultMode: AudioInputMode {
        #if os(macOS)
        return .systemAudio
        #else
        return .device
        #endif
    }

    /// What a saved settings file written before 0.2.4 meant when it had no audio mode.
    public static let legacyMode: AudioInputMode = .device

    public init(
        mode: AudioInputMode = AudioSettings.defaultMode,
        deviceID: String = "default",
        sampleRate: Double = 44100,
        channels: Int = 2,
        inputGain: Double = 1,
        applicationBundleID: String? = nil,
        applicationName: String? = nil
    ) {
        self.mode = mode
        self.deviceID = deviceID
        self.sampleRate = sampleRate
        self.channels = channels
        self.inputGain = inputGain
        self.applicationBundleID = applicationBundleID
        self.applicationName = applicationName
    }
}

extension AudioSettings {
    private enum CodingKeys: String, CodingKey {
        case mode, deviceID, sampleRate, channels, inputGain, applicationBundleID, applicationName
    }

    /// A saved audio block without a mode keeps the old default (input device),
    /// so upgrading never switches an existing user's source.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fresh = AudioSettings()
        mode = try container.decodeIfPresent(AudioInputMode.self, forKey: .mode) ?? AudioSettings.legacyMode
        deviceID = try container.decodeIfPresent(String.self, forKey: .deviceID) ?? fresh.deviceID
        sampleRate = try container.decodeIfPresent(Double.self, forKey: .sampleRate) ?? fresh.sampleRate
        channels = try container.decodeIfPresent(Int.self, forKey: .channels) ?? fresh.channels
        inputGain = try container.decodeIfPresent(Double.self, forKey: .inputGain) ?? fresh.inputGain
        applicationBundleID = try container.decodeIfPresent(String.self, forKey: .applicationBundleID)
        applicationName = try container.decodeIfPresent(String.self, forKey: .applicationName)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(mode, forKey: .mode)
        try container.encode(deviceID, forKey: .deviceID)
        try container.encode(sampleRate, forKey: .sampleRate)
        try container.encode(channels, forKey: .channels)
        try container.encode(inputGain, forKey: .inputGain)
        try container.encodeIfPresent(applicationBundleID, forKey: .applicationBundleID)
        try container.encodeIfPresent(applicationName, forKey: .applicationName)
    }
}

public struct EncoderSettings: Equatable, Sendable, Codable {
    public var codec: StreamCodec
    public var bitrate: Int
    public var sampleRate: Int
    public var channels: Int
    /// LAME quality 0 (slow, better) through 9 (fast). 2 is a strong default.
    public var quality: Int
    public var inBandMetadata: Bool

    public init(codec: StreamCodec = .mp3, bitrate: Int = 128, sampleRate: Int = 44100, channels: Int = 2, quality: Int = 2, inBandMetadata: Bool = false) {
        self.codec = codec
        self.bitrate = bitrate
        self.sampleRate = sampleRate
        self.channels = channels
        self.quality = quality
        self.inBandMetadata = inBandMetadata
    }
}

public struct MetadataSettings: Equatable, Sendable, Codable {
    public var template: MetadataTemplate
    public var minimumIntervalSeconds: Double
    public var httpEnabled: Bool
    public var httpBindHost: String
    public var httpPort: Int
    public var httpToken: String
    public var watchFileEnabled: Bool
    public var watchFilePath: String
    public var watchFileSelection: SongFileSelection
    public var appleMusicEnabled: Bool
    public var spotifyEnabled: Bool

    public init(
        template: MetadataTemplate = MetadataTemplate(),
        minimumIntervalSeconds: Double = 5,
        httpEnabled: Bool = true,
        httpBindHost: String = "127.0.0.1",
        httpPort: Int = 8756,
        httpToken: String = "",
        watchFileEnabled: Bool = false,
        watchFilePath: String = "",
        watchFileSelection: SongFileSelection = .entireFile,
        appleMusicEnabled: Bool = false,
        spotifyEnabled: Bool = false
    ) {
        self.template = template
        self.minimumIntervalSeconds = minimumIntervalSeconds
        self.httpEnabled = httpEnabled
        self.httpBindHost = httpBindHost
        self.httpPort = httpPort
        self.httpToken = httpToken
        self.watchFileEnabled = watchFileEnabled
        self.watchFilePath = watchFilePath
        self.watchFileSelection = watchFileSelection
        self.appleMusicEnabled = appleMusicEnabled
        self.spotifyEnabled = spotifyEnabled
    }
}

public enum RecordingFormat: String, Codable, Sendable {
    case encodedStream
    case wav
    case both
}

public struct RecordingSettings: Equatable, Sendable, Codable {
    public var autoStartOnConnect: Bool
    public var directory: String
    public var filenamePattern: String
    public var format: RecordingFormat
    /// 0 disables splitting.
    public var splitSeconds: Double
    public var stopOnDisconnect: Bool

    public init(
        autoStartOnConnect: Bool = false,
        directory: String = "",
        filenamePattern: String = "{station}-{date}_{time}",
        format: RecordingFormat = .encodedStream,
        splitSeconds: Double = 0,
        stopOnDisconnect: Bool = false
    ) {
        self.autoStartOnConnect = autoStartOnConnect
        self.directory = directory
        self.filenamePattern = filenamePattern
        self.format = format
        self.splitSeconds = splitSeconds
        self.stopOnDisconnect = stopOnDisconnect
    }
}

public struct AppConfiguration: Equatable, Sendable {
    public static let currentVersion = 2

    public var version: Int
    public var audio: AudioSettings
    public var encoder: EncoderSettings
    public var servers: [ServerProfile]
    public var selectedServerID: UUID?
    public var streamInfo: StreamInfo
    public var metadata: MetadataSettings
    public var recording: RecordingSettings
    public var silence: SilenceDisconnectSettings
    public var autoStart: SignalAutoStartSettings
    public var connection: ConnectionSettings
    public var obs: OBSSyncSettings
    public var autoGain: AutoGainSettings

    public init(
        version: Int = AppConfiguration.currentVersion,
        audio: AudioSettings = AudioSettings(),
        encoder: EncoderSettings = EncoderSettings(),
        servers: [ServerProfile] = RocketRadioStation.all.map(ServerProfile.azuraCast),
        selectedServerID: UUID? = RocketRadioStation.rocketRadio.profileID,
        streamInfo: StreamInfo = StreamInfo(
            name: "Rocket Radio",
            description: "Live from the studio",
            genre: "Rock",
            url: "https://radio.myrocketradio.com/public/rocket_radio",
            isPublic: true
        ),
        metadata: MetadataSettings = MetadataSettings(),
        recording: RecordingSettings = RecordingSettings(),
        silence: SilenceDisconnectSettings = .default,
        autoStart: SignalAutoStartSettings = .default,
        connection: ConnectionSettings = ConnectionSettings(),
        obs: OBSSyncSettings = .freshInstall,
        autoGain: AutoGainSettings = .default
    ) {
        self.version = version
        self.audio = audio
        self.encoder = encoder
        self.servers = servers
        self.selectedServerID = selectedServerID
        self.streamInfo = streamInfo
        self.metadata = metadata
        self.recording = recording
        self.silence = silence
        self.autoStart = autoStart
        self.connection = connection
        self.obs = obs
        self.autoGain = autoGain
    }

    public var selectedServer: ServerProfile? {
        if let id = selectedServerID, let match = servers.first(where: { $0.id == id }) {
            return match
        }
        return servers.first
    }

    public func passwordAccount(for server: ServerProfile) -> String { server.secretAccount }
}

extension AppConfiguration: Codable {
    private enum CodingKeys: String, CodingKey {
        case version, audio, encoder, servers, selectedServerID, streamInfo, metadata, recording, silence, autoStart, connection, obs, autoGain
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fresh = AppConfiguration()
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? fresh.version
        // A saved file with no audio block predates 0.2.4: keep the input device.
        audio = try container.decodeIfPresent(AudioSettings.self, forKey: .audio) ?? AudioSettings(mode: AudioSettings.legacyMode)
        encoder = try container.decodeIfPresent(EncoderSettings.self, forKey: .encoder) ?? fresh.encoder
        servers = try container.decodeIfPresent([ServerProfile].self, forKey: .servers) ?? fresh.servers
        selectedServerID = try container.decodeIfPresent(UUID.self, forKey: .selectedServerID) ?? fresh.selectedServerID
        streamInfo = try container.decodeIfPresent(StreamInfo.self, forKey: .streamInfo) ?? fresh.streamInfo
        metadata = try container.decodeIfPresent(MetadataSettings.self, forKey: .metadata) ?? fresh.metadata
        recording = try container.decodeIfPresent(RecordingSettings.self, forKey: .recording) ?? fresh.recording
        silence = try container.decodeIfPresent(SilenceDisconnectSettings.self, forKey: .silence) ?? fresh.silence
        autoStart = try container.decodeIfPresent(SignalAutoStartSettings.self, forKey: .autoStart) ?? fresh.autoStart
        connection = try container.decodeIfPresent(ConnectionSettings.self, forKey: .connection) ?? fresh.connection
        // v0.1 files have neither key. Missing means "off", not a decode failure.
        obs = try container.decodeIfPresent(OBSSyncSettings.self, forKey: .obs) ?? .default
        autoGain = try container.decodeIfPresent(AutoGainSettings.self, forKey: .autoGain) ?? .default
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(audio, forKey: .audio)
        try container.encode(self.encoder, forKey: .encoder)
        try container.encode(servers, forKey: .servers)
        try container.encodeIfPresent(selectedServerID, forKey: .selectedServerID)
        try container.encode(streamInfo, forKey: .streamInfo)
        try container.encode(metadata, forKey: .metadata)
        try container.encode(recording, forKey: .recording)
        try container.encode(silence, forKey: .silence)
        try container.encode(autoStart, forKey: .autoStart)
        try container.encode(connection, forKey: .connection)
        try container.encode(obs, forKey: .obs)
        try container.encode(autoGain, forKey: .autoGain)
    }
}

public struct ExportedSettings: Equatable, Sendable, Codable {
    public var configuration: AppConfiguration
    /// Included only when the user asks to export secrets. Otherwise empty.
    public var passwords: [String: String]

    public init(configuration: AppConfiguration, passwords: [String: String] = [:]) {
        self.configuration = configuration
        self.passwords = passwords
    }
}

public enum SettingsDocument {
    public static func export(_ configuration: AppConfiguration, passwords: [String: String] = [:], includeSecrets: Bool = false) throws -> Data {
        let doc = ExportedSettings(configuration: configuration, passwords: includeSecrets ? passwords : [:])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(doc)
    }

    public static func load(_ data: Data) throws -> ExportedSettings {
        try JSONDecoder().decode(ExportedSettings.self, from: data)
    }
}

public protocol SecretStore: AnyObject {
    func setPassword(_ password: String, account: String) throws
    func password(account: String) -> String?
    func deletePassword(account: String) throws
}

public final class InMemorySecretStore: SecretStore {
    private let lock = NSLock()
    private var values: [String: String] = [:]

    public init() {}

    public func setPassword(_ password: String, account: String) throws {
        lock.lock()
        values[account] = password
        lock.unlock()
    }

    public func password(account: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return values[account]
    }

    public func deletePassword(account: String) throws {
        lock.lock()
        values.removeValue(forKey: account)
        lock.unlock()
    }
}

public enum FilenameTemplate {
    public static func render(pattern: String, station: String, date: Date, codec: String, bitrate: Int, calendar: Calendar = Calendar(identifier: .gregorian), timeZone: TimeZone = TimeZone(secondsFromGMT: 0)!) -> String {
        var cal = calendar
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        func pad(_ value: Int?, width: Int = 2) -> String {
            String(format: "%0\(width)d", value ?? 0)
        }
        let year = pad(c.year, width: 4)
        let month = pad(c.month)
        let day = pad(c.day)
        let hour = pad(c.hour)
        let minute = pad(c.minute)
        let second = pad(c.second)
        let dateStamp = "\(year)-\(month)-\(day)"
        let timeStamp = "\(hour)-\(minute)-\(second)"
        var text = pattern
        let tokens: [(String, String)] = [
            ("{station}", safe(station)),
            ("{date}", dateStamp),
            ("{time}", timeStamp),
            ("{year}", year),
            ("{month}", month),
            ("{day}", day),
            ("{hour}", hour),
            ("{minute}", minute),
            ("{second}", second),
            ("{codec}", safe(codec)),
            ("{bitrate}", String(bitrate)),
            ("%Y", year),
            ("%m", month),
            ("%d", day),
            ("%H", hour),
            ("%M", minute),
            ("%S", second),
            ("%%", "%"),
        ]
        for (token, value) in tokens {
            text = text.replacingOccurrences(of: token, with: value)
        }
        if text.isEmpty { text = "recording-\(dateStamp)_\(timeStamp)" }
        return text
    }

    public static func safe(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        var out = ""
        for scalar in value.unicodeScalars {
            if allowed.contains(scalar) {
                out.unicodeScalars.append(scalar)
            } else if scalar == " " {
                out.append("-")
            }
        }
        let collapsed = out.replacingOccurrences(of: "--", with: "-")
        return collapsed.isEmpty ? "station" : collapsed
    }
}

public struct RecordingSplitPlanner: Equatable, Sendable {
    public var splitSeconds: Double
    public private(set) var segmentStartedAt: TimeInterval?

    public init(splitSeconds: Double) {
        self.splitSeconds = splitSeconds
        self.segmentStartedAt = nil
    }

    public mutating func start(at time: TimeInterval) {
        segmentStartedAt = time
    }

    /// True when this sample should open a new file. Updates the segment clock when it splits.
    public mutating func shouldSplit(at time: TimeInterval) -> Bool {
        guard splitSeconds > 0, let start = segmentStartedAt else { return false }
        if time - start >= splitSeconds {
            segmentStartedAt = time
            return true
        }
        return false
    }
}

public enum WAVWriter {
    public static func header(dataBytes: Int, sampleRate: Int, channels: Int, bitsPerSample: Int = 16) -> Data {
        let blockAlign = channels * bitsPerSample / 8
        let byteRate = sampleRate * blockAlign
        var data = Data()
        data.append(contentsOf: [UInt8]("RIFF".utf8))
        data.appendLE(UInt32(36 + dataBytes))
        data.append(contentsOf: [UInt8]("WAVE".utf8))
        data.append(contentsOf: [UInt8]("fmt ".utf8))
        data.appendLE(UInt32(16))
        data.appendLE(UInt16(1)) // PCM
        data.appendLE(UInt16(channels))
        data.appendLE(UInt32(sampleRate))
        data.appendLE(UInt32(byteRate))
        data.appendLE(UInt16(blockAlign))
        data.appendLE(UInt16(bitsPerSample))
        data.append(contentsOf: [UInt8]("data".utf8))
        data.appendLE(UInt32(dataBytes))
        return data
    }

    public static func pcm16(interleaved: [Float], channels: Int) -> Data {
        var data = Data(capacity: interleaved.count * 2)
        for sample in interleaved {
            let clamped = max(-1, min(1, sample))
            var s = Int16(clamped * 32767).littleEndian
            withUnsafeBytes(of: &s) { data.append(contentsOf: $0) }
        }
        return data
    }
}

extension Data {
    fileprivate mutating func appendLE<T: FixedWidthInteger>(_ value: T) {
        var le = value.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}

public enum ButtRCImporter {
    /// Reads the subset of BUTT's `.buttrc` INI that maps onto a server profile,
    /// encoder, stream info, and recording. Passwords are returned separately
    /// so the app can put them in the Keychain instead of the JSON config.
    public static func importConfig(_ text: String) -> (AppConfiguration, [String: String]) {
        let ini = INIFile.parse(text)
        var config = AppConfiguration()
        // An imported BUTT file describes a device setup; keep BUTT's input device.
        config.audio.mode = AudioSettings.legacyMode
        config.servers = []
        var passwords: [String: String] = [:]

        if let audio = ini["audio"] {
            if let rate = audio["samplerate"].flatMap(Double.init) { config.audio.sampleRate = rate; config.encoder.sampleRate = Int(rate) }
            if let br = audio["bitrate"].flatMap(Int.init) { config.encoder.bitrate = br }
            if let ch = audio["channel"].flatMap(Int.init) ?? audio["channels"].flatMap(Int.init) {
                config.audio.channels = ch
                config.encoder.channels = ch
            }
            if let codec = audio["codec"].flatMap(mapCodec) { config.encoder.codec = codec }
            if let dev = audio["dev_name"] ?? audio["device"] { config.audio.deviceID = dev }
        }
        if let main = ini["main"] {
            if let gain = main["gain"].flatMap(Double.init) { config.audio.inputGain = gain }
            if let charset = main["ic_charset"]?.uppercased(), charset.contains("8859") || charset.contains("LATIN") {
                config.metadata.template.encoding = .latin1
            }
            if let song = main["song_path"] ?? main["song"] , !song.isEmpty {
                config.metadata.watchFileEnabled = true
                config.metadata.watchFilePath = song
            }
        }
        if let record = ini["record"] {
            if let folder = record["folder"] ?? record["rec_folder"] { config.recording.directory = folder }
            if let name = record["filename"] { config.recording.filenamePattern = name }
            if let split = record["split_time"].flatMap(Double.init) { config.recording.splitSeconds = split }
            if record["start_rec"] == "1" { config.recording.autoStartOnConnect = true }
        }

        let serverIndexes = ini.keys.compactMap { key -> Int? in
            guard key.hasPrefix("server") else { return nil }
            return Int(key.dropFirst("server".count))
        }.sorted()
        for index in serverIndexes {
            guard let section = ini["server\(index)"] else { continue }
            let typeValue = section["type"] ?? "0"
            let kind: ServerKind = (typeValue == "1" || typeValue.lowercased() == "shoutcast") ? .shoutcastV1 : .icecast
            let id = UUID()
            let profile = ServerProfile(
                id: id,
                name: section["name"] ?? "BUTT server \(index)",
                kind: kind,
                host: section["address"] ?? section["host"] ?? "",
                port: Int(section["port"] ?? "") ?? 8000,
                mount: section["mount"] ?? section["mountpoint"] ?? "/stream",
                username: section["usr"] ?? section["user"] ?? "source",
                useTLS: (section["tls"] ?? "0") == "1",
                sourceMethod: .put
            )
            config.servers.append(profile)
            if let password = section["pwd"] ?? section["password"] {
                passwords[profile.secretAccount] = password
            }
            if config.streamInfo.name.isEmpty || index == 0 {
                // Stream name in BUTT is per server; keep the first as the station name if Icecast name isn't separate.
            }
        }
        if config.selectedServerID == nil {
            config.selectedServerID = config.servers.first?.id
        }
        if config.servers.isEmpty {
            config.servers = AppConfiguration().servers
            config.selectedServerID = config.servers.first?.id
        }
        return (config, passwords)
    }

    private static func mapCodec(_ value: String) -> StreamCodec? {
        switch value.lowercased() {
        case "mp3": return .mp3
        case "aac": return .aac
        case "aac+","he-aac","heaac": return .aacHE
        case "opus": return .opus
        case "ogg","vorbis": return .vorbis
        case "flac": return .flac
        default: return nil
        }
    }
}

struct INIFile {
    var sections: [String: [String: String]]
    var keys: Dictionary<String, [String: String]>.Keys { sections.keys }
    subscript(name: String) -> [String: String]? { sections[name] }

    static func parse(_ text: String) -> INIFile {
        var sections: [String: [String: String]] = [:]
        var current = "main"
        sections[current] = [:]
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        for raw in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                current = String(line.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces).lowercased()
                if sections[current] == nil { sections[current] = [:] }
                continue
            }
            guard let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            sections[current, default: [:]][key] = String(value)
        }
        return INIFile(sections: sections)
    }
}
