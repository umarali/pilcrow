import XCTest
@testable import PilcrowCore

final class LiveWordsTests: XCTestCase {
    private func live(_ words: [TranscriptWord]) -> LiveWords.Presentation {
        .showing(.live(words.map { LiveWords.Word(text: $0.text, isFinal: $0.isFinal) }))
    }

    private func landed(_ marks: [MarkID], _ words: String) -> LiveWords.Presentation {
        .showing(.landed(LiveWords.Landing(marks: marks, words: words)))
    }

    private struct Caption {
        var model = LiveWords()
        var session: Session
        var listening = true
        var pointerOver = false
        var drawing = false
        var attributionRequests: [Double] = []

        mutating func say(_ words: [TranscriptWord]) {
            session.setTranscript(words: words, languageCode: "en")
            model.transcriptDidChange()
        }

        @discardableResult
        mutating func at(_ now: Double) -> LiveWords.Presentation {
            let presentation = model.update(session: session, listening: listening, at: now, isPointerOver: pointerOver)
            guard let request = model.takeAttributionRequest(session: session, drawing: drawing, at: now) else { return presentation }
            attributionRequests.append(now)
            model.acceptAttribution(request.resolve())
            return model.update(session: session, listening: listening, at: now, isPointerOver: pointerOver)
        }
    }

    func testLiveCoalescesAndReplacesRevisedOrWithdrawnWords() {
        var caption = Caption(session: Session())
        let first = makeWord("Move", 0, 0.1)
        let draft = makeWord("checkout", 0.1, 0.2, isFinal: false)
        caption.say([first, draft])
        XCTAssertEqual(caption.at(0), live([first, draft]))

        caption.say([first, draft, makeWord("left", 0.2, 0.3, isFinal: false)])
        XCTAssertEqual(caption.at(0.05), live([first, draft]))
        let revised = makeWord("checkoff", 0.1, 0.2, isFinal: false)
        caption.say([first, revised])
        XCTAssertEqual(caption.at(0.2), live([first, revised]))

        var final = revised
        final.isFinal = true
        caption.say([first, final])
        XCTAssertEqual(caption.at(0.41), live([first, final]))

        caption.say([first])
        XCTAssertEqual(caption.at(0.62), live([first]))
        XCTAssertEqual(caption.at(2.11), live([first]))
        XCTAssertEqual(caption.at(2.13), .hidden(immediately: false))
    }

    func testLandingWaitsForFinalWordAndKeepsTimeAlreadySettled() throws {
        var caption = try captionWithOneMark()
        let first = makeWord("Move", 0, 0.2, isFinal: false)
        var last = makeWord("left.", 0.2, 0.5, isFinal: false)
        caption.say([first, last])
        XCTAssertEqual(caption.at(0), live([first, last]))
        XCTAssertEqual(caption.at(0.75), live([first, last]))
        last.isFinal = true
        caption.say([first, last])
        XCTAssertEqual(caption.at(1.01), landed([1], "Move left."))
    }

    func testRevisedWordsReturnToLiveAndSettleAsANewLanding() throws {
        var caption = try captionWithOneMark()
        let first = makeWord("Move", 0, 0.2)
        caption.say([first, makeWord("left.", 0.2, 0.5)])
        caption.at(0)
        XCTAssertEqual(caption.at(0.71), landed([1], "Move left."))

        let revised = [first, makeWord("up.", 0.2, 0.5)]
        caption.say(revised)
        XCTAssertEqual(caption.at(1), live(revised))
        XCTAssertEqual(caption.at(1.69), live(revised))
        XCTAssertEqual(caption.at(1.71), landed([1], "Move up."))
        XCTAssertEqual(caption.at(3.22), .hidden(immediately: false))
        caption.model.marksDidChange()
        XCTAssertEqual(caption.at(4), .hidden(immediately: false))
    }

    private func captionWithOneMark() throws -> Caption {
        let frame = makeFrame()
        let session = try Session(strokes: [makeStroke(1, at: 0.1, frameID: frame.id)], frames: [frame])
        return Caption(session: session)
    }

