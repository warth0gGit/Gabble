import XCTest
@testable import Warble

/// "New call started": finding where one call really ended and the next began.
final class CallSwitchTests: XCTestCase {
    private func line(_ offset: TimeInterval, _ text: String, _ speaker: String = "Others") -> CallTranscript.Segment {
        CallTranscript.Segment(offset: offset, speaker: speaker, text: text)
    }

    private func talk(_ from: Int, _ to: Int, every step: Int = 6, _ text: String) -> [CallTranscript.Segment] {
        stride(from: from, to: to, by: step).map { line(TimeInterval($0), text) }
    }

    func testGoodbyesThenHellosAndNewVoicesAreTheSwitch() {
        // The last call ends with goodbyes at 10:00; you join the next and press a minute later.
        let lines = talk(420, 595, "so the numbers look fine for the quarter I think")
            + [line(598, "Great, thanks everyone, bye", "Me"), line(614, "Hi Jonny, can you hear me?")]
            + talk(620, 660, "let's go through the plan for next week")
        let voices = [VoiceSegment(speakerID: "S1", start: 420, end: 590), VoiceSegment(speakerID: "S2", start: 612, end: 660)]
        let cut = CallSwitch.find(pressedAt: 660, lines: lines, voices: voices, mic: [])
        XCTAssertNotNil(cut)
        // Just before the new call's first words, after the goodbyes.
        XCTAssertGreaterThan(cut?.at ?? 0, 598)
        XCTAssertLessThan(cut?.at ?? 0, 612)
        XCTAssertTrue(cut?.reason.contains("goodbyes") ?? false)
    }

    func testNoCluesCutsAtThePress() {
        let lines = stride(from: 480, to: 660, by: 5).map { line(TimeInterval($0), "and then we continue the discussion") }
        XCTAssertNil(CallSwitch.find(pressedAt: 660, lines: lines,
                                     voices: [VoiceSegment(speakerID: "S1", start: 480, end: 660)], mic: []))
    }

    func testOneHelloMidCallIsNotEnough() {
        let lines = stride(from: 480, to: 600, by: 5).map { line(TimeInterval($0), "talking about stuff") }
            + [line(610, "hey, quick question")]
            + stride(from: 615, to: 660, by: 5).map { line(TimeInterval($0), "talking about stuff") }
        XCTAssertNil(CallSwitch.find(pressedAt: 660, lines: lines,
                                     voices: [VoiceSegment(speakerID: "S1", start: 480, end: 660)], mic: []))
    }

    func testTheCallAppLettingGoOfTheMicrophoneIsEnough() {
        let lines = stride(from: 480, to: 598, by: 5).map { line(TimeInterval($0), "and then we continue the discussion") }
            + stride(from: 605, to: 660, by: 5).map { line(TimeInterval($0), "more talk") }
        let cut = CallSwitch.find(pressedAt: 660, lines: lines, voices: [],
                                  mic: [CallSwitch.MicMoment(at: 601, strength: CallSwitch.MicMoment.letGo)])
        XCTAssertNotNil(cut)
        XCTAssertGreaterThan(cut?.at ?? 0, 596)
        XCTAssertLessThan(cut?.at ?? 0, 605)
    }

    func testSomeoneLeavingMidCallIsNotTheSwitch() {
        // Ann says bye and leaves; Bob, heard before, carries on; the real switch comes later.
        let lines = stride(from: 480, to: 540, by: 5).map { line(TimeInterval($0), "talking about stuff") }
            + [line(542, "I have to drop, bye")]
            + stride(from: 552, to: 600, by: 5).map { line(TimeInterval($0), "talking about stuff") }
            + [line(606, "Hello everyone")]
            + stride(from: 611, to: 650, by: 5).map { line(TimeInterval($0), "new agenda") }
        let voices = [VoiceSegment(speakerID: "S1", start: 480, end: 510), VoiceSegment(speakerID: "S2", start: 511, end: 530),
                      VoiceSegment(speakerID: "S1", start: 531, end: 541), VoiceSegment(speakerID: "S2", start: 551, end: 600),
                      VoiceSegment(speakerID: "S4", start: 604, end: 650)]
        let cut = CallSwitch.find(pressedAt: 650, lines: lines, voices: voices, mic: [])
        XCTAssertGreaterThan(cut?.at ?? 0, 600)
        XCTAssertLessThan(cut?.at ?? 0, 606)
    }

