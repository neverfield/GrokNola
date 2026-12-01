import Foundation

public enum AudioSource: String, Codable, Sendable {
    case mic
    case system
}

public enum CaptureProfile: String, Codable, Hashable, Sendable {
    /// Desktop call with separate mic (`me`) and system audio tracks.
    case desktopCall
    /// Single room microphone capturing everyone in person.
    case inPersonRoom
}

public enum Attribution: String, Codable, Sendable {
    case me
    case activeSpeaker
    case onScreen
    case inferred
    case manual
    case unknown

    public var label: String {
        switch self {
        case .me: return "you"
        case .activeSpeaker: return "active speaker"
        case .onScreen: return "seen on screen"
        case .inferred: return "inferred by Grok"
        case .manual: return "set by you"
        case .unknown: return "unidentified"
        }
    }
}

public enum AttributionMode: String, Codable, Sendable {
    case detecting
    case named
    case meThem
    case micOnly

    public var label: String {
        switch self {
        case .detecting: return "Identifying speakers"
        case .named: return "Named speakers"
        case .meThem: return "Me / Them"
        case .micOnly: return "Microphone only"
        }
    }
}

public struct Utterance: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var source: AudioSource
    public var speakerKey: String
    /// Seconds since the meeting started.
    public var start: Double
    public var end: Double
    public var text: String

    public init(
        id: UUID = UUID(),
        source: AudioSource,
        speakerKey: String,
        start: Double,
        end: Double,
        text: String
    ) {
        self.id = id
        self.source = source
        self.speakerKey = speakerKey
        self.start = start
        self.end = end
        self.text = text
    }
}

public struct SpeakerInfo: Codable, Hashable, Sendable {
    public var name: String?
    public var attribution: Attribution
    public var confidence: Double?
    public var evidence: String?
    // Added after the first release: keep these Optional so older meeting.json files still decode.
    /// True while a name found during recording is still a guess. Nil reads as confirmed.
    public var provisional: Bool?
    /// Meeting time when the name was first found during recording. Nil for names found after the meeting.
    public var identifiedLiveAt: Double?

    public init(
        name: String? = nil,
        attribution: Attribution,
        confidence: Double? = nil,
        evidence: String? = nil,
        provisional: Bool? = nil,
        identifiedLiveAt: Double? = nil
    ) {
        self.name = name
        self.attribution = attribution
        self.confidence = confidence
        self.evidence = evidence
        self.provisional = provisional
        self.identifiedLiveAt = identifiedLiveAt
    }

    public var isProvisional: Bool { provisional ?? false }
}

public struct ChatMessage: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var role: String
    public var content: String

    public init(id: UUID = UUID(), role: String, content: String) {
        self.id = id
        self.role = role
        self.content = content
    }
}

public struct Meeting: Codable, Identifiable, Sendable {
    public var id: UUID
    public var title: String
    public var autoTitle: Bool
    public var startedAt: Date
    public var endedAt: Date?
    public var appName: String?
    public var attendees: [String]
    public var userNotes: String
    public var enhancedNotes: String?
    public var utterances: [Utterance]
    public var speakers: [String: SpeakerInfo]
    public var mode: AttributionMode
    public var chat: [ChatMessage]
    // Added after the first release: keep these Optional so older meeting.json files still decode.
    public var topics: [String]?
    /// Themed sections of the conversation, in order. When set, `topics` comes from their titles.
    public var chapters: [Chapter]?
    public var tags: [String]?
    public var pinned: Bool?
    /// The chosen summary template. Nil uses the default from Settings.
    public var templateID: String?
    /// The template the current enhanced notes were written with.
    public var notesTemplateID: String?
    /// Meeting time of the first sample in each kept recording, keyed by `AudioSource` raw value. Nil reads as 0.
    public var audioOffsets: [String: Double]?
    /// Invitee emails from the calendar event, excluding you.
    public var attendeeEmails: [String]?
    /// The enhanced notes exactly as Grok last wrote them.
    public var generatedNotes: String?
    /// When the user last changed the enhanced notes after Grok wrote them. Cleared when Grok writes notes.
    public var notesEditedAt: Date?
    /// Live speaker keys merged into another key while recording, so later segments of that voice join the target.
    public var speakerAliases: [String: String]?
    /// When speakers were last merged or lines moved after Grok wrote the notes. Cleared when Grok writes notes.
    public var speakersEditedAt: Date?
    /// When you confirmed, before recording, that everyone knew about the AI notes. Nil when not asked.
    public var consentConfirmedAt: Date?
    /// Invitee domains outside your company when recording started.
    public var externalDomains: [String]?
    /// How audio was captured for this meeting. Nil reads as `.desktopCall`.
    public var captureProfile: CaptureProfile?

