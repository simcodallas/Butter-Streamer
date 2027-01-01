import SwiftUI
import UniformTypeIdentifiers
import StreamingCore
#if os(macOS)
import AppKit
#endif

enum AppSection: String, CaseIterable, Identifiable {
    case live, audio, encoder, servers, stream, metadata, recording, signal, obs, presets
    var id: String { rawValue }
    var title: String {
        switch self {
        case .live: return "Live"
        case .audio: return "Audio"
        case .encoder: return "Encoder"
        case .servers: return "Servers"
        case .stream: return "Stream Info"
        case .metadata: return "Metadata"
        case .recording: return "Recording"
        case .signal: return "Signal"
        case .obs: return "OBS"
        case .presets: return "Presets"
        }
    }
    var symbol: String {
        switch self {
        case .live: return "dot.radiowaves.left.and.right"
        case .audio: return "waveform"
        case .encoder: return "dial.medium"
        case .servers: return "server.rack"
        case .stream: return "info.circle"
        case .metadata: return "text.quote"
        case .recording: return "record.circle"
        case .signal: return "waveform.path"
        case .obs: return "video"
        case .presets: return "slider.horizontal.3"
        }
    }
}

struct RootView: View {
    // RootView does not observe BroadcastModel. The model is passed down through the
    // environment, and only the pages that show its data observe it. boot() runs from
    // the app's .task, so the sidebar is not redrawn by model updates.
    @State private var section: AppSection = .live
    @ObservedObject private var nav = AppNavigation.shared
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    var body: some View {
        Group {
            #if os(iOS)
            if horizontalSizeClass == .compact {
                // iPhone (and compact iPad): push the chosen page, with a back button to the list.
                NavigationStack {
                    SidebarRows(section: nil) { item in
                        NavigationLink(value: item) {
                            SidebarLabel(item: item, selected: false)
                        }
                    }
                    .navigationTitle("Butter")
                    .navigationDestination(for: AppSection.self) { item in
                        DetailPage(section: item)
                    }
                }
            } else {
                splitView
            }
            #else
            splitView
            #endif
        }
        .onChange(of: nav.navigationRequest) { _ in
            if let requested = nav.requestedSection { section = requested }
        }
        .modifier(AppPresentation())
    }

    /// Sidebar rows are plain buttons that set `section` directly. This does not use
    /// List selection, which on the Mac did not respond to clicks on the rows.
    private var splitView: some View {
        NavigationSplitView {
            SidebarRows(section: section) { item in
                Button {
                    section = item
                } label: {
                    SidebarLabel(item: item, selected: section == item)
                }
                .buttonStyle(.plain)
            }
            .navigationTitle("Butter")
        } detail: {
            DetailPage(section: section)
        }
    }
}

/// The sidebar's rows. `section` is the highlighted row, or nil when rows are links (iPhone).
private struct SidebarRows<Row: View>: View {
    var section: AppSection?
    @ViewBuilder var row: (AppSection) -> Row

    var body: some View {
        // Plain rows in a scroll view, not a List: nothing here depends on List selection.
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(AppSection.allCases) { item in
                    row(item)
                        .background(background(for: item))
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private func background(for item: AppSection) -> some View {
        if section == item {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.accentColor.opacity(0.25))
        } else {
            Color.clear
        }
    }
}

private struct SidebarLabel: View {
    var item: AppSection
    var selected: Bool

    var body: some View {
        Label(item.title, systemImage: item.symbol)
            .fontWeight(selected ? .semibold : .regular)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
    }
}

private struct DetailPage: View {
    var section: AppSection

