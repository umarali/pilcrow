import Foundation

/// Classifies completed ink without changing its recorded points.
public enum ShapeRecognizer {
    public static let version = "d28-forgiving-v12"
    private static let arrowMargin = 20.0
    private static let straightnessLimit = 1.2
    private static let minimumShaftLength = 30.0
    private static let maximumEndGapFraction = 0.28
    private static let maximumTrimFraction = 0.4
    private static let maximumLeadInFraction = 0.23
    private static let loopSamples = 160
    private static let bendWindow = 10.0

    struct Recognition {
        var shape: MarkShape
        var shaftPointCount: Int? = nil
    }

    /// Supply marks from this frame in drawing order. That order breaks ties between hits.
    public static func recognize(points: [NormalizedPoint], frameSize: Size, existingMarks: [Stroke]) -> MarkShape {
        classify(points: points, frameSize: frameSize, existingMarks: existingMarks).shape
    }

    static func classify(points: [NormalizedPoint], frameSize: Size, existingMarks: [Stroke]) -> Recognition {
        guard let ink = framePoints(points, size: frameSize) else { return Recognition(shape: .mark) }
        return classify(framePoints: ink, frameSize: frameSize, existingMarks: existingMarks)
    }

    // Replay uses stored frame points directly, without a divide/multiply round trip.
    static func classify(framePoints ink: [Point], frameSize: Size, existingMarks: [Stroke]) -> Recognition {
        guard frameSize.width.isFinite, frameSize.width > 0,
              frameSize.height.isFinite, frameSize.height > 0,
              ink.allSatisfy({ $0.x.isFinite && $0.y.isFinite }),
              let first = ink.first else { return Recognition(shape: .mark) }
        let box = bounds(of: ink, first: first)
        let diagonal = hypot(box.size.width, box.size.height)
        guard diagonal.isFinite else { return Recognition(shape: .mark) }
        if diagonal <= 6 { return Recognition(shape: .pin) }

        let offsets = pathOffsets(ink)
        guard let length = offsets.last, length.isFinite else { return Recognition(shape: .mark) }
        let canEncloseArea = min(box.size.width, box.size.height) >= 3 && length >= 16
        if canEncloseArea {
            let endGap = distance(first, ink[ink.count - 1])
            // A nearly closed outline often fits as drawn. Preserve its full
            // bounds and search for a tighter join only to recover a miss.
            let nearlyClosed = endGap <= 3.5
            let untrimmed = nearlyClosed ? recognizeArea(ink, offsets: offsets, interval: nil) : nil
            if let untrimmed, untrimmed != .freeform { return Recognition(shape: .area(untrimmed)) }
            let interval = closedInterval(in: ink, offsets: offsets, length: length, box: box, endGap: endGap)
            let area: MarkShape.Area?
            if nearlyClosed && interval == nil {
                area = untrimmed
            } else {
                area = recognizeArea(ink, offsets: offsets, interval: interval) ?? untrimmed
            }
            // Offset ends can miss the ordinary end-to-end closure gate even
            // when the part between them is a single tight oval.
            if area == .freeform || (interval == nil && area == nil && endGap > maximumEndGapFraction * diagonal) {
                let span = min(box.size.width, box.size.height)
                if span >= 12, endGap > trimSeamTolerance(shortSide: span), endGap <= 0.6 * span {
                    // If the ordinary search found a join, keep that same circuit.
                    // An interval with stray ink at both ends cannot qualify here.
                    if interval == nil || interval?.upperBound == length,
                       let oval = ovalWithOffsetEnds(ink, span: span, matching: interval?.lowerBound) {
                        return Recognition(shape: .area(oval))
                    }
                    if interval == nil || interval?.lowerBound == 0,
                       let oval = ovalWithOffsetEnds(Array(ink.reversed()), span: span,
                                                     matching: interval.map { length - $0.upperBound }) {
                        return Recognition(shape: .area(oval))
                    }
                }
            }
            if let area { return Recognition(shape: .area(area)) }
        }

        let bend = firstSharpBend(in: ink, offsets: offsets)
        let head = hookTip(in: ink, offsets: offsets, length: length, firstBend: bend)
        // A tiny loop at the end of a hook should not swallow a headed arrow.
        if head == nil, canEncloseArea,
           let interval = loopWithLongTail(in: ink, offsets: offsets, length: length),
           let area = recognizeArea(ink, offsets: offsets, interval: interval, fromLongTailSearch: true) {
            return Recognition(shape: .area(area))
        }

        let tipIndex = head ?? ink.count - 1
        guard isShaft(from: first, to: ink[tipIndex], length: offsets[tipIndex]),
              head != nil || bend == nil else { return Recognition(shape: .mark) }
        let shape = arrow(in: ink, offsets: offsets, tipIndex: tipIndex,
                          near: existingMarks, size: frameSize, hasHead: head != nil)
        if case .arrow = shape {
            return Recognition(shape: shape, shaftPointCount: head.map { $0 + 1 })
        }
        return Recognition(shape: .mark)
    }

