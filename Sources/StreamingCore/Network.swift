import Foundation
import Dispatch
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public struct StreamIOError: Error, Equatable, CustomStringConvertible {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

public struct StreamRejected: Error, CustomStringConvertible {
    public var status: HTTPStatus
    public init(status: HTTPStatus) { self.status = status }
    public var description: String {
        let body = status.body.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.isEmpty { return "HTTP \(status.code) \(status.reason)" }
        return "HTTP \(status.code) \(status.reason): \(body)"
    }

    /// Authentication and "no such mount" failures should not spin reconnect.
    public var retryable: Bool {
        switch status.code {
        case 401, 403, 404:
            return false
        default:
            return true
        }
    }
}

public protocol ByteTransport: AnyObject {
    func write(_ data: Data) throws
    func read(max: Int, timeout: TimeInterval) throws -> Data
    func close()
}

extension ByteTransport {
    public func readUntilHeaderEnd(timeout: TimeInterval, limit: Int = 65536) throws -> Data {
        let deadline = Date().addingTimeInterval(timeout)
        var data = Data()
        while data.count < limit {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            let chunk = try read(max: min(4096, limit - data.count), timeout: min(remaining, 2))
            if chunk.isEmpty { break }
            data.append(chunk)
            if data.containsHeaderEnd { break }
        }
        return data
    }
}

extension Data {
    var containsHeaderEnd: Bool {
        if range(of: Data([13, 10, 13, 10])) != nil { return true }
        if range(of: Data([10, 10])) != nil { return true }
        return false
    }
}

public protocol TransportDialer: AnyObject {
    func connect(host: String, port: Int, tls: Bool, timeout: TimeInterval) throws -> ByteTransport
}

public final class POSIXDialer: TransportDialer {
    public init() {}

    public func connect(host: String, port: Int, tls: Bool, timeout: TimeInterval) throws -> ByteTransport {
        if tls {
            #if canImport(Network)
            return try NWTransport.connect(host: host, port: port, tls: true, timeout: timeout)
            #else
            throw StreamIOError("TLS is available on Apple platforms via Network.framework. This host is plain TCP.")
            #endif
        }
        return try POSIXTransport.connect(host: host, port: port, timeout: timeout)
    }
}

public final class POSIXTransport: ByteTransport {
    private var fd: Int32
    private let lock = NSLock()

    init(fd: Int32) {
        self.fd = fd
    }

    public static func connect(host: String, port: Int, timeout: TimeInterval) throws -> POSIXTransport {
        var hints = addrinfo()
        hints.ai_socktype = streamSocketType()
        hints.ai_family = AF_UNSPEC
        var info: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(host, String(port), &hints, &info)
        if rc != 0 {
            let message = String(cString: gai_strerror(rc))
            throw StreamIOError("Could not resolve \(host): \(message)")
        }
        defer { if info != nil { freeaddrinfo(info) } }
        var last = "Could not connect to \(host):\(port)"
        var cursor = info
        while let ai = cursor {
            let fd = socket(ai.pointee.ai_family, streamSocketType(), ai.pointee.ai_protocol)
            if fd >= 0 {
                do {
                    try prepare(fd)
                    try connectNonBlocking(fd, address: ai, timeout: timeout)
                    return POSIXTransport(fd: fd)
                } catch {
                    last = error.localizedDescription
                    posixClose(fd)
                }
            }
            cursor = ai.pointee.ai_next
        }
        throw StreamIOError(last)
    }

    public func write(_ data: Data) throws {
        lock.lock()
        let fd = self.fd
        lock.unlock()
        if fd < 0 { throw StreamIOError("socket closed") }
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress, raw.count > 0 else { return }
            var sent = 0
            while sent < raw.count {
                let n = send(fd, base.advanced(by: sent), raw.count - sent, posixSendFlags)
                if n > 0 {
                    sent += n
                    continue
                }
                let err = currentErrno()
                if n < 0 && (err == EINTR || err == EAGAIN || err == EWOULDBLOCK) { continue }
                throw StreamIOError("Send failed (\(err)). The server may have closed the connection.")
            }
        }
    }

    public func read(max: Int, timeout: TimeInterval) throws -> Data {
        lock.lock()
        let fd = self.fd
        lock.unlock()
        if fd < 0 { throw StreamIOError("socket closed") }
        var pollItem = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let waited = poll(&pollItem, nfds_t(1), Int32(Swift.max(0, timeout) * 1000))
        if waited == 0 { return Data() }
        if waited < 0 {
            let err = currentErrno()
            if err == EINTR { return Data() }
            throw StreamIOError("Read failed (\(err))")
        }
        var buffer = [UInt8](repeating: 0, count: max)
        let n = recv(fd, &buffer, max, 0)
        if n > 0 { return Data(buffer.prefix(n)) }
        if n == 0 { return Data() }
        let err = currentErrno()
        if err == EAGAIN || err == EWOULDBLOCK || err == EINTR { return Data() }
        throw StreamIOError("Read failed (\(err))")
    }

    public func close() {
        lock.lock()
        let fd = self.fd
        self.fd = -1
        lock.unlock()
        if fd >= 0 { posixClose(fd) }
    }

    private static func prepare(_ fd: Int32) throws {
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE_OR_ZERO, &one, socklen_t(MemoryLayout<Int32>.size))
        #if !canImport(Darwin)
        _ = one
        #endif
    }

    private static func connectNonBlocking(_ fd: Int32, address: UnsafeMutablePointer<addrinfo>, timeout: TimeInterval) throws {
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let rc = systemConnect(fd, address.pointee.ai_addr, address.pointee.ai_addrlen)
        if rc != 0 {
            let err = currentErrno()
            if err != EINPROGRESS && err != EINTR {
                throw StreamIOError("Connect failed (\(err))")
            }
            var pollItem = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
            let waited = poll(&pollItem, nfds_t(1), Int32(Swift.max(1.0, timeout) * 1000))
            if waited == 0 { throw StreamIOError("Connection timed out") }
            if waited < 0 { throw StreamIOError("Connection poll failed") }
            var soerr: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &soerr, &len)
            if soerr != 0 { throw StreamIOError("Connect failed (\(soerr))") }
        }
        _ = fcntl(fd, F_SETFL, flags)
    }
}