    var body: some View {
        switch section {
        case .live:
            LiveDashboard()
        case .presets:
            PresetsPage()
        default:
            SettingsPage(section: section)
        }
    }
}

struct LiveDashboard: View {
    @EnvironmentObject private var model: BroadcastModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                AuthenticationFailureBanner()
                header
                SilenceBanner()
                MetersView()
                StatusRow()
                nowPlaying
                metadata
                silenceControls
                if !model.statusMessage.isEmpty {
                    Text(model.statusMessage).font(.callout).foregroundStyle(.secondary)
                }
                log
            }
            .padding(20)
        }
        .navigationTitle(model.configuration.selectedServer?.name ?? "Butter Streamer")
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            Button(action: model.toggleConnection) {
                Text(connectTitle)
                    .font(.title2.weight(.semibold))
                    .frame(maxWidth: 220)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(isLive ? .red : Color(red: 0.93, green: 0.68, blue: 0.18))
            VStack(alignment: .leading, spacing: 4) {
                Text(model.phaseTitle).font(.title3.weight(.semibold))
                Text(model.obsStatusTitle)
                    .font(.callout)
                    .foregroundStyle(obsStatusColor)
                Picker("Station", selection: serverSelection) {
                    ForEach(model.configuration.servers) { server in
                        Text(server.name).tag(server.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
            }
            Spacer()
            Button(model.snapshot.recording ? "Stop recording" : "Record") {
                model.toggleRecording()
            }
            Button(model.configuration.audio.mode == .testTone ? "Stop tone" : "Test tone") {
                model.configuration.audio.mode = model.configuration.audio.mode == .testTone ? .device : .testTone
                model.persist()
            }
        }
    }


    private var obsStatusColor: Color {
        switch model.obsStatus {
        case .connected: return .green
        case .authFailed: return .red
        case .disconnected, .connecting: return .orange
        case .disabled: return .secondary
        }
    }


    private var nowPlaying: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Station now playing").font(.caption).foregroundStyle(.secondary)
            Text(model.snapshot.serverSong?.isEmpty == false ? model.snapshot.serverSong! : "—")
                .font(.headline)
            HStack {
                if model.snapshot.serverIsLive {
                    Text("Live DJ \(model.snapshot.liveDJName.isEmpty ? "" : "· \(model.snapshot.liveDJName)")")
                        .foregroundStyle(.red)
                } else {
                    Text(model.snapshot.stationOnline ? "AutoDJ / not a live DJ" : "Station offline or stats unavailable")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.callout)
            if !model.snapshot.currentSong.isEmpty {
                Text("Last update sent: \(model.snapshot.currentSong)").font(.callout)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Update metadata").font(.headline)
            HStack {
                TextField("Artist - Title", text: $model.metadataDraft)
                    .editableControl()
                Button("Update now") { model.pushMetadata() }
                    .buttonStyle(.bordered)
            }
            if !model.snapshot.metadataHistory.isEmpty {
                Text(model.snapshot.metadataHistory.prefix(5).joined(separator: "\n"))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var silenceControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Disconnect on silence", isOn: $model.configuration.silence.enabled)
                .onChange(of: model.configuration.silence.enabled) { _ in model.persist() }
            HStack {
                Text("Duration")
                Slider(value: $model.configuration.silence.durationSeconds, in: 5...3600, step: 5)
                    .onChange(of: model.configuration.silence.durationSeconds) { _ in model.persist() }
                Text(verbatim: "\(Int(model.configuration.silence.durationSeconds))s (\(Int(model.configuration.silence.durationSeconds / 60)) min)")
                    .font(.caption.monospaced())
                    .frame(width: 110, alignment: .trailing)
            }
            HStack {
                Text("Threshold")
                Slider(value: $model.configuration.silence.thresholdDBFS, in: -80...(-20), step: 1)
                    .onChange(of: model.configuration.silence.thresholdDBFS) { _ in model.persist() }
                Text(String(format: "%.0f dBFS", model.configuration.silence.thresholdDBFS))
                    .font(.caption.monospaced())
                    .frame(width: 80, alignment: .trailing)
            }
            Text("When the input stays at or below the threshold, Butter disconnects and does not auto-reconnect. AzuraCast then lets AutoDJ take the stream back. Silence is measured before auto gain, so a boosted noise floor does not keep the link up. If OBS sync is on and OBS is still live, Butter waits for the next OBS start instead of coming back by itself.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var log: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Log").font(.headline)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(model.snapshot.log.suffix(80).enumerated()), id: \.offset) { _, line in
                        Text(line).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }
                }
            }
            .frame(minHeight: 140, maxHeight: 220)
        }
    }

    private var serverSelection: Binding<UUID> {
        Binding(
            get: { model.configuration.selectedServerID ?? model.configuration.servers.first?.id ?? UUID() },
            set: { model.selectServer(id: $0) }
        )
    }

    private var isLive: Bool {
        if case .live = model.snapshot.phase { return true }
        return false
    }

    private var connectTitle: String {
        switch model.snapshot.phase {
        case .idle: return "Connect"
        case .connecting: return "Cancel"
        case .live: return "Disconnect"
        case .reconnectWaiting: return "Cancel retry"
        }
    }

}

