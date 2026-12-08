import Foundation

public enum ServerKind: String, Codable, Sendable, CaseIterable {
    case icecast
    case shoutcastV1
    case shoutcastV2
    case azuraCast
}

public enum SourceMethod: String, Codable, Sendable {
    /// `PUT /mount HTTP/1.0` — Icecast 2 and Liquidsoap harbor.
    case put
    /// `SOURCE /mount ICE/1.0` — legacy Icecast / harbor.
    case source
}

public enum StreamCodec: String, Codable, Sendable, CaseIterable {
    case mp3
    case aac
    case aacHE
    case opus
    case vorbis
    case flac

    public var contentType: String {
        switch self {
        case .mp3: return "audio/mpeg"
        case .aac, .aacHE: return "audio/aac"
        case .opus, .vorbis: return "audio/ogg"
        case .flac: return "audio/flac"
        }
    }

    public var fileExtension: String {
        switch self {
        case .mp3: return "mp3"
        case .aac, .aacHE: return "aac"
        case .opus: return "opus"
        case .vorbis: return "ogg"
        case .flac: return "flac"
        }
    }
}

public struct StreamInfo: Equatable, Sendable, Codable {
    public var name: String
    public var description: String
    public var genre: String
    public var url: String
    public var isPublic: Bool

    public init(name: String = "", description: String = "", genre: String = "", url: String = "", isPublic: Bool = false) {
        self.name = name
        self.description = description
        self.genre = genre
        self.url = url
        self.isPublic = isPublic
    }
}

public struct SourceCredentials: Equatable, Sendable {
    public var username: String
    public var password: String

    public init(username: String, password: String) {
        self.username = username
        self.password = password
    }

    /// Build the credentials that actually go on the wire.
    ///
    /// AzuraCast DJs normally use their own username and password (`studio` /
    /// secret). Some clients only have a password box; those users type
    /// `studio:secret` or `studio,secret` and put `source` (or nothing) in the
    /// username. Liquidsoap harbor splits Basic auth on every colon and keeps
    /// only the first two fields, so `source:studio:secret` arrives as
    /// user `source`, password `studio` and the real secret is discarded.
    /// Splitting here, before Base64, sends a single colon.
    public static func resolve(username: String, password: String) -> SourceCredentials {
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let generic = user.isEmpty || user.lowercased() == "source"
        if generic, let split = splitCombined(password) {
            return SourceCredentials(username: split.0, password: split.1)
        }
        return SourceCredentials(username: user.isEmpty ? "source" : user, password: password)
    }

    /// Harbor will truncate a password that itself contains `:`.
    public static func harborColonWarning(username: String, password: String) -> String? {
        let resolved = resolve(username: username, password: password)
        guard resolved.password.contains(":") else { return nil }
        return "Password contains ':'. Liquidsoap harbor keeps only the text before the next colon in Basic auth, so this password may be truncated. Prefer a password without colons, or enter user,password (comma) with username source."
    }

    private static func splitCombined(_ password: String) -> (String, String)? {
        for separator in [":", ","] {
            guard let range = password.range(of: separator) else { continue }
            let left = String(password[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(password[range.upperBound...])
            if !left.isEmpty && !right.isEmpty {
                return (left, right)
            }
        }
        return nil
    }
}

public enum MetadataCharacterEncoding: String, Codable, Sendable {
    case utf8
    case latin1
}

public enum HTTPCodec {
    public static func basicAuthorization(username: String, password: String) -> String {
        let token = Data("\(username):\(password)".utf8).base64EncodedString()
        return "Basic \(token)"
    }

    public static func percentEncode(_ string: String, encoding: MetadataCharacterEncoding) -> String {
        let bytes = encodedBytes(string, encoding: encoding)
        var out = ""
        out.reserveCapacity(bytes.count * 3)
        for byte in bytes {
            if isUnreserved(byte) {
                out.append(Character(UnicodeScalar(byte)))
            } else {
                out.append(String(format: "%%%02X", byte))
            }
        }
        return out
    }

    public static func encodedBytes(_ string: String, encoding: MetadataCharacterEncoding) -> [UInt8] {
        switch encoding {
        case .utf8:
            return Array(string.utf8)
        case .latin1:
            var bytes: [UInt8] = []
            bytes.reserveCapacity(string.unicodeScalars.count)
            for scalar in string.unicodeScalars {
                if scalar.value <= 0xFF {
                    bytes.append(UInt8(scalar.value))
                } else {
                    bytes.append(UInt8(ascii: "?"))
                }
            }
            return bytes
        }
    }

    private static func isUnreserved(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x41...0x5A, 0x61...0x7A, 0x30...0x39:
            return true
        case UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~"):
            return true
        default:
            return false
        }
    }
}

public struct HTTPStatus: Equatable, Sendable {
    public var code: Int
    public var reason: String
    public var headers: [String: String]
    public var body: String
    public var raw: Data

