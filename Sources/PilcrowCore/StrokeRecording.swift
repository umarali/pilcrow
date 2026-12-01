import Foundation

/// Local calibration evidence. Version 3 preserves frame points and records reversed shafts.
/// Version 4 adds badge anchors. Version 5 adds the shaft's rendered sample count.
public struct StrokeRecording: Codable, Sendable {
    public let version: Int
    public let recognizerVersion: String
    public let strokes: [Record]

    public init(strokes: [Record]) {
        version = 5
        recognizerVersion = ShapeRecognizer.version
        self.strokes = strokes
    }

    public struct Record: Codable, Sendable {
        public static let pointLimit = 5_000
        public let id: MarkID
        public let frameID: Frame.ID
        public let frameSize: Size
        /// Capture pixels per frame point; nil when capture metadata is unavailable.
        public let displayScale: Double?
        public let shape: MarkShape?
        /// Original samples in top-left frame points. No rounding or smoothing.
        public let points: [Point]
        /// The badge anchor in frame points. Older recordings omit it and anchor at the first sample.
        public let badgeAnchor: Point?
        public let originalPointCount: Int
        public let decimated: Bool
        public let resampleMethod: String
        public let downTime: Double
        public let upTime: Double?
        public let absorbedInto: MarkID?
        /// The rendered tip in frame points when it differs from the last recorded sample.
        public let shaftEnd: Point?
        public let shaftReversed: Bool?
        /// How many recorded samples the shaft renders before a same-stroke head. Recordings
        /// before schema 5 omit it, and the rebuilt shaft ends at the first sample equal to `shaftEnd`.
        public let shaftPointCount: Int?

        public init(stroke: Stroke, frame: Frame) {
            id = stroke.id
            frameID = stroke.frameID
            frameSize = frame.boundsInPoints
            displayScale = frame.pixelSize.map { $0.width / frame.boundsInPoints.width }
            shape = stroke.shape
            originalPointCount = stroke.points.count
            decimated = originalPointCount > Self.pointLimit
            resampleMethod = decimated ? "uniform-index" : "none"
            let count = min(Self.pointLimit, originalPointCount)
            // Uniform index decimation preserves endpoints and original values.
            let sources = (0..<count).map { index in
                count <= 1 ? 0 : Int((Double(index) * Double(stroke.points.count - 1) / Double(count - 1)).rounded())
            }
            points = sources.map { source in
                let point = stroke.points[source]
                return Point(x: point.x * frame.boundsInPoints.width, y: point.y * frame.boundsInPoints.height)
            }
            // Count the recorded samples taken from the rendered prefix.
            shaftPointCount = stroke.shaftPointCount.map { rendered in sources.count { $0 < rendered } }
            badgeAnchor = Point(x: stroke.badgeAnchor.x * frame.boundsInPoints.width,
                                y: stroke.badgeAnchor.y * frame.boundsInPoints.height)
            downTime = stroke.downTime
            upTime = stroke.upTime
            absorbedInto = stroke.absorbedInto
            shaftReversed = stroke.shaftReversed
            let renderedTip: NormalizedPoint?
            if shaftReversed == true {
                renderedTip = stroke.renderedPoints.first
            } else {
                renderedTip = stroke.shaftPointCount == nil ? nil : stroke.renderedPoints.last
            }
            shaftEnd = renderedTip.map {
                Point(x: $0.x * frame.boundsInPoints.width, y: $0.y * frame.boundsInPoints.height)
            }
        }

        /// Uses current rules. For arrow context, pass the earlier records' strokes or the marks
        /// that preceded this stroke at pen-up. Decimated records cannot promise an exact replay.
        public func replay(existingMarks: [Stroke] = []) -> MarkShape {
            ShapeRecognizer.classify(framePoints: points, frameSize: frameSize,
                                     existingMarks: existingMarks.filter { $0.frameID == frameID }).shape
        }

        /// The recorded mark as a stroke, for replay context or for drawing through `Session`.
        /// Its points and badge anchor multiply back to the recorded frame points.
        public var stroke: Stroke {
            func fraction(_ point: Point) -> NormalizedPoint {
                NormalizedPoint(x: point.x / frameSize.width, y: point.y / frameSize.height)
            }
            var stroke = Stroke(id: id, frameID: frameID, downTime: downTime, upTime: upTime,
                                points: points.map(fraction),
                                badgeAnchor: fraction(badgeAnchor ?? points.first ?? .zero), shape: shape)
            stroke.absorbedInto = absorbedInto
            stroke.shaftReversed = shaftReversed
            // A same-stroke head starts after the rendered prefix. Older files record only the tip's position.
            if let shaftPointCount {
                stroke.shaftPointCount = min(max(shaftPointCount, 0), points.count)
            } else if shaftReversed != true, let shaftEnd, let tip = points.dropFirst().firstIndex(of: shaftEnd) {
                stroke.shaftPointCount = tip + 1
            }
            return stroke
        }

        // Keep the displayScale field explicit, even when capture was unavailable.
        public func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(id, forKey: .id)
            try values.encode(frameID, forKey: .frameID)
            try values.encode(frameSize, forKey: .frameSize)
            try values.encode(displayScale, forKey: .displayScale)
            try values.encodeIfPresent(shape, forKey: .shape)
            try values.encode(points, forKey: .points)
            try values.encodeIfPresent(badgeAnchor, forKey: .badgeAnchor)
            try values.encode(originalPointCount, forKey: .originalPointCount)
            try values.encode(decimated, forKey: .decimated)
            try values.encode(resampleMethod, forKey: .resampleMethod)
            try values.encode(downTime, forKey: .downTime)
            try values.encodeIfPresent(upTime, forKey: .upTime)
            try values.encodeIfPresent(absorbedInto, forKey: .absorbedInto)
            try values.encodeIfPresent(shaftEnd, forKey: .shaftEnd)
            try values.encodeIfPresent(shaftReversed, forKey: .shaftReversed)
            try values.encodeIfPresent(shaftPointCount, forKey: .shaftPointCount)
        }
    }
}
