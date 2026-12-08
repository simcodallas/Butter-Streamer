import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One station on the owner's AzuraCast (Rocket Radio platform).
/// Live DJs connect to Liquidsoap harbor: plain Icecast source protocol, mount `/`, no TLS.
public struct RocketRadioStation: Equatable, Sendable, Identifiable {
    public var id: String { shortName }
    public var displayName: String
    public var shortName: String
    public var host: String
    public var djPort: Int
    public var username: String

    public var listenMP3URL: String { "https://\(host)/listen/\(shortName)/radio.mp3" }
    public var listenAACURL: String { "https://\(host)/listen/\(shortName)/radio.aac" }
    public var publicPageURL: String { "https://\(host)/public/\(shortName)" }
    public var nowPlayingURL: String { "https://\(host)/api/nowplaying/\(shortName)" }

    public static let hostName = "radio.myrocketradio.com"
    /// Documented origin address. Connect by hostname so DNS and the HTTP Host header stay correct.
    public static let documentedIP = "192.3.55.76"

    public static let rocketRadio = RocketRadioStation(
        displayName: "Rocket Radio",
        shortName: "rocket_radio",
        host: hostName,
        djPort: 8005,
        username: "studio"
    )
    public static let rocketRadioLatino = RocketRadioStation(
        displayName: "Rocket Radio Latino",
        shortName: "rocket_radio_latino",
        host: hostName,
        djPort: 8015,
        username: "studio"
    )
    public static let elRanchoDeDallas = RocketRadioStation(
        displayName: "El Rancho de Dallas",
        shortName: "dfw_radio",
        host: hostName,
        djPort: 8025,
        username: "studio"
    )

    public static let all: [RocketRadioStation] = [
        .rocketRadio, .rocketRadioLatino, .elRanchoDeDallas,
    ]

    /// Stable ids so Keychain accounts survive relaunch.
    public var profileID: UUID {
        switch shortName {
        case "rocket_radio":
            return UUID(uuidString: "11111111-1111-4111-8111-111111111001")!
        case "rocket_radio_latino":
            return UUID(uuidString: "11111111-1111-4111-8111-111111111002")!
        case "dfw_radio":
            return UUID(uuidString: "11111111-1111-4111-8111-111111111003")!
        default:
            return UUID(uuidString: "11111111-1111-4111-8111-1111111110FF")!
        }
    }
}

public struct AzuraCastListeners: Equatable, Sendable, Codable {
    public var total: Int
    public var unique: Int
    public var current: Int

    public init(total: Int = 0, unique: Int = 0, current: Int = 0) {
        self.total = total
        self.unique = unique
        self.current = current
    }
}

public struct AzuraCastSong: Equatable, Sendable {
    public var text: String
    public var artist: String
    public var title: String
    public var album: String
    public var art: String?

    public init(text: String = "", artist: String = "", title: String = "", album: String = "", art: String? = nil) {
        self.text = text
        self.artist = artist
        self.title = title
        self.album = album
        self.art = art
    }
}

public struct AzuraCastLive: Equatable, Sendable {
    public var isLive: Bool
    public var streamerName: String
    public var broadcastStart: Double?

    public init(isLive: Bool = false, streamerName: String = "", broadcastStart: Double? = nil) {
        self.isLive = isLive
        self.streamerName = streamerName
        self.broadcastStart = broadcastStart
    }
}

public struct AzuraCastMount: Equatable, Sendable {
    public var name: String
    public var url: String
    public var path: String
    public var bitrate: Int
    public var format: String
    public var listeners: AzuraCastListeners
    public var isDefault: Bool
}

public struct AzuraCastNowPlaying: Equatable, Sendable {
    public var stationName: String
    public var shortCode: String
    public var description: String
    public var isOnline: Bool
    public var listenURL: String
    public var publicPlayerURL: String
    public var listeners: AzuraCastListeners
    public var live: AzuraCastLive
    public var nowPlaying: AzuraCastSong
    public var mounts: [AzuraCastMount]
}

public enum AzuraCastParser {
    public static func parse(_ data: Data) throws -> AzuraCastNowPlaying {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ParserError.notAnObject
        }
        let station = root["station"] as? [String: Any] ?? [:]
        let listeners = parseListeners(root["listeners"])
        let liveDict = root["live"] as? [String: Any] ?? [:]
        let now = root["now_playing"] as? [String: Any] ?? [:]
        let song = now["song"] as? [String: Any] ?? [:]
        let mounts = (station["mounts"] as? [[String: Any]] ?? []).map(parseMount)
        return AzuraCastNowPlaying(
            stationName: string(station["name"]),
            shortCode: string(station["shortcode"]),
            description: string(station["description"]),
            isOnline: bool(root["is_online"]),
            listenURL: string(station["listen_url"]),
            publicPlayerURL: string(station["public_player_url"]),
            listeners: listeners,
            live: AzuraCastLive(
                isLive: bool(liveDict["is_live"]),
                streamerName: string(liveDict["streamer_name"]),
                broadcastStart: number(liveDict["broadcast_start"])
            ),
            nowPlaying: AzuraCastSong(
                text: string(song["text"]),
                artist: string(song["artist"]),
                title: string(song["title"]),
                album: string(song["album"]),
                art: optionalString(song["art"])
            ),
            mounts: mounts
        )
    }

    public enum ParserError: Error { case notAnObject }

    private static func parseListeners(_ value: Any?) -> AzuraCastListeners {
        let dict = value as? [String: Any] ?? [:]
        return AzuraCastListeners(
            total: int(dict["total"]),
            unique: int(dict["unique"]),
            current: int(dict["current"])
        )
    }

    private static func parseMount(_ dict: [String: Any]) -> AzuraCastMount {
        AzuraCastMount(
            name: string(dict["name"]),
            url: string(dict["url"]),
            path: string(dict["path"]),
            bitrate: int(dict["bitrate"]),
            format: string(dict["format"]),
            listeners: parseListeners(dict["listeners"]),
            isDefault: bool(dict["is_default"])
        )
    }

    private static func string(_ value: Any?) -> String {
        if let s = value as? String { return s }
        if value is NSNull || value == nil { return "" }
        return String(describing: value!)
    }

    private static func optionalString(_ value: Any?) -> String? {
        guard let s = value as? String, !s.isEmpty else { return nil }
        return s
    }

    private static func bool(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.intValue != 0 }
        return false
    }

    private static func int(_ value: Any?) -> Int {
        if let n = value as? Int { return n }
        if let n = value as? Double { return Int(n) }
        if let n = value as? NSNumber { return n.intValue }
        return 0
    }

    private static func number(_ value: Any?) -> Double? {
        if value is NSNull || value == nil { return nil }
        if let n = value as? Double { return n }
        if let n = value as? Int { return Double(n) }
        if let n = value as? NSNumber { return n.doubleValue }
        return nil
    }
}

public enum AzuraCastClient {
    public static func fetch(url: URL, timeout: TimeInterval = 12) throws -> AzuraCastNowPlaying {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.setValue("ButterStreamer/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let semaphore = DispatchSemaphore(value: 0)
        var payload: Data?
        var failure: Error?
        let task = URLSession.shared.dataTask(with: request) { data, _, error in
            payload = data
            failure = error
            semaphore.signal()
        }
        task.resume()
        let wait = semaphore.wait(timeout: .now() + timeout + 2)
        if wait == .timedOut {
            task.cancel()
            throw URLError(.timedOut)
        }
        if let failure { throw failure }
        guard let payload else { throw URLError(.badServerResponse) }
        return try AzuraCastParser.parse(payload)
    }
}
