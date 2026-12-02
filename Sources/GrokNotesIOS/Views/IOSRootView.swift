import GrokNotesCore
import SwiftUI

struct IOSRootView: View {
    @EnvironmentObject private var state: IOSAppState
    @State private var path: [UUID] = []
    @State private var showingSettings = false

    var body: some View {
        NavigationStack(path: $path) {
            HomeMeetingsView(onOpenSettings: { showingSettings = true })
                .navigationDestination(for: UUID.self) { meetingID in
                    MeetingDetailView(meetingID: meetingID)
                }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            BannerStackView()
        }
        .overlay(alignment: .bottom) {
            IOSTrashToast(trash: state.trash) { notice in
                state.undoTrash(notice)
            }
            .padding(.bottom, 72)
        }
        .fullScreenCover(isPresented: $state.showingActiveRecording) {
            ActiveRecordingView()
        }
        .sheet(item: $state.pendingConsent) { pending in
            ConsentSheetView(pending: pending)
        }
        .sheet(isPresented: $showingSettings) {
            IOSSettingsView()
        }
        .onChange(of: state.navigateToMeetingID) { _, newID in
            guard let id = newID else { return }
            state.navigateToMeetingID = nil
            if path.last != id {
                path.append(id)
            }
        }
    }
}