    private static func recognizeArea(_ original: [Point], offsets: [Double],
                                      interval: ClosedRange<Double>?, fromLongTailSearch: Bool = false,
                                      allowForgivingOval: Bool = true) -> MarkShape.Area? {
        let loop = interval.map { clip(original, offsets: offsets, to: $0) } ?? original
        let loopBox = bounds(of: loop, first: loop[0])
        let shortSide = min(loopBox.size.width, loopBox.size.height)
        let diagonal = hypot(loopBox.size.width, loopBox.size.height)
        let gap = distance(loop[0], loop[loop.count - 1])
        let loopOffsets = pathOffsets(loop)
        guard shortSide >= 3, let loopLength = loopOffsets.last, loopLength >= 16,
              gap <= maximumEndGapFraction * diagonal else { return nil }
        if gap > 0.55 * shortSide, isMissingSide(loop, offsets: loopOffsets, length: loopLength, span: shortSide) {
            return nil
        }

        let closed = loop + [loop[0]]
        let closedOffsets = loopOffsets + [loopLength + gap]
        let perimeter = loopLength + gap
        guard perimeter.isFinite else { return nil }
        let sampleCount = Int(min(1024, max(Double(loopSamples), 6 * (perimeter / shortSide))))
        let samples = Array(resample(closed, offsets: closedOffsets, length: perimeter,
                                     count: sampleCount).dropLast())
        let center = Point(x: loopBox.origin.x + loopBox.size.width / 2,
                           y: loopBox.origin.y + loopBox.size.height / 2)
        let tilt = ellipseTilt(samples, in: loopBox)
        let cosine = cos(tilt), sine = sin(tilt)
        let oriented = loop.map { point in
            let x = point.x - center.x, y = point.y - center.y
            return Point(x: x * cosine + y * sine, y: y * cosine - x * sine)
        }
        let orientedBox = bounds(of: oriented, first: oriented[0])
        let orientedShortSide = min(orientedBox.size.width, orientedBox.size.height)
        let scale = max(loopBox.size.width, loopBox.size.height)
        let frameArea = loopBox.size.width / scale * (loopBox.size.height / scale)
        let orientedArea = orientedBox.size.width / scale * (orientedBox.size.height / scale)
        let useOrientedBox = orientedBox.isValid && orientedArea < frameArea
        guard enclosesArea(useOrientedBox ? oriented : loop, box: useOrientedBox ? orientedBox : loopBox) else { return nil }

        guard shortSide >= 12 else { return fromLongTailSearch ? nil : .freeform }
        // A second loop drawn beside the first keeps its ink, whether it was trimmed or retained.
        guard !closesSecondLoop(original, offsets: offsets, maximumTravel: 0.5 * perimeter) else { return .freeform }
        let relative = loop.map { Point(x: ($0.x - center.x) / scale, y: ($0.y - center.y) / scale) }
        let loopArea = area(relative)
        var overlap = 0.0
        var seamDentAllowance = 0.0
        if let interval, let length = offsets.last {
            let seamLimit = trimSeamTolerance(shortSide: shortSide)
            let leadInMargin = max(14, 0.3 * shortSide)
            let rim = Outline(closed)
            let exitLength = length - interval.upperBound
            let leadIn = clip(original, offsets: offsets, to: 0...interval.lowerBound)
            let exit = clip(original, offsets: offsets, to: interval.upperBound...length)
            // Judge both ends alike. Ink that follows the rim draws the same loop again. Ink that
            // leaves it can stay within the lead-in margin for a fifth of the perimeter. Only
            // pen-down ink can reach farther, as the pen travels to where the loop starts. Capture-1126
            // mark 5 travels 19% of its perimeter that way; the stem of a p, b or 6 travels 25% or more.
            // Measure the perimeter around the hull, which a wobbly rim does not lengthen.
            let rimHull = convexHull(loop)
            let rimLength = pathOffsets(rimHull + rimHull.prefix(1)).last ?? perimeter
            var distantLeadIn = false
            for (tail, travel, atPenDown) in [(leadIn, interval.lowerBound, true), (exit, exitLength, false)] {
                guard tail.contains(where: { !rim.isWithin(seamLimit, of: $0) }) else { continue }
                // Compare travel as well as area. A long straight underline has no
                // area, and a curl can have little signed area if it doubles back.
                let relativeTail = tail.map { Point(x: ($0.x - center.x) / scale, y: ($0.y - center.y) / scale) }
                guard area(convexHull(relativeTail)) <= 0.12 * loopArea else { return .freeform }
                if tail.allSatisfy({ rim.isWithin(leadInMargin, of: $0) }) {
                    guard travel <= 0.20 * rimLength else { return .freeform }
                } else {
                    guard atPenDown, travel <= maximumLeadInFraction * rimLength else { return .freeform }
                    distantLeadIn = true
                }
            }
            // Treat an interior hook alike at pen-down and pen-up. A chord
            // returning to the rim has no interior endpoint to qualify it.
            for (tail, travel, endpoint) in [(leadIn, interval.lowerBound, original[0]),
                                             (exit, exitLength, original[original.count - 1])] {
                guard cutsInterior(tail, of: rim, tolerance: seamLimit) else { continue }
                let localDepth = 0.3 * orientedShortSide
                guard gap <= max(4, 0.08 * orientedShortSide), travel <= 0.5 * orientedShortSide,
                      rim.contains(endpoint), !rim.isWithin(0.5 * seamLimit, of: endpoint),
                      !cutsInterior(tail, of: rim, tolerance: localDepth) else { return .freeform }
                seamDentAllowance = localDepth / scale
            }
            overlap = exitLength
            if distantLeadIn {
                guard gap <= seamLimit else { return .freeform }
                if !fromLongTailSearch,
                   hookTip(in: original, offsets: offsets, length: length,
                           firstBend: firstSharpBend(in: original, offsets: offsets)) != nil {
                    return .freeform
                }
            } else {
                overlap += interval.lowerBound
            }
        }

        let windsAroundFrameCenter = windsOnce(closed, original: original, around: center)
        let hull = convexHull(relative)
        let hullArea = area(hull)
        guard hullArea > 0 else { return .freeform }
        let hullCoverage = loopArea / hullArea
        let hullOutline = hull + hull.prefix(1)
        let hullPerimeter = pathOffsets(hullOutline).last ?? 0
        // Four times area over perimeter is the diameter of a circle and
        // scales with the width of a narrow oval, independent of its tilt.
        let hullDiameter = 4 * hullArea / hullPerimeter
        let seam = interpolate(loop[0], loop[loop.count - 1], fraction: 0.5)
        let dentLimit = 0.13 * hullDiameter
        let window = max(2, Int((0.16 * shortSide / perimeter * Double(sampleCount)).rounded()))
        let turns = localTurns(samples, window: window)
        let corners = cornerIndices(turns, window: window, minimumAngle: 52)
        if windsAroundFrameCenter, hullCoverage >= 0.8 {
            let boxCorners = corners.count == 3 ? cornerIndices(turns, window: window, minimumAngle: 42) : corners
            if (4...5).contains(boxCorners.count),
               hasStraightRuns(samples, ink: loop, corners: boxCorners, span: shortSide) {
                return .rectangle(loopBox)
            }
            if corners.count == 3, hasStraightRuns(samples, ink: loop, corners: corners, span: shortSide) {
                return .freeform
            }
            if corners.count <= 3 {
                let fit = fittedOutline(oriented, in: orientedBox, displayedBounds: loopBox)
                if fit != .freeform {
                    return preservingOvalContour(in: fit, ink: relative, hull: hullOutline, dentLimit: dentLimit,
                                                 samples: samples, seam: seam, diameter: hullDiameter * scale,
                                                 seamDentAllowance: seamDentAllowance)
                }
            }
        }

        // Allow a looser fit only for a tightly closed, mostly convex
        // contour with curvature spread around a single simple circuit.
        // A loop that needed the interior hook allowance must pass the usual
        // fit: combining both relaxations turns a heart started in its cleft
        // into an oval.
        guard allowForgivingOval, seamDentAllowance == 0,
              overlap <= maximumTrimFraction * perimeter,
              gap <= 0.08 * orientedShortSide,
              hullCoverage >= 0.88, corners.count <= 3 else { return .freeform }
        let curvatureWindow = max(2, Int((0.16 * hullDiameter * scale / perimeter * Double(sampleCount)).rounded()))
        let curvedSamples = localTurns(samples, window: curvatureWindow).count { $0 >= 8 * .pi / 180 }
        guard Double(curvedSamples) >= 0.66 * Double(samples.count) else { return .freeform }

        return preservingOvalContour(
            in: fittedOutline(oriented, in: orientedBox, displayedBounds: loopBox, forgivingOval: true),
            ink: relative, hull: hullOutline, dentLimit: dentLimit, samples: samples, seam: seam, diameter: hullDiameter * scale,
            seamDentAllowance: 0)
    }

    /// The pen can pass its starting edge with a little space between the two runs.
    /// Remove only a short, straight overlap and ask the ordinary fit about the rest.
    private static func ovalWithOffsetEnds(_ ink: [Point], span: Double, matching priorJoin: Double?) -> MarkShape.Area? {
        let offsets = pathOffsets(ink)
        let last = ink[ink.count - 1]
        let length = offsets[offsets.count - 1]
        let budget = min(0.55 * span, 0.15 * length)
        var join = 0.0
        var separation = distance(ink[0], last)
        for i in 1..<ink.count {
            if offsets[i - 1] >= budget { break }
            let fraction = projection(of: last, onto: ink[i - 1], to: ink[i])
            let offset = offsets[i - 1] + fraction * (offsets[i] - offsets[i - 1])
            let gap = distance(last, interpolate(ink[i - 1], ink[i], fraction: fraction))
            if offset <= budget, gap < separation {
                separation = gap
                join = offset
            }
        }
        let tolerance = trimSeamTolerance(shortSide: span)
        if let priorJoin, abs(join - priorJoin) > tolerance { return nil }
        guard separation > tolerance, separation <= 0.20 * span,
              join >= 2 * separation else { return nil }
        var edge = 0
        let contact = sample(ink, offsets: offsets, at: join, edge: &edge)
        let beforeEnd = sample(ink, offsets: offsets, at: length - separation, edge: &edge)
        let direction = Point(x: last.x + contact.x - ink[0].x, y: last.y + contact.y - ink[0].y)
        let prefixEnd = offsets.firstIndex(where: { $0 >= join }) ?? ink.count
        let chord = [ink[0], contact]
        // A wobble before the pointer leaves its first 2 pt adds travel without
        // advancing along the edge. Discount at most 3 pt of this backtracking.
        let start = ink[..<prefixEnd].prefix { distance(ink[0], $0) <= 2 }
        let backtracking = start.indices.last.map { offsets[$0] - distance(ink[0], ink[$0]) } ?? 0
        let straightTravel = join - min(3, max(0, backtracking))
        guard distance(ink[0], contact) >= 0.9 * straightTravel,
              ink[..<prefixEnd].allSatisfy({ nearestGap(to: $0, on: chord) <= tolerance }),
              distance(beforeEnd, last) >= 0.9 * separation,
              turn(from: beforeEnd, through: last, to: direction) <= .pi / 4 else { return nil }
        let circuit = clip(ink, offsets: offsets, to: join...length)
        // The overlap is limited by the short side. Sampling it every half
        // tolerance also bounds the number of point-in-polygon checks on dense ink.
        let prefix = resample(ink, offsets: offsets, length: join, count: Int(ceil(2 * join / tolerance)))
        let polygon = circuit + [contact]
        guard !prefix.contains(where: { contains($0, polygon: polygon) && nearestGap(to: $0, on: polygon) > tolerance })
        else { return nil }
        let fit = recognizeArea(circuit, offsets: pathOffsets(circuit), interval: nil, allowForgivingOval: false)
        guard case .ellipse = fit else { return nil }
        return fit
    }

