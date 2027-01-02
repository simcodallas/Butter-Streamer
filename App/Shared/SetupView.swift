import SwiftUI
import AVFoundation
import StreamingCore
#if os(macOS)
import AppKit
import CoreGraphics
#endif

@MainActor
final class PermissionStatus: ObservableObject {
    @Published private(set) var screen = false
    @Published private(set) var microphone: AVAuthorizationStatus = .notDetermined
    private var pollTask: Task<Void, Never>?

    func refresh() {
        #if os(macOS)
        let s = CGPreflightScreenCaptureAccess()
        if s != screen {
            screen = s
        }
        #endif
        let m = AVCaptureDevice.authorizationStatus(for: .audio)
        if m != microphone { microphone = m }
    }

    func start() {
        refresh()
        pollTask?.cancel()
        pollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { break }
                self.refresh()
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }
}

struct SetupView: View {
    @EnvironmentObject private var model: BroadcastModel
    @StateObject private var permissions = PermissionStatus()
    @FocusState private var passwordFocused: Bool
    @ObservedObject private var nav = AppNavigation.shared
    @State private var importer = false
    @State private var choosingApp = false

    private var usesScreen: Bool {
        model.configuration.audio.mode == .systemAudio || model.configuration.audio.mode == .applicationAudio
    }

