import ScreenCaptureKit
import XCTest
@testable import GrokNotes

final class SystemAudioScopeTests: XCTestCase {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

    func testIncludesTheMeetingAppAndItsHelpersOnly() {
        let chrome = MeetingDetector.App(bundleID: "com.google.Chrome", name: "Google Meet", pid: 42, isBrowser: true)
        XCTAssertTrue(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.google.Chrome", pid: 42, app: chrome))
        XCTAssertTrue(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.google.Chrome.helper", pid: 77, app: chrome))
        XCTAssertFalse(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.google.Chromecast", pid: 79, app: chrome))
        XCTAssertFalse(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.spotify.client", pid: 80, app: chrome))
    }

    func testPWAMatchesParentBrowserAndHelpersButNotOtherPWAs() {
        let edgePWA = MeetingDetector.App(
            bundleID: "com.microsoft.edgemac.app.kjgfgldnnfoeklkmfkjfagphfepbbdan",
            name: "Google Meet",
            pid: 100,
            isBrowser: true
        )
        XCTAssertTrue(SystemAudioCapture.belongsToMeetingApp(bundleID: edgePWA.bundleID, pid: 100, app: edgePWA))
        XCTAssertTrue(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.microsoft.edgemac", pid: 101, app: edgePWA))
        XCTAssertTrue(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.microsoft.edgemac.helper", pid: 102, app: edgePWA))
        XCTAssertTrue(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.microsoft.edgemac.helper.renderer", pid: 103, app: edgePWA))
        XCTAssertFalse(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.microsoft.edgemac.app.other", pid: 104, app: edgePWA))
        XCTAssertFalse(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.microsoft.teams2", pid: 105, app: edgePWA))

        let chromePWA = MeetingDetector.App(bundleID: "com.google.Chrome.app.meet123", name: "Google Meet", pid: 200, isBrowser: true)
        XCTAssertTrue(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.google.Chrome", pid: 201, app: chromePWA))
        XCTAssertTrue(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.google.Chrome.helper", pid: 202, app: chromePWA))
        XCTAssertFalse(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.google.Chrome.app.other", pid: 203, app: chromePWA))

        let bravePWA = MeetingDetector.App(bundleID: "com.brave.Browser.app.meet123", name: "Google Meet", pid: 300, isBrowser: true)
        XCTAssertTrue(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.brave.Browser", pid: 301, app: bravePWA))
        XCTAssertTrue(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.brave.Browser.helper", pid: 302, app: bravePWA))
    }

    func testSafariFaceTimeAndZoomIncludeAudioHelperProcesses() {
        let safari = MeetingDetector.App(bundleID: "com.apple.Safari", name: "Google Meet", pid: 10, isBrowser: true)
        XCTAssertTrue(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.apple.WebKit.GPU", pid: 11, app: safari))
        XCTAssertTrue(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.apple.WebKit.WebContent", pid: 12, app: safari))
        XCTAssertFalse(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.apple.Music", pid: 13, app: safari))

        let facetime = MeetingDetector.App(bundleID: "com.apple.FaceTime", name: "FaceTime", pid: 20, isBrowser: false)
        XCTAssertTrue(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.apple.avconferenced", pid: 21, app: facetime))
        XCTAssertFalse(SystemAudioCapture.belongsToMeetingApp(bundleID: "com.apple.Music", pid: 22, app: facetime))

        let zoom = MeetingDetector.App(bundleID: "us.zoom.xos", name: "Zoom", pid: 30, isBrowser: false)
        XCTAssertTrue(SystemAudioCapture.belongsToMeetingApp(bundleID: "us.zoom.CptHost", pid: 31, app: zoom))
        XCTAssertTrue(SystemAudioCapture.belongsToMeetingApp(bundleID: "us.zoom.airhost", pid: 32, app: zoom))
        XCTAssertFalse(SystemAudioCapture.belongsToMeetingApp(bundleID: "us.zoombie.other", pid: 33, app: zoom))
    }

    func testWatchdogTriggersOnceAfterSilentBuffers() {
        var watchdog = SystemAudioFallbackWatchdog(timeout: 5, signalRMS: 40)
        watchdog.arm(at: t0)

        XCTAssertFalse(watchdog.record(rms: 0, at: t0.addingTimeInterval(1)))
        XCTAssertFalse(watchdog.record(rms: 10, at: t0.addingTimeInterval(4.9)))
        XCTAssertTrue(watchdog.record(rms: 0, at: t0.addingTimeInterval(5.0)))
        XCTAssertEqual(watchdog.bufferCount, 3)
        XCTAssertTrue(watchdog.didFallback)
        XCTAssertFalse(watchdog.record(rms: 0, at: t0.addingTimeInterval(6.0)))
        XCTAssertFalse(watchdog.shouldFallback(at: t0.addingTimeInterval(10.0)))
    }

    func testWatchdogTriggersOnceWithZeroBuffers() {
        var watchdog = SystemAudioFallbackWatchdog(timeout: 5, signalRMS: 40)
        watchdog.arm(at: t0)

        XCTAssertFalse(watchdog.shouldFallback(at: t0.addingTimeInterval(4.9)))
        XCTAssertTrue(watchdog.shouldFallback(at: t0.addingTimeInterval(5.0)))
        XCTAssertEqual(watchdog.bufferCount, 0)
        XCTAssertFalse(watchdog.shouldFallback(at: t0.addingTimeInterval(6.0)))
    }

    func testWatchdogDoesNotTriggerAfterNonSilentAudioOrDisarm() {
        var active = SystemAudioFallbackWatchdog(timeout: 5, signalRMS: 40)
        active.arm(at: t0)
        XCTAssertFalse(active.record(rms: 250, at: t0.addingTimeInterval(1.0)))
        XCTAssertTrue(active.sawAudio)
        XCTAssertFalse(active.shouldFallback(at: t0.addingTimeInterval(10.0)))

        var disarmed = SystemAudioFallbackWatchdog(timeout: 5, signalRMS: 40)
        disarmed.arm(at: t0)
        disarmed.disarm()
        XCTAssertFalse(disarmed.shouldFallback(at: t0.addingTimeInterval(10.0)))
    }

    func testPermissionDeniedBannerGuidesUserToReAddAndRelaunch() {
        let denied = NSError(
            domain: SCStreamErrorDomain,
            code: SCStreamError.Code.userDeclined.rawValue,
            userInfo: [NSLocalizedDescriptionKey: "The user declined TCCs"]
        )
        XCTAssertTrue(SystemAudioCapture.isPermissionDenied(denied))
        let deniedMessage = SystemAudioCapture.startFailureBannerMessage(for: denied)
        XCTAssertTrue(deniedMessage.contains("remove GrokNola"))
        XCTAssertTrue(deniedMessage.contains("relaunch"))

        let other = XAIError(message: "No display is available for audio capture.")
        XCTAssertFalse(SystemAudioCapture.isPermissionDenied(other))
        XCTAssertFalse(SystemAudioCapture.startFailureBannerMessage(for: other).contains("remove GrokNola"))
    }

    @MainActor
    func testStreamStatusResetDoesNotClearCaptureError() {
        let levels = InputLevels()
        levels.setActive(mic: true, system: true)
        levels.setCaptureError("System audio stopped: stream failed", source: .system)
        levels.setStreamStatus(nil, source: .system)

        XCTAssertEqual(levels.system.captureError, "System audio stopped: stream failed")
        XCTAssertFalse(levels.system.active)
    }
}
