import Foundation

/// Puts names on diarized speakers. Evidence, strongest first:
/// 1. Manual names the user set (never overwritten).
/// 2. The meeting app's active-speaker indicator overlapping that speaker's speech.
/// 3. Grok vision reading the highlighted tile in meeting-window snapshots (macOS).
/// 4. Grok reading the transcript ("Thanks, Priya") against invitees and names seen in the app.
/// A speaker with no strong evidence stays "Them".
public enum SpeakerResolver {
    public static func applyActiveSpeakerVotes(to meeting: inout Meeting, samples: [ActiveSpeakerSample]) {
        let solo = samples.filter { $0.speaking.count == 1 }
        guard !solo.isEmpty else { return }

        var votes: [String: [String: Int]] = [:]
        for u in meeting.utterances where u.source == .system {
            for sample in solo where sample.time >= u.start - 0.5 && sample.time <= u.end + 1 {
                votes[u.speakerKey, default: [:]][sample.speaking[0], default: 0] += 1
            }
        }

        for (key, tally) in votes {
            let existing = meeting.speakers[key]
            if existing?.attribution == .manual { continue }
            let total = tally.values.reduce(0, +)
            guard let (name, count) = tally.max(by: { $0.value < $1.value }),
                  count >= 3, Double(count) / Double(total) >= 0.6
            else { continue }
            // A name found during recording is replaced only by clearly stronger evidence for someone else.
            if let existing, existing.identifiedLiveAt != nil, let liveName = existing.name,
               liveName.caseInsensitiveCompare(name) != .orderedSame,
               count < 5 || Double(count) / Double(total) < 0.8 {
                continue
            }
            meeting.speakers[key] = SpeakerInfo(
                name: name,
                attribution: .activeSpeaker,
                confidence: Double(count) / Double(total),
                evidence: "Shown as talking in \(count) of \(total) samples",
                identifiedLiveAt: existing?.identifiedLiveAt
            )
        }
    }

    /// Carries names from a transcript's speaker keys onto the keys of a re-diarized transcript of the same audio.
    /// A new key takes a name when most of its speech overlaps speech that had that name. Manual names in `meeting`
    /// are kept unless `includeManualTargets`; provisional names are not carried.
    /// When `includeMe` is true (single room microphone), an overlapping `me` speaker in `old` is also carried
    /// by merging the matching batch key into `Meeting.meKey`.
    public static func carryNames(
        from old: Meeting,
        into meeting: inout Meeting,
        onlyManual: Bool = false,
        includeManualTargets: Bool = false,
        includeMe: Bool = false
    ) {
        let meSlot = "\0me"
        let named = old.utterances.filter { u in
            if u.speakerKey == Meeting.meKey {
                guard includeMe else { return false }
                let info = old.speakers[Meeting.meKey]
                if info?.isProvisional == true { return false }
                return !onlyManual || info?.attribution == .manual
            }
            guard let info = old.speakers[u.speakerKey],
                  let name = info.name, !name.isEmpty, !info.isProvisional
            else { return false }
            return !onlyManual || info.attribution == .manual
        }
        guard !named.isEmpty else { return }
        for key in meeting.speakerKeys where key != Meeting.meKey {
            if !includeManualTargets, meeting.speakers[key]?.attribution == .manual { continue }
            let turns = meeting.utterances.filter { $0.speakerKey == key }
            let total = turns.reduce(0) { $0 + max(0, $1.end - $1.start) }
            guard total > 0 else { continue }
            var overlap: [String: (seconds: Double, isMe: Bool, info: SpeakerInfo)] = [:]
            for turn in turns {
                for u in named {
                    let seconds = min(turn.end, u.end) - max(turn.start, u.start)
                    guard seconds > 0 else { continue }
                    if u.speakerKey == Meeting.meKey {
                        let info = old.speakers[Meeting.meKey] ?? SpeakerInfo(name: nil, attribution: .me)
                        let previous = overlap[meSlot]
                        let kept = previous.map { info.attribution == .manual && $0.info.attribution != .manual ? info : $0.info } ?? info
                        overlap[meSlot] = ((previous?.seconds ?? 0) + seconds, true, kept)
                    } else if let info = old.speakers[u.speakerKey], let name = info.name {
                        let slot = name.lowercased()
                        let previous = overlap[slot]
                        // Keep the earliest evidence for a name, unless a later one is a name you set.
                        let kept = previous.map { info.attribution == .manual && $0.info.attribution != .manual ? info : $0.info } ?? info
                        overlap[slot] = ((previous?.seconds ?? 0) + seconds, false, kept)
                    }
                }
            }
            let covered = overlap.values.reduce(0) { $0 + $1.seconds }
            guard let best = overlap.values.max(by: { $0.seconds < $1.seconds }),
                  best.seconds >= 0.5 * total, best.seconds >= 0.7 * covered
            else { continue }
            if best.isMe {
                var info = best.info
                info.provisional = nil
                meeting.mergeSpeaker(key, into: Meeting.meKey)
                meeting.speakers[Meeting.meKey] = info
            } else {
                var info = best.info
                info.provisional = nil
                if info.attribution != .manual {
                    info.evidence = [info.evidence, "matched to the full-recording voice"].compactMap { $0 }.joined(separator: "; ")
                }
                meeting.speakers[key] = info
            }
        }
    }

