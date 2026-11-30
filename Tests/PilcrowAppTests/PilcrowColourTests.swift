import AppKit
import Foundation
import XCTest
@testable import PilcrowApp

final class PilcrowColourTests: XCTestCase {
    func testMissingAndUnknownPreferencesDefaultToCoral() throws {
        let name = "PilcrowColourTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(PilcrowColour.load(from: defaults), .coral)
        defaults.set("unknown", forKey: PilcrowColour.defaultsKey)
        XCTAssertEqual(PilcrowColour.load(from: defaults), .coral)
    }

    @MainActor
    func testReceiptCountBadgeMatchesTheMarkBadgesInEachColour() throws {
        XCTAssertNil(FinishHUD.countBadge(0, colour: .coral))
        func components(_ colour: NSColor?) throws -> [CGFloat] {
            let sRGB = try XCTUnwrap(colour?.usingColorSpace(.sRGB))
            return [sRGB.redComponent, sRGB.greenComponent, sRGB.blueComponent]
        }
        func luminance(_ rgb: [CGFloat]) -> CGFloat {
            let linear = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear[0] + 0.7152 * linear[1] + 0.0722 * linear[2]
        }
        for colour in PilcrowColour.allCases {
            let badge = try XCTUnwrap(FinishHUD.countBadge(3, colour: colour))
            XCTAssertEqual(badge.stringValue, "3")
            let fill = try components(badge.backgroundColor)
            let numeral = try components(badge.textColor)
            for (actual, expected) in zip(fill, try components(NSColor(cgColor: colour.ink))) {
                XCTAssertEqual(actual, expected, accuracy: 0.002, "\(colour) fill")
            }
            for (actual, expected) in zip(numeral, try components(NSColor(cgColor: colour.badgeText))) {
                XCTAssertEqual(actual, expected, accuracy: 0.002, "\(colour) numeral")
            }
            let lighter = max(luminance(fill), luminance(numeral)), darker = min(luminance(fill), luminance(numeral))
            XCTAssertGreaterThanOrEqual((lighter + 0.05) / (darker + 0.05), 3, "\(colour) numeral contrast")
        }
    }

    @MainActor
    func testSelectingSwatchesPersistsEachChoice() throws {
        let name = "PilcrowColourTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = SettingsPresentation()
        model.colourChanged = { $0.save(to: defaults) }
        for choice in PilcrowColour.allCases.dropFirst() + [.coral] {
            model.selectColour(choice)
            XCTAssertEqual(model.colour, choice)
            XCTAssertEqual(try PilcrowColour.load(from: XCTUnwrap(UserDefaults(suiteName: name))), choice)
        }
    }
}
