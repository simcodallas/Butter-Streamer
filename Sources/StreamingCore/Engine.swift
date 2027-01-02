import Foundation
import Dispatch
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct EngineSnapshot: Equatable, Sendable {
    public var phase: SessionPhase
    public var silenceCountdown: TimeInterval?
    public var levels: StereoLevels
    public var bytesSent: Int64
    public var connectedAt: TimeInterval?
    public var currentSong: String
    public var metadataHistory: [String]
    public var listeners: Int?
    public var serverSong: String?
    public var liveDJName: String
    public var serverIsLive: Bool
    public var stationOnline: Bool
    public var recording: Bool
    public var recordingPath: String
    public var log: [String]
    public var lastDisconnect: DisconnectReason?
    /// Smoothed auto-gain in dB, or the manual trim in dB when auto gain is off.
    public var appliedGainDB: Double
    public var autoGainEnabled: Bool
    public var authenticationFailure: AuthenticationFailure?
    /// Level measured before auto gain or manual input gain.
    public var inputLevels: StereoLevels = .silence

    public static let empty = EngineSnapshot(
        phase: .idle,
        silenceCountdown: nil,
        levels: .silence,
        bytesSent: 0,
        connectedAt: nil,
        currentSong: "",
        metadataHistory: [],
        listeners: nil,
        serverSong: nil,
        liveDJName: "",
        serverIsLive: false,
        stationOnline: false,
        recording: false,
        recordingPath: "",
        log: [],
        lastDisconnect: nil,
        appliedGainDB: 0,
        autoGainEnabled: false
    )
}

/// Ties the session policy, encoder, sockets, metadata, and recording together.
/// The SwiftUI app feeds PCM and polls `snapshot()`. Sockets are only touched on an internal queue.
public final class BroadcastEngine {
    private let queue = DispatchQueue(label: "butter.engine")
    private let statsQueue = DispatchQueue(label: "butter.stats")
    private let stateLock = NSLock()
    private var config: AppConfiguration
    private var authenticationFailure: AuthenticationFailure?
    private let secrets: SecretStore
    private let dialer: TransportDialer
    private var session: SessionController
    private var connection: LiveSourceConnection?
    private var encoder: AudioEncoder?
    private var resampler: LinearResampler?
    private var debouncer: MetadataDebouncer
    private var songPoller: SongFilePoller
    private var httpServer: MetadataHTTPServer?
    private var published: EngineSnapshot = .empty
    private var levels: StereoLevels = .silence
    private var inputLevels: StereoLevels = .silence
    private var logLines: [String] = []
    private var history: [String] = []
    private var currentSong = ""
    private var connectedAt: TimeInterval?
    private var recordingActive = false
    private var recordingURL: URL?
    private var wavURL: URL?
    private var recordHandle: FileHandle?
    private var wavHandle: FileHandle?
    private var wavBytes: Int = 0
    private var splitPlanner = RecordingSplitPlanner(splitSeconds: 0)
    private var icyPending = 0
    private var icyPacket = Data()
    private var lastStatsAt: TimeInterval = -.infinity
    private var statsInFlight = false
    private var listeners: Int?
    private var serverSong: String?
    private var liveDJName = ""
    private var serverIsLive = false
    private var stationOnline = false
    private var autoGain: AutoGainController
    private var appliedGainDB: Double

    public init(configuration: AppConfiguration, secrets: SecretStore, dialer: TransportDialer = POSIXDialer()) {
        self.config = configuration
        self.secrets = secrets
        self.dialer = dialer
        self.session = SessionController(config: SessionConfig(
            connection: configuration.connection,
            silence: configuration.silence,
            autoStart: configuration.autoStart
        ))
        self.debouncer = MetadataDebouncer(minimumInterval: configuration.metadata.minimumIntervalSeconds)
        self.songPoller = SongFilePoller(path: configuration.metadata.watchFilePath, selection: configuration.metadata.watchFileSelection)
        self.autoGain = AutoGainController(settings: configuration.autoGain)
        self.appliedGainDB = configuration.autoGain.enabled ? 0 : Gain.decibels(linear: configuration.audio.inputGain)
    }

    public func snapshot() -> EngineSnapshot {
        stateLock.lock()
        defer { stateLock.unlock() }
        return published
    }

