import AVFoundation
import XCTest
@testable import PilcrowApp

@MainActor
final class VoicePreparationTests: XCTestCase {
    func testHungFormatFailsAsAnalyzerAfterTheLimit() async {
        let analyzer = FakeAnalyzer(hangsOn: .format)
        let failure = await failure(preparing: analyzer, within: .milliseconds(50))
        XCTAssertEqual(failure as? VoiceFailure, .analyzer)
        XCTAssertEqual(analyzer.cancellations, 0)
    }

    func testLatePreparationIsCancelledAndReleased() async throws {
        var analyzer: FakeAnalyzer? = FakeAnalyzer(hangsOn: .prepare)
        weak var released = analyzer
        // Once when the caller gives up, again when the preparation finishes anyway.
        let cancelled = expectation(description: "late preparation cancelled")
        cancelled.expectedFulfillmentCount = 2
        analyzer?.cancelled = { cancelled.fulfill() }
        let failure = await failure(preparing: analyzer!, within: .milliseconds(50))
        XCTAssertEqual(failure as? VoiceFailure, .analyzer)

        analyzer?.finishLate()
        analyzer = nil
        await fulfillment(of: [cancelled], timeout: 2)
        let deadline = ContinuousClock.now + .seconds(2)
        while released != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(released)
    }

    func testCancellationEndsAHungPreparation() async {
        let analyzer = FakeAnalyzer(hangsOn: .format)
        let failure = await failure(preparing: analyzer, within: .seconds(60), cancelling: true)
        XCTAssertTrue(failure is CancellationError)
    }

    /// Speech may honour cancellation sometimes, so the worker hears that the caller gave up.
    func testCancellationReachesTheWarmUpWork() async throws {
        try await assertWorkerHearsCancellation(hangingOn: .format, within: .seconds(60), cancelling: true)
        try await assertWorkerHearsCancellation(hangingOn: .prepare, within: .seconds(60), cancelling: true)
    }

    func testTimeoutCancelsTheWarmUpWork() async throws {
        try await assertWorkerHearsCancellation(hangingOn: .format, within: .milliseconds(50), cancelling: false)
        try await assertWorkerHearsCancellation(hangingOn: .prepare, within: .milliseconds(50), cancelling: false)
    }

    private func assertWorkerHearsCancellation(hangingOn step: FakeAnalyzer.Step, within limit: Duration,
                                               cancelling: Bool) async throws {
        let analyzer = FakeAnalyzer(hangsOn: step)
        let preparation = Task { _ = try? await VoiceNarration.prepare(analyzer, within: limit, abandoned: .init(limit: 2)) }
        var deadline = ContinuousClock.now + .seconds(2)
        while !analyzer.isHanging, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(analyzer.isHanging)
        if cancelling { preparation.cancel() }
        await preparation.value
        deadline = ContinuousClock.now + .seconds(2)
        while !analyzer.workerCancelled, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(analyzer.workerCancelled, "\(step) should hear the cancellation")
        analyzer.finishLate()
    }

    func testLateFormatAfterTheLimitIsNotPrepared() async throws {
        try await assertLateFormatIsNotPrepared(within: .milliseconds(50), cancelling: false)
    }

    func testLateFormatAfterCancellationIsNotPrepared() async throws {
        try await assertLateFormatIsNotPrepared(within: .seconds(60), cancelling: true)
    }

    /// A later segment prepares in the session's format, with the same limit as warm-up.
    func testLaterSegmentPreparesInTheSessionFormatWithTheSameLimit() async throws {
        let session = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        let ready = FakeAnalyzer()
        let format = try await VoiceNarration.prepare(ready, in: session, within: .milliseconds(50),
                                                         abandoned: .init(limit: 2))
        XCTAssertIdentical(format, session)
        XCTAssertEqual(ready.formatsReturned, 0, "The session already has its format")
        XCTAssertEqual(ready.preparations, 1)

        let hung = FakeAnalyzer(hangsOn: .prepare)
        let preparation = Task { () -> Error? in
            do { _ = try await VoiceNarration.prepare(hung, in: session, within: .milliseconds(50),
                                                abandoned: .init(limit: 2)); return nil }
            catch { return error }
        }
        let failure = await preparation.value
        XCTAssertEqual(failure as? VoiceFailure, .analyzer)
        hung.finishLate()
    }

