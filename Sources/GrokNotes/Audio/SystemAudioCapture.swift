import AVFoundation
import ScreenCaptureKit

/// Decides when an app-scoped system audio stream has stayed silent long enough to widen to all apps except GrokNola.
struct SystemAudioFallbackWatchdog: Sendable {
    let timeout: TimeInterval
    let signalRMS: Double

    private(set) var startedAt: Date?
    private(set) var bufferCount = 0
    private(set) var sawAudio = false
    private(set) var didFallback = false

    init(timeout: TimeInterval = 5, signalRMS: Double = InputLevelMeter.signalRMS) {
        self.timeout = timeout
        self.signalRMS = signalRMS
    }

    mutating func arm(at now: Date) {
        startedAt = now
        bufferCount = 0
        sawAudio = false
        didFallback = false
    }

    mutating func disarm() {
        startedAt = nil
    }

    /// Records an incoming chunk's RMS level. Returns true once when the timeout has elapsed without non-silent audio.
    @discardableResult
    mutating func record(rms: Double, at now: Date) -> Bool {
        guard startedAt != nil, !didFallback else { return false }
        bufferCount += 1
        if rms >= signalRMS {
            sawAudio = true
            return false
        }
        return shouldFallback(at: now)
    }

    /// Returns true once when the timeout has elapsed without non-silent audio, including when zero buffers arrived.
    mutating func shouldFallback(at now: Date) -> Bool {
        guard let startedAt, !sawAudio, !didFallback else { return false }
        guard now.timeIntervalSince(startedAt) >= timeout else { return false }
        didFallback = true
        return true
    }
}

