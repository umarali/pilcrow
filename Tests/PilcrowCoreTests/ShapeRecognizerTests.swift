import XCTest
@testable import PilcrowCore

final class ShapeRecognizerTests: XCTestCase {
    private typealias XY = (x: Double, y: Double)
    private let frameSize = Size(width: 1600, height: 400)

    private func point(_ xy: XY) -> NormalizedPoint {
        NormalizedPoint(x: xy.x / frameSize.width, y: xy.y / frameSize.height)
    }

    private func recognize(_ ink: [XY], near marks: [Stroke] = []) -> MarkShape {
        ShapeRecognizer.recognize(points: ink.map(point), frameSize: frameSize, existingMarks: marks)
    }

    private func polyline(_ vertices: [XY], samplesPerEdge: Int = 10) -> [XY] {
        zip(vertices, vertices.dropFirst()).flatMap { a, b in
            (0..<samplesPerEdge).map { sample -> XY in
                let t = Double(sample) / Double(samplesPerEdge)
                return (a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t)
            }
        } + vertices.suffix(1)
    }

    private func jitter(_ points: [XY], seed: UInt64, amplitude: Double) -> [XY] {
        var state = seed
        func offset() -> Double {
            state = state &* 6364136223846793005 &+ 1
            return (Double(state >> 48) / 65535 * 2 - 1) * amplitude
        }
        return points.map { ($0.x + offset(), $0.y + offset()) }
    }

    private func oval(rx: Double, ry: Double, rotation: Double = 0, sweep: Double = 360,
                      radialScale: (Double) -> Double = { _ in 1 }) -> [XY] {
        (0...96).map { step in
            let angle = Double(step) / 96 * (sweep * .pi / 180)
            let x = rx * cos(angle) * radialScale(angle)
            let y = ry * sin(angle) * radialScale(angle)
            return (300 + x * cos(rotation) - y * sin(rotation),
                    200 + x * sin(rotation) + y * cos(rotation))
        }
    }

    private func target(_ shape: MarkShape?, id: MarkID = 7, ink: [XY] = [(200, 100)],
                        deleted: Bool = false, ended: Bool = true) -> Stroke {
        Stroke(id: id, frameID: Frame.ID(), downTime: 0, upTime: ended ? 1 : nil, points: ink.map(point),
               badgeAnchor: point(ink[0]), isDeleted: deleted, shape: shape)
    }

    func testPinUsesExtentRatherThanCumulativeTravel() {
        let pins: [[XY]] = [
            [(800, 200)],
            [(800, 200), (802, 200), (800, 200)],
            [(800, 200), (803, 200), (800, 200)],
            [(800, 200), (801, 200), (800, 201), (801, 201), (800, 200)],
            [(800, 200), (802, 202), (803, 203)],
            [(800, 200), (804.2, 204.2)]
        ]
        for ink in pins { XCTAssertEqual(recognize(ink), .pin) }
        XCTAssertEqual(recognize([(800, 200), (804.3, 204.3)]), .mark)
    }

    func testJitteredBoxesTidyAcrossAspectRatiosAndClosureStyles() {
        let sizes: [XY] = [(76, 76), (220, 40), (40, 180)]
        for (index, size) in sizes.enumerated() {
            for closure in [-8.0, 0.0, 8.0] {
                let x = 200.0, y = 80.0
                let mid = x + size.x / 2
                let corners = [(mid, y), (x + size.x, y), (x + size.x, y + size.y),
                               (x, y + size.y), (x, y), (mid + closure, y)]
                let ink = jitter(polyline(corners), seed: UInt64(index + 21), amplitude: 1.15)
                guard case .area(.rectangle(let box)) = recognize(ink) else {
                    XCTFail("Expected a box for \(size) and closure \(closure)")
                    continue
                }
                XCTAssertEqual(box.origin.x, x, accuracy: 1.2)
                XCTAssertEqual(box.origin.y, y, accuracy: 1.2)
                XCTAssertEqual(box.size.width, size.x, accuracy: 2.4)
                XCTAssertEqual(box.size.height, size.y, accuracy: 2.4)
                XCTAssertEqual(recognize(Array(ink.reversed())), .area(.rectangle(box)))
            }
        }
    }

    func testJitteredCirclesAndAxisAlignedEllipsesTidyInFramePoints() {
        let radii: [XY] = [(44, 44), (99, 27), (29, 79)]
        for (index, radius) in radii.enumerated() {
            let ink = jitter(Array(oval(rx: radius.x, ry: radius.y).dropLast(2)),
                             seed: UInt64(index + 7), amplitude: 1)
            guard case .area(.ellipse(let box)) = recognize(ink) else {
                XCTFail("Expected an ellipse with radii \(radius)")
                continue
            }
            XCTAssertEqual(box.origin.x, 300 - radius.x, accuracy: 1.2)
            XCTAssertEqual(box.origin.y, 200 - radius.y, accuracy: 1.2)
            XCTAssertEqual(box.size.width, 2 * radius.x, accuracy: 2.4)
            XCTAssertEqual(box.size.height, 2 * radius.y, accuracy: 2.4)
        }
    }

    func testSlopedRoundedBoxesTidyAtTextAndButtonSizes() {
        for (width, height, seed) in [(300.0, 24.0, 53 as UInt64), (220, 40, 71)] {
            for slope in [2.8, 3.4] {
                let x = 150.0, y = 80.0, radius = 4.0
                let corners: [XY] = [(x, y + slope), (x + width, y),
                                     (x + width - 1, y + height), (x + 1, y + height + 1)]
                var rounded = [XY]()
                for (i, corner) in corners.enumerated() {
                    let before = corners[(i + 3) % 4], after = corners[(i + 1) % 4]
                    func inset(toward point: XY) -> XY {
                        let scale = radius / hypot(point.x - corner.x, point.y - corner.y)
                        return (corner.x + scale * (point.x - corner.x), corner.y + scale * (point.y - corner.y))
                    }
                    let a = inset(toward: before), b = inset(toward: after)
                    rounded.append(contentsOf: (0...4).map { step in
                        let t = Double(step) / 4, u = 1 - t
                        return (u * u * a.x + 2 * t * u * corner.x + t * t * b.x,
                                u * u * a.y + 2 * t * u * corner.y + t * t * b.y)
                    })
                }
                let ink = jitter(polyline(rounded + [rounded[0]], samplesPerEdge: 4), seed: seed, amplitude: 0.35)
                guard case .area(.rectangle(let box)) = recognize(ink) else {
                    XCTFail("Expected a tidy \(width) by \(height) rounded box with slope \(slope) pt")
                    continue
                }
                XCTAssertEqual(box.size.width, width, accuracy: 2)
                XCTAssertEqual(box.size.height, height, accuracy: 2)
            }
        }
    }


    func testSlantedParallelogramsTidyToFrameAlignedBoxes() {
        for (height, slope) in [(24.0, 5.6), (100, 30), (160, 45)] {
            let ink = polyline([(100, 100), (400, 100 + slope), (400, 100 + height + slope),
                                (100, 100 + height), (100, 100)], samplesPerEdge: 12)
            guard case .area(.rectangle(let bounds)) = recognize(jitter(ink, seed: 81, amplitude: 0.03)) else {
                return XCTFail("Expected a box at height \(height), slope \(slope)")
            }
            XCTAssertEqual(bounds.size.width, 300, accuracy: 0.1)
            XCTAssertEqual(bounds.size.height, height + slope, accuracy: 0.1)
        }
    }


    func testShallowEdgeBendsKeepTheBox() {
        for (height, depth) in [(20.0, 1.9), (32, 3.0)] {
            let ink = polyline([(100, 100), (108, 100 + depth), (392, 100 + depth), (400, 100),
                                (400, 100 + height), (392, 100 + height - depth),
                                (108, 100 + height - depth), (100, 100 + height), (100, 100)])
            guard case .area(.rectangle) = recognize(jitter(ink, seed: 81, amplitude: 0.04)) else {
                return XCTFail("Expected a box at height \(height), depth \(depth)")
            }
        }
    }


    func testFiveCornerBoxCanTidyButADistinctInwardNotchKeepsItsInk() {
        let clipped = polyline([(124, 100), (300, 100), (300, 220), (100, 220),
                                (100, 124), (124, 100)])
        guard case .area(.rectangle) = recognize(jitter(clipped, seed: 17, amplitude: 0.03)) else {
            return XCTFail("Expected a tidy box with a clipped corner")
        }
        let notched = polyline([(100, 100), (184, 100), (200, 170), (216, 100),
                                (300, 100), (300, 220), (100, 220), (100, 100)])
        XCTAssertEqual(recognize(notched), .area(.freeform))
    }

    func testWobbledOvalsTidyAtFiveAndTwentyDegrees() {
        for (rx, ry) in [(35.0, 14.0), (60, 22), (120, 30), (23, 76)] {
            for (seed, phase) in [(13 as UInt64, 0.4), (47, 2.5), (91, 4.6)] {
                func ink(tilt: Double) -> [XY] {
                    let points = oval(rx: rx, ry: ry, rotation: tilt * .pi / 180) { angle in
                        1 + 0.06 * sin(2 * angle + phase) + 0.03 * sin(3 * angle + phase)
                    }
                    return jitter(points, seed: seed, amplitude: 0.15)
                }
                guard case .area(.ellipse) = recognize(ink(tilt: 5)) else {
                    XCTFail("Expected a tidy \(rx) by \(ry) oval with seed \(seed)")
                    continue
                }
                assertEllipse(true, for: ink(tilt: 20))
            }
        }
    }


    func testOvalToleratesShallowWobbleButRejectsDeepIndentation() {
        for radius in [35.0, 100] {
            let shallow = oval(rx: radius, ry: radius) { 1 - 0.08 * pow(sin(2 * $0), 2) }
            assertEllipse(true, for: jitter(shallow, seed: 25, amplitude: 0.025))
            let deep = oval(rx: radius, ry: radius) { 1 - 0.52 * pow(sin(2 * $0), 2) }
            XCTAssertEqual(recognize(deep), .area(.freeform))
        }
    }

    func testRotatedBoxesAndEllipsesUseFrameAlignedBounds() {
        let square: [XY] = [(-45, -45), (45, -45), (45, 45), (-45, 45), (-45, -45)]
        for degrees in [12.0, 26.0, 45.0] {
            let angle = degrees * .pi / 180
            let rotated = square.map { p in
                (300 + p.x * cos(angle) - p.y * sin(angle), 200 + p.x * sin(angle) + p.y * cos(angle))
            }
            let ink = jitter(polyline(rotated), seed: 41, amplitude: 1)
            guard case .area(.rectangle(let bounds)) = recognize(ink) else {
                return XCTFail("Expected a box at \(degrees)°")
            }
            XCTAssertEqual(bounds.size.width, ink.map(\.x).max()! - ink.map(\.x).min()!, accuracy: 0.01)
            XCTAssertEqual(bounds.size.height, ink.map(\.y).max()! - ink.map(\.y).min()!, accuracy: 0.01)
        }
        let tilted = oval(rx: 90, ry: 23, rotation: .pi / 6)
        guard case .area(.ellipse(let bounds)) = recognize(tilted) else { return XCTFail("Expected an oval") }
        XCTAssertEqual(bounds.size.width, tilted.map(\.x).max()! - tilted.map(\.x).min()!, accuracy: 0.01)
        XCTAssertEqual(bounds.size.height, tilted.map(\.y).max()! - tilted.map(\.y).min()!, accuracy: 0.01)
    }

    func testTrianglesBlobsAndRepeatedCircuitsStayFreeform() {
        let triangle = polyline([(250, 170), (335, 190), (282, 265), (250, 170)])
        XCTAssertEqual(recognize(jitter(triangle, seed: 19, amplitude: 1)), .area(.freeform))
        let blob = oval(rx: 58, ry: 47) { 1 + 0.28 * cos(3 * $0) + 0.13 * sin(5 * $0) }
        XCTAssertEqual(recognize(jitter(blob, seed: 21, amplitude: 1)), .area(.freeform))
        let circle = oval(rx: 50, ry: 50)
        XCTAssertEqual(recognize(circle + circle.dropFirst()), .area(.freeform))
    }

    func testSmallLoopsNeedDeliberateTravelAndStayFreeform() {
        XCTAssertEqual(recognize(oval(rx: 3, ry: 3)), .area(.freeform))
        XCTAssertEqual(recognize(oval(rx: 2.4, ry: 2.4)), .mark)
        let smallBox = [(200.0, 100.0), (211, 100), (211, 111), (200, 111), (200, 100)]
        XCTAssertEqual(recognize(smallBox), .area(.freeform))
    }