    private static func trimSeamTolerance(shortSide: Double) -> Double {
        max(4, 0.05 * shortSide)
    }

    private static func cutsInterior(_ tail: [Point], of rim: Outline, tolerance: Double) -> Bool {
        let offsets = pathOffsets(tail)
        guard let length = offsets.last, length > 0 else { return false }
        // Interpolate sparse tails as well as checking the ink samples.
        let count = Int(min(1024, ceil(length / tolerance)))
        let samples = resample(tail, offsets: offsets, length: length, count: count)
        return (tail + samples).contains { point in
            rim.contains(point) && !rim.isWithin(tolerance, of: point)
        }
    }

    /// Whether the ink comes back within 4 pt of its own path around a second loop at least
    /// 12 pt across and shorter than `maximumTravel`. A loop's width here is four times its
    /// area over its travel, so a hairpin or retraced ink does not count.
    private static func closesSecondLoop(_ ink: [Point], offsets: [Double], maximumTravel: Double) -> Bool {
        // A circle encloses the most area for its travel.
        guard let length = offsets.last, length >= 12 * .pi, maximumTravel >= 12 * .pi else { return false }
        // Intervals of about 1 pt, so a small loop beside a long outline is judged as it is on its
        // own. The cap is 65,536 intervals, 65,537 points including both ends, so past 65,536 pt
        // of travel the intervals widen. Up to 512 intervals this is the whole check.
        let count = Int(min(65_536, ceil(length)))
        guard count > 512 else {
            return returnsAroundSecondLoop(ink, offsets: offsets, length: length, count: count,
                                           maximumTravel: maximumTravel, budget: .max) ?? false
        }
        // Ordinary ink visits at most a few nearby edges per sample. Ink that keeps doubling back
        // within a few points visits hundreds, so past the budget use 512 intervals, as v11 did.
        if let found = returnsAroundSecondLoop(ink, offsets: offsets, length: length, count: count,
                                               maximumTravel: maximumTravel, budget: min(16 * count, 131_072)) {
            return found
        }
        return returnsAroundSecondLoop(ink, offsets: offsets, length: length, count: 512,
                                       maximumTravel: maximumTravel, budget: .max) ?? false
    }

    /// Checks the stroke at `count` even intervals, `count + 1` points including both ends.
    /// Returns nil after visiting `budget` nearby edges.
    private static func returnsAroundSecondLoop(_ ink: [Point], offsets: [Double], length: Double, count: Int,
                                                maximumTravel: Double, budget: Int) -> Bool? {
        let step = length / Double(count)
        let origin = ink[0]
        let samples = resample(ink, offsets: offsets, length: length, count: count).map {
            Point(x: $0.x - origin.x, y: $0.y - origin.y)
        }
        // Running shoelace sums give the area of any stretch closed by its chord.
        var sums = [0.0]
        sums.reserveCapacity(samples.count)
        for (a, b) in zip(samples, samples.dropFirst()) {
            sums.append(sums[sums.count - 1] + a.x * b.y - b.x * a.y)
        }
        // Bucket earlier samples so each sample meets only the edges that start near it. Every
        // sample lies within `length` of the origin and a cell is wider than one step, so cell
        // coordinates stay within ±`count` and pack into one key.
        let size = 4 + step
        func key(_ point: Point) -> Int {
            CellLists.key(column: Int((point.x / size).rounded(.down)), row: Int((point.y / size).rounded(.down)))
        }
        // Travel past an edge is at most twice the samples' path distance from it, so an edge
        // fewer than 6π / step samples back cannot close a 12π loop. Add each edge only after that.
        let delay = max(1, Int(6 * .pi / step) - 1)
        var buckets = CellLists(count: samples.count)
        var visits = 0
        for end in samples.indices.dropFirst(1 + delay) {
            buckets.insert(end - 1 - delay, at: key(samples[end - 1 - delay]))
            let point = samples[end]
            let home = key(point)
            for dy in -1...1 {
                for dx in -1...1 {
                    var start = buckets.first(at: home + CellLists.key(column: dx, row: dy))
                    while start >= 0 {
                        defer { start = buckets.next(after: start) }
                        visits += 1
                        if visits > budget { return nil }
                        let a = samples[start], b = samples[start + 1]
                        let travel = Double(end - start - 1) * step + distance(point, b)
                        guard travel >= 12 * .pi, travel <= maximumTravel,
                              distance(point, interpolate(a, b, fraction: projection(of: point, onto: a, to: b))) <= 4
                        else { continue }
                        let enclosed = abs(sums[end] - sums[start + 1] + point.x * b.y - b.x * point.y) / 2
                        if 4 * enclosed >= 12 * travel { return true }
                    }
                }
            }
        }
        return false
    }

    /// Linked lists of sample indices keyed by grid cell, in an open-addressed table sized for
    /// one cell per sample. Hashing a small integer key is much cheaper than a `Dictionary` lookup.
    private struct CellLists {
        private var keys: [Int]
        private var heads: [Int]
        private var links: [Int]
        private let shift: Int
        private let mask: Int

        init(count: Int) {
            var bits = 4
            while 1 << bits < 2 * count { bits += 1 }
            keys = Array(repeating: .min, count: 1 << bits)
            heads = Array(repeating: -1, count: 1 << bits)
            links = Array(repeating: -1, count: count)
            shift = 64 - bits
            mask = (1 << bits) - 1
        }

        /// Columns and rows within ±2^17 have distinct keys.
        static func key(column: Int, row: Int) -> Int { row << 18 + column }

        private func slot(_ key: Int) -> Int {
            var slot = Int(truncatingIfNeeded: (UInt(bitPattern: key) &* 0x9E37_79B9_7F4A_7C15) >> UInt(shift))
            while keys[slot] != key, keys[slot] != .min { slot = (slot + 1) & mask }
            return slot
        }

        mutating func insert(_ item: Int, at key: Int) {
            let slot = slot(key)
            keys[slot] = key
            links[item] = heads[slot]
            heads[slot] = item
        }

        /// The most recent item in the cell, or -1.
        func first(at key: Int) -> Int { heads[slot(key)] }
        func next(after item: Int) -> Int { links[item] }
    }

    private static func isSimpleCircuit(_ ink: [Point]) -> Bool {
        let next = Array(ink.dropFirst()) + [ink[0]]
        var headings: [Double] = []
        for (a, b) in zip(ink, next) {
            guard a != b else { return false }
            headings.append(atan2(b.y - a.y, b.x - a.x))
        }
        let fullTurn = 2 * Double.pi
        let rotation = zip(headings, headings.dropFirst() + [headings[0]]).reduce(0.0) { sum, pair in
            sum + (pair.1 - pair.0).remainder(dividingBy: fullTurn)
        }
        guard abs(abs(rotation) - fullTurn) < 1e-6 else { return false }
        for i in 0..<(ink.count - 2) {
            let end = i == 0 ? ink.count - 1 : ink.count
            for j in (i + 2)..<end {
                if segmentsIntersect(ink[i], next[i], ink[j], next[j]) { return false }
            }
        }
        return true
    }

    private static func segmentsIntersect(_ a: Point, _ b: Point, _ c: Point, _ d: Point) -> Bool {
        guard max(a.x, b.x) >= min(c.x, d.x), max(c.x, d.x) >= min(a.x, b.x),
              max(a.y, b.y) >= min(c.y, d.y), max(c.y, d.y) >= min(a.y, b.y) else { return false }
        func oppositeSides(_ p: Point, _ q: Point, of u: Point, _ v: Point) -> Bool {
            let x = v.x - u.x, y = v.y - u.y
            let pSide = x * (p.y - u.y) - y * (p.x - u.x)
            let qSide = x * (q.y - u.y) - y * (q.x - u.x)
            return min(pSide, qSide) <= 0 && max(pSide, qSide) >= 0
        }
        return oppositeSides(a, b, of: c, d) && oppositeSides(c, d, of: a, b)
    }

