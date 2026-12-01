import GrokNotesCore
import SwiftUI
import UIKit

struct MeetingDetailView: View {
    @EnvironmentObject private var state: IOSAppState
    @EnvironmentObject private var templateCatalog: TemplateCatalog

    let meetingID: UUID

    enum Tab: String, CaseIterable, Identifiable {
        case notes = "Notes"
        case transcript = "Transcript"
        case ask = "Ask Grok"
        var id: String { rawValue }
    }

    @State private var selectedTab: Tab = .notes
    @State private var editingNotes = false
    @State private var notesDraft = ""
    @State private var editingTitle = false
    @State private var titleDraft = ""
    @State private var transcriptQuery = ""
    @State private var highlightedBlockID: UUID?
    @State private var askInput = ""

    @State private var editingSpeaker: SpeakerEditTarget?
    @State private var showingSpeakerReview = false
    @State private var sharePayload: SharePayload?
    @State private var pendingShareCleanupURL: URL?
    @State private var showingTemplatePicker = false

    private var meeting: Meeting? { state.meeting(meetingID) }

    var body: some View {
        Group {
            if let meeting {
                VStack(spacing: 0) {
                    if let progress = state.processingStage[meetingID] {
                        ProcessingCardView(
                            progress: progress,
                            isRunning: state.processing.contains(meetingID),
                            canRetry: { step in
                                step.isRetryable || (step == .transcribing && state.hasKeptAudio(meetingID))
                            },
                            onRetry: { step in Task { await state.retry(step, for: meetingID) } },
                            onDismiss: { state.dismissProcessingStage(meetingID) }
                        )
                        .padding(.horizontal, GrokSpacing.lg)
                        .padding(.top, GrokSpacing.sm)
                    }

                    speakerReviewBanner(meeting)

                    Picker("Section", selection: $selectedTab) {
                        ForEach(Tab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, GrokSpacing.lg)
                    .padding(.vertical, GrokSpacing.sm)

                    switch selectedTab {
                    case .notes:
                        notesTab(meeting)
                    case .transcript:
                        transcriptTab(meeting)
                    case .ask:
                        askTab(meeting)
                    }
                }
                .background(GrokColors.paper.ignoresSafeArea())
                .navigationTitle(meeting.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button {
                            shareBundle(includeAudio: true)
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Export .groknola bundle")

                        Menu {
                            Button {
                                shareBundle(includeAudio: true)
                            } label: {
                                Label("Export .groknola (AirDrop / Share)", systemImage: "shippingbox")
                            }
                            if state.hasKeptAudio(meetingID) {
                                Button {
                                    shareBundle(includeAudio: false)
                                } label: {
                                    Label("Export .groknola (Notes only)", systemImage: "doc")
                                }
                            }
                            Button {
                                shareMarkdown(meeting)
                            } label: {
                                Label("Share Markdown", systemImage: "doc.plaintext")
                            }
                            Button {
                                UIPasteboard.general.string = meeting.markdown(myName: Prefs.myName)
                                state.showBanner("Copied Markdown to clipboard.", severity: .info, autoDismiss: 4)
                            } label: {
                                Label("Copy Markdown", systemImage: "doc.on.doc")
                            }

                            Divider()

                            Button {
                                showingSpeakerReview = true
                            } label: {
                                Label("Review Speakers", systemImage: "person.2")
                            }
                            Button {
                                showingTemplatePicker = true
                            } label: {
                                Label("Regenerate Notes…", systemImage: "arrow.clockwise")
                            }
                            .disabled(state.processing.contains(meetingID))
                            Button {
                                titleDraft = meeting.title
                                editingTitle = true
                            } label: {
                                Label("Rename Meeting", systemImage: "pencil")
                            }

                            Divider()

                            Button {
                                state.togglePin(meetingID)
                            } label: {
                                Label(meeting.isPinned ? "Unpin" : "Pin", systemImage: meeting.isPinned ? "pin.slash" : "pin")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                }
                .sheet(item: $editingSpeaker) { target in
                    SpeakerEditSheet(meetingID: target.meetingID, speakerKey: target.speakerKey)
                }
                .sheet(isPresented: $showingSpeakerReview) {
                    SpeakerReviewSheet(meetingID: meetingID)
                }
                .sheet(item: $sharePayload, onDismiss: {
                    if let url = pendingShareCleanupURL {
                        try? FileManager.default.removeItem(at: url)
                        pendingShareCleanupURL = nil
                    }
                }) { payload in
                    ShareSheet(items: payload.items) {
                        if let url = payload.cleanupURL {
                            try? FileManager.default.removeItem(at: url)
                            if pendingShareCleanupURL == url {
                                pendingShareCleanupURL = nil
                            }
                        }
                    }
                }
                .confirmationDialog("Regenerate Notes", isPresented: $showingTemplatePicker, titleVisibility: .visible) {
                    ForEach(templateCatalog.all) { template in
                        Button(template.name) {
                            Task { await state.regenerateNotes(for: meetingID, templateID: template.id) }
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                }
                .alert("Rename Meeting", isPresented: $editingTitle) {
                    TextField("Title", text: $titleDraft)
                    Button("Save") { state.updateTitle(titleDraft, in: meetingID) }
                    Button("Cancel", role: .cancel) {}
                }
            } else {
                ContentUnavailableView("Meeting not found", systemImage: "doc.questionmark")
                    .background(GrokColors.paper.ignoresSafeArea())
            }
        }
    }

    // MARK: - Speaker Review Banner

    @ViewBuilder
    private func speakerReviewBanner(_ meeting: Meeting) -> some View {
        let inferredKeys = meeting.speakerKeys.filter { key in
            guard let info = meeting.speakers[key] else { return false }
            return info.attribution == .inferred && !(info.name ?? "").isEmpty
        }
        let unnamedCount = meeting.unresolvedRemoteKeys.count

        if meeting.speakersChangedSinceNotes {
            HStack(spacing: GrokSpacing.sm) {
                Image(systemName: "person.2.fill")
                    .foregroundStyle(GrokColors.amberText)
                Text("Speakers changed — notes still use old names.")
                    .font(GrokTypography.meta)
                    .foregroundStyle(GrokColors.ink)
                Spacer()
                Button("Regenerate") {
                    Task { await state.regenerateNotes(for: meetingID) }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(GrokColors.accent)
            }
            .padding(.horizontal, GrokSpacing.md)
            .padding(.vertical, GrokSpacing.sm)
            .background(GrokColors.amberSoft.opacity(0.65))
            .clipShape(RoundedRectangle(cornerRadius: GrokRadius.row))
            .padding(.horizontal, GrokSpacing.lg)
            .padding(.top, GrokSpacing.sm)
        } else if !inferredKeys.isEmpty || unnamedCount > 0 {
            Button {
                showingSpeakerReview = true
            } label: {
                HStack(spacing: GrokSpacing.sm) {
                    Image(systemName: "person.wave.2")
                        .foregroundStyle(GrokColors.amberText)
                    VStack(alignment: .leading, spacing: 2) {
                        if !inferredKeys.isEmpty {
                            let names = inferredKeys.compactMap { meeting.speakers[$0]?.name }.joined(separator: ", ")
                            Text("Inferred speakers: \(names)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(GrokColors.ink)
                                .lineLimit(1)
                        } else {
                            Text("\(unnamedCount) unidentified \(unnamedCount == 1 ? "speaker" : "speakers")")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(GrokColors.ink)
                        }
                        Text("Tap to confirm, mark \"That's me\", or merge")
                            .font(.caption2)
                            .foregroundStyle(GrokColors.inkMuted)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(GrokColors.inkMuted)
                }
                .padding(.horizontal, GrokSpacing.md)
                .padding(.vertical, GrokSpacing.sm)
                .background(GrokColors.paper2)
                .overlay(
                    RoundedRectangle(cornerRadius: GrokRadius.row)
                        .stroke(GrokColors.hairline, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: GrokRadius.row))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, GrokSpacing.lg)
            .padding(.top, GrokSpacing.sm)
        }
    }

    // MARK: - Notes Tab

    private func notesTab(_ meeting: Meeting) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: GrokSpacing.lg) {
                meetingHeaderBlock(meeting)

                if editingNotes {
                    VStack(alignment: .trailing, spacing: GrokSpacing.sm) {
                        TextEditor(text: $notesDraft)
                            .font(GrokTypography.body)
                            .foregroundStyle(GrokColors.ink)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 320)
                            .padding(GrokSpacing.sm)
                            .background(GrokColors.paper2)
                            .clipShape(RoundedRectangle(cornerRadius: GrokRadius.row))

                        HStack {
                            Button("Cancel") { editingNotes = false }
                                .foregroundStyle(GrokColors.inkMuted)
                            Spacer()
                            Button("Save Notes") {
                                if meeting.enhancedNotes != nil {
                                    state.updateEnhancedNotes(notesDraft, in: meetingID)
                                } else {
                                    state.updateUserNotes(notesDraft, in: meetingID)
                                }
                                editingNotes = false
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(GrokColors.accent)
                        }
                    }
                } else if let enhanced = meeting.enhancedNotes, !enhanced.isEmpty {
                    MarkdownNotesReader(
                        markdown: enhanced,
                        onToggleCheckbox: { lineIndex in
                            state.toggleCheckbox(atLine: lineIndex, in: meetingID)
                        },
                        onTapTimestamp: { seconds in
                            jumpToTranscript(seconds: seconds, in: meeting)
                        }
                    )

                    HStack {
                        Button {
                            notesDraft = enhanced
                            editingNotes = true
                        } label: {
                            Label("Edit Notes", systemImage: "pencil")
                                .font(GrokTypography.meta.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()
                    }
                    .padding(.top, GrokSpacing.sm)
                } else if !meeting.userNotes.isEmpty {
                    VStack(alignment: .leading, spacing: GrokSpacing.sm) {
                        Text("Rough Notes")
                            .font(GrokTypography.readingHeading)
                            .foregroundStyle(GrokColors.inkMuted)
                        Text(meeting.userNotes)
                            .font(GrokTypography.body)
                            .foregroundStyle(GrokColors.ink)
                            .textSelection(.enabled)
                        Button {
                            notesDraft = meeting.userNotes
                            editingNotes = true
                        } label: {
                            Label("Edit Rough Notes", systemImage: "pencil")
                                .font(GrokTypography.meta.weight(.medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    VStack(spacing: GrokSpacing.md) {
                        Text("No notes written yet.")
                            .font(GrokTypography.secondary)
                            .foregroundStyle(GrokColors.inkMuted)
                        if !meeting.utterances.isEmpty && !state.processing.contains(meetingID) {
                            Button {
                                Task { await state.regenerateNotes(for: meetingID) }
                            } label: {
                                Label("Write Notes with Grok", systemImage: "sparkles")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(GrokColors.accent)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, GrokSpacing.xxl)
                }
            }
            .padding(.horizontal, GrokSpacing.lg)
            .padding(.bottom, GrokSpacing.xxl)
        }
    }

    private func meetingHeaderBlock(_ meeting: Meeting) -> some View {
        VStack(alignment: .leading, spacing: GrokSpacing.sm) {
            Text(meeting.title)
                .font(GrokTypography.display)
                .foregroundStyle(GrokColors.ink)

            HStack(spacing: GrokSpacing.sm) {
                Text(meeting.startedAt.formatted(date: .abbreviated, time: .shortened))
                Text("·")
                Text(Meeting.durationLabel(meeting.duration))
                if let app = meeting.appName, !app.isEmpty {
                    Text("·")
                    Text(app)
                }
            }
            .font(GrokTypography.meta)
            .foregroundStyle(GrokColors.inkMuted)

            let stats = meeting.talkStats(myName: Prefs.myName)
            if !stats.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: GrokSpacing.xs) {
                        ForEach(stats, id: \.key) { stat in
                            let label = SpeakerLabel.chipTitle(for: stat.key, in: meeting, myName: Prefs.myName)
                            let color = SpeakerColor.color(for: stat.key, among: meeting.speakerKeys)
                            Button {
                                editingSpeaker = SpeakerEditTarget(meetingID: meetingID, speakerKey: stat.key)
                            } label: {
                                HStack(spacing: 5) {
                                    Circle().fill(color).frame(width: 7, height: 7)
                                    Text(label)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(GrokColors.ink)
                                    Text("\(Int((stat.share * 100).rounded()))%")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(GrokColors.inkMuted)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(GrokColors.paper2)
                                .overlay(Capsule().stroke(GrokColors.hairline, lineWidth: 1))
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if !meeting.tagList.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: GrokSpacing.xs) {
                        ForEach(meeting.tagList, id: \.self) { tag in
                            Text("#\(tag)")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(GrokColors.amberText)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(GrokColors.amberSoft.opacity(0.6))
                                .clipShape(Capsule())
                        }
                    }
                }
            }
        }
        .padding(.top, GrokSpacing.xs)
    }

    // MARK: - Transcript Tab

    private func transcriptTab(_ meeting: Meeting) -> some View {
        let blocks = TranscriptText.blocks(from: meeting.utterances)
        let chapters = meeting.chapters ?? []
        let filteredBlocks: [TranscriptBlock] = {
            let q = transcriptQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return blocks }
            return blocks.filter { block in
                block.lines.contains { !TranscriptSearch.ranges(of: q, in: $0.text).isEmpty }
                    || SpeakerLabel.chipTitle(for: block.speakerKey, in: meeting, myName: Prefs.myName)
                        .localizedCaseInsensitiveContains(q)
            }
        }()

        return VStack(spacing: 0) {
            HStack(spacing: GrokSpacing.sm) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(GrokColors.inkMuted)
                TextField("Find in transcript", text: $transcriptQuery)
                    .font(GrokTypography.secondary)
                if !transcriptQuery.isEmpty {
                    Button {
                        transcriptQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(GrokColors.inkMuted)
                    }
                }
            }
            .padding(.horizontal, GrokSpacing.md)
            .padding(.vertical, GrokSpacing.sm)
            .background(GrokColors.paper2)
            .clipShape(RoundedRectangle(cornerRadius: GrokRadius.row))
            .padding(.horizontal, GrokSpacing.lg)
            .padding(.bottom, GrokSpacing.sm)

            if filteredBlocks.isEmpty {
                ContentUnavailableView(
                    blocks.isEmpty ? "No transcript yet" : "No matching lines",
                    systemImage: "text.bubble"
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: GrokSpacing.md) {
                            ForEach(Array(filteredBlocks.enumerated()), id: \.element.id) { index, block in
                                if transcriptQuery.isEmpty, !chapters.isEmpty,
                                   let chapterIdx = TranscriptText.chapterIndex(ofBlockAt: block.start, in: chapters),
                                   index == 0 || TranscriptText.chapterIndex(ofBlockAt: filteredBlocks[index - 1].start, in: chapters) != chapterIdx {
                                    HStack(spacing: GrokSpacing.sm) {
                                        RoundedRectangle(cornerRadius: 2)
                                            .fill(ChapterColor.color(chapterIdx))
                                            .frame(width: 4, height: 18)
                                        Text(chapters[chapterIdx].title)
                                            .font(GrokTypography.readingHeading)
                                            .foregroundStyle(GrokColors.ink)
                                        Spacer()
                                        Text(Meeting.timestamp(chapters[chapterIdx].start))
                                            .font(GrokTypography.meta.monospacedDigit())
                                            .foregroundStyle(GrokColors.inkFaint)
                                    }
                                    .padding(.top, index == 0 ? 0 : GrokSpacing.sm)
                                }

                                transcriptBlockView(block, in: meeting)
                                    .id(block.id)
                            }
                        }
                        .padding(.horizontal, GrokSpacing.lg)
                        .padding(.bottom, GrokSpacing.xxl)
                    }
                    .onAppear {
                        if let target = highlightedBlockID {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                    .onChange(of: highlightedBlockID) { _, target in
                        guard let target else { return }
                        withAnimation(.easeInOut(duration: 0.25)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private func transcriptBlockView(_ block: TranscriptBlock, in meeting: Meeting) -> some View {
        let label = SpeakerLabel.chipTitle(for: block.speakerKey, in: meeting, myName: Prefs.myName)
        let color = SpeakerColor.color(for: block.speakerKey, among: meeting.speakerKeys)
        let isHighlighted = highlightedBlockID == block.id

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: GrokSpacing.sm) {
                Button {
                    editingSpeaker = SpeakerEditTarget(meetingID: meetingID, speakerKey: block.speakerKey)
                } label: {
                    HStack(spacing: 4) {
                        Text(label)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(color)
                        Image(systemName: "pencil")
                            .font(.caption2)
                            .foregroundStyle(GrokColors.inkFaint)
                    }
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
        .padding(isHighlighted ? GrokSpacing.sm : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isHighlighted ? GrokColors.amberSoft.opacity(0.45) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: GrokRadius.row))
    }

    // MARK: - Ask Grok Tab

    private func askTab(_ meeting: Meeting) -> some View {
        let isAsking = state.asking.contains(meetingID)
        let quickPrompts = [
            "List all action items and owners",
            "Draft a short follow-up email",
            "What decisions were made?",
        ]

        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: GrokSpacing.md) {
                        if meeting.chat.isEmpty {
                            VStack(alignment: .leading, spacing: GrokSpacing.md) {
                                Text("Ask Grok about this meeting")
                                    .font(GrokTypography.title)
                                    .foregroundStyle(GrokColors.ink)
                                Text("Answers use this meeting's transcript and notes, with timestamps.")
                                    .font(GrokTypography.secondary)
                                    .foregroundStyle(GrokColors.inkMuted)

                                ForEach(quickPrompts, id: \.self) { prompt in
                                    Button {
                                        Task { await state.ask(prompt, about: meetingID) }
                                    } label: {
                                        HStack {
                                            Text(prompt)
                                                .font(GrokTypography.secondary)
                                                .foregroundStyle(GrokColors.ink)
                                            Spacer()
                                            Image(systemName: "arrow.up.circle.fill")
                                                .foregroundStyle(GrokColors.accent)
                                        }
                                        .padding(GrokSpacing.md)
                                        .background(GrokColors.paper2)
                                        .clipShape(RoundedRectangle(cornerRadius: GrokRadius.row))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: GrokRadius.row)
                                                .stroke(GrokColors.hairline, lineWidth: 1)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isAsking)
                                }
                            }
                            .padding(.top, GrokSpacing.lg)
                        } else {
                            ForEach(meeting.chat) { message in
                                chatBubble(message)
                                    .id(message.id)
                            }
                        }

                        if isAsking {
                            HStack(spacing: GrokSpacing.sm) {
                                ProgressView()
                                Text("Thinking…")
                                    .font(GrokTypography.secondary)
                                    .foregroundStyle(GrokColors.inkMuted)
                            }
                            .id("asking-indicator")
                        }
                    }
                    .padding(.horizontal, GrokSpacing.lg)
                    .padding(.vertical, GrokSpacing.md)
                }
                .onChange(of: meeting.chat.count) { _, _ in
                    if let last = meeting.chat.last {
                        withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
                    }
                }
            }

            HStack(spacing: GrokSpacing.sm) {
                TextField("Ask a question…", text: $askInput, axis: .vertical)
                    .lineLimit(1...4)
                    .padding(.horizontal, GrokSpacing.md)
                    .padding(.vertical, GrokSpacing.sm)
                    .background(GrokColors.paper2)
                    .clipShape(RoundedRectangle(cornerRadius: GrokRadius.panel))
                    .overlay(
                        RoundedRectangle(cornerRadius: GrokRadius.panel)
                            .stroke(GrokColors.hairline, lineWidth: 1)
                    )

                Button {
                    let q = askInput
                    askInput = ""
                    Task { await state.ask(q, about: meetingID) }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(askInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isAsking ? GrokColors.inkFaint : GrokColors.accent)
                }
                .disabled(askInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isAsking)
            }
            .padding(.horizontal, GrokSpacing.lg)
            .padding(.vertical, GrokSpacing.sm)
            .background(GrokColors.paper)
            .overlay(alignment: .top) {
                Rectangle().fill(GrokColors.hairline).frame(height: 1)
            }
        }
    }

    private func chatBubble(_ message: ChatMessage) -> some View {
        let isUser = message.role == "user"
        return HStack {
            if isUser { Spacer(minLength: 40) }
            Text(message.content)
                .font(GrokTypography.body)
                .foregroundStyle(GrokColors.ink)
                .textSelection(.enabled)
                .padding(GrokSpacing.md)
                .background(isUser ? GrokColors.amberSoft : GrokColors.paper2)
                .clipShape(RoundedRectangle(cornerRadius: GrokRadius.panel))
                .overlay(
                    RoundedRectangle(cornerRadius: GrokRadius.panel)
                        .stroke(isUser ? GrokColors.amberText.opacity(0.25) : GrokColors.hairline, lineWidth: 1)
                )
            if !isUser { Spacer(minLength: 24) }
        }
    }

    // MARK: - Helpers

    private func jumpToTranscript(seconds: Double, in meeting: Meeting) {
        let blocks = TranscriptText.blocks(from: meeting.utterances)
        if let idx = Citations.index(at: seconds, in: blocks, start: { $0.start }, end: { $0.end }) {
            highlightedBlockID = blocks[idx].id
        }
        transcriptQuery = ""
        selectedTab = .transcript
    }

    private func shareBundle(includeAudio: Bool) {
        do {
            let url = try state.exportBundleURL(for: meetingID, includeAudio: includeAudio)
            let cleanup = url.deletingLastPathComponent()
            pendingShareCleanupURL = cleanup
            sharePayload = SharePayload(items: [url], cleanupURL: cleanup)
        } catch {
            state.showBanner("Could not export bundle: \(error.localizedDescription)", severity: .error)
        }
    }

    private func shareMarkdown(_ meeting: Meeting) {
        pendingShareCleanupURL = nil
        sharePayload = SharePayload(items: [meeting.markdown(myName: Prefs.myName)])
    }
}

// MARK: - Processing Card

private struct ProcessingCardView: View {
    let progress: ProcessingProgress
    let isRunning: Bool
    let canRetry: (ProcessingProgress.Step) -> Bool
    let onRetry: (ProcessingProgress.Step) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: GrokSpacing.sm) {
            HStack {
                Text(isRunning ? "Finishing your notes…" : "Processing status")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(GrokColors.ink)
                Spacer()
                if !isRunning {
                    Button("Dismiss", action: onDismiss)
                        .font(GrokTypography.meta)
                        .foregroundStyle(GrokColors.inkMuted)
                }
            }

            ForEach(progress.visibleSteps) { step in
                HStack(spacing: GrokSpacing.sm) {
                    statusIcon(progress.status(step))
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(step.title)
                            .font(GrokTypography.meta)
                            .foregroundStyle(GrokColors.ink)
                        if case .failed(let message) = progress.status(step) {
                            Text(message)
                                .font(.caption2)
                                .foregroundStyle(GrokColors.error)
                        }
                    }
                    Spacer()
                    if case .failed = progress.status(step), !isRunning, canRetry(step) {
                        Button("Retry") { onRetry(step) }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(GrokColors.amberText)
                    }
                }
            }
        }
        .padding(GrokSpacing.md)
        .background(GrokColors.paper2)
        .overlay(
            RoundedRectangle(cornerRadius: GrokRadius.panel)
                .stroke(progress.hasFailure ? GrokColors.error.opacity(0.4) : GrokColors.hairline, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: GrokRadius.panel))
    }

    @ViewBuilder
    private func statusIcon(_ status: ProcessingProgress.Status) -> some View {
        switch status {
        case .pending:
            Image(systemName: "circle")
                .font(.caption)
                .foregroundStyle(GrokColors.inkFaint)
        case .running:
            ProgressView()
                .controlSize(.mini)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(GrokColors.success)
        case .skipped:
            Image(systemName: "minus.circle")
                .font(.caption)
                .foregroundStyle(GrokColors.inkFaint)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.caption)
                .foregroundStyle(GrokColors.error)
        }
    }
}

// MARK: - Notes Markdown Reader

private struct MarkdownNotesReader: View {
    let markdown: String
    let onToggleCheckbox: (Int) -> Void
    let onTapTimestamp: (Double) -> Void

    var body: some View {
        let rawLines = NotesMarkdown.lines(markdown)
        VStack(alignment: .leading, spacing: GrokSpacing.sm) {
            ForEach(Array(rawLines.enumerated()), id: \.offset) { index, raw in
                let parsed = NotesMarkdown.parse(raw)
                lineView(parsed, index: index)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func lineView(_ line: NotesMarkdown.Line, index: Int) -> some View {
        switch line.kind {
        case .blank:
            Spacer().frame(height: 2)
        case .heading(let level):
            if level > 1 {
                Text(Citations.strip(line.text))
                    .font(level == 2 ? GrokTypography.readingHeading : GrokTypography.heading)
                    .foregroundStyle(GrokColors.ink)
                    .padding(.top, level == 2 ? GrokSpacing.sm : GrokSpacing.xs)
            }
        case .checkbox(let done):
            HStack(alignment: .top, spacing: GrokSpacing.sm) {
                Button {
                    onToggleCheckbox(index)
                } label: {
                    Image(systemName: done ? "checkmark.square.fill" : "square")
                        .font(.body)
                        .foregroundStyle(done ? GrokColors.success : GrokColors.amberText)
                }
                .buttonStyle(.plain)
                .padding(.top, 1)

                citedText(line.text, strikethrough: done)
            }
            .padding(.leading, CGFloat(line.indent) * 14)
        case .bullet:
            HStack(alignment: .top, spacing: GrokSpacing.sm) {
                Text("•")
                    .foregroundStyle(GrokColors.amberText)
                citedText(line.text, strikethrough: false)
            }
            .padding(.leading, CGFloat(line.indent) * 14)
        case .numbered(let marker):
            HStack(alignment: .top, spacing: GrokSpacing.sm) {
                Text(marker)
                    .font(GrokTypography.secondary.monospacedDigit())
                    .foregroundStyle(GrokColors.inkMuted)
                citedText(line.text, strikethrough: false)
            }
            .padding(.leading, CGFloat(line.indent) * 14)
        case .rule:
            Divider().overlay(GrokColors.hairline)
        case .fence, .table, .paragraph:
            citedText(line.text, strikethrough: false)
        }
    }

    @ViewBuilder
    private func citedText(_ text: String, strikethrough: Bool) -> some View {
        let spans = Citations.spans(in: text)
        let stripped = Citations.strip(text)
        let attributed = (try? AttributedString(markdown: stripped)) ?? AttributedString(stripped)
        let times = spans.flatMap(\.times)

        VStack(alignment: .leading, spacing: 4) {
            Text(attributed)
                .font(GrokTypography.body)
                .foregroundStyle(strikethrough ? GrokColors.inkMuted : GrokColors.ink)
                .strikethrough(strikethrough)
                .textSelection(.enabled)

            if !times.isEmpty {
                HStack(spacing: 6) {
                    ForEach(Array(times.prefix(4).enumerated()), id: \.offset) { _, seconds in
                        Button {
                            onTapTimestamp(seconds)
                        } label: {
                            Text(Citations.label(seconds))
                                .font(GrokTypography.citation)
                                .foregroundStyle(GrokColors.amberText)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(GrokColors.citationFill)
                                .clipShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}