#if canImport(Network)
import Network

final class NWTransport: ByteTransport {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "butter.tls")

    static func connect(host: String, port: Int, tls: Bool, timeout: TimeInterval) throws -> NWTransport {
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            throw StreamIOError("Invalid port \(port)")
        }
        let params: NWParameters = tls ? .tls : .tcp
        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
        let ready = DispatchSemaphore(value: 0)
        var failure: String?
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                ready.signal()
            case .failed(let error):
                failure = String(describing: error)
                ready.signal()
            case .cancelled:
                ready.signal()
            default:
                break
            }
        }
        connection.start(queue: DispatchQueue(label: "butter.tls.start"))
        if ready.wait(timeout: .now() + timeout) == .timedOut {
            connection.cancel()
            throw StreamIOError("TLS connection to \(host):\(port) timed out")
        }
        if let failure {
            connection.cancel()
            throw StreamIOError(failure)
        }
        return NWTransport(connection: connection)
    }

    init(connection: NWConnection) { self.connection = connection }

    func write(_ data: Data) throws {
        let done = DispatchSemaphore(value: 0)
        var failure: String?
        connection.send(content: data, completion: .contentProcessed { error in
            if let error { failure = String(describing: error) }
            done.signal()
        })
        done.wait()
        if let failure { throw StreamIOError(failure) }
    }

    func read(max: Int, timeout: TimeInterval) throws -> Data {
        let done = DispatchSemaphore(value: 0)
        var received = Data()
        var failure: String?
        connection.receive(minimumIncompleteLength: 1, maximumLength: max) { data, _, _, error in
            if let data { received = data }
            if let error { failure = String(describing: error) }
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut { return Data() }
        if let failure { throw StreamIOError(failure) }
        return received
    }

    func close() { connection.cancel() }
}
#endif

public final class LiveSourceConnection {
    private let transport: ByteTransport
    private let lock = NSLock()
    private var sent: Int64 = 0

    public init(transport: ByteTransport) {
        self.transport = transport
    }

    public var bytesSent: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return sent
    }

    public func sendAudio(_ data: Data) throws {
        if data.isEmpty { return }
        try transport.write(data)
        lock.lock()
        sent += Int64(data.count)
        lock.unlock()
    }

    public func close() { transport.close() }
}

