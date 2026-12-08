import XCTest
@testable import StreamingCore

/// Talks to a local Icecast and a Liquidsoap harbor when they are already listening.
/// `scripts/integration-test.sh` starts both. The suite skips these tests otherwise.
final class IntegrationTests: XCTestCase {
    func testIcecastPutSourceAndMetadata() throws {
        try requirePort(8000, "Icecast")
        let dialer = POSIXDialer()
        for method in [SourceMethod.put, SourceMethod.source] {
            let request = IcecastSourceRequest(
                method: method,
                host: "127.0.0.1",
                port: 8000,
                mount: "/butter-\(method.rawValue)",
                credentials: SourceCredentials(username: "source", password: "butter"),
                contentType: "audio/mpeg",
                info: StreamInfo(name: "Butter", description: "test", genre: "Test", url: "http://localhost", isPublic: false),
                sampleRate: 44100,
                bitrate: 128,
                channels: 2
            )
            let (connection, status) = try SourceSession.openIcecast(request, dialer: dialer, timeout: 5)
            XCTAssertEqual(status.code, 200, method.rawValue)
            let audio = try sineMP3()
            try connection.sendAudio(audio)
            let delivery = MetadataDelivery.icecast(
                host: "127.0.0.1",
                port: 8000,
                mount: request.mount,
                credentials: SourceCredentials(username: "admin", password: "butter"),
                encoding: .utf8,
                useTLS: false
            )
            let meta = MetadataPush.send(delivery: delivery, song: "Integration - \(method.rawValue)", dialer: dialer)
            switch meta {
            case .success(let response):
                XCTAssertTrue(response.isSuccess, response.body)
                XCTAssertTrue(response.body.contains("Metadata update successful") || response.code == 200)
            case .failure(let error):
                XCTFail("metadata \(method): \(error)")
            }
            connection.close()
            Thread.sleep(forTimeInterval: 0.3)
        }
    }

    func testLiquidsoapHarborPutSourceAndMetadata() throws {
        try requirePort(18005, "Liquidsoap harbor")
        let dialer = POSIXDialer()
        for method in [SourceMethod.put, SourceMethod.source] {
            let request = IcecastSourceRequest(
                method: method,
                host: "127.0.0.1",
                port: 18005,
                mount: "/",
                credentials: SourceCredentials.resolve(username: "studio", password: "secret"),
                contentType: method == .put ? "audio/mpeg" : "audio/mpeg",
                info: StreamInfo(name: "Rocket Radio", description: "Live DJ", genre: "Rock", url: "https://radio.myrocketradio.com/public/rocket_radio", isPublic: true),
                sampleRate: 44100,
                bitrate: 128,
                channels: 2
            )
            let (connection, status) = try SourceSession.openIcecast(request, dialer: dialer, timeout: 5)
            XCTAssertEqual(status.code, 200, "\(method) harbor")
            try connection.sendAudio(try sineMP3())
            // Combined password-field style is resolved before Basic auth.
            let combined = SourceCredentials.resolve(username: "source", password: "studio:secret")
            XCTAssertEqual(combined.username, "studio")
            let delivery = MetadataDelivery.icecast(
                host: "127.0.0.1",
                port: 18005,
                mount: "/",
                credentials: combined,
                encoding: .utf8,
                useTLS: false
            )
            let meta = MetadataPush.send(delivery: delivery, song: "Harbor Artist - \(method.rawValue)", dialer: dialer)
            switch meta {
            case .success(let response):
                XCTAssertEqual(response.code, 200, response.body)
                XCTAssertTrue(response.body.contains("Updated metadatas"), response.body)
            case .failure(let error):
                XCTFail("harbor metadata: \(error)")
            }
            connection.close()
            Thread.sleep(forTimeInterval: 0.6)
        }

        // Bad password must be a 401 and must not be treated as success.
        let bad = IcecastSourceRequest(
            method: .put,
            host: "127.0.0.1",
            port: 18005,
            mount: "/",
            credentials: SourceCredentials(username: "studio", password: "wrong"),
            contentType: "audio/mpeg",
            info: StreamInfo(name: "x"),
            sampleRate: 44100,
            bitrate: 128,
            channels: 2
        )
        XCTAssertThrowsError(try SourceSession.openIcecast(bad, dialer: dialer, timeout: 5)) { error in
            guard let rejected = error as? StreamRejected else {
                return XCTFail("expected rejection, got \(error)")
            }
            XCTAssertEqual(rejected.status.code, 401)
            XCTAssertFalse(rejected.retryable)
        }
    }

    private func requirePort(_ port: Int, _ name: String) throws {
        do {
            let transport = try POSIXTransport.connect(host: "127.0.0.1", port: port, timeout: 0.4)
            transport.close()
        } catch {
            throw XCTSkip("\(name) is not listening on \(port). Run scripts/integration-test.sh.")
        }
    }

    private func sineMP3() throws -> Data {
        guard LAMELibrary.shared.available else { throw XCTSkip("libmp3lame missing") }
        let encoder = try LAMEEncoder(sampleRate: 44100, channels: 2, bitrate: 128, quality: 7)
        var pcm = [Float](repeating: 0, count: 44100 * 2)
        for i in 0..<44100 {
            let v = Float(sin(Double(i) * 2 * Double.pi * 440 / 44100) * 0.15)
            pcm[i * 2] = v
            pcm[i * 2 + 1] = v
        }
        var data = try encoder.encode(interleaved: pcm)
        data.append(try encoder.flush())
        return data
    }
}
