import GrokNotesCore
import SwiftUI

@main
struct GrokNotesIOSApp: App {
    @StateObject private var state = IOSAppState()

    init() {
        SettingsMigration.run()
    }

    var body: some Scene {
        WindowGroup {
            IOSRootView()
                .environmentObject(state)
                .environmentObject(state.usage)
                .environmentObject(state.tagCatalog)
                .environmentObject(state.templateCatalog)
                .environmentObject(state.recording)
                .environmentObject(state.recording.levels)
                .environmentObject(state.recording.speakers)
                .tint(GrokColors.accent)
                .onOpenURL { url in
                    state.importBundle(from: url)
                }
        }
    }
}
