import Foundation
import Combine
import StreamingCore

struct CaptureDevice: Identifiable, Hashable {
    var id: String
    var name: String
}

protocol AudioCapturing: AnyObject {
    func start(onPCM: @escaping (_ samples: [Float], _ channels: Int, _ sampleRate: Double) -> Void) throws
    func stop()
}

@MainActor
final class BroadcastModel: ObservableObject {
    @Published var configuration: AppConfiguration
    @Published var snapshot: EngineSnapshot = .empty
    @Published var metadataDraft = ""
    @Published var passwordDraft = ""
    @Published var adminPasswordDraft = ""
    @Published var devices: [CaptureDevice] = [CaptureDevice(id: "default", name: "System default")]
    @Published var statusMessage = ""
    @Published var passwordIsStored = false

    let engine: BroadcastEngine
    private let secrets: SecretStore
    private var timer: Timer?
    private var capture: AudioCapturing?
    private var booted = false
    private var lastScriptedSong = ""
    private var lastScriptPoll = Date.distantPast

    init() {
        let secrets = KeychainSecretStore()
        let stored = SettingsFile.load() ?? AppConfiguration()
        self.secrets = secrets
        self.configuration = stored
        self.engine = BroadcastEngine(configuration: stored, secrets: secrets)
        refreshPasswordFlag()
    }

