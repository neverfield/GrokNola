import Foundation
import GrokNotesCore
import XCTest

final class CaptureProfileTests: XCTestCase {
    func testMeetingWithoutCaptureProfileDefaultsToDesktopCall() throws {
        let legacyJSON = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "title": "Legacy Call",
          "autoTitle": false,
          "startedAt": "2026-01-15T10:00:00Z",
          "attendees": [],
          "userNotes": "",
          "utterances": [],
          "speakers": {},
          "mode": "meThem",
          "chat": []
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(Meeting.self, from: Data(legacyJSON.utf8))
        XCTAssertNil(decoded.captureProfile)
        XCTAssertEqual(decoded.effectiveCaptureProfile, .desktopCall)
    }

    func testInPersonRoomCaptureProfileRoundTrips() throws {
        let meeting = Meeting(
            title: "Coffee Chat",
            autoTitle: false,
            startedAt: Date(timeIntervalSince1970: 1_768_471_200),
            captureProfile: .inPersonRoom
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let data = try encoder.encode(meeting)
        let decoded = try decoder.decode(Meeting.self, from: data)
        XCTAssertEqual(decoded.captureProfile, .inPersonRoom)
        XCTAssertEqual(decoded.effectiveCaptureProfile, .inPersonRoom)
    }
}

final class RoomMicSelfIntroductionTests: XCTestCase {
    private let people = ["Dana Kim", "Priya Natarajan", "Andrew George"]

    func testDesktopCallRejectsUserNameByDefault() {
        let intro = LiveSpeakerIdentifier.selfIntroduction(
            in: "Hey everyone, this is Andrew.",
            candidates: people,
            myName: "Andrew George"
        )
        XCTAssertNil(intro)
    }

    func testRoomModeAcceptsGreetingScopedUserIntroduction() {
        let intro = LiveSpeakerIdentifier.selfIntroduction(
            in: "Hey everyone, this is Andrew.",
            candidates: people,
            myName: "Andrew George",
            allowUserName: true
        )
        XCTAssertEqual(intro?.name, "Andrew George")
        XCTAssertEqual(intro?.listed, true)

        let imIntro = LiveSpeakerIdentifier.selfIntroduction(
            in: "Hi, I'm Andrew George from the product team.",
            candidates: people,
            myName: "Andrew George",
            allowUserName: true
        )
        XCTAssertEqual(imIntro?.name, "Andrew George")
        XCTAssertEqual(imIntro?.listed, true)
    }

    func testRoomModeStillRejectsNonIntroductions() {
        for text in ["I'm good, thanks", "this is Andrew's laptop", "Andrew went to lunch"] {
            XCTAssertNil(
                LiveSpeakerIdentifier.selfIntroduction(
                    in: text,
                    candidates: people,
                    myName: "Andrew George",
                    allowUserName: true
                ),
                text
            )
        }
    }
}

@MainActor
final class RoomMicLiveSpeakerIdentifierTests: XCTestCase {
    private func makeIdentifier(
        attendees: [String],
        profile: CaptureProfile
    ) -> (LiveSpeakerIdentifier, () -> [String: SpeakerInfo]) {
        let id = LiveSpeakerIdentifier(
            config: .init(
                myName: "Andrew George",
                attendees: attendees,
                knownPeople: [],
                appName: nil,
                useVision: false,
                captureProfile: profile
            ),
            meeting: { nil }
        )
        var latest: [String: SpeakerInfo] = [:]
        id.onChange = { latest = $0 }
        return (id, { latest })
    }

    func testInPersonRoomDoesNotApplyOneOnOneSoleParticipantPrior() {
        let (id, names) = makeIdentifier(attendees: ["Dana Kim"], profile: .inPersonRoom)
        id.heard(Utterance(source: .mic, speakerKey: "s0-0", start: 1, end: 5, text: "Hello, glad we could meet in person."))
        XCTAssertNil(names()["s0-0"], "in a room recording, the first voice may be the user rather than the invitee")
    }

    func testInPersonRoomCanIdentifyUserBySelfIntroduction() {
        let (id, names) = makeIdentifier(attendees: ["Dana Kim"], profile: .inPersonRoom)
        id.heard(Utterance(source: .mic, speakerKey: "s0-0", start: 1, end: 5, text: "Hi, I'm Andrew George."))
        XCTAssertEqual(names()["s0-0"]?.name, "Andrew George")
        XCTAssertEqual(names()["s0-0"]?.isProvisional, true)

        id.heard(Utterance(source: .mic, speakerKey: "s0-0", start: 10, end: 13, text: "Andrew here again."))
        XCTAssertEqual(names()["s0-0"]?.name, "Andrew George")
        XCTAssertEqual(names()["s0-0"]?.isProvisional, false)
    }
}

final class RoomMicSpeakerResolverTests: XCTestCase {
    private func makeMeeting(
        utterances: [Utterance],
        speakers: [String: SpeakerInfo] = [:],
        profile: CaptureProfile = .inPersonRoom
    ) -> Meeting {
        var m = Meeting(title: "Room Sync", autoTitle: false, startedAt: Date(), captureProfile: profile)
        for u in utterances { m.insert(u) }
        m.speakers = speakers
        return m
    }