    public func updateConfiguration(_ configuration: AppConfiguration) {
        queue.sync {
            self.config = configuration
            self.session.applySettings(
                connection: configuration.connection,
                silence: configuration.silence,
                autoStart: configuration.autoStart
            )
            self.debouncer.minimumInterval = configuration.metadata.minimumIntervalSeconds
            self.songPoller.path = configuration.metadata.watchFilePath
            self.songPoller.selection = configuration.metadata.watchFileSelection
            self.httpServer?.updateToken(configuration.metadata.httpToken)
            let wasEnabled = self.autoGain.settings.enabled
            if configuration.autoGain.enabled && !wasEnabled {
                self.autoGain = AutoGainController(settings: configuration.autoGain)
                self.appliedGainDB = 0
            } else {
                self.autoGain.settings = configuration.autoGain
            }
            if !configuration.autoGain.enabled {
                self.appliedGainDB = Gain.decibels(linear: configuration.audio.inputGain)
            }
            self.publish(at: Date().timeIntervalSince1970)
        }
    }

    /// OBS sync sets this so "auto-start when signal returns" cannot undo a
    /// silence disconnect while OBS is still the thing that starts the show.
    public func setAutomaticStartBlocked(_ blocked: Bool) {
        queue.sync { session.automaticStartBlocked = blocked }
    }

    public func startBackgroundServices() throws {
        try queue.sync {
            guard config.metadata.httpEnabled else { return }
            let server = MetadataHTTPServer(token: config.metadata.httpToken)
            let port = UInt16(clamping: config.metadata.httpPort)
            server.onMetadata = { [weak self] song in
                self?.queue.async {
                    self?.updateMetadataOnQueue(song, at: Date().timeIntervalSince1970, bypassDebounce: false)
                }
            }
            try server.start(host: config.metadata.httpBindHost, port: port)
            httpServer = server
            appendLog(Date().timeIntervalSince1970, "Metadata API listening on http://\(config.metadata.httpBindHost):\(server.boundPort)  POST /metadata  GET /nowplaying")
            publish(at: Date().timeIntervalSince1970)
        }
    }

    public func stopBackgroundServices() {
        queue.sync {
            httpServer?.stop()
            httpServer = nil
        }
    }

    public func connect() { connect(at: Date().timeIntervalSince1970) }

    public func connect(at time: TimeInterval) {
        queue.sync { apply(session.handle(.userConnect(at: time)), at: time) }
    }

    public func disconnect() { disconnect(at: Date().timeIntervalSince1970) }

    public func disconnect(at time: TimeInterval) {
        queue.sync { apply(session.handle(.userDisconnect(at: time)), at: time) }
    }

    public func tick() { tick(at: Date().timeIntervalSince1970) }

    public func tick(at time: TimeInterval) {
        queue.sync {
            apply(session.handle(.timer(at: time)), at: time)
            if let due = debouncer.flush(at: time) {
                pushMetadata(due, at: time)
            }
            if config.metadata.watchFileEnabled, let song = songPoller.poll() {
                updateMetadataOnQueue(song, at: time, bypassDebounce: false)
            }
            refreshStatsIfDue(at: time)
            publish(at: time)
        }
    }

    public func updateMetadata(_ song: SongMetadata) {
        updateMetadata(song, at: Date().timeIntervalSince1970)
    }

    public func updateMetadata(_ song: SongMetadata, at time: TimeInterval) {
        queue.sync { updateMetadataOnQueue(song, at: time, bypassDebounce: false) }
    }

    public func submitPCM(_ samples: [Float], channels: Int, sampleRate: Double) {
        submitPCM(samples, channels: channels, sampleRate: sampleRate, at: Date().timeIntervalSince1970)
    }

