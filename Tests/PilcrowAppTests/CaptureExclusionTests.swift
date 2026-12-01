import AppKit
import PilcrowCore
import XCTest
@testable import PilcrowApp

/// ScreenCaptureKit's inventory is faked: these tests take no screenshot.
final class CaptureExclusionTests: XCTestCase {
    private let pid: pid_t = 4242
    private let other: pid_t = 99
    private let canvas = CaptureExclusion.OwnWindow(id: 10, isVisible: true, isCaption: false)
    private let pill = CaptureExclusion.OwnWindow(id: 11, isVisible: true, isCaption: false)
    private let caption = CaptureExclusion.OwnWindow(id: 12, isVisible: false, isCaption: true)

    private func listed(_ ids: CGWindowID..., owner: pid_t? = nil) -> [CaptureExclusion.ListedWindow] {
        ids.map { .init(id: $0, ownerProcessID: owner) }
    }

    func testListedApplicationIsLeftOutWhole() {
        let plan = CaptureExclusion.plan(processID: pid, listedApplications: [other, pid],
                                         listedWindows: listed(10, 11), own: [canvas, pill, caption])
        XCTAssertEqual(plan, CaptureExclusion(applications: [pid]))
    }

    func testWholeApplicationExclusionCoversBothCopiesButKeepsOtherApps() {
        let peer: pid_t = 73
        let plan = CaptureExclusion.plan(processID: pid, peerProcessIDs: [peer],
                                         listedApplications: [pid, other, peer], listedWindows: [], own: [caption])
        XCTAssertEqual(plan, CaptureExclusion(applications: [pid, peer]))
    }

    func testWindowOwnerIdentifiesAnOtherwiseUnlistedPeer() {
        let windows = [CaptureExclusion.ListedWindow(id: 22, ownerProcessID: 73, ownerBundleID: "org.pilcrow.app")]
        let plan = CaptureExclusion.plan(processID: pid, listedApplications: [pid, other],
                                         listedWindows: windows, own: [caption])
        XCTAssertTrue(plan.missesPeer)
    }

    func testListedPeerIsExcludedWithLocalWindowFallback() {
        let peer: pid_t = 73
        // Even a conflicting owner for a local window number cannot re-include the peer's window.
        let plan = CaptureExclusion.plan(processID: pid, peerProcessIDs: [peer], listedApplications: [other, peer],
                                         listedWindows: listed(10, owner: pid) + listed(11, owner: peer) + listed(50, owner: other),
                                         own: [canvas, pill, caption])
        XCTAssertEqual(plan, CaptureExclusion(applications: [peer], windows: [10], holdsCaption: true))
    }

    func testCompleteInventoryLeavesOutEveryPilcrowWindow() {
        // The caption's owner is missing, as can happen in the fallback; its number still matches.
        let plan = CaptureExclusion.plan(processID: pid, listedApplications: [other],
                                         listedWindows: listed(10, 11, owner: pid) + listed(12) + listed(50, owner: other),
                                         own: [canvas, pill, caption])
        XCTAssertEqual(plan, CaptureExclusion(windows: [10, 11, 12]))
    }

    func testWindowsOwnedByPilcrowButUnknownToAppKitAreLeftOut() {
        let plan = CaptureExclusion.plan(processID: pid, listedApplications: [],
                                         listedWindows: listed(10, 11, 12, 70, owner: pid), own: [canvas, pill, caption])
        XCTAssertEqual(plan.windows, [10, 11, 12, 70])
        XCTAssertFalse(plan.holdsCaption)
    }

    /// The reviewer's case: the hidden caption is missing from the inventory, so a filter of
    /// listed windows can't leave it out if it appears before the still.
    func testCaptionMissingFromTheInventoryIsHeldHidden() {
        let plan = CaptureExclusion.plan(processID: pid, listedApplications: [other],
                                         listedWindows: listed(10, 11, owner: pid), own: [canvas, pill, caption])
        XCTAssertEqual(plan, CaptureExclusion(windows: [10, 11], holdsCaption: true))
    }

    func testVisibleCaptionMissingFromTheInventoryIsHeldHidden() {
        let shown = CaptureExclusion.OwnWindow(id: 12, isVisible: true, isCaption: true)
        let plan = CaptureExclusion.plan(processID: pid, listedApplications: [],
                                         listedWindows: listed(10, 11, owner: pid), own: [canvas, pill, shown])
        XCTAssertEqual(plan, CaptureExclusion(windows: [10, 11], holdsCaption: true))
    }

