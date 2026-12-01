import Combine
import Foundation

/// Input level of one capture source, written from its audio thread and read by the meter timer.
public final class InputLevelMeter: @unchecked Sendable {
    /// RMS above this counts as speech. Matches the remote-speech threshold the snapshotter uses.
    public static let speechRMS = 500.0
    /// RMS below this is treated as no signal at all, such as a muted or wrong input device.
    public static let signalRMS = 40.0

    private let lock = NSLock()
    private var peak = 0.0
    private var lastSignal = Date()
    private var lastSpeech = Date.distantPast

    public init() {}

    /// Starts the silence clocks over, after a pause in which nothing was measured.
    public func restartClocks(at now: Date = Date()) {
        lock.withLock {
            peak = 0
            lastSignal = now
            lastSpeech = now
        }
    }

    /// Called from the audio thread with each PCM16 chunk.
    public func record(_ pcm: Data) {
        let rms = SpeechActivity.level(pcm)
        let now = Date()
        lock.withLock {
            peak = max(peak, rms)
            if rms >= Self.signalRMS { lastSignal = now }
            if rms >= Self.speechRMS { lastSpeech = now }
        }
    }

    /// The loudest level since the last read, from 0 to 1 on a -60...0 dBFS scale, and when the source was last heard.
    public func read() -> (level: Double, lastSignal: Date, lastSpeech: Date) {
        lock.withLock {
            let rms = peak
            peak = 0
            let dB = rms > 0 ? 20 * log10(rms / 32_767) : -60
            return (min(max((dB + 60) / 60, 0), 1), lastSignal, lastSpeech)
        }
    }
}

/// State that changes every second or faster while a meeting is recorded: the clock and interim text.
/// It is separate from `AppState` so a tick redraws only the views that show these values, not the sidebar,
/// Home, or the transcript. Input levels publish ten times a second from their own object, `levels`.
@MainActor
public final class RecordingModel: ObservableObject {
    @Published public private(set) var elapsed: TimeInterval = 0
    @Published public var liveMe = ""
    @Published public private(set) var liveThem = ""
    /// The diarized speaker of the interim call-audio text, or nil until the stream labels it.
    @Published public private(set) var liveThemKey: String?
    /// The name the meeting app shows as talking, when the interim text has no speaker key that matches it.
    @Published public private(set) var liveThemTalker: String?
    /// The last finished utterance on each side, for the live strip when no interim text is showing.
    @Published public private(set) var lastMe = ""
    @Published public private(set) var lastThem = ""
    /// The speaker key of the last finished call-audio utterance, for the name beside the live line.
    @Published public private(set) var lastThemKey: String?
    /// When the current recording started. Not published; it is set before `AppState.recordingID`.
    public private(set) var startedAt: Date?
    public let levels = InputLevels()
    public let speakers = LiveSpeakerNames()

    public init() {}

    public func reset(startedAt: Date? = nil) {
        self.startedAt = startedAt
        elapsed = 0
        liveMe = ""
        liveThem = ""
        liveThemKey = nil
        liveThemTalker = nil
        lastMe = ""
        lastThem = ""
        lastThemKey = nil
        levels.reset()
        speakers.reset()
    }

    public func setElapsed(_ seconds: TimeInterval) {
        if Int(seconds) != Int(elapsed) { elapsed = seconds }
    }

    public func heardLive(_ text: String, key: String?, talker: String?) {
        if liveThem != text { liveThem = text }
        if liveThemKey != key { liveThemKey = key }
        if liveThemTalker != talker { liveThemTalker = talker }
    }

    public func heardFinal(_ text: String, source: AudioSource, key: String? = nil) {
        if source == .mic {
            lastMe = text
        } else {
            lastThem = text
            if lastThemKey != key { lastThemKey = key }
        }
    }
}

/// Speaker names found while recording, published only when a name changes.
/// Speaker chips and the live lines observe this, so a name redraws them and nothing else.
@MainActor
public final class LiveSpeakerNames: ObservableObject {
    /// Names for the meeting being recorded: names you set, then names found live, confirmed or not.
    @Published public private(set) var infos: [String: SpeakerInfo] = [:]
    /// True while speakers are being identified live, so unnamed voices can show "identifying…".
    @Published public private(set) var identifying = false