    private static func preservingOvalContour(in fit: MarkShape.Area, ink: [Point], hull: [Point],
                                               dentLimit: Double, samples: [Point], seam: Point, diameter: Double,
                                               seamDentAllowance: Double) -> MarkShape.Area {
        guard case .ellipse = fit else { return seamDentAllowance > 0 ? .freeform : fit }
        // Check raw points so a narrow notch cannot fall between fit samples.
        let hullVertices = Set(hull)
        let outline = Outline(hull)
        guard ink.allSatisfy({ point in
            if hullVertices.contains(point) || outline.isWithin(dentLimit, of: point) { return true }
            // The opposite end of the loop can bend back toward the hook.
            return min(distance(point, ink[0]), distance(point, ink[ink.count - 1])) <= seamDentAllowance
                && outline.isWithin(seamDentAllowance, of: point)
        }),
              !hasLongFlatSide(samples, tolerance: 0.04 * diameter) else { return .freeform }
        return hasSimpleOvalCircuit(samples, seam: seam, diameter: diameter) ? fit : .freeform
    }

    private static func hasSimpleOvalCircuit(_ samples: [Point], seam: Point, diameter: Double) -> Bool {
        let circuit = stride(from: 0, to: samples.count, by: 2).map { samples[$0] }
        if isSimpleCircuit(circuit) { return true }

        // Bridge a twitch at the join. If the stroke comes back into the seam
        // disk between two distant arcs, that visit belongs to the drawing.
        let radius = trimSeamTolerance(shortSide: diameter)
        let gaps = circuit.map { distance($0, seam) }
        guard let firstArc = gaps.firstIndex(where: { $0 > 2 * radius }),
              let lastArc = gaps.lastIndex(where: { $0 > 2 * radius }),
              gaps[firstArc...lastArc].allSatisfy({ $0 > radius }) else { return false }
        let outside = circuit.indices.filter { gaps[$0] > radius }.map { circuit[$0] }
        return outside.count >= 3 && isSimpleCircuit(outside)
    }

    private static func hasLongFlatSide(_ samples: [Point], tolerance: Double) -> Bool {
        let count = samples.count
        let span = Int((0.32 * Double(count)).rounded())
        // A D or half-disc has a chord along a substantial part of its
        // perimeter. Allow jitter in that run without treating it as curved.
        return samples.indices.contains { start in
            let a = samples[start], b = samples[(start + span) % count]
            let length = distance(a, b)
            guard length > 0 else { return false }
            let x = (b.x - a.x) / length, y = (b.y - a.y) / length
            guard (1..<span).allSatisfy({ offset in
                let p = samples[(start + offset) % count]
                return abs(x * (p.y - a.y) - y * (p.x - a.x)) <= tolerance
            }) else { return false }
            // An oval may have a locally flat run. A flat side on a D
            // also spans most of the contour's width along the chord.
            var low = 0.0, high = length
            for p in samples {
                let along = x * (p.x - a.x) + y * (p.y - a.y)
                low = min(low, along)
                high = max(high, along)
            }
            return length >= 0.78 * (high - low)
        }
    }

    private static func windsOnce(_ closed: [Point], original: [Point], around center: Point) -> Bool {
        let circuit = angularTravel(closed, around: center)
        let fullTurn = 2 * Double.pi
        return abs(abs(circuit.net) - fullTurn) < 1e-6
            && circuit.total <= 1.4 * fullTurn
            && abs(angularTravel(original, around: center).net) <= 1.4 * fullTurn
    }

    private static func closedInterval(in ink: [Point], offsets: [Double], length: Double,
                                       box: PointRect, endGap: Double) -> ClosedRange<Double>? {
        // A smaller gap cannot improve by the required 0.75 pt.
        guard endGap > 0.75 else { return nil }
        let seamTolerance = max(4, 0.045 * hypot(box.size.width, box.size.height))
        // Find endpoints on either end of the ink, with at least 60% of the travel between them.
        // Project onto edges so a return between two samples can still close the loop.
        let samples = resample(ink, offsets: offsets, length: length)
        var bestGap = endGap
        var start = 0.0, end = Double(loopSamples)
        for early in 0..<(loopSamples * 2 / 5) {
            for late in (early + loopSamples * 3 / 5)...loopSamples {
                let a = samples[early], b = samples[late]
                let earlyFraction = projection(of: b, onto: a, to: samples[early + 1])
                let earlyGap = distance(b, interpolate(a, samples[early + 1], fraction: earlyFraction))
                if Double(late - early) - earlyFraction >= Double(loopSamples) * 0.6, earlyGap < bestGap {
                    bestGap = earlyGap
                    start = Double(early) + earlyFraction
                    end = Double(late)
                }
                let lateFraction = projection(of: a, onto: samples[late - 1], to: b)
                let lateGap = distance(a, interpolate(samples[late - 1], b, fraction: lateFraction))
                if Double(late - 1 - early) + lateFraction >= Double(loopSamples) * 0.6, lateGap < bestGap {
                    bestGap = lateGap
                    start = Double(early)
                    end = Double(late - 1) + lateFraction
                }
            }
        }
        guard bestGap <= seamTolerance, bestGap + 0.75 < endGap else { return nil }
        return (length * (start / Double(loopSamples)))...(length * (end / Double(loopSamples)))
    }

    private static func loopWithLongTail(in ink: [Point], offsets: [Double],
                                         length: Double) -> ClosedRange<Double>? {
        guard length >= 32, distance(ink[0], ink[ink.count - 1]) > 14 else { return nil }
        // A long tail can occupy more than 40% of the travel. Look for a close
        // return to either endpoint after the stroke has moved away from it.
        var best: (range: ClosedRange<Double>, gap: Double)?
        for start in [true, false] {
            let anchor = start ? ink[0] : ink[ink.count - 1]
            var leftAnchor = false
            var minX = anchor.x, maxX = anchor.x, minY = anchor.y, maxY = anchor.y
            for step in 1..<ink.count {
                let a = start ? step - 1 : ink.count - step
                let b = start ? step : ink.count - step - 1
                if leftAnchor {
                    let fraction = projection(of: anchor, onto: ink[a], to: ink[b])
                    let contact = interpolate(ink[a], ink[b], fraction: fraction)
                    let gap = distance(anchor, contact)
                    let width = max(maxX, contact.x) - min(minX, contact.x)
                    let height = max(maxY, contact.y) - min(minY, contact.y)
                    let seam = offsets[a] + (offsets[b] - offsets[a]) * fraction
                    let travel = start ? seam : length - seam
                    if travel >= 32, travel < 0.6 * length,
                       gap <= trimSeamTolerance(shortSide: min(width, height)), gap < (best?.gap ?? .infinity) {
                        best = (start ? 0...seam : seam...length, gap)
                    }
                }
                minX = min(minX, ink[b].x)
                maxX = max(maxX, ink[b].x)
                minY = min(minY, ink[b].y)
                maxY = max(maxY, ink[b].y)
                if distance(anchor, ink[b]) >= 12 { leftAnchor = true }
            }
        }
        return best?.range
    }

    private static func clip(_ ink: [Point], offsets: [Double], to interval: ClosedRange<Double>) -> [Point] {
        var edge = 0
        let first = sample(ink, offsets: offsets, at: interval.lowerBound, edge: &edge)
        let interior = zip(ink, offsets).compactMap { point, offset in
            interval.lowerBound < offset && offset < interval.upperBound ? point : nil
        }
        let last = sample(ink, offsets: offsets, at: interval.upperBound, edge: &edge)
        return [first] + interior + [last]
    }

