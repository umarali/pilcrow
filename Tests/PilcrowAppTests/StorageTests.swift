import XCTest
import Foundation
import CoreGraphics
import PilcrowCore
@testable import PilcrowApp
@testable import PilcrowMCP

/// Disposable folders only: an injected outbox root and temporary directory, never the real ones.
final class StorageTests: XCTestCase {
    private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("pilcrow-storage-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func folder(_ name: String, in parent: URL? = nil) throws -> URL {
        let url = (parent ?? scratch).appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    private func backdate(_ url: URL, hours: Double) throws {
        try FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(-hours * 60 * 60)],
                                              ofItemAtPath: url.path)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func approval(_ id: UUID, folder: URL) -> ApprovalExport {
        ApprovalExport(id: id, folder: folder, text: "Synthetic text", attachments: [], imageData: [], marks: [],
                       spokenSummary: "", hudAnchor: .zero, finishStartedAt: 0, finishedAt: Date())
    }

    // MARK: #5 · retention while Pilcrow runs

    @MainActor
    func testRetentionRepeatsHourlyUntilCancelled() async throws {
        XCTAssertEqual(Retention.interval, .seconds(60 * 60))
        final class Ticks { var count = 0 }
        let ticks = Ticks()
        let waiting = Retention.repeating(every: .seconds(60)) { ticks.count += 1 }
        try await Task.sleep(for: .milliseconds(50))
        waiting.cancel()
        XCTAssertEqual(ticks.count, 0, "Launch runs its own pass; the timer waits one interval first")
        let timer = Retention.repeating(every: .milliseconds(10)) { ticks.count += 1 }
        let deadline = Date().addingTimeInterval(5)
        while ticks.count < 3, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertGreaterThanOrEqual(ticks.count, 3)
        timer.cancel()
        let stopped = ticks.count
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(ticks.count, stopped)
    }

    func testRetentionKeepsTheCaptureReviewHoldsOpen() async throws {
        let store = OutboxStore(root: scratch.appendingPathComponent("Pilcrow/Outbox"))
        let held = UUID(), other = UUID(), recent = UUID()
        for id in [held, other, recent] {
            _ = try await store.prepare(id)
            await store.releaseExport(id)
        }
        // Review opened before the capture expired.
        let holding = await store.hold(held)
        XCTAssertEqual(holding, .held)
        for id in [held, other] { try backdate(store.folder(for: id), hours: 25) }
        var pruned = await store.pruneBeforeSend()
        XCTAssertTrue(pruned)
        XCTAssertTrue(exists(store.folder(for: held)), "Review still shows this capture")
        XCTAssertFalse(exists(store.folder(for: other)))
        XCTAssertTrue(exists(store.folder(for: recent)))
        // Once Review closes, the next pass removes it.
        await store.release(held)
        pruned = await store.pruneBeforeSend()
        XCTAssertTrue(pruned)
        XCTAssertFalse(exists(store.folder(for: held)))
        XCTAssertTrue(exists(store.folder(for: recent)))
    }

    @MainActor
    func testLastCaptureKnowsWhenItsFilesAreGone() async throws {
        let store = OutboxStore(root: scratch.appendingPathComponent("Pilcrow/Outbox"))
        let exports = ExportStore(temporary: scratch)
        let id = UUID()
        let item = try await store.prepare(id)
        await store.releaseExport(id)
        let published = FinishedCapture(approval: approval(id, folder: item), outbox: store, exports: exports,
                                        shellPath: "/bin/zsh", published: true)
        let copy = try await exports.prepare()
        await exports.retain(copy)
        let recovered = FinishedCapture(approval: approval(UUID(), folder: copy), outbox: store, exports: exports,
                                        shellPath: "/bin/zsh", published: false)
        var stored = await published.isStored()
        XCTAssertTrue(stored)
        stored = await recovered.isStored()
        XCTAssertTrue(stored)
        try backdate(item, hours: 25)
        try backdate(copy, hours: 25)
        _ = await store.pruneBeforeSend()
        await exports.removeStale()
        stored = await published.isStored()
        XCTAssertFalse(stored)
        stored = await recovered.isStored()
        XCTAssertFalse(stored)
        XCTAssertFalse(exists(copy))
    }

    // MARK: Review · protection comes from the store

