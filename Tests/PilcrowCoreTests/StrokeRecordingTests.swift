import XCTest
@testable import PilcrowCore

final class StrokeRecordingTests: XCTestCase {
    func testReplayPreservesLiveShapesAndArrowContextAfterJSONRoundTrip() throws {
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: Size(width: 997.3, height: 601.7))
        let ellipse = (0...120).map { i -> Point in
            let angle = Double(i) * 2 * .pi / 120
            return Point(x: 300.123 + 65.987 * cos(angle), y: 250.456 + 45.678 * sin(angle))
        }
        let fixtures = [
            [Point(x: 100.123456789, y: 100.987654321)],
            [Point(x: 100.123456789, y: 100.987654321), Point(x: 165.54321, y: 160.12345)],
            [Point(x: 10.123, y: 10.456), Point(x: 140.789, y: 10.456),
             Point(x: 140.789, y: 90.123), Point(x: 10.123, y: 90.123), Point(x: 10.123, y: 10.456)],
            ellipse,
            [Point(x: 600, y: 400), Point(x: 700, y: 420), Point(x: 650, y: 500), Point(x: 600, y: 400)],
            [Point(x: 800.123, y: 100.789), Point(x: 840.456, y: 110.987), Point(x: 890.123, y: 115.789)]
        ]
        var session = Session()
        try session.addFrame(frame)
        for (index, ink) in fixtures.enumerated() {
            let points = ink.map { NormalizedPoint(x: $0.x / frame.boundsInPoints.width, y: $0.y / frame.boundsInPoints.height) }
            let id = try session.beginStroke(at: Double(index * 2), frame: frame.id, firstPoint: points[0])
            for point in points.dropFirst() { session.append(point: point, to: id) }
            session.endStroke(id: id, at: Double(index * 2 + 1))
        }
        let records = session.strokes.map { StrokeRecording.Record(stroke: $0, frame: frame) }
        let data = try JSONEncoder().encode(StrokeRecording(strokes: records))
        let decoded = try JSONDecoder().decode(StrokeRecording.self, from: data)
        XCTAssertEqual(decoded.recognizerVersion, ShapeRecognizer.version)
        XCTAssertEqual(session.strokes[0].shape, .pin)
        XCTAssertEqual(session.strokes[1].shape, .arrow(from: 1, to: nil))
        guard case .area(.rectangle) = session.strokes[2].shape,
              case .area(.ellipse) = session.strokes[3].shape else { return XCTFail("Missing tidy fixtures") }
        XCTAssertEqual(session.strokes[4].shape, .area(.freeform))
        XCTAssertEqual(session.strokes[5].shape, .mark)
        for (index, record) in decoded.strokes.enumerated() {
            XCTAssertFalse(record.decimated)
            XCTAssertEqual(record.replay(existingMarks: Array(session.strokes.prefix(index))), session.strokes[index].shape)
        }
    }

    func testExactlyFiveThousandPointsRemainUndecimated() throws {
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: Size(width: 800, height: 500))
        let points = (0..<5000).map { NormalizedPoint(x: Double($0) / 5011, y: 0.123456789012345) }
        let stroke = Stroke(id: 1, frameID: frame.id, downTime: 0, upTime: 1, points: points, badgeAnchor: points[0])
        let record = StrokeRecording.Record(stroke: stroke, frame: frame)
        XCTAssertFalse(record.decimated)
        XCTAssertEqual(record.resampleMethod, "none")
        XCTAssertEqual(record.originalPointCount, 5000)
        XCTAssertEqual(record.points, points.map { Point(x: $0.x * 800, y: $0.y * 500) })
    }

    func testRecordedFileAloneReplaysArrowLinksToPinBadges() throws {
        let size = Size(width: 997.3, height: 601.7)
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: size)
        func framePoint(_ point: NormalizedPoint) -> Point { Point(x: point.x * size.width, y: point.y * size.height) }
        func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> [Point] {
            (0...24).map { Point(x: x0 + (x1 - x0) * Double($0) / 24, y: y0 + (y1 - y0) * Double($0) / 24) }
        }
        let hookTip = Point(x: 318.5, y: 208.2)
        let gestures: [(ink: [Point], down: Double, up: Double)] = [
            ([Point(x: 300.37, y: 200.11)], 0, 0.2),
            ([Point(x: 700.53, y: 420.29)], 10, 10.2),
            // Starts on pin 1's badge, beyond the 20 pt reach of its dot.
            (line(324.2, 205.3, 690.1, 416.7), 20, 21),
            // A same-stroke head after a tip on pin 1's badge.
            (line(150, 520, hookTip.x, hookTip.y) + [Point(x: 309.6, y: 212.7), Point(x: 300.6, y: 217.2)], 30, 31),
            (line(80, 560, 400, 560), 40, 41),
            ([Point(x: 380, y: 545), Point(x: 400, y: 560), Point(x: 380, y: 575)], 42, 42.5),
            // Starts on pin 2's badge. Pin 7 later fills its free tip.
            (line(722, 425, 900, 150), 50, 51),
            ([Point(x: 902, y: 148)], 60, 60.2),
            // A pause at pen-down repeats the first sample. Two barbs there reverse the shaft.
            ([Point(x: 500, y: 60)] + line(500, 60, 700, 60), 70, 71),
            ([Point(x: 500, y: 60), Point(x: 522, y: 48)], 73, 73.5),
            ([Point(x: 522, y: 72), Point(x: 500, y: 60)], 75.5, 76)
        ]
        var session = Session()
        try session.addFrame(frame)
        var penUpShapes: [MarkShape?] = []
        for gesture in gestures {
            let points = gesture.ink.map { NormalizedPoint(x: $0.x / size.width, y: $0.y / size.height) }
            let id = try session.beginStroke(at: gesture.down, frame: frame.id, firstPoint: points[0])
            for point in points.dropFirst() { session.append(point: point, to: id) }
            session.endStroke(id: id, at: gesture.up)
            penUpShapes.append(session.strokes.last?.shape)
        }
        XCTAssertEqual(session.strokes.map(\.id), [1, 2, 3, 4, 5, -6, 6, 7, 8, -10, -11])
        XCTAssertEqual(session.strokes[2].shape, .arrow(from: 1, to: 2))
        XCTAssertEqual(session.strokes[3].shape, .arrow(from: nil, to: 1))
        XCTAssertNotNil(session.strokes[3].shaftPointCount)
        XCTAssertEqual(session.strokes[4].shape, .arrow(from: nil, to: nil))
        XCTAssertEqual(session.strokes[5].absorbedInto, 5)
        XCTAssertEqual(penUpShapes[6], .arrow(from: 2, to: nil))
        XCTAssertEqual(session.strokes[6].shape, .arrow(from: 2, to: 7))
        XCTAssertEqual(session.strokes[8].shaftReversed, true)
        XCTAssertNil(session.strokes[8].shaftPointCount)
        XCTAssertEqual(session.strokes.suffix(2).map(\.absorbedInto), [8, 8])

        let records = session.strokes.map { StrokeRecording.Record(stroke: $0, frame: frame) }
        let data = try JSONEncoder().encode(StrokeRecording(strokes: records))
        let decoded = try JSONDecoder().decode(StrokeRecording.self, from: data)
        XCTAssertEqual(decoded.version, 5)
        for (index, record) in decoded.strokes.enumerated() {
            let live = session.strokes[index], rebuilt = record.stroke
            let label = "Mark \(live.id.rawValue)"
            XCTAssertEqual(record.badgeAnchor, framePoint(live.badgeAnchor), label)
            XCTAssertEqual(rebuilt.id, live.id, label)
            XCTAssertEqual(rebuilt.frameID, live.frameID, label)
            XCTAssertEqual(rebuilt.downTime, live.downTime, label)
            XCTAssertEqual(rebuilt.upTime, live.upTime, label)
            XCTAssertEqual(rebuilt.shape, live.shape, label)
            XCTAssertEqual(rebuilt.absorbedInto, live.absorbedInto, label)
            XCTAssertEqual(rebuilt.shaftReversed, live.shaftReversed, label)
            XCTAssertFalse(rebuilt.isDeleted, label)
            // The recognizer sees the same frame points it saw live.
            XCTAssertEqual(rebuilt.points.map(framePoint), live.points.map(framePoint), label)
            XCTAssertEqual(rebuilt.renderedPoints.map(framePoint), live.renderedPoints.map(framePoint), label)
            XCTAssertEqual(framePoint(rebuilt.badgeAnchor), framePoint(live.badgeAnchor), label)
            // One gesture against the earlier records gives its pen-up shape.
            let earlier = decoded.strokes[..<index].map(\.stroke)
            XCTAssertEqual(record.replay(existingMarks: earlier), penUpShapes[index], label)
        }
        // Drawing order rebuilds the absorbed head and the link pin 7 added later.
        let replayed = try decoded.replaySession()
        XCTAssertEqual(replayed.strokes.map(\.id), session.strokes.map(\.id))
        XCTAssertEqual(replayed.strokes.map(\.shape), session.strokes.map(\.shape))
        XCTAssertEqual(replayed.strokes.map(\.absorbedInto), session.strokes.map(\.absorbedInto))
        XCTAssertEqual(replayed.strokes.map(\.shaftPointCount), session.strokes.map(\.shaftPointCount))
    }

    func testBadgeAnchorAwayFromTheFirstSampleSurvivesTheFile() throws {
        let size = Size(width: 997.3, height: 601.7)
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: size)
        func normalized(_ x: Double, _ y: Double) -> NormalizedPoint { NormalizedPoint(x: x / size.width, y: y / size.height) }
        func framePoint(_ point: NormalizedPoint) -> Point { Point(x: point.x * size.width, y: point.y * size.height) }
        let pin = Stroke(id: 1, frameID: frame.id, downTime: 0, upTime: 0.2, points: [normalized(300, 200)],
                         badgeAnchor: normalized(300, 260), shape: .pin)
        let data = try JSONEncoder().encode(StrokeRecording(strokes: [StrokeRecording.Record(stroke: pin, frame: frame)]))
        let record = try XCTUnwrap(JSONDecoder().decode(StrokeRecording.self, from: data).strokes.first)
        XCTAssertEqual(record.badgeAnchor, framePoint(pin.badgeAnchor))
        XCTAssertEqual(framePoint(record.stroke.badgeAnchor), framePoint(pin.badgeAnchor))
        // This shaft starts on the badge beside the anchor, 65 pt from the pin's ink.
        let arrow = (0...24).map { Point(x: 320 + Double($0) * 12, y: 262) }
        let live = ShapeRecognizer.classify(framePoints: arrow, frameSize: size, existingMarks: [pin]).shape
        XCTAssertEqual(live, .arrow(from: 1, to: nil))
        XCTAssertEqual(ShapeRecognizer.classify(framePoints: arrow, frameSize: size,
                                                existingMarks: [record.stroke]).shape, live)
    }

    /// The rendered tip can repeat an earlier sample. The file records how many samples the
    /// shaft renders, so the rebuilt shaft does not stop at the earlier copy.
    func testShaftThatRevisitsItsTipRebuildsEveryRenderedSample() throws {
        let size = Size(width: 800, height: 600)
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: size)
        func normalized(_ x: Double, _ y: Double) -> NormalizedPoint { NormalizedPoint(x: x / size.width, y: y / size.height) }
        func framePoint(_ point: NormalizedPoint) -> Point { Point(x: point.x * size.width, y: point.y * size.height) }
        let tip = normalized(300, 200)
        var arrow = Stroke(id: 1, frameID: frame.id, downTime: 0, upTime: 1,
                           points: [normalized(100, 200), tip, normalized(400, 200), tip, normalized(280, 190)],
                           badgeAnchor: normalized(100, 200), shape: .arrow(from: nil, to: nil))
        arrow.shaftPointCount = 4
        XCTAssertEqual(arrow.renderedPoints.count, 4)
        let data = try JSONEncoder().encode(StrokeRecording(strokes: [StrokeRecording.Record(stroke: arrow, frame: frame)]))
        let decoded = try JSONDecoder().decode(StrokeRecording.self, from: data)
        XCTAssertEqual(decoded.version, 5)
        let record = try XCTUnwrap(decoded.strokes.first)
        XCTAssertEqual(record.shaftPointCount, 4)
        XCTAssertEqual(record.stroke.renderedPoints.map(framePoint), arrow.renderedPoints.map(framePoint))
        XCTAssertEqual(record.stroke.shaftPointCount, 4)

        // A schema 4 file has only the tip's coordinates and still stops at the first copy.
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var strokes = try XCTUnwrap(legacy["strokes"] as? [[String: Any]])
        strokes[0].removeValue(forKey: "shaftPointCount")
        legacy["strokes"] = strokes
        legacy["version"] = 4
        let older = try JSONDecoder().decode(StrokeRecording.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(older.strokes[0].shaftPointCount)
        XCTAssertEqual(older.strokes[0].stroke.renderedPoints.count, 2)
    }

    func testDecimatedRecordMapsTheShaftCountToRecordedSamples() throws {
        let size = Size(width: 800, height: 600)
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: size)
        let points = (0..<9_999).map { NormalizedPoint(x: Double($0) / 12_000, y: 0.5) }
        var arrow = Stroke(id: 1, frameID: frame.id, downTime: 0, upTime: 1, points: points,
                           badgeAnchor: points[0], shape: .arrow(from: nil, to: nil))
        arrow.shaftPointCount = 6_001
        let record = StrokeRecording.Record(stroke: arrow, frame: frame)
        XCTAssertTrue(record.decimated)
        // Recorded sample i is original sample 2i, so original samples 0...6,000 are recorded 0...3,000.
        XCTAssertEqual(record.shaftPointCount, 3_001)
        XCTAssertEqual(record.stroke.renderedPoints.last.map { $0.x * size.width },
                       arrow.renderedPoints.last.map { $0.x * size.width })
    }

    func testOlderRecordingsAnchorEachBadgeAtTheFirstSample() throws {
        for name in ["capture-a", "capture-b", "capture-1126", "open-loop"] {
            let capture = try StrokeRecording.fixture(named: name)
            XCTAssertLessThan(capture.version, 4, name)
            for record in capture.strokes {
                let size = record.frameSize, stroke = record.stroke
                let label = "\(name) mark \(record.id.rawValue)"
                func framePoint(_ point: NormalizedPoint) -> Point { Point(x: point.x * size.width, y: point.y * size.height) }
                XCTAssertNil(record.badgeAnchor, label)
                XCTAssertNil(record.shaftPointCount, label)
                XCTAssertEqual(stroke.points.map(framePoint), record.points, label)
                XCTAssertEqual(framePoint(stroke.badgeAnchor), record.points.first, label)
                XCTAssertEqual(stroke.id, record.id, label)
                XCTAssertEqual(stroke.frameID, record.frameID, label)
                XCTAssertEqual(stroke.shape, record.shape, label)
                XCTAssertEqual(stroke.downTime, record.downTime, label)
                XCTAssertEqual(stroke.upTime, record.upTime, label)
                XCTAssertEqual(stroke.absorbedInto, record.absorbedInto, label)
            }
        }
    }
}