    func testEarlyFinalityDoesNotRestartTheQuietTimer() throws {
        var caption = try captionWithOneMark()
        var word = makeWord("Right.", 0, 0.5, isFinal: false)
        caption.say([word])
        XCTAssertEqual(caption.at(0), live([word]))

        word.isFinal = true
        caption.say([word])
        XCTAssertEqual(caption.at(0.6), live([word]))
        XCTAssertEqual(caption.at(0.69), live([word]))
        XCTAssertEqual(caption.at(0.7), landed([1], "Right."))
        XCTAssertEqual(caption.attributionRequests, [0.7])
    }

    func testFinalizedFirstSentenceWaitsWhileNextSentenceKeepsArriving() throws {
        let frame = makeFrame()
        let strokes = [makeStroke(1, at: 0.1, frameID: frame.id), makeStroke(2, at: 2, frameID: frame.id)]
        var caption = Caption(session: try Session(strokes: strokes, frames: [frame]))
        var words = [makeWord("move", 0, 0.25, isFinal: false), makeWord("this", 0.25, 0.5, isFinal: false)]
        let continuation = ["Check", "the", "other", "spacing", "over", "there", "too"]
        for tick in 0...203 {
            let now = 2.35 + Double(tick) / 60
            if tick == 54 {
                words[0] = makeWord("Move", 0, 0.25)
                words[1] = makeWord("this.", 0.25, 0.5)
            }
            if tick.isMultiple(of: 27), tick / 27 < continuation.count {
                words.append(makeWord(continuation[tick / 27], now, now + 0.2, isFinal: false))
                caption.say(words)
            }
            guard case .showing(.live) = caption.at(now) else {
                return XCTFail("Expected live words at \(now), got \(caption.model.presentation)")
            }
        }
        XCTAssertTrue(caption.attributionRequests.isEmpty)
        XCTAssertEqual(caption.at(5.751), landed([1], "Move this."))
        XCTAssertEqual(caption.at(7.25), landed([1], "Move this."))
        XCTAssertEqual(caption.at(7.26), .hidden(immediately: false))
    }

    func testFinalBatchShowsOnlyTheNewestOfFourLandings() throws {
        let frame = makeFrame()
        let strokes = (0..<4).map { makeStroke($0 + 1, at: 0.1 + 2 * Double($0), frameID: frame.id) }
        var caption = Caption(session: try Session(strokes: strokes, frames: [frame]))
        var words: [TranscriptWord] = []
        for (index, stroke) in strokes.enumerated() {
            words.append(makeWord("Fix item number\(index)", stroke.downTime, stroke.downTime + 0.5, isFinal: false))
            caption.say(words)
            caption.at(6.4 + 0.45 * Double(index))
        }
        words = words.map { makeWord($0.text + ".", $0.start, $0.end) }
        caption.say(words)
        caption.at(8.2)
        XCTAssertEqual(FixList.build(session: caption.session).items.map(\.words), words.map(\.text))
        XCTAssertEqual(caption.at(8.89), live(words.flatMap { word in
            word.text.split(separator: " ").map { makeWord(String($0), word.start, word.end) }
        }))
        XCTAssertEqual(caption.at(8.91), landed([4], "Fix item number3."))
        XCTAssertEqual(caption.at(10.4), landed([4], "Fix item number3."))
        for now in [10.42, 11.92, 13.42, 14.92] {
            XCTAssertEqual(caption.at(now), .hidden(immediately: false))
        }
        caption.model.marksDidChange()
        XCTAssertEqual(caption.at(15), .hidden(immediately: false))
    }

    func testFinalizationLaterInTheSamePauseDoesNotPlayASecondLanding() throws {
        let frame = makeFrame()
        let strokes = [makeStroke(1, at: 0.1, frameID: frame.id), makeStroke(2, at: 2, frameID: frame.id)]
        var caption = Caption(session: try Session(strokes: strokes, frames: [frame]))
        let first = makeWord("Left.", 0, 0.5)
        var second = makeWord("Right.", 2, 2.5, isFinal: false)
        caption.say([first, second])
        caption.at(3)
        XCTAssertEqual(caption.at(3.71), landed([1], "Left."))

        second.isFinal = true
        caption.say([first, second])
        XCTAssertEqual(caption.at(4), landed([1], "Left."))
        XCTAssertEqual(caption.at(5.22), .hidden(immediately: false))
    }