    private static func isMissingSide(_ loop: [Point], offsets: [Double], length: Double, span: Double) -> Bool {
        var edge = 0
        let first = loop[0], last = loop[loop.count - 1]
        let after = sample(loop, offsets: offsets, at: 0.2 * span, edge: &edge)
        let before = sample(loop, offsets: offsets, at: length - 0.2 * span, edge: &edge)
        let limit = 55 * Double.pi / 180
        return turn(from: before, through: last, to: first) > limit
            && turn(from: last, through: first, to: after) > limit
    }

    private static func localTurns(_ samples: [Point], window: Int) -> [Double] {
        let count = samples.count
        return samples.indices.map { i in
            turn(from: samples[(i - window + count) % count], through: samples[i],
                 to: samples[(i + window) % count])
        }
    }

    private static func cornerIndices(_ angles: [Double], window: Int, minimumAngle: Double) -> [Int] {
        let count = angles.count
        return angles.indices.filter { i in
            angles[i] >= minimumAngle * .pi / 180 && (-window...window).allSatisfy { step in
                let j = (i + step + count) % count
                return angles[j] < angles[i] || (angles[j] == angles[i] && i <= j)
            }
        }
    }

    private static func hasStraightRuns(_ samples: [Point], ink: [Point], corners: [Int], span: Double) -> Bool {
        var edges: [(start: Point, end: Point, tolerance: Double)] = []
        for (first, last) in zip(corners, corners.dropFirst() + [corners[0] + samples.count]) {
            let a = samples[first], b = samples[last % samples.count]
            let chord = distance(a, b)
            guard chord >= 0.20 * span else { return false }
            // Give long box edges room to bow while keeping tolerance bounded by the short side.
            let tolerance = corners.count >= 4 ? min(0.40 * span, max(0.16 * span, 0.045 * chord)) : 0.16 * span
            var length = 0.0
            for index in (first + 1)...last {
                let point = samples[index % samples.count]
                length += distance(samples[(index - 1) % samples.count], point)
                let fraction = projection(of: point, onto: a, to: b)
                guard distance(point, interpolate(a, b, fraction: fraction)) <= tolerance else { return false }
            }
            if chord < 0.9 * length { return false }
            edges.append((a, b, tolerance))
        }
        // A cusp shorter than the sampling interval can still be meaningful ink.
        return ink.allSatisfy { point in
            edges.contains { edge in
                let fraction = projection(of: point, onto: edge.start, to: edge.end)
                return distance(point, interpolate(edge.start, edge.end, fraction: fraction)) <= edge.tolerance
            }
        }
    }

    private static func fittedOutline(_ ink: [Point], in box: PointRect,
                                      displayedBounds: PointRect, forgivingOval: Bool = false) -> MarkShape.Area {
        let a = box.size.width / 2, b = box.size.height / 2
        let offsets = pathOffsets(ink)
        guard a > 0, b > 0, let length = offsets.last, length > 0 else { return .freeform }
        let x = box.origin.x + a, y = box.origin.y + b
        let shortAxis = min(a, b)
        func ovalError(_ u: Double, _ v: Double) -> Double {
            abs(hypot(u / a, v / b) - 1)
        }
        let samples = resample(ink, offsets: offsets, length: length)
        var oval = 0.0, rectangle = 0.0
        for point in samples {
            let u = abs(point.x - x), v = abs(point.y - y)
            oval += ovalError(u, v)
            rectangle += min(abs(a - u), abs(b - v)) / shortAxis
        }
        let count = Double(samples.count)
        if forgivingOval { return oval / count <= 0.22 ? .ellipse(displayedBounds) : .freeform }
        if oval > 0.75 * rectangle {
            return rectangle / count <= 0.08 ? .rectangle(displayedBounds) : .freeform
        }
        guard oval / count <= 0.20,
              ink.allSatisfy({ ovalError(abs($0.x - x), abs($0.y - y)) <= 0.60 }) else { return .freeform }
        return .ellipse(displayedBounds)
    }

    private static func convexHull(_ points: [Point]) -> [Point] {
        let sorted = points.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        func half(_ ordered: some Sequence<Point>) -> [Point] {
            var result: [Point] = []
            for point in ordered {
                while result.count >= 2 {
                    let a = result[result.count - 2], b = result[result.count - 1]
                    guard (b.x - a.x) * (point.y - a.y) <= (b.y - a.y) * (point.x - a.x) else { break }
                    result.removeLast()
                }
                result.append(point)
            }
            return Array(result.dropLast())
        }
        return half(sorted) + half(sorted.reversed())
    }

    private static func area(_ points: [Point]) -> Double {
        guard let first = points.first else { return 0 }
        return abs(zip(points, points.dropFirst() + [first]).reduce(0.0) { sum, pair in
            sum + pair.0.x * pair.1.y - pair.1.x * pair.0.y
        }) / 2
    }

    private static func hookTip(in ink: [Point], offsets: [Double], length: Double, firstBend: Int?) -> Int? {
        guard ink.count >= 3 else { return nil }
        let tailLimit = min(90, length * 0.35)
        guard tailLimit >= 12 else { return nil }
        let latestTip = firstBend.map { offsets[$0] + bendWindow } ?? length
        var best: (index: Int, angle: Double)?
        var edge = 0
        for i in 1..<(ink.count - 1) where length - offsets[i] >= 12 {
            // For a two-legged hook, keep the first reversal at the shaft tip.
            guard offsets[i] < latestTip, offsets[i] >= minimumShaftLength else { continue }
            let tip = ink[i]
            let before = sample(ink, offsets: offsets, at: offsets[i] - 14, edge: &edge)
            var afterEdge = i
            let after = sample(ink, offsets: offsets, at: min(length, offsets[i] + 16), edge: &afterEdge)
            guard distance(tip, after) >= 6, isShaft(from: ink[0], to: tip, length: offsets[i]) else { continue }
            let angle = turn(from: before, through: tip, to: after)
            guard angle >= 115 * .pi / 180, angle > (best?.angle ?? 0) else { continue }
            // A head must fit in the tip half of the shaft even if its traced
            // length is inflated by retracing or jitter.
            let radius = min(tailLimit, 0.55 * distance(ink[0], tip))
            guard radius >= 12 else { continue }
            var extent = 0.0
            for point in ink[(i + 1)...] {
                extent = max(extent, distance(point, tip))
                if extent > radius { break }
            }
            guard (12...radius).contains(extent) else { continue }
            best = (i, angle)
        }
        return best?.index
    }

    static func absorbHead(_ head: Stroke, into shaft: Stroke, pairedWith other: Stroke? = nil,
                           allowSingleBarb: Bool, allowOppositeEnd: Bool, frameSize: Size,
                           existingMarks: [Stroke]) -> (shape: MarkShape, reversed: Bool)? {
        guard shaft.shape == .mark || isArrow(shaft.shape),
              shaft.frameID == head.frameID,
              let ink = framePoints(head.points, size: frameSize), ink.first != ink.last,
              let path = framePoints(Array(shaft.renderedPoints), size: frameSize),
              let start = path.first, let end = path.last else { return nil }
        let offsets = pathOffsets(path)
        guard let length = offsets.last, length.isFinite, isShaft(from: start, to: end, length: length),
              firstSharpBend(in: path, offsets: offsets) == nil else { return nil }

        let currentDirection = shaft.shaftReversed == true
        for reversed in [currentDirection, !currentDirection] {
            if reversed != currentDirection && (!allowOppositeEnd || shaft.shaftPointCount != nil) { break }
            let oriented = reversed ? Array(path.reversed()) : path
            let tip = oriented[oriented.count - 1]
            let back = oriented.reversed().first { distance($0, tip) >= 30 } ?? oriented[0]
            let span = distance(back, tip)
            let bx = (back.x - tip.x) / span, by = (back.y - tip.y) / span
            if let other {
                guard other.frameID == head.frameID, let otherInk = framePoints(other.points, size: frameSize),
                      let first = barb(otherInk, tip: tip, bx: bx, by: by, reach: 14),
                      let second = barb(ink, tip: tip, bx: bx, by: by, reach: 14),
                      first.side * second.side < 0,
                      distance(first.contact, second.contact) <= 14,
                      max(first.length, second.length) <= 1.7 * min(first.length, second.length)
                else { continue }
            } else if !(allowSingleBarb && !reversed && barb(ink, tip: tip, bx: bx, by: by, reach: 6) != nil),
                      !isVHead(ink, tip: tip, bx: bx, by: by) {
                continue
            }
            if reversed == currentDirection, let shape = shaft.shape, isArrow(shape) {
                return (shape, reversed)
            }
            let shape = arrow(in: oriented, offsets: pathOffsets(oriented), tipIndex: oriented.count - 1,
                              near: existingMarks, size: frameSize, hasHead: true)
            return (shape, reversed)
        }
        return nil
    }

