import Foundation

/// Reads the same UserDefaults keys that `SettingsView` binds with `@AppStorage`.
public enum Prefs {
    public static let defaultModel = "grok-4.7"
    /// The only models GrokNola uses for notes, naming, tags, and Ask Grok.
    public static let notesModels = ["grok-4.7", "grok-4.6", "grok-4.3", "grok-4.20-non-reasoning"]
    private static let lock = NSLock()
    nonisolated(unsafe) private static var customDefaults: UserDefaults?

    /// Overrides the backing `UserDefaults` suite (for example an App Group suite on iOS/watchOS).
    public static func configure(defaults: UserDefaults?) {
        lock.withLock { customDefaults = defaults }
    }

    private static var defaults: UserDefaults {
        lock.withLock { customDefaults } ?? .standard
    }

    public static var myName: String {
        if let stored = nonEmpty(defaults.string(forKey: "myName")) {
            return stored
        }
        #if os(macOS)
        return NSFullUserName()
        #else
        return ""
        #endif
    }

    /// The chosen notes model. An id that is not in `notesModels`, such as one typed in an older build, means the default.
    public static var model: String { allowedModel(defaults.string(forKey: "chatModel")) }

    public static func allowedModel(_ id: String?) -> String {
        guard let id = nonEmpty(id), notesModels.contains(id) else { return defaultModel }
        return id
    }

    public static var language: String { defaults.string(forKey: "language") ?? "en" }
    /// Stream live transcription over WebSocket while recording on mobile. When off, records locally and transcribes on stop.
    public static var liveTranscription: Bool { defaults.object(forKey: "liveTranscription") as? Bool ?? true }
    /// Audio session mode on iOS: `.measurement` gives flat gain for far-field conference tables; `.standard` uses iOS default processing.
    public enum IOSAudioMode: String, CaseIterable, Identifiable, Sendable {
        case measurement
        case standard

        public var id: String { rawValue }

