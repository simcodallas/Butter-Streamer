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

/// Fast-changing readings: meters, gain, bytes sent, the connected clock and the
/// silence countdown. They live apart from `BroadcastModel` so that only the meter
/// and stats views redraw when they change. Before 0.2.3 every 0.2 s poll published
/// a new snapshot to the whole window, and SwiftUI buttons lost clicks.
@MainActor
final class MeterModel: ObservableObject {
    @Published private(set) var levels: StereoLevels = .silence
    @Published private(set) var inputLevels: StereoLevels = .silence
    @Published private(set) var appliedGainDB: Double = 0
    @Published private(set) var bytesSent: Int64 = 0
    @Published private(set) var silenceCountdown: TimeInterval?
    @Published private(set) var connectedTimeText = "—"

    /// Meter redraws are capped at this rate.
    static let minimumInterval: TimeInterval = 0.1
    private var lastLevelUpdate = Date.distantPast

    func update(from snapshot: EngineSnapshot, now: Date = Date()) {
        if (snapshot.levels != levels || snapshot.inputLevels != inputLevels),
           now.timeIntervalSince(lastLevelUpdate) >= Self.minimumInterval {
            if snapshot.levels != levels { levels = snapshot.levels }
            if snapshot.inputLevels != inputLevels { inputLevels = snapshot.inputLevels }
            lastLevelUpdate = now
        }
        if snapshot.appliedGainDB != appliedGainDB { appliedGainDB = snapshot.appliedGainDB }
        if snapshot.bytesSent != bytesSent { bytesSent = snapshot.bytesSent }
        // The countdown is shown in whole seconds.
        if Self.wholeSeconds(snapshot.silenceCountdown) != Self.wholeSeconds(silenceCountdown) {
            silenceCountdown = snapshot.silenceCountdown
        }
        let clock = BroadcastModel.connectedTimeText(since: snapshot.connectedAt, now: now.timeIntervalSince1970)
        if clock != connectedTimeText { connectedTimeText = clock }
    }

    private static func wholeSeconds(_ value: TimeInterval?) -> Int? {
        value.map { Int($0.rounded(.up)) }
    }
}

extension EngineSnapshot {
    /// True when everything except the fast meter fields is equal.
    func sameSlowState(as other: EngineSnapshot) -> Bool {
        var a = self
        var b = other
        a.levels = .silence
        b.levels = .silence
        a.inputLevels = .silence
        b.inputLevels = .silence
        a.appliedGainDB = 0
        b.appliedGainDB = 0
        a.bytesSent = 0
        b.bytesSent = 0
        a.silenceCountdown = nil
        b.silenceCountdown = nil
        return a == b
    }
}

@MainActor
final class BroadcastModel: ObservableObject {
    /// Meter and stats readings. Views that show them observe this, not the model.
    let meters = MeterModel()

    @Published var configuration: AppConfiguration
    @Published var snapshot: EngineSnapshot = .empty
    @Published var metadataDraft = ""
    @Published var passwordDraft = ""
    @Published var adminPasswordDraft = ""
    @Published var devices: [CaptureDevice] = [CaptureDevice(id: "default", name: "System default")]
    @Published var statusMessage = ""
    @Published var passwordIsStored = false
    @Published var obsStatus: OBSConnectionStatus = .disabled
    @Published var obsPasswordDraft = ""
    @Published var obsPasswordIsStored = false
    /// Result line under the "Use OBS audio" button. Changes only when the button is used.
    @Published var obsAudioMessage = ""
    @Published var obsAudioBusy = false
    /// Inputs "Use OBS audio" switched to Monitor and Output, for "Turn off OBS monitoring".
    @Published private(set) var obsMonitoredInputs: [String] = []
    #if os(macOS)
    @Published var audioApps: [AudioAppChoice] = []
    #endif

    @Published var presets = PresetLibrary()
    @Published var presetMessage = ""
    @Published var obsDetectionMessage = ""
    var presetsLoadFailed = false