    /// Reaching recovery or Stop during preparation must never launch a second, uncounted shutdown.
    func testLaterSegmentTimeoutAndStopLeaveNoUntrackedShutdown() async throws {
        for stopping in [false, true] {
            let segment = FakeAnalyzer(hangsOn: .prepare, shutdown: .failsPrepareAndStallsDuplicate)
            let conversion = try syntheticConversion(for: segment.format)
            let narration = VoiceNarration(sessionStart: 0, changed: { _, _ in })
            let abandoned = VoiceNarration.AbandonedPreparations(limit: 1)
            let analysis = Task {
                await narration.runSegment(segment, needsPreparation: true, conversion: conversion,
                                           format: segment.format, timing: .init(sessionStart: 0, audioStart: 0),
                                           within: stopping ? .seconds(60) : .milliseconds(50), abandoned: abandoned)
            }
            if stopping {
                let deadline = ContinuousClock.now + .seconds(2)
                while !segment.isHanging, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
                XCTAssertTrue(segment.isHanging)
                // This task stands in for the outer analysis task cancelled by Stop.
                analysis.cancel()
                narration.stop()
            }
            let outcome = await analysis.value
            XCTAssertEqual(outcome, .failed(.analyzer))
            let deadline = ContinuousClock.now + .seconds(2)
            while (!segment.prepareReturned || abandoned.outstanding != 0), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(segment.prepareReturned)
            XCTAssertEqual(abandoned.outstanding, 0)
            XCTAssertEqual(segment.cancellations, 1)
            XCTAssertFalse(segment.isShuttingDown, "No shutdown may hang outside the ledger")
            XCTAssertEqual(segment.runs, 0, "An unprepared segment cannot enter analysis")
            segment.finishShutdown()
        }
    }

