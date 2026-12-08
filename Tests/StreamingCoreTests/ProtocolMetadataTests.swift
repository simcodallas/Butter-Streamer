import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import StreamingCore

final class ProtocolMetadataTests: XCTestCase {
    func testCredentialStylesUsedByAzuraCastClients() {
        XCTAssertEqual(
            SourceCredentials.resolve(username: "studio", password: "secret"),
            SourceCredentials(username: "studio", password: "secret")
        )
        // Password-field style: username source (or blank) plus user:password.
        XCTAssertEqual(
            SourceCredentials.resolve(username: "source", password: "studio:secret"),
            SourceCredentials(username: "studio", password: "secret")
        )
        XCTAssertEqual(
            SourceCredentials.resolve(username: "", password: "studio,secret"),
            SourceCredentials(username: "studio", password: "secret")
        )
        // A real DJ password may contain a colon. Do not split when the username is already set.
        XCTAssertEqual(
            SourceCredentials.resolve(username: "studio", password: "sec:ret"),
            SourceCredentials(username: "studio", password: "sec:ret")
        )
        XCTAssertNotNil(SourceCredentials.harborColonWarning(username: "studio", password: "sec:ret"))
        XCTAssertNil(SourceCredentials.harborColonWarning(username: "source", password: "studio:secret"))
        // Classic Icecast: only a source password.
        XCTAssertEqual(
            SourceCredentials.resolve(username: "", password: "butter"),
            SourceCredentials(username: "source", password: "butter")
        )
    }

    func testIcecastPutAndSourceHeadersMatchHarbor() {
        let info = StreamInfo(name: "Rocket Radio", description: "Live DJ", genre: "Rock", url: "https://radio.myrocketradio.com/public/rocket_radio", isPublic: true)
        let creds = SourceCredentials(username: "studio", password: "secret")
        let put = IcecastSourceRequest(method: .put, host: "radio.myrocketradio.com", port: 8005, mount: "/", credentials: creds, contentType: "audio/mpeg", info: info, sampleRate: 44100, bitrate: 128, channels: 2)
        let text = String(data: put.headerData(), encoding: .utf8)!
        XCTAssertTrue(text.hasPrefix("PUT / HTTP/1.0\r\n"))
        XCTAssertTrue(text.contains("Authorization: Basic c3R1ZGlvOnNlY3JldA==\r\n"))
        XCTAssertTrue(text.contains("Content-Type: audio/mpeg\r\n"))
        XCTAssertTrue(text.contains("ice-name: Rocket Radio\r\n"))
        XCTAssertTrue(text.contains("ice-public: 1\r\n"))
        XCTAssertTrue(text.contains("ice-audio-info: ice-samplerate=44100;ice-bitrate=128;ice-channels=2\r\n"))
        XCTAssertFalse(text.contains("Expect:"))
        XCTAssertFalse(text.contains("Transfer-Encoding"))
        XCTAssertTrue(text.hasSuffix("\r\n\r\n"))

        var source = put
        source.method = .source
        let sourceText = String(data: source.headerData(), encoding: .utf8)!
        XCTAssertTrue(sourceText.hasPrefix("SOURCE / ICE/1.0\r\n"))

        var aac = put
        aac.contentType = "audio/aac"
        aac.mount = "live"
        XCTAssertTrue(String(data: aac.headerData(), encoding: .utf8)!.contains("PUT /live HTTP/1.0\r\n"))
        XCTAssertTrue(String(data: aac.headerData(), encoding: .utf8)!.contains("Content-Type: audio/aac\r\n"))
    }

    func testHarborAndIcecastResponses() {
        let ok = HTTPResponseParser.parse(Data("HTTP/1.0 200 OK\r\n\r\n".utf8))
        XCTAssertEqual(ok?.code, 200)
        XCTAssertTrue(ok?.isSuccess ?? false)

        let meta = HTTPResponseParser.parse(Data("HTTP/1.0 200 OK\r\n\r\nUpdated metadatas for mount /\n".utf8))
        XCTAssertEqual(meta?.code, 200)
        XCTAssertTrue(meta?.body.contains("Updated metadatas") ?? false)

        let denied = HTTPResponseParser.parse(Data("HTTP/1.0 401 Unauthorized\r\nWWW-Authenticate: Basic realm=\"Liquidsoap harbor\"\r\n\r\nWrong Authentication data".utf8))
        XCTAssertEqual(denied?.code, 401)
        XCTAssertFalse(denied?.isSuccess ?? true)

        let icy = HTTPResponseParser.parse(Data("ICY 200 OK\r\n\r\n".utf8))
        XCTAssertEqual(icy?.code, 200)
        XCTAssertTrue(HTTPResponseParser.shoutcastV1Accepted(Data("OK2\r\nicy-caps:11\r\n\r\n".utf8)))
        XCTAssertFalse(HTTPResponseParser.shoutcastV1Accepted(Data("invalid password\r\n".utf8)))
    }

