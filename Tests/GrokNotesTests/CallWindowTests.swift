import XCTest
@testable import GrokNotes

final class CallWindowTests: XCTestCase {
    private let zoom = "us.zoom.xos"
    private let slack = "com.tinyspeck.slackmacgap"
    private let teams = "com.microsoft.teams2"
    private let webex = "Cisco-Systems.Spark"
    private let chrome = "com.google.Chrome"
    private let edgePWA = "com.microsoft.edgemac.app.kjgfgldnnfoeklkmfkjfagphfepbbdan"

    func testKnownCallWindowTitles() {
        XCTAssertEqual(MeetingDetector.isCallWindowTitle("Zoom Meeting", bundleID: zoom, isBrowser: false), true)
        XCTAssertEqual(MeetingDetector.isCallWindowTitle("Zoom Workplace", bundleID: zoom, isBrowser: false), false)
        XCTAssertEqual(MeetingDetector.isCallWindowTitle("Huddle with Ana", bundleID: slack, isBrowser: false), true)
        XCTAssertEqual(MeetingDetector.isCallWindowTitle("Slack | general", bundleID: slack, isBrowser: false), false)
        XCTAssertEqual(MeetingDetector.isCallWindowTitle("Meet - abc-defg-hij", bundleID: chrome, isBrowser: true), true)
        XCTAssertEqual(MeetingDetector.isCallWindowTitle("Meet – abc-defg-hij", bundleID: edgePWA, isBrowser: true), true)
        XCTAssertEqual(MeetingDetector.isCallWindowTitle("Inbox - Gmail", bundleID: chrome, isBrowser: true), false)
        XCTAssertNil(MeetingDetector.isCallWindowTitle("Meeting with Ana", bundleID: teams, isBrowser: false))
    }

    func testMonitorScansOnlyCallWindowsWhenTheTitleIsKnown() {
        XCTAssertTrue(ActiveSpeakerMonitor.shouldScan(windowTitle: "Zoom Meeting", bundleID: zoom, isBrowser: false))
        XCTAssertFalse(ActiveSpeakerMonitor.shouldScan(windowTitle: "Zoom Workplace", bundleID: zoom, isBrowser: false))
        XCTAssertFalse(ActiveSpeakerMonitor.shouldScan(windowTitle: nil, bundleID: slack, isBrowser: false))
        XCTAssertFalse(ActiveSpeakerMonitor.shouldScan(windowTitle: nil, bundleID: chrome, isBrowser: true))
        XCTAssertTrue(ActiveSpeakerMonitor.shouldScan(windowTitle: "Chat | Microsoft Teams", bundleID: teams, isBrowser: false))
        XCTAssertTrue(ActiveSpeakerMonitor.shouldScan(windowTitle: nil, bundleID: teams, isBrowser: false))
    }

    func testSnapshotsNeedACallTitledWindow() {
        let zoomApp = MeetingDetector.App(bundleID: zoom, name: "Zoom", pid: 1, isBrowser: false)
        let teamsApp = MeetingDetector.App(bundleID: teams, name: "Microsoft Teams", pid: 2, isBrowser: false)
        let meet = MeetingDetector.App(bundleID: chrome, name: "Google Meet", pid: 3, isBrowser: true)
        XCTAssertTrue(WindowSnapshotter.isCallWindow(title: "Zoom Meeting", app: zoomApp))
        XCTAssertFalse(WindowSnapshotter.isCallWindow(title: "Zoom Workplace", app: zoomApp))
        XCTAssertFalse(WindowSnapshotter.isCallWindow(title: nil, app: zoomApp))
        XCTAssertFalse(WindowSnapshotter.isCallWindow(title: "Meeting with Ana | Microsoft Teams", app: teamsApp))
        XCTAssertFalse(WindowSnapshotter.isCallWindow(title: "Call", app: teamsApp))
        XCTAssertTrue(WindowSnapshotter.isCallWindow(title: "Meet - abc-defg-hij", app: meet))
        XCTAssertFalse(WindowSnapshotter.isCallWindow(title: "Calendar - Meeting", app: meet))
    }