    func testPhrasesMatchWholeWordsOnly() {
        XCTAssertTrue(CallSwitch.says("Thanks everyone, bye!", CallSwitch.goodbyes))
        XCTAssertTrue(CallSwitch.says("How\u{2019}s it going?", CallSwitch.hellos))
        XCTAssertFalse(CallSwitch.says("That's quite high", CallSwitch.hellos))
        XCTAssertFalse(CallSwitch.says("byelaws", CallSwitch.goodbyes))
    }

    func testCarriedVoicesJoinTheNewCallsVoices() {
        let carry = CallSwitch.CarriedStart(
            startsAt: Date(), lines: [], recordings: [],
            voices: [VoiceSegment(speakerID: "before-S2", start: 0, end: 5),
                     VoiceSegment(speakerID: "before-S3", start: 5, end: 9),
                     VoiceSegment(speakerID: "before-S4", start: 9, end: 12),
                     VoiceSegment(speakerID: "before-S5", start: 12, end: 14)],
            names: ["before-S2": "Tarun", "before-S4": "Ann"],
            prints: ["before-S3": [1, 0, 0], "before-S5": [0, 0, 1]], reason: "")
        let adopted = CallSwitch.adopt(carry, printsNow: ["S1": [0, 1, 0], "S7": [1, 0.05, 0]], namesNow: ["S1": "Tarun"])
        let byStart = Dictionary(uniqueKeysWithValues: adopted.voices.map { ($0.start, $0.speakerID) })
        XCTAssertEqual(byStart[0], "S1")          // same name as a voice on the new call
        XCTAssertEqual(byStart[5], "S7")          // sounds like one
        XCTAssertEqual(byStart[9], "before-S4")   // named, matches nobody: keeps the name
        XCTAssertNil(byStart[12])                 // unnamed, matches nobody: left out
        XCTAssertEqual(adopted.names["before-S4"], "Ann")
    }

    func testCarriedVoicesFollowTheRecordingsVoices() {
        let earlier = [VoiceSegment(speakerID: "S1", start: 0, end: 20), VoiceSegment(speakerID: "before-S4", start: 20, end: 30)]
        let live = [VoiceSegment(speakerID: "S1", start: 40, end: 60)]
        let review = [VoiceSegment(speakerID: "review-0", start: 38, end: 61)]
        let joined = CallSwitch.joinEarlier(earlier, live: live, review: review)
        XCTAssertEqual(joined.map(\.speakerID), ["review-0", "before-S4"])
    }

    func testLinesAndVoicesMoveOntoTheNewCallsClock() {
        let moved = CallSwitch.shifted(CallTranscript.Segment(offset: 10, speaker: "Me", text: "hi", spoken: 8...9), by: -5)
        XCTAssertEqual(moved.offset, 5)
        XCTAssertEqual(moved.spoken, 3...4)
        let voices = CallSwitch.voices([VoiceSegment(speakerID: "S1", start: 95, end: 110)], from: 100, to: 120)
        XCTAssertEqual(voices.first?.start, 0)
        XCTAssertEqual(voices.first?.end, 10)
    }

