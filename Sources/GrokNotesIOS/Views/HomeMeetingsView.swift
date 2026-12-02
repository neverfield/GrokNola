import GrokNotesCore
import SwiftUI
import UniformTypeIdentifiers

struct HomeMeetingsView: View {
    @EnvironmentObject private var state: IOSAppState
    @EnvironmentObject private var recording: RecordingModel

    let onOpenSettings: () -> Void

    @State private var searchText = ""
    @State private var searchIndex = MeetingSearchIndex()
    @State private var showingImporter = false

    private var filteredMeetings: [Meeting] {
        let terms = MeetingSearchIndex.terms(searchText)
        guard !terms.isEmpty else { return state.meetings }
        return state.meetings.filter { searchIndex.matches($0, terms: terms) }
    }

    private var pinnedMeetings: [Meeting] {
        filteredMeetings.filter(\.isPinned).sorted { $0.startedAt > $1.startedAt }
    }

    private var groupedMeetings: [MeetingGroup] {
        MeetingGrouping.groups(filteredMeetings.filter { !$0.isPinned })
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            List {
                if !state.hasAPIKey {
                    Section {
                        Button(action: onOpenSettings) {
                            HStack(spacing: GrokSpacing.md) {
                                Image(systemName: "key.fill")
                                    .foregroundStyle(GrokColors.amberText)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Add your xAI API key")
                                        .font(GrokTypography.heading)
                                        .foregroundStyle(GrokColors.ink)
                                    Text("Needed for transcription, speaker naming, and AI notes.")
                                        .font(GrokTypography.meta)
                                        .foregroundStyle(GrokColors.inkMuted)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption)
                                    .foregroundStyle(GrokColors.inkMuted)
                            }
                            .padding(.vertical, 4)
                        }
                        .listRowBackground(GrokColors.amberSoft.opacity(0.6))
                    }
                }

                if searchText.isEmpty, let nextEvent = state.upcomingEvents.first {
                    Section("Up Next") {
                        upNextCard(nextEvent)
                            .listRowBackground(GrokColors.paper2)
                    }
                }

                if !pinnedMeetings.isEmpty {
                    Section("Pinned") {
                        ForEach(pinnedMeetings) { meeting in
                            meetingRow(meeting, dateStyle: .relative)
                        }
                    }
                }

                ForEach(groupedMeetings) { group in
                    Section(group.title) {
                        ForEach(group.meetings) { meeting in
                            meetingRow(meeting, dateStyle: group.dateStyle)
                        }
                    }
                }

                if filteredMeetings.isEmpty {
                    Section {
                        emptyStateView
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    }
                }

                // Bottom padding so the floating record button never covers the last meeting card.
                Section {
                    Color.clear
                        .frame(height: 76)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(GrokColors.paper)
            .searchable(text: $searchText, prompt: "Search notes, speakers, transcripts")
            .refreshable {
                state.refreshCalendar()
            }

            recordActionBar
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if #available(iOS 26.0, *) {
                ToolbarItem(placement: .topBarLeading) {
                    wordmarkView
                }
                .sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem(placement: .topBarLeading) {
                    wordmarkView
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showingImporter = true
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .accessibilityLabel("Import .groknola bundle")

                Button(action: onOpenSettings) {
                    Image(systemName: "gearshape")
                }
                .accessibilityLabel("Settings")
            }
        }
        .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: [MeetingBundle.utType, .json],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                for url in urls {
                    state.importBundle(from: url)
                }
            case .failure(let error):
                state.showBanner("Could not open file: \(error.localizedDescription)", severity: .error)
            }
        }
    }

    private func upNextCard(_ event: CalendarEvent) -> some View {
        HStack(alignment: .center, spacing: GrokSpacing.md) {
            VStack(alignment: .leading, spacing: 4) {
                Text(event.title)
                    .font(GrokTypography.meetingTitle)
                    .foregroundStyle(GrokColors.ink)
                    .lineLimit(2)

                Text("\(event.start.formatted(date: .omitted, time: .shortened)) – \(event.end.formatted(date: .omitted, time: .shortened))")
                    .font(GrokTypography.meta.monospacedDigit())
                    .foregroundStyle(GrokColors.inkMuted)

                if !event.attendeeNames.isEmpty {
                    Text(event.attendeeNames.prefix(4).joined(separator: ", "))
                        .font(GrokTypography.meta)
                        .foregroundStyle(GrokColors.inkFaint)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            Button {
                state.requestStartMeeting(event: event)
            } label: {
                Label("Record", systemImage: "mic.fill")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.borderedProminent)
            .tint(GrokColors.accent)
            .disabled(state.recordingID != nil)
        }
        .padding(.vertical, 4)
    }

    private func meetingRow(_ meeting: Meeting, dateStyle: SidebarDateStyle) -> some View {
        let isRecordingThis = state.recordingID == meeting.id
        let isProcessingThis = state.processing.contains(meeting.id)

        return NavigationLink(value: meeting.id) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: GrokSpacing.xs) {
                    if isRecordingThis {
                        RecordingPulse(paused: state.recordingPaused)
                    }
                    Text(meeting.title)
                        .font(GrokTypography.meetingTitle)
                        .foregroundStyle(GrokColors.ink)
                        .lineLimit(2)
                    Spacer(minLength: 6)
                    if isProcessingThis {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Text(dateStyle.format(meeting.startedAt))
                            .font(GrokTypography.meta.monospacedDigit())
                            .foregroundStyle(GrokColors.inkFaint)
                    }
                }

                if let summary = Insights.summary(of: meeting) {
                    Text(summary)
                        .font(GrokTypography.secondary)
                        .foregroundStyle(GrokColors.inkMuted)
                        .lineLimit(2)
                }

                HStack(spacing: GrokSpacing.sm) {
                    if meeting.duration > 0 {
                        Text(Meeting.durationLabel(meeting.duration))
                            .font(GrokTypography.meta.monospacedDigit())
                            .foregroundStyle(GrokColors.inkFaint)
                    }
                    let people = Insights.participants(of: meeting, myName: Prefs.myName)
                    if !people.isEmpty {
                        Text(people.prefix(3).joined(separator: ", "))
                            .font(GrokTypography.meta)
                            .foregroundStyle(GrokColors.inkMuted)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(GrokColors.paper2)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                state.togglePin(meeting.id)
            } label: {
                Label(meeting.isPinned ? "Unpin" : "Pin", systemImage: meeting.isPinned ? "pin.slash" : "pin")
            }
            .tint(GrokColors.accent)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                state.deleteMeeting(meeting.id)
            } label: {
                Label("Delete", systemImage: "trash")
            }
            .disabled(isRecordingThis || isProcessingThis)
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: GrokSpacing.md) {
            Image(systemName: searchText.isEmpty ? "waveform" : "magnifyingglass")
                .font(.system(size: 36))
                .foregroundStyle(GrokColors.amberText)
            Text(searchText.isEmpty ? "Ready for your first room meeting" : "No matching meetings")
                .font(GrokTypography.title)
                .foregroundStyle(GrokColors.ink)
                .multilineTextAlignment(.center)
            Text(searchText.isEmpty
                ? "Put your iPhone on the table and tap Record. GrokNola transcribes, identifies speakers, and writes structured notes."
                : "Try searching by a person's name, topic, or phrase from a transcript.")
                .font(GrokTypography.secondary)
                .foregroundStyle(GrokColors.inkMuted)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, GrokSpacing.xxl)
        .padding(.horizontal, GrokSpacing.lg)
    }

    private var recordActionBar: some View {
        Group {
            if state.recordingID != nil {
                Button {
                    state.showingActiveRecording = true
                } label: {
                    HStack(spacing: GrokSpacing.sm) {
                        RecordingPulse(paused: state.recordingPaused)
                        Text(state.recordingPaused ? "Paused" : "Recording")
                            .font(.headline)
                        Text(Meeting.timestamp(recording.elapsed))
                            .font(.headline.monospacedDigit())
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, GrokSpacing.xl)
                    .padding(.vertical, 14)
                    .background(GrokColors.recording)
                    .clipShape(Capsule())
                    .shadow(color: Color.black.opacity(0.18), radius: 10, y: 4)
                }
            } else {
                Button {
                    state.requestStartMeeting()
                } label: {
                    Label("Record Meeting", systemImage: "mic.fill")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, GrokSpacing.xl)
                        .padding(.vertical, 14)
                        .background(GrokColors.accent)
                        .clipShape(Capsule())
                        .shadow(color: Color.black.opacity(0.18), radius: 10, y: 4)
                }
            }
        }
        .padding(.bottom, GrokSpacing.lg)
    }

    private var wordmarkView: some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(GrokColors.amberText)
            Text("GrokNola")
                .font(GrokTypography.wordmark)
                .foregroundStyle(GrokColors.ink)
        }
        .fixedSize()
    }
}
