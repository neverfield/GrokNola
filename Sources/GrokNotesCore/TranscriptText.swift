import Foundation

/// A run of consecutive utterances by one speaker, as the Transcript tab shows it.
public struct TranscriptBlock: Identifiable, Sendable {
    public let id: UUID
    public let speakerKey: String
    public let start: Double
    public var end: Double
    public var lines: [(id: UUID, text: String)]

    public init(id: UUID, speakerKey: String, start: Double, end: Double, lines: [(id: UUID, text: String)]) {
        self.id = id
        self.speakerKey = speakerKey
        self.start = start
        self.end = end
        self.lines = lines
    }
}

/// Transcript blocks, their chapters, and the plain text the copy buttons put on the pasteboard.
public enum TranscriptText {
    /// What to copy.
    public enum Scope: Equatable, Sendable {
        /// Every block, with the meeting title and date first.
        case all
        /// The blocks of the chapter at this index, under its heading.
        case chapter(Int)
        /// One block.
        case block(UUID)
        /// A block and the rest of its chapter.
        case toChapterEnd(UUID)
    }

    public static func blocks(from utterances: [Utterance]) -> [TranscriptBlock] {
        var blocks: [TranscriptBlock] = []
        for u in utterances {
            if var last = blocks.last, last.speakerKey == u.speakerKey {
                last.lines.append((id: u.id, text: u.text))
                last.end = max(last.end, u.end)
                blocks[blocks.count - 1] = last
            } else {
                blocks.append(TranscriptBlock(id: u.id, speakerKey: u.speakerKey, start: u.start, end: u.end, lines: [(u.id, u.text)]))
            }
        }
        return blocks
    }

    /// The chapter a block belongs to, by its start. Chapter starts are whole seconds copied from `[mm:ss]` stamps,
    /// so a block up to one second before a chapter start belongs to that chapter.
    public static func chapterIndex(ofBlockAt start: Double, in chapters: [Chapter]) -> Int? {
        Chapters.index(at: start + 1, in: chapters)
    }

    /// `## Pricing (04:12–10:30)`
    public static func heading(_ chapter: Chapter) -> String {
        "## \(chapter.title) (\(Meeting.timestamp(chapter.start))–\(Meeting.timestamp(chapter.end)))"
    }

    /// `[04:12] Dana: text`, the block's lines joined with spaces.
    public static func line(_ block: TranscriptBlock, in meeting: Meeting, myName: String) -> String {
        let text = block.lines.map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
        return "[\(Meeting.timestamp(block.start))] \(meeting.displayName(for: block.speakerKey, myName: myName)): \(text)"
    }

    /// Plain text for `scope`. Pass no chapters to leave headings out, for example while recording.
    public static func text(_ meeting: Meeting, myName: String, chapters: [Chapter], scope: Scope) -> String {
        let blocks = blocks(from: meeting.utterances)
        let assigned = blocks.map { chapterIndex(ofBlockAt: $0.start, in: chapters) }
        let selected: [Int]
        var headings = false
        switch scope {
        case .all:
            selected = Array(blocks.indices)
            headings = true
        case .chapter(let c):
            selected = blocks.indices.filter { assigned[$0] == c }
            headings = true
        case .block(let id):
            selected = blocks.firstIndex { $0.id == id }.map { [$0] } ?? []
        case .toChapterEnd(let id):
            guard let i = blocks.firstIndex(where: { $0.id == id }) else { return "" }
            selected = Array(blocks.indices[i...].prefix { assigned[$0] == assigned[i] })
        }

        var out: [String] = []
        if scope == .all {
            out.append("\(meeting.title) · \(meeting.startedAt.formatted(date: .long, time: .shortened))")
        }
        if case .chapter(let c) = scope, selected.isEmpty, chapters.indices.contains(c) {
            out.append(heading(chapters[c]))
        }
        var current: Int?
        for i in selected {
            if headings, let c = assigned[i], c != current {
                if !out.isEmpty { out.append("") }
                out.append(heading(chapters[c]))
                current = c
            } else if scope == .all, out.count == 1 {
                out.append("")
            }
            out.append(line(blocks[i], in: meeting, myName: myName))
        }
        return out.joined(separator: "\n")
    }
}

/// Transcript blocks per meeting, rebuilt only when the meetings change. The Transcript tab re-evaluates
/// for playback ticks and other state; regrouping a long transcript each time is wasted work.
@MainActor
public enum TranscriptBlockCache {
    private static var entries: [UUID: (revision: Int, count: Int, blocks: [TranscriptBlock])] = [:]

    public static func blocks(meetingID: UUID, revision: Int, utterances: [Utterance]) -> [TranscriptBlock] {
        if let entry = entries[meetingID], entry.revision == revision, entry.count == utterances.count {
            PerfProbe.hit("transcript.cached")
            return entry.blocks
        }
        PerfProbe.hit("transcript.computed")
        let blocks = TranscriptText.blocks(from: utterances)
        if entries.count > 16 { entries.removeAll() }
        entries[meetingID] = (revision, utterances.count, blocks)
        return blocks
    }
}