    func testCarryNamesIncludeMeRemapsUserVoiceOnRoomRecording() {
        let live = makeMeeting(
            utterances: [
                Utterance(source: .mic, speakerKey: Meeting.meKey, start: 0, end: 10, text: "Let's kick off."),
                Utterance(source: .mic, speakerKey: "s0-1", start: 10, end: 20, text: "Sounds good."),
            ],
            speakers: [
                Meeting.meKey: SpeakerInfo(name: nil, attribution: .me),
                "s0-1": SpeakerInfo(name: "Dana Kim", attribution: .manual, confidence: 1),
            ]
        )

        var batchDefault = makeMeeting(utterances: [
            Utterance(source: .mic, speakerKey: "r0", start: 0.2, end: 9.8, text: "Let's kick off."),
            Utterance(source: .mic, speakerKey: "r1", start: 10.2, end: 19.8, text: "Sounds good."),
        ])
        SpeakerResolver.carryNames(from: live, into: &batchDefault)
        XCTAssertEqual(batchDefault.utterances.first?.speakerKey, "r0", "includeMe defaults to false for desktop compatibility")
        XCTAssertEqual(batchDefault.speakers["r1"]?.name, "Dana Kim")

        var batchRoom = makeMeeting(utterances: [
            Utterance(source: .mic, speakerKey: "r0", start: 0.2, end: 9.8, text: "Let's kick off."),
            Utterance(source: .mic, speakerKey: "r1", start: 10.2, end: 19.8, text: "Sounds good."),
        ])
        SpeakerResolver.carryNames(from: live, into: &batchRoom, includeMe: true)
        XCTAssertEqual(batchRoom.utterances.first?.speakerKey, Meeting.meKey)
        XCTAssertNil(batchRoom.speakers["r0"])
        XCTAssertEqual(batchRoom.speakers[Meeting.meKey]?.attribution, .me)
        XCTAssertEqual(batchRoom.speakers["r1"]?.name, "Dana Kim")
    }

    func testInferNamesPromptsDifferForRoomRecording() {
        let roomMeeting = makeMeeting(
            utterances: [
                Utterance(source: .mic, speakerKey: "r0", start: 0, end: 5, text: "Hi, I'm Andrew."),
                Utterance(source: .mic, speakerKey: "r1", start: 5, end: 10, text: "And I'm Dana."),
            ],
            profile: .inPersonRoom
        )
        let roomPrompts = SpeakerResolver.buildInferNamesPrompts(
            for: roomMeeting,
            candidates: ["Dana Kim"],
            myName: "Andrew George"
        )
        XCTAssertTrue(roomPrompts.system.contains("single room microphone"))
        XCTAssertTrue(roomPrompts.user.contains("Andrew George"))
        XCTAssertTrue(roomPrompts.user.contains("Dana Kim"))

        let desktopMeeting = makeMeeting(
            utterances: [
                Utterance(source: .system, speakerKey: "r0", start: 0, end: 5, text: "Hi, I'm Dana."),
            ],
            profile: .desktopCall
        )
        let desktopPrompts = SpeakerResolver.buildInferNamesPrompts(
            for: desktopMeeting,
            candidates: ["Dana Kim"],
            myName: "Andrew George"
        )
        XCTAssertTrue(desktopPrompts.system.contains("Never give the user's own name to another label."))
    }

    func testApplyInferredReplyMapsUserToMeInRoomModeOnly() {
        let reply = """
        {"mappings":[
          {"speaker":"r0","name":"Andrew George","confidence":0.92,"evidence":"Hi, I'm Andrew"},
          {"speaker":"r1","name":"Dana","confidence":0.88,"evidence":"And I'm Dana"}
        ]}
        """

        var roomMeeting = makeMeeting(
            utterances: [
                Utterance(source: .mic, speakerKey: "r0", start: 0, end: 5, text: "Hi, I'm Andrew."),
                Utterance(source: .mic, speakerKey: "r1", start: 5, end: 10, text: "And I'm Dana."),
            ],
            profile: .inPersonRoom
        )
        SpeakerResolver.applyInferredReply(
            reply,
            to: &roomMeeting,
            unresolved: ["r0", "r1"],
            candidates: ["Dana Kim"],
            myName: "Andrew George"
        )
        XCTAssertEqual(roomMeeting.utterances[0].speakerKey, Meeting.meKey)
        XCTAssertNil(roomMeeting.speakers["r0"])
        XCTAssertEqual(roomMeeting.speakers[Meeting.meKey]?.name, "Andrew George")
        XCTAssertEqual(roomMeeting.speakers[Meeting.meKey]?.attribution, .inferred)
        XCTAssertEqual(roomMeeting.speakers["r1"]?.name, "Dana Kim")

        var desktopMeeting = makeMeeting(
            utterances: [
                Utterance(source: .system, speakerKey: "r0", start: 0, end: 5, text: "Hi, I'm Andrew."),
                Utterance(source: .system, speakerKey: "r1", start: 5, end: 10, text: "And I'm Dana."),
            ],
            profile: .desktopCall
        )
        SpeakerResolver.applyInferredReply(
            reply,
            to: &desktopMeeting,
            unresolved: ["r0", "r1"],
            candidates: ["Dana Kim"],
            myName: "Andrew George"
        )
        XCTAssertEqual(desktopMeeting.utterances[0].speakerKey, "r0", "desktop mode must never map remote speech to me")
        XCTAssertNil(desktopMeeting.speakers["r0"])
        XCTAssertEqual(desktopMeeting.speakers["r1"]?.name, "Dana Kim")
    }

    func testPublicCoreUtilitiesAccessibleWithoutTestableImport() {
        XCTAssertEqual(MeetingStore.sanitizePathComponent("Q3 / Planning"), "Q3 - Planning")
        XCTAssertEqual(MeetingAppIcon.symbol(for: "Zoom"), "video.fill")
        XCTAssertFalse(GrokFormat.meetingSubtitle(date: Date(), appName: "Zoom").isEmpty)
        let activity = SpeechActivity()
        XCTAssertFalse(activity.isRecent(100))
    }
}