    let engine: BroadcastEngine
    let secrets: SecretStore
    private let obsClient = OBSSyncClient()
    private var pollTask: Task<Void, Never>?
    private var capture: AudioCapturing?
    private var booted = false
    private var lastScriptedSong = ""
    private var lastScriptPoll = Date.distantPast
    private var lastCaptureKey: String?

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
        reloadPresets()
        let shouldShowSetup = !UserDefaults.standard.bool(forKey: "ButterSetupCompleted")
            || UserDefaults.standard.bool(forKey: "ButterReopenSetup")
        UserDefaults.standard.removeObject(forKey: "ButterReopenSetup")
        if shouldShowSetup {
            Task { @MainActor in
                await Task.yield()
                AppNavigation.shared.showSetup = true
            }
        }
        do {
            try engine.startBackgroundServices()
        } catch {
            statusMessage = "Metadata API: \((error as? StreamIOError)?.message ?? error.localizedDescription)"
        }
        obsClient.onStatus = { [weak self] status in
            self?.obsStatus = status
        }
        obsClient.onLog = { [weak self] line in
            self?.statusMessage = line
        }
        obsClient.onCommand = { [weak self] command in
            self?.applyOBSCommand(command)
        }
        refreshDevices()
        refreshAudioApps()
        restartCapture()
        refreshOBS()
        pollTask?.cancel()
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled, let self else { break }
                self.poll()
            }
        }
        poll()
        AppNavigation.shared.attach(self)
    }

    func poll() {
        let previous = snapshot.phase
        engine.tick()
        let next = engine.snapshot()
        if configuration.obs.enabled, case .live = previous, case .idle = next.phase, case .silence = next.lastDisconnect {
            obsClient.noteSilenceDisconnect()
            if obsClient.followedOutputIsActive {
                statusMessage = "Disconnected for silence. OBS is still live, so Butter stays off until the next time you start in OBS."
            } else {
                statusMessage = "Disconnected for silence. Butter stays off until the next OBS start."
            }
        }
        publish(next)
        readNowPlayingScripts()
    }

    /// Sends the fast readings to `meters` and publishes `snapshot` only when a
    /// slower field (phase, log, metadata, recording, station stats) changed.
    func publish(_ next: EngineSnapshot) {
        meters.update(from: next)
        if !next.sameSlowState(as: snapshot) {
            snapshot = next
        }
    }

    func persist() {
        SettingsFile.save(configuration)
        engine.updateConfiguration(configuration)
        engine.setAutomaticStartBlocked(configuration.obs.enabled)
        restartCaptureIfModeChanged()
        refreshOBS()
    }

    func refreshOBS() {
        let password = secrets.password(account: OBSSyncSettings.passwordAccount) ?? ""
        let obsStored = !password.isEmpty
        if obsStored != obsPasswordIsStored { obsPasswordIsStored = obsStored }
        obsClient.apply(settings: configuration.obs, password: password)
        engine.setAutomaticStartBlocked(configuration.obs.enabled)
    }

    func saveOBSPassword() {
        let account = OBSSyncSettings.passwordAccount
        if obsPasswordDraft.isEmpty {
            statusMessage = obsPasswordIsStored
                ? "Leave the field blank to keep the saved OBS password, or it is already empty."
                : "No OBS password stored. That is right when WebSocket authentication is off."
            refreshOBS()
            return
        }
        try? secrets.setPassword(obsPasswordDraft, account: account)
        obsPasswordDraft = ""
        obsPasswordIsStored = true
        statusMessage = "OBS password saved in the Keychain."
        refreshOBS()
    }

    func toggleConnection() {
        persist()
        switch snapshot.phase {
        case .idle:
            obsClient.noteUserConnect()
            engine.connect()
            if configuration.obs.enabled && configuration.obs.controlOBS {
                obsClient.startOutput()
            }
        case .live, .connecting, .reconnectWaiting:
            obsClient.noteUserDisconnect()
            engine.disconnect()
            if configuration.obs.enabled && configuration.obs.controlOBS {
                obsClient.stopOutput()
            }
        }
        engine.setAutomaticStartBlocked(configuration.obs.enabled)
        publish(engine.snapshot())
    }

    private func applyOBSCommand(_ command: OBSLinkCommand) {
        switch command {
        case .connect:
            statusMessage = "OBS went live. Connecting with \(configuration.selectedServer?.name ?? "the selected server")."
            switch snapshot.phase {
            case .idle, .reconnectWaiting:
                engine.connect()
            case .live, .connecting:
                break
            }
        case .disconnect:
            statusMessage = "OBS stopped. Disconnecting."
            switch snapshot.phase {
            case .idle:
                break
            case .live, .connecting, .reconnectWaiting:
                engine.disconnect()
            }
        }
        engine.setAutomaticStartBlocked(configuration.obs.enabled)
        publish(engine.snapshot())
    }

    func pushMetadata() {
        let song = SongMetadata.parse(line: metadataDraft)
        engine.updateMetadata(song)
        metadataDraft = ""
        publish(engine.snapshot())
    }

    func savePasswords() {
        guard let server = configuration.selectedServer else { return }
        if !passwordDraft.isEmpty {
            do {
                try secrets.setPassword(passwordDraft, account: server.secretAccount)
                passwordDraft = ""
                engine.clearAuthenticationFailure()
                publish(engine.snapshot())
            } catch {
                statusMessage = error.localizedDescription
                refreshPasswordFlag()
                return
            }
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
        let stored = secrets.password(account: server.secretAccount) != nil
        if stored != passwordIsStored { passwordIsStored = stored }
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
        let inputs = [CaptureDevice(id: "default", name: "System default")] + found
        if inputs != devices { devices = inputs }
        #elseif os(iOS)
        let inputs = IOSDeviceCapture.availableInputs()
        if inputs != devices { devices = inputs }
        #endif
    }

    var obsStatusTitle: String {
        switch obsStatus {
        case .disabled: return "OBS sync off"
        case .connecting: return "Waiting for OBS"
        case .connected: return "OBS: connected"
        case .disconnected: return "Waiting for OBS"
        case .authFailed: return "OBS: auth failed"
        }
    }

    static let obsAudioBundleID = "com.obsproject.obs-studio"

    /// Why "Use OBS audio" cannot talk to OBS right now, or nil when it can.
    private func obsUnavailableMessage() -> String? {
        if !configuration.obs.enabled {
            return "Follow OBS is off. Turn on Follow OBS on the OBS page, then try again."
        }
        switch obsStatus {
        case .connected:
            return obsClient.isConnected ? nil : "Waiting for OBS. Open OBS with its WebSocket server on, then try again."
        case .authFailed:
            return "OBS rejected the WebSocket password. Enter the password from OBS → Tools → WebSocket Server Settings on the OBS page and save it, then try again."
        case .disabled, .connecting, .disconnected:
            if !obsPasswordIsStored {
                return "Waiting for OBS. Open OBS and enable its WebSocket server (Tools → WebSocket Server Settings). If OBS uses a password, save it on the OBS page. Nothing was changed."
            }
            return "Waiting for OBS. Open OBS with its WebSocket server on (Tools → WebSocket Server Settings), then try again. Nothing was changed."
        }
    }

    /// Sets every unmuted OBS audio input to Monitor and Output, then captures OBS as an application.
    func useOBSAudio() {
        #if os(macOS)
        guard !obsAudioBusy else { return }
        if let problem = obsUnavailableMessage() {
            obsAudioMessage = problem
            return
        }
        obsAudioBusy = true
        obsAudioMessage = "Asking OBS for its audio sources…"
        Task { @MainActor in
            defer { obsAudioBusy = false }
            do {
                let list = try await obsClient.request("GetInputList")
                let inputs = OBSAudioInputs.parseInputList(list.responseObject)
                var changed: [String] = []
                var already = 0
                var muted = 0
                var audioInputs = 0
                var desktop: [String] = []
                var failures: [String] = []
                var available: [(input: OBSInputInfo, monitor: OBSResponse)] = []
                for input in inputs where OBSAudioInputs.mayHaveAudio(input) {
                    do {
                        let monitor = try await obsClient.request("GetInputAudioMonitorType", data: ["inputName": input.name])
                        available.append((input: input, monitor: monitor))
                    } catch let error as OBSRequestError {
                        if case .failed = error { continue } // no audio on this input
                        throw error
                    }
                }
                // Prefer microphones, mixers and capture devices. Browser and media
                // sources are used only when they are the only audio in OBS.
                let capture = available.filter { OBSAudioInputs.isAudioCapture($0.input) }
                let selected = capture.isEmpty ? available : capture
                let skipped = available.count - selected.count
                for entry in selected {
                    let input = entry.input
                    let monitor = entry.monitor
                    audioInputs += 1
                    if OBSAudioInputs.capturesDesktopAudio(input) { desktop.append(input.name) }
                    let mute = try? await obsClient.request("GetInputMute", data: ["inputName": input.name])
                    if (mute?.responseObject["inputMuted"] as? Bool) == true {
                        muted += 1
                        continue
                    }
                    let current = monitor.responseObject["monitorType"] as? String ?? OBSMonitorType.none
                    if current == OBSMonitorType.monitorAndOutput {
                        already += 1
                        continue
                    }
                    do {
                        _ = try await obsClient.request("SetInputAudioMonitorType", data: [
                            "inputName": input.name,
                            "monitorType": OBSMonitorType.monitorAndOutput,
                        ])
                        changed.append(input.name)
                    } catch {
                        failures.append(input.name)
                    }
                }
                for name in changed where !obsMonitoredInputs.contains(name) {
                    obsMonitoredInputs.append(name)
                }
                await selectOBSApplication()
                var parts = ["OBS audio on: \(changed.count) source\(changed.count == 1 ? "" : "s") set to Monitor and Output"]
                if already > 0 { parts.append("\(already) already set") }
                if muted > 0 { parts.append("\(muted) muted source\(muted == 1 ? "" : "s") skipped") }
                if skipped > 0 { parts.append("\(skipped) browser, media or other source\(skipped == 1 ? "" : "s") skipped") }
                if !failures.isEmpty { parts.append("could not change \(failures.joined(separator: ", "))") }
                if audioInputs == 0 { parts.append("OBS has no audio sources") }
                var line = parts.joined(separator: ", ") + ". Butter now captures OBS."
                if !desktop.isEmpty {
                    line += " Warning: \(desktop.joined(separator: ", ")) captures desktop or screen audio, which can cause an echo. Mute it in OBS, or use System audio instead."
                }
                obsAudioMessage = line
            } catch {
                obsAudioMessage = "Could not set up OBS audio: \(error.localizedDescription)"
            }
        }
        #endif
    }

    /// Puts the inputs "Use OBS audio" changed back to Monitor Off.
    func turnOffOBSMonitoring() {
        #if os(macOS)
        guard !obsAudioBusy else { return }
        guard !obsMonitoredInputs.isEmpty else {
            obsAudioMessage = "Butter has not changed any OBS monitoring."
            return
        }
        if let problem = obsUnavailableMessage() {
            obsAudioMessage = problem
            return
        }
        obsAudioBusy = true
        let names = obsMonitoredInputs
        Task { @MainActor in
            defer { obsAudioBusy = false }
            var restored: [String] = []
            var failed: [String] = []
            for name in names {
                do {
                    _ = try await obsClient.request("SetInputAudioMonitorType", data: [
                        "inputName": name,
                        "monitorType": OBSMonitorType.none,
                    ])
                    restored.append(name)
                } catch {
                    failed.append(name)
                }
            }
            obsMonitoredInputs = failed
            var line = "OBS monitoring off: \(restored.count) source\(restored.count == 1 ? "" : "s") set to Monitor Off."
            if !failed.isEmpty { line += " Could not change \(failed.joined(separator: ", "))." }
            obsAudioMessage = line
        }
        #endif
    }

    #if os(macOS)
    private func selectOBSApplication() async {
        var name = "OBS"
        if ScreenAudioCatalog.authorized, let apps = try? await ScreenAudioCatalog.applications(),
           let obs = apps.first(where: { $0.bundleID == Self.obsAudioBundleID }) {
            name = obs.name
            if apps != audioApps { audioApps = apps }
        }
        configuration.audio.mode = .applicationAudio
        configuration.audio.applicationBundleID = Self.obsAudioBundleID
        configuration.audio.applicationName = name
        persist()
    }
    #endif

    /// During first-launch setup, only the checklist's button asks for permission.
    private var deferScreenPermission: Bool {
        AppNavigation.shared.showSetup || !UserDefaults.standard.bool(forKey: "ButterSetupCompleted")
    }

    func startCaptureAfterSetup() {
        if capture == nil && booted {
            #if os(macOS)
            if configuration.audio.mode == .systemAudio || configuration.audio.mode == .applicationAudio {
                if ScreenAudioCatalog.authorized { restartCapture() }
                return
            }
            #endif
        }
    }

    func refreshAudioApps() {
        #if os(macOS)
        let wantsCapture = configuration.audio.mode == .systemAudio || configuration.audio.mode == .applicationAudio
        if !ScreenAudioCatalog.authorized {
            guard wantsCapture else { return }
            if !deferScreenPermission { _ = ScreenAudioCatalog.requestAccess() }
        }
        guard ScreenAudioCatalog.authorized else {
            if !audioApps.isEmpty { audioApps = [] }
            if wantsCapture {
                statusMessage = ScreenAudioCatalog.deniedMessage
            }
            return
        }
        Task { @MainActor in
            do {
                let apps = try await ScreenAudioCatalog.applications()
                if apps != audioApps { audioApps = apps }
            } catch {
                statusMessage = ScreenAudioCatalog.describe(error)
            }
        }
        #endif
    }

    func restartCapture() {
        capture?.stop()
        capture = nil
        lastCaptureKey = captureKey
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
        case .systemAudio, .applicationAudio:
            #if os(macOS)
            if configuration.audio.mode == .applicationAudio {
                let bundle = configuration.audio.applicationBundleID ?? ""
                let name = configuration.audio.applicationName ?? bundle
                guard !bundle.isEmpty else {
                    statusMessage = "Choose the application whose audio you want on the air."
                    return
                }
                startScreenAudio(target: .application(bundleID: bundle, name: name), callback: callback)
            } else {
                startScreenAudio(target: .system, callback: callback)
            }
            #else
            statusMessage = "System audio and per-app capture are macOS only. On iPhone and iPad, pick the microphone or a USB interface."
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
                if statusMessage.hasPrefix("Test tone") || statusMessage.hasPrefix("Capturing") {
                    statusMessage = ""
                }
            } catch {
                statusMessage = "Input device: \(error.localizedDescription)"
            }
        }
    }

    private var captureKey: String {
        "\(configuration.audio.mode.rawValue)|\(configuration.audio.deviceID)|\(configuration.audio.applicationBundleID ?? "")"
    }

    private func restartCaptureIfModeChanged() {
        if lastCaptureKey != captureKey {
            restartCapture()
        }
    }

    #if os(macOS)
    private func startScreenAudio(target: SystemAudioCapture.Target, callback: @escaping ([Float], Int, Double) -> Void) {
        if !ScreenAudioCatalog.authorized && (deferScreenPermission || !ScreenAudioCatalog.requestAccess()) {
            statusMessage = ScreenAudioCatalog.deniedMessage
            return
        }
        let system = SystemAudioCapture(target: target)
        system.onFailure = { [weak self] error in
            Task { @MainActor in
                self?.statusMessage = ScreenAudioCatalog.describe(error)
            }
        }
        try? system.start(onPCM: callback)
        capture = system
        switch target {
        case .system:
            statusMessage = "Capturing system audio. macOS asks for Screen Recording permission the first time."
        case .application(_, let name):
            statusMessage = "Capturing \(name). macOS asks for Screen Recording permission the first time."
        }
    }
    #endif

    func toggleRecording() {
        if snapshot.recording {
            engine.stopRecording()
        } else {
            engine.startRecording()
        }
        publish(engine.snapshot())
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

    #if os(macOS)
    /// AppleScript runs here, off the main thread.
    private static let scriptQueue = DispatchQueue(label: "butter.nowplaying", qos: .utility)
    private var scriptPollInFlight = false
    #endif

    private func readNowPlayingScripts() {
        #if os(macOS)
        guard configuration.metadata.appleMusicEnabled || configuration.metadata.spotifyEnabled else { return }
        // poll() runs every 0.2 s; AppleScript round-trips are slow, so ask the players every 2 s.
        let now = Date()
        guard now.timeIntervalSince(lastScriptPoll) >= 2, !scriptPollInFlight else { return }
        lastScriptPoll = now
        scriptPollInFlight = true
        let useMusic = configuration.metadata.appleMusicEnabled
        Self.scriptQueue.async { [weak self] in
            let song = useMusic ? NowPlayingScripts.appleMusic() : NowPlayingScripts.spotify()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.scriptPollInFlight = false
                guard let song, !song.displayLine.isEmpty, song.displayLine != self.lastScriptedSong else { return }
                self.lastScriptedSong = song.displayLine
                self.engine.updateMetadata(song)
            }
        }
        #endif
    }

    nonisolated static func connectedTimeText(since start: TimeInterval?, now: TimeInterval) -> String {
        guard let start else { return "—" }
        let seconds = max(0, now - start)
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
