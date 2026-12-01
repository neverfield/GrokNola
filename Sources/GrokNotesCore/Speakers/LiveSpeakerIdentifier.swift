import Foundation

/// One active-speaker observation from a platform monitor (e.g. macOS Accessibility).
public struct ActiveSpeakerSample: Equatable, Sendable {
    public let time: Double
    public let speaking: [String]

    public init(time: Double, speaking: [String]) {
        self.time = time
        self.speaking = speaking
    }
}

/// Supplies active-speaker samples recorded since `index`.
public protocol ActiveSpeakerSampleSource: AnyObject {
    func samples(from index: Int) -> (samples: [ActiveSpeakerSample], next: Int)
}

/// One live vision speaker match (e.g. from macOS call-window snapshots).
public struct LiveVisionMatch: Equatable, Sendable {
    public let name: String
    public let confidence: Double
    public let evidence: String?

    public init(name: String, confidence: Double, evidence: String? = nil) {
        self.name = name
        self.confidence = confidence
        self.evidence = evidence
    }
}

/// Optional platform provider that inspects visual context (such as call-window snapshots) for unnamed voices.
@MainActor
public protocol LiveVisionProvider: AnyObject {
    func hasEvidence(for key: String, in meeting: Meeting) -> Bool
    func identify(key: String, in meeting: Meeting, config: LiveSpeakerIdentifier.Config) async -> LiveVisionMatch?
}

/// Weighted votes for who each diarized voice is. A name is shown as a guess once it leads, and confirmed
/// once it has enough weight and a clear majority. A confirmed name stays confirmed while it keeps a majority,
/// so one stray vote does not make it flicker.
public struct SpeakerVoteTally: Sendable {
    public struct Thresholds: Sendable {
        /// Weight and share a name needs to be confirmed.
        public var confirmWeight: Double
        public var confirmShare: Double
        /// A confirmed name stays confirmed while its share is at least this.
        public var keepShare: Double
        /// Weight and share a name needs to be shown as a guess.
        public var guessWeight: Double
        public var guessShare: Double

        public init(
            confirmWeight: Double = 4.0,
            confirmShare: Double = 0.7,
            keepShare: Double = 0.55,
            guessWeight: Double = 2.0,
            guessShare: Double = 0.5
        ) {
            self.confirmWeight = confirmWeight
            self.confirmShare = confirmShare
            self.keepShare = keepShare
            self.guessWeight = guessWeight
            self.guessShare = guessShare
        }
    }

    public struct Decision: Equatable, Sendable {
        public var name: String
        public var confirmed: Bool
        public var weight: Double
        /// The leading name's part of all weight for the voice, 0 to 1.
        public var share: Double
        public var attribution: Attribution
        public var evidence: String

        public init(
            name: String,
            confirmed: Bool,
            weight: Double,
            share: Double,
            attribution: Attribution,
            evidence: String
        ) {
            self.name = name
            self.confirmed = confirmed
            self.weight = weight
            self.share = share
            self.attribution = attribution
            self.evidence = evidence
        }
    }

    private struct Bucket: Sendable {
        var name: String
        var weight = 0.0
        var byAttribution: [Attribution: Double] = [:]
        var activeSpeakerSamples = 0
        var notes: [String] = []

        mutating func add(_ weight: Double, _ attribution: Attribution, note: String?) {
            self.weight += weight
            byAttribution[attribution, default: 0] += weight
            if attribution == .activeSpeaker { activeSpeakerSamples += 1 }
            if let note, !notes.contains(note) { notes.append(note) }
        }
    }

    private struct Prior: Sendable {
        var name: String
        var weight: Double
        var attribution: Attribution
        var note: String
    }

    public var thresholds = Thresholds()
    private var votes: [String: [String: Bucket]] = [:]
    private var priors: [String: Prior] = [:]
    private var confirmed: [String: String] = [:]

    public init(thresholds: Thresholds = Thresholds()) {
        self.thresholds = thresholds
    }

