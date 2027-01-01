import SwiftUI
import UniformTypeIdentifiers
import StreamingCore
#if os(macOS)
import AppKit
#endif

struct PresetAlerts: ViewModifier {
    @EnvironmentObject private var model: BroadcastModel
    @ObservedObject private var nav = AppNavigation.shared
    var inSetup: Bool

    private func binding(_ key: ReferenceWritableKeyPath<AppNavigation, Bool>) -> Binding<Bool> {
        Binding(
            get: { nav[keyPath: key] && nav.showSetup == inSetup },
            set: { value in
                if nav.showSetup == inSetup { nav[keyPath: key] = value }
            }
        )
    }

    func body(content: Content) -> some View {
        content
            .alert("Use OBS's saved connection?", isPresented: binding(\AppNavigation.askOBS)) {
                Button("Use OBS's connection") {
                    #if os(macOS)
                    model.useOBSConfig(at: BroadcastModel.obsConfigURL)
                    #endif
                }
                Button("Not now", role: .cancel) {}
            } message: {
                Text("Butter Streamer will read the WebSocket port from OBS and save the OBS password in your Keychain.")
            }
            .background(
                Color.clear
                    .alert("Butter Streamer", isPresented: binding(\AppNavigation.showNotice)) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text(nav.notice)
                    }
            )
    }
}

struct AppPresentation: ViewModifier {
    @EnvironmentObject private var model: BroadcastModel
    @ObservedObject private var nav = AppNavigation.shared

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $nav.showSetup) {
                SetupView()
                    .environmentObject(model)
                    .environmentObject(model.meters)
            }
            .background(
                Color.clear.sheet(isPresented: $nav.showExport) {
                    if let preset = nav.exportPreset {
                        PresetExportView(preset: preset)
                            .environmentObject(model)
                    }
                }
            )
            .onOpenURL { url in
                handle(url)
            }
            #if os(macOS)
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                var accepted = false
                for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    accepted = true
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        var dropped: URL?
                        if let data = item as? Data {
                            dropped = URL(dataRepresentation: data, relativeTo: nil)
                        } else if let url = item as? URL {
                            dropped = url
                        }
                        guard let url = dropped else { return }
                        Task { @MainActor in
                            if url.pathExtension.lowercased() == "butterpreset" {
                                model.importPreset(from: url)
                            } else {
                                AppNavigation.shared.inform("Drop a .butterpreset file to import a preset.")
                            }
                        }
                    }
                }
                return accepted
            }
            #endif
            .modifier(PresetAlerts(inSetup: false))
    }

    private func handle(_ url: URL) {
        guard url.isFileURL else { return }
        if url.pathExtension.lowercased() == "butterpreset" {
            AppNavigation.shared.receiveFile(url)
        }
    }
}

struct PasswordFieldFocus: ViewModifier {
    @EnvironmentObject private var model: BroadcastModel
    @ObservedObject private var nav = AppNavigation.shared
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .onAppear { focusIfNeeded() }
            .onChange(of: nav.passwordFocusRequest) { _ in focusIfNeeded() }
    }

    private func focusIfNeeded() {
        guard nav.passwordFocusPending else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            focused = true
            nav.passwordFocusPending = false
        }
    }
}
