import SwiftUI

@main
struct ButterStreamerIOSApp: App {
    @StateObject private var model = BroadcastModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.meters)
                .task { model.boot() }
        }
    }
}