    public func submitPCM(_ samples: [Float], channels: Int, sampleRate: Double, at time: TimeInterval) {
        queue.async {
            let channelCount = max(1, channels)
            if self.config.autoGain.enabled {
                self.autoGain.settings = self.config.autoGain
                // Silence listens to this block before the leveler. Auto gain can
                // lift a noise floor above −50 dBFS; that must not cancel the timer.
                let pre = LevelMeter.measure(interleaved: samples, channels: channelCount)
                let processed = self.autoGain.process(interleaved: samples, channels: channelCount, sampleRate: sampleRate)
                self.inputLevels = pre
                self.appliedGainDB = processed.appliedGainDB
                let measured = LevelMeter.measure(interleaved: processed.samples, channels: channelCount)
                self.levels = measured
                self.processPCM(processed.samples, channels: channelCount, sampleRate: sampleRate, levels: measured, silenceDBFS: pre.controlDBFS, at: time)
            } else {
                self.inputLevels = LevelMeter.measure(interleaved: samples, channels: channelCount)
                let gained = Gain.apply(samples, linearGain: Float(self.config.audio.inputGain))
                let measured = LevelMeter.measure(interleaved: gained, channels: channelCount)
                self.levels = measured
                self.appliedGainDB = Gain.decibels(linear: self.config.audio.inputGain)
                self.processPCM(gained, channels: channelCount, sampleRate: sampleRate, levels: measured, silenceDBFS: measured.controlDBFS, at: time)
            }
        }
    }

    /// Wait until PCM queued so far has been encoded. Tests use this.
    public func flush() { queue.sync {} }

    public func startRecording() { startRecording(at: Date().timeIntervalSince1970) }

    public func startRecording(at time: TimeInterval) {
        queue.sync { startRecordingOnQueue(at: time) }
    }

    public func stopRecording() { stopRecording(at: Date().timeIntervalSince1970) }

    public func stopRecording(at time: TimeInterval) {
        queue.sync { stopRecordingOnQueue(at: time) }
    }

    // MARK: - Queue

    private func apply(_ effects: [SessionEffect], at time: TimeInterval) {
        for effect in effects {
            switch effect {
            case .connect:
                performConnect(at: time)
            case .disconnect:
                tearDownConnection(at: time)
            case .log(let message):
                appendLog(time, message)
            }
        }
        publish(at: time)
    }

    private func performConnect(at time: TimeInterval) {
        authenticationFailure = nil
        guard let server = config.selectedServer else {
            apply(session.handle(.connectionFailed(at: time, message: "No server selected", retryable: false)), at: time)
            return
        }
        let stored = secrets.password(account: server.secretAccount) ?? ""
        if let warning = SourceCredentials.harborColonWarning(username: server.username, password: stored) {
            appendLog(time, warning)
        }
        let credentials = SourceCredentials.resolve(username: server.username, password: stored)
        appendLog(time, "Opening \(server.kind.rawValue) \(server.host):\(server.port)\(server.mount) as \(credentials.username)")
        do {
            switch server.kind {
            case .icecast, .azuraCast:
                let request = iceRequest(server: server, credentials: credentials)
                let (conn, status) = try SourceSession.openIcecast(request, dialer: dialer)
                connection = conn
                appendLog(time, "Accepted (\(status.code) \(status.reason)). Content-Type \(request.contentType), \(request.method == .put ? "PUT" : "SOURCE").")
            case .shoutcastV1, .shoutcastV2:
                let request = shoutRequest(server: server, password: credentials.password)
                connection = try SourceSession.openShoutcast(request, dialer: dialer)
                appendLog(time, "Shoutcast accepted the stream.")
            }
            icyPending = 0
            icyPacket = ICYMetadata.block(streamTitle: currentSong, streamURL: config.streamInfo.url)
            if encoder == nil {
                encoder = makeEncoderIfPossible(at: time)
            }
            connectedAt = time
            apply(session.handle(.connectionOpened(at: time)), at: time)
            if config.recording.autoStartOnConnect && !recordingActive {
                startRecordingOnQueue(at: time)
            }
        } catch let rejected as StreamRejected {
            if rejected.status.code == 401 {
                let failure = AuthenticationFailure(serverID: server.id, station: server.name, passwordUnreadable: stored.isEmpty)
                authenticationFailure = failure
            }
            appendLog(time, "Rejected: \(rejected.description)")
            let message = authenticationFailure?.message ?? rejected.description
            apply(session.handle(.connectionFailed(at: time, message: message, retryable: rejected.retryable)), at: time)
        } catch {
            let message = (error as? StreamIOError)?.message ?? String(describing: error)
            appendLog(time, "Connect failed: \(message)")
            apply(session.handle(.connectionFailed(at: time, message: message, retryable: true)), at: time)
        }
    }

    public func clearAuthenticationFailure() {
        queue.sync {
            authenticationFailure = nil
            stateLock.lock()
            published.authenticationFailure = nil
            stateLock.unlock()
        }
    }