    /// Maps old speaker keys onto re-diarized keys by temporal overlap, then applies user merges from live aliases.
    public static func carryMerges(from old: Meeting, into meeting: inout Meeting) {
        guard let aliases = old.speakerAliases, !aliases.isEmpty else { return }
        let map = mapSpeakerKeys(from: old, onto: meeting)
        var seen = Set<String>()

        /// A live merge can leave one key with all utterances; batch diarization may split that voice again.
        let mergeRoots = Set(aliases.values)
        for root in mergeRoots where root != Meeting.meKey {
            let oldTurns = old.utterances.filter { $0.speakerKey == root }
            let matches = batchKeys(overlapping: oldTurns, in: meeting)
            guard matches.count > 1, let primary = matches.first?.key else { continue }
            for match in matches.dropFirst() {
                let token = "\(match.key)->\(primary)"
                guard !seen.contains(token) else { continue }
                seen.insert(token)
                meeting.mergeSpeaker(match.key, into: primary)
            }
        }

        for (from, to) in aliases {
            guard let newFrom = map[from], let newTo = map[to], newFrom != newTo else { continue }
            let token = "\(newFrom)->\(newTo)"
            guard !seen.contains(token) else { continue }
            seen.insert(token)
            meeting.mergeSpeaker(newFrom, into: newTo)
        }
    }

    private static func batchKeys(overlapping oldTurns: [Utterance], in meeting: Meeting) -> [(key: String, seconds: Double)] {
        guard !oldTurns.isEmpty else { return [] }
        let oldDuration = oldTurns.reduce(0) { $0 + max(0, $1.end - $1.start) }
        var matches: [(key: String, seconds: Double)] = []
        for newKey in meeting.speakerKeys where newKey != Meeting.meKey {
            let newTurns = meeting.utterances.filter { $0.speakerKey == newKey }
            let newDuration = newTurns.reduce(0) { $0 + max(0, $1.end - $1.start) }
            guard newDuration > 0 else { continue }
            var overlap = 0.0
            for turn in newTurns {
                for oldTurn in oldTurns {
                    overlap += max(0, min(turn.end, oldTurn.end) - max(turn.start, oldTurn.start))
                }
            }
            guard overlap >= 0.5 * min(oldDuration, newDuration) else { continue }
            matches.append((newKey, overlap))
        }
        return matches.sorted { $0.seconds > $1.seconds }
    }

    /// Best matching re-diarized key for each live key that had utterances, with alias keys inheriting their target.
    public static func mapSpeakerKeys(from old: Meeting, onto new: Meeting) -> [String: String] {
        var map: [String: String] = [:]
        let oldKeys = Set(old.utterances.map(\.speakerKey).filter { $0 != Meeting.meKey })
        for oldKey in oldKeys {
            let oldTurns = old.utterances.filter { $0.speakerKey == oldKey }
            let oldDuration = oldTurns.reduce(0) { $0 + max(0, $1.end - $1.start) }
            guard oldDuration > 0 else { continue }
            var best: (key: String, seconds: Double)?
            for newKey in new.speakerKeys where newKey != Meeting.meKey {
                let newTurns = new.utterances.filter { $0.speakerKey == newKey }
                var overlap = 0.0
                for turn in newTurns {
                    for oldTurn in oldTurns {
                        overlap += max(0, min(turn.end, oldTurn.end) - max(turn.start, oldTurn.start))
                    }
                }
                guard overlap > 0, overlap > best?.seconds ?? 0 else { continue }
                best = (newKey, overlap)
            }
            guard let best, best.seconds >= 0.5 * oldDuration else { continue }
            map[oldKey] = best.key
        }
        if let aliases = old.speakerAliases {
            for (from, to) in aliases where map[from] == nil {
                if let mapped = map[to] { map[from] = mapped }
            }
        }
        return map
    }

    /// In a one-on-one call, the single remote voice must be the single other participant.
    public static func assignSoleParticipant(in meeting: inout Meeting, participants: [String], evidence: String) {
        let remoteKeys = meeting.speakerKeys.filter { $0 != Meeting.meKey }
        guard remoteKeys.count == 1, participants.count == 1,
              let key = remoteKeys.first, meeting.unresolvedRemoteKeys == [key]
        else { return }
        meeting.speakers[key] = SpeakerInfo(name: participants[0], attribution: .onScreen, confidence: 0.9, evidence: evidence)
    }