    private var audioReady: Bool {
        switch model.configuration.audio.mode {
        case .applicationAudio:
            return !(model.configuration.audio.applicationBundleID ?? "").isEmpty
        case .systemAudio, .device:
            return true
        case .testTone:
            return false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Set up Butter Streamer").font(.title.bold())
                    Text("A few steps and you're ready to go on air.").foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(20)
            Form {
                Section("Quick start") {
                    HStack {
                        Button("Use Rocket Radio preset") {
                            model.loadPreset(ButterPreset.rocketRadioID)
                            choosingApp = false
                        }
                        .disabled(!model.isIdle)
                        Button("Import preset…") { importer = true }
                            .disabled(!model.isIdle)
                    }
                    if !model.presetMessage.isEmpty {
                        Text(model.presetMessage).font(.caption).foregroundStyle(.secondary)
                    }
                    if model.snapshot.authenticationFailure != nil {
                        AuthenticationFailureBanner()
                    }
                }

                Section {
                    step("Audio source", done: audioReady, detail: audioDescription)
                    audioChoices
                }

                #if os(macOS)
                Section {
                    step("Screen & System Audio Recording", done: permissions.screen,
                         detail: permissions.screen ? "Allowed" : (usesScreen ? "Needed to capture system audio or an app" : "Not needed for the current audio source"),
                         optional: !usesScreen)
                    if !permissions.screen {
                        HStack {
                            Button("Allow Screen & System Audio Recording") {
                                _ = CGRequestScreenCaptureAccess()
                                permissions.refresh()
                            }
                            Button("Open System Settings") {
                                openURL("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
                            }
                        }
                        Text("After you allow it, click Quit & Reopen. Until Butter is quit and reopened, the app list stays empty and the meters stay at -120.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                #endif

                if model.configuration.audio.mode == .device {
                    Section {
                        step("Microphone", done: permissions.microphone == .authorized,
                             detail: permissions.microphone == .authorized ? "Allowed" : "Needed for an input device")
                        if permissions.microphone != .authorized {
                            HStack {
                                if permissions.microphone == .notDetermined {
                                    Button("Allow Microphone") {
                                        AVCaptureDevice.requestAccess(for: .audio) { _ in
                                            Task { @MainActor in
                                                permissions.refresh()
                                                model.restartCapture()
                                            }
                                        }
                                    }
                                }
                                Button("Open Microphone Settings") {
                                    #if os(macOS)
                                    openURL("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
                                    #else
                                    if let url = URL(string: UIApplication.openSettingsURLString) {
                                        UIApplication.shared.open(url)
                                    }
                                    #endif
                                }
                            }
                        }
                    }
                }

                Section {
                    step("Station and password",
                         done: model.configuration.selectedServer != nil && model.passwordIsStored && model.snapshot.authenticationFailure == nil,
                         detail: stationDescription)
                    if !model.configuration.servers.isEmpty {
                        Picker("Station", selection: Binding(
                            get: { model.configuration.selectedServer?.id ?? model.configuration.servers[0].id },
                            set: { id in
                                model.passwordDraft = ""
                                model.selectServer(id: id)
                            }
                        )) {
                            ForEach(model.configuration.servers) { server in
                                Text(verbatim: "\(server.name) (\(String(server.port)))").tag(server.id)
                            }
                        }
                        .disabled(!model.isIdle)
                        HStack {
                            SecureField("DJ or source password", text: $model.passwordDraft)
                                .editableControl()
                                .focused($passwordFocused)
                                .onSubmit { savePassword() }
                            Button("Save to Keychain") { savePassword() }
                                .disabled(model.passwordDraft.isEmpty)
                        }
                    }
                    Button("Open Servers") { leave(to: .servers) }
                }

                Section {
                    step("OBS connection", done: model.obsStatus == .connected,
                         detail: model.obsStatusTitle, optional: !model.configuration.obs.enabled)
                    Toggle("Follow OBS", isOn: Binding(
                        get: { model.configuration.obs.enabled },
                        set: { model.configuration.obs.enabled = $0; model.persist() }
                    ))
                    OBSDetectionControls()
                    Button("Open OBS settings") { leave(to: .obs) }
                }
            }
            .formStyle(.grouped)

            Divider()
            HStack {
                #if os(macOS)
                Button("Quit & Reopen") { relaunch() }
                #endif
                Spacer()
                Button("Done") { finish() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(16)
        }
        #if os(macOS)
        .frame(minWidth: 620, idealWidth: 680, minHeight: 600, idealHeight: 680)
        #endif
        .onAppear {
            permissions.refresh()
            permissions.start()
            model.refreshDevices()
            model.refreshPasswordFlag()

            if nav.passwordFocusRequest > 0 && model.snapshot.authenticationFailure != nil {
                passwordFocused = true
            }
        }
        #if os(macOS)
        .task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            model.offerOBSSavedConnection(automatic: true)
        }
        #endif
        .onDisappear {
            permissions.stop()
            UserDefaults.standard.set(true, forKey: "ButterSetupCompleted")
            model.refreshAudioApps()
            startCaptureIfNeeded()
        }
        .onChange(of: permissions.screen) { allowed in
            if allowed { startCaptureIfNeeded() }
        }
        .onChange(of: nav.passwordFocusRequest) { _ in
            passwordFocused = true
            nav.passwordFocusPending = false
        }
        .fileImporter(isPresented: $importer, allowedContentTypes: [.butterPreset, .json]) { result in
            if case .success(let url) = result { model.importPreset(from: url) }
        }
        .modifier(PresetAlerts(inSetup: true))
    }

    private var stationDescription: String {
        guard let server = model.configuration.selectedServer else { return "Add a station on the Servers page" }
        let password = model.passwordIsStored ? "password saved in Keychain" : "enter your password"
        return "\(server.name), \(server.host):\(String(server.port)) — \(password)"
    }

    private var audioDescription: String {
        switch model.configuration.audio.mode {
        case .systemAudio: return "System audio — everything this Mac plays, except Butter Streamer"
        case .device: return "Input device"
        case .testTone: return "Test tone"
        case .applicationAudio:
            let name = model.configuration.audio.applicationName ?? model.configuration.audio.applicationBundleID ?? ""
            return name.isEmpty ? "Choose an application" : "Application: \(name)"
        }
    }

    private func savePassword() {
        model.saveSetupPasswords()
    }

    private func startCaptureIfNeeded() {
        model.startCaptureAfterSetup()
    }

    private func setMode(_ mode: AudioInputMode) {
        choosingApp = mode == .applicationAudio
        model.configuration.audio.mode = mode
        model.persist()
        model.refreshDevices()
        #if os(macOS)
        if ScreenAudioCatalog.authorized { model.refreshAudioApps() }
        #endif
    }

    @ViewBuilder
    private var audioChoices: some View {
        HStack {
            #if os(macOS)
            choice("System audio", selected: model.configuration.audio.mode == .systemAudio) { setMode(.systemAudio) }
            choice("OBS", selected: !choosingApp && model.configuration.audio.mode == .applicationAudio
                   && model.configuration.audio.applicationBundleID == BroadcastModel.obsAudioBundleID) {
                choosingApp = false
                if model.obsStatus == .connected {
                    model.useOBSAudio()
                } else {
                    model.configuration.audio.mode = .applicationAudio
                    model.configuration.audio.applicationBundleID = BroadcastModel.obsAudioBundleID
                    model.configuration.audio.applicationName = "OBS"
                    model.persist()
                }
            }
            choice("An app", selected: choosingApp || (model.configuration.audio.mode == .applicationAudio
                   && model.configuration.audio.applicationBundleID != BroadcastModel.obsAudioBundleID)) {
                if model.configuration.audio.applicationBundleID == BroadcastModel.obsAudioBundleID {
                    model.configuration.audio.applicationBundleID = nil
                    model.configuration.audio.applicationName = nil
                }
                setMode(.applicationAudio)
            }
            #endif
            choice("Input device", selected: model.configuration.audio.mode == .device) { setMode(.device) }
        }
        #if os(macOS)
        if model.configuration.audio.mode == .applicationAudio &&
            (choosingApp || model.configuration.audio.applicationBundleID != BroadcastModel.obsAudioBundleID) {
            Picker("Application", selection: Binding(
                get: { model.configuration.audio.applicationBundleID ?? "" },
                set: { id in
                    model.configuration.audio.applicationBundleID = id.isEmpty ? nil : id
                    model.configuration.audio.applicationName = model.audioApps.first { $0.bundleID == id }?.name
                    model.persist()
                }
            )) {
                Text("Choose…").tag("")
                ForEach(model.audioApps, id: \.bundleID) { app in
                    Text(app.name).tag(app.bundleID)
                }
            }
            Button("Refresh applications") { model.refreshAudioApps() }
        }
        if !model.obsAudioMessage.isEmpty && model.configuration.audio.mode == .applicationAudio {
            Text(model.obsAudioMessage).font(.caption).foregroundStyle(.secondary)
        }
        #endif
        if model.configuration.audio.mode == .device {
            Picker("Device", selection: Binding(
                get: { model.configuration.audio.deviceID },
                set: { model.configuration.audio.deviceID = $0; model.persist() }
            )) {
                ForEach(model.devices) { device in
                    Text(device.name).tag(device.id)
                }
            }
        }
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                Text(title)
            }
        }
        .tint(Color(red: 0.93, green: 0.68, blue: 0.18))
    }

    private func step(_ title: String, done: Bool, detail: String, optional: Bool = false) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle")
                .foregroundColor(done ? .green : .secondary)
                .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                Text(title + (optional ? " (optional)" : "")).font(.headline)
                Text(verbatim: detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func finish() {
        UserDefaults.standard.set(true, forKey: "ButterSetupCompleted")
        nav.showSetup = false
    }

    private func leave(to section: AppSection) {
        finish()
        nav.open(section)
    }

    #if os(macOS)
    private func openURL(_ string: String) {
        if let url = URL(string: string) { NSWorkspace.shared.open(url) }
    }

    private func relaunch() {
        if !model.isIdle || model.snapshot.recording {
            nav.inform("Disconnect and stop recording before reopening Butter Streamer.")
            return
        }
        model.persist()
        UserDefaults.standard.set(true, forKey: "ButterSetupCompleted")
        // Show the checklist again after reopening so the DJ can finish setup.
        UserDefaults.standard.set(true, forKey: "ButterReopenSetup")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c",
            "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open -n \"$2\"",
            "butter-relaunch",
            String(ProcessInfo.processInfo.processIdentifier),
            Bundle.main.bundleURL.path,
        ]
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            nav.inform("Could not reopen automatically. Quit Butter Streamer and open it again.")
        }
    }
    #endif
}

struct OBSDetectionControls: View {
    @EnvironmentObject private var model: BroadcastModel

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                if BroadcastModel.isSandboxed {
                    Button("Choose OBS settings file…") { model.chooseOBSConfigFile() }
                } else {
                    Button("Use OBS's saved connection…") { model.offerOBSSavedConnection() }
                    Button("Choose file…") { model.chooseOBSConfigFile() }
                }
            }
            if !model.obsDetectionMessage.isEmpty {
                Text(model.obsDetectionMessage).font(.caption).foregroundStyle(.secondary)
            }
        }
        #endif
    }
}