    public init(
        id: UUID = UUID(),
        title: String,
        autoTitle: Bool,
        startedAt: Date,
        endedAt: Date? = nil,
        appName: String? = nil,
        attendees: [String] = [],
        userNotes: String = "",
        enhancedNotes: String? = nil,
        utterances: [Utterance] = [],
        speakers: [String: SpeakerInfo] = [:],
        mode: AttributionMode = .detecting,
        chat: [ChatMessage] = [],
        topics: [String]? = nil,
        chapters: [Chapter]? = nil,
        tags: [String]? = nil,
        pinned: Bool? = nil,
        templateID: String? = nil,
        notesTemplateID: String? = nil,
        audioOffsets: [String: Double]? = nil,
        attendeeEmails: [String]? = nil,
        generatedNotes: String? = nil,
        notesEditedAt: Date? = nil,
        speakerAliases: [String: String]? = nil,
        speakersEditedAt: Date? = nil,
        consentConfirmedAt: Date? = nil,
        externalDomains: [String]? = nil,
        captureProfile: CaptureProfile? = nil
    ) {
        self.id = id
        self.title = title
        self.autoTitle = autoTitle
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.appName = appName
        self.attendees = attendees
        self.userNotes = userNotes
        self.enhancedNotes = enhancedNotes
        self.utterances = utterances
        self.speakers = speakers
        self.mode = mode
        self.chat = chat
        self.topics = topics
        self.chapters = chapters
        self.tags = tags
        self.pinned = pinned
        self.templateID = templateID
        self.notesTemplateID = notesTemplateID
        self.audioOffsets = audioOffsets
        self.attendeeEmails = attendeeEmails
        self.generatedNotes = generatedNotes
        self.notesEditedAt = notesEditedAt
        self.speakerAliases = speakerAliases
        self.speakersEditedAt = speakersEditedAt
        self.consentConfirmedAt = consentConfirmedAt
        self.externalDomains = externalDomains
        self.captureProfile = captureProfile
    }
}

public struct TalkStat: Hashable, Sendable {
    public var key: String
    public var name: String
    public var seconds: Double
    /// Fraction of all talk time, 0 to 1.
    public var share: Double
    public var words: Int

    public init(key: String, name: String, seconds: Double, share: Double, words: Int) {
        self.key = key
        self.name = name
        self.seconds = seconds
        self.share = share
        self.words = words
    }
}

public extension Meeting {
    static let meKey = "me"

    var effectiveCaptureProfile: CaptureProfile { captureProfile ?? .desktopCall }
    var tagList: [String] { tags ?? [] }
    var isPinned: Bool { pinned ?? false }

    /// The user changed the enhanced notes since Grok wrote them, so a regenerate would lose work.
    /// Notes edited back to exactly what Grok wrote do not count.
    var hasEditedNotes: Bool {
        guard notesEditedAt != nil, let enhancedNotes, !enhancedNotes.isEmpty else { return false }
        return generatedNotes.map { $0 != enhancedNotes } ?? true
    }

    /// Records a user change to the enhanced notes.
    mutating func markNotesEdited(at date: Date = Date()) {
        notesEditedAt = date
    }

    /// Records notes Grok just wrote.
    mutating func setGeneratedNotes(_ markdown: String?) {
        enhancedNotes = markdown
        generatedNotes = markdown
        notesEditedAt = nil
        speakersEditedAt = nil
    }

    /// Appends the edited enhanced notes to the rough notes, so the next regenerate keeps their changes.
    mutating func saveEditedNotesToUserNotes(at date: Date = Date()) {
        guard let enhancedNotes, !enhancedNotes.isEmpty else { return }
        let block = "\(Meeting.previousEditsHeading) (\(date.formatted(date: .abbreviated, time: .shortened)))\n\n\(enhancedNotes.trimmingCharacters(in: .whitespacesAndNewlines))"
        let notes = userNotes.trimmingCharacters(in: .newlines)
        userNotes = notes.isEmpty ? block + "\n" : notes + "\n\n" + block + "\n"
    }

    static let previousEditsHeading = "## Previous edited notes"

    func hasTag(_ name: String) -> Bool {
        tagList.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    func displayName(for key: String, myName: String) -> String {
        if let name = speakers[key]?.name, !name.isEmpty { return name }
        if key == Meeting.meKey { return myName.isEmpty ? "Me" : myName }
        return "Them"
    }

    /// Clears `name` from every speaker who has it, ignoring case and surrounding spaces, so those voices read as
    /// unidentified. Transcript text is not changed. Returns how many speakers changed.
    @discardableResult
    mutating func forgetSpeaker(named name: String) -> Int {
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return 0 }
        let keys = speakers.filter { $0.value.name?.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(target) == .orderedSame }.keys
        for key in keys {
            speakers[key] = SpeakerInfo(name: nil, attribution: key == Meeting.meKey ? .me : .unknown)
        }
        if !keys.isEmpty { refreshAttributionMode() }
        return keys.count
    }

