import XCTest
@testable import PilcrowCore

final class OpenLoopReplayTests: XCTestCase {
    // Use coordinates relative to pen-down so variations describe travel in frame points.
    private func recordedLoop() throws -> [Point] {
        let capture = try StrokeRecording.fixture(named: "open-loop")
        let stroke = try XCTUnwrap(capture.strokes.first { $0.id == 7 })
        let start = try XCTUnwrap(stroke.points.first)
        return stroke.points.map { Point(x: $0.x - start.x, y: $0.y - start.y) }
    }

    private func recognize(_ ink: [Point]) -> MarkShape {
        let size = Size(width: 1024, height: 1024)
        let points = ink.map { NormalizedPoint(x: (512 + $0.x) / size.width, y: (512 + $0.y) / size.height) }
        return ShapeRecognizer.recognize(points: points, frameSize: size, existingMarks: [])
    }

    private func assertSameOval(_ ink: [Point], as reference: [Point], _ description: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        let expected = recognize(reference)
        guard case .area(.ellipse) = expected else {
            return XCTFail("Reference for \(description) missed: \(expected)", file: file, line: line)
        }
        XCTAssertEqual(recognize(ink), expected, description, file: file, line: line)
        XCTAssertEqual(recognize(Array(ink.reversed())), expected, description, file: file, line: line)
    }

    private func assertKeepsInk(_ ink: [Point], _ description: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        for points in [ink, Array(ink.reversed())] {
            switch recognize(points) {
            case .mark, .area(.freeform): break
            case let shape: XCTFail("\(description): expected original ink, got \(shape)", file: file, line: line)
            }
        }
    }

    func testMark7FitsInContextWithoutChangingAnyOtherMarkOrArrowLink() throws {
        let capture = try StrokeRecording.fixture(named: "open-loop")
        let marks = try capture.replaySession().liveMarks
        XCTAssertEqual(marks.map(\.id.rawValue), Array(1...13))
        XCTAssertEqual(marks.map(\.id), capture.strokes.map(\.id))
        for (mark, recorded) in zip(marks, capture.strokes) {
            if mark.id == 7 {
                guard case .area(.ellipse(let bounds)) = mark.shape else {
                    XCTFail("Mark 7 missed")
                    continue
                }
                // Fitted bounds in the fixture's translated frame.
                XCTAssertEqual(bounds.origin.x, 91.50, accuracy: 0.01)
                XCTAssertEqual(bounds.origin.y, 361.59, accuracy: 0.01)
                XCTAssertEqual(bounds.size.width, 148.77, accuracy: 0.01)
                XCTAssertEqual(bounds.size.height, 115.61, accuracy: 0.01)
            } else {
                XCTAssertEqual(mark.shape, recorded.shape, "Mark \(mark.id.rawValue)")
            }
        }
    }

    func testReversingMark7KeepsTheSameFittedBounds() throws {
        let ink = try recordedLoop()
        let forward = recognize(ink)
        guard case .area(.ellipse) = forward else { return XCTFail("Expected an oval, got \(forward)") }
        XCTAssertEqual(recognize(Array(ink.reversed())), forward)
    }

    func testLongerFinishAndHandednessAcrossScales() throws {
        let ink = try recordedLoop()
        for scale in [0.5, 1, 2] {
            for mirror in [-1.0, 1] {
                let path = ink.map { Point(x: -scale * $0.y, y: mirror * scale * $0.x) }
                let last = try XCTUnwrap(path.last)
                let extended = path + [Point(x: last.x - 0.7 * scale, y: last.y + mirror * 2 * scale)]
                assertSameOval(extended, as: path, "Extended finish at scale \(scale), mirror \(mirror)")
            }
        }
    }

    func testFixedPenDownWobbleAcrossSizes() throws {
        let ink = try recordedLoop()
        for scale in [0.5, 1, 2] {
            let path = ink.map { Point(x: scale * $0.x, y: scale * $0.y) }
            assertSameOval([Point(x: 0, y: 0), Point(x: -1, y: 1)] + path, as: path, "1 pt wobble on each axis at scale \(scale)")
        }
    }