    func testCaptionWithoutAWindowNumberIsHeldHidden() {
        let unnumbered = CaptureExclusion.OwnWindow(id: nil, isVisible: false, isCaption: true)
        let plan = CaptureExclusion.plan(processID: pid, listedApplications: [],
                                         listedWindows: listed(10, 11, owner: pid), own: [canvas, pill, unnumbered])
        XCTAssertTrue(plan.holdsCaption)
        XCTAssertFalse(plan.missesVisibleWindow)
    }

    /// A visible canvas or pill that the filter can't leave out would be in the PNG, so the frame fails.
    func testVisiblePilcrowWindowMissingFromTheInventoryFailsTheFrame() {
        let plan = CaptureExclusion.plan(processID: pid, listedApplications: [],
                                         listedWindows: listed(11, 12, owner: pid), own: [canvas, pill, caption])
        XCTAssertTrue(plan.missesVisibleWindow)
        XCTAssertFalse(plan.holdsCaption)
    }

    /// Settings, Review and the receipt can't open during a session, so a hidden one doesn't block the still.
    func testHiddenWindowOtherThanTheCaptionDoesNotBlockTheStill() {
        let settings = CaptureExclusion.OwnWindow(id: 30, isVisible: false, isCaption: false)
        let plan = CaptureExclusion.plan(processID: pid, listedApplications: [],
                                         listedWindows: listed(10, 11, 12, owner: pid), own: [canvas, pill, caption, settings])
        XCTAssertEqual(plan, CaptureExclusion(windows: [10, 11, 12]))
    }
}

/// The capture is a fake operation that never touches ScreenCaptureKit.
@MainActor
final class CaptionHoldTests: XCTestCase {
    func testCaptionStaysHiddenUntilTheStillReturns() async throws {
        let caption = FakeCaption()
        let gate = Gate()
        let resolved = expectation(description: "resolved")
        let task = CaptureTask(caption: caption, completion: { _ in resolved.fulfill() }) { holdCaption in
            XCTAssertTrue(holdCaption())
            XCTAssertTrue(holdCaption(), "A second request keeps the one hold")
            await gate.wait()
            return .failed(.unavailable)
        }
        try await caption.waitUntilHeld()
        XCTAssertEqual(caption.holds, 1)
        gate.open()
        await fulfillment(of: [resolved], timeout: 2)
        XCTAssertEqual(caption.holds, 0)
        _ = task
    }

    /// ScreenCaptureKit can stay suspended. Cancellation or the deadline still ends the hold.
    func testHoldEndsWhenACaptureThatNeverReturnsIsGivenUp() async throws {
        for timesOut in [false, true] {
            let caption = FakeCaption()
            var outcome: CaptureOutcome?
            let task = CaptureTask(caption: caption, timeout: timesOut ? .milliseconds(50) : .seconds(60),
                                   completion: { outcome = $0 }) { holdCaption in
                _ = holdCaption()
                await Gate().wait()
                return .failed(.unavailable)
            }
            try await caption.waitUntilHeld()
            if !timesOut { task.cancel() }
            await task.wait()
            XCTAssertEqual(caption.holds, 0)
            guard case .failed(let failure) = outcome else { return XCTFail("No outcome") }
            XCTAssertEqual(failure, timesOut ? .timedOut : .cancelled)
        }
    }

    func testResolvedCaptureCannotHideTheCaption() async throws {
        let caption = FakeCaption()
        let gate = Gate()
        let refused = expectation(description: "hold refused")
        let task = CaptureTask(caption: caption, completion: { _ in }) { holdCaption in
            await gate.wait()
            XCTAssertFalse(holdCaption())
            refused.fulfill()
            return .failed(.unavailable)
        }
        task.cancel()
        gate.open()
        await fulfillment(of: [refused], timeout: 2)
        XCTAssertEqual(caption.requests, 0)
    }

    /// The panel is never ordered front: a held caption ignores content updates.
    func testHeldCaptionPanelStaysHidden() {
        let panel = LiveWordsPanel(colour: .coral)
        let release = panel.holdHidden()
        panel.update(.showing(.landed(.init(marks: [1], words: "make this blue"))),
                     beside: NSRect(x: 400, y: 20, width: 80, height: 26))
        XCTAssertFalse(panel.isVisible)
        release()
        panel.close()
    }
}