    func testSharedLandingMatchesFinishAndUndoHidesIt() throws {
        let frame = makeFrame()
        let strokes = [makeStroke(1, at: 0.1, frameID: frame.id),
                       makeStroke(2, at: 0.4, frameID: frame.id),
                       makeStroke(3, at: 0.7, frameID: frame.id)]
        var caption = Caption(session: try Session(strokes: strokes, frames: [frame]))
        let words = [makeWord("Make", 1.05, 1.3), makeWord("these", 1.3, 1.5), makeWord("match.", 1.5, 1.8)]
        caption.say(words)
        let fixes = FixList.build(session: caption.session).items
        XCTAssertEqual(fixes.map(\.words), Array(repeating: "Make these match.", count: 3))
        XCTAssertEqual(caption.at(0), live(words))
        XCTAssertEqual(caption.at(0.71), landed(fixes.map(\.mark), "Make these match."))

        caption.session.undoLatestMark(in: [frame.id], at: 2)
        caption.model.marksWereUndone(remaining: Set(caption.session.liveMarks.map(\.id)))
        XCTAssertEqual(caption.model.presentation, .hidden(immediately: true))
        XCTAssertEqual(FixList.build(session: caption.session).items.map(\.words), ["", ""])
        XCTAssertEqual(caption.at(0.8), .hidden(immediately: true))
        XCTAssertEqual(caption.at(2), .hidden(immediately: true))
    }

    func testAttributionKeepsOriginalWordIndicesAndLastWordFinality() throws {
        let frame = makeFrame()
        let words = [makeWord("Move these", 0, 0.3), makeWord("right.", 0.3, 0.5, isFinal: false)]
        let session = try Session(strokes: [makeStroke(1, at: 0.1, frameID: frame.id)], frames: [frame], words: words)
        let entry = try XCTUnwrap(FixList.attribution(session: session, sortedWords: words)[1])
        XCTAssertEqual(entry.indices, [0, 1, 2])
        XCTAssertEqual(entry.words, FixList.build(session: session).items.first?.words)
        XCTAssertEqual(entry.words, "Move these right.")
        XCTAssertFalse(entry.isFinal)
    }

    func testIdenticalWordsFromSeparatePausesLandOnTheirOwnMarks() throws {
        let frame = makeFrame()
        let strokes = [makeStroke(1, at: 0, frameID: frame.id), makeStroke(2, at: 3, frameID: frame.id)]
        let words = [makeWord("Move.", 0, 0.5), makeWord("Move.", 3, 3.5)]
        var caption = Caption(session: try Session(strokes: strokes, frames: [frame]))
        caption.say([words[0]])
        XCTAssertEqual(caption.at(0), live([words[0]]))
        XCTAssertEqual(caption.at(0.71), landed([1], "Move."))
        caption.say(words)
        XCTAssertEqual(caption.at(3), live(words))
        XCTAssertEqual(caption.at(3.71), landed([2], "Move."))
        XCTAssertEqual(caption.at(5.22), .hidden(immediately: false))
    }

    func testPenDownAndPenUpKeepLiveWordsAndDeferAttributionDuringDrawing() throws {
        let frame = makeFrame()
        var caption = Caption(session: try Session(frames: [frame]))
        let words = [makeWord("Adjust.", 0, 0.5)]
        caption.say(words)
        XCTAssertEqual(caption.at(0), live(words))
        let mark = try caption.session.beginStroke(at: 0.2, frame: frame.id, firstPoint: makePoint())
        caption.drawing = true
        caption.model.penDown()
        XCTAssertEqual(caption.at(0.26), live(words))
        XCTAssertEqual(caption.at(0.97), live(words))
        XCTAssertTrue(caption.attributionRequests.isEmpty)
        caption.session.endStroke(id: mark, at: 1)
        caption.drawing = false
        caption.model.marksDidChange()
        XCTAssertEqual(caption.at(1), live(words))
        XCTAssertEqual(caption.at(1.71), landed([mark], "Adjust."))
    }