    private func shiftedReturn(of ink: [Point], by offset: Double) -> [Point] {
        // Samples 44 through 64 round the left edge into the final approach.
        ink.enumerated().map { index, point in
            let fraction = min(1, max(0, Double(index - 44) / 20))
            return Point(x: point.x, y: point.y + offset * fraction)
        }
    }

    func testMovingTheReturningEdgeChangesWhetherItOverlaps() throws {
        let ink = try recordedLoop()
        assertSameOval(shiftedReturn(of: ink, by: 6), as: ink, "Near parallel return")
        assertSameOval(shiftedReturn(of: ink, by: 12), as: ink, "Tighter parallel return")
        assertKeepsInk(shiftedReturn(of: ink, by: -6), "Widely separated return")
    }

    func testTightJoinCannotSkipPastPenUpInkOrSwitchCircuits() throws {
        let ink = try recordedLoop()
        let tight = shiftedReturn(of: ink, by: 12)
        let end = try XCTUnwrap(tight.last)
        assertKeepsInk(tight + [Point(x: end.x + 4, y: end.y - 2)], "Overshoot beyond the tight join")

        let wider = shiftedReturn(of: ink, by: 8)
        let otherEnd = try XCTUnwrap(wider.last)
        assertKeepsInk(wider + [Point(x: otherEnd.x + 12, y: otherEnd.y + 4)], "Extension points to another join")
    }

    func testRepeatedPenDownBacktrackingIsPreserved() throws {
        let ink = try recordedLoop()
        let scrub = Array(repeating: [Point(x: 0, y: 0), Point(x: 0, y: 1)], count: 4).flatMap { $0 }
        assertKeepsInk(scrub + ink, "Repeated backtracking at pen-down")
    }

    func testEndDirectionAndPenUpHookPreserveTheOriginalContour() throws {
        let ink = try recordedLoop()
        let end = try XCTUnwrap(ink.last)
        assertKeepsInk(ink + [Point(x: end.x - 5, y: end.y + 10)], "Turn away from the starting edge")
        assertKeepsInk(ink + [Point(x: end.x, y: end.y + 5)], "Hook at pen-up")
    }

    func testBentOrRetracedStartingEdgeStaysInk() throws {
        let ink = try recordedLoop()
        assertKeepsInk([Point(x: -12, y: 8)] + ink.dropFirst(), "Bent start")
        assertKeepsInk([Point(x: 4, y: 0)] + ink.dropFirst(), "Retraced start")
    }

    func testOffsetBoxCornersAndInteriorStrikeSurvivePenUp() {
        // Trimming the first edge would turn this into a rectangle.
        let box = [(0, 0), (140, 0), (140, 90), (-8, 90), (-8, 8), (16, 8)]
        assertKeepsInk(box.map { Point(x: Double($0.0), y: Double($0.1)) }, "Offset box")
        // The horizontal start lies inside the oval and would disappear if it were trimmed.
        let struckOval = [(-60, 0), (0, 0), (31, -32), (37, -61), (31, -82), (11, -100),
                          (-11, -106), (-43, -101), (-71, -83), (-89, -57), (-91, -28),
                          (-82, -7), (-59, 11), (-28, 16), (4, 7)]
        assertKeepsInk(struckOval.map { Point(x: Double($0.0), y: Double($0.1)) }, "Interior strike")
    }

    func testShortOverlapAndThreeLobedLoopStayInk() {
        // A horizontal lead approaches a loop whose final third gradually moves off the starting edge.
        func offsetLoop(radiusX: Double, endOffset: Double, ripple: Double) -> [Point] {
            let circuit = (0...64).map { index -> Point in
                let fraction = Double(index) / 64
                let angle = 2 * Double.pi * fraction
                let radius = 1 + ripple * cos(3 * angle)
                let drift = endOffset * max(0, (fraction - 0.65) / 0.35)
                return Point(x: radiusX * radius * sin(angle),
                             y: 50 * (radius * cos(angle) - (1 + ripple)) + drift)
            }
            return [Point(x: -25, y: 0)] + circuit
        }
        assertKeepsInk(offsetLoop(radiusX: 70, endOffset: -16, ripple: 0), "Ends overlap too briefly")
        assertKeepsInk(offsetLoop(radiusX: 50, endOffset: -8, ripple: 0.12), "Three-lobed offset loop")
    }
}
