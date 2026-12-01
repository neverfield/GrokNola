import GrokNotesCore
import SwiftUI

struct ConsentSheetView: View {
    @EnvironmentObject private var state: IOSAppState
    let pending: PendingRecordingStart

    @State private var title: String
    @State private var liveTranscription: Bool

    init(pending: PendingRecordingStart) {
        self.pending = pending
        _title = State(initialValue: pending.title)
        _liveTranscription = State(initialValue: pending.liveTranscription)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: GrokSpacing.lg) {
                    VStack(alignment: .leading, spacing: GrokSpacing.sm) {
                        Label("Recording consent", systemImage: "person.2.wave.2.fill")
                            .font(GrokTypography.title)
                            .foregroundStyle(GrokColors.ink)

                        Text(ConsentReminder.confirmationMessage)
                            .font(GrokTypography.body)
                            .foregroundStyle(GrokColors.ink)

                        Text(detailText)
                            .font(GrokTypography.secondary)
                            .foregroundStyle(pending.externalDomains.isEmpty ? GrokColors.inkMuted : GrokColors.warning)
                    }
                    .padding(GrokSpacing.lg)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GrokColors.paper2)
                    .clipShape(RoundedRectangle(cornerRadius: GrokRadius.panel))
                    .overlay(
                        RoundedRectangle(cornerRadius: GrokRadius.panel)
                            .stroke(GrokColors.hairline, lineWidth: 1)
                    )

                    VStack(alignment: .leading, spacing: GrokSpacing.sm) {
                        Text("MEETING TITLE")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(GrokColors.inkMuted)
                        TextField("Meeting title", text: $title)
                            .font(GrokTypography.body)
                            .padding(GrokSpacing.md)
                            .background(GrokColors.paper2)
                            .clipShape(RoundedRectangle(cornerRadius: GrokRadius.row))
                            .overlay(
                                RoundedRectangle(cornerRadius: GrokRadius.row)
                                    .stroke(GrokColors.hairline, lineWidth: 1)
                            )
                    }

                    if let event = pending.event, !event.attendeeNames.isEmpty {
                        VStack(alignment: .leading, spacing: GrokSpacing.xs) {
                            Text("CALENDAR ATTENDEES")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(GrokColors.inkMuted)
                            Text(event.attendeeNames.joined(separator: ", "))
                                .font(GrokTypography.secondary)
                                .foregroundStyle(GrokColors.ink)
                                .padding(GrokSpacing.md)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(GrokColors.paper2)
                                .clipShape(RoundedRectangle(cornerRadius: GrokRadius.row))
                        }
                    }

                    VStack(alignment: .leading, spacing: GrokSpacing.xs) {
                        Toggle(isOn: $liveTranscription) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Live transcript while recording")
                                    .font(GrokTypography.body)
                                    .foregroundStyle(GrokColors.ink)
                                Text(liveTranscription
                                    ? "Streams live text & intro speaker chips (full WAV always saved locally)."
                                    : "Batch-only: records locally with low battery use, transcribes on stop.")
                                    .font(GrokTypography.meta)
                                    .foregroundStyle(GrokColors.inkMuted)
                            }
                        }
                        .tint(GrokColors.accent)
                    }
                    .padding(GrokSpacing.md)
                    .background(GrokColors.paper2)
                    .clipShape(RoundedRectangle(cornerRadius: GrokRadius.row))

                    VStack(spacing: GrokSpacing.sm) {
                        Button {
                            state.confirmPendingRecording(title: title, liveTranscription: liveTranscription)
                        } label: {
                            Label("Everyone knows — Start Recording", systemImage: "mic.fill")
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, GrokSpacing.md)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(GrokColors.accent)

                        Button("Cancel", role: .cancel) {
                            state.cancelPendingRecording()
                        }
                        .font(GrokTypography.secondary)
                        .foregroundStyle(GrokColors.inkMuted)
                        .padding(.top, GrokSpacing.xs)
                    }
                }
                .padding(GrokSpacing.lg)
            }
            .background(GrokColors.paper.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { state.cancelPendingRecording() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var detailText: String {
        if pending.externalDomains.isEmpty {
            return "Audio records locally on this iPhone and is sent only to xAI with your API key."
        }
        return ConsentReminder.confirmationDetail(externalDomains: pending.externalDomains)
    }
}