    func testAreaMinimumSpanTravelAndAbsoluteArea() {
        for height in [2.95, 3.05] {
            let ink = polyline([(200, 100), (214, 100), (214, 100 + height),
                                (200, 100 + height), (200, 100)])
            XCTAssertEqual(recognize(jitter(ink, seed: 62, amplitude: 0.006)),
                           height < 3 ? .mark : .area(.freeform))
        }
        for gap in [0.9, 0.7] {
            // The other dimensions yield a 16.8 pt perimeter and a 6.1 pt diagonal.
            let ink = polyline([(200, 100), (205.2, 100), (205.2, 103.2), (200, 103.2), (200, 100 + gap)])
            XCTAssertEqual(recognize(jitter(ink, seed: 52, amplitude: 0.003)),
                           gap > 0.8 ? .mark : .area(.freeform))
        }
        for width in [0.94, 1.06] {
            let ink = polyline([(200, 100), (207, 100), (207, 100.8), (200 + width, 100.8),
                                (200 + width, 103.2), (200, 103.2), (200, 100)])
            XCTAssertEqual(recognize(jitter(ink, seed: 73, amplitude: 0.003)),
                           width < 1 ? .mark : .area(.freeform))
        }
    }

    func testLongThreeSidedStrokesStayOpenButSmallSeamGapsClose() {
        for height in [18.0, 30, 40] {
            let open = polyline([(400, 300), (550, 300), (550, 300 + height), (400, 300 + height)])
            XCTAssertEqual(recognize(jitter(open, seed: 87, amplitude: 0.35)), .mark)
        }
        for height in [20.0, 40, 60, 80] {
            let corners: [XY] = [(400, 100), (550, 100), (550, 100 + height), (400, 100 + height)]
            let gap = min(height - 4, 0.28 * hypot(150, height) - 1)
            let closed = polyline(corners + [(400, 100 + gap)])
            guard case .area(.rectangle) = recognize(jitter(closed, seed: 87, amplitude: 0.15)) else {
                return XCTFail("Expected the small seam gap to close for height \(height)")
            }
            if height >= 60 {
                let open = polyline(corners + [(400, 100 + 0.28 * hypot(150, height) + 1)])
                XCTAssertEqual(recognize(jitter(open, seed: 87, amplitude: 0.15)), .mark)
            }
        }
    }

    func testFreeformAreaRatiosAtOrdinaryAndSlenderCutoffs() {
        for width in [18.0, 19] {
            // A 100 × 80 pt L shape enclosing about 29.3% or 30.1% of its box.
            let ink = polyline([(100, 100), (200, 100), (200, 111), (100 + width, 111),
                                (100 + width, 180), (100, 180), (100, 100)])
            XCTAssertEqual(recognize(jitter(ink, seed: 90, amplitude: 0.025)),
                           width < 19 ? .mark : .area(.freeform))
        }
        for tipHeight in [2.2, 2.6] {
            // A 160 × 24 pt wedge enclosing about 54.6% or 55.4% of its box.
            let ink = polyline([(100, 100), (260, 112 - tipHeight / 2), (260, 112 + tipHeight / 2),
                                (100, 124), (100, 100)])
            XCTAssertEqual(recognize(jitter(ink, seed: 90, amplitude: 0.02)),
                           tipHeight < 2.4 ? .mark : .area(.freeform))
        }
    }

    func testWedgeWithAnAspectBetweenThreeAndFourUsesTheOrdinaryAreaRatio() {
        let wedge = polyline([(100, 100), (206, 115), (100, 130), (100, 100)])
        XCTAssertEqual(recognize(jitter(wedge, seed: 90, amplitude: 0.04)), .area(.freeform))
    }


    func testSmallEllipseToleratesWobbleWithoutTidyingADeepNotch() {
        let radius = 15.0
        for (depth, shouldTidy) in [(2.0, true), (12.0, false)] {
            let notched = oval(rx: radius, ry: radius) { angle in
                let profile = max(0, 1 - abs(angle - .pi / 4) / (.pi / 24))
                return 1 - depth / radius * profile
            }
            assertEllipse(shouldTidy, for: jitter(notched, seed: 25, amplitude: 0.025))
        }
    }

    private func assertEllipse(_ expected: Bool, for ink: [XY], file: StaticString = #filePath, line: UInt = #line) {
        let result = recognize(ink)
        if expected {
            guard case .area(.ellipse) = result else {
                return XCTFail("Expected an ellipse, got \(result)", file: file, line: line)
            }
        } else {
            XCTAssertEqual(result, .area(.freeform), file: file, line: line)
        }
    }

    func testSmallCircleTidyThresholdDoesNotProduceABox() {
        XCTAssertEqual(recognize(oval(rx: 5.95, ry: 5.95)), .area(.freeform))
        for radius in [6.05, 8, 12] {
            guard case .area(.ellipse) = recognize(oval(rx: radius, ry: radius)) else {
                XCTFail("Expected an ellipse at radius \(radius)")
                continue
            }
        }
    }

    func testABriefNotchDoesNotDisappearBetweenFitSamples() {
        let notchedBox: [XY] = [(100, 100), (122, 100), (122, 107), (122, 100),
                                (1000, 100), (1000, 120), (100, 120), (100, 100)]
        XCTAssertEqual(recognize(notchedBox), .area(.freeform))
    }

    func testSmallClosureThresholdStillUsesThePointSpaceDiagonal() {
        let corners: [XY] = [(200, 100), (230, 100), (230, 140), (200, 140)]
        // A 50 pt diagonal allows a 14 pt gap at 28%.
        guard case .area(.rectangle) = recognize(corners + [(200, 113.8)]) else {
            return XCTFail("Expected a box just inside the diagonal limit")
        }
        XCTAssertEqual(recognize(corners + [(200, 114.2)]), .mark)
    }

    func testUnderlinesZigzagsAndScribblesStayPlain() {
        let examples: [[XY]] = [
            [(200, 100), (250, 101), (300, 99), (350, 102)],
            [(200, 100), (330, 110), (220, 116), (335, 129)],
            [(200, 100), (270, 150), (230, 195), (305, 125), (320, 155), (350, 105)],
            // A closed bow tie cancels its enclosed area.
            [(200, 100), (300, 200), (200, 200), (300, 100), (200, 100)]
        ]
        for ink in examples {
            XCTAssertEqual(recognize(ink), .mark)
        }
    }

    func testAreaEdgeStartsRequireClosenessAndAnOutwardDrag() {
        let box = PointRect(origin: Point(x: 200, y: 100), size: Size(width: 120, height: 70))
        let mark = target(.area(.rectangle(box)))
        for start: XY in [(260, 130), (320, 150), (339.9, 150)] {
            XCTAssertEqual(recognize([start, (450, 150)], near: [mark]), .arrow(from: 7, to: nil))
        }
        for ink: [XY] in [[(340.1, 150), (450, 150)], [(204, 96), (380, 96)],
                          [(196, 150), (360, 150)], [(324, 110), (326, 197)]] {
            XCTAssertEqual(recognize(polyline(ink), near: [mark]), .mark)
        }
    }

    func testOutsideAreaMustGainAtLeastHalfTheChordInDistance() {
        let box = PointRect(origin: Point(x: 200, y: 100), size: Size(width: 120, height: 70))
        let mark = target(.area(.rectangle(box)))
        for gain in [25.5, 26.5] {
            let ink = polyline([(196, 105), (196 - gain, 150)])
            XCTAssertEqual(recognize(ink, near: [mark]), gain < 26 ? .mark : .arrow(from: 7, to: nil))
        }
    }

    func testEllipseHitUsesItsCurvedEdgeInFramePoints() {
        let box = PointRect(origin: Point(x: 220, y: 176), size: Size(width: 160, height: 48))
        let mark = target(.area(.ellipse(box)))
        XCTAssertEqual(recognize([(300, 200), (450, 240)], near: [mark]), .arrow(from: 7, to: nil))
        XCTAssertEqual(recognize([(380, 176), (450, 240)], near: [mark]), .mark)
        let angle = Double.pi / 4
        let nx = cos(angle) / 80, ny = sin(angle) / 24
        let norm = hypot(nx, ny)
        let surface = (x: 300 + 80 * cos(angle), y: 200 + 24 * sin(angle))
        for delta in [19.9, 20.1] {
            let start = (surface.x + delta * nx / norm, surface.y + delta * ny / norm)
            XCTAssertEqual(recognize([start, (450, 240)], near: [mark]),
                           delta < 20 ? .arrow(from: 7, to: nil) : .mark)
        }
    }

    func testFreeformAreaInteriorAndEdgeCanSourceArrows() {
        let triangle = target(.area(.freeform), ink: [(200, 100), (340, 100), (270, 200), (203, 102)])
        XCTAssertEqual(recognize([(270, 140), (430, 230)], near: [triangle]), .arrow(from: 7, to: nil))
        XCTAssertEqual(recognize([(210, 190), (430, 230)], near: [triangle]), .mark)
        XCTAssertEqual(recognize([(270, 96), (270, 40)], near: [triangle]), .arrow(from: 7, to: nil))
        XCTAssertEqual(recognize([(270, 79.9), (270, 40)], near: [triangle]), .mark)
        XCTAssertEqual(recognize([(270, 96), (370, 96)], near: [triangle]), .mark)
    }

    func testDeletedAndOpenTargetsAreSkippedAndMostRecentFinishedHitWins() {
        let marks = [target(.pin, id: 1), target(.pin, id: 2),
                     target(.pin, id: 3, deleted: true), target(nil, id: 4, ended: false)]
        let ink: [XY] = [(202, 103), (320, 180)]
        XCTAssertEqual(recognize(ink, near: marks), .arrow(from: 2, to: nil))
        XCTAssertEqual(recognize(ink, near: Array(marks.suffix(2))), .mark)
        XCTAssertEqual(recognize([(202, 103)], near: marks), .pin)
        let loop: [XY] = [(202, 103), (250, 103), (250, 145), (202, 145), (202, 103)]
        guard case .area(.rectangle) = recognize(loop, near: marks) else {
            return XCTFail("A closed box should take precedence over an arrow hit")
        }
    }

    func testPlainAndHeadedStrokesInsideBoxAndOverlappingOval() {
        let box = target(.area(.rectangle(PointRect(origin: Point(x: 100, y: 100),
                                                    size: Size(width: 400, height: 200)))))
        let openInk: [[XY]] = [
            [(180, 150), (330, 151)],
            [(180, 150), (194, 165), (226, 125)],
            [(130, 130), (470, 270)],
            [(400, 150), (519.9, 150)]
        ]
        for ink in openInk { XCTAssertEqual(recognize(polyline(ink), near: [box]), .mark) }
        let headed = polyline([(180, 150), (330, 150), (309, 135)])
        XCTAssertEqual(recognize(headed, near: [box]), .arrow(from: nil, to: nil))
        XCTAssertEqual(recognize([(400, 150), (520.1, 150)], near: [box]), .arrow(from: 7, to: nil))
        guard case .area(.ellipse) = recognize(oval(rx: 40, ry: 20, sweep: 410), near: [box]) else {
            return XCTFail("An overlapping loop inside a box must take precedence")
        }
    }

    func testShortOrIndirectDragsStayPlain() {
        let pin = target(.pin)
        XCTAssertEqual(recognize([(200, 100), (229.9, 100)], near: [pin]), .mark)
        XCTAssertEqual(recognize([(200, 100), (230.1, 100)], near: [pin]), .arrow(from: 7, to: nil))
        for angle in [2.04, 2.06] {
            // A smooth arc with a 100 pt chord crosses the 120 pt travel limit.
            let radius = 50 / sin(angle / 2)
            let ink: [XY] = (0...50).map { step in
                let theta = angle * (Double(step) / 50 - 0.5)
                return (250 + radius * sin(theta), 100 + radius * (cos(theta) - cos(angle / 2)))
            }
            XCTAssertEqual(recognize(ink, near: [pin]), angle < 2.05 ? .arrow(from: 7, to: nil) : .mark)
        }
        XCTAssertEqual(recognize(polyline([(200, 100), (290, 100), (290, 138)]), near: [pin]), .mark)
        XCTAssertEqual(recognize(polyline([(200, 100), (240, 109), (272, 125), (305, 152)]),
                                 near: [pin]), .arrow(from: 7, to: nil))
    }