    func testMetadataWireForHarborShoutcastAndEncodings() {
        let song = "DJ Artist - DJ Title"
        let delivery = MetadataDelivery.icecast(
            host: "radio.myrocketradio.com",
            port: 8005,
            mount: "/",
            credentials: SourceCredentials(username: "studio", password: "secret"),
            encoding: .utf8,
            useTLS: false
        )
        let text = String(data: MetadataWire.request(delivery: delivery, song: song), encoding: .utf8)!
        XCTAssertTrue(text.contains("GET /admin/metadata?mode=updinfo&mount=%2F&song=DJ%20Artist%20-%20DJ%20Title&charset=UTF-8 "))
        XCTAssertTrue(text.contains("Authorization: Basic c3R1ZGlvOnNlY3JldA=="))

        let latin = MetadataDelivery.icecast(host: "h", port: 80, mount: "/stream", credentials: SourceCredentials(username: "admin", password: "pw"), encoding: .latin1, useTLS: false)
        let latinText = String(data: MetadataWire.request(delivery: latin, song: "Café"), encoding: .isoLatin1)!
        XCTAssertTrue(latinText.contains("song=Caf%E9"))
        XCTAssertTrue(latinText.contains("charset=ISO-8859-1"))
        XCTAssertTrue(latinText.contains("mount=%2Fstream"))

        let v1 = String(data: MetadataWire.request(delivery: .shoutcastV1(host: "h", port: 8000, password: "pw", encoding: .utf8), song: "A & B"), encoding: .utf8)!
        XCTAssertTrue(v1.contains("/admin.cgi?mode=updinfo&pass=pw&song=A%20%26%20B"))
        let v2 = String(data: MetadataWire.request(delivery: .shoutcastV2(host: "h", port: 8000, password: "pw", streamID: 2, encoding: .utf8), song: "Song"), encoding: .utf8)!
        XCTAssertTrue(v2.contains("sid=2"))
        XCTAssertTrue(v2.contains("song=Song"))
    }

    func testShoutcastHandshakes() {
        let info = StreamInfo(name: "Name", description: "Desc", genre: "Jazz", url: "https://example.com", isPublic: false)
        let request = ShoutcastSourceRequest(version: .shoutcastV1, host: "h", port: 8000, password: "secret", contentType: "audio/mpeg", info: info, bitrate: 128)
        XCTAssertEqual(String(data: request.v1PasswordLine(), encoding: .utf8), "secret\r\n")
        let headers = String(data: request.v1Headers(), encoding: .utf8)!
        XCTAssertTrue(headers.contains("icy-name:Name\r\n"))
        XCTAssertTrue(headers.contains("icy-br:128\r\n"))
        XCTAssertTrue(headers.contains("content-type:audio/mpeg\r\n"))
        let v2 = ShoutcastSourceRequest(version: .shoutcastV2, host: "h", port: 8002, password: "secret", streamID: 3, contentType: "audio/aac", info: info, bitrate: 64)
        let v2text = String(data: v2.v2Header(), encoding: .utf8)!
        XCTAssertTrue(v2text.hasPrefix("PUT / HTTP/1.0\r\n"))
        XCTAssertTrue(v2text.contains("icy-sid:3\r\n"))
        XCTAssertTrue(v2text.contains("Content-Type: audio/aac\r\n"))
    }

