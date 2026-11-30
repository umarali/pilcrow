import AppKit
import CoreGraphics
import XCTest
import PilcrowCore
@testable import PilcrowApp

/// The real Review window and receipt, built for each kind of capture but never shown.
/// Delegate tests use a fake Review, so only these reach the production layout code.
final class PanelConstructionTests: XCTestCase {
    private enum Kind: String, CaseIterable {
        case thumbnail, words, wordsOnly, neither
    }

    private func image() throws -> CGImage {
        let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 20))
        return try XCTUnwrap(context.makeImage())
    }

    @MainActor
    private func capture(_ kind: Kind) throws -> FinishedCapture {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pilcrow-panel-" + UUID().uuidString)
        let marks: [ApprovalExport.Mark]
        switch kind {
        case .thumbnail: marks = [.init(number: 1, words: "", thumbnail: try image())]
        case .words: marks = [.init(number: 1, words: "Move this left", thumbnail: nil),
                              .init(number: 2, words: "And this", thumbnail: try image())]
        case .wordsOnly: marks = []
        case .neither: marks = [.init(number: 1, words: "", thumbnail: nil)]
        }
        let approval = ApprovalExport(id: UUID(), folder: folder, text: "Synthetic text", attachments: [], imageData: [],
                                      marks: marks, spokenSummary: kind == .wordsOnly ? "Make the title bigger" : "",
                                      hudAnchor: .zero, finishStartedAt: 0, finishedAt: Date())
        return FinishedCapture(approval: approval, outbox: OutboxStore(root: folder), exports: ExportStore(temporary: folder),
                               shellPath: "/bin/zsh", published: false)
    }

    /// Each view joins its stack before a constraint ties it to the stack, or AppKit raises
    /// "no common ancestor" while Review is built.
    @MainActor
    private func buildReview(_ kind: Kind) throws {
        _ = NSApplication.shared
        let review = ApprovalPreview(capture: try capture(kind), statusChanged: { _ in }, discarded: {}, finished: {})
        XCTAssertFalse(review.isSending, kind.rawValue)
    }

    @MainActor func testReviewBuildsForAMarkWithAThumbnail() throws { try buildReview(.thumbnail) }
    @MainActor func testReviewBuildsForMarksWithWords() throws { try buildReview(.words) }
    @MainActor func testReviewBuildsForAWordsOnlyCapture() throws { try buildReview(.wordsOnly) }
    @MainActor func testReviewBuildsForAMarkWithNeitherWordsNorImage() throws { try buildReview(.neither) }

    @MainActor
    func testReceiptBuildsForEveryKindOfCapture() throws {
        _ = NSApplication.shared
        for kind in Kind.allCases {
            let hud = FinishHUD(capture: try capture(kind), copied: true, saveFailed: false, colour: .coral,
                                review: {}, didDismiss: {})
            XCTAssertEqual(hud.receiptBadge == nil, kind == .wordsOnly, kind.rawValue)
        }
    }
}