/// The production still path with ScreenCaptureKit and the screens faked: no window is shown
/// and no screenshot is taken.
@MainActor
final class FallbackStillTests: XCTestCase {
    private let frame = Frame(id: UUID(), displayID: 7, boundsInPoints: Size(width: 400, height: 300))

    private func source(_ exclusion: CaptureExclusion, shot: @escaping @MainActor () -> Void) -> StillSource {
        StillSource(
            hasAccess: { true },
            list: { _ in
                .init(exclusion: exclusion) { size, scale in
                    shot()
                    return try XCTUnwrap(Self.image(width: Int(size.width * scale), height: Int(size.height * scale)))
                }
            },
            screen: { _ in (CGSize(width: 400, height: 300), 2) })
    }

    private func capture(_ exclusion: CaptureExclusion, caption: FakeCaption,
                         shot: @escaping @MainActor () -> Void) async -> CaptureOutcome? {
        var outcome: CaptureOutcome?
        let task = CaptureTask(frame: frame, scale: 2, caption: caption,
                               source: source(exclusion, shot: shot)) { outcome = $0 }
        await task.wait()
        return outcome
    }

    /// The caption is missing from the inventory, so it is hidden while the still is taken.
    func testCaptionMissingFromTheInventoryIsHiddenDuringTheStill() async {
        let caption = FakeCaption()
        var holdsAtShot: Int?
        let outcome = await capture(CaptureExclusion(windows: [10, 11], holdsCaption: true), caption: caption) {
            holdsAtShot = caption.holds
        }
        XCTAssertEqual(holdsAtShot, 1, "The caption is hidden when the still is taken")
        guard case .image(let image, _) = outcome else { return XCTFail("No still") }
        XCTAssertEqual(image.width, 800)
        XCTAssertEqual(caption.holds, 0, "Resolving the capture shows the caption again")
    }

    func testListedCaptionIsNotHidden() async {
        let caption = FakeCaption()
        var shots = 0
        let outcome = await capture(CaptureExclusion(windows: [10, 11, 12]), caption: caption) { shots += 1 }
        XCTAssertEqual(shots, 1)
        guard case .image = outcome else { return XCTFail("No still") }
        XCTAssertEqual(caption.requests, 0)
    }

    func testVisiblePilcrowWindowMissingFromTheInventoryTakesNoStill() async {
        let caption = FakeCaption()
        var shots = 0
        let outcome = await capture(CaptureExclusion(windows: [11, 12], missesVisibleWindow: true),
                                    caption: caption) { shots += 1 }
        XCTAssertEqual(shots, 0)
        guard case .failed(let failure) = outcome else { return XCTFail("Took a still") }
        XCTAssertEqual(failure, .unavailable)
        XCTAssertEqual(caption.requests, 0)
    }

    func testMissingPeerSkipsTheShotEvenWhenItHasListedWindows() async {
        let exclude = CaptureExclusion.plan(processID: 1, peerProcessIDs: [2], listedApplications: [1],
                                            listedWindows: [.init(id: 20, ownerProcessID: 2)], own: [])
        let result = await capture(exclude, caption: FakeCaption()) { XCTFail("Unlisted peer could open another window") }
        guard case .failed(.unavailable) = result else { return XCTFail("Expected an unavailable still") }
    }

    func testPeerAppearingDuringShotDiscardsPixelsUnlessItsProcessWasExcluded() async {
        for peerWasExcluded in [false, true] {
            let plan = CaptureExclusion(applications: peerWasExcluded ? [1, 2] : [1])
            var runningPeers = Set<pid_t>()
            var fake = source(plan) { runningPeers.insert(2) }
            fake.peerProcessIDs = { runningPeers }
            let result = await Capture.frame(frame, scale: 2, holdCaption: { true }, source: fake)
            switch (peerWasExcluded, result) {
            case (true, .image), (false, .failed(.unavailable)): break
            default: XCTFail("Wrong outcome for peer in filter: \(peerWasExcluded)")
            }
        }
    }

    private static func image(width: Int, height: Int) -> CGImage? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
    }
}

@MainActor
private final class FakeCaption: CaptionHolding {
    private(set) var holds = 0
    private(set) var requests = 0

    func holdHidden() -> () -> Void {
        requests += 1
        holds += 1
        return { self.holds -= 1 }
    }

    func waitUntilHeld() async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while holds == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(holds, 1)
    }
}

/// Suspends until opened, ignoring cancellation like a stuck ScreenCaptureKit call.
@MainActor
private final class Gate {
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}
