import PilcrowCore
import XCTest
@testable import PilcrowApp

final class VoiceTimingTests: XCTestCase {
    private let timing = VoiceTiming(sessionStart: 0, audioStart: 0)

    func testLeadingApostropheDoesNotOpenAQuote() {
        XCTAssertEqual(texts([.init(text: "'tis the ' best ' time", range: nil)]),
                       ["'tis", "the", "'best'", "time"])
        XCTAssertEqual(texts([.init(text: "'90s were ' loud ' then", range: 0...1)]),
                       ["'90s", "were", "'loud'", "then"])

        let words = timing.words(in: [
            .init(text: "'90s", range: 0...0.4), .init(text: " were ", range: 0.4...0.6),
            .init(text: "'", range: 0.6...0.65), .init(text: " loud ", range: 0.65...0.9),
            .init(text: "'", range: 0.9...1),
        ], resultRange: 0...1, isFinal: true)
        XCTAssertEqual(words.map(\.text), ["'90s", "were", "'loud'"])
        XCTAssertEqual(words.map(\.start), [0, 0.4, 0.6])
        XCTAssertEqual(words.map(\.end), [0.4, 0.6, 1])
    }

    /// Word splitting and fix-line cleanup read the same quotes: attached or spaced quotes
    /// around a filler keep it, and an unpaired elision still opens no quote.
    func testQuotedWordsSurviveFromSplittingThroughCleanup() throws {
        let frame = Frame(id: Frame.ID(), capturedAt: 0, displayID: 1, boundsInPoints: Size(width: 100, height: 100),
                          pixelSize: Size(width: 100, height: 100))
        let mark = Stroke(id: 1, frameID: frame.id, downTime: 0.2, upTime: 0.3,
                          points: [NormalizedPoint(x: 0.5, y: 0.5)], badgeAnchor: NormalizedPoint(x: 0.5, y: 0.5))
        for (text, words, cleaned) in [
            ("type 'um' here", ["type", "'um'", "here"], "type 'um' here"),
            ("type ' um ' here uh now", ["type", "'um'", "here", "uh", "now"], "type 'um' here now"),
            ("type 'um wait' then uh go", ["type", "'um", "wait'", "then", "uh", "go"], "type 'um wait' then go"),
            ("'tis the ' um ' time uh", ["'tis", "the", "'um'", "time", "uh"], "'tis the 'um' time"),
        ] {
            let split = timing.words(in: [.init(text: text, range: 0...1)], resultRange: 0...1, isFinal: true)
            XCTAssertEqual(split.map(\.text), words, text)
            let session = try Session(strokes: [mark], frames: [frame], words: split, transcriptLanguageCode: "en")
            XCTAssertEqual(FixList.build(session: session).items.first?.words, cleaned, text)
        }
    }

    func testDashesAndAmpersandStandBetweenWords() {
        XCTAssertEqual(texts([.init(text: "rock & roll - wait — ( maybe ) – no .", range: nil)]),
                       ["rock", "&", "roll", "-", "wait", "—", "(maybe)", "–", "no."])
        XCTAssertEqual(texts([.init(text: "rock & roll — maybe", range: 0...1)]),
                       ["rock", "&", "roll", "—", "maybe"])

        let words = timing.words(in: [
            .init(text: "rock", range: 0...0.3), .init(text: " & ", range: 0.3...0.4),
            .init(text: "roll", range: 0.4...0.7), .init(text: " — ", range: 0.7...0.8),
            .init(text: "maybe", range: 0.8...1.1), .init(text: " – ", range: 1.1...1.2),
            .init(text: "no", range: 1.2...1.4),
        ], resultRange: 0...1.4, isFinal: true)
        XCTAssertEqual(words.map(\.text), ["rock", "&", "roll", "—", "maybe", "–", "no"])
        XCTAssertEqual(words.map(\.start), [0, 0.3, 0.4, 0.7, 0.8, 1.1, 1.2])
        XCTAssertEqual(words.map(\.isEstimated), Array(repeating: false, count: 7))

        XCTAssertEqual(texts([
            .init(text: "rock", range: 0...0.3), .init(text: " & ", range: nil),
            .init(text: "roll", range: 0.4...0.7), .init(text: " - ", range: nil),
            .init(text: "now", range: 0.8...1),
        ]), ["rock", "&", "roll", "-", "now"])
    }

    private func texts(_ runs: [VoiceTiming.Run]) -> [String] {
        timing.words(in: runs, resultRange: 0...1, isFinal: true).map(\.text)
    }
}