/// Silence countdown banner. Observes only the meter model, which updates once a second while counting down.
private struct SilenceBanner: View {
    @EnvironmentObject private var model: BroadcastModel
    @EnvironmentObject private var meters: MeterModel

    var body: some View {
        if let remaining = meters.silenceCountdown {
            Text("Silence detected — disconnecting in \(model.silenceClock(remaining)) so AutoDJ can resume")
                .font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color.orange.opacity(0.9))
                .foregroundStyle(.black)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }
}

/// Level meters and the applied gain. Observes the meter model.
private struct MetersView: View {
    @EnvironmentObject private var model: BroadcastModel
    @EnvironmentObject private var meters: MeterModel
    var showGainStages = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showGainStages && model.configuration.autoGain.enabled {
                Text("Input level (before auto gain)").font(.caption).foregroundStyle(.secondary)
                meterRow("L", meters.inputLevels.left)
                meterRow("R", meters.inputLevels.right)
            }
            HStack {
                Text(levelTitle).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text(gainLabel)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
            }
            meterRow("L", meters.levels.left)
            meterRow("R", meters.levels.right)
        }
    }

    private var levelTitle: String {
        guard showGainStages else { return "Level" }
        return model.configuration.autoGain.enabled
            ? "Output level (after auto gain)"
            : "Output level (after input gain)"
    }

    private var gainLabel: String {
        let db = meters.appliedGainDB
        if model.configuration.autoGain.enabled {
            return String(format: "Auto %+.1f dB", db)
        }
        return String(format: "Gain %+.1f dB", db)
    }

    private func meterRow(_ name: String, _ channel: ChannelLevels) -> some View {
        HStack {
            Text(name).font(.caption.monospaced()).frame(width: 16)
            VUMeter(db: channel.rmsDBFS)
            Text(String(format: "%5.0f", channel.rmsDBFS))
                .font(.caption.monospaced())
                .frame(width: 48, alignment: .trailing)
        }
    }
}

/// Time and bytes sent come from the meter model; bitrate, listeners and codec from the main model.
private struct StatusRow: View {
    @EnvironmentObject private var model: BroadcastModel
    @EnvironmentObject private var meters: MeterModel

    var body: some View {
        HStack {
            stat("Time", meters.connectedTimeText)
            stat("Sent", byteText(meters.bytesSent))
            stat("Bitrate", "\(model.configuration.encoder.bitrate) kbps")
            stat("Listeners", model.snapshot.listeners.map(String.init) ?? "—")
            stat("Codec", model.configuration.encoder.codec.rawValue.uppercased())
        }
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.body.monospaced())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func byteText(_ n: Int64) -> String {
        if n < 1024 { return "\(n) B" }
        if n < 1024 * 1024 { return String(format: "%.1f KB", Double(n) / 1024) }
        return String(format: "%.2f MB", Double(n) / 1024 / 1024)
    }
}

struct VUMeter: View {
    var db: Double
    var body: some View {
        GeometryReader { geo in
            let fraction = CGFloat(max(0, min(1, (db + 60) / 60)))
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.08))
                RoundedRectangle(cornerRadius: 4)
                    .fill(color)
                    .frame(width: max(2, geo.size.width * fraction))
            }
        }
        .frame(height: 16)
    }

    private var color: Color {
        if db > -6 { return .red }
        if db > -18 { return .yellow }
        return .green
    }
}

struct SettingsPage: View {
    @EnvironmentObject private var model: BroadcastModel
    var section: AppSection

    var body: some View {
        Form {
            switch section {
            case .live:
                EmptyView()
            case .audio:
                audio
            case .encoder:
                encoder
            case .servers:
                servers
            case .stream:
                stream
            case .metadata:
                metadata
            case .recording:
                recording
            case .signal:
                signal
            case .obs:
                obs
            case .presets:
                EmptyView()
            }
        }
        .formStyle(.grouped)
        .navigationTitle(section.title)
        .padding()
    }