    public mutating func vote(_ key: String, name: String, weight: Double = 1, attribution: Attribution, note: String? = nil) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, weight > 0 else { return }
        let slot = name.lowercased()
        var bucket = votes[key]?[slot] ?? Bucket(name: name)
        // A full name replaces a bare first name for the same person.
        if name.count > bucket.name.count { bucket.name = name }
        bucket.add(weight, attribution, note: note)
        votes[key, default: [:]][slot] = bucket
    }

    /// Evidence that holds while a condition does, such as "this is a one-on-one call". Replaces the voice's earlier prior.
    public mutating func setPrior(_ key: String, name: String, weight: Double, attribution: Attribution, note: String) {
        priors[key] = Prior(name: name, weight: weight, attribution: attribution, note: note)
    }

    public mutating func clearPrior(_ key: String) {
        priors[key] = nil
    }

    /// Folds one voice's votes into another, after the user merged them.
    public mutating func merge(_ from: String, into target: String) {
        guard from != target else { return }
        for (slot, bucket) in votes[from] ?? [:] {
            var merged = votes[target]?[slot] ?? Bucket(name: bucket.name)
            merged.weight += bucket.weight
            merged.activeSpeakerSamples += bucket.activeSpeakerSamples
            for (attribution, weight) in bucket.byAttribution { merged.byAttribution[attribution, default: 0] += weight }
            for note in bucket.notes where !merged.notes.contains(note) { merged.notes.append(note) }
            votes[target, default: [:]][slot] = merged
        }
        if priors[target] == nil { priors[target] = priors[from] }
        forget(from)
    }

    public mutating func forget(_ key: String) {
        votes[key] = nil
        priors[key] = nil
        confirmed[key] = nil
    }

    public func hasVotes(_ key: String) -> Bool {
        votes[key] != nil || priors[key] != nil
    }

    /// The current name for a voice, or nil when no name leads clearly enough to show.
    public mutating func evaluate(_ key: String) -> Decision? {
        var buckets = votes[key] ?? [:]
        if let prior = priors[key] {
            let slot = prior.name.lowercased()
            var bucket = buckets[slot] ?? Bucket(name: prior.name)
            bucket.add(prior.weight, prior.attribution, note: prior.note)
            buckets[slot] = bucket
        }
        let total = buckets.values.reduce(0) { $0 + $1.weight }
        guard total > 0, let (slot, leader) = buckets.max(by: { $0.value.weight < $1.value.weight }) else {
            confirmed[key] = nil
            return nil
        }
        let share = leader.weight / total
        let wasConfirmed = confirmed[key] == slot
        let isConfirmed = (leader.weight >= thresholds.confirmWeight && share >= thresholds.confirmShare)
            || (wasConfirmed && share >= thresholds.keepShare)
        confirmed[key] = isConfirmed ? slot : nil
        guard isConfirmed || (leader.weight >= thresholds.guessWeight && share >= thresholds.guessShare) else { return nil }

        let attribution = leader.byAttribution.max(by: { $0.value < $1.value })?.key ?? .inferred
        var evidence: [String] = []
        if leader.activeSpeakerSamples > 0 {
            let all = buckets.values.reduce(0) { $0 + $1.activeSpeakerSamples }
            evidence.append("Shown as talking in \(leader.activeSpeakerSamples) of \(all) live samples")
        }
        evidence += leader.notes
        return Decision(
            name: leader.name,
            confirmed: isConfirmed,
            weight: leader.weight,
            share: share,
            attribution: attribution,
            evidence: evidence.joined(separator: "; ")
        )
    }
}

/// Names remote voices while the meeting is recorded, instead of only after it ends.
///
/// Evidence, as votes in a `SpeakerVoteTally`:
/// - The meeting app's "who is talking" indicator, polled once a second via `ActiveSpeakerSampleSource`, matched to the
///   diarized voice whose words cover that moment. One vote per sample.
/// - A self-introduction in what the voice said ("Hi, this is Dana"), strongest when the name is an invitee.
/// - A one-on-one call: one other invitee and one remote voice per connection (desktop calls only).
/// - Now and then, a `LiveVisionProvider` reading call-window snapshots for a voice that is still unnamed, at most once a minute.
///
/// It reports names through `onChange`. The caller keeps names the user set.
@MainActor
public final class LiveSpeakerIdentifier {
    /// Enough state to put live naming back how it was before a speaker merge was undone.
    public struct UndoSnapshot {
        public var tally: SpeakerVoteTally
        public var speech: [String: (first: Double, seconds: Double)]
        public var pending: [Utterance]
        public var firstNamedAt: [String: Double]
        public var published: [String: SpeakerInfo]
        public var lastCountedSample: [String: Double]