        public var label: String {
            switch self {
            case .measurement: return "Conference table (Measurement)"
            case .standard: return "Standard"
            }
        }
    }
    public static var iosAudioMode: IOSAudioMode {
        defaults.string(forKey: "iosAudioMode").flatMap(IOSAudioMode.init(rawValue:)) ?? .measurement
    }
    public static var echoCancellation: Bool { defaults.object(forKey: "echoCancellation") as? Bool ?? true }
    public static var keepAudio: Bool { defaults.object(forKey: "keepAudio") as? Bool ?? false }
    /// Post a notification offering to start notes when a meeting app starts a call.
    public static var notifyOnMeetingDetected: Bool { defaults.object(forKey: "notifyOnMeetingDetected") as? Bool ?? true }
    /// Offer to stop a recording that seems to have outlived its call, and stop it if nobody answers.
    public static var autoStopForgotten: Bool { defaults.object(forKey: "autoStopForgotten") as? Bool ?? true }
    /// Minutes with nobody speaking before a recording counts as forgotten.
    public static var autoStopSilenceMinutes: Int {
        let minutes = defaults.integer(forKey: "autoStopSilenceMinutes")
        return minutes > 0 ? minutes : 5
    }
    /// Days to keep audio recordings. Nil keeps them until the meeting is deleted.
    public static var audioRetentionDays: Int? {
        let days = defaults.integer(forKey: "audioRetentionDays")
        return days > 0 ? days : nil
    }
    /// Days to keep meetings (transcript and notes), counted from when they started. Nil keeps them.
    public static var textRetentionDays: Int? {
        let days = defaults.integer(forKey: "textRetentionDays")
        return days > 0 ? days : nil
    }
    /// While on, nothing is deleted: no retention, no trash purge, and a delete only moves to the trash.
    public static var legalHold: Bool { defaults.bool(forKey: "legalHold") }
    /// Keep recordings after the notes are written: Keep audio is on, or legal hold is.
    public static var keepsAudio: Bool { Retention.shouldKeepAudio(keepAudio: keepAudio, legalHold: legalHold) }
    /// Playback brings the microphone and system audio to the same speech level.
    public static var balanceVoices: Bool {
        get { defaults.object(forKey: "balanceVoices") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "balanceVoices") }
    }
    /// Playback gain range for "My voice" and "Others", in dB relative to the balanced level.
    public static let voiceGainRange: ClosedRange<Double> = -12...12
    /// Extra playback gain for the microphone track, in dB. Older builds stored a step from -6 to +12 under this key.
    public static var myVoiceGain: Double {
        get { clampVoiceGain(defaults.double(forKey: "myVoiceGain")) }
        set { defaults.set(clampVoiceGain(newValue), forKey: "myVoiceGain") }
    }
    /// Extra playback gain for the system audio track (the other participants), in dB.
    public static var othersGain: Double {
        get { clampVoiceGain(defaults.double(forKey: "othersGain")) }
        set { defaults.set(clampVoiceGain(newValue), forKey: "othersGain") }
    }
    public static var myVoiceMuted: Bool {
        get { defaults.bool(forKey: "myVoiceMuted") }
        set { defaults.set(newValue, forKey: "myVoiceMuted") }
    }
    public static var othersMuted: Bool {
        get { defaults.bool(forKey: "othersMuted") }
        set { defaults.set(newValue, forKey: "othersMuted") }
    }
    public static var inferNames: Bool { defaults.object(forKey: "inferNames") as? Bool ?? true }
    /// Save snapshots of the call window and send them to xAI to name speakers. Off unless turned on; always off in a pilot build.
    public static var useSnapshots: Bool { !PilotBuild.isOn && (defaults.object(forKey: "useSnapshots") as? Bool ?? false) }
    /// Read the meeting app's "who is talking" labels through Accessibility. Off unless turned on; always off in a pilot build.
    public static var useAccessibilitySpeakers: Bool {
        !PilotBuild.isOn && (defaults.object(forKey: "useAccessibilitySpeakers") as? Bool ?? false)
    }
    /// Put names on speakers while recording, not only after the meeting.
    public static var liveSpeakerID: Bool { defaults.object(forKey: "liveSpeakerID") as? Bool ?? true }
    /// While recording, ask Grok about snapshots for a voice that stays unnamed, at most once a minute. Off unless turned on.
    public static var liveSpeakerSnapshots: Bool { defaults.object(forKey: "liveSpeakerSnapshots") as? Bool ?? false }
    /// When a recording starts, remind you to ask for consent if invitees are outside your company.
    public static var consentReminder: Bool { defaults.object(forKey: "consentReminder") as? Bool ?? true }
    /// Before recording starts, ask you to confirm that everyone knows about the AI notes. Always on in a pilot build.
    public static var consentConfirmation: Bool { PilotBuild.isOn || (defaults.object(forKey: "consentConfirmation") as? Bool ?? true) }
    /// Skip that confirmation when every invitee is in your company domains. Never in a pilot build.
    public static var skipInternalConsentConfirmation: Bool {
        get { !PilotBuild.isOn && defaults.bool(forKey: "skipInternalConsentConfirmation") }
        set { defaults.set(newValue, forKey: "skipInternalConsentConfirmation") }
    }
    /// Your company's email domains, typed in Settings, such as "example.com, example.org".
    public static var companyDomains: Set<String> { ConsentReminder.domains(in: defaults.string(forKey: "companyDomains")) }
    /// Which meetings may be recorded. `.internalOnly` is the strictest setting, and a pilot build always uses it.
    public static var recordingScope: RecordingScope {
        if PilotBuild.isOn { return .internalOnly }
        return defaults.string(forKey: "recordingScope").flatMap(RecordingScope.init(rawValue:)) ?? .warnExternal
    }
    /// Domains never recorded, subdomains included, whatever the scope. Edited in Settings as a list, plus any set at
    /// build time.
    public static var blockedDomains: Set<String> {
        ConsentReminder.domains(in: defaults.string(forKey: "blockedDomains")).union(RecordingPolicy.buildBlockedDomains)
    }
    /// Policy switch for the Google Drive copy, set with `defaults write com.neverfield.groknola allowDriveExport -bool false`.
    /// Pilot builds turn it off. When off, Settings hides the Drive options and nothing is copied.
    public static var allowDriveExport: Bool { !PilotBuild.isOn && (defaults.object(forKey: "allowDriveExport") as? Bool ?? true) }
    public static var exportToGoogleDrive: Bool { allowDriveExport && (defaults.object(forKey: "exportToGoogleDrive") as? Bool ?? false) }
    public static var googleDriveSubfolder: String? { nonEmpty(defaults.string(forKey: "googleDriveSubfolder")) }
    /// The Google Drive for desktop mount picked in Settings, such as `GoogleDrive-ana@example.com`. Nil chooses by account.
    public static var googleDriveMount: String? { nonEmpty(defaults.string(forKey: "googleDriveMount")) }
    public static var autoTag: Bool { defaults.object(forKey: "autoTag") as? Bool ?? true }
    public static var dynamicTags: Bool { defaults.object(forKey: "dynamicTags") as? Bool ?? true }
    public static var defaultTemplateID: String { nonEmpty(defaults.string(forKey: "defaultTemplate")) ?? SummaryTemplate.generalID }
    public static var calendarSource: CalendarChoice {
        defaults.string(forKey: "calendarSource").flatMap(CalendarChoice.init(rawValue:)) ?? .automatic
    }

    /// Names confirmed in past meetings. Matched on this device only: never sent as transcription key terms or in prompts.
    /// Kept sealed by `KnownPeople`, not in UserDefaults.
    public static var knownPeople: [String] {
        get { KnownPeople.all }
        set { KnownPeople.set(newValue) }
    }

    /// Remembers names confirmed in a meeting. Only plausible names are kept.
    public static func remember(_ names: [String]) {
        var people = knownPeople.filter(SpeakerResolver.isPlausibleName)
        for name in names where SpeakerResolver.isPlausibleName(name)
            && !people.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame }) {
            people.append(name)
        }
        knownPeople = people
    }

    /// `people` without `name`, ignoring case and surrounding spaces.
    public static func removing(_ name: String, from people: [String]) -> [String] {
        let target = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return people.filter { $0.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(target) != .orderedSame }
    }

    private static func clampVoiceGain(_ dB: Double) -> Double {
        dB.isFinite ? min(max(dB, voiceGainRange.lowerBound), voiceGainRange.upperBound) : 0
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        return s
    }
}

public func uniqueNames(_ names: [String]) -> [String] {
    var seen = Set<String>()
    return names
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
}