    /// Review takes its hold through the store before it shows. A hold taken first keeps the
    /// capture from this store's retention and from another Pilcrow sharing the outbox.
    @MainActor
    func testReviewHoldKeepsTheCaptureFromBothStores() async throws {
        let root = scratch.appendingPathComponent("Pilcrow/Outbox")
        let store = OutboxStore(root: root), other = OutboxStore(root: root)
        let exports = ExportStore(temporary: scratch)
        let id = UUID()
        let item = try await store.prepare(id)
        await store.releaseExport(id)
        let capture = FinishedCapture(approval: approval(id, folder: item), outbox: store, exports: exports,
                                      shellPath: "/bin/zsh", published: true)
        var held = await capture.hold()
        XCTAssertEqual(held, .held)
        // Review stays open past 24 hours.
        try backdate(item, hours: 25)
        _ = await store.pruneBeforeSend()
        _ = await other.pruneBeforeSend()
        XCTAssertTrue(exists(item), "Neither store removes a capture Review shows")
        // A second Review open and one close still leave it held, even past 24 hours.
        held = await capture.hold(now: { Date().addingTimeInterval(25 * 60 * 60) })
        XCTAssertEqual(held, .held)
        await capture.release()
        _ = await other.pruneBeforeSend()
        XCTAssertTrue(exists(item))

        // Review can still route and discard the capture it holds.
        _ = try await store.create(approval(id, folder: item), imageData: [], destination: .clipboard,
                                   project: nil, shellPath: "/bin/zsh")
        _ = try await store.route(approval(id, folder: item), destination: .clipboard, project: nil, shellPath: "/bin/zsh")
        try await capture.discard()
        try await capture.finishDiscard()
        XCTAssertFalse(exists(item))
        await capture.release()
        let has = await store.hasClearableCaptures()
        XCTAssertFalse(has)
    }

    /// Retention that ran first leaves nothing to show: Review reports the capture unavailable.
    @MainActor
    func testReviewOfACaptureRetentionRemovedIsUnavailable() async throws {
        let root = scratch.appendingPathComponent("Pilcrow/Outbox")
        let store = OutboxStore(root: root), other = OutboxStore(root: root)
        let exports = ExportStore(temporary: scratch)
        for pruner in [store, other] {
            let id = UUID()
            let item = try await store.prepare(id)
            await store.releaseExport(id)
            try backdate(item, hours: 25)
            _ = await pruner.pruneBeforeSend()
            let capture = FinishedCapture(approval: approval(id, folder: item), outbox: store, exports: exports,
                                          shellPath: "/bin/zsh", published: true)
            let held = await capture.hold()
            XCTAssertEqual(held, .gone, "Review must not open on deleted files")
        }

        // The same for a recovery copy, in both orders.
        let copy = try await exports.prepare()
        await exports.retain(copy)
        let recovered = FinishedCapture(approval: approval(UUID(), folder: copy), outbox: store, exports: exports,
                                        shellPath: "/bin/zsh", published: false)
        var held = await recovered.hold()
        XCTAssertEqual(held, .held)
        try backdate(copy, hours: 25)
        await exports.removeStale()
        XCTAssertTrue(exists(copy), "Review still shows this copy")
        await recovered.release()
        await exports.removeStale()
        XCTAssertFalse(exists(copy))
        held = await recovered.hold()
        XCTAssertEqual(held, .gone)

        // A words-only capture that never had a folder has nothing to lose.
        let wordsOnly = UUID()
        let text = FinishedCapture(approval: approval(wordsOnly, folder: store.folder(for: wordsOnly)), outbox: store,
                                   exports: exports, shellPath: "/bin/zsh", published: false)
        held = await text.hold()
        XCTAssertEqual(held, .held)
        await text.release()
    }

