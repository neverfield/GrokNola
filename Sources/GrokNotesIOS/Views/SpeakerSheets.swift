import GrokNotesCore
import SwiftUI

struct SpeakerEditTarget: Identifiable, Hashable {
    let meetingID: UUID
    let speakerKey: String
    var id: String { "\(meetingID.uuidString)-\(speakerKey)" }
}

/// Fast bottom sheet to rename a speaker, mark "That's me", confirm a provisional intro guess, or merge voices.
struct SpeakerEditSheet: View {
    @EnvironmentObject private var state: IOSAppState
    @Environment(\.dismiss) private var dismiss

    let meetingID: UUID
    let speakerKey: String
    var liveSpeakers: [String: SpeakerInfo] = [:]

    @State private var nameInput = ""

    private var meeting: Meeting? { state.meeting(meetingID) }

    private var speakerInfo: SpeakerInfo? {
        liveSpeakers[speakerKey] ?? meeting?.speakers[speakerKey]
    }

    private var isProvisional: Bool {
        guard let meeting else { return false }
        return SpeakerLabel.isProvisional(for: speakerKey, in: meeting, liveSpeakers: liveSpeakers)
    }

    private var suggestions: [String] {
        guard let meeting else { return [] }
        let myName = Prefs.myName
        return uniqueNames(meeting.attendees + Prefs.knownPeople).filter { candidate in
            myName.isEmpty || candidate.caseInsensitiveCompare(myName) != .orderedSame
        }
    }

    private var otherSpeakers: [String] {
        guard let meeting else { return [] }
        return meeting.speakerKeys.filter { $0 != speakerKey }
    }