    func testSeparateStrokesOfDrawingsStayPlainThroughSession() throws {
        let drawings: [(String, [[XY]])] = [
            ("four-sided box", [[(400, 300), (520, 301)], [(521, 303), (520, 380)],
                               [(518, 381), (400, 380)], [(401, 378), (400, 302)]]),
            ("two L strokes", [[(400, 300), (520, 300), (520, 380)],
                               [(402, 302), (400, 380), (518, 381)]]),
            ("T", [[(400, 300), (460, 300)], [(430, 301), (430, 370)]]),
            ("H", [[(400, 300), (400, 370)], [(450, 300), (450, 370)], [(401, 335), (449, 335)]]),
            ("A", [[(430, 300), (400, 370)], [(430, 300), (460, 370)], [(414, 345), (446, 345)]]),
            ("E", [[(400, 300), (400, 370)], [(400, 300), (445, 300)],
                   [(400, 335), (440, 335)], [(400, 370), (445, 370)]]),
            ("X", [[(400, 300), (460, 360)], [(460, 300), (400, 360)]]),
            ("plus", [[(430, 300), (430, 360)], [(400, 330), (460, 330)]])
        ]
        for (name, strokes) in drawings {
            var session = Session()
            let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: frameSize)
            try session.addFrame(frame)
            for (index, stroke) in strokes.enumerated() {
                let length = zip(stroke, stroke.dropFirst()).reduce(0.0) {
                    $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y)
                }
                let samples = polyline(stroke, samplesPerEdge: max(3, Int(length / 3) / (stroke.count - 1)))
                let ink = jitter(samples, seed: UInt64(index + 25), amplitude: 0.45).map(point)
                let time = Double(index)
                let id = try session.beginStroke(at: time, frame: frame.id, firstPoint: ink[0])
                for sample in ink.dropFirst() { session.append(point: sample, to: id) }
                session.endStroke(id: id, at: time + 0.5)
            }
            XCTAssertEqual(session.strokes.map(\.shape), Array(repeating: .mark, count: strokes.count), name)
        }
    }

    func testPlainInkAndArrowShaftsCannotSourceArrows() {
        let underline = target(.mark, ink: [(200, 100), (360, 101)])
        let legacy = target(nil, ink: [(200, 100), (360, 101)])
        let arrow = target(.arrow(from: 1, to: nil), ink: [(320, 140), (550, 240)])
        for mark in [underline, legacy] {
            XCTAssertEqual(recognize([(280, 101), (280, 180)], near: [mark]), .mark)
            XCTAssertEqual(recognize([(363, 102), (395, 156)], near: [mark]), .mark)
        }
        XCTAssertEqual(recognize([(430, 188), (430, 120)], near: [arrow]), .mark)
        XCTAssertEqual(recognize([(555, 246), (650, 247)], near: [arrow]), .mark)

        let destination = target(.area(.rectangle(PointRect(origin: Point(x: 500, y: 200),
                                                            size: Size(width: 100, height: 80)))), id: 8)
        XCTAssertEqual(recognize([(555, 246), (650, 347)], near: [destination, arrow]), .arrow(from: 8, to: nil))
    }

    func testUnderlinesStrikeThroughAndTicksNearShapesStayPlain() {
        let circledWord = oval(rx: 35, ry: 13, sweep: 372)
        let boxInk = polyline([(400, 290), (560, 290), (560, 312), (400, 312), (400, 291)])
        let specimens: [([XY], [[XY]])] = [
            (circledWord, [[(280, 218), (470, 219)], [(235, 218), (470, 219)]]),
            (boxInk, [[(402, 321), (640, 322)], [(402, 332), (640, 333)],
                      [(392, 301), (585, 302)], [(568, 301), (580, 316), (610, 263)]]),
            ([(500, 200)], [[(492, 200), (504, 215), (534, 162)],
                            [(494, 200), (506, 215), (536, 162)]])
        ]
        for (source, strokes) in specimens {
            let shape = recognize(source)
            XCTAssertNotEqual(shape, .mark)
            for (index, stroke) in strokes.enumerated() {
                let ink = jitter(polyline(stroke), seed: UInt64(index + 27), amplitude: 0.35)
                XCTAssertEqual(recognize(ink, near: [target(shape, ink: source)]), .mark, "\(stroke)")
            }
        }
    }

    func testSmallestContainingMarkWinsInEitherDrawingOrder() {
        let circle = target(.area(.ellipse(PointRect(origin: Point(x: 220, y: 130),
                                                       size: Size(width: 60, height: 60)))), id: 1)
        let box = target(.area(.rectangle(PointRect(origin: Point(x: 100, y: 80),
                                                       size: Size(width: 250, height: 180)))), id: 2)
        for marks in [[circle, box], [box, circle]] {
            XCTAssertEqual(recognize([(250, 160), (420, 270)], near: marks), .arrow(from: 1, to: nil))
            XCTAssertEqual(recognize([(282, 160), (420, 270)], near: marks), .arrow(from: 1, to: nil))
            XCTAssertEqual(recognize([(250, 160), (261, 195)], near: marks), .mark)
            XCTAssertEqual(recognize([(250, 160), (310, 195)], near: marks), .arrow(from: 1, to: nil))
        }
    }

    func testNearestOutlineWinsOutsideTwoAdjacentBoxes() {
        let left = target(.area(.rectangle(PointRect(origin: Point(x: 100, y: 80),
                                                     size: Size(width: 100, height: 80)))), id: 1)
        let right = target(.area(.rectangle(PointRect(origin: Point(x: 208, y: 80),
                                                      size: Size(width: 100, height: 80)))), id: 2)
        XCTAssertEqual(recognize([(203, 155), (203, 190)], near: [left, right]), .arrow(from: 1, to: nil))
        XCTAssertEqual(recognize([(205, 155), (205, 190)], near: [right, left]), .arrow(from: 2, to: nil))
    }

    func testSmallerFootprintBreaksAnEqualOutlineDistanceInEitherOrder() {
        let small = target(.area(.rectangle(PointRect(origin: Point(x: 200, y: 100),
                                                        size: Size(width: 60, height: 40)))), id: 1)
        let large = target(.area(.rectangle(PointRect(origin: Point(x: 200, y: 80),
                                                        size: Size(width: 160, height: 80)))), id: 2)
        for marks in [[small, large], [large, small]] {
            XCTAssertEqual(recognize([(205, 120), (130, 120)], near: marks), .arrow(from: 1, to: nil))
        }
    }

    func testPinBadgeHitIncludesRightEdgeAndFlipsNearFrameEdge() {
        let pin = target(.pin, ink: [(200, 100)])
        for start: XY in [(216, 100), (225.9, 109.9)] {
            XCTAssertEqual(recognize([start, (310, 180)], near: [pin]), .arrow(from: 7, to: nil))
        }
        XCTAssertEqual(recognize([(226.1, 100), (310, 180)], near: [pin]), .mark)
        XCTAssertEqual(recognize([(220, 100), (200, 110), (215, 101)], near: [pin]), .mark)
        let edgePin = target(.pin, ink: [(1590, 4)])
        XCTAssertEqual(recognize([(1570, 17), (1450, 80)], near: [edgePin]), .arrow(from: 7, to: nil))
    }

    func testPassingBackThroughEarlyInkClosesTheLoop() {
        for sweep in [332.0, 325, 310, 360, 395, 420, 449, 503] {
            let ink = oval(rx: 40, ry: 40, sweep: sweep)
            if sweep == 310 {
                XCTAssertEqual(recognize(ink), .mark)
            } else {
                guard case .area(.ellipse(let box)) = recognize(ink) else {
                    XCTFail("Expected a tidy circle after sweeping \(sweep) degrees")
                    continue
                }
                XCTAssertEqual(box.size.width, 80, accuracy: 0.4)
                XCTAssertEqual(box.size.height, 80, accuracy: 0.4)
            }
        }
        XCTAssertEqual(recognize(oval(rx: 40, ry: 40, sweep: 507)), .area(.freeform))
    }

    func testLoopOverlapRespectsOnePointFourTurnLimit() {
        let inside = jitter(oval(rx: 40, ry: 40, sweep: 468), seed: 51, amplitude: 0.14)
        let outside = jitter(oval(rx: 40, ry: 40, sweep: 530), seed: 51, amplitude: 0.14)
        assertEllipse(true, for: inside)
        XCTAssertEqual(recognize(outside), .area(.freeform))
    }


    func testSlenderTiltedOvalsTidyAcrossAspectRatios() {
        for tilt in [0.0, 3, 7, 9, -9] {
            for (rx, ry) in [(150.0, 20.0), (20.0, 150)] {
                let ink = jitter(oval(rx: rx, ry: ry, rotation: tilt * .pi / 180), seed: 19, amplitude: 0.3)
                assertEllipse(true, for: ink)
            }
        }
    }


    func testNearlyRoundOvalsTidyAcrossTheFormerTiltLimit() {
        for tilt in [9.0, 12] {
            let ink = jitter(oval(rx: 48, ry: 25, rotation: tilt * .pi / 180), seed: 93, amplitude: 0.15)
            assertEllipse(true, for: ink)
        }
    }

    func testOvalsWithWeakAndClearMajorAxesBothTidy() {
        assertEllipse(true, for: jitter(oval(rx: 31, ry: 26, rotation: 24 * .pi / 180),
                                        seed: 38, amplitude: 0.12))
        assertEllipse(true, for: jitter(oval(rx: 36, ry: 24, rotation: 13 * .pi / 180),
                                         seed: 38, amplitude: 0.12))
    }

    func testClosingSegmentCountsTowardAngularTravel() {
        let gappedCircle = oval(rx: 40, ry: 40, sweep: 335)
        let ink = Array(gappedCircle[...40]) + Array(gappedCircle[17..<40].reversed()) + gappedCircle[18...]
        // The backwards leg adds about 160°. Ink alone stays below 504°.
        // Including the closing edge takes it above that limit.
        XCTAssertEqual(recognize(jitter(ink, seed: 52, amplitude: 0.12)), .area(.freeform))
    }

    func testShortExitHooksDoNotInflateTidiedBounds() {
        for (width, height) in [(120.0, 80.0), (220, 40)] {
            for spur in [6.0, 10.0, 14.0] {
                let path = polyline([(400, 225), (400 + width, 225), (400 + width, 225 + height),
                                     (400, 225 + height), (400, 225 - spur)], samplesPerEdge: 30)
                let ink = jitter(path, seed: 73, amplitude: 0.2)
                guard case .area(.rectangle(let box)) = recognize(ink) else {
                    XCTFail("Expected a rectangle with a \(spur) pt exit hook")
                    continue
                }
                XCTAssertEqual(box.origin.y, 225, accuracy: 2)
                XCTAssertEqual(box.size.height, height, accuracy: 2)
            }
        }
        let loop = oval(rx: 40, ry: 40)
        for spur in [6.0, 10.0, 14.0] {
            let tail = polyline([(340, 200), (340 + spur, 200 - spur / 3)])
            let ink = jitter(loop + tail.dropFirst(), seed: 45, amplitude: 0.2)
            guard case .area(.ellipse(let box)) = recognize(ink) else {
                XCTFail("Expected a circle with a \(spur) pt exit hook")
                continue
            }
            XCTAssertEqual(box.size.width, 80, accuracy: 2)
        }
        let longExit = polyline([(340, 200), (372, 189)])
        // The roughly 34 pt exit strays over 24 pt from the 80 pt loop.
        XCTAssertEqual(recognize(jitter(loop + longExit.dropFirst(), seed: 45, amplitude: 0.2)), .area(.freeform))
    }

    func testNearMissExitAndLeadInHooksUseTheLoopBounds() {
        for miss in [1.5, 3.5] {
            for leadIn in [false, true] {
                var ink = polyline([(400, 225), (520, 225), (520, 305),
                                    (400 - miss, 305), (400 - miss, 213)], samplesPerEdge: 40)
                if leadIn { ink.reverse() }
                guard case .area(.rectangle(let box)) = recognize(ink) else {
                    XCTFail("Expected a box with a near-miss hook, miss=\(miss), leadIn=\(leadIn)")
                    continue
                }
                XCTAssertEqual(box.origin.y, 225, accuracy: 1)
                XCTAssertEqual(box.size.height, 80, accuracy: 1)
            }
        }
    }


    func testClosedLoopTrimsLongLeadInsAndPreservesLongExits() {
        let circle = oval(rx: 40, ry: 40)
        for length in [23.0, 32, 50, 80, 135] {
            let tail = polyline([(340, 200), (340 + length, 200 - length / 3)])
            let stroke = circle + tail.dropFirst()
            let leadIn = recognize(Array(stroke.reversed()))
            if length >= 80 {
                // Including the slope, these tails exceed 23% of the perimeter.
                XCTAssertEqual(leadIn, .area(.freeform), "Keep the \(length) pt lead-in")
            } else if case .area(.ellipse(let bounds)) = leadIn {
                XCTAssertEqual(bounds.size.width, 80, accuracy: 2)
            } else {
                XCTFail("Expected an ellipse with a \(length) pt lead-in, got \(leadIn)")
            }

            let exit = recognize(stroke)
            if length > 23 {
                XCTAssertEqual(exit, .area(.freeform), "Keep the \(length) pt exit")
            } else if case .area(.ellipse(let bounds)) = exit {
                XCTAssertEqual(bounds.size.width, 80, accuracy: 2)
            } else {
                XCTFail("Expected an ellipse with a short exit")
            }
        }
    }

    func testLeadInSeamToleranceScalesWithTheLoop() {
        for radius in [50.0, 75] {
            for reach in [1.2, 5.0] {
                let rim = 300 + radius
                let leadIn = polyline([(rim + reach * radius, 200), (rim, 200)])
                // A five-degree gap scales with the loop. The five-radius
                // lead-in exceeds 23% of the perimeter even with that tight gap.
                assertEllipse(reach < 2, for: leadIn + oval(rx: radius, ry: radius, sweep: 355).dropFirst())
                let widerGap = recognize(leadIn + oval(rx: radius, ry: radius, sweep: 353.5).dropFirst())
                // The wider gap is within the two-end search range, but too wide to trim a distant lead-in.
                XCTAssertEqual(widerGap, reach < 2 ? .area(.freeform) : .mark)
            }
        }
    }

    func testASeamedLoopWithDistantInkAtBothEndsStaysFreeform() {
        let leadIn = polyline([(390, 200), (340, 200)])
        let closed = oval(rx: 40, ry: 40)
        // The loop is 70% of travel, so the two-end seam search can find it.
        let exit = polyline([(340, 200), (340, 140)])
        assertEllipse(true, for: leadIn + closed.dropFirst())
        XCTAssertEqual(recognize(leadIn + closed.dropFirst() + exit.dropFirst()), .area(.freeform))
    }

    func testLeadInTravelIsLimitedTo23PercentOfLoopPerimeter() {
        for radius in [20.0, 40, 60] {
            let circle = oval(rx: radius, ry: radius)
            func stroke(leadIn: Double) -> [XY] {
                [(300 + radius + leadIn, 200)] + circle
            }
            assertEllipse(true, for: stroke(leadIn: 0.21 * 2 * .pi * radius))
            for fraction in [0.25, 0.42, 0.97, 1.03] {
                XCTAssertEqual(recognize(stroke(leadIn: fraction * 2 * .pi * radius)), .area(.freeform))
            }
        }
        let tinyLoop = oval(rx: 11, ry: 11)
        XCTAssertEqual(recognize([(700, 200)] + tinyLoop), .area(.freeform))
    }

    func testLeadInAreaLimitSeparatesABendFromASecondEnclosure() {
        // On a circle the travel limit stops a bend first. A slender oval has
        // more perimeter for its area, so the area limit decides here.
        let loop = oval(rx: 150, ry: 30)
        for areaFraction in [0.10, 0.14] {
            let height = areaFraction * .pi * 150 * 30 / 50
            let leadIn = polyline([(550, 200), (500, 200 + height), (450, 200)])
            let stroke = leadIn + loop.dropFirst()
            if areaFraction < 0.12 {
                assertEllipse(true, for: stroke)
            } else {
                XCTAssertEqual(recognize(stroke), .area(.freeform))
            }
        }
    }

    func testCrossingNearTheRimKeepsAnOtherwiseRoundLoopAsInk() {
        let circle = oval(rx: 70, ry: 70)
        let crossing = polyline([circle[20], circle[31], circle[23], circle[34]])
        let stroke = Array(circle[..<20]) + crossing + Array(circle[35...])
        XCTAssertEqual(recognize(stroke), .area(.freeform))
        XCTAssertEqual(recognize(Array(stroke.reversed())), .area(.freeform))
    }

    func testStrikeAndChordClosedCircleStayInk() {
        for radius in [20.0, 40, 80] {
            let circle = oval(rx: radius, ry: radius)
            let opposite = 300 - radius
            let chord = circle[34] // 127.5° around the circle
            let offCenter = oval(rx: radius, ry: radius, rotation: asin(0.3))
            let strike: XY = (opposite - 2, 200)
            let offCenterStrike: XY = (opposite - 2, offCenter[0].y)
            let strokes = [circle + [strike], circle + [chord], offCenter + [offCenterStrike]]
            for stroke in strokes {
                for ink in [stroke, Array(stroke.reversed())] {
                    XCTAssertEqual(recognize(ink), .area(.freeform), "Radius \(radius), end \(ink.last!)")
                }
            }
        }
    }

    func testReversedLowercaseEStaysInk() {
        let loop = oval(rx: 30, ry: 27, rotation: -.pi / 10, sweep: 325)
        let middleBar = polyline([loop.last!, (273, 194)], samplesPerEdge: 4)
        let stroke = loop + middleBar.dropFirst()
        XCTAssertEqual(recognize(Array(stroke.reversed())), .area(.freeform))
    }

    func testTailCannotCrossTheLoopEvenWithSparseSampling() {
        for radius in [20.0, 40, 60] {
            let circle = oval(rx: radius, ry: radius)
            let start: XY = (300 - radius - 18, 200)
            let opposite: XY = (300 + radius + 18, 200)
            XCTAssertEqual(recognize([start] + circle), .area(.freeform))
            XCTAssertEqual(recognize([start, opposite] + circle), .area(.freeform))
        }
    }

    private func transformedLoop(_ ink: [XY], scale: Double, degrees: Double, seed: UInt64) -> [XY] {
        let angle = degrees * .pi / 180
        let rotated: [XY] = ink.map { point in
            let x = scale * (point.x - 300), y = scale * (point.y - 200)
            return (300 + x * cos(angle) - y * sin(angle), 200 + x * sin(angle) + y * cos(angle))
        }
        return jitter(rotated, seed: seed, amplitude: 0.8)
    }

    func testLoopsStartingInsideNearTheSeamTidyAcrossScaleRotationAndJitter() {
        let circle = oval(rx: 58, ry: 58)
        let ellipse = oval(rx: 64, ry: 54)
        let bentSeam = oval(rx: 64, ry: 54) { angle in
            let fromSeam = abs(angle.remainder(dividingBy: 2 * .pi))
            return 1 - 0.36 * max(0, 1 - fromSeam / 0.65)
        }
        let cases: [(name: String, start: XY, loop: [XY])] = [
            ("radial start", (343, 200), circle),
            ("glancing start", (349, 174), ellipse),
            ("inward bend at the seam", (324, 175), bentSeam)
        ]
        for (name, start, loop) in cases {
            let ink = polyline([start, loop[0]], samplesPerEdge: 4) + loop.dropFirst()
            for scale in [0.5, 0.75, 1, 1.25, 1.5] {
                for degrees in [-52.0, -21, 0, 27, 51, 90] {
                    for seed in [29 as UInt64, 83] {
                        let stroke = transformedLoop(ink, scale: scale, degrees: degrees, seed: seed)
                        guard case .area(.ellipse(let bounds)) = recognize(stroke) else {
                            XCTFail("\(name), scale \(scale), tilt \(degrees), seed \(seed)")
                            continue
                        }
                        XCTAssertEqual(bounds.size.width, stroke.map(\.x).max()! - stroke.map(\.x).min()!, accuracy: 2)
                        XCTAssertEqual(bounds.size.height, stroke.map(\.y).max()! - stroke.map(\.y).min()!, accuracy: 2)
                    }
                }
            }
        }
    }

    func testSmallCirclesWithSeamHooksTidyInBothDirections() {
        for diameter in [24.0, 36, 50, 70] {
            for sweep in [352.0, 360, 368] {
                for degrees in [0.0, 37, 90] {
                    let tilt = degrees * .pi / 180
                    let loop = oval(rx: diameter / 2, ry: diameter / 2, rotation: tilt, sweep: sweep)
                    for hook in [2.0, 3, 4] {
                        for bend in [-60.0, 20] {
                            let angle = tilt + bend * .pi / 180
                            let start: XY = (loop[0].x - hook * cos(angle), loop[0].y - hook * sin(angle))
                            let stroke = jitter([start] + loop, seed: 29, amplitude: 0.4)
                            for ink in [stroke, Array(stroke.reversed())] {
                                guard case .area(.ellipse) = recognize(ink) else {
                                    XCTFail("Diameter \(diameter), hook \(hook), bend \(bend), sweep \(sweep), tilt \(degrees)")
                                    continue
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func testInteriorHooksAtEitherEndNeedAnInteriorEndpointLimitedDepthAndTravel() {
        let loop = oval(rx: 50, ry: 50)  // Rightmost point (350, 200), seam tolerance 5 pt.
        let cases: [(tail: [XY], oval: Bool)] = [
            ([(321, 200)], true), ([(319, 200)], false),                  // 29 and 31 pt depth
            ([(345, 200), (324, 200)], true), ([(345, 200), (320.5, 200)], false), // 47 and 54 pt travel
            ([(348, 200), (336, 200)], false), ([(347, 200), (336, 200)], true)   // 2 and 3 pt inside
        ]
        for (tail, expected) in cases {
            let stroke = tail + loop
            assertEllipse(expected, for: stroke)
            assertEllipse(expected, for: Array(stroke.reversed()))
        }
        let interiorExit = oval(rx: 64, ry: 54) + [(343, 200)]
        for scale in [0.5, 1, 1.5] {
            for tilt in [-52.0, 0, 51, 90] {
                assertEllipse(true, for: transformedLoop(interiorExit, scale: scale, degrees: tilt, seed: 29))
            }
        }
    }

    func testDeepNotchWithAnInteriorHookAtTheSeamKeepsItsInk() {
        let notched = oval(rx: 60, ry: 60) { angle in
            let fromSeam = abs(angle.remainder(dividingBy: 2 * .pi))
            return 1 - 0.78 * max(0, 1 - fromSeam / 0.32)
        }
        let stroke = [(notched[0].x - 8, notched[0].y)] + notched
        for tilt in [0.0, 37, 90] {
            let ink = transformedLoop(stroke, scale: 1, degrees: tilt, seed: 29)
            XCTAssertEqual(recognize(ink), .area(.freeform))
            XCTAssertEqual(recognize(Array(ink.reversed())), .area(.freeform))
        }
    }

    func testGapForAnInteriorHookScalesWithTheOrientedShortSide() {
        // A 200 × 100 pt oval ends about 7.8 or 8.7 pt from its start.
        for (sweep, expected) in [(351.0, true), (350.0, false)] {
            let stroke = [(385.0, 200.0)] + oval(rx: 100, ry: 50, sweep: sweep)
            assertEllipse(expected, for: stroke)
            assertEllipse(expected, for: Array(stroke.reversed()))
        }
    }

    func testShortOverlapsAndInsideBoxCornersTidyInBothDirections() {
        let circle = oval(rx: 60, ry: 60)
        for (degrees, depth) in [(20.0, 9.0), (45, 12)] {
            let end: [XY] = (1...18).map { step in
                let t = Double(step) / 18
                let angle = degrees * t * .pi / 180
                return (300 + (60 - depth * t) * cos(angle), 200 + (60 - depth * t) * sin(angle))
            }
            let stroke = jitter(circle + end, seed: 29, amplitude: 0.4)
            assertEllipse(true, for: stroke)
            assertEllipse(true, for: Array(stroke.reversed()))
        }
        let box = polyline([(300, 200), (460, 200), (460, 300), (300, 300), (300, 200)])
        let cases: [[XY]] = [[(310, 210)] + box, box + [(342, 206)], box + [(342, 194)]]
        for path in cases {
            let stroke = jitter(path, seed: 29, amplitude: 0.4)
            for ink in [stroke, Array(stroke.reversed())] {
                guard case .area(.rectangle(let bounds)) = recognize(ink) else {
                    XCTFail("Expected a box for hook between \(ink[0]) and \(ink.last!)")
                    continue
                }
                XCTAssertEqual(bounds.size.width, 160, accuracy: 2)
                XCTAssertEqual(bounds.size.height, 100, accuracy: 2)
            }
        }
        // A corner-to-corner diagonal returns to the rim. Preserve the ink.
        let struckBox = box + [(460, 300)]
        XCTAssertEqual(recognize(struckBox), .area(.freeform))
        XCTAssertEqual(recognize(Array(struckBox.reversed())), .area(.freeform))
    }

    func testLettersWithLongStemsKeepTheirInk() {
        let p = [(270.0, 310.0)] + oval(rx: 30, ry: 30, rotation: .pi)
        let nine = [(330.0, 310.0)] + oval(rx: 30, ry: 30)
        let d = [(330.0, 110.0)] + oval(rx: 30, ry: 30)
        for stroke in [p, nine, d] {
            XCTAssertEqual(recognize(stroke), .area(.freeform))
            XCTAssertEqual(recognize(Array(stroke.reversed())), .area(.freeform))
        }
    }

    /// A 60 pt bowl that starts at its left side, at (270, 200), and turns up or down first.
    private func bowl(turningUp: Bool) -> [XY] {
        (0...96).map { step in
            let angle = 2 * .pi * Double(step) / 96
            return (300 - 30 * cos(angle), 200 + (turningUp ? -30 : 30) * sin(angle))
        }
    }

    func testLettersDrawnStemFirstKeepTheirStems() {
        for diameters in [0.9, 1.0, 1.25] {
            let stem = 60 * diameters
            let p = polyline([(270, 200 + stem), (270, 200)]) + bowl(turningUp: true).dropFirst()
            let b = polyline([(270, 200 - stem), (270, 200)]) + bowl(turningUp: false).dropFirst()
            // A 6 curves into its bowl along an arc twice the bowl's radius.
            let six = (0...12).map { step -> XY in
                let angle = stem / 60 * Double(12 - step) / 12
                return (330 - 60 * cos(angle), 200 - 60 * sin(angle))
            } + bowl(turningUp: false).dropFirst()
            for (name, letter) in [("p", p), ("b", b), ("6", six)] {
                for scale in [0.75, 1, 1.5] {
                    for degrees in [0.0, 37, 90, 180] {
                        let stroke = transformedLoop(letter, scale: scale, degrees: degrees, seed: 29)
                        for ink in [stroke, Array(stroke.reversed())] {
                            XCTAssertEqual(recognize(ink), .area(.freeform),
                                           "\(name), stem \(diameters) diameters, scale \(scale), tilt \(degrees)")
                        }
                    }
                }
            }
        }
        // A straight lead-in of 0.6 diameters is 19% of the perimeter, like capture-1126 mark 5's.
        let leadIn = polyline([(270, 236), (270, 200)]) + bowl(turningUp: true).dropFirst()
        for scale in [0.75, 1, 1.5] {
            for degrees in [0.0, 37, 90, 180] {
                assertEllipse(true, for: transformedLoop(leadIn, scale: scale, degrees: degrees, seed: 29))
            }
        }
    }

    /// A curl beside the seam at (300 + radius, 200), drawn just before a circle that starts there heading down.
    /// It begins half a radian early, so its last arc runs over its first. It joins the circle smoothly or at a cusp.
    private func curl(diameter: Double, outside: Bool, smooth: Bool = true, radius: Double) -> [XY] {
        let r = diameter / 2
        let center = 300 + radius + (outside ? r : -r)
        return (0...48).map { step in
            let angle = (2 * .pi + 0.5) * Double(48 - step) / 48
            return (center + (outside ? -r : r) * cos(angle), 200 + (smooth ? -r : r) * sin(angle))
        }
    }

    func testASecondLoopAtTheSeamKeepsItsInk() {
        for radius in [60.0, 100, 150] {
            for diameter in [24.0, 40] {
                for (outside, smooth) in [(true, true), (true, false), (false, true), (false, false)] {
                    let stroke = curl(diameter: diameter, outside: outside, smooth: smooth, radius: radius)
                        + oval(rx: radius, ry: radius).dropFirst()
                    for degrees in [0.0, 37, 90] {
                        let ink = transformedLoop(stroke, scale: 1, degrees: degrees, seed: 29)
                        for points in [ink, Array(ink.reversed())] {
                            XCTAssertEqual(recognize(points), .area(.freeform),
                                           "\(diameter) pt curl \(outside ? "outside" : "inside") a \(2 * radius) pt circle, smooth \(smooth), tilt \(degrees)")
                        }
                    }
                }
            }
        }
        // A curl about 8 pt across at pen-down is still stray ink.
        for radius in [100.0, 150] {
            let stroke = curl(diameter: 8, outside: true, radius: radius) + oval(rx: radius, ry: radius).dropFirst()
            for degrees in [0.0, 37, 90] {
                let ink = transformedLoop(stroke, scale: 1, degrees: degrees, seed: 29)
                assertEllipse(true, for: ink)
                assertEllipse(true, for: Array(ink.reversed()))
            }
        }
    }

    /// The second-loop rule is local, so a small loop keeps its ink however long the outline is.
    func testASmallSecondLoopKeepsItsInkBesideALargeOutline() {
        let size = Size(width: 3000, height: 3000)
        func loops(radius: Double, outside: Bool, segments: Int) -> [XY] {
            let big = (0...segments).map { step -> XY in
                let angle = 2 * .pi * Double(step) / Double(segments)
                return (1500 + radius * cos(angle), 1500 + radius * sin(angle))
            }
            // A 9 pt radius loop tangent to the circle at its right-hand seam, continuing its direction.
            let center = 1500 + radius + (outside ? 9 : -9)
            let small = (1...80).map { step -> XY in
                let angle = 2 * .pi * Double(step) / 80
                return outside ? (center - 9 * cos(angle), 1500 + 9 * sin(angle))
                    : (center + 9 * cos(angle), 1500 - 9 * sin(angle))
            }
            return big + small
        }
        for (radius, segments) in [(350.0, 400), (700, 800), (1200, 1400)] {
            for outside in [true, false] {
                let ink = loops(radius: radius, outside: outside, segments: segments)
                for (points, order) in [(ink, "drawn last"), (Array(ink.reversed()), "drawn first")] {
                    let shape = ShapeRecognizer.recognize(
                        points: points.map { NormalizedPoint(x: $0.x / size.width, y: $0.y / size.height) },
                        frameSize: size, existingMarks: [])
                    XCTAssertEqual(shape, .area(.freeform), "\(radius) pt circle, loop \(outside ? "outside" : "inside") \(order)")
                }
            }
            // Without the small loop the circle still tidies.
            let circle = Array(loops(radius: radius, outside: true, segments: segments).dropLast(80))
            guard case .area(.ellipse) = ShapeRecognizer.recognize(
                points: circle.map { NormalizedPoint(x: $0.x / size.width, y: $0.y / size.height) },
                frameSize: size, existingMarks: []) else { return XCTFail("\(radius) pt circle alone") }
        }
    }

    /// Ink that doubles back within a few points at every sample would make the 1 pt check visit
    /// hundreds of edges per sample. It falls back to the 512 samples v11 used, with the same result.
    func testInkThatKeepsDoublingBackUsesTheCoarseSecondLoopCheck() {
        let size = Size(width: 3000, height: 3000)
        let zigzag = (0..<10_000).map { index -> NormalizedPoint in
            let angle = 2 * .pi * Double(index) / 9_999
            let radius = 300.0 + (index.isMultiple(of: 2) ? 3 : -3)
            return NormalizedPoint(x: (1500 + radius * cos(angle)) / size.width,
                                   y: (1500 + radius * sin(angle)) / size.height)
        }
        guard case .area(.ellipse) = ShapeRecognizer.recognize(points: zigzag, frameSize: size, existingMarks: [])
        else { return XCTFail("Expected the v11 oval") }
    }

    /// A circle that runs on past its start. Over the overshoot its radius changes by `drift` times the radius.
    private func overshoot(radius: Double, degrees: Double, drift: Double) -> [XY] {
        let sweep = (360 + degrees) * .pi / 180
        return (0...120).map { step in
            let angle = sweep * Double(step) / 120
            let r = radius * (1 + drift * max(0, angle - 2 * .pi) / (degrees * .pi / 180))
            return (300 + r * cos(angle), 200 + r * sin(angle))
        }
    }

    func testOvershootsTidyOnlyWhileTheyFollowTheRimAtEitherEnd() {
        for radius in [30.0, 60] {
            for degrees in [80.0, 90, 110, 135] {
                for tilt in [0.0, 37, 90] {
                    for seed in [29 as UInt64, 83] {
                        let rim = transformedLoop(overshoot(radius: radius, degrees: degrees, drift: 0),
                                                  scale: 1, degrees: tilt, seed: seed)
                        assertEllipse(true, for: rim)
                        assertEllipse(true, for: Array(rim.reversed()))
                        for drift in [-0.25, 0.25] {
                            let stray = transformedLoop(overshoot(radius: radius, degrees: degrees, drift: drift),
                                                        scale: 1, degrees: tilt, seed: seed)
                            let description = "\(degrees)° overshoot drifting \(drift), radius \(radius), tilt \(tilt)"
                            XCTAssertEqual(recognize(stray), .area(.freeform), description)
                            XCTAssertEqual(recognize(Array(stray.reversed())), .area(.freeform), description)
                        }
                    }
                }
            }
            // Past 1.4 turns the loop keeps its ink in either direction.
            let long = transformedLoop(overshoot(radius: radius, degrees: 150, drift: 0), scale: 1, degrees: 0, seed: 29)
            XCTAssertEqual(recognize(long), .area(.freeform))
            XCTAssertEqual(recognize(Array(long.reversed())), .area(.freeform))
        }
    }

    func testInteriorHookAllowanceKeepsStrikesAndDistantDentsAsInk() {
        let ellipse = oval(rx: 64, ry: 54)
        let dented = oval(rx: 64, ry: 54) { angle in
            1 - 0.38 * max(0, 1 - abs(angle - .pi / 2) / 0.24)
        }
        let cases: [(name: String, ink: [XY])] = [
            ("deep start", [(322, 200)] + ellipse),
            ("rim-to-rim chord", [ellipse[34]] + ellipse),
            ("strike after closing", ellipse + [(232, 200)]),
            ("deep exit", ellipse + [(322, 200)]),
            ("dent away from the seam", [(343, 200)] + dented)
        ]
        for (name, ink) in cases {
            for scale in [0.5, 1, 1.5] {
                for degrees in [-52.0, 0, 51, 90] {
                    let stroke = transformedLoop(ink, scale: scale, degrees: degrees, seed: 29)
                    XCTAssertEqual(recognize(stroke), .area(.freeform), "\(name), scale \(scale), tilt \(degrees)")
                }
            }
        }
    }

    func testRoundContoursTidyAcrossScaleRotationAndJitter() {
        let looseCircle = oval(rx: 55, ry: 52, sweep: 345) { 1 + 0.08 * cos(3 * $0) + 0.04 * sin(5 * $0) }
        let looseEllipse = oval(rx: 95, ry: 37, rotation: .pi / 7, sweep: 347) {
            1 + 0.07 * sin(3 * $0) - 0.07 * cos(4 * $0)
        }
        let asymmetric = (0...96).map { step -> XY in
            let t = 2 * .pi * Double(step) / 96
            let x = 66 * (cos(t) + 0.16 * cos(2 * t))
            let y = 47 * (sin(t) + 0.14 * sin(2 * t))
            return (300 + x, 200 + y)
        }
        let roundedTriangle = oval(rx: 65, ry: 60) { 1 + 0.13 * cos(3 * $0) }
        let shallowDent = oval(rx: 66, ry: 54) { t in
            1 - 0.20 * max(0, 1 - abs(t - .pi / 2) / 0.24)
        }
        for (name, ink) in [("loose circle", looseCircle), ("loose ellipse", looseEllipse),
                            ("asymmetric loop", asymmetric), ("rounded triangle", roundedTriangle),
                            ("shallow dent", shallowDent)] {
            for scale in [0.5, 0.75, 1, 1.25, 1.5] {
                for degrees in [-52.0, -21, 0, 27, 51, 90] {
                    for seed in [29 as UInt64, 83] {
                        let stroke = transformedLoop(ink, scale: scale, degrees: degrees, seed: seed)
                        guard case .area(.ellipse(let bounds)) = recognize(stroke) else {
                            XCTFail("\(name), scale \(scale), tilt \(degrees), seed \(seed)")
                            continue
                        }
                        XCTAssertEqual(bounds.size.width, stroke.map(\.x).max()! - stroke.map(\.x).min()!, accuracy: 2)
                        XCTAssertEqual(bounds.size.height, stroke.map(\.y).max()! - stroke.map(\.y).min()!, accuracy: 2)
                    }
                }
            }
        }
    }

    func testHeartsFlatSidesAndDentsStayInkAcrossScaleRotationAndJitter() {
        let heart = (0...96).map { step -> XY in
            let t = 2 * .pi * Double(step) / 96
            let x = 16 * pow(sin(t), 3)
            let y = 13 * cos(t) - 5 * cos(2 * t) - 2 * cos(3 * t) - cos(4 * t)
            return (300 + 3.8 * x, 200 + 3.8 * y)
        }
        let halfDisc = oval(rx: 65, ry: 65, sweep: 180)
        let dShape = oval(rx: 63, ry: 50, rotation: -.pi / 2, sweep: 180)
        let dent = oval(rx: 66, ry: 54) { t in
            1 - 0.38 * max(0, 1 - abs(t - .pi / 2) / 0.24)
        }
        for (name, contour) in [("heart", heart), ("half-disc", halfDisc), ("D-shape", dShape), ("dent", dent)] {
            let ink = hypot(contour.last!.x - contour[0].x, contour.last!.y - contour[0].y) > 1
                ? contour + polyline([contour.last!, contour[0]]).dropFirst() : contour
            for scale in [0.5, 0.75, 1, 1.25, 1.5] {
                for degrees in [-52.0, -21, 0, 27, 51, 90] {
                    for seed in [29 as UInt64, 83] {
                        let stroke = transformedLoop(ink, scale: scale, degrees: degrees, seed: seed)
                        XCTAssertEqual(recognize(stroke), .area(.freeform),
                                       "\(name), scale \(scale), tilt \(degrees), seed \(seed)")
                    }
                }
            }
        }
    }

    func testHeartStartedInsideItsCleftStaysInk() {
        let heart = (0...96).map { step -> XY in
            let t = 2 * .pi * Double(step) / 96
            let x = 16 * pow(sin(t), 3)
            let y = 13 * cos(t) - 5 * cos(2 * t) - 2 * cos(3 * t) - cos(4 * t)
            return (300 + 3.8 * x, 200 + 3.8 * y)
        }
        // The cleft is at heart[0]; the interior lies towards smaller y.
        for depth in [6.0, 10, 16] {
            let ink = polyline([(heart[0].x, heart[0].y - depth), heart[0]]) + heart.dropFirst()
            for scale in [0.75, 1, 1.25] {
                for degrees in [-21.0, 0, 27, 90] {
                    for seed in [29 as UInt64, 83] {
                        let stroke = transformedLoop(ink, scale: scale, degrees: degrees, seed: seed)
                        XCTAssertEqual(recognize(stroke), .area(.freeform),
                                       "depth \(depth), scale \(scale), tilt \(degrees), seed \(seed)")
                    }
                }
            }
        }
    }

    func testOutlineGivesTheSameAnswersAsAScanOfEveryEdge() {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double(state >> 11) / Double(1 << 53)
        }
        let ring = (0..<1_500).map { index -> Point in
            let angle = 2 * .pi * Double(index) / 1_500
            return Point(x: 300 + 80 * cos(angle) + random() - 0.5, y: 200 + 60 * sin(angle) + random() - 0.5)
        }
        var walk = [Point(x: 0, y: 0)]
        for _ in 0..<800 {
            let last = walk[walk.count - 1]
            walk.append(Point(x: last.x + 6 * random() - 3, y: last.y + 6 * random() - 3))
        }
        let triangle = [Point(x: 0, y: 0), Point(x: 500, y: 3), Point(x: 250, y: 400), Point(x: 0, y: 0)]
        let flat = [Point(x: 10, y: 50), Point(x: 90, y: 50), Point(x: 40, y: 50)]
        // Chords across a circle are too long for the grid, so every query checks them.
        let chords = (0..<400).map { index -> Point in
            let angle = 2.39996 * Double(index)
            return Point(x: 300 + 150 * cos(angle), y: 200 + 150 * sin(angle))
        }
        let ringWithJumps = ring[..<700] + chords[..<5] + ring[700...] + [ring[0]]
        for path in [ring + [ring[0]], walk, triangle, flat, [Point(x: 5, y: 5)], chords + [chords[0]], Array(ringWithJumps)] {
            let outline = ShapeRecognizer.Outline(path)
            let xs = path.map(\.x), ys = path.map(\.y)
            // Vertices and edge midpoints sit exactly on the path. Other points fall around it.
            var queries = stride(from: 0, to: path.count - 1, by: max(1, path.count / 100)).flatMap { index in
                [path[index], Point(x: (path[index].x + path[index + 1].x) / 2, y: (path[index].y + path[index + 1].y) / 2)]
            }
            for _ in 0..<300 {
                queries.append(Point(x: xs.min()! - 40 + random() * (xs.max()! - xs.min()! + 80),
                                     y: ys.min()! - 40 + random() * (ys.max()! - ys.min()! + 80)))
            }
            for point in queries {
                let gap = ShapeRecognizer.nearestGap(to: point, on: path)
                XCTAssertTrue(outline.isWithin(gap, of: point), "\(point)")
                XCTAssertFalse(outline.isWithin(gap.nextDown, of: point), "\(point)")
                for limit in [0.5, 4, 30] {
                    XCTAssertEqual(outline.isWithin(limit, of: point), gap <= limit, "\(point), limit \(limit)")
                }
                XCTAssertEqual(outline.contains(point), ShapeRecognizer.contains(point, polygon: path), "\(point)")
            }
        }
    }

    func testDenseStrokesRecognizeInNearLinearTime() {
        // A circle that runs 45° past its start checks a tail at pen-down or pen-up against the whole loop.
        func stroke(_ count: Int) -> [NormalizedPoint] {
            (0..<count).map { index in
                let angle = 2.25 * .pi * Double(index) / Double(count - 1)
                return point((300 + 150 * cos(angle), 200 + 120 * sin(angle)))
            }
        }
        func seconds(_ count: Int) -> Double {
            let forward = stroke(count), reversed = Array(forward.reversed())
            var best = Double.infinity
            for _ in 0..<3 {
                let start = DispatchTime.now().uptimeNanoseconds
                for points in [forward, reversed] {
                    guard case .area(.ellipse) = ShapeRecognizer.recognize(points: points, frameSize: frameSize,
                                                                         existingMarks: []) else {
                        XCTFail("Expected an oval from \(count) points")
                        return 0
                    }
                }
                best = min(best, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
            }
            return best
        }
        // Eight times the points should take about eight times as long. Comparing every pair takes 64 times.
        let small = seconds(1_000), large = seconds(8_000)
        XCTAssertLessThan(large, 20 * small, "8,000 points took \(large) s; 1,000 points took \(small) s")
    }

    func testSlenderOvalUsesFrameBoundsAfterTilt() {
        for (rx, ry) in [(150.0, 20.0), (20.0, 150.0)] {
            let ink = oval(rx: rx, ry: ry, rotation: 5.5 * .pi / 180)
            guard case .area(.ellipse(let bounds)) = recognize(ink) else { return XCTFail("Expected an oval") }
            XCTAssertEqual(bounds.size.width, ink.map(\.x).max()! - ink.map(\.x).min()!, accuracy: 0.01)
            XCTAssertEqual(bounds.size.height, ink.map(\.y).max()! - ink.map(\.y).min()!, accuracy: 0.01)
        }
    }

    func testArrowTipCannotEndInsideItsSourcePinBadge() {
        let pin = target(.pin, ink: [(200, 100)])
        // A direct 32 pt drag clears the dot by >12 pt but ends on its badge.
        XCTAssertEqual(recognize([(196, 100), (226, 110)], near: [pin]), .mark)
        XCTAssertEqual(recognize([(196, 100), (227, 111)], near: [pin]), .arrow(from: 7, to: nil))
    }

    func testPinBadgeStartDoesNotNeedOutwardGainFromTheDot() {
        let pin = target(.pin, ink: [(200, 100)])
        // Starts on the badge, crosses above the dot and gains less than half
        // the chord in distance from it. Badge starts are source hits.
        XCTAssertEqual(recognize([(225, 109), (190, 73)], near: [pin]), .arrow(from: 7, to: nil))
    }

    func testSlenderRetracesAndScribbleOutsStayPlain() {
        let ink: [[XY]] = [
            [(200, 100), (300, 105), (200, 110), (300, 115), (200, 120)],
            [(200, 100), (350, 102), (200, 104)]
        ]
        for stroke in ink {
            XCTAssertEqual(recognize(polyline(stroke)), .mark)
            XCTAssertEqual(recognize(polyline(Array(stroke.reversed()))), .mark)
        }
    }

    func testConcaveLoopsOpenArcAndTwoTurnSpiralStayUntidied() {
        let ell = polyline([(100, 100), (230, 100), (230, 135), (135, 135),
                            (135, 230), (100, 230), (100, 100)])
        let vertices = (0..<10).map { index -> XY in
            let angle = Double(index) * .pi / 5
            let radius = index.isMultiple(of: 2) ? 60.0 : 25.0
            return (350 + radius * cos(angle), 150 + radius * sin(angle))
        }
        let star = polyline(vertices + [vertices[0]])
        for ink in [ell, star] {
            XCTAssertEqual(recognize(ink), .area(.freeform))
        }

        // The missing chord is 40% of the circular bounds' diagonal.
        let missingAngle = 2 * asin(0.4 * sqrt(2.0)) * 180 / .pi
        XCTAssertEqual(recognize(oval(rx: 60, ry: 60, sweep: 360 - missingAngle)), .mark)
        let spiral = oval(rx: 80, ry: 80, sweep: 720) { 1 - 0.55 * $0 / (4 * .pi) }
        switch recognize(spiral) {
        case .mark, .area(.freeform): break
        default: XCTFail("A two-turn spiral should retain its ink")
        }
    }

    func testKidneyAndDentedLoopKeepTheirInk() {
        let kidney = (0...96).map { step -> XY in
            let angle = Double(step) * 2 * Double.pi / 96
            let y = sin(angle)
            let radius = 45 - 60 * max(0, y)
            return (300 + 80 * cos(angle), 200 + y * radius)
        }
        let dent = oval(rx: 70, ry: 65) { angle in
            let distanceFromDent = abs(angle - Double.pi / 2)
            let dentDepth = max(0, 1 - distanceFromDent / (Double.pi / 10))
            return 1 - 0.55 * dentDepth
        }
        XCTAssertEqual(recognize(kidney), .area(.freeform))
        XCTAssertEqual(recognize(dent), .area(.freeform))
    }

    private func draw(_ ink: [XY], in session: inout Session, frame: Frame, at time: Double) throws -> MarkID {
        let points = ink.map { NormalizedPoint(x: $0.x / frame.boundsInPoints.width, y: $0.y / frame.boundsInPoints.height) }
        let id = try session.beginStroke(at: time, frame: frame.id, firstPoint: points[0])
        for sample in points.dropFirst() { session.append(point: sample, to: id) }
        session.endStroke(id: id, at: time + 0.5)
        return id
    }

    private func shaftSession() throws -> (Session, Frame, MarkID) {
        var session = Session()
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: frameSize)
        try session.addFrame(frame)
        let shaft = try draw([(400, 300), (550, 300)], in: &session, frame: frame, at: 0)
        return (session, frame, shaft)
    }

    func testBowedThinBoxesTidyAtEightToTwelveTimesTheirHeight() {
        var tidy = 0
        for seed in 1...64 {
            let height = 16.0
            let bow = 1.5 + 4 * Double(seed - 1) / 63
            let width = (height + 2 * bow) * (8 + 4 * Double(seed - 1) / 63)
            let vertices: [XY] = [(100, 120), (100 + width, 120), (100 + width, 120 + height),
                                  (100, 120 + height), (100, 120)]
            let outline = polyline(vertices, samplesPerEdge: 32).enumerated().map { index, point -> XY in
                let edge = index / 32
                let wave = bow * sin(.pi * Double(index % 32) / 32)
                return (point.x, point.y + (edge == 0 ? -wave : edge == 2 ? wave : 0))
            }
            let ink = jitter(outline, seed: UInt64(seed), amplitude: 0.2)
            guard case .area(.rectangle(let box)) = recognize(ink) else { continue }
            tidy += 1
            let xs = ink.map(\.x), ys = ink.map(\.y)
            XCTAssertEqual(box.size.width, xs.max()! - xs.min()!, accuracy: 0.001)
            XCTAssertEqual(box.size.height, ys.max()! - ys.min()!, accuracy: 0.001)
        }
        XCTAssertEqual(tidy, 64, "Bowed thin boxes tidied: \(tidy)/64")
    }

    func testThinOvalAndUnderlineDoNotBecomeBoxes() {
        for ratio in [8.0, 10, 12] {
            assertEllipse(true, for: oval(rx: 8 * ratio, ry: 8))
            let underline: [XY] = (0...64).map { step in
                let t = Double(step) / 64
                return (100 + 16 * ratio * t, 120 + 5 * sin(.pi * t))
            }
            XCTAssertEqual(recognize(underline), .mark)
        }
    }

    func testSeparatedBarbPairsFormAHead() throws {
        let (original, frame, shaft) = try shaftSession()
        var absorbed = 0
        for seed in 1...64 {
            var session = original
            let gap = 4 + 9 * Double(seed - 1) / 63
            let first = jitter([(550 - gap, 298), (527 - gap, 284)], seed: UInt64(seed), amplitude: 0.4)
            let second = jitter([(530 - gap, 315), (550 - gap, 302)], seed: UInt64(seed), amplitude: 0.4)
            _ = try draw(first, in: &session, frame: frame, at: 1)
            _ = try draw(second, in: &session, frame: frame, at: 2)
            if session.liveMarks.map(\.id) == [shaft], session.strokes.suffix(2).allSatisfy({ $0.absorbedInto == shaft }) {
                absorbed += 1
            }
        }
        XCTAssertEqual(absorbed, 64, "Two-barb heads absorbed: \(absorbed)/64")
    }

    func testStrayDashesNearTipStaySeparate() throws {
        let (original, frame, shaft) = try shaftSession()
        let first: [XY] = [(540, 298), (518, 284)]
        for (second, at): ([XY], Double) in [
            ([(540, 296), (517, 282)], 2), // Same side.
            ([(540, 302), (563, 317)], 2), // Opens forward.
            ([(540, 302), (530, 310)], 2), // Much shorter.
            ([(540, 302), (518, 316)], 4.51) // Too late.
        ] {
            var session = original
            let dash = try draw(first, in: &session, frame: frame, at: 1)
            XCTAssertEqual(session.liveMarks.map(\.id), [shaft, dash])
            let next = try draw(second, in: &session, frame: frame, at: at)
            XCTAssertEqual(session.liveMarks.map(\.id), [shaft, dash, next])
        }
        var session = original
        _ = try draw([(550, 300), (528, 287)], in: &session, frame: frame, at: 1)
        let dash = try draw([(550, 299), (526, 285)], in: &session, frame: frame, at: 2)
        XCTAssertEqual(session.liveMarks.map(\.id), [shaft, dash])
    }

    func testSecondStrokeFromSameStartStaysSeparate() throws {
        let (original, frame, shaft) = try shaftSession()
        var separate = 0
        for seed in 1...64 {
            var session = original
            let angle = (15 + 55 * Double(seed - 1) / 63) * .pi / 180
            let leg = jitter([(400, 300), (400 + 24 * cos(angle), 300 - 24 * sin(angle))],
                             seed: UInt64(seed), amplitude: 0.4)
            let second = try draw(leg, in: &session, frame: frame, at: 1)
            if session.liveMarks.map(\.id) == [shaft, second], session.strokes[0].shape == .mark {
                separate += 1
            }
        }
        XCTAssertEqual(separate, 64, "Second strokes kept separate: \(separate)/64")
    }


    func testDetachedTicksKeepTheirNumberNearEitherShaftEnd() throws {
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: Size(width: 1000, height: 800))
        let vertical: [XY] = [(400, 150), (400, 300)]
        let horizontal: [XY] = [(200, 400), (400, 400)]
        let rightTick: [XY] = [(416, 300), (445, 327), (492, 278)]
        let cases: [(shaft: [XY], tick: [XY])] = [
            (vertical, rightTick),
            (vertical, [(330, 300), (352, 322), (392, 282)]),
            (Array(vertical.reversed()), rightTick),
            (horizontal, [(412, 398), (428, 414), (462, 376)]),
            (horizontal, [(380, 372), (392, 386), (420, 352)])
        ]
        for (index, fixture) in cases.enumerated() {
            var original = Session()
            try original.addFrame(frame)
            let shaft = try draw(fixture.shaft, in: &original, frame: frame, at: 0)
            for samples in [1, 4, 8, 16, 32] {
                for amplitude in [0.0, 0.25, 0.5, 1.0] {
                    let clean = polyline(fixture.tick, samplesPerEdge: samples)
                    var separate = 0
                    for seed in 1...(amplitude == 0 ? 1 : 64) {
                        var session = original
                        let tick = try draw(jitter(clean, seed: UInt64(seed), amplitude: amplitude),
                                            in: &session, frame: frame, at: 1)
                        if session.liveMarks.map(\.id) == [shaft, tick], session.liveMarks[0].shape == .mark,
                           session.liveMarks[1].shape == .mark {
                            separate += 1
                        }
                    }
                    XCTAssertEqual(separate, amplitude == 0 ? 1 : 64,
                                   "Case \(index), \(samples) samples per arm, ±\(amplitude) pt jitter")
                }
            }
        }
    }

    func testUndoOfDetachedTickKeepsPinAndLinkedShaft() throws {
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: Size(width: 1000, height: 800))
        var session = Session()
        try session.addFrame(frame)
        let pin = try draw([(400, 150)], in: &session, frame: frame, at: 0)
        let shaft = try draw([(400, 150), (400, 300)], in: &session, frame: frame, at: 1)
        let before = session.liveMarks
        let path = polyline([(416, 300), (445, 327), (492, 278)], samplesPerEdge: 32)
        let tick = try draw(jitter(path, seed: 2, amplitude: 1), in: &session, frame: frame, at: 2)
        XCTAssertEqual(session.liveMarks.map(\.id), [pin, shaft, tick])
        XCTAssertEqual(session.nextMarkNumber, 4)
        session.undoLatestMark(in: [frame.id])
        XCTAssertEqual(session.liveMarks, before)
        XCTAssertEqual(session.nextMarkNumber, 4, "Undo reserves the tick's number")
    }

    func testFollowUpVAbsorbsWithUpToOnePointOfSampleJitter() throws {
        let (original, frame, shaft) = try shaftSession()
        let clean = polyline([(530, 286), (550, 300), (530, 314)], samplesPerEdge: 16)
        for amplitude in [0.5, 1.0] {
            var absorbed = 0
            for seed in 1...64 {
                var session = original
                _ = try draw(jitter(clean, seed: UInt64(seed), amplitude: amplitude),
                             in: &session, frame: frame, at: 1)
                if session.liveMarks.map(\.id) == [shaft] { absorbed += 1 }
            }
            XCTAssertEqual(absorbed, 64, "Jittered heads absorbed at ±\(amplitude) pt per axis: \(absorbed)/64")
        }
    }

    func testRecordedVAbsorbsWithUpToOnePointOfSampleJitter() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "capture-a", withExtension: "json",
                                                  subdirectory: "live-round3"))
        let capture = try JSONDecoder().decode(StrokeRecording.self, from: Data(contentsOf: url))
        let recordedShaft = capture.strokes[4]
        let recordedHead = capture.strokes[5]
        let frame = Frame(id: recordedShaft.frameID, displayID: 1, boundsInPoints: recordedShaft.frameSize)
        var original = Session()
        try original.addFrame(frame)
        let shaft = try draw(recordedShaft.points.map { ($0.x, $0.y) }, in: &original, frame: frame, at: 0)
        let clean: [XY] = recordedHead.points.map { ($0.x, $0.y) }
        for amplitude in [0.5, 1.0] {
            var absorbed = 0
            for seed in 1...64 {
                var session = original
                _ = try draw(jitter(clean, seed: UInt64(seed), amplitude: amplitude),
                             in: &session, frame: frame, at: 1)
                if session.liveMarks.map(\.id) == [shaft] { absorbed += 1 }
            }
            XCTAssertEqual(absorbed, 64, "Recorded V absorbed at ±\(amplitude) pt per axis: \(absorbed)/64")
        }
    }

    func testStartLookBackRequiresAHeadOrTargetAndIsDirectionalAndBounded() {
        let source = target(.area(.rectangle(PointRect(origin: Point(x: 100, y: 100),
                                                       size: Size(width: 100, height: 80)))), id: 1)
        let destination = target(.pin, id: 2, ink: [(540, 140)])
        XCTAssertEqual(recognize([(230, 140), (540, 140)], near: [source, destination]), .arrow(from: 1, to: 2))
        XCTAssertEqual(recognize([(230, 140), (540, 140), (518, 126)], near: [source]), .arrow(from: 1, to: nil))
        XCTAssertEqual(recognize([(230, 140), (540, 140)], near: [source]), .mark)
        XCTAssertEqual(recognize([(241, 140), (540, 140)], near: [source, destination]), .arrow(from: nil, to: 2))
        XCTAssertEqual(recognize([(230, 90), (540, 90), (518, 76)], near: [source]), .arrow(from: nil, to: nil))
        XCTAssertEqual(recognize([(225, 140), (350, 140), (330, 126)], near: [source]), .arrow(from: nil, to: nil))
    }

    func testUndoRemovesAllHeadsAndRestoresShaft() throws {
        var (session, frame, shaft) = try shaftSession()
        _ = try draw([(550, 300), (528, 286)], in: &session, frame: frame, at: 1)
        _ = try draw([(529, 315), (550, 300)], in: &session, frame: frame, at: 2)
        XCTAssertEqual(session.strokes.suffix(2).map(\.absorbedInto), [shaft, shaft])
        session.undoLatestMark(in: [frame.id])
        XCTAssertEqual(session.liveMarks.map(\.id), [shaft])
        XCTAssertEqual(session.strokes[0].shape, .mark)
        XCTAssertTrue(session.strokes.suffix(2).allSatisfy(\.isDeleted))
        session.undoLatestMark(in: [frame.id])
        XCTAssertTrue(session.liveMarks.isEmpty)
    }

    func testStartVReversesShaftAndUndoRestoresItsDirection() throws {
        var (session, frame, shaft) = try shaftSession()
        _ = try draw([(420, 286), (400, 300), (420, 314)], in: &session, frame: frame, at: 1)
        XCTAssertEqual(session.liveMarks.map(\.id), [shaft])
        XCTAssertEqual(session.liveMarks.first?.shaftReversed, true)
        session.undoLatestMark(in: [frame.id])
        XCTAssertEqual(session.liveMarks.first?.shape, .mark)
        XCTAssertNil(session.liveMarks.first?.shaftReversed)
    }

    func testMultiHeadUndoRemovesAlreadyLinkedShaftWhenHeadsChangedNothing() throws {
        var session = Session()
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: frameSize)
        try session.addFrame(frame)
        let pin = try draw([(400, 300)], in: &session, frame: frame, at: 0)
        let shaft = try draw([(400, 300), (550, 300)], in: &session, frame: frame, at: 1)
        _ = try draw([(550, 300), (528, 286)], in: &session, frame: frame, at: 2)
        _ = try draw([(529, 315), (550, 300)], in: &session, frame: frame, at: 3)
        let head: [XY] = [(530, 286), (550, 300), (530, 314)]
        _ = try draw(head, in: &session, frame: frame, at: 4)
        XCTAssertEqual(session.liveMarks.last?.shape, .arrow(from: pin, to: nil))
        XCTAssertEqual(session.strokes.suffix(3).map(\.absorbedInto), [shaft, shaft, shaft])
        session.undoLatestMark(in: [frame.id])
        XCTAssertEqual(session.liveMarks.map(\.id), [pin])
        XCTAssertTrue(session.strokes.suffix(4).allSatisfy(\.isDeleted))
    }

    func testRedrawnVUsesHeadUndoTimeOnTheSameShaft() throws {
        var (session, frame, shaft) = try shaftSession()
        let head: [XY] = [(530, 286), (550, 300), (530, 314)]
        let headID = try draw(head, in: &session, frame: frame, at: 1)
        session.undoLatestMark(in: [frame.id], at: 10)
        XCTAssertEqual(session.liveMarks.first?.shape, .mark)
        let restored = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(session))
        XCTAssertEqual(session, restored)

        for time in [9.0, 10, 13, 13.01] {
            session = restored
            let redraw = try draw(head, in: &session, frame: frame, at: time)
            XCTAssertEqual(redraw, headID)
            if (10...13).contains(time) {
                XCTAssertEqual(session.liveMarks.map(\.id), [shaft])
                XCTAssertEqual(session.liveMarks.first?.shape, .arrow(from: nil, to: nil))
            } else {
                XCTAssertEqual(session.liveMarks.map(\.id), [shaft, redraw])
            }
        }
    }

    func testRedrawnVUsesMonotonicUndoTimeForAnUntimedCaller() throws {
        var (session, frame, shaft) = try shaftSession()
        let head: [XY] = [(530, 286), (550, 300), (530, 314)]
        let headID = try draw(head, in: &session, frame: frame, at: 1)
        session.undoLatestMark(in: [frame.id])
        XCTAssertEqual(session.liveMarks.first?.shape, .mark)
        let redraw = try draw(head, in: &session, frame: frame, at: 10)
        XCTAssertEqual(redraw, headID)
        XCTAssertEqual(session.liveMarks.map(\.id), [shaft])
    }

    func testArrowCanPointAtOrBetweenMarks() {
        let left = target(.area(.rectangle(PointRect(origin: Point(x: 100, y: 100),
                                                     size: Size(width: 100, height: 80)))), id: 1)
        let right = target(.area(.rectangle(PointRect(origin: Point(x: 350, y: 100),
                                                      size: Size(width: 100, height: 80)))), id: 2)
        let marks = [left, right]
        XCTAssertEqual(recognize([(280, 140), (330.1, 140)], near: marks), .arrow(from: nil, to: 2))
        XCTAssertEqual(recognize([(280, 140), (329.9, 140)], near: marks), .mark)
        XCTAssertEqual(recognize([(219.9, 140), (330.1, 140)], near: marks), .arrow(from: 1, to: 2))
        XCTAssertEqual(recognize([(330.1, 140), (219.9, 140)], near: marks), .arrow(from: 2, to: 1))
        XCTAssertEqual(recognize([(120, 190), (180, 190)], near: marks), .mark)
    }

    func testSeparateHeadPromotesAndUndoRestoresPlainShaftAfterReload() throws {
        var session = Session()
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: frameSize)
        try session.addFrame(frame)
        func draw(_ ink: [XY], at time: Double) throws -> MarkID {
            let id = try session.beginStroke(at: time, frame: frame.id, firstPoint: point(ink[0]))
            for sample in ink.dropFirst() { session.append(point: point(sample), to: id) }
            session.endStroke(id: id, at: time + 0.5)
            return id
        }
        let shaft = try draw([(400, 300), (550, 300)], at: 0)
        let original = session
        let head = [(530.0, 286.0), (550.0, 300.0), (530.0, 314.0)]
        for (ink, time) in [(head, 3.51), (head.map { ($0.0 + 45, $0.1) }, 1),
                            ([(515.0, 235.0), (550.0, 300.0), (515.0, 365.0)], 1),
                            ([(570.0, 286.0), (550.0, 300.0), (570.0, 314.0)], 1)] {
            _ = try draw(ink, at: time)
            XCTAssertEqual(session.liveMarks.count, 2)
            XCTAssertEqual(session.strokes[0].shape, .mark)
            session = original
        }
        let absorbed = try draw(head, at: 3.5)
        XCTAssertEqual(session.liveMarks.map(\.id), [shaft])
        XCTAssertEqual(session.liveMarks.first?.shape, .arrow(from: nil, to: nil))
        XCTAssertEqual(session.strokes.last?.absorbedInto, shaft)
        XCTAssertLessThan(try XCTUnwrap(session.strokes.last?.id.rawValue), 0)
        XCTAssertEqual(session.strokes.last?.points, head.map(point))
        let aligner = Aligner.place(words: [], strokes: session.strokes)
        XCTAssertEqual(TranscriptRenderer.render(tokens: aligner), "[1]")

        var reloaded = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(session))
        reloaded.undoLatestMark(in: [frame.id])
        XCTAssertEqual(reloaded.liveMarks.map(\.id), [shaft])
        XCTAssertEqual(reloaded.liveMarks.first?.shape, .mark)
        XCTAssertTrue(reloaded.strokes.last?.isDeleted == true)
        XCTAssertEqual(reloaded.nextMarkNumber, absorbed.rawValue)
        reloaded.undoLatestMark(in: [frame.id])
        XCTAssertTrue(reloaded.liveMarks.isEmpty)
    }

    func testTightEndHookMakesAnUnlinkedArrowAndKeepsRawInk() throws {
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: frameSize)
        var session = Session()
        try session.addFrame(frame)
        let ink = [(100.0, 100.0), (230, 100), (217, 88), (222, 99)].map(point)
        let id = try session.beginStroke(at: 0, frame: frame.id, firstPoint: ink[0])
        for sample in ink.dropFirst() { session.append(point: sample, to: id) }
        session.endStroke(id: id, at: 1)
        let arrow = try XCTUnwrap(session.liveMarks.first)
        XCTAssertEqual(arrow.shape, .arrow(from: nil, to: nil))
        XCTAssertEqual(arrow.points, ink)
        XCTAssertEqual(Array(arrow.renderedPoints), Array(ink.prefix(2)))
    }

    func testTwoBarbsAtShaftStartReverseArrowAndReuseNumber() throws {
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: frameSize)
        var session = Session()
        try session.addFrame(frame)
        func draw(_ ink: [XY], at time: Double) throws -> MarkID {
            let id = try session.beginStroke(at: time, frame: frame.id, firstPoint: point(ink[0]))
            for sample in ink.dropFirst() { session.append(point: point(sample), to: id) }
            session.endStroke(id: id, at: time + 0.5)
            return id
        }

        let pin = try draw([(300, 300)], at: 0)
        let shaft = try draw([(300, 300), (500, 300)], at: 1)
        XCTAssertEqual(session.liveMarks.last?.shape, .arrow(from: pin, to: nil))
        let first = try draw([(300, 300), (322, 288)], at: 3)
        XCTAssertEqual(session.liveMarks.map(\.id), [pin, shaft, first])
        XCTAssertEqual(session.liveMarks[1].shape, .arrow(from: pin, to: nil))
        let second = try draw([(322, 312), (300, 300)], at: 5.5)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(session.liveMarks.map(\.id), [pin, shaft])
        XCTAssertEqual(session.liveMarks.last?.shape, .arrow(from: nil, to: pin))
        XCTAssertEqual(session.liveMarks.last?.shaftReversed, true)
        XCTAssertEqual(session.strokes.suffix(2).map(\.absorbedInto), [shaft, shaft])
        let afterPair = session
        let next = try draw([(700, 500)], at: 7)
        XCTAssertEqual(next, first)
        XCTAssertEqual(Set(session.strokes.map(\.id)).count, 5)

        var reloaded = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(afterPair))
        let arrow = try XCTUnwrap(reloaded.liveMarks.last)
        let record = StrokeRecording.Record(stroke: arrow, frame: frame)
        XCTAssertEqual(record.shaftReversed, true)
        XCTAssertEqual(try XCTUnwrap(record.shaftEnd).x, 300, accuracy: 0.01)
        reloaded.undoLatestMark(in: [frame.id])
        XCTAssertEqual(reloaded.liveMarks.last?.shape, .arrow(from: pin, to: nil))
        XCTAssertNil(reloaded.liveMarks.last?.shaftReversed)
        XCTAssertTrue(reloaded.strokes.suffix(2).allSatisfy(\.isDeleted))
    }

    func testAbsorbedNumberCanBeReusedAfterAnOverlappingPenDown() throws {
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: frameSize)
        var session = Session()
        try session.addFrame(frame)
        let shaft = try session.beginStroke(at: 0, frame: frame.id, firstPoint: point((300, 300)))
        session.append(point: point((500, 300)), to: shaft)
        session.endStroke(id: shaft, at: 1)
        let head = try session.beginStroke(at: 2, frame: frame.id, firstPoint: point((480, 285)))
        let other = try session.beginStroke(at: 2.5, frame: frame.id, firstPoint: point((700, 500)))
        session.append(point: point((500, 300)), to: head)
        session.append(point: point((480, 315)), to: head)
        session.endStroke(id: head, at: 3)
        session.endStroke(id: other, at: 3.5)
        XCTAssertEqual(session.liveMarks.map(\.id), [shaft, other])

        var reloaded = try JSONDecoder().decode(Session.self, from: JSONEncoder().encode(session))
        XCTAssertEqual(reloaded.nextMarkNumber, head.rawValue)
        let reclaimed = try reloaded.beginStroke(at: 4, frame: frame.id, firstPoint: point((700, 550)))
        XCTAssertEqual(reclaimed, head)
        XCTAssertEqual(reloaded.nextMarkNumber, other.rawValue + 1)
    }

    func testLaterPinsRelinkOnlyFreeEndsInTheirFrame() throws {
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: frameSize)
        let other = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: frameSize)
        var session = Session()
        try session.addFrame(frame)
        try session.addFrame(other)
        func draw(_ ink: [XY], in frame: Frame, at time: Double) throws -> MarkID {
            let id = try session.beginStroke(at: time, frame: frame.id, firstPoint: point(ink[0]))
            for sample in ink.dropFirst() { session.append(point: point(sample), to: id) }
            session.endStroke(id: id, at: time + 0.5)
            return id
        }

        let arrow = try draw([(300, 300), (500, 300), (480, 285)], in: frame, at: 0)
        XCTAssertEqual(session.liveMarks.first?.shape, .arrow(from: nil, to: nil))
        _ = try draw([(540, 300)], in: other, at: 1)
        XCTAssertEqual(session.liveMarks.first?.shape, .arrow(from: nil, to: nil))
        let from = try draw([(300, 300)], in: frame, at: 2)
        let to = try draw([(540, 300)], in: frame, at: 3)
        _ = try draw([(501, 300)], in: frame, at: 4)
        XCTAssertEqual(session.liveMarks.first?.id, arrow)
        XCTAssertEqual(session.liveMarks.first?.shape, .arrow(from: from, to: to))
    }

    func testFullHeadKeepsLinkAndShortFlickStaysPlain() {
        let pin = target(.pin)
        let full: [XY] = [(200, 100), (350, 100), (324, 85), (350, 100), (324, 115)]
        XCTAssertEqual(recognize(polyline(full), near: [pin]), .arrow(from: 7, to: nil))
        XCTAssertEqual(recognize(polyline([(200, 100), (400, 100), (391, 97)])), .mark)
    }

    func testInvalidOrEmptyInkStaysPlain() {
        XCTAssertEqual(recognize([]), .mark)
        XCTAssertEqual(recognize([(200, 100), (.infinity, 102)]), .mark)
        XCTAssertEqual(ShapeRecognizer.recognize(points: [point((200, 100))],
                                                frameSize: Size(width: 0, height: 400), existingMarks: []), .mark)
    }

    // Fable re-check N1: tip look-ahead must not turn a plain underline into an arrow.
    func testPlainLineEndingShortOfABoxStaysALine() {
        let box = target(.area(.rectangle(PointRect(origin: Point(x: 400, y: 280), size: Size(width: 100, height: 60)))),
                         id: 1, ink: [(400, 280)])
        for gap in [25.0, 40, 60] {
            XCTAssertEqual(recognize(polyline([(100, 310), (400 - gap, 310)]), near: [box]), .mark, "gap \(gap)")
        }
    }

    // Fable re-check N2: an arrow whose target was undone links to the redrawn target.
    func testArrowRelinksToARedrawnTargetAfterUndo() throws {
        let frame = Frame(id: Frame.ID(), displayID: 1, boundsInPoints: frameSize)
        var session = Session()
        try session.addFrame(frame)
        func draw(_ ink: [XY], at time: Double) throws -> MarkID {
            let id = try session.beginStroke(at: time, frame: frame.id, firstPoint: point(ink[0]))
            for sample in ink.dropFirst() { session.append(point: point(sample), to: id) }
            session.endStroke(id: id, at: time + 0.5)
            return id
        }
        let pin = try draw([(100, 200)], at: 0)
        let shaft = try draw(polyline([(100, 200), (240, 200)]), at: 1)
        let circle = try draw(oval(rx: 25, ry: 25), at: 5)
        XCTAssertEqual(session.liveMarks.first { $0.id == shaft }?.shape, .arrow(from: pin, to: circle))
        session.undoLatestMark(in: [frame.id])
        let redrawn = try draw(oval(rx: 25, ry: 25), at: 9)
        XCTAssertEqual(session.liveMarks.first { $0.id == shaft }?.shape, .arrow(from: pin, to: redrawn))
    }
}