        public init(
            tally: SpeakerVoteTally,
            speech: [String: (first: Double, seconds: Double)],
            pending: [Utterance],
            firstNamedAt: [String: Double],
            published: [String: SpeakerInfo],
            lastCountedSample: [String: Double]
        ) {
            self.tally = tally
            self.speech = speech
            self.pending = pending
            self.firstNamedAt = firstNamedAt
            self.published = published
            self.lastCountedSample = lastCountedSample
        }
    }

    public struct Config: Sendable {
        public var myName: String
        /// Calendar invitees, without the user.
        public var attendees: [String]
        /// Names a self-introduction is matched against: invitees and people from past meetings.
        public var knownPeople: [String]
        public var appName: String?
        /// Ask Grok about the call-window snapshots for voices that stay unnamed.
        public var useVision: Bool
        /// Desktop dual-track call vs single room microphone.
        public var captureProfile: CaptureProfile

        public init(
            myName: String,
            attendees: [String],
            knownPeople: [String],
            appName: String?,
            useVision: Bool,
            captureProfile: CaptureProfile = .desktopCall
        ) {
            self.myName = myName
            self.attendees = attendees
            self.knownPeople = knownPeople
            self.appName = appName
            self.useVision = useVision
            self.captureProfile = captureProfile
        }
    }

    public static let introWeight = 3.0
    public static let unlistedIntroWeight = 2.0
    public static let soleParticipantWeight = 4.0
    public static let visionInterval: Double = 60
    public static let maxVisionRequests = 8
    /// A voice must have talked this long, and been heard this long ago, before Grok is asked about it.
    public static let visionMinSpeech: Double = 6
    public static let visionMinAge: Double = 30

    /// Every voice that currently has a name, confirmed or not. Called on the main actor when it changes.
    public var onChange: (([String: SpeakerInfo]) -> Void)?

    private let config: Config
    private let monitor: (any ActiveSpeakerSampleSource)?
    private let visionProvider: (any LiveVisionProvider)?
    private let meeting: () -> Meeting?
    private var tally = SpeakerVoteTally()

    private var sampleCursor = 0
    private var soloSamples: [ActiveSpeakerSample] = []
    private var latestSampleTime = -Double.infinity
    private var shownNames: [String: Int] = [:]
    private var pending: [Utterance] = []
    private var lastCountedSample: [String: Double] = [:]

    private var speech: [String: (first: Double, seconds: Double)] = [:]
    private var firstNamedAt: [String: Double] = [:]
    private var published: [String: SpeakerInfo] = [:]
    private var now: Double = 0

    private var visionTask: Task<Void, Never>?
    private var lastVisionAt = -Double.infinity
    private var visionTriedAt: [String: Double] = [:]
    private var visionRequests = 0
    private var stopped = false

    public init(
        config: Config,
        monitor: (any ActiveSpeakerSampleSource)? = nil,
        visionProvider: (any LiveVisionProvider)? = nil,
        meeting: @escaping () -> Meeting?
    ) {
        self.config = config
        self.monitor = monitor
        self.visionProvider = config.useVision ? visionProvider : nil
        self.meeting = meeting
    }

    /// Names that were only guesses when recording stopped, as extra candidates for naming after the meeting.
    public var guessedNames: [String] {
        published.values.filter(\.isProvisional).compactMap(\.name)
    }

    /// A finished utterance from the diarized audio stream.
    public func heard(_ u: Utterance) {
        guard !stopped, u.speakerKey != Meeting.meKey else { return }
        now = max(now, u.end)
        var spoken = speech[u.speakerKey] ?? (u.start, 0)
        spoken.seconds += max(0, u.end - u.start)
        speech[u.speakerKey] = spoken

        let inPerson = config.captureProfile == .inPersonRoom
        let candidates = (inPerson && !config.myName.isEmpty ? [config.myName] : [])
            + config.attendees + config.knownPeople + Array(shownNames.keys)
        if let intro = Self.selfIntroduction(in: u.text, candidates: candidates, myName: config.myName, allowUserName: inPerson) {
            tally.vote(
                u.speakerKey, name: intro.name,
                weight: intro.listed ? Self.introWeight : Self.unlistedIntroWeight,
                attribution: .inferred,
                note: "Introduced themselves: \"\(Self.excerpt(u.text))\""
            )
        }
        if monitor != nil { pending.append(u) }
        refreshSoleParticipant()
        publish()
    }