    func testPenDownHidesALandedCaption() throws {
        var caption = try captionWithOneMark()
        caption.say([makeWord("Adjust.", 0, 0.5)])
        caption.at(0)
        XCTAssertEqual(caption.at(0.71), landed([1], "Adjust."))

        caption.model.penDown()
        XCTAssertEqual(caption.model.presentation, .hidden(immediately: true))
    }

    func testWithdrawalHidesTheLandingWhenItsAssignmentDisappears() throws {
        var caption = try captionWithOneMark()
        caption.say([makeWord("Adjust.", 0, 0.5)])
        caption.at(0)
        XCTAssertEqual(caption.at(0.71), landed([1], "Adjust."))

        caption.say([])
        XCTAssertEqual(caption.at(1), .hidden(immediately: true))
    }

    func testAResultFromBeforeNewSpeechDoesNotClearThePendingAttribution() throws {
        var caption = try captionWithOneMark()
        caption.say([makeWord("Adjust.", 0, 0.5)])
        caption.at(0)
        let request = try XCTUnwrap(caption.model.takeAttributionRequest(session: caption.session, drawing: false, at: 0.71))

        let revised = makeWord("Move.", 0, 0.5)
        caption.say([revised])
        caption.model.acceptAttribution(request.resolve())
        XCTAssertEqual(caption.at(0.75), live([revised]))
        XCTAssertEqual(caption.at(1.46), landed([1], "Move."))
    }

    func testLiveLineSplitsMultiwordTokensAndKeepsTheNewestFortyWords() {
        var caption = Caption(session: Session())
        let tokens = (1...42).map { "word\($0)" }
        caption.say([makeWord(tokens.joined(separator: " "), 0, 1, isFinal: false)])
        XCTAssertEqual(caption.at(0), live(tokens.suffix(40).map { makeWord($0, 0, 1, isFinal: false) }))
    }

    func testPointerSuppressionNeedsNewSpeechWhilePointerIsOutside() {
        var caption = Caption(session: Session())
        let first = makeWord("Move", 0, 0.1)
        caption.say([first])
        XCTAssertEqual(caption.at(0), live([first]))
        caption.pointerOver = true
        XCTAssertEqual(caption.at(0.1), .hidden(immediately: true))
        let draft = makeWord("left", 0.1, 0.2, isFinal: false)
        caption.say([first, draft])
        XCTAssertEqual(caption.at(0.2), .hidden(immediately: true))

        caption.pointerOver = false
        XCTAssertEqual(caption.at(0.3), .hidden(immediately: true))
        var final = draft
        final.isFinal = true
        caption.say([first, final])
        XCTAssertEqual(caption.at(0.4), .hidden(immediately: true))

        let fresh = makeWord("now", 0.2, 0.3)
        caption.say([first, final, fresh])
        XCTAssertEqual(caption.at(0.5), live([first, final, fresh]))
    }

    func testCaptionSlotBlocksNewContentAndVoiceOffClearsTheCaption() {
        var caption = Caption(session: Session())
        caption.pointerOver = true
        let first = makeWord("Move", 0, 0.1)
        caption.say([first])
        XCTAssertEqual(caption.at(0), .hidden(immediately: true))
        caption.pointerOver = false
        XCTAssertEqual(caption.at(0.1), .hidden(immediately: true))
        let second = makeWord("left", 0.1, 0.2)
        caption.say([first, second])
        XCTAssertEqual(caption.at(0.2), live([first, second]))
        caption.listening = false
        XCTAssertEqual(caption.at(0.3), .hidden(immediately: true))
        caption.listening = true
        XCTAssertEqual(caption.at(0.4), .hidden(immediately: true))
    }
}