    public init() {}

    public func set(_ infos: [String: SpeakerInfo]) {
        if infos != self.infos { self.infos = infos }
    }

    public func setIdentifying(_ on: Bool) {
        if identifying != on { identifying = on }
    }

    public func reset() {
        set([:])
        setIdentifying(false)
    }
}

/// Mic and call-audio meters and health, published about ten times a second while recording.
@MainActor
public final class InputLevels: ObservableObject {
    /// One capture source's meter and health.
    public struct Source: Equatable, Sendable {
        /// 0 to 1, quantized so small changes do not publish.
        public var level: Double
        public var active: Bool
        /// A reason to check this source, shown in orange beside its meter.
        public var warning: String?
        /// The transcription stream's reconnect or error message.
        public var streamStatus: String?

        public init(
            level: Double = 0.0,
            active: Bool = false,
            warning: String? = nil,
            streamStatus: String? = nil
        ) {
            self.level = level
            self.active = active
            self.warning = warning
            self.streamStatus = streamStatus
        }
    }

    /// Silence on one side for longer than this, while the other side talks, raises a warning.
    public static let silenceWarningSeconds: TimeInterval = 20

    @Published public private(set) var mic = Source()
    @Published public private(set) var system = Source()
    /// When anyone, on either side, last spoke. Not published; read once a second.
    public private(set) var lastSpeech = Date.distantPast

    public let micMeter = InputLevelMeter()
    public let systemMeter = InputLevelMeter()

    public init() {}

    public func reset() {
        mic = Source()
        system = Source()
        lastSpeech = .distantPast
    }

    public func setActive(mic: Bool, system: Bool) {
        self.mic.active = mic
        self.system.active = system
        if !mic { self.mic.warning = nil; self.mic.level = 0 }
        if !system { self.system.warning = nil; self.system.level = 0 }
    }

    /// Resumes metering after a pause, so the silence warnings do not count the paused time.
    public func resume(mic: Bool, system: Bool) {
        micMeter.restartClocks()
        systemMeter.restartClocks()
        setActive(mic: mic, system: system)
    }

    public func setStreamStatus(_ status: String?, source: AudioSource) {
        if source == .mic {
            if mic.streamStatus != status { mic.streamStatus = status }
        } else if system.streamStatus != status {
            system.streamStatus = status
        }
    }

    /// Samples both meters and updates the silence warnings.
    public func sample(elapsed: TimeInterval, now: Date = Date()) {
        let m = micMeter.read()
        let s = systemMeter.read()
        lastSpeech = max(lastSpeech, mic.active ? m.lastSpeech : .distantPast, system.active ? s.lastSpeech : .distantPast)
        let micSilent = now.timeIntervalSince(m.lastSignal)
        let systemQuiet = now.timeIntervalSince(s.lastSpeech)
        let micTalking = now.timeIntervalSince(m.lastSpeech) < Self.silenceWarningSeconds
        let othersTalking = systemQuiet < Self.silenceWarningSeconds

        var nextMic = mic
        nextMic.level = mic.active ? Self.quantize(m.level) : 0
        nextMic.warning = mic.active && system.active && othersTalking && micSilent > Self.silenceWarningSeconds
            ? "No audio from your mic for \(Int(micSilent))s — check the input device in System Settings > Sound."
            : nil
        var nextSystem = system
        nextSystem.level = system.active ? Self.quantize(s.level) : 0
        nextSystem.warning = system.active && micTalking && systemQuiet > Self.silenceWarningSeconds && elapsed > Self.silenceWarningSeconds
            ? "No call audio — is the meeting app playing through this Mac?"
            : nil
        if nextMic != mic { mic = nextMic }
        if nextSystem != system { system = nextSystem }
    }

    private static func quantize(_ level: Double) -> Double {
        (level * 12).rounded() / 12
    }
}