    /// Called once a second with the meeting time.
    public func tick(at time: Double) {
        guard !stopped else { return }
        now = max(now, time)
        pullSamples()
        countPendingVotes(force: false)
        refreshSoleParticipant()
        publish()
        askVisionIfNeeded()
    }

    public func undoSnapshot() -> UndoSnapshot {
        UndoSnapshot(
            tally: tally,
            speech: speech,
            pending: pending,
            firstNamedAt: firstNamedAt,
            published: published,
            lastCountedSample: lastCountedSample
        )
    }

    public func restore(_ snapshot: UndoSnapshot) {
        tally = snapshot.tally
        speech = snapshot.speech
        pending = snapshot.pending
        firstNamedAt = snapshot.firstNamedAt
        lastCountedSample = snapshot.lastCountedSample
        published = [:]
        publish()
    }

    /// The user merged one voice into another. A voice merged into you is dropped; you are never named here.
    public func merge(_ from: String, into target: String) {
        guard from != target else { return }
        if target == Meeting.meKey {
            tally.forget(from)
            speech[from] = nil
            pending.removeAll { $0.speakerKey == from }
            firstNamedAt[from] = nil
            publish()
            return
        }
        tally.merge(from, into: target)
        if let moved = speech.removeValue(forKey: from) {
            speech[target] = speech[target].map { (min($0.first, moved.first), $0.seconds + moved.seconds) } ?? moved
        }
        for i in pending.indices where pending[i].speakerKey == from { pending[i].speakerKey = target }
        firstNamedAt[from] = nil
        publish()
    }

    /// Drops a vision request in flight, as when the recording is paused. Its answer is not used.
    public func cancelVision() {
        visionTask?.cancel()
        visionTask = nil
    }

    /// Counts the last votes and stops. Names already reported stay with the caller.
    public func finish() {
        guard !stopped else { return }
        pullSamples()
        countPendingVotes(force: true)
        publish()
        stopped = true
        visionTask?.cancel()
        visionTask = nil
    }

    // MARK: Active speaker

    private func pullSamples() {
        guard let monitor else { return }
        let (samples, next) = monitor.samples(from: sampleCursor)
        sampleCursor = next
        for sample in samples {
            latestSampleTime = max(latestSampleTime, sample.time)
            for name in sample.speaking { shownNames[name, default: 0] += 1 }
            if sample.speaking.count == 1 { soloSamples.append(sample) }
        }
        // Keep enough history for utterances that arrive late.
        let horizon = min(pending.map(\.start).min() ?? latestSampleTime, latestSampleTime) - 5
        if let firstKept = soloSamples.firstIndex(where: { $0.time >= horizon }) {
            if firstKept > 0 { soloSamples.removeFirst(firstKept) }
        } else {
            soloSamples.removeAll()
        }
    }

    /// Votes for each utterance once the samples around it have come in. `force` counts the rest at the end.
    private func countPendingVotes(force: Bool) {
        var waiting: [Utterance] = []
        for u in pending {
            guard force || u.end + 1 <= latestSampleTime else {
                // Without samples for a long time, the monitor is not seeing the call.
                if now - u.end < 30 { waiting.append(u) }
                continue
            }
            let after = lastCountedSample[u.speakerKey] ?? -Double.infinity
            for sample in soloSamples where sample.time > after && sample.time >= u.start - 0.5 && sample.time <= u.end + 1 {
                tally.vote(u.speakerKey, name: sample.speaking[0], attribution: .activeSpeaker)
                lastCountedSample[u.speakerKey] = max(lastCountedSample[u.speakerKey] ?? sample.time, sample.time)
            }
        }
        pending = waiting
        if force { pending = [] }
    }

    // MARK: One-on-one calls

