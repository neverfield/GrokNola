import SwiftUI

struct RecordingSettingsPane: View {
    @EnvironmentObject private var state: AppState
    @AppStorage("echoCancellation") private var echoCancellation = true
    @AppStorage("autoStopForgotten") private var autoStopForgotten = true
    @AppStorage("autoStopSilenceMinutes") private var autoStopSilenceMinutes = 5
    @State private var requestedSystemAudio = false

    var body: some View {
        Form {
            Section("Audio") {
                Toggle("Echo cancellation", isOn: $echoCancellation)
                SettingsCaption("Keeps call audio from your speakers out of your lines. When your devices can't cancel echo, GrokNola removes your lines that repeat the call instead. Turn off when you always wear headphones.")
            }

            Section("Forgotten recordings") {
                Toggle("Offer to stop when the call seems over", isOn: $autoStopForgotten)
                Picker("Nobody speaking for", selection: $autoStopSilenceMinutes) {
                    ForEach([3, 5, 10, 15, 30], id: \.self) { Text("\($0) minutes").tag($0) }
                }
                .disabled(!autoStopForgotten)
                SettingsCaption("GrokNola asks when the call window closes, when nobody speaks for this long, or when the calendar meeting has ended and the call is quiet. Without an answer, it stops and writes notes 2 minutes later. A new time applies from the next recording.")
            }

            Section("Permissions") {
                PermissionRow(title: "Microphone", detail: "Your voice", granted: state.permissions.microphone) {
                    Task { await state.requestMicrophone() }
                }
                PermissionRow(
                    title: "Screen & System Audio Recording",
                    detail: "Other participants' voices. If the switch looks on after an update, remove GrokNola with −, add it back, and relaunch.",
                    granted: state.permissions.systemAudio,
                    offerRelaunch: requestedSystemAudio
                ) {
                    requestedSystemAudio = true
                    state.requestSystemAudio()
                }
                PermissionRow(title: "Accessibility", detail: "Optional. Reads who is talking in the call window when that is turned on in Speakers.", granted: state.permissions.accessibility) {
                    state.requestAccessibility()
                }
                PermissionRow(title: "Apple Calendar", detail: "Meeting title and invitees, when Apple Calendar is the source", granted: state.permissions.calendar) {
                    Task { await state.requestCalendar() }
                }
                Button("Refresh status") { state.refreshPermissions() }
            }
        }
        .onAppear { state.refreshPermissions() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            state.refreshPermissions()
        }
    }
}

private struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    var offerRelaunch = false
    let request: () -> Void

    var body: some View {
        HStack {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .foregroundStyle(granted ? .green : .orange)
            VStack(alignment: .leading) {
                Text(title)
                Text(detail).font(.caption).foregroundStyle(GrokColors.inkMuted)
            }
            Spacer()
            if !granted {
                if offerRelaunch { Button("Relaunch GrokNola", action: relaunch) }
                Button("Allow", action: request)
            }
        }
    }

    private func relaunch() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}