    public var isSuccess: Bool { (200..<300).contains(code) }

    public init(code: Int, reason: String, headers: [String: String], body: String, raw: Data) {
        self.code = code
        self.reason = reason
        self.headers = headers
        self.body = body
        self.raw = raw
    }
}

public enum HTTPResponseParser {
    /// Accepts `HTTP/1.0 200 OK`, `HTTP/1.1 401 ...`, and `ICY 200 OK`.
    public static func parse(_ data: Data) -> HTTPStatus? {
        let text = String(latin1: data)
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        let parts = normalized.components(separatedBy: "\n\n")
        let head = parts.first ?? normalized
        let body = parts.count > 1 ? parts.dropFirst().joined(separator: "\n\n") : ""
        let lines = head.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let statusLine = lines.first else { return nil }
        guard let code = statusCode(from: statusLine) else { return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { headers[name] = value }
        }
        let reason = statusLine.split(separator: " ", maxSplits: 2).dropFirst(1).last.map(String.init) ?? ""
        return HTTPStatus(code: code, reason: reason, headers: headers, body: body, raw: data)
    }

    public static func statusCode(from statusLine: String) -> Int? {
        let line = statusLine.trimmingCharacters(in: .whitespacesAndNewlines)
        let pieces = line.split(separator: " ")
        if pieces.count >= 2, pieces[0].hasPrefix("HTTP/"), let code = Int(pieces[1]) {
            return code
        }
        if pieces.count >= 2, pieces[0] == "ICY", let code = Int(pieces[1]) {
            return code
        }
        return nil
    }

    /// Shoutcast v1 replies `OK2` before the icy header block. Anything else is a refusal.
    public static func shoutcastV1Accepted(_ data: Data) -> Bool {
        let text = String(latin1: data)
        return text.uppercased().contains("OK2")
    }
}

public struct IcecastSourceRequest: Equatable, Sendable {
    public var method: SourceMethod
    public var host: String
    public var port: Int
    public var mount: String
    public var credentials: SourceCredentials
    public var contentType: String
    public var info: StreamInfo
    public var sampleRate: Int
    public var bitrate: Int
    public var channels: Int
    public var userAgent: String
    /// When set, MP3 in-band ICY metadata is inserted every N bytes and this header is sent.
    public var icyMetadataInterval: Int?

    public init(
        method: SourceMethod,
        host: String,
        port: Int,
        mount: String,
        credentials: SourceCredentials,
        contentType: String,
        info: StreamInfo,
        sampleRate: Int,
        bitrate: Int,
        channels: Int,
        userAgent: String = "ButterStreamer/1.0",
        icyMetadataInterval: Int? = nil
    ) {
        self.method = method
        self.host = host
        self.port = port
        self.mount = mount
        self.credentials = credentials
        self.contentType = contentType
        self.info = info
        self.sampleRate = sampleRate
        self.bitrate = bitrate
        self.channels = channels
        self.userAgent = userAgent
        self.icyMetadataInterval = icyMetadataInterval
    }

    public var normalizedMount: String {
        let trimmed = mount.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "/" }
        return trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
    }

