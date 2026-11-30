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

    private func sRGB(_ colour: NSColor?) throws -> [Int] {
        let converted = try XCTUnwrap(colour?.usingColorSpace(.sRGB))
        return [converted.redComponent, converted.greenComponent, converted.blueComponent].map { Int(($0 * 255).rounded()) }
    }

    /// The receipt draws its count badge in the colour it was given, the one the session drew with.
    /// The panel is built but never shown.
    @MainActor
    func testReceiptUsesTheSessionColourForItsCountBadge() throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pilcrow-hud-" + UUID().uuidString)
        let approval = ApprovalExport(id: UUID(), folder: folder, text: "Synthetic text", attachments: [], imageData: [],
                                      marks: [.init(number: 1, words: "Move this", thumbnail: nil),
                                              .init(number: 2, words: "And this", thumbnail: nil)],
                                      spokenSummary: "", hudAnchor: .zero, finishStartedAt: 0, finishedAt: Date())
        let capture = FinishedCapture(approval: approval, outbox: OutboxStore(root: folder), exports: ExportStore(temporary: folder),
                                      shellPath: "/bin/zsh", published: false)
        for colour in PilcrowColour.allCases {
            let hud = FinishHUD(capture: capture, copied: true, saveFailed: false, colour: colour,
                                review: {}, didDismiss: {})
            let badge = try XCTUnwrap(hud.receiptBadge)
            XCTAssertEqual(badge.stringValue, "2")
            XCTAssertEqual(try sRGB(badge.backgroundColor), try sRGB(NSColor(cgColor: colour.ink)), "\(colour) fill")
            XCTAssertEqual(try sRGB(badge.textColor), try sRGB(NSColor(cgColor: colour.badgeText)), "\(colour) numeral")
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