    func testFormatterDebounceSongFileAndICY() {
        let template = MetadataTemplate(pattern: "{artist} - {title}", prefix: "LIVE: ", suffix: " *", encoding: .utf8)
        XCTAssertEqual(template.format(SongMetadata(artist: "A", title: "B")), "LIVE: A - B *")
        XCTAssertEqual(template.format(SongMetadata(artist: "", title: "Only")), "LIVE: Only *")
        XCTAssertEqual(SongMetadata.parse(line: " Artist - Title ").displayLine, "Artist - Title")

        var debouncer = MetadataDebouncer(minimumInterval: 5)
        XCTAssertEqual(debouncer.submit(SongMetadata(title: "One"), at: 0), .send(SongMetadata(title: "One")))
        XCTAssertEqual(debouncer.submit(SongMetadata(title: "Two"), at: 2), .hold(until: 5, latest: SongMetadata(title: "Two")))
        XCTAssertEqual(debouncer.submit(SongMetadata(title: "Three"), at: 3), .hold(until: 5, latest: SongMetadata(title: "Three")))
        XCTAssertNil(debouncer.flush(at: 4))
        XCTAssertEqual(debouncer.flush(at: 5), SongMetadata(title: "Three"))

        let file = "intro\nSecond Artist - Second Title\n"
        XCTAssertEqual(SongFileReader.extract(text: file, selection: .firstLine), "intro")
        XCTAssertEqual(SongFileReader.extract(text: file, selection: .lastLine), "Second Artist - Second Title")
        XCTAssertEqual(SongFileReader.metadata(text: file, selection: .lastLine).artist, "Second Artist")

        let block = ICYMetadata.block(streamTitle: "Hi")
        XCTAssertEqual(block.count, 1 + Int(block[0]) * 16)
        XCTAssertTrue(String(data: block.dropFirst(), encoding: .utf8)!.contains("StreamTitle='Hi'"))
        var pending = 0
        let audio = Data(repeating: 1, count: 20)
        let stuffed = ICYMetadata.insert(audio: audio, interval: 8, pendingAudioBytes: &pending, metadata: Data([0xAB]))
        XCTAssertEqual(stuffed.filter { $0 == 0xAB }.count, 2)
        XCTAssertEqual(pending, 4)
    }

    func testOpusOggPageWhenLibopusIsInstalled() throws {
        guard OpusLibrary.shared.available else {
            throw XCTSkip("libopus is not installed")
        }
        let encoder = try OpusOggEncoder(channels: 2, comment: SongMetadata(artist: "A", title: "B"))
        let page = try encoder.encode(interleaved: [Float](repeating: 0, count: 960 * 2))
        XCTAssertEqual(Array(page.prefix(4)), [UInt8]("OggS".utf8))
        XCTAssertTrue(page.count > 50)
    }

    func testADTSAndOggPage() {
        let header = ADTSHeader.bytes(sampleRate: 44100, channels: 2, aacFrameLength: 100)
        XCTAssertEqual(header[0], 0xFF)
        XCTAssertEqual(header[1], 0xF1)
        // frame length includes the 7-byte header: 107 = 0x6B
        let length = (Int(header[3] & 0x03) << 11) | (Int(header[4]) << 3) | (Int(header[5]) >> 5)
        XCTAssertEqual(length, 107)
        XCTAssertEqual(OggCRC.table[1], 0x04C1_1DB7)
        let page = OggPage(headerType: OggPage.beginning, granule: 0, serial: 1, sequence: 0, packets: [Data("OpusHead".utf8)]).encode()
        XCTAssertEqual(Array(page.prefix(4)), [UInt8]("OggS".utf8))
        // CRC field matches a recompute with the field zeroed.
        var bytes = [UInt8](page)
        bytes[22] = 0; bytes[23] = 0; bytes[24] = 0; bytes[25] = 0
        let crc = OggCRC.checksum(bytes)
        XCTAssertEqual(page[22], UInt8(crc & 0xFF))
        XCTAssertEqual(page[23], UInt8((crc >> 8) & 0xFF))
    }