    /// Whether text read from a call window or the transcript can be a person's name. Accepted names are remembered
    /// and put into later meetings' prompts, so text that reads like an instruction or a link is rejected:
    /// at most 60 characters and 4 words of letters, spaces, and . ' ’ -, with at least one letter.
    public static func isPlausibleName(_ name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n.count <= 60, n.split(separator: " ").count <= 4,
              n.unicodeScalars.contains(where: CharacterSet.letters.contains)
        else { return false }
        let allowed = CharacterSet.letters.union(.init(charactersIn: " .'’-"))
        return n.unicodeScalars.allSatisfy(allowed.contains)
    }

    /// The user's own tile may show their full name, their bare first name, or "(me)".
    /// Another participant who shares the user's first name ("Andrew Parsons") is not the user.
    public static func isLikelyUser(_ name: String, myName: String) -> Bool {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        if n.contains("(me)") || n == "me" || n == "you" { return true }
        let mine = myName.lowercased()
        return n == mine || (!n.contains(" ") && mine.split(separator: " ").first.map(String.init) == n)
    }

    /// Microphone-only fallback: the voice that talks most into the mic is the user.
    public static func assignDominantMicSpeakerToMe(_ meeting: inout Meeting) {
        var counts: [String: Int] = [:]
        for u in meeting.utterances where u.source == .mic && u.speakerKey != Meeting.meKey {
            counts[u.speakerKey, default: 0] += u.text.split(separator: " ").count
        }
        guard let top = counts.max(by: { $0.value < $1.value })?.key else { return }
        for i in meeting.utterances.indices where meeting.utterances[i].speakerKey == top {
            meeting.utterances[i].speakerKey = Meeting.meKey
        }
        meeting.speakers[top] = nil
        meeting.speakers[Meeting.meKey] = SpeakerInfo(name: nil, attribution: .me)
    }

    /// Builds the system and user prompts for `inferNames`.
    public static func buildInferNamesPrompts(
        for meeting: Meeting,
        candidates: [String],
        myName: String,
        captureProfile: CaptureProfile? = nil
    ) -> (system: String, user: String) {
        let profile = captureProfile ?? meeting.effectiveCaptureProfile
        let unresolved = meeting.unresolvedRemoteKeys
        let identified = meeting.speakerKeys.compactMap { key -> String? in
            guard key != Meeting.meKey, let name = meeting.speakers[key]?.name else { return nil }
            return "\(key) = \(PromptData.field(name))"
        }
        let transcript = String(meeting.transcript(myName: myName, rawKeys: true).prefix(200_000))

        let system: String
        let user: String
        switch profile {
        case .desktopCall:
            system = """
            You identify speakers in a diarized meeting transcript. Each line is "[time] label: text".
            The label `me` is the user. Other labels are remote participants found by voice.

            Assign a real name to a label only with clear evidence in the transcript:
            - the speaker introduces themselves ("This is Dana from finance"), or
            - someone addresses them by name and that label answers right after, or
            - other speakers refer to them in a way that fits only one person.
            Prefer names from the candidate list and use the full name when it is listed.
            Never give the user's own name to another label. Do not guess. When evidence is weak, return null.

            Reply with JSON only:
            {"mappings":[{"speaker":"<label>","name":"<name or null>","confidence":<0 to 1>,"evidence":"<short quote>"}]}

            \(PromptData.rule())
            """
            user = """
            User (label `me`): \(myName.isEmpty ? "unknown" : PromptData.field(myName))
            Candidates (calendar invitees and names shown in the meeting app): \(PromptData.wrapList("candidates", candidates, empty: "none"))
            Already identified: <identified>\(identified.isEmpty ? "none" : identified.joined(separator: "; "))</identified>
            Labels to identify: \(unresolved.joined(separator: ", "))

            Transcript:
            \(PromptData.wrap("transcript", transcript))
            """
        case .inPersonRoom:
            let hasMe = meeting.speakerKeys.contains(Meeting.meKey)
            let roomCandidates = uniqueNames((!hasMe && !myName.isEmpty ? [myName] : []) + candidates)
            let userRule = hasMe
                ? "The label `me` is already assigned to the user; do not give the user's own name to another label."
                : "All voices were recorded on one shared room microphone, so the user (\(myName.isEmpty ? "unknown" : PromptData.field(myName))) may be one of the labels to identify if the transcript gives clear evidence."
            system = """
            You identify speakers in a diarized in-person meeting transcript captured from a single room microphone. Each line is "[time] label: text".
            \(userRule)

            Assign a real name to a label only with clear evidence in the transcript:
            - the speaker introduces themselves ("This is Dana from finance"), or
            - someone addresses them by name and that label answers right after, or
            - other speakers refer to them in a way that fits only one person.
            Prefer names from the candidate list and use the full name when it is listed.
            Do not guess. When evidence is weak, return null.

            Reply with JSON only:
            {"mappings":[{"speaker":"<label>","name":"<name or null>","confidence":<0 to 1>,"evidence":"<short quote>"}]}

            \(PromptData.rule())
            """
            user = """
            User: \(myName.isEmpty ? "unknown" : PromptData.field(myName))
            Candidates (calendar invitees and participants): \(PromptData.wrapList("candidates", roomCandidates, empty: "none"))
            Already identified: <identified>\(identified.isEmpty ? "none" : identified.joined(separator: "; "))</identified>
            Labels to identify: \(unresolved.joined(separator: ", "))

            Transcript:
            \(PromptData.wrap("transcript", transcript))
            """
        }
        return (system, user)
    }