    var body: some View {
        NavigationStack {
            List {
                if let meeting {
                    currentSection(meeting)
                    quickActionsSection(meeting)
                    renameSection
                    if !suggestions.isEmpty {
                        suggestionsSection
                    }
                    if !otherSpeakers.isEmpty {
                        mergeSection(meeting)
                    }
                    if speakerInfo?.name != nil && speakerKey != Meeting.meKey {
                        Section {
                            Button("Clear name", role: .destructive) {
                                state.clearSpeakerName(speakerKey, in: meetingID)
                                dismiss()
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(GrokColors.paper)
            .navigationTitle("Edit Speaker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onAppear {
                nameInput = speakerInfo?.name ?? ""
            }
        }
        .presentationDetents([.medium, .large])
    }

    @ViewBuilder
    private func currentSection(_ meeting: Meeting) -> some View {
        let label = SpeakerLabel.chipTitle(
            for: speakerKey,
            in: meeting,
            liveSpeakers: liveSpeakers,
            myName: Prefs.myName
        )
        let color = SpeakerColor.color(for: speakerKey, among: meeting.speakerKeys)
        Section {
            VStack(alignment: .leading, spacing: GrokSpacing.xs) {
                HStack(spacing: GrokSpacing.sm) {
                    Circle()
                        .fill(color)
                        .frame(width: 10, height: 10)
                    Text(label)
                        .font(GrokTypography.meetingTitle)
                        .foregroundStyle(GrokColors.ink)
                    if isProvisional {
                        Text("Provisional")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(GrokColors.amberSoft)
                            .foregroundStyle(GrokColors.amberText)
                            .clipShape(Capsule())
                    }
                }
                if let info = speakerInfo {
                    Text(info.attribution.label.capitalized)
                        .font(GrokTypography.meta)
                        .foregroundStyle(GrokColors.inkMuted)
                    if let evidence = info.evidence, !evidence.isEmpty {
                        Text(evidence)
                            .font(GrokTypography.meta)
                            .foregroundStyle(GrokColors.inkMuted)
                            .italic()
                    }
                }
            }
            .listRowBackground(GrokColors.paper2)
        }
    }

    @ViewBuilder
    private func quickActionsSection(_ meeting: Meeting) -> some View {
        let showConfirm = isProvisional || (speakerInfo?.attribution == .inferred && !(speakerInfo?.name ?? "").isEmpty)
        if speakerKey != Meeting.meKey || showConfirm {
            Section {
                if showConfirm, let proposed = speakerInfo?.name {
                    Button {
                        state.confirmSpeaker(speakerKey, in: meetingID)
                        dismiss()
                    } label: {
                        Label("Confirm \"\(proposed)\"", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(GrokColors.success)
                    }
                    .listRowBackground(GrokColors.paper2)
                }

                if speakerKey != Meeting.meKey {
                    Button {
                        state.markSpeakerAsMe(speakerKey, in: meetingID)
                        dismiss()
                    } label: {
                        let meLabel = Prefs.myName.isEmpty ? "That's me" : "That's me (\(Prefs.myName))"
                        Label(meLabel, systemImage: "person.crop.circle.badge.checkmark")
                            .foregroundStyle(GrokColors.amberText)
                    }
                    .listRowBackground(GrokColors.paper2)
                }
            }
        }
    }

    private var renameSection: some View {
        Section("Custom Name") {
            HStack {
                TextField("Type a name", text: $nameInput)
                    .textInputAutocapitalization(.words)
                    .autocorrectionDisabled()
                    .submitLabel(.done)
                    .onSubmit(saveCustomName)
                Button("Save", action: saveCustomName)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(GrokColors.amberText)
                    .disabled(nameInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .listRowBackground(GrokColors.paper2)
        }
    }

    private var suggestionsSection: some View {
        Section("Calendar & Remembered People") {
            ForEach(suggestions, id: \.self) { person in
                Button {
                    state.renameSpeaker(speakerKey, to: person, in: meetingID)
                    dismiss()
                } label: {
                    HStack {
                        Text(person)
                            .foregroundStyle(GrokColors.ink)
                        Spacer()
                        if speakerInfo?.name?.caseInsensitiveCompare(person) == .orderedSame {
                            Image(systemName: "checkmark")
                                .foregroundStyle(GrokColors.amberText)
                        }
                    }
                }
                .listRowBackground(GrokColors.paper2)
            }
        }
    }

    private func mergeSection(_ meeting: Meeting) -> some View {
        Section("Merge With Another Voice") {
            ForEach(otherSpeakers, id: \.self) { otherKey in
                let otherLabel = SpeakerLabel.chipTitle(
                    for: otherKey,
                    in: meeting,
                    liveSpeakers: liveSpeakers,
                    myName: Prefs.myName
                )
                Button {
                    state.mergeSpeakers(from: speakerKey, into: otherKey, in: meetingID)
                    dismiss()
                } label: {
                    HStack(spacing: GrokSpacing.sm) {
                        Circle()
                            .fill(SpeakerColor.color(for: otherKey, among: meeting.speakerKeys))
                            .frame(width: 8, height: 8)
                        Text("Merge into \(otherLabel)")
                            .foregroundStyle(GrokColors.ink)
                    }
                }
                .listRowBackground(GrokColors.paper2)
            }
        }
    }

    private func saveCustomName() {
        let trimmed = nameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        state.renameSpeaker(speakerKey, to: trimmed, in: meetingID)
        dismiss()
    }
}

/// Overview sheet listing every speaker in a meeting with talk time, evidence, 1-tap Confirm, and edit access.
struct SpeakerReviewSheet: View {
    @EnvironmentObject private var state: IOSAppState
    @Environment(\.dismiss) private var dismiss

    let meetingID: UUID
    @State private var editingTarget: SpeakerEditTarget?

    private var meeting: Meeting? { state.meeting(meetingID) }

    var body: some View {
        NavigationStack {
            List {
                if let meeting {
                    let stats = meeting.talkStats(myName: Prefs.myName)
                    if stats.isEmpty {
                        Text("No speakers detected in this meeting yet.")
                            .foregroundStyle(GrokColors.inkMuted)
                            .listRowBackground(GrokColors.paper2)
                    } else {
                        Section {
                            ForEach(stats, id: \.key) { stat in
                                speakerRow(stat: stat, in: meeting)
                            }
                        } header: {
                            Text("Tap any speaker to rename, mark as yourself, or merge voices.")
                        }
                    }

                    if meeting.speakersChangedSinceNotes {
                        Section {
                            Button {
                                dismiss()
                                Task { await state.regenerateNotes(for: meetingID) }
                            } label: {
                                Label("Regenerate notes with updated speakers", systemImage: "arrow.clockwise")
                                    .foregroundStyle(GrokColors.amberText)
                            }
                            .listRowBackground(GrokColors.amberSoft.opacity(0.6))
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(GrokColors.paper)
            .navigationTitle("Speakers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $editingTarget) { target in
                SpeakerEditSheet(meetingID: target.meetingID, speakerKey: target.speakerKey)
            }
        }
    }

    @ViewBuilder
    private func speakerRow(stat: TalkStat, in meeting: Meeting) -> some View {
        let info = meeting.speakers[stat.key]
        let label = SpeakerLabel.chipTitle(for: stat.key, in: meeting, myName: Prefs.myName)
        let color = SpeakerColor.color(for: stat.key, among: meeting.speakerKeys)

        VStack(alignment: .leading, spacing: GrokSpacing.xs) {
            HStack(spacing: GrokSpacing.sm) {
                Circle()
                    .fill(color)
                    .frame(width: 10, height: 10)
                Text(label)
                    .font(GrokTypography.heading)
                    .foregroundStyle(GrokColors.ink)
                Spacer()
                Text("\(Meeting.durationLabel(stat.seconds)) · \(Int((stat.share * 100).rounded()))%")
                    .font(GrokTypography.meta.monospacedDigit())
                    .foregroundStyle(GrokColors.inkMuted)
            }

            if let info {
                HStack(spacing: GrokSpacing.sm) {
                    Text(info.attribution.label)
                        .font(GrokTypography.meta)
                        .foregroundStyle(GrokColors.inkMuted)
                    if let confidence = info.confidence, info.attribution == .inferred {
                        Text("\(Int((confidence * 100).rounded()))%")
                            .font(GrokTypography.meta.monospacedDigit())
                            .foregroundStyle(GrokColors.inkFaint)
                    }
                }
                if let evidence = info.evidence, !evidence.isEmpty {
                    Text("\"\(evidence)\"")
                        .font(GrokTypography.meta)
                        .foregroundStyle(GrokColors.inkMuted)
                        .italic()
                        .lineLimit(2)
                }
            }

            HStack(spacing: GrokSpacing.sm) {
                if let info, info.attribution == .inferred, !(info.name ?? "").isEmpty {
                    Button("Confirm") {
                        state.confirmSpeaker(stat.key, in: meetingID)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(GrokColors.success)
                }
                if stat.key != Meeting.meKey {
                    Button("That's me") {
                        state.markSpeakerAsMe(stat.key, in: meetingID)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(GrokColors.accent)
                }
                Button("Edit / Merge") {
                    editingTarget = SpeakerEditTarget(meetingID: meetingID, speakerKey: stat.key)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.top, 2)
        }
        .padding(.vertical, 4)
        .listRowBackground(GrokColors.paper2)
        .contentShape(Rectangle())
        .onTapGesture {
            editingTarget = SpeakerEditTarget(meetingID: meetingID, speakerKey: stat.key)
        }
    }
}