    private static func isArrow(_ shape: MarkShape?) -> Bool {
        if case .arrow = shape { return true }
        return false
    }

    private static func barb(_ ink: [Point], tip: Point, bx: Double, by: Double, reach: Double)
        -> (contact: Point, length: Double, side: Double)? {
        guard let first = ink.first, let last = ink.last else { return nil }
        let chord = distance(first, last)
        guard (12...55).contains(chord), let length = pathOffsets(ink).last, chord >= 0.9 * length else { return nil }
        let firstTouches = distance(first, tip) <= distance(last, tip)
        let contact = firstTouches ? first : last
        let outer = firstTouches ? last : first
        let dx = outer.x - contact.x, dy = outer.y - contact.y
        let opening = (dx * bx + dy * by) / chord
        guard distance(contact, tip) <= reach, (0.42...0.97).contains(opening) else { return nil }
        let side = bx * (outer.y - tip.y) - by * (outer.x - tip.x)
        let splay = bx * dy - by * dx
        return (contact, chord, side * splay > 0 ? side : 0)
    }

    private static func isVHead(_ ink: [Point], tip: Point, bx: Double, by: Double) -> Bool {
        guard ink.count >= 3 else { return false }
        let first = ink[0], last = ink[ink.count - 1]
        let box = bounds(of: ink, first: first)
        guard max(box.size.width, box.size.height) <= 110,
              nearestGap(to: tip, on: ink) <= 24 else { return false }

        // The shaft axis must run between the arm ends, allowing 4 pt of drawing slack.
        let firstSide = bx * (first.y - tip.y) - by * (first.x - tip.x)
        let lastSide = bx * (last.y - tip.y) - by * (last.x - tip.x)
        guard firstSide * lastSide < 0 || min(abs(firstSide), abs(lastSide)) <= 4 else { return false }

        for i in 1..<(ink.count - 1) {
            let apex = ink[i]
            let l1 = distance(first, apex), l2 = distance(last, apex)
            guard min(l1, l2) >= 6, max(l1, l2) <= 3 * min(l1, l2),
                  distance(apex, tip) <= max(24, 1.2 * max(l1, l2)),
                  (55 * .pi / 180...150 * .pi / 180).contains(turn(from: first, through: apex, to: last))
            else { continue }
            let sx = (first.x - apex.x) / l1 + (last.x - apex.x) / l2
            let sy = (first.y - apex.y) / l1 + (last.y - apex.y) / l2
            if sx * bx + sy * by >= 0.5 * hypot(sx, sy),
               isStraightLeg(ink[...i], from: first, to: apex, chord: l1),
               isStraightLeg(ink[i...], from: apex, to: last, chord: l2) { return true }
        }
        return false
    }

    private static func isStraightLeg(_ ink: ArraySlice<Point>, from start: Point, to end: Point, chord: Double) -> Bool {
        let tolerance = max(2.5, 0.10 * chord)
        var furthest = 0.0
        for point in ink.dropFirst().dropLast() {
            let fraction = projection(of: point, onto: start, to: end)
            let along = chord * fraction
            guard along >= furthest - 2.5,
                  distance(point, interpolate(start, end, fraction: fraction)) <= tolerance else { return false }
            furthest = max(furthest, along)
        }
        return true
    }

    private static func firstSharpBend(in ink: [Point], offsets: [Double]) -> Int? {
        guard ink.count >= 3, let length = offsets.last else { return nil }
        var leadingEdge = 0, trailingEdge = 0
        for i in 1..<(ink.count - 1) where offsets[i] >= bendWindow && length - offsets[i] >= bendWindow {
            let before = sample(ink, offsets: offsets, at: offsets[i] - bendWindow, edge: &leadingEdge)
            let after = sample(ink, offsets: offsets, at: offsets[i] + bendWindow, edge: &trailingEdge)
            if turn(from: before, through: ink[i], to: after) >= 60 * .pi / 180 { return i }
        }
        return nil
    }

    private static func isShaft(from start: Point, to tip: Point, length: Double) -> Bool {
        length >= minimumShaftLength && length <= straightnessLimit * distance(start, tip)
    }

    private static func arrow(in ink: [Point], offsets: [Double], tipIndex: Int,
                              near marks: [Stroke], size: Size, hasHead: Bool,
                              allowStartLookBack: Bool = true) -> MarkShape {
        struct Hit {
            let id: MarkID
            let region: ArrowRegion
            let gap: Double
            let onBadge: Bool
            var score: (Double, Double) { (onBadge ? 0 : abs(gap), region.footprint) }
        }
        let regions = marks.reversed().compactMap { mark -> (MarkID, ArrowRegion)? in
            guard !mark.isDeleted, mark.absorbedInto == nil, mark.upTime != nil,
                  let region = arrowRegion(for: mark, size: size) else { return nil }
            return (mark.id, region)
        }
        guard !regions.isEmpty else { return hasHead ? .arrow(from: nil, to: nil) : .mark }

        func hit(at point: Point) -> Hit? {
            var best: Hit?
            for (id, region) in regions {
                let gap = region.gap(point)
                let onBadge = region.badgeContains(point)
                guard onBadge || gap <= arrowMargin else { continue }
                let candidate = Hit(id: id, region: region, gap: gap, onBadge: onBadge)
                if let best, best.score <= candidate.score { continue }
                best = candidate
            }
            return best
        }

        let start = ink[0], tip = ink[tipIndex]
        let startHit = hit(at: start), tipHit = hit(at: tip)
        if let startHit, startHit.id == tipHit?.id {
            return hasHead ? .arrow(from: nil, to: nil) : .mark
        }

        let chord = distance(start, tip)
        func directed(_ hit: Hit?, at point: Point, opposite: Point, probe: Point) -> MarkID? {
            guard let hit else { return nil }
            let otherGap = hit.region.gap(opposite)
            guard otherGap > 0, !hit.region.badgeContains(opposite) else { return nil }
            if hit.onBadge || hit.gap <= 0 { return hit.id }
            // Check both overall clearance and the initial direction at the outline.
            // A long underline can get far away by running past the edge of a box.
            let probeGap = hit.region.gap(probe)
            guard otherGap - hit.gap >= 0.5 * chord,
                  probeGap - hit.gap >= 0.20 * distance(point, probe) else { return nil }
            return hit.id
        }

        var edge = 0
        let leaving = sample(ink, offsets: offsets, at: 14, edge: &edge)
        let approaching = sample(ink, offsets: offsets, at: offsets[tipIndex] - 14, edge: &edge)
        func rayHit(from endpoint: Point, awayFrom back: Point, reach: Double,
                    opposite: Point, excluding otherID: MarkID?) -> MarkID? {
            let span = distance(back, endpoint)
            guard span > 0, reach > 0 else { return nil }
            let candidates = regions.filter { id, region in
                id != otherID && region.gap(opposite) > arrowMargin
            }
            guard !candidates.isEmpty else { return nil }
            let dx = (endpoint.x - back.x) / span, dy = (endpoint.y - back.y) / span
            var step = min(4, reach)
            while true {
                let ahead = Point(x: endpoint.x + dx * step, y: endpoint.y + dy * step)
                if let hit = candidates.first(where: { _, region in
                    region.gap(ahead) <= region.rayTolerance || region.badgeContains(ahead)
                }) {
                    return hit.0
                }
                if step == reach { return nil }
                step = min(step + 4, reach)
            }
        }

        var from = directed(startHit, at: start, opposite: tip, probe: leaving)
        var to = directed(tipHit, at: tip, opposite: start, probe: approaching)
        // Extend only an endpoint of a stroke that already qualifies as an arrow.
        if tipHit == nil, hasHead || from != nil {
            var backEdge = 0
            let back = sample(ink, offsets: offsets, at: max(0, offsets[tipIndex] - 30), edge: &backEdge)
            to = rayHit(from: tip, awayFrom: back, reach: min(90, 0.3 * chord),
                        opposite: start, excluding: startHit?.id)
        }
        if allowStartLookBack, startHit == nil, hasHead || to != nil {
            var forwardEdge = 0
            let forward = sample(ink, offsets: offsets, at: min(30, offsets[tipIndex]), edge: &forwardEdge)
            from = rayHit(from: start, awayFrom: forward, reach: min(40, 0.15 * chord),
                          opposite: tip, excluding: to ?? tipHit?.id)
        }
        guard hasHead || from != nil || to != nil else { return .mark }
        return .arrow(from: from, to: to)
    }