    var speakerKeys: [String] {
        var seen = Set<String>()
        return utterances.map(\.speakerKey).filter { seen.insert($0).inserted }
    }

    var unresolvedRemoteKeys: [String] {
        speakerKeys.filter { $0 != Meeting.meKey && (speakers[$0]?.name ?? "").isEmpty }
    }

    var hasNamedRemoteSpeaker: Bool {
        speakerKeys.contains { $0 != Meeting.meKey && !(speakers[$0]?.name ?? "").isEmpty }
    }

    func transcript(myName: String, rawKeys: Bool = false) -> String {
        utterances.map { u in
            let who = rawKeys ? u.speakerKey : displayName(for: u.speakerKey, myName: myName)
            return "[\(Meeting.timestamp(u.start))] \(who): \(u.text)"
        }.joined(separator: "\n")
    }

    /// The notes with the full transcript, for Copy Markdown, Share, and the manual export.
    func markdown(myName: String) -> String {
        var out = notesMarkdown(myName: myName)
        if !utterances.isEmpty {
            out += "## Transcript\n\n"
            out += utterances.map { u in
                "**\(displayName(for: u.speakerKey, myName: myName))** [\(Meeting.timestamp(u.start))]: \(u.text)"
            }.joined(separator: "\n\n")
            out += "\n"
        }
        return out
    }

    /// The notes without the transcript, which is all that is copied to Google Drive automatically.
    func notesMarkdown(myName: String) -> String {
        var out = "# \(title)\n\n"
        out += "_\(startedAt.formatted(date: .long, time: .shortened))"
        if let appName { out += " · \(appName)" }
        out += "_\n\n"
        if !attendees.isEmpty { out += "**Attendees:** \(attendees.joined(separator: ", "))\n\n" }
        if !tagList.isEmpty { out += "**Tags:** \(tagList.joined(separator: ", "))\n\n" }
        if !utterances.isEmpty {
            out += "## Call summary\n\n"
            out += "- Duration: \(Meeting.durationLabel(duration))\n"
            let people = talkStats(myName: myName).map { "\($0.name) (\(Meeting.durationLabel($0.seconds)), \(Int(($0.share * 100).rounded()))%)" }
            out += "- Participants: \(people.joined(separator: ", "))\n"
            if let topics, !topics.isEmpty { out += "- Topics: \(topics.joined(separator: "; "))\n" }
            out += Chapters.markdown(chapters ?? [])
            out += "\n"
        }
        if let enhancedNotes {
            out += enhancedNotes + "\n\n"
        } else if !userNotes.isEmpty {
            out += "## My notes\n\n\(userNotes)\n\n"
        }
        return out
    }

    mutating func insert(_ utterance: Utterance) {
        let index = utterances.lastIndex(where: { $0.start <= utterance.start }).map { $0 + 1 } ?? 0
        utterances.insert(utterance, at: index)
    }

    /// Wall-clock length of the meeting, or the end of the last utterance when it has no end time.
    var duration: Double {
        if let endedAt { return max(0, endedAt.timeIntervalSince(startedAt)) }
        return utterances.map(\.end).max() ?? 0
    }

    /// Talk time per speaker, longest first.
    func talkStats(myName: String) -> [TalkStat] {
        var seconds: [String: Double] = [:]
        var words: [String: Int] = [:]
        for u in utterances {
            seconds[u.speakerKey, default: 0] += max(0, u.end - u.start)
            words[u.speakerKey, default: 0] += u.text.split(whereSeparator: \.isWhitespace).count
        }
        let total = seconds.values.reduce(0, +)
        return speakerKeys.map { key in
            let s = seconds[key] ?? 0
            return TalkStat(
                key: key,
                name: displayName(for: key, myName: myName),
                seconds: s,
                share: total > 0 ? s / total : 0,
                words: words[key] ?? 0
            )
        }
        .sorted { $0.seconds != $1.seconds ? $0.seconds > $1.seconds : $0.name < $1.name }
    }

    /// "1h 5m", "4m 12s", or "45s".
    static func durationLabel(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded()))
        if s >= 3600 { return "\(s / 3600)h \((s % 3600) / 60)m" }
        if s >= 60 { return s % 60 == 0 ? "\(s / 60)m" : "\(s / 60)m \(s % 60)s" }
        return "\(s)s"
    }

    static func timestamp(_ seconds: Double) -> String {
        let s = max(0, Int(seconds))
        if s >= 3600 { return String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60) }
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}
