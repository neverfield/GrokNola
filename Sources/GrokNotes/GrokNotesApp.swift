import AppKit
import GrokNotesCore
import SwiftUI

@MainActor
final class GrokNotesAppDelegate: NSObject, NSApplicationDelegate {
    var onOpenFiles: (([URL]) -> Void)?
    private var pendingURLs: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return }
        if let onOpenFiles {
            onOpenFiles(files)
        } else {
            pendingURLs.append(contentsOf: files)
        }
    }

    func drainPendingURLs() -> [URL] {
        let urls = pendingURLs
        pendingURLs.removeAll()
        return urls
    }
}

@main
struct GrokNotesApp: App {
    @NSApplicationDelegateAdaptor(GrokNotesAppDelegate.self) private var appDelegate
    @StateObject private var state = AppState()

    init() {
        #if GROKNOLA_DEMO
        DemoMode.prepare()
        #else
        SettingsMigration.run()
        #endif
    }

    var body: some Scene {
        Window("GrokNola", id: "main") {
            ContentView()
                .environmentObject(state)
                .environmentObject(state.usage)
                .environmentObject(state.tagCatalog)
                .environmentObject(state.templateCatalog)
                .environmentObject(state.clips)
                .environmentObject(state.calendars)
                .environmentObject(state.recording)
                .environmentObject(state.recording.speakers)
                .tint(GrokColors.accent)
                .frame(minWidth: 900, minHeight: 600)
                .onAppear {
                    let appState = state
                    appDelegate.onOpenFiles = { [weak appState] urls in
                        Task { @MainActor in
                            appState?.importBundles(from: urls)
                            NSApp.activate(ignoringOtherApps: true)
                        }
                    }
                    let pending = appDelegate.drainPendingURLs()
                    if !pending.isEmpty {
                        state.importBundles(from: pending)
                    }
                }
                .onOpenURL { url in
                    guard url.isFileURL else { return }
                    state.importBundles(from: [url])
                }
                #if GROKNOLA_DEMO
                .task { await DemoMode.show(state) }
                #endif
        }
        .commands {
            CommandMenu("Meeting") {
                if state.recordingID != nil {
                    Button("Stop & Write Notes") { Task { await state.stopMeeting() } }
                        .keyboardShortcut("r", modifiers: [.command, .shift])
                    Button(state.recordingPaused ? "Resume Recording" : "Pause Recording") { state.togglePause() }
                        .keyboardShortcut("p", modifiers: [.command, .option])
                } else {
                    Button("Start Notes") { Task { await state.startMeeting() } }
                        .keyboardShortcut("r", modifiers: [.command, .shift])
                }
                MeetingActionCommands()
                Button("Import .groknola…") { state.importBundlePanel() }
                Divider()
                Button("Home") { state.openHome() }
                    .keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Ask Grok") { state.openLibraryChat() }
                    .keyboardShortcut("k", modifiers: .command)
                OpenUsageButton().keyboardShortcut("u", modifiers: [.command, .shift])
            }
            CommandGroup(before: .toolbar) {
                MeetingViewCommands()
            }
            CommandGroup(replacing: .help) {
                AskHelpButton(state: state, title: "GrokNola Help")
                    .keyboardShortcut("?", modifiers: .command)
            }
        }

        Window("Usage & Cost", id: "usage") {
            UsageView()
                .environmentObject(state)
                .environmentObject(state.usage)
                .tint(GrokColors.accent)
        }
        .defaultSize(width: 820, height: 600)

        MenuBarExtra {
            MenuBarView()
                .environmentObject(state)
                .environmentObject(state.usage)
                .tint(GrokColors.accent)
        } label: {
            Image(systemName: state.recordingID != nil ? (state.recordingPaused ? "pause.circle.fill" : "record.circle.fill") : (state.detectedApp != nil ? "waveform.badge.exclamationmark" : "waveform"))
        }

        Settings {
            SettingsView()
                .environmentObject(state)
                .environmentObject(state.tagCatalog)
                .environmentObject(state.templateCatalog)
                .environmentObject(state.calendars)
                .tint(GrokColors.accent)
        }
    }
}

/// Brings up the main window on Ask Grok, for help with the app.
/// It takes the state directly because menu commands do not get environment objects.
struct AskHelpButton: View {
    @Environment(\.openWindow) private var openWindow
    let state: AppState
    let title: String

    var body: some View {
        Button(title) {
            openWindow(id: "main")
            state.openHelp()
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

/// View menu items for the meeting on screen: its tabs and the inspector.
private struct MeetingViewCommands: View {
    @FocusedValue(\.meetingActions) private var actions

    var body: some View {
        Button("Notes") { actions?.selectTab(.notes) }
            .keyboardShortcut("1", modifiers: .command)
            .disabled(actions == nil)
        Button("Transcript") { actions?.selectTab(.transcript) }
            .keyboardShortcut("2", modifiers: .command)
            .disabled(actions == nil)
        Button("Ask") { actions?.selectTab(.ask) }
            .keyboardShortcut("3", modifiers: .command)
            .disabled(actions == nil)
        Button("Toggle Meeting Inspector") { actions?.toggleInspector() }
            .keyboardShortcut("i", modifiers: [.command, .option])
            .disabled(actions == nil)
        Divider()
    }
}

/// Meeting menu items that act on the meeting on screen.
private struct MeetingActionCommands: View {
    @FocusedValue(\.meetingActions) private var actions

    var body: some View {
        Divider()
        Button("Copy Markdown") { actions?.copyMarkdown() }
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .disabled(actions == nil)
        Button("Regenerate Notes") { actions?.regenerate?() }
            .keyboardShortcut("r", modifiers: [.command, .option])
            .disabled(actions?.regenerate == nil)
        Button("Find in Transcript") { actions?.findInTranscript?() }
            .disabled(actions?.findInTranscript == nil)
    }
}

struct OpenUsageButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Usage & Cost") {
            openWindow(id: "usage")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
