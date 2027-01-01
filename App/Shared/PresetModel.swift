import Foundation
import SwiftUI
import Combine
import StreamingCore
#if os(macOS)
import AppKit
import Security
#endif

/// Navigation and window-level presentation. Separate from BroadcastModel so the
/// sidebar does not redraw when the broadcast state changes.
@MainActor
final class AppNavigation: ObservableObject {
    static let shared = AppNavigation()
    @Published var showSetup = false
    @Published var showExport = false
    @Published var exportPreset: ButterPreset?
    @Published var passwordFocusRequest = 0
    var passwordFocusPending = false
    private var pendingFiles: [URL] = []
    private weak var fileModel: BroadcastModel?

    func attach(_ model: BroadcastModel) {
        fileModel = model
        let files = pendingFiles
        pendingFiles = []
        for url in files { model.importPreset(from: url) }
    }

    func receiveFile(_ url: URL) {
        // Avoid delivering the same open event twice in rapid succession.
        let now = Date()
        if lastFile == url && now.timeIntervalSince(lastFileDate) < 1 { return }
        lastFile = url
        lastFileDate = now
        if let model = fileModel {
            model.importPreset(from: url)
        } else {
            pendingFiles.append(url)
        }
    }
    private var lastFile: URL?
    private var lastFileDate = Date.distantPast
    @Published var requestedSection: AppSection?
    @Published var navigationRequest = 0
    @Published var notice = ""
    @Published var showNotice = false
    @Published var pendingOBS: OBSSavedConnection?
    @Published var askOBS = false

    func open(_ section: AppSection) {
        requestedSection = section
        navigationRequest += 1
    }

    func openPassword(stationID: UUID? = nil, model: BroadcastModel) {
        if let id = stationID, model.configuration.selectedServer?.id != id,
           model.configuration.servers.contains(where: { $0.id == id }) {
            // Do not interrupt a live connection just to show a field.
            if case .idle = model.snapshot.phase { model.selectServer(id: id) }
        }
        // Keep the setup sheet open if the user clicked the password link there.
        if !showSetup { open(.servers) }
        passwordFocusPending = true
        passwordFocusRequest += 1
    }

    func inform(_ message: String) {
        notice = message
        showNotice = true
    }
}

extension BroadcastModel {
    var isIdle: Bool {
        if case .idle = snapshot.phase { return true }
        return false
    }