/// Captures what the other participants say by recording system audio with ScreenCaptureKit.
/// This needs the Screen & System Audio Recording permission. No video is kept.
/// With a known meeting app, only that app's audio is captured; if no audio arrives within a few seconds,
/// the filter widens automatically to all audio except GrokNola's.
final class SystemAudioCapture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    var onPCM: ((Data) -> Void)?
    var onError: ((String) -> Void)?

    private let app: MeetingDetector.App?
    private let converter = PCM16Converter()
    private let queue = DispatchQueue(label: "groknotes.system-audio")
    private let lock = NSLock()
    private var stream: SCStream?
    private var fallbackFilter: SCContentFilter?
    private var fallbackTimer: DispatchSourceTimer?
    private var watchdog = SystemAudioFallbackWatchdog()
    private var loggedConversionDrop = false

    deinit {
        fallbackTimer?.cancel()
    }

    init(app: MeetingDetector.App?) {
        self.app = app
    }

    /// Whether a running process is part of the meeting app: the app itself, one of its helpers,
    /// the parent browser of a Chromium PWA, or the system audio process for Safari, FaceTime, or Zoom.
    static func belongsToMeetingApp(bundleID: String, pid: pid_t, app: MeetingDetector.App) -> Bool {
        if pid == app.pid || bundleID == app.bundleID || bundleID.hasPrefix(app.bundleID + ".") {
            return true
        }
        if let parent = MeetingDetector.pwaParentBundleID(for: app.bundleID) {
            if bundleID == parent { return true }
            if bundleID.hasPrefix(parent + "."), !bundleID.hasPrefix(parent + ".app.") { return true }
        }
        switch app.bundleID {
        case "com.apple.Safari":
            return bundleID.hasPrefix("com.apple.WebKit.")
        case "com.apple.FaceTime":
            return bundleID == "com.apple.avconferenced" || bundleID.hasPrefix("com.apple.avconferenced.")
        case "us.zoom.xos":
            return bundleID.hasPrefix("us.zoom.")
        default:
            return false
        }
    }

    /// True when ScreenCaptureKit refused capture because Screen & System Audio Recording is missing,
    /// not yet applied after a relaunch, or tied to an older code signature.
    static func isPermissionDenied(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == SCStreamErrorDomain && nsError.code == SCStreamError.Code.userDeclined.rawValue
    }

    static func startFailureBannerMessage(for error: Error) -> String {
        if isPermissionDenied(error) {
            return "System audio is off (\(error.localizedDescription)). Recording the microphone only. In System Settings > Privacy & Security > Screen & System Audio Recording, remove GrokNola with −, add it back, and relaunch GrokNola."
        }
        return "System audio is off (\(error.localizedDescription)). Recording the microphone only. Allow Screen & System Audio Recording to separate remote speakers."
    }

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else {
            throw XAIError(message: "No display is available for audio capture.")
        }
        let ownApp = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
        let allAppsFilter = SCContentFilter(display: display, excludingApplications: ownApp, exceptingWindows: [])
        let meetingApps = app.map { app in
            content.applications.filter { Self.belongsToMeetingApp(bundleID: $0.bundleIdentifier, pid: $0.processID, app: app) }
        } ?? []
        let filter: SCContentFilter
        let scopedToApp = !meetingApps.isEmpty
        if scopedToApp {
            filter = SCContentFilter(display: display, including: meetingApps, exceptingWindows: [])
            let matched = meetingApps.map { "\($0.bundleIdentifier)(\($0.processID))" }.joined(separator: ", ")
            NSLog("GrokNotes: system audio scoped to %@ [%@]", app?.name ?? "meeting app", matched)
        } else {
            if let app {
                NSLog("GrokNotes: detected %@ (%@) had no matching shareable processes; capturing all apps except GrokNola", app.name, app.bundleID)
            } else {
                NSLog("GrokNotes: no meeting app found for system audio; capturing all apps except GrokNola")
            }
            filter = allAppsFilter
        }

        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 1
        // ScreenCaptureKit always produces video. Keep it as small and slow as possible.
        config.width = 2
        config.height = 2
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()

        lock.withLock {
            self.stream = stream
            self.fallbackFilter = scopedToApp ? allAppsFilter : nil
            self.fallbackTimer?.cancel()
            self.fallbackTimer = nil
            if scopedToApp {
                self.watchdog.arm(at: Date())
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + self.watchdog.timeout)
                timer.setEventHandler { [weak self] in
                    self?.checkFallbackTimeout()
                }
                self.fallbackTimer = timer
                timer.resume()
            } else {
                self.watchdog.disarm()
            }
        }
    }

    func stop() async {
        let activeStream = lock.withLock { () -> SCStream? in
            watchdog.disarm()
            fallbackTimer?.cancel()
            fallbackTimer = nil
            fallbackFilter = nil
            let current = stream
            stream = nil
            return current
        }
        try? await activeStream?.stopCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid else { return }
        guard let buffer = sampleBuffer.makePCMBuffer(),
              let data = converter.convert(buffer)
        else {
            if !loggedConversionDrop {
                loggedConversionDrop = true
                NSLog("GrokNotes: dropped a system audio sample buffer during PCM conversion")
            }
            return
        }
        let rms = SpeechActivity.level(data)
        let action = lock.withLock { () -> (SCStream, SCContentFilter, Int, TimeInterval)? in
            let shouldWiden = watchdog.record(rms: rms, at: Date())
            if watchdog.sawAudio {
                fallbackTimer?.cancel()
                fallbackTimer = nil
                fallbackFilter = nil
            }
            guard shouldWiden, let activeStream = self.stream, let filter = fallbackFilter else { return nil }
            fallbackTimer?.cancel()
            fallbackTimer = nil
            fallbackFilter = nil
            return (activeStream, filter, watchdog.bufferCount, watchdog.timeout)
        }
        if let (activeStream, filter, buffers, timeout) = action {
            widen(stream: activeStream, to: filter, silentBuffers: buffers, after: timeout)
        }
        onPCM?(data)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        let nsError = error as NSError
        NSLog("GrokNotes: system audio stopped: %@ (%@ %ld)", error.localizedDescription, nsError.domain, nsError.code)
        lock.withLock {
            watchdog.disarm()
            fallbackTimer?.cancel()
            fallbackTimer = nil
            fallbackFilter = nil
        }
        onError?("System audio stopped: \(error.localizedDescription)")
    }

    private func checkFallbackTimeout() {
        let action = lock.withLock { () -> (SCStream, SCContentFilter, Int, TimeInterval)? in
            guard watchdog.shouldFallback(at: Date()),
                  let activeStream = stream, let filter = fallbackFilter
            else { return nil }
            fallbackTimer?.cancel()
            fallbackTimer = nil
            fallbackFilter = nil
            return (activeStream, filter, watchdog.bufferCount, watchdog.timeout)
        }
        if let (activeStream, filter, buffers, timeout) = action {
            widen(stream: activeStream, to: filter, silentBuffers: buffers, after: timeout)
        }
    }

    private func widen(stream: SCStream, to filter: SCContentFilter, silentBuffers: Int, after timeout: TimeInterval) {
        let target = app.map { "\($0.name) (\($0.bundleID))" } ?? "meeting app"
        NSLog(
            "GrokNotes: no system audio from %@ after %.0fs (%ld silent buffers); widening capture to all apps except GrokNola",
            target, timeout, silentBuffers
        )
        stream.updateContentFilter(filter) { error in
            if let error {
                let nsError = error as NSError
                NSLog("GrokNotes: failed to widen system audio filter: %@ (%@ %ld)", error.localizedDescription, nsError.domain, nsError.code)
            } else {
                NSLog("GrokNotes: widened system audio capture to all apps except GrokNola")
            }
        }
    }
}