    func testStopStillShutsDownASegmentWhichStartedAnalysis() async throws {
        let segment = FakeAnalyzer()
        segment.suspendAnalysis = true
        let conversion = try syntheticConversion(for: segment.format)
        let narration = VoiceNarration(sessionStart: 0, changed: { _, _ in })
        let shutdown = expectation(description: "analyzer shutdown")
        segment.cancelled = { shutdown.fulfill() }
        let analysis = Task {
            await narration.runSegment(segment, needsPreparation: true, conversion: conversion,
                                       format: segment.format, timing: .init(sessionStart: 0, audioStart: 0))
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while segment.runs == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(segment.runs, 1)
        analysis.cancel()
        narration.stop()
        let outcome = await analysis.value
        XCTAssertEqual(outcome, .failed(.analyzer))
        await fulfillment(of: [shutdown], timeout: 2)
        XCTAssertEqual(segment.cancellations, 1)
    }

    private func syntheticConversion(for format: AVAudioFormat) throws -> VoiceAudio.Conversion {
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16))
        let packet = VoiceAudio.Packet(buffer: buffer, route: 1, sequence: 0, hostSeconds: 0,
                                       sampleTime: 0, routeLatency: .init(initialState: 0))
        return try VoiceAudio.Conversion(audio: VoiceAudio(), first: packet, destination: format, anchor: 0, ended: {})
    }

    func testPreparedAnalyzerKeepsItsFormat() async throws {
        let analyzer = FakeAnalyzer()
        let format = try await VoiceNarration.prepare(analyzer, within: .milliseconds(50), abandoned: .init(limit: 2))
        XCTAssertIdentical(format, analyzer.format)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(analyzer.cancellations, 0)
    }

    /// Once the caller has given up, a format that arrives later must not load the model.
    private func assertLateFormatIsNotPrepared(within limit: Duration, cancelling: Bool) async throws {
        var analyzer: FakeAnalyzer? = FakeAnalyzer(hangsOn: .format)
        weak var released = analyzer
        _ = await failure(preparing: analyzer!, within: limit, cancelling: cancelling)

        let fake = try XCTUnwrap(analyzer)
        analyzer = nil
        fake.finishLate()
        let deadline = ContinuousClock.now + .seconds(2)
        while fake.formatsReturned == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(fake.formatsReturned, 1)
        XCTAssertEqual(fake.preparations, 0)
        XCTAssertEqual(fake.cancellations, 0)
        _ = consume fake
        let releaseDeadline = ContinuousClock.now + .seconds(2)
        while released != nil, ContinuousClock.now < releaseDeadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(released)
    }

    /// Speech can ignore cancellation and never return from prepare. Giving up must still ask the
    /// analyzer itself to shut down, without waiting for the suspended work.
    func testGivingUpAsksAPermanentlyHungAnalyzerToShutDown() async throws {
        for cancelling in [false, true] {
            let analyzer = FakeAnalyzer(hangsOn: .prepare)
            let failure = await failure(preparing: analyzer, within: cancelling ? .seconds(60) : .milliseconds(50),
                                        cancelling: cancelling, waitForPrepare: true)
            XCTAssertNotNil(failure)
            let deadline = ContinuousClock.now + .seconds(2)
            while analyzer.cancellations == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertEqual(analyzer.cancellations, 1, cancelling ? "after a stop" : "after the timeout")
            XCTAssertTrue(analyzer.isHanging, "The fake keeps ignoring both")
        }
    }

    /// Session after session with a wedged Speech: only `limit` abandoned warm-ups stay suspended.
    /// Later sessions fail as analyzer failures at once and never start more work.
    func testRepeatedSessionsWithAPermanentlyHungAnalyzerAreBounded() async throws {
        let abandoned = VoiceNarration.AbandonedPreparations(limit: 2)
        var analyzers: [FakeAnalyzer] = []
        for _ in 0..<4 {
            let analyzer = FakeAnalyzer(hangsOn: .prepare)
            analyzers.append(analyzer)
            let failure = await failure(preparing: analyzer, within: .milliseconds(50), abandoned: abandoned)
            XCTAssertEqual(failure as? VoiceFailure, .analyzer)
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while analyzers.prefix(2).contains(where: { $0.cancellations == 0 }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(analyzers.map(\.preparations), [1, 1, 0, 0])
        XCTAssertEqual(analyzers.map(\.formatsReturned), [1, 1, 0, 0])
        XCTAssertEqual(analyzers.map(\.cancellations), [1, 1, 0, 0])
        XCTAssertEqual(abandoned.outstanding, 2)

        weak var refused = analyzers[3]
        analyzers.removeLast()
        let releaseDeadline = ContinuousClock.now + .seconds(2)
        while refused != nil, ContinuousClock.now < releaseDeadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertNil(refused, "A refused session holds nothing")
    }

    /// When the analyzer does honour the shutdown, its slot is free for the next session.
    func testHonouredShutdownFreesTheSlot() async throws {
        let abandoned = VoiceNarration.AbandonedPreparations(limit: 1)
        let first = FakeAnalyzer(hangsOn: .prepare, shutdownEndsHang: true)
        _ = await failure(preparing: first, within: .milliseconds(50), abandoned: abandoned)
        let deadline = ContinuousClock.now + .seconds(2)
        while abandoned.outstanding > 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(abandoned.outstanding, 0)

        let second = FakeAnalyzer()
        _ = try await VoiceNarration.prepare(second, within: .milliseconds(50), abandoned: abandoned)
        XCTAssertEqual(second.preparations, 1)
    }

    /// Speech's shutdown can end a hung preparation with an error and then never return itself.
    /// The slot stays taken until both the preparation and that shutdown have returned.
    func testAShutdownThatNeverReturnsKeepsItsSlot() async throws {
        let abandoned = VoiceNarration.AbandonedPreparations(limit: 2)
        var analyzers: [FakeAnalyzer] = []
        for _ in 0..<4 {
            let analyzer = FakeAnalyzer(hangsOn: .prepare, shutdown: .failsPrepareThenHangs)
            analyzers.append(analyzer)
            let failure = await failure(preparing: analyzer, within: .milliseconds(50), abandoned: abandoned)
            XCTAssertEqual(failure as? VoiceFailure, .analyzer)
            guard analyzer.preparations > 0 else { continue }
            let deadline = ContinuousClock.now + .seconds(2)
            while !(analyzer.prepareReturned && analyzer.isShuttingDown), ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertTrue(analyzer.prepareReturned, "The shutdown ends the preparation with an error")
            XCTAssertTrue(analyzer.isShuttingDown, "The shutdown itself is still suspended")
        }
        XCTAssertEqual(analyzers.map(\.preparations), [1, 1, 0, 0])
        XCTAssertEqual(analyzers.map(\.cancellations), [1, 1, 0, 0])
        XCTAssertEqual(abandoned.outstanding, 2)

        analyzers[0].finishShutdown()
        let deadline = ContinuousClock.now + .seconds(2)
        while abandoned.outstanding > 1, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(abandoned.outstanding, 1, "A returned shutdown frees its slot")
        analyzers[1].finishShutdown()
    }

    /// Returns how preparation ended, failing the test if it is still waiting after two seconds.
    private func failure(preparing analyzer: FakeAnalyzer, within limit: Duration, cancelling: Bool = false,
                         waitForPrepare: Bool = false,
                         abandoned: VoiceNarration.AbandonedPreparations = .init(limit: 2)) async -> Error? {
        let preparation = Task { () -> Error? in
            do {
                _ = try await VoiceNarration.prepare(analyzer, within: limit, abandoned: abandoned)
                return nil
            } catch {
                return error
            }
        }
        if waitForPrepare {
            let deadline = ContinuousClock.now + .seconds(2)
            while !analyzer.isHanging, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(5)) }
        }
        if cancelling { preparation.cancel() }
        let ended = expectation(description: "preparation ended")
        Task {
            _ = await preparation.value
            ended.fulfill()
        }
        guard await XCTWaiter().fulfillment(of: [ended], timeout: 2) == .completed else {
            XCTFail("Preparation is still waiting")
            return nil
        }
        return await preparation.value
    }
}

