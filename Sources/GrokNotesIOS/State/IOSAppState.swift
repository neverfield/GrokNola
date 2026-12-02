import AVFoundation
import Combine
import Foundation
import GrokNotesCore
import SwiftUI
import UIKit

struct PendingRecordingStart: Identifiable {
    let id = UUID()
    var title: String
    var autoTitle: Bool
    var event: CalendarEvent?
    var externalDomains: [String]
    var liveTranscription: Bool
}

private final class RecordingClock: @unchecked Sendable {
    private let lock = NSLock()
    private let start: Date
    private var pausedAt: Date?
    private var pausedSeconds: TimeInterval = 0
    private var paused = false
    private var liveAudioBytes: Int64 = 0

    init(start: Date) {
        self.start = start
    }

    var isPaused: Bool { lock.withLock { paused } }

    func setPaused(_ value: Bool, now: Date = Date()) {
        lock.withLock {
            guard paused != value else { return }
            paused = value
            if value {
                pausedAt = now
            } else if let pausedAt {
                pausedSeconds += now.timeIntervalSince(pausedAt)
                self.pausedAt = nil
            }
        }
    }

    func elapsed(at now: Date = Date()) -> TimeInterval {
        lock.withLock {
            let extra = pausedAt.map { now.timeIntervalSince($0) } ?? 0
            return max(0, now.timeIntervalSince(start) - pausedSeconds - extra)
        }
    }

    func recordLiveBytes(_ count: Int) {
        lock.withLock { liveAudioBytes += Int64(count) }
    }

    var liveAudioSeconds: Double {
        lock.withLock { Double(liveAudioBytes) / 32_000.0 }
    }
}

private final class IOSRecordingSession {
    let meetingID: UUID
    let clock: RecordingClock
    let liveMode: Bool
    let keyterms: [String]
    var mic: IOSMicCapture?
    var micWAV: WAVWriter?
    var micStream: STTStream?
    var identifier: LiveSpeakerIdentifier?
    var liveSpeakers: [String: SpeakerInfo] = [:]
    var rejectedLive: [String: String] = [:]
    var meterTimer: Timer?
    var secondTimer: Timer?
    var systemInterrupted = false

    init(meetingID: UUID, start: Date, liveMode: Bool, keyterms: [String]) {
        self.meetingID = meetingID
        self.clock = RecordingClock(start: start)
        self.liveMode = liveMode
        self.keyterms = keyterms
    }
}

@MainActor
final class IOSAppState: ObservableObject {
    @Published var meetings: [Meeting] = [] {
        didSet { meetingsRevision &+= 1 }
    }
    private(set) var meetingsRevision = 0

    @Published private(set) var recordingID: UUID?
    @Published private(set) var recordingPaused = false
    @Published private(set) var recordingLiveMode = true
    @Published private(set) var recordingInputName = "iPhone Microphone"
    @Published private(set) var interruptionNotice: String?
    @Published var showingActiveRecording = false
    @Published var pendingConsent: PendingRecordingStart?

    @Published private(set) var processing: Set<UUID> = []
    @Published private(set) var processingStage: [UUID: ProcessingProgress] = [:]
    @Published private(set) var asking: Set<UUID> = []
    @Published private(set) var upcomingEvents: [CalendarEvent] = []
    @Published private(set) var calendarAuthorized = false
    @Published private(set) var hasAPIKey = XAIClient.storedAPIKey() != nil
    @Published private(set) var banners: [BannerItem] = []

    /// Set when the app should push a meeting onto the navigation stack (e.g. after stopping or importing).
    @Published var navigateToMeetingID: UUID?

    let store = MeetingStore()
    let usage = UsageLedger()
    let tagCatalog = TagCatalog()
    let templateCatalog = TemplateCatalog()
    let trash = MeetingTrash()
    let recording = RecordingModel()
    let calendarService = CalendarService()

    private var session: IOSRecordingSession?
    private var startingMeeting = false
    private var saveTasks: [UUID: Task<Void, Never>] = [:]
    private var bannerTimers: [UUID: Task<Void, Never>] = [:]

    init() {
        XAIClient.removeUploadLeftovers()
        MeetingStore.sealLeftovers(in: [store.root, trash.root])
        meetings = store.loadAll()
        tagCatalog.reconcile(with: meetings)
        refreshCalendar()
    }

    // MARK: - Meeting Access

    func meeting(_ id: UUID) -> Meeting? {
        meetings.first { $0.id == id }
    }

    func update(_ id: UUID, _ mutate: (inout Meeting) -> Void) {
        guard let index = meetings.firstIndex(where: { $0.id == id }) else { return }
        mutate(&meetings[index])
    }

    func save(_ id: UUID) {
        saveTasks[id]?.cancel()
        saveTasks[id] = nil
        guard let m = meeting(id) else { return }
        do {
            try store.save(m)
        } catch {
            showBanner("Could not save \"\(m.title)\": \(error.localizedDescription)", severity: .error)
        }
    }