    func boot() {
        guard !booted else { return }
        booted = true
        do {
            try engine.startBackgroundServices()
        } catch {
            statusMessage = "Metadata API: \((error as? StreamIOError)?.message ?? error.localizedDescription)"
        }
        refreshDevices()
        restartCapture()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.poll()
            }
        }
        poll()
    }

    func poll() {
        engine.tick()
        snapshot = engine.snapshot()
        readNowPlayingScripts()
    }

    func persist() {
        SettingsFile.save(configuration)
        engine.updateConfiguration(configuration)
        restartCaptureIfModeChanged()
    }

    func toggleConnection() {
        persist()
        switch snapshot.phase {
        case .idle:
            engine.connect()
        case .live, .connecting, .reconnectWaiting:
            engine.disconnect()
        }
        snapshot = engine.snapshot()
    }

    func pushMetadata() {
        let song = SongMetadata.parse(line: metadataDraft)
        engine.updateMetadata(song)
        metadataDraft = ""
        snapshot = engine.snapshot()
    }

    func savePasswords() {
        guard let server = configuration.selectedServer else { return }
        if !passwordDraft.isEmpty {
            try? secrets.setPassword(passwordDraft, account: server.secretAccount)
            passwordDraft = ""
        }
        if !adminPasswordDraft.isEmpty {
            try? secrets.setPassword(adminPasswordDraft, account: server.adminSecretAccount)
            adminPasswordDraft = ""
        }
        refreshPasswordFlag()
        statusMessage = passwordIsStored ? "Password saved in the Keychain." : "No password stored for this server."
    }

    func refreshPasswordFlag() {
        guard let server = configuration.selectedServer else {
            passwordIsStored = false
            return
        }
        passwordIsStored = secrets.password(account: server.secretAccount) != nil
    }

    func selectServer(id: UUID) {
        configuration.selectedServerID = id
        if let server = configuration.selectedServer {
            configuration.streamInfo.name = server.name
            configuration.streamInfo.url = server.publicPageURL.isEmpty ? configuration.streamInfo.url : server.publicPageURL
        }
        refreshPasswordFlag()
        persist()
    }

    func refreshDevices() {
        #if os(macOS)
        let found = CoreAudioDevices.inputs()
        devices = [CaptureDevice(id: "default", name: "System default")] + found
        #elseif os(iOS)
        devices = IOSDeviceCapture.availableInputs()
        #endif
    }

    func restartCapture() {
        capture?.stop()
        capture = nil
        let engine = self.engine
        let callback: ([Float], Int, Double) -> Void = { samples, channels, rate in
            engine.submitPCM(samples, channels: channels, sampleRate: rate)
        }
        switch configuration.audio.mode {
        case .testTone:
            let tone = TestToneCapture()
            try? tone.start(onPCM: callback)
            capture = tone
            statusMessage = "Test tone is running. Use it to confirm the server before you open a microphone."
        case .systemAudio:
            #if os(macOS)
            let system = SystemAudioCapture()
            system.onFailure = { [weak self] error in
                Task { @MainActor in
                    self?.statusMessage = "System audio failed (\(error)). Grant Screen Recording, or install BlackHole / Loopback and pick that input device."
                    self?.configuration.audio.mode = .device
                    self?.restartCapture()
                }
            }
            try? system.start(onPCM: callback)
            capture = system
            statusMessage = "Capturing system audio. macOS will ask for Screen Recording permission."
            #else
            statusMessage = "System-audio capture is macOS only. On iPhone and iPad, pick the microphone or a USB interface."
            configuration.audio.mode = .device
            restartCapture()
            #endif
        case .device:
            do {
                #if os(macOS)
                let device = MacDeviceCapture(deviceID: configuration.audio.deviceID)
                #else
                let device = IOSDeviceCapture(preferredID: configuration.audio.deviceID)
                #endif
                try device.start(onPCM: callback)
                capture = device
                if statusMessage.hasPrefix("Test tone") || statusMessage.hasPrefix("System audio") {
                    statusMessage = ""
                }
            } catch {
                statusMessage = "Input device: \(error.localizedDescription)"
            }
        }
    }

    private var lastCaptureMode: AudioInputMode?
    private var lastDeviceID: String?
    private func restartCaptureIfModeChanged() {
        if lastCaptureMode != configuration.audio.mode || lastDeviceID != configuration.audio.deviceID {
            lastCaptureMode = configuration.audio.mode
            lastDeviceID = configuration.audio.deviceID
            restartCapture()
        }
    }

    func toggleRecording() {
        if snapshot.recording {
            engine.stopRecording()
        } else {
            engine.startRecording()
        }
        snapshot = engine.snapshot()
    }

    func importSettings(from url: URL) {
        guard let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else {
            statusMessage = "Could not read \(url.lastPathComponent)."
            return
        }
        if url.pathExtension.lowercased() == "buttrc" || text.contains("[server") || text.contains("[audio]") {
            let (config, passwords) = ButtRCImporter.importConfig(text)
            configuration = config
            for (account, password) in passwords {
                try? secrets.setPassword(password, account: account)
            }
            statusMessage = "Imported BUTT settings. Passwords were moved to the Keychain."
        } else if let doc = try? SettingsDocument.load(data) {
            configuration = doc.configuration
            for (account, password) in doc.passwords {
                try? secrets.setPassword(password, account: account)
            }
            statusMessage = "Imported settings."
        } else {
            statusMessage = "That file is not Butter JSON or a BUTT .buttrc."
            return
        }
        persist()
        refreshPasswordFlag()
    }

    func exportSettings(to url: URL, includeSecrets: Bool) {
        var passwords: [String: String] = [:]
        if includeSecrets {
            for server in configuration.servers {
                if let password = secrets.password(account: server.secretAccount) {
                    passwords[server.secretAccount] = password
                }
            }
        }
        guard let data = try? SettingsDocument.export(configuration, passwords: passwords, includeSecrets: includeSecrets) else { return }
        try? data.write(to: url)
        statusMessage = includeSecrets ? "Exported settings including passwords." : "Exported settings. Passwords stayed in the Keychain."
    }

    private func readNowPlayingScripts() {
        #if os(macOS)
        guard configuration.metadata.appleMusicEnabled || configuration.metadata.spotifyEnabled else { return }
        // poll() runs every 0.2 s; AppleScript round-trips are slow, so ask the players every 2 s.
        let now = Date()
        guard now.timeIntervalSince(lastScriptPoll) >= 2 else { return }
        lastScriptPoll = now
        let song: SongMetadata?
        if configuration.metadata.appleMusicEnabled {
            song = NowPlayingScripts.appleMusic()
        } else {
            song = NowPlayingScripts.spotify()
        }
        guard let song, !song.displayLine.isEmpty, song.displayLine != lastScriptedSong else { return }
        lastScriptedSong = song.displayLine
        engine.updateMetadata(song)
        #endif
    }

    var connectedTimeText: String {
        guard let start = snapshot.connectedAt else { return "—" }
        let seconds = max(0, Date().timeIntervalSince1970 - start)
        let s = Int(seconds) % 60
        let m = (Int(seconds) / 60) % 60
        let h = Int(seconds) / 3600
        return String(format: "%d:%02d:%02d", h, m, s)
    }

    var phaseTitle: String {
        switch snapshot.phase {
        case .idle:
            if case .silence = snapshot.lastDisconnect { return "Idle — AutoDJ can play" }
            return "Idle"
        case .connecting: return "Connecting"
        case .live: return "Live"
        case .reconnectWaiting(let attempt, _): return "Reconnecting (\(attempt))"
        }
    }

    func silenceClock(_ remaining: TimeInterval) -> String {
        let total = Int(remaining.rounded(.up))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

enum SettingsFile {
    static func url() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("ButterStreamer", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("settings.json")
    }

    static func load() -> AppConfiguration? {
        guard let data = try? Data(contentsOf: url()) else { return nil }
        return try? SettingsDocument.load(data).configuration
    }

    static func save(_ configuration: AppConfiguration) {
        guard let data = try? SettingsDocument.export(configuration) else { return }
        try? data.write(to: url())
    }
}

final class TestToneCapture: AudioCapturing {
    private var timer: DispatchSourceTimer?
    private var phase = 0.0

    func start(onPCM: @escaping ([Float], Int, Double) -> Void) throws {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "butter.tone"))
        timer.schedule(deadline: .now(), repeating: .milliseconds(20))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let rate = 44100.0
            let frames = 882
            var samples = [Float](repeating: 0, count: frames * 2)
            for frame in 0..<frames {
                let value = Float(sin(self.phase) * 0.2)
                self.phase += 2 * Double.pi * 440 / rate
                samples[frame * 2] = value
                samples[frame * 2 + 1] = value
            }
            onPCM(samples, 2, rate)
        }
        self.timer = timer
        timer.resume()
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }
}
