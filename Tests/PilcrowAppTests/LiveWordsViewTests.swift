import AppKit
@testable import PilcrowCore
@testable import PilcrowApp
import XCTest

final class LiveWordsViewTests: XCTestCase {
    @MainActor
    func testSharedMarksKeepThreeFullSizeBadgesAndDrawTheOverflowCount() throws {
        let three = try render(marks: [1, 2, 3])
        let four = try render(marks: [1, 2, 3, 4])
        let five = try render(marks: [1, 2, 3, 4, 5])

        // At 2×, the three 15 pt badges start at x = 22, 60 and 98.
        let badges = CGRect(x: 18, y: 0, width: 114, height: 52)
        XCTAssertEqual(pixels(three, in: badges), pixels(five, in: badges))
        for x in [37, 75, 113] {
            let halo = try XCTUnwrap(five.colorAt(x: x, y: 9)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(halo.redComponent, 0.9)
            XCTAssertGreaterThan(halo.greenComponent, 0.9)
            XCTAssertGreaterThan(halo.blueComponent, 0.9)
        }

        // The overflow starts after the third halo. Its pixels are absent for three marks.
        let suffix = CGRect(x: 136, y: 0, width: 44, height: 52)
        XCTAssertNotEqual(pixels(three, in: suffix), pixels(four, in: suffix))
        // The ordinary caption text begins 2 pt to the right of the overflow.
        let reference = try render(marks: [1, 2, 3], words: "+2")
        XCTAssertEqual(pixels(five, in: suffix), pixels(reference, in: suffix.offsetBy(dx: 4, dy: 0)))

        let firstNumeral = CGRect(x: 30, y: 16, width: 15, height: 20)
        XCTAssertTrue(pixels(five, in: firstNumeral).contains { pixel in
            pixel[0] > 0.12 && pixel[0] < 0.30 && pixel[1] < 0.24 && pixel[2] < 0.08
        })
    }

    /// Change only the newest word's opacity and measure its ink in the actual offscreen view.
    /// An overflowing caption should retain as much of it as when that word is shown alone.
    @MainActor
    func testNewestWordStaysVisibleInOverflowingCaptionsInEitherDirection() throws {
        for (older, newest) in [
            (Array(repeating: "הכפתור", count: 12), "כאן"),
            (Array(repeating: "button", count: 12), "here"),
            (["left"] + Array(repeating: "הכפתור", count: 5), "כאן"),
            (["ימין"] + Array(repeating: "button", count: 5), "here"),
            (Array(repeating: "button", count: 12), "כאן"),
            (Array(repeating: "הכפתור", count: 12), "here")
        ] {
            let solo = try finalityDifference(older: [], newest: newest)
            let crowded = try finalityDifference(older: older, newest: newest)
            XCTAssertGreaterThan(solo, 1)
            XCTAssertGreaterThan(crowded, 0.85 * solo, "\(older) + \(newest)")
        }
    }

    @MainActor
    private func finalityDifference(older: [String], newest: String) throws -> CGFloat {
        let words = older.map { LiveWords.Word(text: $0, isFinal: true) }
        let final = try render(.live(words + [.init(text: newest, isFinal: true)]))
        let draft = try render(.live(words + [.init(text: newest, isFinal: false)]))
        var difference: CGFloat = 0
        // Only the text band can change. Use luminance differences rather than matching
        // individual pixels, since the solo and crowded lines can start at fractional positions.
        for y in 12..<40 {
            for x in 20..<440 {
                let a = try XCTUnwrap(final.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                let b = try XCTUnwrap(draft.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
                difference += abs(a.redComponent - b.redComponent)
            }
        }
        return difference
    }

    @MainActor
    private func render(marks: [MarkID], words: String = "") throws -> NSBitmapImageRep {
        try render(.landed(.init(marks: marks, words: words)))
    }

    @MainActor
    private func render(_ content: LiveWords.Content) throws -> NSBitmapImageRep {
        let view = LiveWordsView(colour: .amber)
        let width = view.setContent(content)
        XCTAssertLessThanOrEqual(width, LiveWordsView.maxWidth)
        // Keep the right corner in the same place for each render so the strips can be compared.
        view.setFrameSize(NSSize(width: LiveWordsView.maxWidth, height: LiveWordsView.height))
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 460, pixelsHigh: 52,
                                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                    isPlanar: false, colorSpaceName: .deviceRGB,
                                                    bytesPerRow: 0, bitsPerPixel: 0))
        let graphics = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = graphics
        graphics.cgContext.scaleBy(x: 2, y: 2)
        view.draw(view.bounds)
        return bitmap
    }

    private func pixels(_ bitmap: NSBitmapImageRep, in rect: CGRect) -> [[CGFloat]] {
        (Int(rect.minY)..<Int(rect.maxY)).flatMap { y in
            (Int(rect.minX)..<Int(rect.maxX)).compactMap { x in
                guard let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return nil }
                return [colour.redComponent, colour.greenComponent, colour.blueComponent, colour.alphaComponent]
            }
        }
    }
}
