import AVFoundation
import Foundation
import GrokNotesCore

/// Captures the iPhone microphone as 16 kHz mono PCM16 using `AVAudioSession` (`.record`)
/// and `AVAudioEngine`, with automatic recovery from phone-call / Siri interruptions and
/// audio-route changes (e.g. AirPods connect/disconnect).
final class IOSMicCapture: @unchecked Sendable {
    enum InterruptionEvent: Sendable {
        case began
        case ended(shouldResume: Bool, resumed: Bool)
    }

    /// Delivered on a serial DSP queue with 16 kHz mono PCM16 bytes.
    var onPCM: ((Data) -> Void)?
    /// Delivered on the main queue when an interruption begins or ends.
    var onInterruption: ((InterruptionEvent) -> Void)?
    /// Delivered on the main queue when the active microphone route changes.
    var onRouteChange: ((String) -> Void)?
    /// Delivered on the main queue if engine recovery fails after an interruption or route change.
    var onError: ((String) -> Void)?

    private let controlQueue = DispatchQueue(label: "groknotes.ios.mic.control")
    private let dspQueue = DispatchQueue(label: "groknotes.ios.mic.dsp")
    private let leveler = MicLeveler()

    private let gateLock = NSLock()
    private var activeGeneration: UInt64 = 0
    private var acceptingAudio = false

    private var engine = AVAudioEngine()
    private var mode: Prefs.IOSAudioMode = .measurement
    private var allowBluetooth = true
    private var running = false
    private var userPaused = false
    private var interrupted = false

    private var interruptionObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var configObserver: NSObjectProtocol?

    /// Bluetooth Hands-Free Profile option compatible across iOS 17–26 SDKs.
    private static var bluetoothHFPOption: AVAudioSession.CategoryOptions {
        #if compiler(>=6.2)
        return .allowBluetoothHFP
        #else
        return .allowBluetooth
        #endif
    }

    static var isAuthorized: Bool {
        AVAudioApplication.shared.recordPermission == .granted
    }