    func testSplitterCanBeCutAndShifted() {
        var splitter = VoiceSplitter()
        splitter.add([VoiceSegment(speakerID: "S1", start: 0, end: 3, embedding: [1, 0]),
                      VoiceSegment(speakerID: "S1", start: 3, end: 6, embedding: [1, 0])])
        splitter.cut(at: 4)
        XCTAssertEqual(splitter.segments.map(\.end), [3, 4])
        splitter.shift(by: 10)
        XCTAssertEqual(splitter.segments.map(\.start), [10, 13])
        splitter.insertEarlier([VoiceSegment(speakerID: "before-S2", start: 0, end: 5)])
        XCTAssertEqual(splitter.segments.first?.speakerID, "before-S2")
    }

    // MARK: - Noticing a new call by itself (build 51)

    func testANewCallIsNoticedOnceOnlyNewVoicesCarryOn() {
        // Goodbyes at 10:00, then a minute and a half of new people only.
        let lines = talk(420, 595, "so the numbers look fine for the quarter I think")
            + [line(598, "Great, thanks everyone, bye", "Me"), line(614, "Hi Jonny, can you hear me?")]
            + talk(620, 700, "let's go through the plan for next week")
        let voices = [VoiceSegment(speakerID: "S1", start: 420, end: 590),
                      VoiceSegment(speakerID: "S2", start: 612, end: 660),
                      VoiceSegment(speakerID: "S3", start: 661, end: 700)]
        let cut = CallSwitch.newCall(lines: lines, voices: voices, mic: [])
        XCTAssertNotNil(cut)
        XCTAssertGreaterThan(cut?.at ?? 0, 598)
        XCTAssertLessThan(cut?.at ?? 0, 612)
    }

    func testNotYetAMinuteAfterTheSwitchIsTooSoon() {
        let lines = talk(420, 595, "so the numbers look fine for the quarter I think")
            + [line(598, "Great, thanks everyone, bye", "Me"), line(614, "Hi Jonny, can you hear me?")]
            + talk(620, 640, "let's go through the plan")
        let voices = [VoiceSegment(speakerID: "S1", start: 420, end: 590), VoiceSegment(speakerID: "S2", start: 612, end: 640)]
        XCTAssertNil(CallSwitch.newCall(lines: lines, voices: voices, mic: []))
    }

    func testAnOldVoiceComingBackMeansSameCall() {
        // Someone says bye and a new person joins, but the first person keeps talking.
        let lines = talk(420, 595, "so the numbers look fine")
            + [line(598, "ok bye Sam", "Me"), line(614, "Hi everyone")]
            + talk(620, 700, "carrying on with the plan")
        let voices = [VoiceSegment(speakerID: "S1", start: 420, end: 590),
                      VoiceSegment(speakerID: "S2", start: 612, end: 640),
                      VoiceSegment(speakerID: "S1", start: 641, end: 700)]
        XCTAssertNil(CallSwitch.newCall(lines: lines, voices: voices, mic: []))
    }

    func testAlreadySplitPlacesAreNotOfferedAgain() {
        let lines = talk(420, 595, "so the numbers look fine for the quarter I think")
            + [line(598, "Great, thanks everyone, bye", "Me"), line(614, "Hi Jonny, can you hear me?")]
            + talk(620, 700, "let's go through the plan for next week")
        let voices = [VoiceSegment(speakerID: "S1", start: 420, end: 590), VoiceSegment(speakerID: "S2", start: 612, end: 700)]
        XCTAssertNil(CallSwitch.newCall(lines: lines, voices: voices, mic: [], notBefore: 640))
    }

    // MARK: - Joining the next call while the last one saves

    func testACallJoinedWhileTheLastOneSavesCarriesOn() {
        let ended = CallController.CallEnding(at: Date().addingTimeInterval(-600), byYou: false)
        XCTAssertFalse(CallController.carriesOn(after: ended, now: Date()))
        XCTAssertTrue(CallController.carriesOn(after: ended, now: Date(), stillSaving: true))
        // You pressed Stop: the next call is asked about as usual, saving or not.
        let stopped = CallController.CallEnding(at: Date(), byYou: true)
        XCTAssertFalse(CallController.carriesOn(after: stopped, now: Date(), stillSaving: true))
    }
}