    func scheduleSave(_ id: UUID) {
        saveTasks[id]?.cancel()
        saveTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.save(id)
        }
    }

    func hasKeptAudio(_ id: UUID) -> Bool {
        let dir = store.root.appendingPathComponent(id.uuidString, isDirectory: true)
        return MeetingBundle.allowedAudioFileNames.contains { name in
            Vault.exists(dir.appendingPathComponent(name))
        }
    }

    func saveAPIKey(_ rawKey: String) {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        Keychain.set(trimmed, for: XAIClient.keychainAccount)
        hasAPIKey = !trimmed.isEmpty
    }

    // MARK: - Calendar

    var calendarEnabled: Bool {
        Prefs.calendarSource != .none
    }

    func refreshCalendar() {
        calendarAuthorized = calendarService.isAuthorized
        guard calendarEnabled, calendarAuthorized else {
            upcomingEvents = []
            return
        }
        upcomingEvents = calendarService.upcoming(within: 4 * 3600)
    }

    func requestCalendarAccess() async -> Bool {
        let granted = await calendarService.requestAccess()
        refreshCalendar()
        return granted
    }

    private func currentCalendarEvent() -> CalendarEvent? {
        guard calendarEnabled, calendarService.isAuthorized else { return nil }
        return calendarService.currentEvent()
    }

    // MARK: - Banners

    func showBanner(
        _ message: String,
        severity: BannerItem.Severity,
        action: BannerItem.Action? = nil,
        autoDismiss: TimeInterval? = 6
    ) {
        let item = BannerItem(severity: severity, message: message, action: action, autoDismiss: autoDismiss)
        banners.append(item)
        if let autoDismiss {
            let id = item.id
            bannerTimers[id] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(autoDismiss))
                guard !Task.isCancelled else { return }
                self?.dismissBanner(id)
            }
        }
    }

    func dismissBanner(_ id: UUID) {
        bannerTimers[id]?.cancel()
        bannerTimers[id] = nil
        banners.removeAll { $0.id == id }
    }

    // MARK: - Recording Start & Consent

    func requestStartMeeting(event: CalendarEvent? = nil) {
        guard recordingID == nil, !startingMeeting else {
            if recordingID != nil { showingActiveRecording = true }
            return
        }
        let matched = event ?? currentCalendarEvent()
        let emails = matched?.attendeeEmails
        let decision = RecordingPolicy.decide(
            emails: emails,
            ownDomains: Prefs.companyDomains,
            blocked: Prefs.blockedDomains,
            scope: Prefs.recordingScope
        )
        if case .refuse(let reason) = decision {
            showBanner(reason, severity: .warning, autoDismiss: 10)
            return
        }

        let external = emails.map { ConsentReminder.externalDomains($0, ownDomains: Prefs.companyDomains) } ?? []
        let knownInternal = emails.map { ConsentReminder.isKnownInternalOnly($0, ownDomains: Prefs.companyDomains) } ?? false
        let needsConfirm = (decision == .requireConfirmation) || ConsentReminder.needsConfirmation(
            enabled: Prefs.consentConfirmation,
            skipInternalOnly: Prefs.skipInternalConsentConfirmation,
            knownInternalOnly: knownInternal
        )
        let title = matched?.title ?? "In-Person Meeting"
        let autoTitle = matched == nil
        let live = Prefs.liveTranscription

        if needsConfirm {
            pendingConsent = PendingRecordingStart(
                title: title,
                autoTitle: autoTitle,
                event: matched,
                externalDomains: external,
                liveTranscription: live
            )
        } else {
            Task {
                await beginRecording(
                    title: title,
                    autoTitle: autoTitle,
                    event: matched,
                    externalDomains: external,
                    consentConfirmedAt: nil,
                    liveTranscription: live
                )
            }
        }
    }

    func confirmPendingRecording(title: String, liveTranscription: Bool) {
        guard let pending = pendingConsent else { return }
        pendingConsent = nil
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = trimmed.isEmpty ? pending.title : trimmed
        let autoTitle = pending.autoTitle && trimmed == pending.title
        Task {
            await beginRecording(
                title: finalTitle,
                autoTitle: autoTitle,
                event: pending.event,
                externalDomains: pending.externalDomains,
                consentConfirmedAt: Date(),
                liveTranscription: liveTranscription
            )
        }
    }

    func cancelPendingRecording() {
        pendingConsent = nil
    }

    private func beginRecording(
        title: String,
        autoTitle: Bool,
        event: CalendarEvent?,
        externalDomains: [String],
        consentConfirmedAt: Date?,
        liveTranscription: Bool
    ) async {
        guard recordingID == nil, !startingMeeting else { return }
        startingMeeting = true
        defer { startingMeeting = false }

        let granted = await IOSMicCapture.requestPermission()
        guard granted else {
            showBanner(
                "Microphone access is off. Enable Microphone for GrokNola in iOS Settings.",
                severity: .error,
                action: BannerItem.Action(label: "Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                },
                autoDismiss: nil
            )
            return
        }

        let start = Date()
        let attendees = event?.attendeeNames ?? []
        let attendeeEmails = event?.attendeeEmails
        let meeting = Meeting(
            title: title,
            autoTitle: autoTitle,
            startedAt: start,
            appName: "In Person",
            attendees: attendees,
            mode: .detecting,
            attendeeEmails: attendeeEmails?.isEmpty == true ? nil : attendeeEmails,
            consentConfirmedAt: consentConfirmedAt,
            externalDomains: externalDomains.isEmpty ? nil : externalDomains,
            captureProfile: .inPersonRoom
        )

        meetings.insert(meeting, at: 0)
        save(meeting.id)

        let id = meeting.id
        let myName = Prefs.myName
        let keyterms = Array(uniqueNames(attendees + (myName.isEmpty ? [] : [myName])).prefix(50))
        let apiKey = XAIClient.storedAPIKey()
        let wantsLive = liveTranscription && apiKey != nil

        let s = IOSRecordingSession(meetingID: id, start: start, liveMode: wantsLive, keyterms: keyterms)
        do {
            let wavURL = store.directory(for: id).appendingPathComponent("mic.wav")
            s.micWAV = try WAVWriter(url: wavURL)
        } catch {
            showBanner("Could not open local audio recorder: \(error.localizedDescription)", severity: .error)
            meetings.removeAll { $0.id == id }
            store.delete(id)
            return
        }

        recording.reset(startedAt: start)
        recording.levels.setActive(mic: true, system: false)
        recordingPaused = false
        recordingLiveMode = wantsLive
        interruptionNotice = nil

        if wantsLive, let apiKey {
            let stream = STTStream(config: .init(
                apiKey: apiKey,
                diarize: true,
                language: Prefs.language,
                keyterms: keyterms
            ))
            stream.onLive = { [weak self] text, speaker, epoch in
                Task { @MainActor [weak self] in
                    guard let self, self.session?.meetingID == id else { return }
                    let rawKey = speaker.map { "m\(epoch)-\($0)" }
                    let aliased = rawKey.map { self.meeting(id)?.aliasedKey($0) ?? $0 }
                    self.recording.heardLive(text, key: aliased, talker: nil)
                }
            }
            stream.onSegments = { [weak self] segments, epoch in
                Task { @MainActor [weak self] in
                    self?.handleLiveSegments(segments, epoch: epoch, meetingID: id)
                }
            }
            stream.onStatus = { [weak self] status in
                Task { @MainActor [weak self] in
                    guard let self, self.session?.meetingID == id else { return }
                    self.recording.levels.setStreamStatus(status, source: .mic)
                }
            }
            s.micStream = stream
            stream.start()

            if Prefs.liveSpeakerID {
                let identifier = LiveSpeakerIdentifier(
                    config: .init(
                        myName: myName,
                        attendees: attendees,
                        knownPeople: Prefs.knownPeople,
                        appName: nil,
                        useVision: false,
                        captureProfile: .inPersonRoom
                    ),
                    monitor: nil,
                    visionProvider: nil,
                    meeting: { [weak self] in self?.meeting(id) }
                )
                identifier.onChange = { [weak self] names in
                    self?.applyLiveSpeakers(names, to: id)
                }
                s.identifier = identifier
                recording.speakers.setIdentifying(true)
            }
        } else if liveTranscription, apiKey == nil {
            showBanner(
                "Recording locally without live transcript — add your xAI API key in Settings to transcribe after stopping.",
                severity: .info,
                autoDismiss: 8
            )
        }

        let mic = IOSMicCapture()
        let meter = recording.levels.micMeter
        let clock = s.clock
        let wav = s.micWAV
        let liveStream = s.micStream

        mic.onPCM = { pcm in
            guard !clock.isPaused else { return }
            let t = clock.elapsed()
            meter.record(pcm)
            wav?.write(pcm, at: t)
            if let liveStream {
                clock.recordLiveBytes(pcm.count)
                liveStream.append(pcm, at: t)
            }
        }
        mic.onRouteChange = { [weak self] routeName in
            Task { @MainActor [weak self] in
                guard let self, self.session?.meetingID == id else { return }
                self.recordingInputName = routeName
            }
        }
        mic.onInterruption = { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handleAudioInterruption(event, meetingID: id)
            }
        }
        mic.onError = { [weak self] message in
            Task { @MainActor [weak self] in
                guard let self, self.session?.meetingID == id else { return }
                self.showBanner(message, severity: .warning, autoDismiss: 10)
            }
        }

        do {
            try mic.start(mode: Prefs.iosAudioMode, allowBluetooth: true)
        } catch {
            s.micStream?.stop {}
            s.micWAV?.close()
            showBanner("Could not start microphone: \(error.localizedDescription)", severity: .error)
            meetings.removeAll { $0.id == id }
            store.delete(id)
            recording.reset()
            return
        }

        s.mic = mic
        session = s
        recordingID = id
        showingActiveRecording = true

        s.meterTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let s = self.session else { return }
                self.recording.levels.sample(elapsed: s.clock.elapsed())
            }
        }
        s.secondTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let s = self.session else { return }
                let elapsed = s.clock.elapsed()
                self.recording.setElapsed(elapsed)
                s.identifier?.tick(at: elapsed)
            }
        }
    }

    // MARK: - Pause, Resume, Interruptions

    func togglePause() {
        guard let s = session else { return }
        if recordingPaused {
            do {
                try s.mic?.resumeEngine()
                s.clock.setPaused(false)
                s.micStream?.resume()
                recordingPaused = false
                interruptionNotice = nil
                recording.levels.resume(mic: true, system: false)
            } catch {
                showBanner("Could not resume microphone: \(error.localizedDescription)", severity: .error)
            }
        } else {
            s.clock.setPaused(true)
            s.mic?.pauseEngine()
            s.micStream?.pause()
            recordingPaused = true
            recording.levels.setActive(mic: false, system: false)
        }
    }

    private func handleAudioInterruption(_ event: IOSMicCapture.InterruptionEvent, meetingID: UUID) {
        guard let s = session, s.meetingID == meetingID else { return }
        switch event {
        case .began:
            s.systemInterrupted = true
            s.clock.setPaused(true)
            s.micStream?.pause()
            interruptionNotice = "Audio interrupted (call or Siri) — waiting to resume…"
            recording.levels.setActive(mic: false, system: false)
        case .ended(let shouldResume, let resumed):
            s.systemInterrupted = false
            if recordingPaused {
                interruptionNotice = nil
                return
            }
            if shouldResume && resumed {
                s.clock.setPaused(false)
                s.micStream?.resume()
                interruptionNotice = nil
                recording.levels.resume(mic: true, system: false)
            } else {
                recordingPaused = true
                interruptionNotice = "Audio interruption ended. Tap Resume to continue recording."
            }
        }
    }

    // MARK: - Live Utterances & Room-Mic Speaker Identification

    private func handleLiveSegments(_ segments: [STTStream.Segment], epoch: Int, meetingID: UUID) {
        guard let s = session, s.meetingID == meetingID, !segments.isEmpty else { return }
        var added: [Utterance] = []
        update(meetingID) { m in
            for seg in segments {
                let rawKey = "m\(epoch)-\(seg.speaker ?? 0)"
                let key = m.aliasedKey(rawKey)
                let text = seg.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let u = Utterance(source: .mic, speakerKey: key, start: seg.start, end: seg.end, text: text)
                m.insert(u)
                if m.speakers[key] == nil {
                    m.speakers[key] = SpeakerInfo(name: nil, attribution: key == Meeting.meKey ? .me : .unknown)
                }
                added.append(u)
            }
        }
        for u in added {
            s.identifier?.heard(u)
            recording.heardFinal(u.text, source: .mic, key: u.speakerKey)
        }
        if !added.isEmpty {
            publishLiveSpeakers()
            scheduleSave(meetingID)
        }
    }

    private func applyLiveSpeakers(_ names: [String: SpeakerInfo], to meetingID: UUID) {
        guard let s = session, s.meetingID == meetingID else { return }
        s.liveSpeakers = names
        let accepted = acceptedLiveSpeakers(s)
        if let m = meeting(meetingID) {
            let heard = Set(m.speakerKeys)
            var speakers = m.speakers
            for (key, info) in accepted where !info.isProvisional && heard.contains(key) && key != Meeting.meKey {
                if speakers[key]?.attribution != .manual {
                    speakers[key] = info
                }
            }
            for (key, info) in m.speakers where info.identifiedLiveAt != nil && info.attribution != .manual {
                if accepted[key].map({ $0.isProvisional }) ?? true {
                    speakers[key] = SpeakerInfo(name: nil, attribution: .unknown)
                }
            }
            if speakers != m.speakers {
                update(meetingID) { $0.speakers = speakers }
            }
        }
        publishLiveSpeakers()
    }

    private func acceptedLiveSpeakers(_ s: IOSRecordingSession) -> [String: SpeakerInfo] {
        s.liveSpeakers.filter { key, info in
            guard let rejected = s.rejectedLive[key] else { return true }
            return info.name?.lowercased() != rejected
        }
    }

    private func publishLiveSpeakers() {
        guard let s = session, let m = meeting(s.meetingID) else {
            recording.speakers.set([:])
            return
        }
        var names = acceptedLiveSpeakers(s)
        for (key, info) in m.speakers {
            if info.attribution == .manual || (names[key] == nil && !(info.name ?? "").isEmpty) {
                names[key] = info
            }
        }
        recording.speakers.set(names)
    }

    // MARK: - Stop & Post-Process

    func stopMeeting() async {
        guard let s = session else { return }
        let id = s.meetingID
        session = nil
        recordingID = nil
        recordingPaused = false
        interruptionNotice = nil
        showingActiveRecording = false

        s.meterTimer?.invalidate()
        s.secondTimer?.invalidate()
        s.mic?.stop()

        if let stream = s.micStream {
            await withCheckedContinuation { continuation in
                stream.stop { continuation.resume() }
            }
            let liveSecs = s.clock.liveAudioSeconds
            if liveSecs > 0 {
                UsageRecorder.recordTranscription(
                    kind: .liveTranscription,
                    seconds: liveSecs,
                    context: UsageContext(kind: .liveTranscription, meetingID: id)
                )
            }
        }

        s.identifier?.finish()
        let guessedNames = s.identifier?.guessedNames ?? []
        let micDuration = s.micWAV?.close() ?? 0
        let micOffset = s.micWAV?.startOffset ?? 0

        recording.reset()

        update(id) { m in
            m.endedAt = Date()
            m.audioOffsets = [AudioSource.mic.rawValue: micOffset]
        }
        save(id)
        navigateToMeetingID = id

        processing.insert(id)
        processingStage[id] = ProcessingProgress()
        await postProcess(
            meetingID: id,
            wav: s.micWAV,
            micDuration: micDuration,
            keyterms: s.keyterms,
            guessedNames: guessedNames
        )
    }

    private func postProcess(
        meetingID id: UUID,
        wav: WAVWriter?,
        micDuration: Double,
        keyterms: [String],
        guessedNames: [String]
    ) async {
        defer { processing.remove(id) }
        guard var m = meeting(id) else {
            processingStage[id] = nil
            return
        }

        let client: XAIClient
        do {
            client = try XAIClient.fromSettings()
        } catch {
            setStep(id, .transcribing, .failed("Add your xAI API key in Settings, then tap Retry."))
            setStep(id, .naming, .skipped)
            setStep(id, .writing, .failed(error.localizedDescription))
            setStep(id, .tagging, .skipped)
            // Keep the local audio file unremoved when API key is missing so the user can transcribe later.
            if let wav {
                let url = wav.url
                Task.detached(priority: .utility) { try? Vault.sealFile(at: url) }
            }
            return
        }

        let myName = Prefs.myName
        let model = Prefs.model
        let language = Prefs.language

        // Step 1: Full-recording batch diarization from local WAV (covers both Live re-diarization and Batch-only).
        setStep(id, .transcribing, .running)
        let liveSnapshot = m
        if let wav, micDuration > 1.0 {
            do {
                let result = try await client.tracking(.batchTranscription, m).transcribe(
                    fileURL: wav.url,
                    diarize: true,
                    language: language.isEmpty ? nil : language,
                    keyterms: keyterms
                )
                let words = (result.words ?? []).map {
                    STTStream.Word(text: $0.text, start: $0.start, end: $0.end, speaker: $0.speaker)
                }
                let segments = STTStream.group(words, offset: wav.startOffset ?? 0)
                if !segments.isEmpty {
                    m.utterances.removeAll { $0.source == .mic }
                    m.speakers = m.speakers.filter { $0.key != Meeting.meKey && !$0.key.hasPrefix("m") }
                    for seg in segments {
                        m.insert(Utterance(
                            source: .mic,
                            speakerKey: "v\(seg.speaker ?? 0)",
                            start: seg.start,
                            end: seg.end,
                            text: seg.text
                        ))
                    }
                    // Room-mic aware carry: preserve manual "That's me" and live merges.
                    SpeakerResolver.carryNames(from: liveSnapshot, into: &m, includeMe: true)
                    SpeakerResolver.carryMerges(from: liveSnapshot, into: &m)
                }
                setStep(id, .transcribing, .done)
            } catch {
                let fallback = liveSnapshot.utterances.isEmpty
                    ? error.localizedDescription
                    : "Kept the live transcript. \(error.localizedDescription)"
                setStep(id, .transcribing, .failed(fallback))
            }
        } else {
            setStep(id, .transcribing, .done)
        }

        // Never call assignDominantMicSpeakerToMe in .inPersonRoom mode.

        // Step 2: Room-aware speaker name inference.
        setStep(id, .naming, .running)
        var namingError: String?
        if Prefs.inferNames, !m.unresolvedRemoteKeys.isEmpty {
            let candidates = uniqueNames(m.attendees + guessedNames)
            do {
                try await SpeakerResolver.inferNames(
                    in: &m,
                    candidates: candidates,
                    localNames: Prefs.knownPeople,
                    myName: myName,
                    captureProfile: .inPersonRoom,
                    client: client.tracking(.speakerNames, m),
                    model: model
                )
            } catch {
                namingError = "Could not match names to voices: \(error.localizedDescription)"
            }
        }
        for key in m.speakerKeys where m.speakers[key] == nil {
            m.speakers[key] = SpeakerInfo(name: nil, attribution: key == Meeting.meKey ? .me : .unknown)
        }
        m.mode = m.hasNamedRemoteSpeaker ? .named : .micOnly
        setStep(id, .naming, namingError.map { .failed($0) } ?? .done)

        // Step 3: Enhanced notes, topics, and chapters.
        if !m.utterances.isEmpty || !m.userNotes.isEmpty {
            setStep(id, .writing, .running)
            m.templateID = meeting(id)?.templateID ?? m.templateID
            do {
                try await writeNotes(into: &m, client: client)
                setStep(id, .writing, .done)
            } catch {
                setStep(id, .writing, .failed(error.localizedDescription))
            }
        } else {
            setStep(id, .writing, .skipped)
        }

        // Preserve edits made while processing ran.
        if let current = meeting(id) {
            m.userNotes = current.userNotes
            m.title = current.title
            m.autoTitle = current.autoTitle
            m.tags = current.tags
            m.pinned = current.pinned
            m.templateID = current.templateID
            for (key, info) in current.speakers where info.attribution == .manual {
                m.speakers[key] = info
            }
            SpeakerResolver.carryNames(
                from: current,
                into: &m,
                onlyManual: true,
                includeManualTargets: true,
                includeMe: true
            )
        }
        if m.autoTitle, let notes = m.enhancedNotes, let generatedTitle = NotesGenerator.title(fromNotes: notes) {
            m.title = generatedTitle
        }

        // Step 4: Seal or delete local audio per Keep Audio / Legal Hold setting.
        if let wavURL = wav?.url {
            if Prefs.keepsAudio {
                Task.detached(priority: .utility) {
                    try? Vault.sealFile(at: wavURL)
                }
            } else {
                Vault.remove(wavURL)
            }
        }

        let confirmed = m.speakers.values
            .filter { $0.attribution == .manual }
            .compactMap(\.name)
        Prefs.remember(confirmed)

        update(id) { $0 = m }
        save(id)

        // Step 5: Auto-tagging.
        if Prefs.autoTag, m.enhancedNotes != nil {
            setStep(id, .tagging, .running)
            let tagged = await applySuggestedTags(id, client: client)
            setStep(id, .tagging, tagged ? .done : .failed("Grok could not suggest tags."))
        } else {
            setStep(id, .tagging, .skipped)
        }

        if processingStage[id]?.succeeded == true {
            processingStage[id] = nil
        }
    }

    private func writeNotes(into m: inout Meeting, client: XAIClient) async throws {
        let template = templateCatalog.template(for: m)
        let vocabulary = Topics.vocabulary(from: meetings, excluding: m.id)
        let generated = try await NotesGenerator.enhancedNotes(
            for: m,
            template: template,
            topicVocabulary: vocabulary,
            myName: Prefs.myName,
            client: client.tracking(.notes, m),
            model: Prefs.model
        )
        m.setGeneratedNotes(generated.markdown)
        m.notesTemplateID = template.id
        if let chapters = generated.chapters, !chapters.isEmpty {
            m.chapters = chapters
            m.topics = Chapters.topics(from: chapters, vocabulary: vocabulary)
        } else if let topics = generated.topics, !topics.isEmpty {
            m.topics = topics
        }
    }

    private func applySuggestedTags(_ id: UUID, client: XAIClient) async -> Bool {
        guard let m = meeting(id) else { return false }
        do {
            let suggestion = try await TagSuggester.suggest(
                for: m,
                catalog: tagCatalog.tags,
                allowNew: Prefs.dynamicTags,
                myName: Prefs.myName,
                client: client.tracking(.tags, m),
                model: Prefs.model
            )
            var names: [String] = []
            for name in suggestion.existing {
                names.append(tagCatalog.canonical(name))
            }
            for name in suggestion.new {
                names.append(tagCatalog.register(name, dynamic: true))
            }
            let merged = uniqueNames(m.tagList + names)
            update(id) { $0.tags = merged.isEmpty ? nil : merged }
            save(id)
            return true
        } catch {
            return false
        }
    }

    private func setStep(_ id: UUID, _ step: ProcessingProgress.Step, _ status: ProcessingProgress.Status) {
        processingStage[id]?.set(step, status)
    }

    func dismissProcessingStage(_ id: UUID) {
        guard !processing.contains(id) else { return }
        processingStage[id] = nil
    }

    // MARK: - Retries & Regeneration

    func retry(_ step: ProcessingProgress.Step, for id: UUID) async {
        switch step {
        case .writing:
            await regenerateNotes(for: id)
        case .naming:
            await renameSpeakersWithGrok(id)
        case .tagging:
            await retagMeeting(id)
        case .transcribing:
            await retranscribeFromKeptAudio(id)
        }
    }

    func regenerateNotes(for id: UUID, templateID: String? = nil) async {
        guard var m = meeting(id), !processing.contains(id) else { return }
        let client: XAIClient
        do {
            client = try XAIClient.fromSettings()
        } catch {
            showBanner(error.localizedDescription, severity: .error)
            return
        }
        if let templateID {
            m.templateID = templateID
            update(id) { $0.templateID = templateID }
        }
        processing.insert(id)
        processingStage[id] = ProcessingProgress(steps: [.writing])
        setStep(id, .writing, .running)
        defer { processing.remove(id) }

        do {
            try await writeNotes(into: &m, client: client)
            if m.autoTitle, let notes = m.enhancedNotes, let title = NotesGenerator.title(fromNotes: notes) {
                m.title = title
            }
            update(id) { current in
                current.setGeneratedNotes(m.enhancedNotes)
                current.notesTemplateID = m.notesTemplateID
                current.chapters = m.chapters
                current.topics = m.topics
                if current.autoTitle { current.title = m.title }
            }
            save(id)
            setStep(id, .writing, .done)
            processingStage[id] = nil
        } catch {
            setStep(id, .writing, .failed(error.localizedDescription))
        }
    }

    func renameSpeakersWithGrok(_ id: UUID) async {
        guard var m = meeting(id), !processing.contains(id) else { return }
        let client: XAIClient
        do {
            client = try XAIClient.fromSettings()
        } catch {
            showBanner(error.localizedDescription, severity: .error)
            return
        }
        processing.insert(id)
        processingStage[id] = ProcessingProgress(steps: [.naming])
        setStep(id, .naming, .running)
        defer { processing.remove(id) }

        do {
            try await SpeakerResolver.inferNames(
                in: &m,
                candidates: uniqueNames(m.attendees),
                localNames: Prefs.knownPeople,
                myName: Prefs.myName,
                captureProfile: m.effectiveCaptureProfile,
                client: client.tracking(.speakerNames, m),
                model: Prefs.model
            )
            update(id) { current in
                current.utterances = m.utterances
                for (key, info) in m.speakers where current.speakers[key]?.attribution != .manual {
                    current.speakers[key] = info
                }
                current.refreshAttributionMode()
            }
            save(id)
            setStep(id, .naming, .done)
            processingStage[id] = nil
        } catch {
            setStep(id, .naming, .failed(error.localizedDescription))
        }
    }

    private func retagMeeting(_ id: UUID) async {
        guard !processing.contains(id) else { return }
        let client: XAIClient
        do {
            client = try XAIClient.fromSettings()
        } catch {
            showBanner(error.localizedDescription, severity: .error)
            return
        }
        processing.insert(id)
        processingStage[id] = ProcessingProgress(steps: [.tagging])
        setStep(id, .tagging, .running)
        defer { processing.remove(id) }

        let ok = await applySuggestedTags(id, client: client)
        setStep(id, .tagging, ok ? .done : .failed("Grok could not suggest tags."))
        if ok { processingStage[id] = nil }
    }

    private func retranscribeFromKeptAudio(_ id: UUID) async {
        guard !processing.contains(id), let m = meeting(id) else { return }
        let dir = store.directory(for: id)
        let micURL = dir.appendingPathComponent("mic.wav")
        guard Vault.exists(micURL) else {
            showBanner("No kept audio file is available for this meeting.", severity: .warning)
            return
        }
        let client: XAIClient
        do {
            client = try XAIClient.fromSettings()
        } catch {
            showBanner(error.localizedDescription, severity: .error)
            return
        }

        processing.insert(id)
        processingStage[id] = ProcessingProgress()
        setStep(id, .transcribing, .running)
        defer { processing.remove(id) }

        let tempWAV = FileManager.default.temporaryDirectory.appendingPathComponent("retranscribe-\(id.uuidString).wav")
        defer { try? FileManager.default.removeItem(at: tempWAV) }

        do {
            let wavData = try Vault.read(micURL)
            try wavData.write(to: tempWAV, options: .atomic)
            let myName = Prefs.myName
            let keyterms = Array(uniqueNames(m.attendees + (myName.isEmpty ? [] : [myName])).prefix(50))
            let result = try await client.tracking(.batchTranscription, m).transcribe(
                fileURL: tempWAV,
                diarize: true,
                language: Prefs.language.isEmpty ? nil : Prefs.language,
                keyterms: keyterms
            )
            let words = (result.words ?? []).map {
                STTStream.Word(text: $0.text, start: $0.start, end: $0.end, speaker: $0.speaker)
            }
            let offset = m.audioOffsets?[AudioSource.mic.rawValue] ?? 0
            let segments = STTStream.group(words, offset: offset)
            var updated = m
            if !segments.isEmpty {
                updated.utterances = segments.map {
                    Utterance(source: .mic, speakerKey: "v\($0.speaker ?? 0)", start: $0.start, end: $0.end, text: $0.text)
                }
                updated.speakers = [:]
                SpeakerResolver.carryNames(from: m, into: &updated, includeMe: true)
                SpeakerResolver.carryMerges(from: m, into: &updated)
            }
            setStep(id, .transcribing, .done)

            setStep(id, .naming, .running)
            if Prefs.inferNames, !updated.unresolvedRemoteKeys.isEmpty {
                try? await SpeakerResolver.inferNames(
                    in: &updated,
                    candidates: uniqueNames(updated.attendees),
                    localNames: Prefs.knownPeople,
                    myName: myName,
                    captureProfile: updated.effectiveCaptureProfile,
                    client: client.tracking(.speakerNames, updated),
                    model: Prefs.model
                )
            }
            for key in updated.speakerKeys where updated.speakers[key] == nil {
                updated.speakers[key] = SpeakerInfo(name: nil, attribution: key == Meeting.meKey ? .me : .unknown)
            }
            updated.mode = updated.hasNamedRemoteSpeaker ? .named : .micOnly
            setStep(id, .naming, .done)

            setStep(id, .writing, .running)
            try await writeNotes(into: &updated, client: client)
            if updated.autoTitle, let notes = updated.enhancedNotes, let title = NotesGenerator.title(fromNotes: notes) {
                updated.title = title
            }
            setStep(id, .writing, .done)

            if !Prefs.keepsAudio {
                Vault.remove(micURL)
            }

            update(id) { $0 = updated }
            save(id)
            setStep(id, .tagging, .skipped)
            processingStage[id] = nil
        } catch {
            setStep(id, .transcribing, .failed(error.localizedDescription))
        }
    }

    // MARK: - Speaker Editing (Rename / Confirm / "That's me" / Merge / Clear)

    func canEditSpeakers(_ id: UUID) -> Bool {
        !processing.contains(id)
    }

    func renameSpeaker(_ key: String, to rawName: String, in id: UUID) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, canEditSpeakers(id), let m = meeting(id) else { return }

        let myName = Prefs.myName
        if key != Meeting.meKey, !myName.isEmpty, name.caseInsensitiveCompare(myName) == .orderedSame {
            markSpeakerAsMe(key, in: id)
            return
        }

        if key != Meeting.meKey, let existingKey = m.speaker(named: name, except: key) {
            mergeSpeakers(from: key, into: existingKey, in: id)
            return
        }

        if let s = session, s.meetingID == id {
            s.rejectedLive[key] = nil
        }

        update(id) { m in
            m.speakers[key] = SpeakerInfo(
                name: name,
                attribution: .manual,
                confidence: 1,
                evidence: nil,
                provisional: nil,
                identifiedLiveAt: m.speakers[key]?.identifiedLiveAt
            )
            m.refreshAttributionMode()
            if m.enhancedNotes != nil { m.speakersEditedAt = Date() }
        }
        Prefs.remember([name])
        publishLiveSpeakers()
        save(id)
    }

    func confirmSpeaker(_ key: String, in id: UUID) {
        guard let m = meeting(id) else { return }
        let liveName = (session?.meetingID == id) ? session?.liveSpeakers[key]?.name : nil
        let name = liveName ?? m.speakers[key]?.name
        guard let name, !name.isEmpty else { return }
        renameSpeaker(key, to: name, in: id)
    }

    /// Marks `key` as the current user (`Meeting.meKey`) — works both live during recording and post-meeting.
    func markSpeakerAsMe(_ key: String, in id: UUID) {
        guard canEditSpeakers(id), key != Meeting.meKey else { return }
        let myName = Prefs.myName
        update(id) { m in
            m.mergeSpeaker(key, into: Meeting.meKey)
            m.speakers[Meeting.meKey] = SpeakerInfo(
                name: myName.isEmpty ? nil : myName,
                attribution: .manual,
                confidence: 1
            )
            m.refreshAttributionMode()
            if m.enhancedNotes != nil { m.speakersEditedAt = Date() }
        }
        if let s = session, s.meetingID == id {
            s.rejectedLive[key] = nil
            s.identifier?.merge(key, into: Meeting.meKey)
            publishLiveSpeakers()
        }
        save(id)
    }

    func mergeSpeakers(from rawFrom: String, into rawTarget: String, in id: UUID) {
        let (from, target) = rawFrom == Meeting.meKey ? (rawTarget, rawFrom) : (rawFrom, rawTarget)
        guard from != target, canEditSpeakers(id) else { return }
        update(id) { m in
            m.mergeSpeaker(from, into: target)
            if target == Meeting.meKey {
                let myName = Prefs.myName
                m.speakers[Meeting.meKey] = SpeakerInfo(
                    name: myName.isEmpty ? nil : myName,
                    attribution: .manual,
                    confidence: 1
                )
            }
            m.refreshAttributionMode()
            if m.enhancedNotes != nil { m.speakersEditedAt = Date() }
        }
        if let s = session, s.meetingID == id {
            s.rejectedLive[from] = nil
            s.identifier?.merge(from, into: target)
            publishLiveSpeakers()
        }
        save(id)
    }

    func clearSpeakerName(_ key: String, in id: UUID) {
        guard canEditSpeakers(id) else { return }
        if let s = session, s.meetingID == id {
            if let liveName = s.liveSpeakers[key]?.name {
                s.rejectedLive[key] = liveName.lowercased()
            }
        }
        update(id) { m in
            m.speakers[key] = SpeakerInfo(name: nil, attribution: key == Meeting.meKey ? .me : .unknown)
            m.refreshAttributionMode()
            if m.enhancedNotes != nil { m.speakersEditedAt = Date() }
        }
        publishLiveSpeakers()
        save(id)
    }

    // MARK: - Notes, Chat, Library Actions

    func updateTitle(_ title: String, in id: UUID) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update(id) { m in
            m.title = trimmed
            m.autoTitle = false
        }
        scheduleSave(id)
    }

    func updateUserNotes(_ text: String, in id: UUID) {
        update(id) { $0.userNotes = text }
        scheduleSave(id)
    }

    func updateEnhancedNotes(_ text: String, in id: UUID) {
        update(id) { m in
            m.enhancedNotes = text
            m.markNotesEdited()
        }
        scheduleSave(id)
    }

    func toggleCheckbox(atLine index: Int, in id: UUID) {
        guard let m = meeting(id), let notes = m.enhancedNotes,
              let updated = NotesMarkdown.togglingCheckbox(atLine: index, in: notes)
        else { return }
        update(id) { $0.enhancedNotes = updated }
        save(id)
    }

    func ask(_ question: String, about id: UUID) async {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !asking.contains(id), let m = meeting(id) else { return }

        update(id) { $0.chat.append(ChatMessage(role: "user", content: trimmed)) }
        asking.insert(id)
        defer {
            asking.remove(id)
            save(id)
        }

        do {
            let client = try XAIClient.fromSettings().tracking(.ask, m)
            let answer = try await NotesGenerator.answer(
                trimmed,
                about: m,
                myName: Prefs.myName,
                client: client,
                model: Prefs.model
            )
            update(id) { $0.chat.append(ChatMessage(role: "assistant", content: answer)) }
        } catch {
            update(id) { $0.chat.append(ChatMessage(role: "assistant", content: "Error: \(error.localizedDescription)")) }
        }
    }

    func togglePin(_ id: UUID) {
        update(id) { $0.pinned = $0.isPinned ? nil : true }
        save(id)
    }

    func deleteMeeting(_ id: UUID) {
        guard recordingID != id, !processing.contains(id), let m = meeting(id) else {
            showBanner("Wait until recording and note writing finish before deleting.", severity: .warning)
            return
        }
        save(id)
        do {
            try trash.move(id, from: store.root)
            meetings.removeAll { $0.id == id }
            tagCatalog.reconcile(with: meetings)
            trash.show(MeetingTrash.Notice(meetingID: id, title: m.title))
        } catch {
            showBanner("Could not delete \"\(m.title)\": \(error.localizedDescription)", severity: .error)
        }
    }

    func undoTrash(_ notice: MeetingTrash.Notice) {
        do {
            try trash.restore(notice.meetingID, to: store.root)
            if let restored = store.load(notice.meetingID) {
                meetings.append(restored)
                meetings.sort { $0.startedAt > $1.startedAt }
                tagCatalog.reconcile(with: meetings)
            }
            trash.dismiss()
        } catch {
            showBanner("Could not restore \"\(notice.title)\": \(error.localizedDescription)", severity: .error)
        }
    }

    // MARK: - .groknola Bundle Export & Import

    /// Exports `meeting` as a `.groknola` file in a temporary directory ready for iOS Share Sheet / AirDrop.
    func exportBundleURL(for id: UUID, includeAudio: Bool = true) throws -> URL {
        guard let m = meeting(id) else {
            throw MeetingBundle.BundleError.missingMeetingJSON
        }
        save(id)
        let exportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("groknola-share-\(UUID().uuidString)", isDirectory: true)
        return try store.exportBundle(m, to: exportDir, includeAudio: includeAudio)
    }

    func importBundle(from url: URL) {
        guard url.isFileURL else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let manifest = try MeetingBundle.readManifest(from: url)
            let busy = recordingID == manifest.meeting.id || processing.contains(manifest.meeting.id)
            let result = try store.importBundle(from: url, conflict: busy ? .keepCopy : .replace)
            if let index = meetings.firstIndex(where: { $0.id == result.meeting.id }) {
                meetings[index] = result.meeting
            } else {
                meetings.append(result.meeting)
            }
            meetings.sort { $0.startedAt > $1.startedAt }
            tagCatalog.reconcile(with: meetings)
            navigateToMeetingID = result.meeting.id
            let verb = result.replacedExisting ? "Updated" : "Imported"
            showBanner("\(verb) \"\(result.meeting.title)\".", severity: .info)
        } catch {
            showBanner("Could not import bundle: \(error.localizedDescription)", severity: .error)
        }
    }
}
