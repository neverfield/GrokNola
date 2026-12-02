import GrokNotesCore
import SwiftUI

struct ActiveRecordingView: View {
    @EnvironmentObject private var state: IOSAppState
    @EnvironmentObject private var recording: RecordingModel
    @EnvironmentObject private var levels: InputLevels
    @EnvironmentObject private var liveSpeakers: LiveSpeakerNames

    enum Pane: String, CaseIterable, Identifiable {
        case notes = "Rough Notes"
        case transcript = "Live Transcript"
        var id: String { rawValue }
    }

    @State private var selectedPane: Pane = .transcript
    @State private var editingSpeaker: SpeakerEditTarget?
    @State private var roughNotes = ""
    @State private var titleText = ""
    @State private var stopping = false

    private var meeting: Meeting? {
        state.recordingID.flatMap { state.meeting($0) }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                headerCard
                if let interruption = state.interruptionNotice {
                    statusStrip(interruption, color: GrokColors.warning, icon: "exclamationmark.triangle.fill")
                } else if let streamStatus = levels.mic.streamStatus {
                    statusStrip(streamStatus, color: GrokColors.warning, icon: "wifi.exclamationmark")
                }

                if let meeting {
                    speakerChipsStrip(meeting)
                }

                Picker("View", selection: $selectedPane) {
                    ForEach(Pane.allCases) { pane in
                        Text(pane.rawValue).tag(pane)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, GrokSpacing.lg)
                .padding(.vertical, GrokSpacing.sm)

                Group {
                    switch selectedPane {
                    case .notes:
                        roughNotesPane
                    case .transcript:
                        liveTranscriptPane
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                bottomControls
            }
            .background(GrokColors.paper.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        state.showingActiveRecording = false
                    } label: {
                        Label("Minimize", systemImage: "chevron.down")
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline)
                    }
                }
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 6) {
                        RecordingPulse(paused: state.recordingPaused)
                        Text(Meeting.timestamp(recording.elapsed))
                            .font(GrokTypography.timer)
                            .foregroundStyle(GrokColors.ink)
                    }
                }
            }
            .onAppear {
                if let meeting {
                    roughNotes = meeting.userNotes
                    titleText = meeting.title
                }
                if !state.recordingLiveMode {
                    selectedPane = .notes
                }
            }
            .sheet(item: $editingSpeaker) { target in
                SpeakerEditSheet(
                    meetingID: target.meetingID,
                    speakerKey: target.speakerKey,
                    liveSpeakers: liveSpeakers.infos
                )
            }
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: GrokSpacing.sm) {
            TextField("Meeting title", text: $titleText)
                .font(GrokTypography.title)
                .foregroundStyle(GrokColors.ink)
                .submitLabel(.done)
                .onChange(of: titleText) { _, newValue in
                    if let id = state.recordingID {
                        state.updateTitle(newValue, in: id)
                    }
                }

            HStack(spacing: GrokSpacing.sm) {
                Label(state.recordingInputName, systemImage: "mic.fill")
                    .font(GrokTypography.meta)
                    .foregroundStyle(GrokColors.inkMuted)
                    .lineLimit(1)

                Spacer()

                Text(state.recordingLiveMode ? "Live" : "Batch-only")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(state.recordingLiveMode ? GrokColors.amberSoft : GrokColors.paper3)
                    .foregroundStyle(state.recordingLiveMode ? GrokColors.amberText : GrokColors.inkMuted)
                    .clipShape(Capsule())
            }

            AudioLevelBar(level: levels.mic.level, paused: state.recordingPaused)
        }
        .padding(.horizontal, GrokSpacing.lg)
        .padding(.vertical, GrokSpacing.md)
        .background(GrokColors.paper2)
        .overlay(alignment: .bottom) {
            Rectangle().fill(GrokColors.hairline).frame(height: 1)
        }
    }

    private func statusStrip(_ message: String, color: Color, icon: String) -> some View {
        HStack(spacing: GrokSpacing.sm) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(message)
                .font(GrokTypography.meta)
                .foregroundStyle(GrokColors.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, GrokSpacing.lg)
        .padding(.vertical, GrokSpacing.sm)
        .background(color.opacity(0.12))
    }

    @ViewBuilder
    private func speakerChipsStrip(_ meeting: Meeting) -> some View {
        let keys = meeting.speakerKeys
        if !keys.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: GrokSpacing.sm) {
                    ForEach(keys, id: \.self) { key in
                        let label = SpeakerLabel.chipTitle(
                            for: key,
                            in: meeting,
                            liveSpeakers: liveSpeakers.infos,
                            myName: Prefs.myName
                        )
                        let provisional = SpeakerLabel.isProvisional(
                            for: key,
                            in: meeting,
                            liveSpeakers: liveSpeakers.infos
                        )
                        let color = SpeakerColor.color(for: key, among: keys)

                        Button {
                            editingSpeaker = SpeakerEditTarget(meetingID: meeting.id, speakerKey: key)
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(color)
                                    .frame(width: 8, height: 8)
                                Text(provisional ? "\(label)?" : label)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(GrokColors.ink)
                                Image(systemName: "pencil")
                                    .font(.caption2)
                                    .foregroundStyle(GrokColors.inkMuted)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(provisional ? GrokColors.amberSoft.opacity(0.55) : GrokColors.paper2)
                            .overlay(
                                Capsule()
                                    .strokeBorder(
                                        provisional ? GrokColors.amberText.opacity(0.55) : GrokColors.hairline,
                                        style: provisional ? StrokeStyle(lineWidth: 1, dash: [4, 3]) : StrokeStyle(lineWidth: 1)
                                    )
                            )
                            .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, GrokSpacing.lg)
                .padding(.top, GrokSpacing.sm)
            }
        }
    }

    private var roughNotesPane: some View {
        VStack(alignment: .leading, spacing: GrokSpacing.xs) {
            Text("Jot shorthand points while you talk — Grok weaves them into the final notes.")
                .font(GrokTypography.meta)
                .foregroundStyle(GrokColors.inkMuted)
                .padding(.horizontal, GrokSpacing.lg)
                .padding(.top, GrokSpacing.xs)

            TextEditor(text: $roughNotes)
                .font(GrokTypography.body)
                .foregroundStyle(GrokColors.ink)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, GrokSpacing.md)
                .background(GrokColors.paper)
                .onChange(of: roughNotes) { _, newValue in
                    if let id = state.recordingID {
                        state.updateUserNotes(newValue, in: id)
                    }
                }
        }
    }

    private var liveTranscriptPane: some View {
        Group {
            if !state.recordingLiveMode {
                VStack(spacing: GrokSpacing.md) {
                    Image(systemName: "waveform")
                        .font(.system(size: 36))
                        .foregroundStyle(GrokColors.amberText)
                    Text("Batch-only recording")
                        .font(GrokTypography.title)
                        .foregroundStyle(GrokColors.ink)
                    Text("Audio is saving safely to local storage. When you tap Stop & Write Notes, Grok will transcribe, diarize speakers, and write notes in one pass.")
                        .font(GrokTypography.secondary)
                        .foregroundStyle(GrokColors.inkMuted)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, GrokSpacing.xl)
                    Text("Switch to Live transcript in Settings to stream text in real time.")
                        .font(GrokTypography.meta)
                        .foregroundStyle(GrokColors.inkFaint)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let meeting {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: GrokSpacing.md) {
                            if meeting.utterances.isEmpty && recording.liveThem.isEmpty {
                                Text("Listening… speech will appear here as people talk.")
                                    .font(GrokTypography.secondary)
                                    .foregroundStyle(GrokColors.inkMuted)
                                    .padding(.top, GrokSpacing.xl)
                                    .frame(maxWidth: .infinity, alignment: .center)
                            } else {
                                let blocks = TranscriptText.blocks(from: meeting.utterances)
                                ForEach(blocks) { block in
                                    liveBlockRow(block, in: meeting)
                                }
                                if !recording.liveThem.isEmpty {
                                    interimRow(in: meeting)
                                        .id("interim-live-line")
                                }
                            }
                            Color.clear.frame(height: 1).id("transcript-bottom")
                        }
                        .padding(.horizontal, GrokSpacing.lg)
                        .padding(.vertical, GrokSpacing.sm)
                    }
                    .onChange(of: meeting.utterances.count) { _, _ in
                        withAnimation(.easeOut(duration: 0.2)) {
                            proxy.scrollTo("transcript-bottom", anchor: .bottom)
                        }
                    }
                    .onChange(of: recording.liveThem) { _, _ in
                        proxy.scrollTo("transcript-bottom", anchor: .bottom)
                    }
                }
            }
        }
    }

    private func liveBlockRow(_ block: TranscriptBlock, in meeting: Meeting) -> some View {
        let label = SpeakerLabel.chipTitle(
            for: block.speakerKey,
            in: meeting,
            liveSpeakers: liveSpeakers.infos,
            myName: Prefs.myName
        )
        let provisional = SpeakerLabel.isProvisional(
            for: block.speakerKey,
            in: meeting,
            liveSpeakers: liveSpeakers.infos
        )
        let color = SpeakerColor.color(for: block.speakerKey, among: meeting.speakerKeys)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: GrokSpacing.sm) {
                Button {
                    editingSpeaker = SpeakerEditTarget(meetingID: meeting.id, speakerKey: block.speakerKey)
                } label: {
                    Text(provisional ? "\(label)?" : label)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(color)
                }
                .buttonStyle(.plain)

                Text(Meeting.timestamp(block.start))
                    .font(GrokTypography.meta.monospacedDigit())
                    .foregroundStyle(GrokColors.inkFaint)
            }
            Text(block.lines.map { $0.text }.joined(separator: " "))
                .font(GrokTypography.body)
                .foregroundStyle(GrokColors.ink)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func interimRow(in meeting: Meeting) -> some View {
        let key = recording.liveThemKey
        let label = key.map {
            SpeakerLabel.chipTitle(for: $0, in: meeting, liveSpeakers: liveSpeakers.infos, myName: Prefs.myName)
        } ?? "Speaking…"
        let color = key.map { SpeakerColor.color(for: $0, among: meeting.speakerKeys) } ?? GrokColors.inkMuted

        return VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color)
            Text(recording.liveThem)
                .font(GrokTypography.body)
                .italic()
                .foregroundStyle(GrokColors.inkMuted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var bottomControls: some View {
        HStack(spacing: GrokSpacing.md) {
            Button {
                state.togglePause()
            } label: {
                Label(state.recordingPaused ? "Resume" : "Pause", systemImage: state.recordingPaused ? "play.fill" : "pause.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.bordered)
            .tint(GrokColors.ink)
            .disabled(stopping)

            Button {
                stopping = true
                Task {
                    await state.stopMeeting()
                    stopping = false
                }
            } label: {
                if stopping {
                    ProgressView()
                        .tint(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                } else {
                    Label("Stop & Write Notes", systemImage: "stop.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(GrokColors.recording)
            .disabled(stopping)
        }
        .padding(.horizontal, GrokSpacing.lg)
        .padding(.vertical, GrokSpacing.md)
        .background(GrokColors.paper2)
        .overlay(alignment: .top) {
            Rectangle().fill(GrokColors.hairline).frame(height: 1)
        }
    }
}

private struct AudioLevelBar: View {
    let level: Double
    let paused: Bool

    private static let barCount = 24

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<Self.barCount, id: \.self) { index in
                let threshold = Double(index) / Double(Self.barCount)
                let active = !paused && level > threshold
                let barColor: Color = index > 19 ? GrokColors.recording : GrokColors.amber
                RoundedRectangle(cornerRadius: 2)
                    .fill(active ? barColor : GrokColors.hairline)
                    .frame(height: active ? 10 : 6)
            }
        }
        .frame(height: 12)
        .animation(.easeOut(duration: 0.08), value: level)
        .accessibilityElement()
        .accessibilityLabel(paused ? "Audio level paused" : "Audio level \(Int((level * 100).rounded())) percent")
    }
}