    /// Clear runs after Review closes and removes a capture even if Review's release has not run yet.
    @MainActor
    func testClearRemovesACaptureReviewJustHeld() async throws {
        let store = OutboxStore(root: scratch.appendingPathComponent("Pilcrow/Outbox"))
        let exports = ExportStore(temporary: scratch)
        let id = UUID()
        let item = try await store.prepare(id)
        await store.releaseExport(id)
        let copy = try await exports.prepare()
        await exports.retain(copy)
        let published = FinishedCapture(approval: approval(id, folder: item), outbox: store, exports: exports,
                                        shellPath: "/bin/zsh", published: true)
        let recovered = FinishedCapture(approval: approval(UUID(), folder: copy), outbox: store, exports: exports,
                                        shellPath: "/bin/zsh", published: false)
        var held = await published.hold()
        XCTAssertEqual(held, .held)
        held = await recovered.hold()
        XCTAssertEqual(held, .held)
        var has = await store.hasClearableCaptures()
        XCTAssertTrue(has, "Settings offers Clear for the capture Review shows")
        let left = await store.prune(clearAll: true)
        XCTAssertEqual(left, Leftovers())
        let removed = await exports.removeStale(clearAll: true)
        XCTAssertEqual(removed, Leftovers())
        XCTAssertFalse(exists(item))
        XCTAssertFalse(exists(copy))
        await published.release()
        await recovered.release()
        has = await store.hasClearableCaptures()
        XCTAssertFalse(has)
    }

    // MARK: Review · a late retry keeps the Finish date