    /// Parses a JSON reply from `inferNames` and applies confident mappings to `meeting`.
    public static func applyInferredReply(
        _ reply: String,
        to meeting: inout Meeting,
        unresolved: [String],
        candidates: [String],
        localNames: [String] = [],
        myName: String,
        captureProfile: CaptureProfile? = nil
    ) {
        let profile = captureProfile ?? meeting.effectiveCaptureProfile
        guard let json = extractJSONObject(reply),
              let parsed = try? JSONDecoder().decode(Mappings.self, from: Data(json.utf8))
        else { return }

        var meAssigned = meeting.speakerKeys.contains(Meeting.meKey)
        for mapping in parsed.mappings {
            guard unresolved.contains(mapping.speaker),
                  let name = mapping.name?.trimmingCharacters(in: .whitespaces), isPlausibleName(name)
            else { continue }
            let lower = name.lowercased()
            let nonUserCandidate = (candidates + localNames).first {
                ($0.lowercased() == lower || $0.lowercased().hasPrefix(lower + " "))
                    && (myName.isEmpty || $0.caseInsensitiveCompare(myName) != .orderedSame)
            }
            let matchesUser = !myName.isEmpty
                && (name.caseInsensitiveCompare(myName) == .orderedSame
                    || (profile == .inPersonRoom && nonUserCandidate == nil && isLikelyUser(name, myName: myName)))
            if matchesUser {
                guard profile == .inPersonRoom, !meAssigned else { continue }
                let confidence = mapping.confidence ?? 0
                guard confidence >= 0.75 else { continue }
                meeting.mergeSpeaker(mapping.speaker, into: Meeting.meKey)
                meeting.speakers[Meeting.meKey] = SpeakerInfo(
                    name: myName,
                    attribution: .inferred,
                    confidence: confidence,
                    evidence: mapping.evidence
                )
                meAssigned = true
                continue
            }
            let candidate = nonUserCandidate
            let confidence = mapping.confidence ?? 0
            // A name that is not on any list needs stronger evidence.
            guard confidence >= (candidate == nil ? 0.85 : 0.75) else { continue }
            meeting.speakers[mapping.speaker] = SpeakerInfo(
                name: candidate ?? name,
                attribution: .inferred,
                confidence: confidence,
                evidence: mapping.evidence
            )
        }
    }

    /// Asks Grok which labels the transcript names. `candidates` go into the prompt; `localNames`, such as people
    /// from past meetings, are only matched against the reply on this device, so they never leave it.
    public static func inferNames(
        in meeting: inout Meeting,
        candidates: [String],
        localNames: [String] = [],
        myName: String,
        captureProfile: CaptureProfile? = nil,
        client: XAIClient,
        model: String
    ) async throws {
        let unresolved = meeting.unresolvedRemoteKeys
        guard !unresolved.isEmpty else { return }

        let prompts = buildInferNamesPrompts(for: meeting, candidates: candidates, myName: myName, captureProfile: captureProfile)
        let reply = try await client.chat(model: model, messages: [
            .init(role: "system", content: prompts.system),
            .init(role: "user", content: prompts.user),
        ])
        applyInferredReply(
            reply,
            to: &meeting,
            unresolved: unresolved,
            candidates: candidates,
            localNames: localNames,
            myName: myName,
            captureProfile: captureProfile
        )
    }

    private struct Mappings: Decodable {
        struct Item: Decodable {
            let speaker: String
            let name: String?
            let confidence: Double?
            let evidence: String?
        }
        let mappings: [Item]
    }

    public static func extractJSONObject(_ text: String) -> String? {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end else { return nil }
        return String(text[start...end])
    }
}