    func testRocketRadioPresetsAndNowPlayingFixture() throws {
        let stations = RocketRadioStation.all
        XCTAssertEqual(stations.map(\.displayName), ["Rocket Radio", "Rocket Radio Latino", "El Rancho de Dallas"])
        XCTAssertEqual(stations.map(\.shortName), ["rocket_radio", "rocket_radio_latino", "dfw_radio"])
        XCTAssertEqual(stations.map(\.djPort), [8005, 8015, 8025])
        XCTAssertTrue(stations.allSatisfy { $0.username == "studio" && $0.host == "radio.myrocketradio.com" })
        for station in stations {
            let profile = ServerProfile.azuraCast(station)
            XCTAssertEqual(profile.kind, .azuraCast)
            XCTAssertEqual(profile.mount, "/")
            XCTAssertFalse(profile.useTLS)
            XCTAssertEqual(profile.sourceMethod, .put)
            XCTAssertEqual(profile.metadataAuth, .sourceCredentials)
            XCTAssertEqual(profile.username, "studio")
            XCTAssertTrue(profile.publicNowPlayingURL.contains("/api/nowplaying/\(station.shortName)"))
        }

        let fixture = try Data(contentsOf: fixtureURL("dfw_radio.json"))
        let now = try AzuraCastParser.parse(fixture)
        XCTAssertEqual(now.shortCode, "dfw_radio")
        XCTAssertEqual(now.stationName, "El Rancho De Dallas")
        XCTAssertFalse(now.live.isLive)
        XCTAssertEqual(now.nowPlaying.title, "Station Offline")
        XCTAssertEqual(now.listeners.current, 0)

        let rocket = try AzuraCastParser.parse(Data(contentsOf: fixtureURL("rocket_radio.json")))
        XCTAssertEqual(rocket.mounts.count, 2)
        XCTAssertTrue(rocket.mounts.contains { $0.format == "mp3" && $0.bitrate == 128 && $0.path == "/radio.mp3" })
        XCTAssertTrue(rocket.mounts.contains { $0.format == "aac" && $0.bitrate == 64 })
        XCTAssertEqual(rocket.listenURL, "https://radio.myrocketradio.com/listen/rocket_radio/radio.mp3")
        XCTAssertFalse(rocket.isOnline)
    }

    func testLivePublicNowPlayingShape() throws {
        let url = URL(string: "https://radio.myrocketradio.com/api/nowplaying/dfw_radio")!
        let now: AzuraCastNowPlaying
        do {
            now = try AzuraCastClient.fetch(url: url, timeout: 15)
        } catch {
            throw XCTSkip("Public now-playing API was not reachable: \(error)")
        }
        XCTAssertEqual(now.shortCode, "dfw_radio")
        XCTAssertFalse(now.stationName.isEmpty)
        XCTAssertTrue(now.publicPlayerURL.contains("/public/dfw_radio"))
    }

    func testSettingsRoundTripButtImportAndFilenames() throws {
        var config = AppConfiguration()
        config.streamInfo.name = "Rocket Radio"
        let data = try SettingsDocument.export(config, passwords: ["secret": "nope"], includeSecrets: false)
        let loaded = try SettingsDocument.load(data)
        XCTAssertEqual(loaded.configuration.streamInfo.name, "Rocket Radio")
        XCTAssertTrue(loaded.passwords.isEmpty)
        XCTAssertEqual(loaded.configuration.servers.map(\.name), RocketRadioStation.all.map(\.displayName))
        let withSecrets = try SettingsDocument.load(try SettingsDocument.export(config, passwords: ["a": "b"], includeSecrets: true))
        XCTAssertEqual(withSecrets.passwords["a"], "b")

        let butt = """
        # sample
        [audio]
        samplerate = 48000
        bitrate = 192
        channel = 2
        codec = mp3

        [main]
        gain = 1.5
        song_path = /tmp/now.txt

        [record]
        folder = /tmp/recs
        filename = rec_%Y%m%d.mp3
        split_time = 3600
        start_rec = 1

        [server0]
        name = Studio
        address = icecast.example
        port = 8010
        pwd = s3cret
        type = 0
        mount = /live
        usr = source
        """
        let (imported, passwords) = ButtRCImporter.importConfig(butt)
        XCTAssertEqual(imported.encoder.bitrate, 192)
        XCTAssertEqual(imported.encoder.sampleRate, 48000)
        XCTAssertEqual(imported.audio.inputGain, 1.5)
        XCTAssertTrue(imported.metadata.watchFileEnabled)
        XCTAssertEqual(imported.metadata.watchFilePath, "/tmp/now.txt")
        XCTAssertEqual(imported.recording.directory, "/tmp/recs")
        XCTAssertEqual(imported.recording.splitSeconds, 3600)
        XCTAssertTrue(imported.recording.autoStartOnConnect)
        XCTAssertEqual(imported.servers.first?.host, "icecast.example")
        XCTAssertEqual(imported.servers.first?.port, 8010)
        XCTAssertEqual(imported.servers.first?.mount, "/live")
        XCTAssertEqual(passwords[imported.servers[0].secretAccount], "s3cret")

        let name = FilenameTemplate.render(
            pattern: "{station}-{date}_{time}-%Y",
            station: "El Rancho de Dallas",
            date: Date(timeIntervalSince1970: 1_700_000_000),
            codec: "mp3",
            bitrate: 128
        )
        XCTAssertTrue(name.hasPrefix("El-Rancho-de-Dallas-"))
        XCTAssertTrue(name.contains("2023"))

        var planner = RecordingSplitPlanner(splitSeconds: 60)
        planner.start(at: 0)
        XCTAssertFalse(planner.shouldSplit(at: 59))
        XCTAssertTrue(planner.shouldSplit(at: 60))
        XCTAssertFalse(planner.shouldSplit(at: 61))

        let header = WAVWriter.header(dataBytes: 8, sampleRate: 44100, channels: 2)
        XCTAssertEqual(Array(header.prefix(4)), [UInt8]("RIFF".utf8))
        XCTAssertEqual(Array(header[8..<12]), [UInt8]("WAVE".utf8))
    }