/// Stands in for Speech, which can hang while preparing and ignores cancellation.
@MainActor
private final class FakeAnalyzer: NarrationSegment {
    enum Step { case format, prepare }
    /// What asking the analyzer to shut down does.
    enum Shutdown {
        /// Returns at once and leaves any hang alone.
        case ignored
        /// Returns at once and ends the hang.
        case endsHang
        /// Makes the hung preparation throw, then never returns itself.
        case failsPrepareThenHangs
        case failsPrepareAndStallsDuplicate
    }

    private(set) var runs = 0
    private(set) var outcome: VoiceSegment.Outcome?

    var suspendAnalysis = false
    private var analysisWaiter: CheckedContinuation<Void, Never>?

    func abort() {
        if outcome == nil { outcome = .failed(.analyzer) }
        analysisWaiter?.resume()
        analysisWaiter = nil
    }
    func abortForBacklog() { if outcome == nil { outcome = .failed(.backlog) } }
    func run(_ conversion: VoiceAudio.Conversion, timing: VoiceTiming) async -> VoiceSegment.Outcome {
        runs += 1
        if suspendAnalysis && outcome == nil { await withCheckedContinuation { analysisWaiter = $0 } }
        return outcome ?? .finished
    }

    let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    var cancelled: () -> Void = {}
    private(set) var cancellations = 0
    private(set) var formatsReturned = 0
    private(set) var preparations = 0
    private(set) var prepareReturned = false
    private(set) var workerCancelled = false
    var isHanging: Bool { hung != nil }
    var isShuttingDown: Bool { shutdownHung != nil }
    private let hangsOn: Step?
    private let shutdown: Shutdown
    private var hung: CheckedContinuation<Void, Never>?
    private var shutdownHung: CheckedContinuation<Void, Never>?
    private var prepareFailure: Error?

    init(hangsOn: Step? = nil, shutdownEndsHang: Bool = false) {
        self.hangsOn = hangsOn
        self.shutdown = shutdownEndsHang ? .endsHang : .ignored
    }

    init(hangsOn: Step?, shutdown: Shutdown) {
        self.hangsOn = hangsOn
        self.shutdown = shutdown
    }

    func preferredFormat() async -> AVAudioFormat? {
        if hangsOn == .format { await hang() }
        formatsReturned += 1
        return format
    }

    func prepare(in format: AVAudioFormat) async throws {
        preparations += 1
        defer { prepareReturned = true }
        if hangsOn == .prepare { await hang() }
        if let prepareFailure { throw prepareFailure }
    }

    func cancelAnalyzer() async {
        cancellations += 1
        cancelled()
        switch shutdown {
        case .ignored:
            break
        case .endsHang:
            finishLate()
        case .failsPrepareAndStallsDuplicate:
            if cancellations == 1 {
                prepareFailure = CancellationError()
                finishLate()
            } else {
                await withCheckedContinuation { shutdownHung = $0 }
            }
        case .failsPrepareThenHangs:
            prepareFailure = CancellationError()
            finishLate()
            await withCheckedContinuation { shutdownHung = $0 }
        }
    }

    func finishLate() {
        hung?.resume()
        hung = nil
    }

    func finishShutdown() {
        shutdownHung?.resume()
        shutdownHung = nil
    }

    /// Like Speech, keeps waiting after cancellation, but records that it was asked to stop.
    private func hang() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { hung = $0 }
        } onCancel: {
            Task { @MainActor in self.workerCancelled = true }
        }
    }
}