    /// Bytes written once, before audio. Verified against Icecast 2.4 and Liquidsoap 2.2 harbor.
    public func headerData() -> Data {
        let mount = normalizedMount
        let requestLine: String
        switch method {
        case .source:
            requestLine = "SOURCE \(mount) ICE/1.0\r\n"
        case .put:
            requestLine = "PUT \(mount) HTTP/1.0\r\n"
        }
        var lines: [String] = [requestLine]
        lines.append("Host: \(host):\(port)\r\n")
        lines.append("Authorization: \(HTTPCodec.basicAuthorization(username: credentials.username, password: credentials.password))\r\n")
        lines.append("User-Agent: \(userAgent)\r\n")
        lines.append("Content-Type: \(contentType)\r\n")
        lines.append("ice-name: \(sanitized(info.name))\r\n")
        lines.append("ice-description: \(sanitized(info.description))\r\n")
        lines.append("ice-genre: \(sanitized(info.genre))\r\n")
        lines.append("ice-url: \(sanitized(info.url))\r\n")
        lines.append("ice-public: \(info.isPublic ? "1" : "0")\r\n")
        lines.append("ice-bitrate: \(bitrate)\r\n")
        lines.append("ice-audio-info: ice-samplerate=\(sampleRate);ice-bitrate=\(bitrate);ice-channels=\(channels)\r\n")
        if let interval = icyMetadataInterval, interval > 0 {
            lines.append("icy-metaint: \(interval)\r\n")
        }
        lines.append("\r\n")
        return Data(lines.joined().utf8)
    }

    private func sanitized(_ value: String) -> String {
        value.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }
}

public struct ShoutcastSourceRequest: Equatable, Sendable {
    public var version: ServerKind
    public var host: String
    public var port: Int
    public var password: String
    public var streamID: Int
    public var contentType: String
    public var info: StreamInfo
    public var bitrate: Int
    public var userAgent: String

    public init(
        version: ServerKind,
        host: String,
        port: Int,
        password: String,
        streamID: Int = 1,
        contentType: String,
        info: StreamInfo,
        bitrate: Int,
        userAgent: String = "ButterStreamer/1.0"
    ) {
        self.version = version
        self.host = host
        self.port = port
        self.password = password
        self.streamID = streamID
        self.contentType = contentType
        self.info = info
        self.bitrate = bitrate
        self.userAgent = userAgent
    }

    /// Shoutcast 1: the password line sent before reading `OK2`.
    public func v1PasswordLine() -> Data {
        Data("\(password)\r\n".utf8)
    }

    /// Shoutcast 1 icy headers sent after `OK2`.
    public func v1Headers() -> Data {
        let pub = info.isPublic ? "1" : "0"
        let text = [
            "icy-name:\(oneLine(info.name))\r\n",
            "icy-genre:\(oneLine(info.genre))\r\n",
            "icy-url:\(oneLine(info.url))\r\n",
            "icy-pub:\(pub)\r\n",
            "icy-br:\(bitrate)\r\n",
            "content-type:\(contentType)\r\n",
            "\r\n",
        ].joined()
        return Data(text.utf8)
    }

    /// Shoutcast 2 source handshake. `icy-sid` carries the stream id.
    public func v2Header() -> Data {
        let pub = info.isPublic ? "1" : "0"
        let auth = HTTPCodec.basicAuthorization(username: "source", password: password)
        let text = [
            "PUT / HTTP/1.0\r\n",
            "Host: \(host):\(port)\r\n",
            "Authorization: \(auth)\r\n",
            "User-Agent: \(userAgent)\r\n",
            "Content-Type: \(contentType)\r\n",
            "icy-name:\(oneLine(info.name))\r\n",
            "icy-genre:\(oneLine(info.genre))\r\n",
            "icy-url:\(oneLine(info.url))\r\n",
            "icy-pub:\(pub)\r\n",
            "icy-br:\(bitrate)\r\n",
            "ice-name:\(oneLine(info.name))\r\n",
            "ice-description:\(oneLine(info.description))\r\n",
            "ice-bitrate:\(bitrate)\r\n",
            "icy-sid:\(streamID)\r\n",
            "\r\n",
        ].joined()
        return Data(text.utf8)
    }

    private func oneLine(_ value: String) -> String {
        value.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }
}

public enum MetadataDelivery: Equatable, Sendable {
    /// Icecast admin, or Liquidsoap harbor on the DJ port (AzuraCast live).
    case icecast(host: String, port: Int, mount: String, credentials: SourceCredentials, encoding: MetadataCharacterEncoding, useTLS: Bool)
    case shoutcastV1(host: String, port: Int, password: String, encoding: MetadataCharacterEncoding)
    case shoutcastV2(host: String, port: Int, password: String, streamID: Int, encoding: MetadataCharacterEncoding)
}

