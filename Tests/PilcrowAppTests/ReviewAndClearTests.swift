import AppKit
import XCTest
import Foundation
import PilcrowCore
@testable import PilcrowApp

/// Review's hold, Clear's report and Send's handoff, through the delegate and capture that use
/// them. Disposable folders only, Review's window is never shown and nothing is launched.
final class ReviewAndClearTests: XCTestCase {
    private var scratch: URL!
    private var root: URL { scratch.appendingPathComponent("Pilcrow/Outbox") }

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory.appendingPathComponent("pilcrow-review-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    private func backdate(_ url: URL, hours: Double) throws {
        try FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(-hours * 60 * 60)],
                                              ofItemAtPath: url.path)
    }

    private func approval(_ id: UUID, folder: URL, finishedAt: Date = Date(),
                          attachments: [OutboxManifest.Attachment] = [], imageData: [Data] = []) -> ApprovalExport {
        ApprovalExport(id: id, folder: folder, text: "Synthetic text", attachments: attachments, imageData: imageData,
                       marks: [], spokenSummary: "", hudAnchor: .zero, finishStartedAt: 0, finishedAt: finishedAt)
    }

    /// A published outbox capture, as Finish leaves it.
    @MainActor
    private func published(in store: OutboxStore, exports: ExportStore,
                           apps: any AppLookup & Sendable = WorkspaceApps(),
                           handoff: @escaping @MainActor (URL, URL) async throws -> Void = { _, _ in }) async throws -> FinishedCapture {
        let id = UUID()
        let item = try await store.prepare(id)
        let capture = approval(id, folder: item)
        _ = try await store.create(capture, imageData: [], destination: .clipboard, project: nil, shellPath: "/bin/zsh")
        return FinishedCapture(approval: capture, outbox: store, exports: exports, shellPath: "/bin/zsh",
                               published: true, apps: apps, handoff: handoff)
    }

    /// What another running Pilcrow would see when it tries to lock the folder.
    private func lockState(_ url: URL) -> String {
        switch FolderLock.acquire(url) {
        case .locked(let descriptor): close(descriptor); return "free"
        case .busy: return "busy"
        case .skipped: return "gone"
        case .failed: return "failed"
        }
    }

    @MainActor
    private func delegate(outbox: OutboxStore, exports: ExportStore) -> (AppDelegate, NSMenuItem, Previews) {
        _ = NSApplication.shared
        let previews = Previews()
        let delegate = AppDelegate(outbox: outbox, exports: exports, makeReview: { capture, events in
            let review = FakeReview(capture: capture, events: events)
            previews.shown.append(review)
            return review
        })
        let menu = delegate.makeStatusMenu()
        let result = menu.items.first { $0.title.isEmpty && !$0.isSeparatorItem }!
        return (delegate, result, previews)
    }

    @MainActor
    final class Previews { var shown: [FakeReview] = [] }

    /// Review without a window: records whether the delegate showed it.
    @MainActor
    final class FakeReview: ReviewPresenting {
        let capture: FinishedCapture
        let events: ReviewEvents
        var isSending = false
        private(set) var shown = 0
        init(capture: FinishedCapture, events: ReviewEvents) {
            self.capture = capture
            self.events = events
        }
        func show() { shown += 1 }
        func bringForward() {}
        func cancel() { events.finished() }
    }

    // MARK: Clear reports what another Pilcrow keeps

    /// Another Pilcrow shows a capture in Review. Clear removes everything else, says one
    /// capture is still there, stays available, and clears it once that Review closes.
    @MainActor
    func testClearReportsACaptureAnotherPilcrowHasOpenInReview() async throws {
        let other = OutboxStore(root: root), store = OutboxStore(root: root)
        let exports = ExportStore(temporary: scratch)
        let held = UUID(), clearable = UUID()
        for id in [held, clearable] {
            _ = try await other.prepare(id)
            await other.releaseExport(id)
        }
        let holding = await other.hold(held)
        XCTAssertEqual(holding, .held)

        let (delegate, result, _) = delegate(outbox: store, exports: exports)
        await delegate.clearSentCaptures()?.value
        XCTAssertFalse(exists(store.folder(for: clearable)))
        XCTAssertTrue(exists(store.folder(for: held)), "Another Pilcrow's Review keeps its capture")
        XCTAssertEqual(result.title, "Couldn’t clear 1 capture another Pilcrow is using")
        var offered = await store.hasClearableCaptures()
        XCTAssertTrue(offered, "Clear stays available for a retry")

        await other.release(held)
        await delegate.clearSentCaptures()?.value
        XCTAssertFalse(exists(store.folder(for: held)))
        XCTAssertEqual(result.title, "Cleared recent captures")
        offered = await store.hasClearableCaptures()
        XCTAssertFalse(offered)
    }

    func testClearReportNamesWhatRemains() {
        let one = UUID(), two = UUID()
        XCTAssertEqual(Leftovers().report, "Cleared recent captures")
        XCTAssertEqual(Leftovers(busy: [one]).report, "Couldn’t clear 1 capture another Pilcrow is using")
        XCTAssertEqual(Leftovers(busy: [one, two]).report, "Couldn’t clear 2 captures another Pilcrow is using")
        XCTAssertEqual(Leftovers(failed: true).adding(Leftovers(busy: [one])).report, "Couldn’t clear some recent captures")
        XCTAssertEqual(Leftovers(busy: [one]).adding(Leftovers(busy: [one, two])), Leftovers(busy: [one, two]),
                       "A capture both stores keep counts once")
    }

    // MARK: Review of a recovery copy while the outbox is unavailable

    /// The documented setup: a regular file named Outbox. Review opens on the recovery copy.
    /// Restoring the outbox and sending publishes the capture, and Review's hold covers the
    /// new outbox folder until Review closes.
    @MainActor
    func testReviewOpensARecoveryCopyBeforeTheOutboxIsRestored() async throws {
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: root)
        let store = OutboxStore(root: root), other = OutboxStore(root: root)
        let exports = ExportStore(temporary: scratch)
        let copy = try await exports.prepare()
        await exports.retain(copy)
        let bytes = Data("synthetic".utf8)
        try bytes.write(to: copy.appendingPathComponent("frame-1.png"))
        let id = UUID()
        let capture = FinishedCapture(approval: approval(id, folder: copy, attachments: [.init(name: "frame-1.png", kind: .frame)],
                                                         imageData: [bytes]),
                                      outbox: store, exports: exports, shellPath: "/bin/zsh", published: false)
        let (delegate, result, previews) = delegate(outbox: store, exports: exports)
        delegate.finishedCapture = capture
        await delegate.review(capture)?.value
        XCTAssertEqual(previews.shown.map(\.shown), [1], "The recovery copy is intact; Review opens")
        XCTAssertTrue(delegate.finishedCapture === capture, "Copy, Finder and retry stay reachable")
        XCTAssertNotEqual(result.title, "Capture no longer available")

        // The outbox comes back while Review is open; a send publishes the capture.
        try FileManager.default.removeItem(at: root)
        _ = try await capture.send(to: .clipboard, project: nil)
        let item = store.folder(for: id)
        XCTAssertTrue(exists(item.appendingPathComponent("manifest.json")))
        XCTAssertEqual(lockState(item), "busy", "Review's hold now covers the published folder")
        let left = await other.prune(clearAll: true)
        XCTAssertEqual(left, Leftovers(busy: [id]))
        XCTAssertTrue(exists(item))
        await capture.release()
        XCTAssertEqual(lockState(item), "free")
    }

    // MARK: Review never holds a folder removed while it was locking

    /// Another Pilcrow removes the folder after Review opened it and before Review locked it.
    /// The lock would protect a deleted directory, so Review reports the capture gone. A folder
    /// replaced under the same name counts as gone too.
    @MainActor
    func testReviewHoldRejectsAFolderRemovedBetweenOpenAndLock() async throws {
        for replace in [false, true] {
            let race = Race { url in
                try? FileManager.default.removeItem(at: url)
                if replace { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: false) }
            }
            let store = OutboxStore(root: root, holdOpened: { race.run($0) })
            let capture = try await published(in: store, exports: ExportStore(temporary: scratch))
            race.armed = true
            let held = await capture.hold()
            XCTAssertEqual(held, .gone, replace ? "A replacement is not the capture Review shows" : "Review must not open on deleted files")
        }
    }

    /// A folder another Pilcrow has locked for a moment, such as its Settings checking Clear,
    /// is busy, not gone: Review keeps the capture and opens on the next try.
    @MainActor
    func testBusyReviewKeepsTheCaptureForAnotherTry() async throws {
        let store = OutboxStore(root: root)
        let exports = ExportStore(temporary: scratch)
        let capture = try await published(in: store, exports: exports)
        let (delegate, result, previews) = delegate(outbox: store, exports: exports)
        delegate.finishedCapture = capture
        let descriptor = open(capture.approval.folder.path, O_RDONLY | O_DIRECTORY)
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
        await delegate.review(capture)?.value
        XCTAssertTrue(previews.shown.isEmpty)
        XCTAssertEqual(result.title, "Capture busy. Try again.")
        XCTAssertTrue(delegate.finishedCapture === capture)
        close(descriptor)
        await delegate.review(capture)?.value
        XCTAssertEqual(previews.shown.count, 1)
    }

    // MARK: A first Review checks age

    /// More than 24 hours after Finish, before the hourly pass, a first Review stays closed,
    /// whether the folder's date or the Finish time says so. A Review opened earlier keeps it.
    @MainActor
    func testFirstReviewOfAnExpiredCaptureStaysClosed() async throws {
        let store = OutboxStore(root: root)
        let exports = ExportStore(temporary: scratch)
        let backdated = try await published(in: store, exports: exports)
        try backdate(backdated.approval.folder, hours: 25)
        let (delegate, result, previews) = delegate(outbox: store, exports: exports)
        delegate.finishedCapture = backdated
        await delegate.review(backdated)?.value
        XCTAssertTrue(previews.shown.isEmpty, "A first Review must not protect an expired capture")
        XCTAssertEqual(result.title, "Capture no longer available")
        XCTAssertNil(delegate.finishedCapture)
        XCTAssertEqual(lockState(backdated.approval.folder), "free")
        _ = await store.pruneBeforeSend()
        XCTAssertFalse(exists(backdated.approval.folder), "The next pass removes it")

        let dayOld = Date().addingTimeInterval(-25 * 60 * 60)
        let wordsOnly = UUID()
        let words = FinishedCapture(approval: approval(wordsOnly, folder: store.folder(for: wordsOnly), finishedAt: dayOld),
                                    outbox: store, exports: exports, shellPath: "/bin/zsh", published: false)
        var held = await words.hold()
        XCTAssertEqual(held, .gone)

        let copy = try await exports.prepare()
        await exports.retain(copy)
        try backdate(copy, hours: 25)
        let recovered = FinishedCapture(approval: approval(UUID(), folder: copy), outbox: store, exports: exports,
                                        shellPath: "/bin/zsh", published: false)
        held = await recovered.hold()
        XCTAssertEqual(held, .gone)

        // Opened at 23 hours and still open at 25: a second hold keeps it.
        let early = FinishedCapture(approval: approval(UUID(), folder: copy, finishedAt: dayOld), outbox: store,
                                    exports: exports, shellPath: "/bin/zsh", published: false)
        held = await early.hold(now: { dayOld.addingTimeInterval(23 * 60 * 60) })
        XCTAssertEqual(held, .held)
        held = await early.hold()
        XCTAssertEqual(held, .held)
    }

    // MARK: Review and Start don't overlap

    /// The receipt can be clicked while Start waits for its permission check. Review stays
    /// closed and takes no hold, so the session can't open with Review on screen.
    @MainActor
    func testReviewStaysClosedWhileStartChecksPermissions() async throws {
        let store = OutboxStore(root: root)
        let exports = ExportStore(temporary: scratch)
        let capture = try await published(in: store, exports: exports)
        let (delegate, _, previews) = delegate(outbox: store, exports: exports)
        delegate.finishedCapture = capture
        delegate.checkingStart = true
        XCTAssertNil(delegate.review(capture))
        XCTAssertTrue(previews.shown.isEmpty)
        XCTAssertEqual(lockState(capture.approval.folder), "free")

        delegate.checkingStart = false
        let older = try await published(in: store, exports: exports)
        XCTAssertNil(delegate.review(older), "Only the last capture opens")
        await delegate.review(capture)?.value
        XCTAssertEqual(previews.shown.map(\.shown), [1])
        XCTAssertEqual(lockState(capture.approval.folder), "busy", "Review holds its capture through the store")
        XCTAssertNil(delegate.review(capture), "Review is already open")

        // Closing Review lets go of the hold.
        previews.shown[0].cancel()
        let deadline = Date().addingTimeInterval(5)
        while lockState(capture.approval.folder) != "free", Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(lockState(capture.approval.folder), "free")
    }

    /// While the stores take the hold, Start begins or the hourly pass lets the capture go.
    /// Review then lets go of the hold and stays closed.
    @MainActor
    func testReviewSupersededDuringItsHoldLetsGo() async throws {
        for supersede in ["start", "forget"] {
            let gate = Gate()
            let store = OutboxStore(root: root, holdOpened: { _ in gate.pause() })
            let exports = ExportStore(temporary: scratch)
            let capture = try await published(in: store, exports: exports)
            let (delegate, _, previews) = delegate(outbox: store, exports: exports)
            delegate.finishedCapture = capture
            gate.armed = true
            let opening = try XCTUnwrap(delegate.review(capture))
            let paused = await Task.detached { gate.waitUntilPaused() }.value
            XCTAssertTrue(paused, "\(supersede): Review takes its hold through the store")
            if supersede == "start" { delegate.checkingStart = true } else { delegate.finishedCapture = nil }
            gate.proceed.signal()
            await opening.value
            XCTAssertTrue(previews.shown.isEmpty, supersede)
            XCTAssertEqual(lockState(capture.approval.folder), "free", "\(supersede): the hold is released")
        }
    }

    // MARK: Recovery copies: Discard, unreadable items, a peer's Clear, replaced folders

    /// A recovery copy whose frame exists only in the recovery folder, not yet published.
    @MainActor
    private func recoveryCopy(_ id: UUID = UUID(), store: OutboxStore, exports: ExportStore,
                              finishedAt: Date = Date()) async throws -> FinishedCapture {
        let bytes = Data("synthetic".utf8)
        let original = approval(id, folder: store.folder(for: id), finishedAt: finishedAt,
                                attachments: [.init(name: "frame-1.png", kind: .frame)], imageData: [bytes])
        let recovered = try await exports.recover(original)
        return FinishedCapture(approval: recovered, outbox: store, exports: exports, shellPath: "/bin/zsh", published: false)
    }

    /// The documented recovery setup, a regular file named Outbox, has no outbox item to
    /// unpublish. Discard deletes the recovery copy instead of rolling back.
    @MainActor
    func testDiscardRemovesARecoveryCopyWhileOutboxIsAFile() async throws {
        try FileManager.default.createDirectory(at: root.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: root)
        let store = OutboxStore(root: root)
        let exports = ExportStore(temporary: scratch)
        let capture = try await recoveryCopy(store: store, exports: exports)
        let message = capture.approval.folder.appendingPathComponent("message-for-agent.md")
        XCTAssertTrue(exists(message))
        try await capture.discard()
        try await capture.finishDiscard()
        XCTAssertFalse(exists(capture.approval.folder))
        let left = try FileManager.default.contentsOfDirectory(atPath: scratch.path).filter { $0.contains("pilcrow-recovery-") }
        XCTAssertEqual(left, [], "The staged recovery copy is deleted too")
    }

    /// An outbox Discard can't search may still hold a published copy, so Discard fails and the
    /// recovery copy stays for another try.
    @MainActor
    func testDiscardKeepsARecoveryCopyWhenTheOutboxCantBeSearched() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = OutboxStore(root: root)
        let exports = ExportStore(temporary: scratch)
        let capture = try await recoveryCopy(store: store, exports: exports)
        XCTAssertEqual(chmod(root.path, 0), 0)
        defer { chmod(root.path, 0o700) }
        do {
            try await capture.discard()
            XCTFail("Discard can't tell whether the outbox still has this capture")
        } catch {}
        XCTAssertTrue(exists(capture.approval.folder.appendingPathComponent("message-for-agent.md")))
        XCTAssertFalse(capture.isDiscarded)
    }

    /// An unpublished outbox item this Pilcrow can't open isn't another Pilcrow's lock. Review
    /// opens on the intact recovery copy, and only a send that publishes reports the outbox.
    @MainActor
    func testAnUnreadableOutboxItemLeavesRecoveryReviewOpen() async throws {
        let store = OutboxStore(root: root)
        let exports = ExportStore(temporary: scratch)
        let id = UUID()
        _ = try await store.prepare(id)
        await store.releaseExport(id)
        let item = store.folder(for: id)
        XCTAssertEqual(chmod(item.path, 0), 0)
        defer { chmod(item.path, 0o700) }
        let capture = try await recoveryCopy(id, store: store, exports: exports)
        let (delegate, result, previews) = delegate(outbox: store, exports: exports)
        delegate.finishedCapture = capture
        await delegate.review(capture)?.value
        XCTAssertEqual(previews.shown.map(\.shown), [1], "The recovery copy is intact; Review opens")
        XCTAssertNotEqual(result.title, "Capture busy. Try again.")
        do {
            _ = try await capture.send(to: .clipboard, project: nil)
            XCTFail("Publishing into an unreadable item must fail")
        } catch {}
        XCTAssertTrue(exists(capture.approval.folder.appendingPathComponent("message-for-agent.md")))
        previews.shown.first?.cancel()
    }

    /// A published capture this Pilcrow can't open says so instead of "busy".
    @MainActor
    func testAnUnreadableOutboxCaptureIsNotBusy() async throws {
        let store = OutboxStore(root: root)
        let exports = ExportStore(temporary: scratch)
        let capture = try await published(in: store, exports: exports)
        XCTAssertEqual(chmod(capture.approval.folder.path, 0), 0)
        defer { chmod(capture.approval.folder.path, 0o700) }
        let held = await capture.hold()
        XCTAssertNotEqual(held, .busy)
        XCTAssertNotEqual(held, .held)
    }

    /// Another Pilcrow clears the published copy after Review let go. Review opens again on the
    /// recovery copy and Send publishes it again, still dated from Finish.
    @MainActor
    func testRecoverySendRepublishesAfterAnotherPilcrowClearsTheOutbox() async throws {
        let store = OutboxStore(root: root), other = OutboxStore(root: root)
        let exports = ExportStore(temporary: scratch)
        let finishedAt = Date().addingTimeInterval(-2 * 60 * 60)
        let capture = try await recoveryCopy(store: store, exports: exports, finishedAt: finishedAt)
        let item = store.folder(for: capture.approval.id)
        var held = await capture.hold()
        XCTAssertEqual(held, .held)
        _ = try await capture.send(to: .clipboard, project: nil)
        XCTAssertTrue(exists(item.appendingPathComponent("manifest.json")))
        await capture.release()
        _ = await other.prune(clearAll: true)
        XCTAssertFalse(exists(item))

        held = await capture.hold()
        XCTAssertEqual(held, .held)
        _ = try await capture.send(to: .clipboard, project: nil)
        let manifest = try OutboxManifest.decoder().decode(OutboxManifest.self,
            from: Data(contentsOf: item.appendingPathComponent("manifest.json")))
        XCTAssertEqual(manifest.createdAt.timeIntervalSince1970, finishedAt.timeIntervalSince1970, accuracy: 1)
        let created = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: item.path)[.creationDate] as? Date)
        XCTAssertEqual(created.timeIntervalSince1970, finishedAt.timeIntervalSince1970, accuracy: 1,
                       "The republished folder ages from Finish")
        XCTAssertEqual(lockState(item), "busy", "Review's hold covers the republished folder")
        await capture.release()
        XCTAssertEqual(lockState(item), "free")
    }

    /// The recovery folder was moved away and an empty folder took its name. The lock still
    /// covers the moved folder, so Review must not open on the empty one.
    @MainActor
    func testRecoveryHoldRejectsAReplacedFolder() async throws {
        let store = OutboxStore(root: root)
        let exports = ExportStore(temporary: scratch)
        let capture = try await recoveryCopy(store: store, exports: exports)
        let copy = capture.approval.folder
        try FileManager.default.moveItem(at: copy, to: scratch.appendingPathComponent("moved", isDirectory: true))
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: false)
        let held = await capture.hold()
        XCTAssertEqual(held, .gone, "A replacement is not the copy Review shows")
    }

    // MARK: A first Review that crosses expiry while locking

    /// Review is asked for just before expiry and waits between open and lock until after it.
    /// It stays closed, by Finish time or by the folder's date, and leaves no lock behind.
    @MainActor
    func testAFirstReviewThatCrossesExpiryWhileLockingStaysClosed() async throws {
        for basis in ["finish", "folder"] {
            let gate = Gate()
            let store = OutboxStore(root: root, holdOpened: { _ in gate.pause() })
            let exports = ExportStore(temporary: scratch)
            let id = UUID()
            let item = try await store.prepare(id)
            // Finish time is exact; a folder date may be stored to the second, so it gets more room.
            let finishedAt = basis == "finish" ? Date().addingTimeInterval(0.5 - DeliveryText.retention) : Date()
            let capture = approval(id, folder: item, finishedAt: finishedAt)
            _ = try await store.create(capture, imageData: [], destination: .clipboard, project: nil, shellPath: "/bin/zsh")
            if basis == "folder" {
                try FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(1.5 - DeliveryText.retention)],
                                                      ofItemAtPath: item.path)
            }
            let finished = FinishedCapture(approval: capture, outbox: store, exports: exports, shellPath: "/bin/zsh",
                                           published: true)
            gate.armed = true
            let holding = Task { await finished.hold() }
            let paused = await Task.detached { gate.waitUntilPaused() }.value
            XCTAssertTrue(paused, basis)
            try await Task.sleep(for: .milliseconds(basis == "finish" ? 700 : 1600))
            gate.proceed.signal()
            let held = await holding.value
            XCTAssertEqual(held, .gone, "\(basis): the hold was granted after expiry")
            XCTAssertEqual(lockState(item), "free", "\(basis): the provisional lock is released")
        }
    }

    // MARK: Clear counts captures, not folders

    /// Another Pilcrow shows a recovered capture it has since published, so it keeps both the
    /// recovery folder and the outbox folder. Clear reports one capture.
    @MainActor
    func testClearCountsACaptureWithRecoveryAndOutboxFoldersOnce() async throws {
        let otherOutbox = OutboxStore(root: root), otherExports = ExportStore(temporary: scratch)
        let capture = try await recoveryCopy(store: otherOutbox, exports: otherExports)
        let held = await capture.hold()
        XCTAssertEqual(held, .held)
        _ = try await capture.send(to: .clipboard, project: nil)

        let (delegate, result, _) = delegate(outbox: OutboxStore(root: root), exports: ExportStore(temporary: scratch))
        await delegate.clearSentCaptures()?.value
        XCTAssertTrue(exists(capture.approval.folder))
        XCTAssertTrue(exists(otherOutbox.folder(for: capture.approval.id)))
        XCTAssertEqual(result.title, "Couldn’t clear 1 capture another Pilcrow is using")
        await capture.release()
    }

    // MARK: Send hands off after an off-main lookup

    /// Review's send resolves the terminal off the main thread, then hands the script to it.
    @MainActor
    func testSendResolvesTheTerminalOffMainThenHandsOff() async throws {
        let store = OutboxStore(root: root)
        // A path that doesn't exist, so even a handoff that bypassed the fake can't launch anything.
        let ghostty = scratch.appendingPathComponent("Missing/Ghostty.app", isDirectory: true)
        let lookup = RecordingApps(handler: ghostty)
        final class Handoffs { var opened: [(URL, URL)] = [] }
        let handoffs = Handoffs()
        let capture = try await published(in: store, exports: ExportStore(temporary: scratch), apps: lookup) { script, terminal in
            handoffs.opened.append((script, terminal))
        }
        let project = scratch.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: false)
        _ = try await capture.send(to: .claudeCode, project: project)
        XCTAssertEqual(lookup.reads, [false], "Info.plist is read off the main thread")
        XCTAssertEqual(handoffs.opened.map(\.0), [capture.approval.folder.appendingPathComponent("send.command")])
        XCTAssertEqual(handoffs.opened.map(\.1), [ghostty])
        _ = try await capture.send(to: .claudeCode, project: project)
        XCTAssertEqual(lookup.reads, [false, false], "Fresh on each send")
    }
}