    func testRecognizesChromiumPWABundleIDs() {
        XCTAssertEqual(MeetingDetector.pwaParentBundleID(for: edgePWA), "com.microsoft.edgemac")
        XCTAssertEqual(MeetingDetector.pwaParentBundleID(for: "com.google.Chrome.app.abcdef"), "com.google.Chrome")
        XCTAssertEqual(MeetingDetector.pwaParentBundleID(for: "com.brave.Browser.app.abcdef"), "com.brave.Browser")
        XCTAssertEqual(MeetingDetector.pwaParentBundleID(for: "com.vivaldi.Vivaldi.app.abcdef"), "com.vivaldi.Vivaldi")
        XCTAssertEqual(MeetingDetector.pwaParentBundleID(for: "company.thebrowser.Browser.app.abcdef"), "company.thebrowser.Browser")
        XCTAssertNil(MeetingDetector.pwaParentBundleID(for: "com.microsoft.edgemac"))
        XCTAssertTrue(MeetingDetector.isBrowserBundleID(edgePWA))
        XCTAssertTrue(MeetingDetector.isBrowserBundleID("com.brave.Browser.app.abcdef"))
        XCTAssertFalse(MeetingDetector.isBrowserBundleID(teams))
    }

    func testEdgePWAMeetBeatsIdleTeamsInBackground() {
        let running = [
            MeetingDetector.RunningApp(bundleID: teams, pid: 10),
            MeetingDetector.RunningApp(bundleID: edgePWA, pid: 20),
        ]
        // Teams even sits earlier in window order and GrokNola (pid 99) is frontmost while clicking Start notes.
        let windows = [
            MeetingDetector.WindowInfo(pid: 10, title: "Chat | Microsoft Teams", isOnScreen: true),
            MeetingDetector.WindowInfo(pid: 20, title: "Meet - abc-defg-hij", isOnScreen: true),
        ]
        let detected = MeetingDetector.detect(
            runningApps: running,
            windows: windows,
            canReadTitles: true,
            micInUse: true,
            frontmostPID: 99
        )
        XCTAssertEqual(detected, MeetingDetector.App(bundleID: edgePWA, name: "Google Meet", pid: 20, isBrowser: true))
    }

    func testOnScreenConfirmedCallBeatsOffScreenConfirmedCall() {
        let running = [
            MeetingDetector.RunningApp(bundleID: zoom, pid: 10),
            MeetingDetector.RunningApp(bundleID: edgePWA, pid: 20),
        ]
        let windows = [
            MeetingDetector.WindowInfo(pid: 10, title: "Zoom Meeting", isOnScreen: false),
            MeetingDetector.WindowInfo(pid: 20, title: "Meet - abc-defg-hij", isOnScreen: true),
        ]
        let detected = MeetingDetector.detect(
            runningApps: running,
            windows: windows,
            canReadTitles: true,
            micInUse: true,
            frontmostPID: 99
        )
        XCTAssertEqual(detected, MeetingDetector.App(bundleID: edgePWA, name: "Google Meet", pid: 20, isBrowser: true))
    }

    func testAmbiguousIdleNativeAppsReturnNilUnlessFrontmost() {
        let running = [
            MeetingDetector.RunningApp(bundleID: teams, pid: 10),
            MeetingDetector.RunningApp(bundleID: webex, pid: 20),
        ]
        let windows = [
            MeetingDetector.WindowInfo(pid: 10, title: "Chat | Microsoft Teams", isOnScreen: true),
            MeetingDetector.WindowInfo(pid: 20, title: "Webex", isOnScreen: true),
        ]
        XCTAssertNil(MeetingDetector.detect(
            runningApps: running,
            windows: windows,
            canReadTitles: true,
            micInUse: true,
            frontmostPID: 99
        ))
        let front = MeetingDetector.detect(
            runningApps: running,
            windows: windows,
            canReadTitles: true,
            micInUse: true,
            frontmostPID: 10
        )
        XCTAssertEqual(front, MeetingDetector.App(bundleID: teams, name: "Microsoft Teams", pid: 10, isBrowser: false))
    }

    func testSingleHeuristicNativeAppIsDetectedWhenMicIsInUse() {
        let running = [MeetingDetector.RunningApp(bundleID: teams, pid: 10)]
        let windows = [MeetingDetector.WindowInfo(pid: 10, title: "Chat | Microsoft Teams", isOnScreen: true)]
        let detected = MeetingDetector.detect(
            runningApps: running,
            windows: windows,
            canReadTitles: true,
            micInUse: true,
            frontmostPID: 99
        )
        XCTAssertEqual(detected, MeetingDetector.App(bundleID: teams, name: "Microsoft Teams", pid: 10, isBrowser: false))
    }
}