    func testLAMEEncodesAFrameAndMetadataAPI() throws {
        guard LAMELibrary.shared.available else {
            throw XCTSkip("libmp3lame is not installed")
        }
        let encoder = try LAMEEncoder(sampleRate: 44100, channels: 2, bitrate: 128, quality: 5)
        var pcm = [Float](repeating: 0, count: 44100 * 2)
        for i in 0..<44100 {
            let v = Float(sin(Double(i) * 2 * Double.pi * 440 / 44100) * 0.2)
            pcm[i * 2] = v
            pcm[i * 2 + 1] = v
        }
        var bytes = try encoder.encode(interleaved: pcm)
        bytes.append(try encoder.flush())
        XCTAssertGreaterThan(bytes.count, 1000)
        XCTAssertEqual(bytes[0], 0xFF)
        XCTAssertEqual(bytes[1] & 0xE0, 0xE0)

        let server = MetadataHTTPServer(token: "tok")
        let got = expectation(description: "metadata")
        server.onMetadata = { song in
            XCTAssertEqual(song.artist, "Ada")
            XCTAssertEqual(song.title, "Signal")
            got.fulfill()
        }
        try server.start(host: "127.0.0.1", port: 0)
        defer { server.stop() }
        let port = server.boundPort
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/metadata")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer tok", forHTTPHeaderField: "Authorization")
        request.httpBody = Data("{\"artist\":\"Ada\",\"title\":\"Signal\",\"album\":\"LP\",\"artwork_url\":\"https://example.com/a.jpg\"}".utf8)
        let posted = try waitData(request)
        XCTAssertTrue(String(data: posted, encoding: .utf8)!.contains("Ada"))

        var denied = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/nowplaying")!)
        denied.httpMethod = "GET"
        let deny = try waitResponse(denied)
        XCTAssertEqual(deny.status, 401)

        var ok = denied
        ok.setValue("tok", forHTTPHeaderField: "X-Api-Token")
        let body = try waitData(ok)
        let song = try JSONDecoder().decode(SongMetadata.self, from: body)
        XCTAssertEqual(song.displayLine, "Ada - Signal")
        wait(for: [got], timeout: 2)
    }

    func testIcecastStatusJSON() {
        let json = """
        {"icestats":{"server_id":"Icecast 2.4.4","source":{"listeners":3,"bitrate":128,"title":"Ice Artist - Ice Title"}}}
        """.data(using: .utf8)!
        let stats = IcecastStatusJSON.parse(json)
        XCTAssertEqual(stats.listeners, 3)
        XCTAssertEqual(stats.title, "Ice Artist - Ice Title")
        XCTAssertEqual(stats.bitrate, 128)
        let many = """
        {"icestats":{"source":[{"listeners":1,"title":"A"},{"listeners":2,"title":"B"}]}}
        """.data(using: .utf8)!
        XCTAssertEqual(IcecastStatusJSON.parse(many).listeners, 1)
    }

    private func fixtureURL(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
            .appendingPathComponent(name)
    }

    private func waitData(_ request: URLRequest) throws -> Data {
        let response = try waitResponse(request)
        XCTAssertEqual(response.status, 200, String(data: response.body, encoding: .utf8) ?? "")
        return response.body
    }

    private func waitResponse(_ request: URLRequest) throws -> (status: Int, body: Data) {
        let exp = expectation(description: "http")
        var result: (Int, Data)?
        var failure: Error?
        URLSession.shared.dataTask(with: request) { data, response, error in
            if let error { failure = error }
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            result = (code, data ?? Data())
            exp.fulfill()
        }.resume()
        wait(for: [exp], timeout: 5)
        if let failure { throw failure }
        return result ?? (0, Data())
    }
}