    private func tearDownConnection(at time: TimeInterval) {
        connection?.close()
        connection = nil
        connectedAt = nil
        if config.recording.stopOnDisconnect && recordingActive {
            stopRecordingOnQueue(at: time)
        }
        if !recordingActive {
            if let tail = try? encoder?.flush() { _ = tail }
            encoder = nil
            resampler = nil
        }
    }

    private func processPCM(_ samples: [Float], channels: Int, sampleRate: Double, levels: StereoLevels, silenceDBFS: Double, at time: TimeInterval) {
        self.levels = levels
        apply(session.handle(.level(dbfs: silenceDBFS, at: time)), at: time)
        let live: Bool
        if case .live = session.phase { live = true } else { live = false }
        guard live || recordingActive else { return }
        if encoder == nil {
            encoder = makeEncoderIfPossible(at: time)
        }
        guard let encoder else { return }
        let targetChannels = encoder.channels
        let mixed = ChannelMixer.convert(samples, from: channels, to: targetChannels)
        if resampler == nil || resampler?.channels != targetChannels {
            resampler = LinearResampler(fromRate: sampleRate, toRate: Double(encoder.sampleRate), channels: targetChannels)
        }
        let pcm = resampler?.process(mixed) ?? mixed
        guard !pcm.isEmpty else { return }
        do {
            var bytes = try encoder.encode(interleaved: pcm)
            if live, config.encoder.inBandMetadata, config.encoder.codec == .mp3, !icyPacket.isEmpty {
                bytes = ICYMetadata.insert(audio: bytes, interval: 8192, pendingAudioBytes: &icyPending, metadata: icyPacket)
            }
            if live, let connection {
                try connection.sendAudio(bytes)
            }
            writeRecording(encoded: bytes, pcm: pcm, at: time)
        } catch {
            let message = (error as? StreamIOError)?.message ?? String(describing: error)
            appendLog(time, "Audio send failed: \(message)")
            if live {
                apply(session.handle(.connectionFailed(at: time, message: message, retryable: true)), at: time)
            }
        }
        publish(at: time)
    }

    private func updateMetadataOnQueue(_ song: SongMetadata, at time: TimeInterval, bypassDebounce: Bool) {
        let action = bypassDebounce ? MetadataDebounceAction.send(song) : debouncer.submit(song, at: time)
        switch action {
        case .send(let song):
            pushMetadata(song, at: time)
        case .hold(let until, _):
            appendLog(time, String(format: "Metadata held until %.1f seconds (debounce).", until - time))
            publish(at: time)
        }
    }

    private func pushMetadata(_ song: SongMetadata, at time: TimeInterval) {
        let line = config.metadata.template.format(song)
        currentSong = line
        history.insert(line, at: 0)
        if history.count > 30 { history.removeLast() }
        encoder?.updateComment(song)
        icyPacket = ICYMetadata.block(streamTitle: line, streamURL: config.streamInfo.url)
        guard let server = config.selectedServer else {
            appendLog(time, "Metadata kept locally (\(line)). No server selected.")
            publish(at: time)
            return
        }
        let delivery = metadataDelivery(server)
        let result = MetadataPush.send(delivery: delivery, song: line, dialer: dialer)
        switch result {
        case .success(let status):
            let body = status.body.trimmingCharacters(in: .whitespacesAndNewlines)
            if status.isSuccess {
                appendLog(time, "Metadata updated (\(status.code)): \(line)\(body.isEmpty ? "" : " — \(body.replacingOccurrences(of: "\n", with: " "))")")
            } else {
                appendLog(time, "Metadata was not accepted (\(status.code) \(status.reason)). Stream stays up. \(body)")
            }
        case .failure(let error):
            let message = (error as? StreamIOError)?.message ?? String(describing: error)
            appendLog(time, "Metadata update failed (\(message)). Stream stays up. Song was: \(line)")
        }
        publish(at: time)
    }

