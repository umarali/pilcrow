import Foundation
import XCTest
@testable import PilcrowCore

final class Capture1126ReplayTests: XCTestCase {
    private func record(_ id: MarkID) throws -> StrokeRecording.Record {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "capture-1126", withExtension: "json",
                                                  subdirectory: "live-round3"))
        let capture = try JSONDecoder().decode(StrokeRecording.self, from: Data(contentsOf: url))
        return try XCTUnwrap(capture.strokes.first { $0.id == id })
    }

    func testMark5FitsTheLoopWithoutItsLeadIn() throws {
        let stroke = try record(5)
        let shape = stroke.replay()
        guard case .area(.ellipse(let bounds)) = shape else {
            return XCTFail("Expected an ellipse for mark 5, got \(shape)")
        }
        XCTAssertEqual(bounds.origin.x, 291.6, accuracy: 1)
        XCTAssertEqual(bounds.origin.y, 263.4, accuracy: 1)
        XCTAssertEqual(bounds.size.width, 154.6, accuracy: 1)
        XCTAssertEqual(bounds.size.height, 138.2, accuracy: 1)
    }

    func testMark6ReplaysAsTheRecordedOval() throws {
        let stroke = try record(6)
        guard case .area(.ellipse) = stroke.shape else { return XCTFail("Expected recorded oval") }
        XCTAssertEqual(stroke.replay(), stroke.shape)
    }

    func testMarks4And8ReplayAsTheRecordedBoxes() throws {
        for id: MarkID in [4, 8] {
            let stroke = try record(id)
            guard case .area(.rectangle) = stroke.shape else { return XCTFail("Expected recorded box") }
            XCTAssertEqual(stroke.replay(), stroke.shape)
        }
    }

    func testArrowsBetweenPinsReplayFromTheFileAlone() throws {
        let capture = try StrokeRecording.fixture(named: "capture-1126")
        for (index, record) in capture.strokes.enumerated() where [12, 13].contains(record.id) {
            guard case .arrow(_?, _?) = record.shape else { return XCTFail("Expected mark \(record.id.rawValue) to join two pins") }
            // Without the pins the shaft is plain ink.
            XCTAssertEqual(record.replay(), .mark)
            XCTAssertEqual(record.replay(existingMarks: capture.strokes[..<index].map(\.stroke)), record.shape)
        }
    }

    func testMark7KeepsTheConcaveLoopAsInk() throws {
        let stroke = try record(7)
        XCTAssertEqual(stroke.replay(), .area(.freeform))
    }

    func testMark7KeepsItsInkAcrossScalesAndRotations() throws {
        let stroke = try record(7)
        let origin = try XCTUnwrap(stroke.points.first)
        for scale in [0.5, 0.75, 1, 1.25, 1.5] {
            for degrees in [-52.0, -21, 0, 27, 51, 90] {
                let angle = degrees * .pi / 180
                let points = stroke.points.enumerated().map { index, point in
                    let x = scale * (point.x - origin.x), y = scale * (point.y - origin.y)
                    let jitter = Double(index)
                    return Point(x: origin.x + x * cos(angle) - y * sin(angle) + 0.8 * sin(jitter * 2.4),
                                 y: origin.y + x * sin(angle) + y * cos(angle) + 0.8 * cos(jitter * 3.6))
                }
                let shape = ShapeRecognizer.classify(framePoints: points, frameSize: stroke.frameSize,
                                                     existingMarks: []).shape
                XCTAssertEqual(shape, .area(.freeform), "scale \(scale), tilt \(degrees)")
            }
        }
    }
}
