import AppKit
import PilcrowCore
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

    @MainActor
    private func render(marks: [MarkID], words: String = "") throws -> NSBitmapImageRep {
        let view = LiveWordsView(colour: .amber)
        let width = view.setContent(.landed(.init(marks: marks, words: words)))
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