    private func metadataDelivery(_ server: ServerProfile) -> MetadataDelivery {
        let sourcePassword = secrets.password(account: server.secretAccount) ?? ""
        let resolved = SourceCredentials.resolve(username: server.username, password: sourcePassword)
        let encoding = config.metadata.template.encoding
        switch server.kind {
        case .shoutcastV1:
            return .shoutcastV1(host: server.host, port: server.port, password: resolved.password, encoding: encoding)
        case .shoutcastV2:
            return .shoutcastV2(host: server.host, port: server.port, password: resolved.password, streamID: server.shoutcastStreamID, encoding: encoding)
        case .icecast, .azuraCast:
            let credentials: SourceCredentials
            if server.metadataAuth == .adminUser {
                let adminPassword = secrets.password(account: server.adminSecretAccount) ?? sourcePassword
                let name = server.adminUsername.isEmpty ? "admin" : server.adminUsername
                credentials = SourceCredentials(username: name, password: adminPassword)
            } else {
                credentials = resolved
            }
            return .icecast(
                host: server.host,
                port: server.port,
                mount: server.mount,
                credentials: credentials,
                encoding: encoding,
                useTLS: server.useTLS
            )
        }
    }

    private func iceRequest(server: ServerProfile, credentials: SourceCredentials) -> IcecastSourceRequest {
        let interval: Int? = (config.encoder.inBandMetadata && config.encoder.codec == .mp3) ? 8192 : nil
        return IcecastSourceRequest(
            method: server.sourceMethod,
            host: server.host,
            port: server.port,
            mount: server.mount,
            credentials: credentials,
            contentType: config.encoder.codec.contentType,
            info: config.streamInfo,
            sampleRate: config.encoder.sampleRate,
            bitrate: config.encoder.bitrate,
            channels: config.encoder.channels,
            icyMetadataInterval: interval
        )
    }

    private func shoutRequest(server: ServerProfile, password: String) -> ShoutcastSourceRequest {
        ShoutcastSourceRequest(
            version: server.kind,
            host: server.host,
            port: server.port,
            password: password,
            streamID: server.shoutcastStreamID,
            contentType: config.encoder.codec.contentType,
            info: config.streamInfo,
            bitrate: config.encoder.bitrate
        )
    }

    private func makeEncoderIfPossible(at time: TimeInterval) -> AudioEncoder? {
        do {
            return try EncoderFactory.make(config.encoder)
        } catch {
            appendLog(time, "Encoder unavailable: \((error as? StreamIOError)?.message ?? String(describing: error))")
            return nil
        }
    }

    private func startRecordingOnQueue(at time: TimeInterval) {
        if recordingActive { return }
        recordingActive = true
        splitPlanner = RecordingSplitPlanner(splitSeconds: config.recording.splitSeconds)
        splitPlanner.start(at: time)
        if encoder == nil { encoder = makeEncoderIfPossible(at: time) }
        openRecordingFiles(at: time)
        appendLog(time, "Recording to \(recordingURL?.path ?? wavURL?.path ?? "(no path)")")
        publish(at: time)
    }

    private func stopRecordingOnQueue(at time: TimeInterval) {
        guard recordingActive else { return }
        closeRecordingFiles()
        recordingActive = false
        appendLog(time, "Recording stopped.")
        if connection == nil {
            encoder = nil
            resampler = nil
        }
        publish(at: time)
    }

    private func openRecordingFiles(at time: TimeInterval) {
        closeRecordingFiles()
        let directory = config.recording.directory.isEmpty
            ? FileManager.default.temporaryDirectory.path
            : config.recording.directory
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        let station = config.selectedServer?.name ?? config.streamInfo.name
        let base = FilenameTemplate.render(
            pattern: config.recording.filenamePattern,
            station: station,
            date: Date(timeIntervalSince1970: time),
            codec: config.encoder.codec.fileExtension,
            bitrate: config.encoder.bitrate
        )
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        if config.recording.format == .encodedStream || config.recording.format == .both {
            let url = folder.appendingPathComponent(base).appendingPathExtension(config.encoder.codec.fileExtension)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            recordHandle = try? FileHandle(forWritingTo: url)
            recordingURL = url
        }
        if config.recording.format == .wav || config.recording.format == .both {
            let url = folder.appendingPathComponent(base).appendingPathExtension("wav")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            wavHandle = try? FileHandle(forWritingTo: url)
            wavURL = url
            wavBytes = 0
            let header = WAVWriter.header(dataBytes: 0, sampleRate: config.encoder.sampleRate, channels: config.encoder.channels)
            try? wavHandle?.write(contentsOf: header)
        }
    }

