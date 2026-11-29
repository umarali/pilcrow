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

    func testPreparedAnalyzerKeepsItsFormat() async throws {
        let analyzer = FakeAnalyzer()
        let format = try await VoiceNarration.prepare(analyzer, within: .milliseconds(50))
        XCTAssertIdentical(format, analyzer.format)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(analyzer.cancellations, 0)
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
    private let hangsOn: Step?
    private var hung: CheckedContinuation<Void, Never>?

    init(hangsOn: Step? = nil) { self.hangsOn = hangsOn }

    func preferredFormat() async -> AVAudioFormat? {
        if hangsOn == .format { await hang() }
        return format
    }

    func prepare(in format: AVAudioFormat) async throws {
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

    private func hang() async {
        await withCheckedContinuation { hung = $0 }
    }
}
