import Foundation
import XCTest
@testable import PilcrowCore

extension StrokeRecording {
    static func fixture(named name: String) throws -> Self {
        let url = try XCTUnwrap(Bundle.module.url(forResource: name, withExtension: "json",
                                                  subdirectory: "live-round3"))
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    func replaySession(limit: Int = .max) throws -> Session {
        var session = Session()
        for record in strokes.prefix(limit) {
            if !session.frames.contains(where: { $0.id == record.frameID }) {
                let frame = Frame(id: record.frameID, displayID: 1, boundsInPoints: record.frameSize)
                try session.addFrame(frame)
            }
            let points = record.points.map {
                NormalizedPoint(x: $0.x / record.frameSize.width, y: $0.y / record.frameSize.height)
            }
            let id = try session.beginStroke(at: record.downTime, frame: record.frameID,
                                             firstPoint: XCTUnwrap(points.first))
            for point in points.dropFirst() { session.append(point: point, to: id) }
            session.endStroke(id: id, at: try XCTUnwrap(record.upTime))
        }
        return session
    }
}

final class Round3ReplayTests: XCTestCase {
    private func kind(_ mark: Stroke) -> String {
        switch mark.shape {
        case .area(.rectangle): "box"
        case .area(.ellipse): "ellipse"
        case .area(.freeform): "area"
        case .arrow: "arrow"
        case .pin: "pin"
        case .mark, nil: "mark"
        }
    }

    func testCaptureAReplaysBoxesAndArrows() throws {
        let session = try StrokeRecording.fixture(named: "capture-a").replaySession()
        XCTAssertEqual(session.liveMarks.map(\.id), [1, 2, 3, 4, 5, 6, 7, 8, 9])
        XCTAssertEqual(session.liveMarks.map(kind), ["box", "arrow", "box", "box", "arrow", "box", "arrow", "mark", "arrow"])
        let byID = Dictionary(uniqueKeysWithValues: session.strokes.map { ($0.id, $0) })
        XCTAssertEqual(byID[2]?.shape, .arrow(from: 1, to: 3))
        XCTAssertEqual(byID[5]?.shape, .arrow(from: 3, to: nil))
        XCTAssertEqual(session.strokes.count, 10)
        let head = session.strokes[5]
        XCTAssertLessThan(head.id.rawValue, 0)
        XCTAssertEqual(head.absorbedInto, 5)
        XCTAssertEqual(byID[7]?.shape, .arrow(from: nil, to: 6))
        XCTAssertEqual(byID[9]?.shape, .arrow(from: nil, to: 4))
        let arrow = try XCTUnwrap(byID[7])
        XCTAssertLessThan(arrow.renderedPoints.count, arrow.points.count)
        let recording = StrokeRecording.Record(stroke: arrow, frame: try XCTUnwrap(session.frames.first))
        XCTAssertEqual(recording.points.count, 71)
        let shaftEnd = try XCTUnwrap(recording.shaftEnd)
        XCTAssertEqual(shaftEnd.x, 1220.3, accuracy: 2)
        XCTAssertEqual(shaftEnd.y, 774.4, accuracy: 2)
        XCTAssertEqual(session.nextMarkNumber, 10)

        // The original shaft was already an arrow, so undo removes both gestures.
        var prefix = try StrokeRecording.fixture(named: "capture-a").replaySession(limit: 6)
        prefix.undoLatestMark(in: Set(prefix.frames.map(\.id)))
        XCTAssertEqual(prefix.liveMarks.map(\.id), [1, 2, 3, 4])
        XCTAssertTrue(prefix.strokes[4].isDeleted)
        XCTAssertTrue(prefix.strokes[5].isDeleted)
    }

    func testCaptureBMark2AtHalfSizeWithNoisySamples() throws {
        let capture = try StrokeRecording.fixture(named: "capture-b")
        let stroke = try XCTUnwrap(capture.strokes.first { $0.id == 2 })
        var spaced = [try XCTUnwrap(stroke.points.first)]
        for point in stroke.points.dropFirst().dropLast() {
            let previous = spaced[spaced.count - 1]
            // Keep at least 3 pt between interior samples at half size.
            if hypot(point.x - previous.x, point.y - previous.y) >= 6 { spaced.append(point) }
        }
        spaced.append(try XCTUnwrap(stroke.points.last))
        for amplitude in [0.5, 1, 1.5, 2] {
            for phase in 0..<12 {
                let points = spaced.enumerated().map { index, point in
                    let t = Double(index + phase)
                    return Point(x: point.x * 0.5 + amplitude * sin(2.4 * t),
                                 y: point.y * 0.5 + amplitude * cos(3.6 * t))
                }
                let shape = ShapeRecognizer.classify(framePoints: points, frameSize: stroke.frameSize,
                                                     existingMarks: []).shape
                guard case .area(.ellipse) = shape else {
                    XCTFail("Capture-b mark 2 at half size, noise \(amplitude) pt, phase \(phase)")
                    continue
                }
            }
        }
    }

    func testCaptureBReplaysEllipsesAndBoxes() throws {
        let session = try StrokeRecording.fixture(named: "capture-b").replaySession()
        XCTAssertEqual(session.liveMarks.map(\.id), [1, 2, 3, 4, 5])
        XCTAssertEqual(session.liveMarks.map(kind), ["ellipse", "ellipse", "box", "box", "box"])
        // The small gap at this corner is an ordinary join on a full-size box.
        guard case .area(.rectangle(let bounds)) = session.liveMarks[3].shape else {
            return XCTFail("Expected capture-b mark 4 to remain a box")
        }
        XCTAssertEqual(bounds.origin.x, 248.93, accuracy: 0.01)
        XCTAssertEqual(bounds.size.width, 148.00, accuracy: 0.01)
    }
}