    /// With one other invitee and one remote voice per connection, every remote voice is that invitee.
    /// The prior is withdrawn as soon as a second voice or a second name shows up.
    /// Disabled for in-person room recordings where the single speaker heard first may be the user.
    private func refreshSoleParticipant() {
        guard config.captureProfile == .desktopCall else { return }
        let invitees = uniqueNames(config.attendees.filter { !SpeakerResolver.isLikelyUser($0, myName: config.myName) })
        let shown = shownNames.filter { $0.value >= 3 }.map(\.key)
        var sole: (name: String, note: String)?
        if invitees.count == 1 {
            let other = shown.contains { name in
                let n = name.lowercased(), invitee = invitees[0].lowercased()
                return n != invitee && !invitee.hasPrefix(n + " ") && !n.hasPrefix(invitee + " ")
            }
            if !other { sole = (invitees[0], "Only other invitee") }
        } else if invitees.isEmpty, shown.count == 1 {
            sole = (shown[0], "Only other participant shown in the call")
        }
        let voices = speech.filter { $0.value.seconds >= 3 }.map(\.key)
        let byConnection = Dictionary(grouping: voices, by: Self.connection(of:))
        let oneVoice = byConnection.values.allSatisfy { $0.count <= 1 }
        for key in speech.keys {
            if let sole, oneVoice {
                tally.setPrior(key, name: sole.name, weight: Self.soleParticipantWeight, attribution: .onScreen, note: sole.note)
            } else {
                tally.clearPrior(key)
            }
        }
    }

    /// Live keys look like `s<connection>-<speaker>`. Speaker numbers restart on each connection.
    public nonisolated static func connection(of key: String) -> String {
        guard let dash = key.firstIndex(of: "-") else { return key }
        return String(key[..<dash])
    }

    // MARK: Vision

    private func askVisionIfNeeded() {
        guard visionTask == nil, let visionProvider, visionRequests < Self.maxVisionRequests,
              now - lastVisionAt >= Self.visionInterval
        else { return }
        let waiting = speech.filter { key, spoken in
            !(published[key].map { !$0.isProvisional } ?? false)
                && spoken.seconds >= Self.visionMinSpeech
                && now - spoken.first >= Self.visionMinAge
                && now - (visionTriedAt[key] ?? -Double.infinity) >= 2 * Self.visionInterval
        }
        guard let key = waiting.max(by: { $0.value.seconds < $1.value.seconds })?.key,
              let m = meeting(),
              visionProvider.hasEvidence(for: key, in: m)
        else { return }
        lastVisionAt = now
        visionTriedAt[key] = now
        visionRequests += 1
        let config = config
        visionTask = Task { [weak self] in
            let result = await visionProvider.identify(key: key, in: m, config: config)
            guard let self else { return }
            self.visionTask = nil
            guard !self.stopped, !Task.isCancelled, let result, result.confidence >= 0.7 else { return }
            self.tally.vote(
                key, name: result.name,
                weight: result.confidence >= 0.8 ? 4 : 3,
                attribution: .onScreen,
                note: result.evidence.map { "Call window: \($0)" } ?? "Highlighted in the call window"
            )
            self.publish()
        }
    }

    // MARK: Output

    private func publish() {
        var next: [String: SpeakerInfo] = [:]
        for key in speech.keys where tally.hasVotes(key) {
            guard let decision = tally.evaluate(key) else { continue }
            let at = firstNamedAt[key] ?? now
            firstNamedAt[key] = at
            next[key] = SpeakerInfo(
                name: decision.name,
                attribution: decision.attribution,
                confidence: (decision.share * 100).rounded() / 100,
                evidence: decision.evidence,
                provisional: decision.confirmed ? nil : true,
                identifiedLiveAt: at
            )
        }
        guard next != published else { return }
        published = next
        onChange?(next)
    }

    // MARK: Self-introductions