    /// Fills free endpoints using a newly completed target on the same frame.
    static func relink(_ shaft: Stroke, to target: Stroke, frameSize: Size, hasSeparateHead: Bool) -> MarkShape? {
        guard !shaft.isDeleted, shaft.absorbedInto == nil, shaft.upTime != nil,
              case .arrow(let from, let to) = shaft.shape, from == nil || to == nil,
              from != target.id, to != target.id, shaft.frameID == target.frameID,
              let path = framePoints(Array(shaft.renderedPoints), size: frameSize), path.count >= 2 else { return nil }
        let ink = shaft.shaftReversed == true ? Array(path.reversed()) : path
        guard case .arrow(let newFrom, let newTo) = arrow(in: ink, offsets: pathOffsets(ink),
                                                         tipIndex: ink.count - 1, near: [target],
                                                         size: frameSize, hasHead: true,
                                                         allowStartLookBack: to != nil || shaft.shaftPointCount != nil || hasSeparateHead)
        else { return nil }
        return .arrow(from: from ?? newFrom, to: to ?? newTo)
    }

    private static func pathOffsets(_ ink: [Point]) -> [Double] {
        var offsets = [0.0]
        for (a, b) in zip(ink, ink.dropFirst()) {
            offsets.append(offsets[offsets.count - 1] + distance(a, b))
        }
        return offsets
    }

    private static func resample(_ ink: [Point], offsets: [Double], length: Double,
                                 count: Int = loopSamples) -> [Point] {
        var edge = 0
        return (0...count).map { index in
            sample(ink, offsets: offsets, at: length * (Double(index) / Double(count)), edge: &edge)
        }
    }

    private static func sample(_ ink: [Point], offsets: [Double], at offset: Double, edge: inout Int) -> Point {
        while edge < ink.count - 2, offsets[edge + 1] <= offset { edge += 1 }
        let length = offsets[edge + 1] - offsets[edge]
        guard length > 0 else { return ink[edge] }
        let fraction = min(1, max(0, (offset - offsets[edge]) / length))
        return interpolate(ink[edge], ink[edge + 1], fraction: fraction)
    }

    private static func projection(of point: Point, onto a: Point, to b: Point) -> Double {
        let span = distance(a, b)
        guard span > 0 else { return 0 }
        let along = (point.x - a.x) * ((b.x - a.x) / span) + (point.y - a.y) * ((b.y - a.y) / span)
        return min(1, max(0, along / span))
    }

    private static func turn(from a: Point, through b: Point, to c: Point) -> Double {
        let incoming = atan2(b.y - a.y, b.x - a.x)
        let outgoing = atan2(c.y - b.y, c.x - b.x)
        return abs((outgoing - incoming).remainder(dividingBy: 2 * .pi))
    }

    private static func framePoints(_ points: [NormalizedPoint], size: Size) -> [Point]? {
        let result = points.map { Point(x: $0.x * size.width, y: $0.y * size.height) }
        return result.allSatisfy { $0.x.isFinite && $0.y.isFinite } ? result : nil
    }

    private static func bounds(of points: [Point], first: Point) -> PointRect {
        var low = first, high = first
        for point in points.dropFirst() {
            low = Point(x: min(low.x, point.x), y: min(low.y, point.y))
            high = Point(x: max(high.x, point.x), y: max(high.y, point.y))
        }
        return PointRect(origin: low, size: Size(width: high.x - low.x, height: high.y - low.y))
    }

    private static func enclosesArea(_ points: [Point], box: PointRect) -> Bool {
        // Translate before taking the signed area so large frame offsets don't dominate it.
        // Scale by the short side for a dimensionless calculation without multiplying large spans.
        let scale = min(box.size.width, box.size.height)
        let relative = points.map {
            Point(x: ($0.x - box.origin.x) / scale, y: ($0.y - box.origin.y) / scale)
        }
        // The closing edge contributes zero when the origin is the first vertex.
        let first = relative[0]
        let twiceArea = zip(relative, relative.dropFirst()).reduce(0.0) { sum, pair in
            let (a, b) = pair
            return sum + (a.x - first.x) * (b.y - first.y) - (b.x - first.x) * (a.y - first.y)
        }
        let boxArea = max(box.size.width, box.size.height) / scale
        // A shallow there-and-back stroke can fill half of its very narrow box.
        let minimumRatio = boxArea >= 4 ? 0.55 : 0.30
        return abs(twiceArea) / 2 >= max(8 / scale / scale, minimumRatio * boxArea)
    }

    private static func angularTravel(_ ink: [Point], around center: Point) -> (net: Double, total: Double) {
        var previous = atan2(ink[0].y - center.y, ink[0].x - center.x)
        var net = 0.0, total = 0.0
        for point in ink.dropFirst() {
            let angle = atan2(point.y - center.y, point.x - center.x)
            let step = (angle - previous).remainder(dividingBy: 2 * .pi)
            net += step
            total += abs(step)
            previous = angle
        }
        return (net, total)
    }

    private static func ellipseTilt(_ samples: [Point], in box: PointRect) -> Double {
        // The covariance gives the major-axis direction. Ignore it when the axis is
        // weakly defined, since small asymmetries can rotate a nearly round oval.
        let scale = max(box.size.width, box.size.height)
        let offsets = samples.map {
            Point(x: ($0.x - box.origin.x) / scale, y: ($0.y - box.origin.y) / scale)
        }
        let count = Double(offsets.count)
        let xMean = offsets.reduce(0) { $0 + $1.x } / count
        let yMean = offsets.reduce(0) { $0 + $1.y } / count
        var xx = 0.0, yy = 0.0, xy = 0.0
        for offset in offsets {
            let x = offset.x - xMean, y = offset.y - yMean
            xx += x * x
            yy += y * y
            xy += x * y
        }
        if hypot(xx - yy, 2 * xy) <= 0.22 * (xx + yy) { return 0 }
        // Measure tilt relative to the closest axis, including tall ellipses.
        return atan2(xx >= yy ? 2 * xy : -2 * xy, abs(xx - yy)) / 2
    }

    private struct ArrowRegion {
        var footprint: Double
        var gap: (Point) -> Double
        var pinBadge: PointRect? = nil
        var rayTolerance = 0.0

        func badgeContains(_ point: Point) -> Bool {
            guard let pinBadge else { return false }
            return ShapeRecognizer.rectangleGap(from: point, to: pinBadge) <= 1e-9
        }
    }

    private static func arrowRegion(for mark: Stroke, size: Size) -> ArrowRegion? {
        switch mark.shape {
        case .area(.rectangle(let box)) where box.isValid:
            return ArrowRegion(footprint: box.size.width * box.size.height, gap: { rectangleGap(from: $0, to: box) })
        case .area(.ellipse(let box)) where box.isValid:
            return ArrowRegion(footprint: box.size.width * box.size.height * .pi / 4, gap: { ellipseGap(from: $0, to: box) })
        case .area(.freeform):
            guard var path = framePoints([mark.badgeAnchor] + mark.points, size: size) else { return nil }
            let box = bounds(of: path, first: path[0])
            path.append(path[0])
            return ArrowRegion(footprint: box.size.width * box.size.height, gap: { point in
                let gap = nearestGap(to: point, on: path)
                return contains(point, polygon: path) ? -gap : gap
            })
        case .pin:
            guard let dot = framePoints([mark.badgeAnchor], size: size)?.first else { return nil }
            let badge = MarkBadgeGeometry.pinBadge(at: dot, in: size, id: mark.id)
            return ArrowRegion(footprint: badge.size.width * badge.size.height,
                               gap: { distance($0, dot) }, pinBadge: badge, rayTolerance: 3)
        default:
            return nil
        }
    }