    private func writeRecording(encoded: Data, pcm: [Float], at time: TimeInterval) {
        guard recordingActive else { return }
        if splitPlanner.shouldSplit(at: time) {
            appendLog(time, "Splitting the recording.")
            openRecordingFiles(at: time)
        }
        if !encoded.isEmpty { try? recordHandle?.write(contentsOf: encoded) }
        if wavHandle != nil {
            let pcmData = WAVWriter.pcm16(interleaved: pcm, channels: config.encoder.channels)
            try? wavHandle?.write(contentsOf: pcmData)
            wavBytes += pcmData.count
        }
    }

    private func closeRecordingFiles() {
        if let wavHandle, wavBytes >= 0 {
            let header = WAVWriter.header(dataBytes: wavBytes, sampleRate: config.encoder.sampleRate, channels: config.encoder.channels)
            try? wavHandle.seek(toOffset: 0)
            try? wavHandle.write(contentsOf: header)
        }
        try? recordHandle?.close()
        try? wavHandle?.close()
        recordHandle = nil
        wavHandle = nil
    }

    private func refreshStatsIfDue(at time: TimeInterval) {
        guard time - lastStatsAt >= 15, !statsInFlight, let server = config.selectedServer else { return }
        statsInFlight = true
        lastStatsAt = time
        statsQueue.async { [weak self] in
            guard let self else { return }
            var listeners: Int?
            var title: String?
            var liveName = ""
            var isLive = false
            var online = false
            if server.kind == .azuraCast, let url = URL(string: server.publicNowPlayingURL), !server.publicNowPlayingURL.isEmpty {
                if let now = try? AzuraCastClient.fetch(url: url, timeout: 8) {
                    listeners = now.listeners.current
                    title = now.nowPlaying.text
                    liveName = now.live.streamerName
                    isLive = now.live.isLive
                    online = now.isOnline
                }
            } else if server.kind == .icecast || server.kind == .azuraCast {
                let scheme = server.useTLS ? "https" : "http"
                if let url = URL(string: "\(scheme)://\(server.host):\(server.port)/status-json.xsl"),
                   let data = try? Data(contentsOf: url) {
                    let stats = IcecastStatusJSON.parse(data)
                    listeners = stats.listeners
                    title = stats.title
                    online = true
                }
            }
            self.queue.async {
                self.statsInFlight = false
                if let listeners { self.listeners = listeners }
                if let title { self.serverSong = title }
                self.liveDJName = liveName
                self.serverIsLive = isLive
                self.stationOnline = online
                self.publish(at: time)
            }
        }
    }

    private func appendLog(_ time: TimeInterval, _ message: String) {
        let stamp = logStamp(time)
        logLines.append("[\(stamp)] \(message)")
        if logLines.count > 400 { logLines.removeFirst(logLines.count - 400) }
    }

    private func logStamp(_ time: TimeInterval) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: Date(timeIntervalSince1970: time))
    }

    private func publish(at time: TimeInterval) {
        let snap = EngineSnapshot(
            phase: session.phase,
            silenceCountdown: session.silenceCountdown(at: time),
            levels: levels,
            bytesSent: connection?.bytesSent ?? 0,
            connectedAt: connectedAt,
            currentSong: currentSong,
            metadataHistory: history,
            listeners: listeners,
            serverSong: serverSong,
            liveDJName: liveDJName,
            serverIsLive: serverIsLive,
            stationOnline: stationOnline,
            recording: recordingActive,
            recordingPath: recordingURL?.path ?? wavURL?.path ?? "",
            log: logLines,
            lastDisconnect: session.lastDisconnect,
            appliedGainDB: appliedGainDB,
            autoGainEnabled: config.autoGain.enabled,
            authenticationFailure: authenticationFailure,
            inputLevels: inputLevels
        )
        stateLock.lock()
        published = snap
        stateLock.unlock()
    }
}

private struct SongFilePoller {
    var path: String
    var selection: SongFileSelection
    private var lastKey: String?

    init(path: String, selection: SongFileSelection) {
        self.path = path
        self.selection = selection
        self.lastKey = nil
    }

    mutating func poll() -> SongMetadata? {
        guard !path.isEmpty, FileManager.default.fileExists(atPath: path) else { return nil }
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        let text = String(data: data, encoding: .utf8) ?? String(latin1: data)
        let modified = ((try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let key = "\(modified)|\(text)"
        if key == lastKey { return nil }
        let isFirst = lastKey == nil
        lastKey = key
        if isFirst { return nil }
        return SongFileReader.metadata(text: text, selection: selection)
    }
}