public enum MetadataWire {
    public static func request(delivery: MetadataDelivery, song: String, userAgent: String = "ButterStreamer/1.0") -> Data {
        switch delivery {
        case .icecast(let host, let port, let mount, let credentials, let encoding, _):
            let mountValue = HTTPCodec.percentEncode(normalizedMount(mount), encoding: .utf8)
            let songValue = HTTPCodec.percentEncode(song, encoding: encoding)
            let charset = encoding == .utf8 ? "UTF-8" : "ISO-8859-1"
            let path = "/admin/metadata?mode=updinfo&mount=\(mountValue)&song=\(songValue)&charset=\(charset)"
            return httpGet(host: host, port: port, path: path, credentials: credentials, userAgent: userAgent)
        case .shoutcastV1(let host, let port, let password, let encoding):
            let pass = HTTPCodec.percentEncode(password, encoding: .utf8)
            let songValue = HTTPCodec.percentEncode(song, encoding: encoding)
            let path = "/admin.cgi?mode=updinfo&pass=\(pass)&song=\(songValue)"
            return httpGet(host: host, port: port, path: path, credentials: nil, userAgent: userAgent)
        case .shoutcastV2(let host, let port, let password, let sid, let encoding):
            let pass = HTTPCodec.percentEncode(password, encoding: .utf8)
            let songValue = HTTPCodec.percentEncode(song, encoding: encoding)
            let path = "/admin.cgi?mode=updinfo&pass=\(pass)&sid=\(sid)&song=\(songValue)"
            let credentials = SourceCredentials(username: "admin", password: password)
            return httpGet(host: host, port: port, path: path, credentials: credentials, userAgent: userAgent)
        }
    }

    public static func normalizedMount(_ mount: String) -> String {
        let trimmed = mount.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "/" }
        return trimmed.hasPrefix("/") ? trimmed : "/" + trimmed
    }

    private static func httpGet(host: String, port: Int, path: String, credentials: SourceCredentials?, userAgent: String) -> Data {
        var lines = [
            "GET \(path) HTTP/1.0\r\n",
            "Host: \(host):\(port)\r\n",
            "User-Agent: \(userAgent)\r\n",
        ]
        if let credentials {
            lines.append("Authorization: \(HTTPCodec.basicAuthorization(username: credentials.username, password: credentials.password))\r\n")
        }
        lines.append("Connection: close\r\n")
        lines.append("\r\n")
        return Data(lines.joined().utf8)
    }
}

public struct IcecastStats: Equatable, Sendable {
    public var listeners: Int?
    public var title: String?
    public var bitrate: Int?
    public var serverID: String?

    public init(listeners: Int?, title: String?, bitrate: Int?, serverID: String?) {
        self.listeners = listeners
        self.title = title
        self.bitrate = bitrate
        self.serverID = serverID
    }
}

public enum IcecastStatusJSON {
    /// Parses Icecast `status-json.xsl`. `source` may be one object or an array.
    public static func parse(_ data: Data) -> IcecastStats {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stats = root["icestats"] as? [String: Any] else {
            return IcecastStats(listeners: nil, title: nil, bitrate: nil, serverID: nil)
        }
        let serverID = stats["server_id"] as? String
        let sources = sourceObjects(stats["source"])
        let match = sources.first
        let listeners = match?["listeners"] as? Int
        let title = (match?["title"] as? String) ?? (match?["yp_currently_playing"] as? String)
        let bitrate = match?["bitrate"] as? Int
        return IcecastStats(listeners: listeners, title: title, bitrate: bitrate, serverID: serverID)
    }

    private static func sourceObjects(_ value: Any?) -> [[String: Any]] {
        if let one = value as? [String: Any] { return [one] }
        if let many = value as? [[String: Any]] { return many }
        return []
    }
}

extension String {
    /// Decodes bytes as ISO-8859-1. Every byte maps to the code point of the same value, so this
    /// never fails. swift-corelibs-foundation 6.0 returns nil from
    /// `String(data:encoding: .isoLatin1)`, so the wire parsers use this on every platform.
    public init(latin1 data: Data) {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: data.map { Unicode.Scalar($0) })
        self.init(scalars)
    }
}
