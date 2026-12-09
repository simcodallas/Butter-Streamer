import SwiftUI
import StreamingCore

@main
struct ButterStreamerMacApp: App {
    @StateObject private var model = BroadcastModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 920, minHeight: 680)
        }
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
        MenuBarExtra {
            MenuBarPanel()
                .environmentObject(model)
        } label: {
            Image(systemName: "dot.radiowaves.left.and.right")
        }
        .menuBarExtraStyle(.window)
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
            Text(model.configuration.autoGain.enabled ? String(format: "Auto %+.1f dB", model.snapshot.appliedGainDB) : String(format: "Gain %+.1f dB", model.snapshot.appliedGainDB))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            if let remaining = model.snapshot.silenceCountdown {
                Text("Silence \(model.silenceClock(remaining))")
                    .foregroundStyle(.orange)
            }
            Text(model.snapshot.currentSong.isEmpty ? "No metadata yet" : model.snapshot.currentSong)
                .lineLimit(2)
            HStack {
                TextField("Artist - Title", text: $draft)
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
