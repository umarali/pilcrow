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
        let cancelled = expectation(description: "late preparation cancelled")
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
        let preparation = Task { _ = try? await VoiceNarration.prepare(analyzer, within: limit) }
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
        let format = try await VoiceNarration.prepare(ready, in: session, within: .milliseconds(50))
        XCTAssertIdentical(format, session)
        XCTAssertEqual(ready.formatsReturned, 0, "The session already has its format")
        XCTAssertEqual(ready.preparations, 1)

        let hung = FakeAnalyzer(hangsOn: .prepare)
        let preparation = Task { () -> Error? in
            do { _ = try await VoiceNarration.prepare(hung, in: session, within: .milliseconds(50)); return nil }
            catch { return error }
        }
        let failure = await preparation.value
        XCTAssertEqual(failure as? VoiceFailure, .analyzer)
        hung.finishLate()
    }

    func testPreparedAnalyzerKeepsItsFormat() async throws {
        let analyzer = FakeAnalyzer()
        let format = try await VoiceNarration.prepare(analyzer, within: .milliseconds(50))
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

    /// Returns how preparation ended, failing the test if it is still waiting after two seconds.
    private func failure(preparing analyzer: FakeAnalyzer, within limit: Duration,
                         cancelling: Bool = false) async -> Error? {
        let preparation = Task { () -> Error? in
            do {
                _ = try await VoiceNarration.prepare(analyzer, within: limit)
                return nil
            } catch {
                return error
            }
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
private final class FakeAnalyzer: AnalyzerPreparation {
    enum Step { case format, prepare }

    let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
    var cancelled: () -> Void = {}
    private(set) var cancellations = 0
    private(set) var formatsReturned = 0
    private(set) var preparations = 0
    private(set) var workerCancelled = false
    var isHanging: Bool { hung != nil }
    private let hangsOn: Step?
    private var hung: CheckedContinuation<Void, Never>?

    init(hangsOn: Step? = nil) { self.hangsOn = hangsOn }

    func preferredFormat() async -> AVAudioFormat? {
        if hangsOn == .format { await hang() }
        formatsReturned += 1
        return format
    }

    func prepare(in format: AVAudioFormat) async throws {
        preparations += 1
        if hangsOn == .prepare { await hang() }
    }

    func cancelAnalyzer() async {
        cancellations += 1
        cancelled()
    }

    func finishLate() {
        hung?.resume()
        hung = nil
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