    func testBothStoresExpirePreparedFoldersFromFinishTime() async throws {
        let store = OutboxStore(root: scratch.appendingPathComponent("Pilcrow/Outbox"))
        let exports = ExportStore(temporary: scratch)
        let id = UUID(), finishedAt = Date().addingTimeInterval(-3600)
        let item = try await store.prepare(id, finishedAt: finishedAt)
        let recovery = try await exports.prepare(id, finishedAt: finishedAt)
        await store.releaseExport(id)
        for folder in [item, recovery] {
            let birth = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: folder.path)[.creationDate] as? Date)
            XCTAssertEqual(birth.timeIntervalSince1970, finishedAt.timeIntervalSince1970, accuracy: 1)
        }
        let before = finishedAt.addingTimeInterval(DeliveryText.retention - 5)
        _ = await store.prune(now: before)
        _ = await exports.removeStale(now: before)
        XCTAssertTrue(exists(item))
        XCTAssertTrue(exists(recovery))
        let after = finishedAt.addingTimeInterval(DeliveryText.retention + 5)
        _ = await store.prune(now: after)
        _ = await exports.removeStale(now: after)
        XCTAssertFalse(exists(item))
        XCTAssertFalse(exists(recovery))
    }

    /// Review kept a failed capture open for 25 hours, then the outbox came back and the capture
    /// was sent to a terminal agent. The retry must not give MCP clients another 24 hours.
    @MainActor
    func testLateRecoveryRetryStaysExpiredForMCP() async throws {
        let root = scratch.appendingPathComponent("Pilcrow/Outbox")
        let store = OutboxStore(root: root)
        let exports = ExportStore(temporary: scratch)
        let recovery = try await exports.prepare()
        await exports.retain(recovery)
        try Data("synthetic".utf8).write(to: recovery.appendingPathComponent("frame-1.png"))
        try backdate(recovery, hours: 25)
        let finishedAt = Date().addingTimeInterval(-25 * 60 * 60)
        let id = UUID()
        let late = ApprovalExport(id: id, folder: recovery, text: "Synthetic text",
            attachments: [.init(name: "frame-1.png", kind: .frame)], imageData: [Data("synthetic".utf8)], marks: [],
            spokenSummary: "", hudAnchor: .zero, finishStartedAt: 0, finishedAt: finishedAt)
        let capture = FinishedCapture(approval: late, outbox: store, exports: exports, shellPath: "/bin/zsh", published: false)
        // Review opened an hour after Finish and stayed open.
        let held = await capture.hold(now: { finishedAt.addingTimeInterval(60 * 60) })
        XCTAssertEqual(held, .held, "Review is showing the recovery copy")
        let project = try folder("project")
        _ = try await store.create(late, imageData: late.imageData, destination: .clipboard, project: nil, shellPath: "/bin/zsh")
        _ = try await store.route(late, destination: .claudeCode, project: project, shellPath: "/bin/zsh")
        let item = store.folder(for: id)

        let manifest = try OutboxManifest.decoder().decode(OutboxManifest.self,
            from: Data(contentsOf: item.appendingPathComponent("manifest.json")))
        XCTAssertEqual(manifest.createdAt.timeIntervalSince1970, finishedAt.timeIntervalSince1970, accuracy: 2,
                       "The manifest keeps the Finish date")
        let server = PilcrowMCP.Server(root: root)
        let listed = try XCTUnwrap(server.handle(JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1,
            "method": "tools/call", "params": ["name": "pilcrow_get", "arguments": ["id": id.uuidString]]])))
        let result = try XCTUnwrap((JSONSerialization.jsonObject(with: listed) as? [String: Any])?["result"] as? [String: Any])
        XCTAssertEqual(result["isError"] as? Bool, true, "MCP must not serve a capture finished 25 hours ago")
        let images = (result["content"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "image" }
        XCTAssertTrue(images.isEmpty)

        // While Review is open, neither this nor another Pilcrow removes the new item.
        _ = await OutboxStore(root: root).pruneBeforeSend()
        XCTAssertTrue(exists(item))
        // Disk expiry also counts from Finish, so once Review closes the next pass removes it.
        await capture.release()
        let pruned = await store.pruneBeforeSend()
        XCTAssertTrue(pruned)
        XCTAssertFalse(exists(item), "The retried item expires 24 hours after Finish, not after the retry")
    }

    // MARK: #8 · message.md

    @MainActor
    func testFailedImageWriteLeavesOnlyTheDeliveredText() async throws {
        var session = Session()
        let size = Size(width: 800, height: 500)
        let frame = Frame(id: Frame.ID(), capturedAt: 0, displayID: 1, boundsInPoints: size, pixelSize: size)
        try session.addFrame(frame)
        let pin = try session.beginStroke(at: 0, frame: frame.id, firstPoint: NormalizedPoint(x: 0.2, y: 0.3))
        session.endStroke(id: pin, at: 0.5)
        let context = try XCTUnwrap(CGContext(data: nil, width: 800, height: 500, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 800, height: 500))
        let image = try XCTUnwrap(context.makeImage())

        let store = OutboxStore(root: scratch.appendingPathComponent("Pilcrow/Outbox"))
        let id = UUID()
        let item = try await store.prepare(id)
        // A directory at the crop's path makes its atomic write fail.
        _ = try folder("mark-1.png", in: item)
        let message = MessageBuilder.build(session: session)
        let result = Export.write(session: session, message: message, originals: [frame.id: image], to: item)
        XCTAssertEqual(result.failedFiles, ["mark-1.png"])
        XCTAssertEqual(result.attachments, ["frame-1.png"])
        XCTAssertFalse(exists(item.appendingPathComponent("message.md")), "Nothing reads message.md")

        // The same text Finish builds for the clipboard, HUD and Review.
        let missing = message.attachments.filter { !result.attachments.contains($0) }
        let approval = ApprovalExport(id: id, folder: item,
            text: DeliveryText.approved(coreText: message.text, failedImages: missing),
            attachments: Export.attachments(session: session, message: message, names: result.attachments, visibleText: [:]),
            imageData: result.attachments.compactMap { result.imageData[$0] }, marks: [], spokenSummary: "",
            hudAnchor: .zero, finishStartedAt: 0, finishedAt: Date())
        _ = try await store.create(approval, imageData: approval.imageData, destination: .clipboard, project: nil,
                                   shellPath: "/bin/zsh")
        let delivered = FinishedCapture(approval: approval, outbox: store, exports: ExportStore(temporary: scratch),
                                        shellPath: "/bin/zsh", published: true).agentText
        XCTAssertTrue(delivered.contains("These images could not be saved: mark-1.png"))
        XCTAssertTrue(delivered.contains(item.appendingPathComponent("frame-1.png").path))
        XCTAssertFalse(delivered.contains(item.appendingPathComponent("mark-1.png").path))

        let texts = try FileManager.default.contentsOfDirectory(atPath: item.path).filter { $0.hasSuffix(".md") }
        XCTAssertEqual(texts, ["message-for-agent.md"])
        let saved = try String(contentsOf: item.appendingPathComponent("message-for-agent.md"), encoding: .utf8)
        XCTAssertTrue(saved.hasPrefix(delivered), "The saved message starts with exactly what was copied")
        let manifest = try OutboxManifest.decoder().decode(OutboxManifest.self,
            from: Data(contentsOf: item.appendingPathComponent("manifest.json")))
        XCTAssertEqual(manifest.text, approval.text)
        XCTAssertEqual(manifest.attachments.map(\.name), ["frame-1.png"])
    }

    // MARK: #6 · recovery copies

    func testLaunchRemovesRecoveryCopiesOlderThanADay() async throws {
        let old = try folder("pilcrow-recovery-" + UUID().uuidString)
        try Data("synthetic".utf8).write(to: old.appendingPathComponent("frame-1.png"))
        try backdate(old, hours: 25)
        let recent = try folder("pilcrow-recovery-" + UUID().uuidString)
        try backdate(recent, hours: 23)
        let interrupted = try folder(".discarded-pilcrow-recovery-" + UUID().uuidString)
        let legacy = try folder("pilcrow-" + UUID().uuidString)
        let unrelated = try folder("pilcrow-recovery-notes")
        try backdate(unrelated, hours: 48)
        let target = try folder("target")
        try backdate(target, hours: 48)
        let link = scratch.appendingPathComponent("pilcrow-recovery-" + UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        await ExportStore(temporary: scratch).removeStale()

        XCTAssertFalse(exists(old), "A recovery copy past 24 hours goes at launch")
        XCTAssertTrue(exists(recent), "A recent copy may still be on the clipboard")
        XCTAssertFalse(exists(interrupted), "An interrupted discard goes at once")
        XCTAssertFalse(exists(legacy))
        XCTAssertTrue(exists(unrelated))
        XCTAssertTrue(exists(target))
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))
    }

    func testRecoveryCopiesExpireUnlessReviewHoldsOneAndClearRemovesThemAll() async throws {
        let exports = ExportStore(temporary: scratch)
        let held = try await exports.prepare()
        await exports.retain(held)
        let earlier = try await exports.prepare()
        await exports.retain(earlier)
        let otherRun = try folder("pilcrow-recovery-" + UUID().uuidString)
        // Review opened before the copy expired.
        let holding = await exports.hold(held)
        XCTAssertTrue(holding)
        try backdate(held, hours: 25)
        try backdate(earlier, hours: 25)
        var removed = await exports.removeStale()
        XCTAssertEqual(removed, Leftovers())
        XCTAssertTrue(exists(held), "Review still shows this copy")
        XCTAssertFalse(exists(earlier), "Nothing points to an expired earlier copy")
        XCTAssertTrue(exists(otherRun))

        // Another running Pilcrow keeps its own copy locked.
        let lockedID = UUID()
        let locked = try folder("pilcrow-recovery-" + lockedID.uuidString)
        let descriptor = open(locked.path, O_RDONLY | O_DIRECTORY)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
        defer { close(descriptor) }

        removed = await exports.removeStale(clearAll: true)
        XCTAssertEqual(removed, Leftovers(busy: [lockedID]), "Clear reports the copy another Pilcrow is using")
        XCTAssertFalse(exists(held))
        XCTAssertFalse(exists(otherRun))
        XCTAssertTrue(exists(locked))
    }

    /// Something else, such as the system's temporary-file cleaner, can delete this run's copy.
    /// The next pass stops tracking it, so Review last capture and Clear let it go.
    func testRetentionForgetsARecoveryCopySomethingElseDeleted() async throws {
        let exports = ExportStore(temporary: scratch)
        let gone = try await exports.prepare()
        await exports.retain(gone)
        let recent = try await exports.prepare()
        await exports.retain(recent)
        let otherRun = try folder("pilcrow-recovery-" + UUID().uuidString)
        try FileManager.default.removeItem(at: gone)

        let removed = await exports.removeStale()
        XCTAssertEqual(removed, Leftovers())
        var held = await exports.holds(gone)
        XCTAssertFalse(held, "A copy that no longer exists is no longer tracked")
        held = await exports.holds(recent)
        XCTAssertTrue(held)
        XCTAssertTrue(exists(recent), "A recent copy stays")
        XCTAssertTrue(exists(otherRun), "A recent copy from another run stays")
        await exports.removeStale(clearAll: true)
        let has = await exports.hasRecoveryCopies()
        XCTAssertFalse(has)
    }

    /// A correctly named copy from an earlier run that can't be opened still holds private data.
    /// Clear must say it failed and stay available; only unsafe names, symlinks and another
    /// running Pilcrow's lock are deliberate skips.
    func testClearReportsARecoveryCopyItCannotOpen() async throws {
        let unreadable = try folder("pilcrow-recovery-" + UUID().uuidString)
        try Data("synthetic message".utf8).write(to: unreadable.appendingPathComponent("message-for-agent.md"))
        let clearable = try folder("pilcrow-recovery-" + UUID().uuidString)
        XCTAssertEqual(chmod(unreadable.path, 0), 0)
        defer { chmod(unreadable.path, 0o700) }

        let exports = ExportStore(temporary: scratch)
        let removed = await exports.removeStale(clearAll: true)
        XCTAssertEqual(removed, Leftovers(failed: true), "Clear must not report success while a copy remains")
        XCTAssertFalse(exists(clearable))
        XCTAssertTrue(exists(unreadable))
        let has = await exports.hasRecoveryCopies()
        XCTAssertTrue(has, "Clear stays available for a retry")

        XCTAssertEqual(chmod(unreadable.path, 0o700), 0)
        let retried = await exports.removeStale(clearAll: true)
        XCTAssertEqual(retried, Leftovers())
        XCTAssertFalse(exists(unreadable))
    }

    func testClearReportsAnOutboxCaptureItCannotOpen() async throws {
        let root = scratch.appendingPathComponent("Pilcrow/Outbox")
        let store = OutboxStore(root: root)
        let unreadable = UUID(), clearable = UUID()
        for id in [unreadable, clearable] {
            _ = try await store.prepare(id)
            await store.releaseExport(id)
        }
        let locked = store.folder(for: unreadable)
        try Data("synthetic message".utf8).write(to: locked.appendingPathComponent("message-for-agent.md"))
        XCTAssertEqual(chmod(locked.path, 0), 0)
        defer { chmod(locked.path, 0o700) }

        var left = await store.prune(clearAll: true)
        XCTAssertEqual(left, Leftovers(failed: true), "Clear must not report success while a capture remains")
        XCTAssertFalse(exists(store.folder(for: clearable)))
        XCTAssertTrue(exists(locked))
        let has = await store.hasClearableCaptures()
        XCTAssertTrue(has, "Clear stays available for a retry")

        // Another running Pilcrow's lock is not a failure. Clear leaves the capture, says so
        // and stays available.
        XCTAssertEqual(chmod(locked.path, 0o700), 0)
        let descriptor = open(locked.path, O_RDONLY | O_DIRECTORY)
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
        left = await store.prune(clearAll: true)
        XCTAssertEqual(left, Leftovers(busy: [unreadable]))
        XCTAssertTrue(exists(locked))
        close(descriptor)
        left = await store.prune(clearAll: true)
        XCTAssertEqual(left, Leftovers())
        XCTAssertFalse(exists(locked))
    }

    /// A recovery copy exists because the outbox save failed, so Settings offers Clear
    /// for recovery copies even when the outbox is empty or missing.
    func testSettingsOffersClearForRecoveryCopies() async throws {
        let exports = ExportStore(temporary: scratch)
        var has = await exports.hasRecoveryCopies()
        XCTAssertFalse(has)

        _ = try folder("pilcrow-recovery-notes")
        let target = try folder("target")
        try FileManager.default.createSymbolicLink(at: scratch.appendingPathComponent("pilcrow-recovery-" + UUID().uuidString),
                                                   withDestinationURL: target)
        has = await exports.hasRecoveryCopies()
        XCTAssertFalse(has, "Clear leaves other names and symlinks alone")

        let own = try await exports.prepare()
        await exports.retain(own)
        has = await exports.hasRecoveryCopies()
        XCTAssertTrue(has, "This run's copy")
        await exports.removeStale(clearAll: true)
        has = await exports.hasRecoveryCopies()
        XCTAssertFalse(has)

        let leftover = try folder("pilcrow-recovery-" + UUID().uuidString)
        has = await exports.hasRecoveryCopies()
        XCTAssertTrue(has, "A copy from an earlier run")

        // Another running Pilcrow keeps its own copy locked. Clear can't remove it, so Clear stays
        // available to try again once that Pilcrow lets go.
        let descriptor = open(leftover.path, O_RDONLY | O_DIRECTORY)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
        defer { close(descriptor) }
        has = await exports.hasRecoveryCopies()
        XCTAssertTrue(has)
        XCTAssertTrue(exists(leftover), "Asking never removes anything")
    }
}