    private var audio: some View {
        Group {
            Button("Setup & Permissions…") { AppNavigation.shared.showSetup = true }
            Picker("Source", selection: $model.configuration.audio.mode) {
                Text("Input device").tag(AudioInputMode.device)
                #if os(macOS)
                Text("System audio").tag(AudioInputMode.systemAudio)
                Text("Application").tag(AudioInputMode.applicationAudio)
                #endif
                Text("Test tone").tag(AudioInputMode.testTone)
            }
            #if os(macOS)
            if model.configuration.audio.mode == .applicationAudio {
                Picker("Application", selection: applicationSelection) {
                    Text("Choose…").tag("")
                    ForEach(model.audioApps) { app in
                        Text(app.name).tag(app.bundleID)
                    }
                }
                Button("Refresh applications") { model.refreshAudioApps() }
            }
            OBSAudioControls()
            #endif
            if model.configuration.audio.mode == .device {
                Picker("Device", selection: $model.configuration.audio.deviceID) {
                    ForEach(model.devices) { device in
                        Text(device.name).tag(device.id)
                    }
                }
            }
            Picker("Channels", selection: $model.configuration.audio.channels) {
                Text("Mono").tag(1)
                Text("Stereo").tag(2)
            }
            Toggle("Auto gain", isOn: $model.configuration.autoGain.enabled)
            if model.configuration.autoGain.enabled {
                HStack {
                    Text("Target")
                    Slider(value: $model.configuration.autoGain.targetDBFS, in: -24...(-8), step: 1)
                    Text(String(format: "%.0f dBFS", model.configuration.autoGain.targetDBFS))
                        .font(.caption.monospaced())
                        .frame(width: 70, alignment: .trailing)
                }
                HStack {
                    Text("Max boost")
                    Slider(value: $model.configuration.autoGain.maxBoostDB, in: 0...24, step: 1)
                    Text(String(format: "%.0f dB", model.configuration.autoGain.maxBoostDB))
                        .font(.caption.monospaced())
                        .frame(width: 70, alignment: .trailing)
                }
            }
            HStack {
                Text("Input gain")
                Slider(value: $model.configuration.audio.inputGain, in: 0...2)
                    .disabled(model.configuration.autoGain.enabled)
                Text(String(format: "%.2f", model.configuration.audio.inputGain)).monospacedDigit()
            }
            // Below the gain controls so toggling Auto gain does not move the sliders.
            // Only this subview observes the meter updates.
            MetersView(showGainStages: true)
                .padding(.vertical, 4)
            Text(audioCaption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear {
            model.refreshDevices()
            model.refreshAudioApps()
        }
        .onChange(of: model.configuration.audio.mode) { _ in
            model.persist()
            model.refreshAudioApps()
        }
        .onChange(of: model.configuration.audio.deviceID) { _ in model.persist() }
        .onChange(of: model.configuration.audio.channels) { _ in model.persist() }
        .onChange(of: model.configuration.audio.inputGain) { _ in model.persist() }
        .onChange(of: model.configuration.autoGain.enabled) { _ in model.persist() }
        .onChange(of: model.configuration.autoGain.targetDBFS) { _ in model.persist() }
        .onChange(of: model.configuration.autoGain.maxBoostDB) { _ in model.persist() }
    }

    #if os(macOS)
    private var applicationSelection: Binding<String> {
        Binding(
            get: { model.configuration.audio.applicationBundleID ?? "" },
            set: { newValue in
                model.configuration.audio.applicationBundleID = newValue.isEmpty ? nil : newValue
                model.configuration.audio.applicationName = model.audioApps.first { $0.bundleID == newValue }?.name
                model.persist()
            }
        )
    }
    #endif

    private var audioCaption: String {
        var lines = [
            "Auto gain eases the input toward the target (about −16 dBFS RMS, near −16 LUFS for typical program). Attack is 0.15 s, release is 2 s, and gain freezes below −50 dBFS so it does not pump. A limiter at −1 dBFS sits in front of the encoder. Silence detection uses the level before auto gain. Manual gain is the trim when Auto gain is off.",
        ]
        #if os(macOS)
        lines.append("System audio and Application use ScreenCaptureKit. macOS asks for Screen Recording (System Settings → Privacy & Security → Screen & System Audio Recording). No virtual cable is required. BlackHole or Loopback still works if you pick that input device instead.")
        #else
        lines.append("System audio and per-app capture are on the Mac app. Here, use the microphone or a USB interface.")
        #endif
        return lines.joined(separator: " ")
    }

    private var obs: some View {
        Group {
            Button("Setup & Permissions…") { AppNavigation.shared.showSetup = true }
            OBSDetectionControls()
            Toggle("Follow OBS", isOn: $model.configuration.obs.enabled)
            TextField("Host", text: $model.configuration.obs.host)
                .editableControl()
            PortField(value: $model.configuration.obs.port)
            SecureField("WebSocket password", text: $model.obsPasswordDraft)
                .editableControl()
            Button("Save OBS password to Keychain") { model.saveOBSPassword() }
            Text(model.obsPasswordIsStored ? "A password is in the Keychain for OBS." : "No OBS password stored. Leave it that way if authentication is off.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("Follow", selection: $model.configuration.obs.follow) {
                Text("Streaming").tag(OBSFollowTarget.streaming)
                Text("Recording").tag(OBSFollowTarget.recording)
                Text("Either").tag(OBSFollowTarget.either)
            }
            Toggle("Also start and stop OBS from Butter", isOn: $model.configuration.obs.controlOBS)
            #if os(macOS)
            OBSAudioControls()
            #endif
            Text(verbatim: "In OBS: Tools → WebSocket Server Settings. Enable the server, set the port (4455 is the default), and set a password if you want one. Butter connects to \(model.configuration.obs.host):\(model.configuration.obs.port). Start Streaming in OBS connects the selected server profile. Stop Streaming disconnects. If silence disconnects Butter while OBS is still live, Butter waits for the next OBS start and does not jump back on. While Follow OBS is on, auto-start on signal stays out of the way. The optional toggle sends Start/Stop to OBS when you press Connect here; Either controls streaming.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onChange(of: model.configuration.obs.enabled) { _ in model.persist() }
        .onChange(of: model.configuration.obs.host) { _ in model.persist() }
        .onChange(of: model.configuration.obs.port) { _ in model.persist() }
        .onChange(of: model.configuration.obs.follow) { _ in model.persist() }
        .onChange(of: model.configuration.obs.controlOBS) { _ in model.persist() }
    }

    private var encoder: some View {
        Group {
            Picker("Codec", selection: $model.configuration.encoder.codec) {
                ForEach(StreamCodec.allCases, id: \.self) { codec in
                    Text(codec.rawValue.uppercased()).tag(codec)
                }
            }
            Stepper(value: $model.configuration.encoder.bitrate, in: 32...320, step: 16) {
                Text(verbatim: "Bitrate \(model.configuration.encoder.bitrate) kbps").editableControl()
            }
            Picker("Sample rate", selection: $model.configuration.encoder.sampleRate) {
                Text("44100").tag(44100)
                Text("48000").tag(48000)
                Text("22050").tag(22050)
            }
            Picker("Channels", selection: $model.configuration.encoder.channels) {
                Text("Mono").tag(1)
                Text("Stereo").tag(2)
            }
            Stepper(value: $model.configuration.encoder.quality, in: 0...9) {
                Text(verbatim: "LAME quality \(model.configuration.encoder.quality) (0 best)").editableControl()
            }
            Toggle("In-band ICY metadata (MP3)", isOn: $model.configuration.encoder.inBandMetadata)
            Text("MP3 uses LAME (libmp3lame). AAC uses AudioToolbox on Mac and iOS and is sent as ADTS. Opus uses libopus when it is installed; its bitrate stays at the library default. Vorbis and FLAC encoding are not linked — record WAV for a lossless copy.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onChange(of: model.configuration.encoder.codec) { _ in model.persist() }
        .onChange(of: model.configuration.encoder.bitrate) { _ in model.persist() }
        .onChange(of: model.configuration.encoder.sampleRate) { _ in model.persist() }
        .onChange(of: model.configuration.encoder.channels) { _ in model.persist() }
        .onChange(of: model.configuration.encoder.quality) { _ in model.persist() }
        .onChange(of: model.configuration.encoder.inBandMetadata) { _ in model.persist() }
    }

    private var servers: some View {
        Group {
            ForEach(model.configuration.servers) { server in
                Section(server.name) {
                    serverFields(server.id)
                }
            }
            Section("Password") {
                AuthenticationFailureBanner()
                SecureField("DJ or source password", text: $model.passwordDraft)
                    .editableControl()
                    .modifier(PasswordFieldFocus())
                SecureField("Icecast admin password (metadata)", text: $model.adminPasswordDraft)
                    .editableControl()
                Button("Save to Keychain") { model.savePasswords() }
                Text(model.passwordIsStored ? "A password is already in the Keychain for this server." : "No password stored yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("AzuraCast: username studio is prefilled. You can also put studio:password in the password field and set the username to source. Harbor truncates passwords that contain a colon, so Butter splits user:password before it builds Basic auth. A comma (studio,password) works the same way.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("File") {
                ImportExportButtons()
            }
        }
    }

    private func serverFields(_ id: UUID) -> some View {
        let binding = serverBinding(id)
        return Group {
            TextField("Name", text: binding.name)
                .editableControl()
            Picker("Type", selection: binding.kind) {
                Text("AzuraCast / Rocket Radio").tag(ServerKind.azuraCast)
                Text("Icecast 2").tag(ServerKind.icecast)
                Text("Shoutcast v1").tag(ServerKind.shoutcastV1)
                Text("Shoutcast v2").tag(ServerKind.shoutcastV2)
            }
            TextField("Host", text: binding.host)
                .editableControl()
            PortField(value: binding.port)
            TextField("Mount", text: binding.mount)
                .editableControl()
            TextField("Username", text: binding.username)
                .editableControl()
            Toggle("TLS", isOn: binding.useTLS)
            Picker("Source method", selection: binding.method) {
                Text("PUT").tag(SourceMethod.put)
                Text("SOURCE").tag(SourceMethod.source)
            }
            if binding.kind.wrappedValue == .shoutcastV2 {
                Stepper(value: binding.sid, in: 1...20) {
                    Text(verbatim: "Stream ID \(binding.sid.wrappedValue)").editableControl()
                }
            }
            Picker("Metadata login", selection: binding.metaAuth) {
                Text("DJ / source user").tag(MetadataAuthMode.sourceCredentials)
                Text("Icecast admin user").tag(MetadataAuthMode.adminUser)
            }
            TextField("Admin username", text: binding.adminUser)
                .editableControl()
            TextField("Public now-playing URL", text: binding.nowPlaying)
                .editableControl()
        }
    }

    private func serverBinding(_ id: UUID) -> ServerFieldBinding {
        ServerFieldBinding(model: model, id: id)
    }

    private var stream: some View {
        Group {
            TextField("Name", text: $model.configuration.streamInfo.name)
                .editableControl()
            TextField("Description", text: $model.configuration.streamInfo.description)
                .editableControl()
            TextField("Genre", text: $model.configuration.streamInfo.genre)
                .editableControl()
            TextField("URL", text: $model.configuration.streamInfo.url)
                .editableControl()
            Toggle("Public directory", isOn: $model.configuration.streamInfo.isPublic)
        }
        .onChange(of: model.configuration.streamInfo.name) { _ in model.persist() }
        .onChange(of: model.configuration.streamInfo.description) { _ in model.persist() }
        .onChange(of: model.configuration.streamInfo.genre) { _ in model.persist() }
        .onChange(of: model.configuration.streamInfo.url) { _ in model.persist() }
        .onChange(of: model.configuration.streamInfo.isPublic) { _ in model.persist() }
    }

    private var metadata: some View {
        Group {
            TextField("Pattern", text: $model.configuration.metadata.template.pattern)
                .editableControl()
            TextField("Prefix", text: $model.configuration.metadata.template.prefix)
                .editableControl()
            TextField("Suffix", text: $model.configuration.metadata.template.suffix)
                .editableControl()
            Picker("Encoding", selection: $model.configuration.metadata.template.encoding) {
                Text("UTF-8").tag(MetadataCharacterEncoding.utf8)
                Text("Latin-1").tag(MetadataCharacterEncoding.latin1)
            }
            Stepper(value: $model.configuration.metadata.minimumIntervalSeconds, in: 0...60) {
                Text(verbatim: "Minimum interval \(Int(model.configuration.metadata.minimumIntervalSeconds))s").editableControl()
            }
            Toggle("HTTP API", isOn: $model.configuration.metadata.httpEnabled)
            TextField("Bind host", text: $model.configuration.metadata.httpBindHost)
                .editableControl()
            PortField(value: $model.configuration.metadata.httpPort, minimum: 1024)
            TextField("Bearer token (empty = open on localhost)", text: $model.configuration.metadata.httpToken)
                .editableControl()
            Toggle("Watch a song file", isOn: $model.configuration.metadata.watchFileEnabled)
            TextField("Song file path", text: $model.configuration.metadata.watchFilePath)
                .editableControl()
            Picker("Use", selection: $model.configuration.metadata.watchFileSelection) {
                Text("Whole file").tag(SongFileSelection.entireFile)
                Text("First line").tag(SongFileSelection.firstLine)
                Text("Last line").tag(SongFileSelection.lastLine)
            }
            #if os(macOS)
            Toggle("Apple Music now playing", isOn: $model.configuration.metadata.appleMusicEnabled)
            Toggle("Spotify now playing", isOn: $model.configuration.metadata.spotifyEnabled)
            #endif
            Text("POST /metadata with JSON {\"artist\",\"title\",\"album\",\"artwork_url\"}. GET /nowplaying. AzuraCast live metadata is pushed to the DJ harbor: GET /admin/metadata?mode=updinfo&mount=/&song=… with the DJ login. A failed update is logged and does not drop the stream.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onChange(of: model.configuration.metadata.httpPort) { _ in model.persist() }
        .onChange(of: model.configuration.metadata.template.encoding) { _ in model.persist() }
        .onChange(of: model.configuration.metadata.watchFileEnabled) { _ in model.persist() }
        .onChange(of: model.configuration.metadata.minimumIntervalSeconds) { _ in model.persist() }
    }

    private var recording: some View {
        Group {
            Toggle("Start recording when connected", isOn: $model.configuration.recording.autoStartOnConnect)
            Toggle("Stop recording on disconnect", isOn: $model.configuration.recording.stopOnDisconnect)
            TextField("Folder", text: $model.configuration.recording.directory)
                .editableControl()
            TextField("Filename", text: $model.configuration.recording.filenamePattern)
                .editableControl()
            Picker("Format", selection: $model.configuration.recording.format) {
                Text("Encoded stream").tag(RecordingFormat.encodedStream)
                Text("WAV").tag(RecordingFormat.wav)
                Text("Both").tag(RecordingFormat.both)
            }
            Stepper(value: $model.configuration.recording.splitSeconds, in: 0...86400, step: 60) {
                Text(verbatim: "Split every \(Int(model.configuration.recording.splitSeconds))s (0 = off)").editableControl()
            }
            Text("Tokens: {station} {date} {time} {year} {month} {day} {hour} {minute} {second} {codec} {bitrate} and %Y %m %d %H %M %S.")
                .font(.caption)
                .foregroundStyle(.secondary)
            #if os(macOS)
            Button("Choose folder…") { chooseFolder() }
            #endif
        }
        .onChange(of: model.configuration.recording.autoStartOnConnect) { _ in model.persist() }
        .onChange(of: model.configuration.recording.directory) { _ in model.persist() }
        .onChange(of: model.configuration.recording.filenamePattern) { _ in model.persist() }
        .onChange(of: model.configuration.recording.format) { _ in model.persist() }
    }

    private var signal: some View {
        Group {
            Toggle("Silence disconnect", isOn: $model.configuration.silence.enabled)
            HStack {
                Text("Silence duration (seconds)")
                TextField("Seconds", value: $model.configuration.silence.durationSeconds, format: FloatingPointFormatStyle<Double>.number.grouping(.never))
                    .editableControl()
                    .frame(width: 80)
            }
            HStack {
                Text("Silence threshold (dBFS)")
                TextField("dBFS", value: $model.configuration.silence.thresholdDBFS, format: FloatingPointFormatStyle<Double>.number.grouping(.never))
                    .editableControl()
                    .frame(width: 80)
            }
            Text("Default is on, 300 seconds, −50 dBFS. The main window counts down while the input is quiet. Disconnecting for silence does not auto-reconnect. With OBS sync on, the next OBS start is what goes live again, and auto-start on signal does not run.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Auto-reconnect after a drop", isOn: $model.configuration.connection.autoReconnect)
            Stepper(value: $model.configuration.connection.reconnectIntervalSeconds, in: 1...120) {
                Text(verbatim: "Retry every \(Int(model.configuration.connection.reconnectIntervalSeconds))s").editableControl()
            }
            Toggle("Auto-start when signal returns", isOn: $model.configuration.autoStart.enabled)
            Stepper(value: $model.configuration.autoStart.holdSeconds, in: 0...30) {
                Text(verbatim: "Signal must hold \(Int(model.configuration.autoStart.holdSeconds))s").editableControl()
            }
            HStack {
                Text("Auto-start threshold")
                TextField("dBFS", value: $model.configuration.autoStart.thresholdDBFS, format: FloatingPointFormatStyle<Double>.number.grouping(.never))
                    .editableControl()
                    .frame(width: 80)
            }
            Text("After you press Disconnect, auto-start waits until the level falls below the threshold so a hot mic does not immediately reconnect.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onChange(of: model.configuration.silence.enabled) { _ in model.persist() }
        .onChange(of: model.configuration.silence.durationSeconds) { _ in model.persist() }
        .onChange(of: model.configuration.silence.thresholdDBFS) { _ in model.persist() }
        .onChange(of: model.configuration.connection.autoReconnect) { _ in model.persist() }
        .onChange(of: model.configuration.autoStart.enabled) { _ in model.persist() }
    }

    #if os(macOS)
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            model.configuration.recording.directory = url.path
            model.persist()
        }
    }
    #endif
}

/// Writable fields for one server row. Keeps the Form from copying the whole array on every keystroke helper.
@MainActor
struct ServerFieldBinding {
    var model: BroadcastModel
    var id: UUID

    private var index: Int? { model.configuration.servers.firstIndex { $0.id == id } }

    var name: Binding<String> { field(\.name) }
    var host: Binding<String> { field(\.host) }
    var mount: Binding<String> { field(\.mount) }
    var username: Binding<String> { field(\.username) }
    var adminUser: Binding<String> { field(\.adminUsername) }
    var nowPlaying: Binding<String> { field(\.publicNowPlayingURL) }
    var port: Binding<Int> { field(\.port) }
    var sid: Binding<Int> { field(\.shoutcastStreamID) }
    var useTLS: Binding<Bool> { field(\.useTLS) }
    var kind: Binding<ServerKind> { field(\.kind) }
    var method: Binding<SourceMethod> { field(\.sourceMethod) }
    var metaAuth: Binding<MetadataAuthMode> { field(\.metadataAuth) }

    private func field<T>(_ keyPath: WritableKeyPath<ServerProfile, T>) -> Binding<T> {
        Binding(
            get: {
                guard let index = model.configuration.servers.firstIndex(where: { $0.id == id }) else {
                    return ServerProfile(name: "", kind: .icecast, host: "", port: 8000)[keyPath: keyPath]
                }
                return model.configuration.servers[index][keyPath: keyPath]
            },
            set: { newValue in
                guard let index = model.configuration.servers.firstIndex(where: { $0.id == id }) else { return }
                model.configuration.servers[index][keyPath: keyPath] = newValue
                model.persist()
            }
        )
    }
}


struct ImportExportButtons: View {
    @EnvironmentObject private var model: BroadcastModel
    @State private var importer = false
    @State private var includeSecrets = false

    var body: some View {
        Toggle("Include passwords in the export", isOn: $includeSecrets)
        Button("Import settings or .buttrc…") { importer = true }
        Button("Export settings…") { export() }
            .fileImporter(isPresented: $importer, allowedContentTypes: [.json, .plainText, .data]) { result in
                if case .success(let url) = result {
                    _ = url.startAccessingSecurityScopedResource()
                    model.importSettings(from: url)
                    url.stopAccessingSecurityScopedResource()
                }
            }
    }

    private func export() {
        #if os(macOS)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "butter-settings.json"
        if panel.runModal() == .OK, let url = panel.url {
            model.exportSettings(to: url, includeSecrets: includeSecrets)
        }
        #else
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("butter-settings.json")
        model.exportSettings(to: url, includeSecrets: includeSecrets)
        model.statusMessage = "Wrote \(url.path)"
        #endif
    }
}

#if os(macOS)
/// "Use OBS audio" and "Turn off OBS monitoring", with the echo warning and the result line.
/// Shown on the Audio page and the OBS page. It observes the main model only; the result
/// line changes when a button is pressed, never on a meter tick.
struct OBSAudioControls: View {
    @EnvironmentObject private var model: BroadcastModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button("Use OBS audio") { model.useOBSAudio() }
                    .disabled(model.obsAudioBusy)
                Button("Turn off OBS monitoring") { model.turnOffOBSMonitoring() }
                    .disabled(model.obsAudioBusy || model.obsMonitoredInputs.isEmpty)
            }
            Text("Use OBS audio sets unmuted microphones, mixers and audio capture sources in OBS to Monitor and Output, then captures the OBS app. You must be able to hear OBS's monitoring on this Mac: in OBS, open Settings → Audio → Advanced and set Monitoring Device to the output you listen on.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Warning: if OBS also captures desktop or system audio (for example macOS Screen Capture with audio, or a Desktop Audio source), monitoring can create an echo loop. In that case, mute that source in OBS, or use System audio instead.")
                .font(.caption)
                .foregroundStyle(.orange)
            if !model.obsAudioMessage.isEmpty {
                Text(model.obsAudioMessage)
                    .font(.callout)
            }
        }
        .padding(.vertical, 4)
    }
}
#endif