public enum SourceSession {
    public static func openIcecast(_ request: IcecastSourceRequest, dialer: TransportDialer, timeout: TimeInterval = 10) throws -> (LiveSourceConnection, HTTPStatus) {
        let transport = try dialer.connect(host: request.host, port: request.port, tls: false, timeout: timeout)
        do {
            try transport.write(request.headerData())
            let raw = try transport.readUntilHeaderEnd(timeout: timeout)
            guard let status = HTTPResponseParser.parse(raw), !raw.isEmpty else {
                transport.close()
                throw StreamIOError("Server closed the connection without an HTTP status. Check the port, mount, and that a DJ harbor is listening.")
            }
            if !status.isSuccess {
                transport.close()
                throw StreamRejected(status: status)
            }
            return (LiveSourceConnection(transport: transport), status)
        } catch {
            transport.close()
            throw error
        }
    }

    public static func openShoutcast(_ request: ShoutcastSourceRequest, dialer: TransportDialer, timeout: TimeInterval = 10) throws -> LiveSourceConnection {
        let transport = try dialer.connect(host: request.host, port: request.port, tls: false, timeout: timeout)
        do {
            if request.version == .shoutcastV1 {
                try transport.write(request.v1PasswordLine())
                let raw = try readShoutcastGreeting(transport, timeout: timeout)
                if !HTTPResponseParser.shoutcastV1Accepted(raw) {
                    transport.close()
                    let text = String(data: raw, encoding: .utf8) ?? "no greeting"
                    throw StreamIOError("Shoutcast rejected the password (\(text.trimmingCharacters(in: .whitespacesAndNewlines))).")
                }
                try transport.write(request.v1Headers())
            } else {
                try transport.write(request.v2Header())
                let raw = try transport.readUntilHeaderEnd(timeout: timeout)
                guard let status = HTTPResponseParser.parse(raw), status.isSuccess else {
                    transport.close()
                    throw StreamIOError("Shoutcast 2 did not accept the stream (\(raw.count) bytes).")
                }
            }
            return LiveSourceConnection(transport: transport)
        } catch {
            transport.close()
            throw error
        }
    }

    private static func readShoutcastGreeting(_ transport: ByteTransport, timeout: TimeInterval) throws -> Data {
        let deadline = Date().addingTimeInterval(timeout)
        var data = Data()
        while data.count < 4096 {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }
            let chunk = try transport.read(max: 512, timeout: min(remaining, 1))
            if chunk.isEmpty { break }
            data.append(chunk)
            if data.containsHeaderEnd { break }
            if let text = String(data: data, encoding: .isoLatin1), text.uppercased().contains("OK2") { break }
            let lower = String(data: data, encoding: .isoLatin1)?.lowercased() ?? ""
            if lower.contains("invalid") || lower.contains("error") { break }
        }
        return data
    }
}

public enum MetadataPush {
    public static func send(delivery: MetadataDelivery, song: String, dialer: TransportDialer, timeout: TimeInterval = 8) -> Result<HTTPStatus, Error> {
        let useTLS: Bool
        let host: String
        let port: Int
        switch delivery {
        case .icecast(let h, let p, _, _, _, let tls):
            useTLS = tls
            host = h
            port = p
        case .shoutcastV1(let h, let p, _, _):
            useTLS = false
            host = h
            port = p
        case .shoutcastV2(let h, let p, _, _, _):
            useTLS = false
            host = h
            port = p
        }
        let request = MetadataWire.request(delivery: delivery, song: song)
        do {
            let transport = try dialer.connect(host: host, port: port, tls: useTLS, timeout: timeout)
            defer { transport.close() }
            try transport.write(request)
            let raw = try transport.readUntilHeaderEnd(timeout: timeout)
            // Shoutcast sometimes replies with a tiny body and no status line.
            if let status = HTTPResponseParser.parse(raw) {
                return .success(status)
            }
            let text = String(data: raw, encoding: .utf8) ?? ""
            if text.isEmpty {
                return .failure(StreamIOError("Metadata request got no response from \(host):\(port)."))
            }
            return .success(HTTPStatus(code: 200, reason: "unparsed", headers: [:], body: text, raw: raw))
        } catch {
            return .failure(error)
        }
    }
}

public final class MetadataHTTPServer {
    public struct RequestLog: Equatable, Sendable {
        public var message: String
    }

    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var thread: Thread?
    private var current = SongMetadata()
    private var token: String
    public var onMetadata: ((SongMetadata) -> Void)?
    public private(set) var boundPort: UInt16 = 0

