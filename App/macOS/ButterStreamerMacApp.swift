import SwiftUI
import AppKit
import StreamingCore

@main
struct ButterStreamerMacApp: App {
    @StateObject private var model = BroadcastModel()

    var body: some Scene {
        WindowGroup(id: "main") {
            RootView()
                .environmentObject(model)
                .environmentObject(model.meters)
                .frame(minWidth: 920, minHeight: 680)
                .task { model.boot() }
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
            ButterCommands()
        }
        MenuBarExtra {
            MenuBarPanel()
                .environmentObject(model)
                .environmentObject(model.meters)
        } label: {
            Image(systemName: "dot.radiowaves.left.and.right")
        }
        .menuBarExtraStyle(.window)
    }
}

struct ButterCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .appSettings) {
            Button("Setup & Permissions…") {
                present { AppNavigation.shared.showSetup = true }
            }
        }
        CommandGroup(replacing: .help) {
            Button("Setup & Permissions…") {
                present { AppNavigation.shared.showSetup = true }
            }
            Button("Presets…") {
                present { AppNavigation.shared.open(.presets) }
            }
        }
    }

    @MainActor
    private func present(_ action: @escaping @MainActor () -> Void) {
        NSApplication.shared.activate(ignoringOtherApps: true)
        if let window = NSApplication.shared.windows.first(where: { $0.isVisible && $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
            action()
        } else {
            openWindow(id: "main")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { action() }
        }
    }
}

struct MenuBarPanel: View {
    @EnvironmentObject private var model: BroadcastModel
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.configuration.selectedServer?.name ?? "Butter Streamer")
                .font(.headline)
            Text(model.phaseTitle).foregroundStyle(.secondary)
            Text(model.obsStatusTitle)
                .font(.caption)
                .foregroundStyle(.secondary)
            MenuBarMeters()
            Text(model.snapshot.currentSong.isEmpty ? "No metadata yet" : model.snapshot.currentSong)
                .lineLimit(2)
            HStack {
                TextField("Artist - Title", text: $draft)
                    .editableControl()
                Button("Update") {
                    model.metadataDraft = draft
                    model.pushMetadata()
                    draft = ""
                }
            }
            Button(model.phaseTitle == "Live" ? "Disconnect" : "Connect") {
                model.toggleConnection()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(12)
        .frame(width: 280)
        .onAppear { model.boot() }
    }
}

/// Gain and silence countdown in the menu bar panel. Observes only the meter model.
private struct MenuBarMeters: View {
    @EnvironmentObject private var model: BroadcastModel
    @EnvironmentObject private var meters: MeterModel

    var body: some View {
        Text(model.configuration.autoGain.enabled ? String(format: "Auto %+.1f dB", meters.appliedGainDB) : String(format: "Gain %+.1f dB", meters.appliedGainDB))
            .font(.caption.monospaced())
            .foregroundStyle(.secondary)
        if let remaining = meters.silenceCountdown {
            Text("Silence \(model.silenceClock(remaining))")
                .foregroundStyle(.orange)
        }
    }
}
