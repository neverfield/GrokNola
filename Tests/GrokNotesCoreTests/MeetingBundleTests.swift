import CryptoKit
import Foundation
import GrokNotesCore
import XCTest

final class MeetingBundleTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("groknola-bundle-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
    }

    private func sampleMeeting(id: UUID = UUID(), title: String = "Table Sync / Q4") -> Meeting {
        Meeting(
            id: id,
            title: title,
            autoTitle: false,
            startedAt: Date(timeIntervalSince1970: 1_768_471_200),
            endedAt: Date(timeIntervalSince1970: 1_768_473_000),
            appName: "In Person",
            attendees: ["Dana Kim", "Priya Natarajan"],
            userNotes: "launch timing\nbudget check",
            enhancedNotes: "# Table Sync / Q4\n\n## Summary\n- Launch set for Friday [00:12]",
            utterances: [
                Utterance(source: .mic, speakerKey: Meeting.meKey, start: 0, end: 8, text: "Hi everyone, I'm Andrew."),
                Utterance(source: .mic, speakerKey: "v1", start: 9, end: 18, text: "Hey, I'm Dana. Launch is Friday."),
            ],
            speakers: [
                Meeting.meKey: SpeakerInfo(name: "Andrew George", attribution: .manual, confidence: 1),
                "v1": SpeakerInfo(name: "Dana Kim", attribution: .inferred, confidence: 0.91, evidence: "Hey, I'm Dana"),
            ],
            mode: .named,
            chat: [ChatMessage(role: "user", content: "When is launch?"), ChatMessage(role: "assistant", content: "Friday [00:09].")],
            topics: ["Launch Timeline"],
            chapters: [Chapter(title: "Launch Timeline", start: 0, end: 18)],
            tags: ["Launch"],
            pinned: true,
            audioOffsets: ["mic": 0.5],
            captureProfile: .inPersonRoom
        )
    }

    func testBundleRoundTripWithAudioAndMetadata() throws {
        let meeting = sampleMeeting()
        let micBytes = Data((0..<4096).map { UInt8($0 & 0xFF) })
        let bundleURL = tempRoot.appendingPathComponent(MeetingBundle.suggestedFilename(for: meeting))

        try MeetingBundle.write(
            meeting: meeting,
            audioData: ["mic.wav": micBytes],
            to: bundleURL,
            exportedAt: Date(timeIntervalSince1970: 1_768_473_100)
        )

        let (manifest, audio) = try MeetingBundle.read(from: bundleURL)
        XCTAssertEqual(manifest.version, MeetingBundle.formatVersion)
        XCTAssertEqual(manifest.meeting.id, meeting.id)
        XCTAssertEqual(manifest.meeting.title, meeting.title)
        XCTAssertEqual(manifest.meeting.effectiveCaptureProfile, .inPersonRoom)
        XCTAssertEqual(manifest.meeting.utterances, meeting.utterances)
        XCTAssertEqual(manifest.meeting.speakers["v1"]?.name, "Dana Kim")
        XCTAssertEqual(manifest.meeting.enhancedNotes, meeting.enhancedNotes)
        XCTAssertEqual(manifest.meeting.tags, ["Launch"])
        XCTAssertEqual(manifest.audioFiles, [MeetingBundle.AudioEntry(name: "mic.wav", byteCount: UInt64(micBytes.count))])
        XCTAssertEqual(audio["mic.wav"], micBytes)
    }

    func testMeetingStoreExportAndImportSealsWithVault() throws {
        let sourceKey = SymmetricKey(size: .bits256)
        let destKey = SymmetricKey(size: .bits256)
        let sourceStore = MeetingStore(root: tempRoot.appendingPathComponent("ios-store", isDirectory: true))
        let destStore = MeetingStore(root: tempRoot.appendingPathComponent("mac-store", isDirectory: true))
        let exportDir = tempRoot.appendingPathComponent("airdrop", isDirectory: true)

        let meeting = sampleMeeting()
        let micBytes = Data("RIFF\u{00}\u{00}\u{00}\u{00}WAVEfake-pcm-payload".utf8)
        try sourceStore.save(meeting, key: sourceKey)
        let sourceMicURL = sourceStore.directory(for: meeting.id).appendingPathComponent("mic.wav")
        try Vault.write(micBytes, to: sourceMicURL, key: sourceKey)

        let firstExport = try sourceStore.exportBundle(meeting, to: exportDir, includeAudio: true, key: sourceKey)
        let secondExport = try sourceStore.exportBundle(meeting, to: exportDir, includeAudio: false, key: sourceKey)
        XCTAssertEqual(firstExport.pathExtension, MeetingBundle.fileExtension)
        XCTAssertNotEqual(firstExport.lastPathComponent, secondExport.lastPathComponent)

        let imported = try destStore.importBundle(from: firstExport, conflict: .replace, key: destKey)
        XCTAssertFalse(imported.replacedExisting)
        XCTAssertFalse(imported.skipped)
        XCTAssertEqual(imported.meeting.id, meeting.id)
        XCTAssertEqual(imported.importedAudioFiles, ["mic.wav"])

        let loaded = try XCTUnwrap(destStore.load(meeting.id, key: destKey))
        XCTAssertEqual(loaded.title, meeting.title)
        XCTAssertEqual(loaded.utterances, meeting.utterances)
        XCTAssertEqual(loaded.captureProfile, .inPersonRoom)

        let destMeetingDir = destStore.directory(for: meeting.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destMeetingDir.appendingPathComponent("meeting.json").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: Vault.sealedURL(destMeetingDir.appendingPathComponent("meeting.json")).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destMeetingDir.appendingPathComponent("mic.wav").path))
        XCTAssertEqual(try Vault.read(destMeetingDir.appendingPathComponent("mic.wav"), key: destKey), micBytes)
    }

    func testImportConflictPolicies() throws {
        let key = SymmetricKey(size: .bits256)
        let store = MeetingStore(root: tempRoot.appendingPathComponent("store", isDirectory: true))
        let original = sampleMeeting(title: "Original Title")
        try store.save(original, key: key)

        var updated = original
        updated.title = "Updated Title"
        let bundleURL = tempRoot.appendingPathComponent("updated.groknola")
        try MeetingBundle.write(meeting: updated, to: bundleURL)

        let skipped = try store.importBundle(from: bundleURL, conflict: .skip, key: key)
        XCTAssertTrue(skipped.skipped)
        XCTAssertEqual(store.load(original.id, key: key)?.title, "Original Title")

        let copied = try store.importBundle(from: bundleURL, conflict: .keepCopy, key: key)
        XCTAssertFalse(copied.replacedExisting)
        XCTAssertNotEqual(copied.meeting.id, original.id)
        XCTAssertEqual(store.load(copied.meeting.id, key: key)?.title, "Updated Title")
        XCTAssertEqual(store.load(original.id, key: key)?.title, "Original Title")

        let replaced = try store.importBundle(from: bundleURL, conflict: .replace, key: key)
        XCTAssertTrue(replaced.replacedExisting)
        XCTAssertEqual(replaced.meeting.id, original.id)
        XCTAssertEqual(store.load(original.id, key: key)?.title, "Updated Title")
    }

    func testReadsDirectoryPackageAndPlainMeetingJSONFallbacks() throws {
        let meeting = sampleMeeting(title: "Folder Export")
        let pkgDir = tempRoot.appendingPathComponent("folder.groknola", isDirectory: true)
        try FileManager.default.createDirectory(at: pkgDir, withIntermediateDirectories: true)
        try MeetingStore.encode(meeting).write(to: pkgDir.appendingPathComponent(MeetingStore.meetingFile))
        let audioBytes = Data([1, 2, 3, 4])
        try audioBytes.write(to: pkgDir.appendingPathComponent("mic.wav"))

        let (dirManifest, dirAudio) = try MeetingBundle.read(from: pkgDir)
        XCTAssertEqual(dirManifest.meeting.id, meeting.id)
        XCTAssertEqual(dirAudio["mic.wav"], audioBytes)

        let jsonURL = tempRoot.appendingPathComponent("meeting.json")
        try MeetingStore.encode(meeting).write(to: jsonURL)
        let (jsonManifest, jsonAudio) = try MeetingBundle.read(from: jsonURL)
        XCTAssertEqual(jsonManifest.meeting.id, meeting.id)
        XCTAssertTrue(jsonAudio.isEmpty)
    }

    func testRejectsUnsafeAudioNameInvalidMagicAndTruncatedAudio() throws {
        let meeting = sampleMeeting()
        let unsafeURL = tempRoot.appendingPathComponent("unsafe.groknola")
        XCTAssertThrowsError(
            try MeetingBundle.write(meeting: meeting, audioData: ["../secret.wav": Data([1, 2])], to: unsafeURL)
        ) { error in
            XCTAssertEqual(error as? MeetingBundle.BundleError, .unsafeAudioFileName("../secret.wav"))
        }

        let badURL = tempRoot.appendingPathComponent("corrupt.groknola")
        try Data("NOT-A-BUNDLE".utf8).write(to: badURL)
        XCTAssertThrowsError(try MeetingBundle.read(from: badURL)) { error in
            XCTAssertEqual(error as? MeetingBundle.BundleError, .invalidFormat)
        }

        let validURL = tempRoot.appendingPathComponent("valid.groknola")
        try MeetingBundle.write(meeting: meeting, audioData: ["mic.wav": Data(repeating: 0x42, count: 64)], to: validURL)
        var truncated = try Data(contentsOf: validURL)
        truncated.removeLast(10)
        let truncURL = tempRoot.appendingPathComponent("truncated.groknola")
        try truncated.write(to: truncURL)
        XCTAssertThrowsError(try MeetingBundle.read(from: truncURL)) { error in
            XCTAssertEqual(error as? MeetingBundle.BundleError, .truncatedAudio("mic.wav"))
        }
    }
}