/// Runs `action` once on the next hold, between open and lock.
private final class Race: @unchecked Sendable {
    private let lock = NSLock()
    private var _armed = false
    var armed: Bool {
        get { lock.withLock { _armed } }
        set { lock.withLock { _armed = newValue } }
    }
    private let action: (URL) -> Void
    init(_ action: @escaping (URL) -> Void) { self.action = action }
    func run(_ url: URL) {
        guard lock.withLock({ defer { _armed = false }; return _armed }) else { return }
        action(url)
    }
}

/// Pauses the next hold between open and lock until the test lets it continue.
private final class Gate: @unchecked Sendable {
    let reached = DispatchSemaphore(value: 0)
    let proceed = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var _armed = false
    var armed: Bool {
        get { lock.withLock { _armed } }
        set { lock.withLock { _armed = newValue } }
    }
    /// Blocks a background thread, never the main one.
    func waitUntilPaused() -> Bool { reached.wait(timeout: .now() + 5) == .success }
    func pause() {
        guard lock.withLock({ defer { _armed = false }; return _armed }) else { return }
        reached.signal()
        proceed.wait()
    }
}

/// Records which thread read the handler's Info.plist.
private final class RecordingApps: AppLookup, @unchecked Sendable {
    let handler: URL
    private let lock = NSLock()
    private var readOnMain: [Bool] = []
    var reads: [Bool] { lock.withLock { readOnMain } }
    init(handler: URL) { self.handler = handler }
    func urlForApplication(toOpen url: URL) -> URL? { handler }
    func urlForApplication(withBundleIdentifier bundleIdentifier: String) -> URL? { nil }
    func bundle(ofApplicationAt url: URL) -> AppBundle? {
        lock.withLock { readOnMain.append(Thread.isMainThread) }
        return AppBundle(identifier: "com.mitchellh.ghostty", version: "1.3.0")
    }
}