    // A negative gap is the distance to the outline from inside the shape.
    private static func rectangleGap(from point: Point, to box: PointRect) -> Double {
        let dx = max(box.origin.x - point.x, point.x - (box.origin.x + box.size.width))
        let dy = max(box.origin.y - point.y, point.y - (box.origin.y + box.size.height))
        if dx <= 0, dy <= 0 { return max(dx, dy) }
        return hypot(max(0, dx), max(0, dy))
    }

    private static func ellipseGap(from point: Point, to box: PointRect) -> Double {
        let a = box.size.width / 2, b = box.size.height / 2
        let x = abs(point.x - (box.origin.x + a)), y = abs(point.y - (box.origin.y + b))
        let radius = hypot(x / a, y / b)
        if radius <= 1 {
            // The exact outside distance decides eligibility. For an interior hit,
            // a local-normal estimate suffices to rank it against other outlines.
            guard radius > 0 else { return -min(a, b) }
            let normalScale = hypot((x / a) / a, (y / b) / b) / radius
            return max(-min(a, b), (radius - 1) / normalScale)
        }
        // For an outside point, the closest point lies at (a²x/(a²+t), b²y/(b²+t)).
        // Increase t until that point lies on the ellipse.
        var low = 0.0, high = hypot(a * x, b * y)
        for _ in 0..<32 {
            let t = (low + high) / 2
            if hypot(a * x / (a * a + t), b * y / (b * b + t)) > 1 {
                low = t
            } else {
                high = t
            }
        }
        return hypot(x * low / (a * a + low), y * low / (b * b + low))
    }

    static func contains(_ point: Point, polygon: [Point]) -> Bool {
        var inside = false
        for (a, b) in zip(polygon, polygon.dropFirst()) where (a.y > point.y) != (b.y > point.y) {
            let edgeX = a.x + (b.x - a.x) * ((point.y - a.y) / (b.y - a.y))
            if point.x < edgeX { inside.toggle() }
        }
        return inside
    }

    static func nearestGap(to point: Point, on path: [Point]) -> Double {
        zip(path, path.dropFirst()).reduce(distance(point, path[0])) { best, edge in
            let fraction = projection(of: point, onto: edge.0, to: edge.1)
            return min(best, distance(point, interpolate(edge.0, edge.1, fraction: fraction)))
        }
    }

    /// Gives the same answers as `nearestGap(to:on:) <= limit` and `contains(_:polygon:)` for one
    /// path, but checks only the edges whose bounds share grid cells with the query. Dense ink
    /// would otherwise compare every tail point with every edge of its loop. An edge whose bounds
    /// cover many cells is checked on every query instead, so long jumps cannot fill the grid.
    struct Outline {
        private let path: [Point]
        private let origin: Point
        private let cell: Double
        private let columns: Int
        private let rows: Int
        /// Grid cell `c` holds `edges[starts[c]..<starts[c + 1]]`. Edge `i` runs from `path[i]` to `path[i + 1]`.
        private var starts: [Int] = []
        private var edges: [Int] = []
        private var longEdges: [Int] = []

        init(_ path: [Point]) {
            let box = ShapeRecognizer.bounds(of: path, first: path[0])
            let side = min(128, max(1, Int(Double(path.count).squareRoot())))
            let extent = max(box.size.width, box.size.height)
            self.path = path
            origin = box.origin
            cell = extent > 0 ? extent / Double(side) : 1
            columns = min(side, Int(box.size.width / cell) + 1)
            rows = min(side, Int(box.size.height / cell) + 1)
            longEdges = path.indices.dropLast().filter { cells(of: $0).count > 16 }
            var counts = Array(repeating: 0, count: columns * rows + 1)
            forEachCell { _, cell in counts[cell + 1] += 1 }
            for index in counts.indices.dropFirst() { counts[index] += counts[index - 1] }
            var next = counts
            var edges = Array(repeating: 0, count: counts[counts.count - 1])
            forEachCell { edge, cell in
                edges[next[cell]] = edge
                next[cell] += 1
            }
            starts = counts
            self.edges = edges
        }

        func isWithin(_ limit: Double, of point: Point) -> Bool {
            func reaches(_ edge: Int) -> Bool {
                let a = path[edge], b = path[edge + 1]
                let fraction = ShapeRecognizer.projection(of: point, onto: a, to: b)
                return ShapeRecognizer.distance(point, ShapeRecognizer.interpolate(a, b, fraction: fraction)) <= limit
            }
            if ShapeRecognizer.distance(point, path[0]) <= limit || longEdges.contains(where: reaches) { return true }
            // Search outward from the point's cell and stop at the first edge in reach.
            // The slack only adds candidates, so rounding cannot skip an edge a full scan would count.
            let reach = limit + 1e-6
            let left = column(point.x - reach), right = column(point.x + reach)
            let top = row(point.y - reach), bottom = row(point.y + reach)
            let x = column(point.x), y = row(point.y)
            for ring in 0...max(x - left, right - x, y - top, bottom - y) {
                for cellRow in max(top, y - ring)...min(bottom, y + ring) {
                    // The ring's first and last rows are whole. Rows between them add only their ends.
                    let skip = abs(cellRow - y) == ring ? 1 : 2 * ring
                    for cellColumn in stride(from: x - ring, through: x + ring, by: skip)
                    where (left...right).contains(cellColumn) {
                        let cell = cellRow * columns + cellColumn
                        if edges[starts[cell]..<starts[cell + 1]].contains(where: reaches) { return true }
                    }
                }
            }
            return false
        }

        func contains(_ point: Point) -> Bool {
            var inside = false
            func cross(_ edge: Int) {
                let a = path[edge], b = path[edge + 1]
                guard (a.y > point.y) != (b.y > point.y) else { return }
                let edgeX = a.x + (b.x - a.x) * ((point.y - a.y) / (b.y - a.y))
                if point.x < edgeX { inside.toggle() }
            }
            longEdges.forEach(cross)
            let cellRow = row(point.y)
            for cellColumn in 0..<columns {
                let cell = cellRow * columns + cellColumn
                // Count an edge that spans several cells once, in its leftmost cell.
                for edge in edges[starts[cell]..<starts[cell + 1]]
                where column(min(path[edge].x, path[edge + 1].x)) == cellColumn {
                    cross(edge)
                }
            }
            return inside
        }

        /// The rows and columns of grid cells that the bounds of edge `edge` cover.
        private func cells(of edge: Int) -> (rows: ClosedRange<Int>, columns: ClosedRange<Int>, count: Int) {
            let a = path[edge], b = path[edge + 1]
            let rows = row(min(a.y, b.y))...row(max(a.y, b.y))
            let columns = column(min(a.x, b.x))...column(max(a.x, b.x))
            return (rows, columns, rows.count * columns.count)
        }

        private func forEachCell(_ body: (_ edge: Int, _ cell: Int) -> Void) {
            var long = longEdges.makeIterator(), nextLong = long.next()
            for edge in path.indices.dropLast() {
                if edge == nextLong {
                    nextLong = long.next()
                    continue
                }
                let span = cells(of: edge)
                for cellRow in span.rows {
                    for cellColumn in span.columns {
                        body(edge, cellRow * columns + cellColumn)
                    }
                }
            }
        }

        // Both clamp to the grid and never decrease as the coordinate grows.
        private func column(_ x: Double) -> Int {
            Int(min(Double(columns - 1), max(0, ((x - origin.x) / cell).rounded(.down))))
        }

        private func row(_ y: Double) -> Int {
            Int(min(Double(rows - 1), max(0, ((y - origin.y) / cell).rounded(.down))))
        }
    }

    private static func interpolate(_ a: Point, _ b: Point, fraction: Double) -> Point {
        Point(x: a.x + (b.x - a.x) * fraction, y: a.y + (b.y - a.y) * fraction)
    }

    private static func distance(_ a: Point, _ b: Point) -> Double {
        hypot(a.x - b.x, a.y - b.y)
    }
}