    static func requestPermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            return true
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        case .denied:
            return false
        @unknown default:
            return false
        }
    }

    static var currentInputName: String {
        AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName ?? "iPhone Microphone"
    }

    deinit {
        invalidateGeneration()
        removeObservers()
        teardownEngine()
    }

    func start(mode: Prefs.IOSAudioMode = .measurement, allowBluetooth: Bool = true) throws {
        try controlQueue.sync {
            self.mode = mode
            self.allowBluetooth = allowBluetooth
            self.interrupted = false
            self.userPaused = false
            try configureAudioSession()
            installObservers()
            try startEngine()
            running = true
        }
        let routeName = Self.currentInputName
        DispatchQueue.main.async { [weak self] in
            self?.onRouteChange?(routeName)
        }
    }

    func stop() {
        controlQueue.sync {
            running = false
            userPaused = false
            interrupted = false
            invalidateGeneration()
            removeObservers()
            teardownEngine()
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// Suspends the tap while the user manually pauses recording, keeping the session ready to resume.
    func pauseEngine() {
        controlQueue.sync {
            guard running else { return }
            userPaused = true
            invalidateGeneration()
            teardownEngine()
        }
    }

    /// Restarts the tap after a manual pause.
    func resumeEngine() throws {
        try controlQueue.sync {
            guard running else { return }
            userPaused = false
            guard !interrupted else { return }
            try configureAudioSession()
            try startEngine()
        }
    }

    // MARK: - Session & Engine

    private func configureAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        let avMode: AVAudioSession.Mode = mode == .measurement ? .measurement : .default
        let options: AVAudioSession.CategoryOptions = allowBluetooth ? [Self.bluetoothHFPOption] : []
        try session.setCategory(.record, mode: avMode, options: options)
        try? session.setPreferredSampleRate(16_000)
        try? session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true)
    }

    private func startEngine() throws {
        teardownEngine()
        engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw XAIError(message: "No microphone input is currently available.")
        }

        let gen = nextGeneration(accepting: true)
        let converter = PCM16Converter()
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] buffer, _ in
            guard let self, self.isGenerationActive(gen) else { return }
            // Convert synchronously before CoreAudio can recycle `buffer`.
            guard let pcm = converter.convert(buffer) else { return }
            self.dspQueue.async { [weak self] in
                guard let self, self.isGenerationActive(gen) else { return }
                let leveled = self.leveler.process(pcm)
                self.onPCM?(leveled)
            }
        }
        engine.prepare()
        try engine.start()
        observeEngineConfig()
    }

    private func nextGeneration(accepting: Bool) -> UInt64 {
        gateLock.withLock {
            activeGeneration &+= 1
            acceptingAudio = accepting
            return activeGeneration
        }
    }

    private func invalidateGeneration() {
        _ = nextGeneration(accepting: false)
    }

    private func isGenerationActive(_ expected: UInt64) -> Bool {
        gateLock.withLock { acceptingAudio && activeGeneration == expected }
    }

    private func teardownEngine() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine.reset()
    }

    // MARK: - Interruptions & Route Changes

    private func installObservers() {
        removeObservers()
        let center = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            self?.handleInterruption(note)
        }

        routeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: nil
        ) { [weak self] note in
            self?.handleRouteChange(note)
        }
    }

    private func observeEngineConfig() {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            self?.restartAfterHardwareChange()
        }
    }

    private func removeObservers() {
        let center = NotificationCenter.default
        if let interruptionObserver {
            center.removeObserver(interruptionObserver)
            self.interruptionObserver = nil
        }
        if let routeObserver {
            center.removeObserver(routeObserver)
            self.routeObserver = nil
        }
        if let configObserver {
            center.removeObserver(configObserver)
            self.configObserver = nil
        }
    }

    private func handleInterruption(_ notification: Notification) {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType)
        else { return }

        switch type {
        case .began:
            controlQueue.async { [weak self] in
                guard let self, self.running else { return }
                self.interrupted = true
                self.invalidateGeneration()
                self.teardownEngine()
                DispatchQueue.main.async { [weak self] in
                    self?.onInterruption?(.began)
                }
            }

        case .ended:
            let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
            let shouldResume = options.contains(.shouldResume)

            controlQueue.async { [weak self] in
                guard let self, self.running else { return }
                self.interrupted = false
                var resumed = false
                if shouldResume, !self.userPaused {
                    do {
                        try self.configureAudioSession()
                        try self.startEngine()
                        resumed = true
                    } catch {
                        let message = "Could not resume microphone after interruption: \(error.localizedDescription)"
                        DispatchQueue.main.async { [weak self] in
                            self?.onError?(message)
                        }
                    }
                }
                let routeName = Self.currentInputName
                DispatchQueue.main.async { [weak self] in
                    self?.onRouteChange?(routeName)
                    self?.onInterruption?(.ended(shouldResume: shouldResume, resumed: resumed))
                }
            }

        @unknown default:
            break
        }
    }

    private func handleRouteChange(_ notification: Notification) {
        let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
        let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) ?? .unknown

        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .override, .routeConfigurationChange, .categoryChange:
            restartAfterHardwareChange()
        default:
            let routeName = Self.currentInputName
            DispatchQueue.main.async { [weak self] in
                self?.onRouteChange?(routeName)
            }
        }
    }

    private func restartAfterHardwareChange() {
        controlQueue.async { [weak self] in
            guard let self, self.running, !self.interrupted, !self.userPaused else { return }
            do {
                try self.configureAudioSession()
                try self.startEngine()
                let routeName = Self.currentInputName
                DispatchQueue.main.async { [weak self] in
                    self?.onRouteChange?(routeName)
                }
            } catch {
                let message = "Microphone route changed and could not restart: \(error.localizedDescription)"
                DispatchQueue.main.async { [weak self] in
                    self?.onError?(message)
                }
            }
        }
    }
}