    nonisolated private static let introPatterns: [(regex: NSRegularExpression, needsListed: Bool)] = [
        (#"\b(?i:my name is|my name's)\s+(\p{Lu}[\p{L}'’-]+(?:\s+\p{Lu}[\p{L}'’-]+)?)"#, false),
        (#"\b(?i:this is|it's|it is)\s+(\p{Lu}[\p{L}'’-]+(?:\s+\p{Lu}[\p{L}'’-]+)?)(?=\s*(?:$|[,.!]|\s(?i:here|speaking|from|with|on)\b))"#, true),
        (#"\b(?i:i'm|i’m|i am)\s+(\p{Lu}[\p{L}'’-]+(?:\s+\p{Lu}[\p{L}'’-]+)?)"#, true),
        (#"^(?:(?i:hi|hey|hello)[,!]?\s+)?(\p{Lu}[\p{L}'’-]+(?:\s+\p{Lu}[\p{L}'’-]+)?)\s+(?i:here)\b"#, true),
    ].map { (try! NSRegularExpression(pattern: $0.0), $0.1) }

    /// High-precision greeting-scoped introductions accepted as unlisted guesses during in-person room capture.
    nonisolated private static let roomUnlistedIntroPatterns: [NSRegularExpression] = [
        #"(?:^|[.!?]\s+)(?i:hi|hey|hello)(?:\s+(?i:everyone|all|folks|there))?[,!]?\s+(?i:i'm|i’m|i am)\s+(\p{Lu}[\p{L}'’-]+(?:\s+\p{Lu}[\p{L}'’-]+)?)(?=\s*(?:$|[,.!]|\s(?i:from|with|and|on|at)\b))"#,
        #"\b(?i:i'm|i’m|i am)\s+(\p{Lu}[\p{L}'’-]+(?:\s+\p{Lu}[\p{L}'’-]+)?)\s+(?i:from|with)\s+\p{L}"#,
        #"\b(?i:call me)\s+(\p{Lu}[\p{L}'’-]+)(?=\s*(?:$|[,.!]))"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    nonisolated private static let notNames: Set<String> = [
        "just", "not", "so", "the", "going", "sorry", "good", "fine", "here", "back", "sure", "really", "okay", "ok",
        "happy", "glad", "excited", "trying", "looking", "thinking", "also", "still", "actually", "on", "in", "with",
    ]

    /// A name the speaker gave for themselves, and whether it matched a listed person.
    /// "This is", "I'm", and "<name> here" count only for listed names; "my name is" counts for any name.
    /// When `allowUserName` is true (in-person room capture), the user's own name may match and greeting-scoped
    /// introductions ("Hi, I'm Priya", "I'm Priya from design") are accepted as unlisted guesses.
    public nonisolated static func selfIntroduction(
        in text: String,
        candidates: [String],
        myName: String,
        allowUserName: Bool = false
    ) -> (name: String, listed: Bool)? {
        let range = NSRange(text.startIndex..., in: text)
        for (regex, needsListed) in introPatterns {
            for match in regex.matches(in: text, range: range) {
                guard let r = Range(match.range(at: 1), in: text) else { continue }
                let captured = String(text[r]).trimmingCharacters(in: .punctuationCharacters)
                if captured.hasSuffix("'s") || captured.hasSuffix("’s") { continue }
                // "This is Dana Kim" or "this is Dana Can you hear me": try the longer name, then the first word.
                let words = captured.split(separator: " ").map(String.init)
                for spoken in words.count > 1 ? [captured, words[0]] : [captured] {
                    guard !notNames.contains(spoken.lowercased()) else { continue }
                    if !allowUserName, SpeakerResolver.isLikelyUser(spoken, myName: myName) { continue }
                    if let listed = listedName(spoken, in: candidates) {
                        if !allowUserName, SpeakerResolver.isLikelyUser(listed, myName: myName) { continue }
                        return (listed, true)
                    }
                    if !needsListed, spoken == captured { return (spoken, false) }
                }
            }
        }
        if allowUserName {
            for regex in roomUnlistedIntroPatterns {
                for match in regex.matches(in: text, range: range) {
                    guard let r = Range(match.range(at: 1), in: text) else { continue }
                    let captured = String(text[r]).trimmingCharacters(in: .punctuationCharacters)
                    if captured.hasSuffix("'s") || captured.hasSuffix("’s") { continue }
                    let firstWord = captured.split(separator: " ").first.map(String.init) ?? captured
                    guard !notNames.contains(captured.lowercased()), !notNames.contains(firstWord.lowercased()) else { continue }
                    return (captured, false)
                }
            }
        }
        return nil
    }

    /// The listed person a spoken name refers to: the full name, or a first name only one listed person has.
    nonisolated private static func listedName(_ spoken: String, in candidates: [String]) -> String? {
        let s = spoken.lowercased()
        let people = uniqueNames(candidates)
        if let exact = people.first(where: { $0.lowercased() == s }) { return exact }
        let byFirst = people.filter { $0.lowercased().split(separator: " ").first.map(String.init) == s }
        return byFirst.count == 1 ? byFirst[0] : nil
    }

    private static func excerpt(_ text: String) -> String {
        text.count <= 80 ? text : String(text.prefix(77)) + "…"
    }
}
