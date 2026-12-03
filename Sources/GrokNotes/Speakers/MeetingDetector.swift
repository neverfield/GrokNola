import AppKit
import CoreAudio

enum MeetingDetector {
    struct App: Equatable, Sendable {
        let bundleID: String
        let name: String
        let pid: pid_t
        let isBrowser: Bool
    }

    struct RunningApp: Equatable, Sendable {
        let bundleID: String
        let pid: pid_t
    }

    struct WindowInfo: Equatable, Sendable {
        let pid: pid_t
        let title: String
        let isOnScreen: Bool
    }

    private static let nativeApps: [String: String] = [
        "us.zoom.xos": "Zoom",
        "com.microsoft.teams2": "Microsoft Teams",
        "com.microsoft.teams": "Microsoft Teams",
        "com.tinyspeck.slackmacgap": "Slack",
        "Cisco-Systems.Spark": "Webex",
        "com.cisco.webexmeetingsapp": "Webex",
        "com.apple.FaceTime": "FaceTime",
    ]

    private static let browsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary",
        "com.apple.Safari", "company.thebrowser.Browser",
        "com.microsoft.edgemac", "com.microsoft.edgemac.Beta", "com.microsoft.edgemac.Dev", "com.microsoft.edgemac.Canary",
        "com.brave.Browser", "com.brave.Browser.beta", "com.brave.Browser.nightly",
        "org.mozilla.firefox", "com.vivaldi.Vivaldi",
    ]

    /// Parent browser bundle IDs whose installed web apps (PWAs) use `<browser>.app.<id>`.
    static let pwaParentBrowsers: [String] = [
        "com.google.Chrome",
        "com.google.Chrome.beta",
        "com.google.Chrome.canary",
        "com.microsoft.edgemac",
        "com.microsoft.edgemac.Beta",
        "com.microsoft.edgemac.Dev",
        "com.microsoft.edgemac.Canary",
        "com.brave.Browser",
        "com.brave.Browser.beta",
        "com.brave.Browser.nightly",
        "com.vivaldi.Vivaldi",
        "company.thebrowser.Browser",
    ]

    static func pwaParentBundleID(for bundleID: String) -> String? {
        pwaParentBrowsers.first { bundleID.hasPrefix($0 + ".app.") }
    }

    static func isBrowserBundleID(_ bundleID: String) -> Bool {
        browsers.contains(bundleID) || pwaParentBundleID(for: bundleID) != nil
    }

    /// True when any process, not only this app, is reading from the default input device.
    static func micInUse() -> Bool {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else {
            return false
        }
        var running: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }

    /// Window titles that show an app is in a call, not just open in the background.
    private static let callWindowHints: [String: [String]] = [
        "us.zoom.xos": ["Zoom Meeting", "Zoom Webinar"],
        "com.tinyspeck.slackmacgap": ["Huddle"],
    ]

    /// Whether the app's call window can be told apart by its title: Google Meet tabs, Zoom, and Slack huddles.
    static func knowsCallWindowTitle(bundleID: String, isBrowser: Bool) -> Bool {
        isBrowser || callWindowHints[bundleID] != nil
    }

    /// Whether a window title is the app's call window. Nil for an app whose call window has no known title.
    static func isCallWindowTitle(_ title: String, bundleID: String, isBrowser: Bool) -> Bool? {
        if isBrowser { return isMeetTitle(title) }
        guard let hints = callWindowHints[bundleID] else { return nil }
        return hints.contains { title.localizedCaseInsensitiveContains($0) }
    }

    private static func isMeetTitle(_ title: String) -> Bool {
        title.hasPrefix("Meet - ") || title.hasPrefix("Meet – ") || title.localizedCaseInsensitiveContains("Google Meet")
    }

    private struct Candidate {
        let app: App
        /// True when a window title confirms an active call (Zoom Meeting, Slack Huddle, or a Google Meet window).
        /// False for heuristic mic-only matches such as Teams, Webex, or FaceTime.
        let confirmedByTitle: Bool
        let hasOnScreenCallWindow: Bool
        /// Lowest front-to-back window index of a matching window; `Int.max` when none is on screen or listed.
        let frontmostWindowOrder: Int
    }

    /// Returns the app that is in a call right now, or nil.
    /// Pass `micInUse` from before this app opens the microphone.
    /// Confirmed call windows (Google Meet, Zoom Meeting, Slack Huddle) beat heuristic mic-only apps
    /// (Teams, Webex, FaceTime). When multiple heuristic apps are open and none is frontmost, returns nil
    /// rather than locking capture onto an arbitrary idle app.
    static func detect(micInUse: Bool) -> App? {
        let runningApps = NSWorkspace.shared.runningApplications.compactMap { app -> RunningApp? in
            guard let id = app.bundleIdentifier else { return nil }
            return RunningApp(bundleID: id, pid: app.processIdentifier)
        }
        return detect(
            runningApps: runningApps,
            windows: windowInfos(),
            canReadTitles: CGPreflightScreenCaptureAccess(),
            micInUse: micInUse,
            frontmostPID: NSWorkspace.shared.frontmostApplication?.processIdentifier
        )
    }

    static func detect(
        runningApps: [RunningApp],
        windows: [WindowInfo],
        canReadTitles: Bool,
        micInUse: Bool,
        frontmostPID: pid_t?
    ) -> App? {
        var windowsByPID: [pid_t: [(order: Int, info: WindowInfo)]] = [:]
        for (order, info) in windows.enumerated() {
            windowsByPID[info.pid, default: []].append((order, info))
        }

        var candidates: [Candidate] = []
        for running in runningApps {
            let appWindows = windowsByPID[running.pid] ?? []
            if let name = nativeApps[running.bundleID] {
                if canReadTitles, callWindowHints[running.bundleID] != nil {
                    let matching = appWindows.filter {
                        !$0.info.title.isEmpty && isCallWindowTitle($0.info.title, bundleID: running.bundleID, isBrowser: false) == true
                    }
                    if !matching.isEmpty {
                        let onScreen = matching.filter { $0.info.isOnScreen }
                        let bestOrder = (onScreen.first ?? matching.first)?.order ?? Int.max
                        candidates.append(Candidate(
                            app: App(bundleID: running.bundleID, name: name, pid: running.pid, isBrowser: false),
                            confirmedByTitle: true,
                            hasOnScreenCallWindow: !onScreen.isEmpty,
                            frontmostWindowOrder: bestOrder
                        ))
                    }
                } else if micInUse {
                    let onScreen = appWindows.filter { $0.info.isOnScreen }
                    let bestOrder = onScreen.first?.order ?? Int.max
                    candidates.append(Candidate(
                        app: App(bundleID: running.bundleID, name: name, pid: running.pid, isBrowser: false),
                        confirmedByTitle: false,
                        hasOnScreenCallWindow: !onScreen.isEmpty,
                        frontmostWindowOrder: bestOrder
                    ))
                }
            } else if isBrowserBundleID(running.bundleID) {
                let matching = appWindows.filter { !$0.info.title.isEmpty && isMeetTitle($0.info.title) }
                if !matching.isEmpty {
                    let onScreen = matching.filter { $0.info.isOnScreen }
                    let bestOrder = (onScreen.first ?? matching.first)?.order ?? Int.max
                    candidates.append(Candidate(
                        app: App(bundleID: running.bundleID, name: "Google Meet", pid: running.pid, isBrowser: true),
                        confirmedByTitle: true,
                        hasOnScreenCallWindow: !onScreen.isEmpty,
                        frontmostWindowOrder: bestOrder
                    ))
                }
            }
        }

        let confirmed = candidates.filter(\.confirmedByTitle)
        if !confirmed.isEmpty {
            if let frontmostPID, let front = confirmed.first(where: { $0.app.pid == frontmostPID }) {
                return front.app
            }
            return confirmed.min(by: isHigherPriority)?.app
        }

        let heuristic = candidates.filter { !$0.confirmedByTitle }
        guard !heuristic.isEmpty else { return nil }
        if let frontmostPID, let front = heuristic.first(where: { $0.app.pid == frontmostPID }) {
            return front.app
        }
        return heuristic.count == 1 ? heuristic[0].app : nil
    }

    private static func isHigherPriority(_ lhs: Candidate, _ rhs: Candidate) -> Bool {
        if lhs.hasOnScreenCallWindow != rhs.hasOnScreenCallWindow {
            return lhs.hasOnScreenCallWindow
        }
        if lhs.frontmostWindowOrder != rhs.frontmostWindowOrder {
            return lhs.frontmostWindowOrder < rhs.frontmostWindowOrder
        }
        return fallbackRank(lhs.app) < fallbackRank(rhs.app)
    }

    private static func fallbackRank(_ app: App) -> Int {
        if !app.isBrowser && app.bundleID != "com.tinyspeck.slackmacgap" { return 0 }
        if app.isBrowser { return 1 }
        return 2
    }

    /// Whether `app` still has its call open, for noticing a recording left running after the call.
    /// False once the app quits. Nil when it cannot tell: no Screen Recording permission, or an app such as
    /// Teams whose call window has no known title, since the microphone is always in use while recording.
    static func callWindowOpen(for app: App) -> Bool? {
        guard let running = NSRunningApplication(processIdentifier: app.pid), !running.isTerminated else { return false }
        guard CGPreflightScreenCaptureAccess() else { return nil }
        let titles = windowInfos().filter { $0.pid == app.pid && !$0.title.isEmpty }.map(\.title)
        guard knowsCallWindowTitle(bundleID: app.bundleID, isBrowser: app.isBrowser) else { return nil }
        return titles.contains { isCallWindowTitle($0, bundleID: app.bundleID, isBrowser: app.isBrowser) == true }
    }

    /// Window titles are only visible with the Screen Recording permission.
    private static func windowInfos() -> [WindowInfo] {
        guard let windows = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return []
        }
        var result: [WindowInfo] = []
        for window in windows {
            guard let pid = window[kCGWindowOwnerPID as String] as? pid_t else { continue }
            let title = (window[kCGWindowName as String] as? String) ?? ""
            let isOnScreen = (window[kCGWindowIsOnscreen as String] as? Bool) ?? false
            result.append(WindowInfo(pid: pid, title: title, isOnScreen: isOnScreen))
        }
        return result
    }
}
