import SwiftUI
import UniformTypeIdentifiers
import StreamingCore
#if os(macOS)
import AppKit
#endif

extension UTType {
    static let butterPreset = UTType(exportedAs: "com.butterstreamer.preset", conformingTo: .json)
}

struct PortField: View {
    @Binding var value: Int
    var minimum: Int = 1
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text("Port")
                TextField("Port", text: Binding(
                    get: { text },
                    set: { next in
                        text = String(next.filter { $0 >= "0" && $0 <= "9" }.prefix(5))
                        if valid(text), let n = Int(text), n != value {
                            value = n
                        }
                    }
                ))
                .editableControl()
                .frame(maxWidth: 110)
                .focused($focused)
                #if os(iOS)
                .keyboardType(.numberPad)
                #endif
                .onSubmit { commit() }
            }
            if focused && !valid(text) {
                Text(verbatim: "Enter a number from \(minimum) to 65535.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .onAppear { text = String(value) }
        .onChange(of: focused) { isFocused in
            if !isFocused { commit() }
        }
        .onChange(of: value) { next in
            if !focused { text = String(next) }
        }
        .onDisappear { if focused { commit() } }
    }

    private func valid(_ s: String) -> Bool {
        guard let n = Int(s) else { return false }
        return (minimum...65535).contains(n)
    }

    private func commit() {
        if valid(text), let n = Int(text), n != value {
            value = n
        }
        text = String(value)
    }
}

struct AuthenticationFailureBanner: View {
    @EnvironmentObject private var model: BroadcastModel

    var body: some View {
        if let failure = model.snapshot.authenticationFailure {
            VStack(alignment: .leading, spacing: 5) {
                Label(failure.message, systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.red)
                if failure.passwordUnreadable {
                    Text("No readable password was found in the Keychain. Save the password again.")
                        .font(.caption)
                }
                Button("Edit password for \(failure.station)") {
                    AppNavigation.shared.openPassword(stationID: failure.serverID, model: model)
                }
                .buttonStyle(.linkCompatible)
            }
            .padding(.vertical, 4)
        }
    }
}

struct LinkCompatibleButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(action: configuration.trigger) {
            configuration.label.underline().foregroundColor(.accentColor)
        }
        .buttonStyle(.plain)
    }
}

extension PrimitiveButtonStyle where Self == LinkCompatibleButtonStyle {
    static var linkCompatible: LinkCompatibleButtonStyle { LinkCompatibleButtonStyle() }
}

struct PresetsPage: View {
    @EnvironmentObject private var model: BroadcastModel
    @State private var newName = ""
    @State private var importer = false
    @State private var renaming: ButterPreset?
    @State private var renameText = ""
    @State private var showRename = false
    @State private var deleting: ButterPreset?
    @State private var showDelete = false

    var body: some View {
        Form {
            Section("Save current configuration") {
                TextField("Preset name", text: $newName)
                    .editableControl()
                Button("Save as preset") {
                    model.saveCurrentPreset(name: newName)
                    if model.presetMessage.hasPrefix("Saved preset") { newName = "" }
                }
                .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Export current configuration…") {
                    AppNavigation.shared.exportPreset = model.currentSettingsAsPreset()
                    AppNavigation.shared.showExport = true
                }
            }
            Section("Presets") {
                ForEach(model.allPresets) { preset in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(preset.name).font(.headline)
                            if preset.isBuiltIn {
                                Text("Built-in").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Text(preset.configuration.servers.map { "\($0.name) \(String($0.port))" }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        HStack {
                            Button("Load") { model.loadPreset(preset.id) }
                                .disabled(!model.isIdle)
                            Button("Export…") {
                                AppNavigation.shared.exportPreset = preset
                                AppNavigation.shared.showExport = true
                            }
                            if !preset.isBuiltIn {
                                Button("Rename…") {
                                    renaming = preset
                                    renameText = preset.name
                                    showRename = true
                                }
                                Button("Delete", role: .destructive) {
                                    deleting = preset
                                    showDelete = true
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            Section("Share") {
                Button("Import preset…") { importer = true }
                    .disabled(!model.isIdle)
                Text("You can also double-click a .butterpreset file or drag it onto Butter Streamer. Importing saves the preset and loads it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !model.isIdle {
                Text("Disconnect before loading or importing a preset.").foregroundStyle(.secondary)
            }
            if !model.presetMessage.isEmpty {
                Text(model.presetMessage)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Presets")
        .padding()
        .fileImporter(isPresented: $importer, allowedContentTypes: [.butterPreset, .json]) { result in
            if case .success(let url) = result { model.importPreset(from: url) }
        }
        .alert("Rename preset", isPresented: $showRename) {
            TextField("Preset name", text: $renameText)
            Button("Rename") {
                if let p = renaming { model.renamePreset(p.id, to: renameText) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete preset?", isPresented: $showDelete) {
            Button("Delete", role: .destructive) {
                if let p = deleting { model.deletePreset(p.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Delete \"\(deleting?.name ?? "this preset")\"? Your current settings will stay as they are.")
        }
    }
}

struct PresetFileDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.butterPreset] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct PresetExportView: View {
    @EnvironmentObject private var model: BroadcastModel
    @Environment(\.dismiss) private var dismiss
    let preset: ButterPreset
    @State private var includePasswords = false
    @State private var error = ""
    #if os(iOS)
    @State private var exporting = false
    @State private var document = PresetFileDocument(data: Data())
    #endif

    private var filename: String {
        let clean = preset.name.components(separatedBy: CharacterSet(charactersIn: "/:\\\\")).joined(separator: "-")
        return (clean.isEmpty ? "Butter" : clean) + ".butterpreset"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export \(preset.name)").font(.title2.bold())
            if preset.isBuiltIn {
                Text("The built-in Rocket Radio preset never includes passwords.")
            } else {
                Toggle("Include passwords", isOn: $includePasswords)
                if includePasswords {
                    Label("Warning: this file will contain your saved station, OBS, and metadata passwords in plain text. Anyone who gets the file can use them. Share it only with someone you trust, over a private channel.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("Passwords stay in your Keychain. The person importing this preset enters their own.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                Button("Export…") { export() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        #if os(macOS)
        .frame(width: 460)
        #else
        .fileExporter(isPresented: $exporting, document: document, contentType: .butterPreset,
                      defaultFilename: filename) { result in
            switch result {
            case .success:
                model.presetMessage = "Exported \(preset.name)."
                close()
            case .failure(let e):
                error = e.localizedDescription
            }
        }
        #endif
    }

    private func close() {
        AppNavigation.shared.showExport = false
    }

    private func export() {
        do {
            let data = try model.presetExportData(preset, includePasswords: includePasswords)
            #if os(macOS)
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.butterPreset]
            panel.nameFieldStringValue = filename
            panel.canCreateDirectories = true
            panel.begin { response in
                guard response == .OK, let url = panel.url else { return }
                do {
                    try data.write(to: url, options: .atomic)
                    if includePasswords {
                        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
                    }
                    model.presetMessage = "Exported \(preset.name)."
                    close()
                } catch {
                    self.error = error.localizedDescription
                }
            }
            #else
            document = PresetFileDocument(data: data)
            exporting = true
            #endif
        } catch {
            self.error = error.localizedDescription
        }
    }
}