    public init(token: String = "") {
        self.token = token
    }

    public func updateToken(_ token: String) {
        lock.lock()
        self.token = token
        lock.unlock()
    }

    public func nowPlaying() -> SongMetadata {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    public func start(host: String = "127.0.0.1", port: UInt16) throws {
        stop()
        let fd = socket(AF_INET, streamSocketType(), 0)
        if fd < 0 { throw StreamIOError("Could not open the metadata API socket") }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        if host == "0.0.0.0" {
            address.sin_addr.s_addr = in_addr_t(0)
        } else {
            address.sin_addr.s_addr = inet_addr(host)
        }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sock in
                bind(fd, sock, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if bound != 0 {
            posixClose(fd)
            throw StreamIOError("Could not bind the metadata API to \(host):\(port) (errno \(currentErrno()))")
        }
        if listen(fd, 16) != 0 {
            posixClose(fd)
            throw StreamIOError("Could not listen on the metadata API")
        }
        var got = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &got) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sock in
                getsockname(fd, sock, &len)
            }
        }
        listenFD = fd
        boundPort = UInt16(bigEndian: got.sin_port)
        let thread = Thread { [weak self] in
            self?.acceptLoop()
        }
        thread.name = "butter.metadata-api"
        self.thread = thread
        thread.start()
    }

    public func stop() {
        let fd = listenFD
        listenFD = -1
        if fd >= 0 { posixClose(fd) }
        thread = nil
    }

    private func acceptLoop() {
        while true {
            let fd = listenFD
            if fd < 0 { return }
            var storage = sockaddr_in()
            var len = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &storage) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sock in
                    accept(fd, sock, &len)
                }
            }
            if client < 0 {
                if listenFD < 0 { return }
                let err = currentErrno()
                if err == EINTR { continue }
                return
            }
            var timeout = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
            handle(client: client)
            posixClose(client)
        }
    }

    private func handle(client: Int32) {
        var request = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let deadline = Date().addingTimeInterval(3)
        while !request.containsHeaderEnd && request.count < 65536 && deadline.timeIntervalSinceNow > 0 {
            let n = recv(client, &buffer, buffer.count, 0)
            if n <= 0 { break }
            request.append(buffer, count: n)
        }
        guard let headRange = headerRange(request) else {
            writeHTTP(client, status: 400, body: Data("{\"error\":\"bad request\"}".utf8), type: "application/json")
            return
        }
        let head = request.subdata(in: 0..<headRange.lowerBound)
        var body = request.subdata(in: headRange.upperBound..<request.count)
        let headText = String(data: head, encoding: .isoLatin1) ?? ""
        let lines = headText.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let first = lines.first else { return }
        let pieces = first.split(separator: " ")
        guard pieces.count >= 2 else { return }
        let method = String(pieces[0])
        let target = String(pieces[1])
        let contentLength = headerValue(lines, "content-length").flatMap(Int.init) ?? 0
        while body.count < contentLength && body.count < 65536 && deadline.timeIntervalSinceNow > 0 {
            let n = recv(client, &buffer, buffer.count, 0)
            if n <= 0 { break }
            body.append(buffer, count: n)
        }
        if !authorized(lines, target: target) {
            writeHTTP(client, status: 401, body: Data("{\"error\":\"unauthorized\"}".utf8), type: "application/json")
            return
        }
        let path = target.split(separator: "?", maxSplits: 1).first.map(String.init) ?? target
        let query = target.split(separator: "?", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        if method == "GET" && (path == "/nowplaying" || path == "/health") {
            if path == "/health" {
                writeHTTP(client, status: 200, body: Data("{\"ok\":true}".utf8), type: "application/json")
                return
            }
            let song = nowPlaying()
            let data = (try? JSONEncoder().encode(song)) ?? Data("{}".utf8)
            writeHTTP(client, status: 200, body: data, type: "application/json")
            return
        }
        if (method == "POST" || method == "GET") && path == "/metadata" {
            let song = decodeSong(body: body, contentType: headerValue(lines, "content-type") ?? "", query: query)
            lock.lock()
            current = song
            lock.unlock()
            onMetadata?(song)
            let data = (try? JSONEncoder().encode(song)) ?? Data("{}".utf8)
            writeHTTP(client, status: 200, body: data, type: "application/json")
            return
        }
        writeHTTP(client, status: 404, body: Data("{\"error\":\"not found\"}".utf8), type: "application/json")
    }

    private func authorized(_ lines: [String], target: String) -> Bool {
        lock.lock()
        let token = self.token
        lock.unlock()
        if token.isEmpty { return true }
        if let header = headerValue(lines, "authorization"), header == "Bearer \(token)" { return true }
        if headerValue(lines, "x-api-token") == token { return true }
        let query = target.split(separator: "?", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        for pair in query.split(separator: "&") {
            let bits = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if bits.count == 2, bits[0] == "token", bits[1].removingPercentEncoding == token { return true }
        }
        return false
    }

    private func decodeSong(body: Data, contentType: String, query: String) -> SongMetadata {
        if contentType.contains("json"), let song = try? JSONDecoder().decode(SongMetadata.self, from: body) {
            return song
        }
        if let text = String(data: body, encoding: .utf8), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !contentType.contains("json") {
            return SongMetadata.parse(line: text)
        }
        var artist = ""
        var title = ""
        var song = ""
        for pair in query.split(separator: "&") {
            let bits = pair.split(separator: "=", maxSplits: 1).map(String.init)
            guard bits.count == 2 else { continue }
            let value = bits[1].removingPercentEncoding ?? bits[1]
            switch bits[0] {
            case "artist": artist = value
            case "title": title = value
            case "song": song = value
            default: break
            }
        }
        if artist.isEmpty && title.isEmpty && !song.isEmpty { return SongMetadata.parse(line: song) }
        if !artist.isEmpty || !title.isEmpty { return SongMetadata(artist: artist, title: title) }
        if let text = String(data: body, encoding: .utf8) { return SongMetadata.parse(line: text) }
        return SongMetadata()
    }

    private func headerValue(_ lines: [String], _ name: String) -> String? {
        let prefix = name.lowercased() + ":"
        for line in lines {
            if line.lowercased().hasPrefix(prefix) {
                return line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private func headerRange(_ data: Data) -> Range<Data.Index>? {
        if let r = data.range(of: Data([13, 10, 13, 10])) { return r }
        if let r = data.range(of: Data([10, 10])) { return r }
        return nil
    }

    private func writeHTTP(_ fd: Int32, status: Int, body: Data, type: String) {
        let reason = status == 200 ? "OK" : (status == 401 ? "Unauthorized" : (status == 404 ? "Not Found" : "Error"))
        let head = "HTTP/1.0 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nAccess-Control-Allow-Origin: *\r\n\r\n"
        var packet = Data(head.utf8)
        packet.append(body)
        packet.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var sent = 0
            while sent < raw.count {
                let n = send(fd, base.advanced(by: sent), raw.count - sent, posixSendFlags)
                if n <= 0 { break }
                sent += n
            }
        }
    }
}

enum POSIXBits {
    static func nothing() {}
}

func currentErrno() -> Int32 {
    #if canImport(Darwin)
    return Darwin.errno
    #else
    return errno
    #endif
}

func streamSocketType() -> Int32 {
    #if os(Linux)
    return Int32(SOCK_STREAM.rawValue)
    #else
    return SOCK_STREAM
    #endif
}

func systemConnect(_ fd: Int32, _ addr: UnsafePointer<sockaddr>?, _ len: socklen_t) -> Int32 {
    #if canImport(Darwin)
    return Darwin.connect(fd, addr, len)
    #elseif canImport(Glibc)
    return Glibc.connect(fd, addr, len)
    #else
    return Musl.connect(fd, addr, len)
    #endif
}

func posixClose(_ fd: Int32) {
    #if canImport(Darwin)
    _ = Darwin.close(fd)
    #else
    _ = Glibc.close(fd)
    #endif
}

var posixSendFlags: Int32 {
    #if canImport(Darwin)
    return 0
    #else
    return Int32(MSG_NOSIGNAL)
    #endif
}

/// Darwin has `SO_NOSIGPIPE`. Linux uses `MSG_NOSIGNAL` on send instead, so this is 0 there
/// and the setsockopt is skipped by passing a harmless option only on Darwin.
var SO_NOSIGPIPE_OR_ZERO: Int32 {
    #if canImport(Darwin)
    return SO_NOSIGPIPE
    #else
    return SO_KEEPALIVE
    #endif
}