    func reloadPresets() {
        let url = presetsURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            presets = try JSONDecoder().decode(PresetLibrary.self, from: Data(contentsOf: url))
            presetsLoadFailed = false
        } catch {
            presetsLoadFailed = true
            presetMessage = "Could not read saved presets: \(error.localizedDescription)"
        }
    }

    private var presetsURL: URL {
        SettingsFile.url().deletingLastPathComponent().appendingPathComponent("presets.json")
    }

    @discardableResult
    private func changePresets(_ change: (inout PresetLibrary) throws -> Void) -> Bool {
        do {
            if presetsLoadFailed {
                throw PresetError("Saved presets could not be read, so Butter will not overwrite them.")
            }
            var next = presets
            try change(&next)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(next).write(to: presetsURL, options: .atomic)
            presets = next
            return true
        } catch {
            presetMessage = error.localizedDescription
            return false
        }
    }

    var allPresets: [ButterPreset] {
        [ButterPreset.rocketRadio(current: configuration)] + presets.presets
    }

    func preset(id: UUID) -> ButterPreset? {
        if id == ButterPreset.rocketRadioID { return ButterPreset.rocketRadio(current: configuration) }
        return presets.presets.first { $0.id == id }
    }

    func saveCurrentPreset(name: String) {
        if changePresets({ _ = try $0.save(name: name, configuration: configuration) }) {
            presetMessage = "Saved preset \"\(name.trimmingCharacters(in: .whitespacesAndNewlines))\"."
        }
    }

    func renamePreset(_ id: UUID, to name: String) {
        if changePresets({ try $0.rename(id: id, to: name) }) {
            presetMessage = "Renamed preset."
        }
    }

    func deletePreset(_ id: UUID) {
        if changePresets({ try $0.delete(id: id) }) {
            presetMessage = "Deleted preset."
        }
    }

    private func canLoadPreset() -> Bool {
        if !isIdle {
            presetMessage = "Disconnect before loading or importing a preset."
            return false
        }
        if snapshot.recording {
            presetMessage = "Stop recording before loading or importing a preset."
            return false
        }
        return true
    }

    func loadPreset(_ id: UUID) {
        guard canLoadPreset(), let p = preset(id: id) else { return }
        do {
            try applyPreset(p)
            presetMessage = "Loaded \"\(p.name)\"."
        } catch {
            presetMessage = error.localizedDescription
        }
    }

    private func applyPreset(_ preset: ButterPreset, imported: Bool = false) throws {
        try preset.validate()
        var config = preset.configuration
        // Preserve this Mac's metadata token unless the shared file includes one.
        config.metadata.httpToken = configuration.metadata.httpToken
        if let token = preset.passwords[ButterPreset.metadataTokenAccount], !token.isEmpty {
            config.metadata.httpToken = token
        }
        if imported {
            copyMissingStationPasswords(to: &config, supplied: preset.passwords)
        }
        for (account, password) in preset.passwords where account != ButterPreset.metadataTokenAccount {
            if !password.isEmpty {
                try secrets.setPassword(password, account: account)
            }
        }
        #if os(iOS)
        if config.audio.mode == .systemAudio || config.audio.mode == .applicationAudio {
            config.audio.mode = .device
            presetMessage = "This preset uses Mac audio capture. iPhone and iPad use the input device."
        }
        #endif
        configuration = config
        passwordDraft = ""
        adminPasswordDraft = ""
        obsPasswordDraft = ""
        engine.clearAuthenticationFailure()
        persist()
        refreshPasswordFlag()
        publish(engine.snapshot())
    }

    /// A shared preset may give the same station a different id. Reuse the local
    /// password for that station when the file itself has no password.
    private func copyMissingStationPasswords(to config: inout AppConfiguration, supplied: [String: String]) {
        for server in config.servers {
            guard let existing = configuration.servers.first(where: {
                $0.id != server.id && $0.host.lowercased() == server.host.lowercased()
                    && $0.username == server.username
                    && ($0.name.lowercased() == server.name.lowercased() || ($0.port == server.port && $0.mount == server.mount))
            }) else { continue }
            let pairs = [(server.secretAccount, existing.secretAccount),
                         (server.adminSecretAccount, existing.adminSecretAccount)]
            for (target, source) in pairs {
                if let p = supplied[target], !p.isEmpty { continue }
                if (secrets.password(account: target) ?? "").isEmpty,
                   let p = secrets.password(account: source), !p.isEmpty {
                    try? secrets.setPassword(p, account: target)
                }
            }
        }
    }

    func importPreset(from url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard canLoadPreset() else {
            AppNavigation.shared.inform(presetMessage)
            return
        }
        do {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            guard size <= 5_000_000 else { throw PresetError("This preset file is too large.") }
            let imported = try ButterPreset.decode(Data(contentsOf: url))
            var saved: ButterPreset?
            guard changePresets({ saved = try $0.addImported(imported) }), var saved else {
                throw PresetError(presetMessage)
            }
            // Passwords go straight to the Keychain, never into the local preset list.
            saved.passwords = imported.passwords
            do {
                try applyPreset(saved)
            } catch {
                presetMessage = "Saved the imported preset, but could not load it: \(error.localizedDescription)"
                AppNavigation.shared.inform(presetMessage)
                return
            }
            let included = imported.passwords.values.contains { !$0.isEmpty }
            presetMessage = "Imported and loaded \"\(saved.name)\"." + (included ? " Passwords were saved in the Keychain." : "")
            statusMessage = presetMessage
        } catch {
            presetMessage = error.localizedDescription
            AppNavigation.shared.inform(presetMessage)
        }
    }

    func presetExportData(_ preset: ButterPreset, includePasswords: Bool) throws -> Data {
        var output = preset
        output.passwords = [:]
        output.configuration.metadata.httpToken = ""
        if includePasswords && !preset.isBuiltIn {
            for account in ButterPreset.secretAccounts(for: preset.configuration) {
                if account == ButterPreset.metadataTokenAccount {
                    if !configuration.metadata.httpToken.isEmpty {
                        output.passwords[account] = configuration.metadata.httpToken
                    }
                } else if let password = secrets.password(account: account), !password.isEmpty {
                    output.passwords[account] = password
                }
            }
        }
        return try output.encoded()
    }

    func currentSettingsAsPreset(name: String = "Current settings") -> ButterPreset {
        ButterPreset(name: name, configuration: configuration)
    }

    func saveSetupPasswords() {
        // Share a newly entered DJ password across matching Rocket Radio stations
        // that do not have a password yet.
        guard let server = configuration.selectedServer else { return }
        let entered = passwordDraft
        guard !entered.isEmpty else {
            presetMessage = "Enter the station password first."
            statusMessage = presetMessage
            return
        }
        do {
            try secrets.setPassword(entered, account: server.secretAccount)
            if server.kind == .azuraCast && server.host.lowercased() == RocketRadioStation.hostName {
                for other in configuration.servers where other.id != server.id
                    && other.kind == .azuraCast
                    && other.host.lowercased() == server.host.lowercased()
                    && other.username == server.username {
                    if (secrets.password(account: other.secretAccount) ?? "").isEmpty {
                        try secrets.setPassword(entered, account: other.secretAccount)
                    }
                }
            }
            passwordDraft = ""
            refreshPasswordFlag()
            engine.clearAuthenticationFailure()
            publish(engine.snapshot())
            statusMessage = "Password saved in the Keychain."
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    // MARK: OBS saved connection

    #if os(macOS)
    static var isSandboxed: Bool {
        if ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil { return true }
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.security.app-sandbox" as CFString, nil)
        return (value as? Bool) ?? false
    }

    static var obsConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/obs-studio/plugin_config/obs-websocket/config.json")
    }

    /// Offers to read OBS's connection. The file is read only after the user agrees.
    func offerOBSSavedConnection(automatic: Bool = false) {
        let nav = AppNavigation.shared
        if Self.isSandboxed {
            if !automatic { chooseOBSConfigFile() }
            return
        }
        guard FileManager.default.fileExists(atPath: Self.obsConfigURL.path) else {
            if !automatic {
                obsDetectionMessage = "OBS connection settings were not found. Open OBS and enable Tools → WebSocket Server Settings, then try again, or choose the config.json file."
            }
            return
        }
        if automatic {
            let key = "ButterAskedOBSSavedConnection"
            if UserDefaults.standard.bool(forKey: key) { return }
            // Existing users who already have an OBS password do not need another prompt.
            if obsPasswordIsStored { return }
            UserDefaults.standard.set(true, forKey: key)
        }
        nav.askOBS = true
    }

    func useOBSConfig(at url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let saved = try OBSSavedConnection.parse(Data(contentsOf: url))
            if saved.authRequired {
                if !saved.password.isEmpty {
                    try secrets.setPassword(saved.password, account: OBSSyncSettings.passwordAccount)
                } else {
                    throw PresetError("OBS requires a password, but its settings do not contain one.")
                }
            } else {
                try secrets.deletePassword(account: OBSSyncSettings.passwordAccount)
            }
            configuration.obs.host = "127.0.0.1"
            configuration.obs.port = saved.port
            // Keep the DJ's choice of what to follow; enable sync so the connection starts.
            configuration.obs.enabled = true
            obsPasswordDraft = ""
            persist()
            obsDetectionMessage = saved.serverEnabled
                ? "Using OBS's saved connection on port \(String(saved.port))."
                : "Saved OBS port \(String(saved.port)). Turn on the server in OBS → Tools → WebSocket Server Settings."
        } catch {
            obsDetectionMessage = "Could not use OBS's settings: \(error.localizedDescription)"
        }
    }

    func chooseOBSConfigFile() {
        let panel = NSOpenPanel()
        panel.title = "Choose OBS WebSocket config.json"
        panel.message = "Choose Library/Application Support/obs-studio/plugin_config/obs-websocket/config.json"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let url = panel.url {
            // Choosing the file is consent to use its connection.
            useOBSConfig(at: url)
        }
    }
    #endif
}
