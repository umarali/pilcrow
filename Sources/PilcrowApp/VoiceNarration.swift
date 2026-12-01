import AVFoundation
import CoreAudio
import PilcrowCore
import os

let voiceLog = Logger(subsystem: "org.pilcrow.app", category: "voice")

/// The analyzer work that runs before the microphone opens.
@MainActor
protocol AnalyzerPreparation: AnyObject {
    func preferredFormat() async -> AVAudioFormat?
    func prepare(in format: AVAudioFormat) async throws
    func cancelAnalyzer() async
}

@MainActor
protocol NarrationSegment: AnalyzerPreparation {
    var outcome: VoiceSegment.Outcome? { get }
    func abort()
    func abortForBacklog()
    func run(_ conversion: VoiceAudio.Conversion, timing: VoiceTiming) async -> VoiceSegment.Outcome
}

extension VoiceSegment: NarrationSegment {}

@MainActor
final class VoiceNarration {
    enum Feedback: Equatable {
        case off, warming, listening
        case failed(VoiceFailure)
    }

    struct RetryWindow {
        let duration: Duration
        private var attempts: [ContinuousClock.Instant] = []

        init(duration: Duration) { self.duration = duration }

        mutating func count(at now: ContinuousClock.Instant) -> Int {
            attempts.removeAll { now - $0 >= duration }
            return attempts.count
        }

        mutating func record(at now: ContinuousClock.Instant) {
            attempts.append(now)
        }
    }

    enum SegmentAction: Equatable {
        case advance, recover, discardRoute
        case stop(VoiceFailure)
    }

    struct SegmentRecovery {
        private var retries = RetryWindow(duration: .seconds(30))

        mutating func action(for outcome: VoiceSegment.Outcome, activeRoute: Bool,
                             exhaustedInput: Bool, at now: ContinuousClock.Instant) -> SegmentAction {
            let failure: VoiceFailure
            switch (outcome, exhaustedInput) {
            case (.finished, _):
                return .advance
            case (.drainTimedOut, _), (.failed(.analyzer), true):
                guard activeRoute else { return .recover }
                failure = .analyzer
            case (.failed(.backlog), _):
                failure = .backlog
            case (.failed(.conversion), _):
                return .stop(.conversion)
            case (.failed(let reason), _):
                guard activeRoute else { return .discardRoute }
                guard reason == .analyzer, retries.count(at: now) > 0 else { return .stop(reason) }
                failure = reason
            }

            retries.record(at: now)
            return retries.count(at: now) >= 3 ? .stop(failure) : .recover
        }
    }

    struct Transcript {
        private var earlierWords: [TranscriptWord] = []
        var segmentWords: [TranscriptWord] = []

        var words: [TranscriptWord] { earlierWords + segmentWords }

        mutating func retainTimedOutTail() {
            for index in segmentWords.indices { segmentWords[index].isFinal = true }
        }

        mutating func beginSegment(sessionStart: Double, hostSeconds: Double, latency: Double,
                                   previousAudioEnd: Double) -> VoiceTiming {
            let finalized = segmentWords.filter(\.isFinal)
            let lastWordEnd = sessionStart + (finalized.map(\.end).max() ?? -.infinity)
            earlierWords.append(contentsOf: finalized)
            segmentWords = []
            let anchor = VoiceTiming.audioAnchor(hostSeconds: hostSeconds, inputLatency: latency,
                                                 after: max(previousAudioEnd, lastWordEnd))
            return VoiceTiming(sessionStart: sessionStart, audioStart: anchor)
        }
    }

    private struct Input {
        let route: Int
        let device: AudioDeviceID
        let engine: AVAudioEngine
        let node: AVAudioInputNode
        let observer: NSObjectProtocol
        let hardwareFormat: AVAudioFormat
        let tapFormat: AVAudioFormat
        let started: ContinuousClock.Instant
    }

    private let sessionStart: Double
    private let changed: ([TranscriptWord], String?) -> Void
    private let audio = VoiceAudio()
    private var analysis: Task<Void, Never>?
    private var inputCheck: Task<Void, Never>?
    private var finishTask: Task<Void, Never>?
    private var defaultInputListener: AudioObjectPropertyListenerBlock?
    private var input: Input?
    private var route = 0
    private var currentSegment: (any NarrationSegment)?
    private var restarts = RetryWindow(duration: .seconds(60))
    private var transcript = Transcript()
    private var waiter: CheckedContinuation<Void, Never>?
    private var routesEnabled = false
    private var finishing = false
    private var state: Feedback = .off

    private static var defaultInputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    init(sessionStart: Double, changed: @escaping ([TranscriptWord], String?) -> Void) {
        self.sessionStart = sessionStart
        self.changed = changed
    }

    var feedback: Feedback {
        if input != nil, audio.reading.lastBuffer != nil { return .listening }
        return state
    }

    var level: Float { input == nil ? 0 : audio.reading.level }

    func start() {
        // Only Settings can request access or install a model.
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        analysis = Task { [weak self] in await self?.transcribe() }
    }

    private func transcribe() async {
        defer { if !Task.isCancelled { settle() } }
        guard let (model, status) = await VoiceModel.select(), status == .installed,
              !Task.isCancelled else { return }
        let languageCode = model.locale.language.languageCode?.identifier
        state = .warming
        voiceLog.notice("Session clock origin at uptime \(self.sessionStart, privacy: .public)")
        let firstSegment = makeSegment(model)
        let format: AVAudioFormat
        do { format = try await Self.prepare(firstSegment, within: Self.preparationLimit) }
        catch {
            if !Task.isCancelled { report(.analyzer) }
            return
        }
        guard !Task.isCancelled, !finishing else { return }

        routesEnabled = true
        watchDefaultInput()
        openInput()
        var prepared: VoiceSegment? = firstSegment
        var previousEnd = -Double.infinity
        var recovery = SegmentRecovery()
        while !Task.isCancelled, let first = await audio.next() {
            guard !Task.isCancelled else { return }
            guard let hostSeconds = first.hostSeconds else {
                fail(.timing)
                return
            }
            let latency = first.latency
            let hadProvisional = transcript.segmentWords.contains { !$0.isFinal }
            let timing = transcript.beginSegment(sessionStart: sessionStart, hostSeconds: hostSeconds,
                                                 latency: latency, previousAudioEnd: previousEnd)
            if hadProvisional { changed(transcript.words, languageCode) }
            let anchor = timing.audioStart
            voiceLog.notice("First microphone buffer at uptime \(hostSeconds, privacy: .public); input latency \(latency, privacy: .public) s; segment anchor \(anchor, privacy: .public)")
            let segment = prepared ?? makeSegment(model)
            let needsPreparation = prepared == nil
            prepared = nil
            let conversion: VoiceAudio.Conversion
            do {
                conversion = try VoiceAudio.Conversion(audio: audio, first: first, destination: format,
                                                       anchor: anchor, ended: { await segment.limitDrain() })
            } catch {
                fail(.conversion)
                return
            }
            let outcome = await runSegment(segment, needsPreparation: needsPreparation, conversion: conversion,
                                           format: format, timing: timing)
            guard !Task.isCancelled else { return }
            if case .drainTimedOut = outcome {
                transcript.retainTimedOutTail()
                changed(transcript.words, languageCode)
            }

            let action = recovery.action(for: outcome, activeRoute: first.route == input?.route,
                                         exhaustedInput: segment.exhaustedInput, at: .now)
            switch action {
            case .advance:
                break
            case .discardRoute, .recover:
                if action == .discardRoute { audio.discard(route: first.route) }
                voiceLog.notice("Retiring interrupted microphone segment")
            case .stop(let failure):
                fail(failure)
                return
            }
            previousEnd = await conversion.endUptime
            guard !Task.isCancelled else { return }
        }
    }

    /// Preparation owns shutdown until it succeeds. Once analysis starts, its outcome owns
    /// shutdown. Stop and backlog only end the segment, so they cannot queue a second shutdown.
    func runSegment(_ segment: any NarrationSegment, needsPreparation: Bool, conversion: VoiceAudio.Conversion,
                    format: AVAudioFormat, timing: VoiceTiming, within limit: Duration = preparationLimit,
                    abandoned: AbandonedPreparations = .shared) async -> VoiceSegment.Outcome {
        currentSegment = segment
        defer { currentSegment = nil }
        if needsPreparation {
            do { _ = try await Self.prepare(segment, in: format, within: limit, abandoned: abandoned) }
            catch {
                // Backlog or Stop may already have ended the segment while preparation was waiting.
                return segment.outcome ?? .failed(.analyzer)
            }
        }
        let outcome = await segment.run(conversion, timing: timing)
        if outcome != .finished {
            // A stuck shutdown must not delay the next route or Stop.
            Task { await segment.cancelAnalyzer() }
        }
        return outcome
    }

    private static let preparationLimit: Duration = .seconds(10)

    /// Warm-ups the caller gave up on whose work, or the shutdown it asked for, has not returned
    /// yet. Speech can ignore both cancellation and shutdown, so each one may hold its segment for
    /// good. Once `limit` are outstanding, preparation fails at once instead of leaving another
    /// worker or shutdown suspended.
    @MainActor
    final class AbandonedPreparations {
        static let shared = AbandonedPreparations(limit: 2)
        let limit: Int
        fileprivate(set) var outstanding = 0

        init(limit: Int) { self.limit = limit }
    }

    @MainActor
    private final class PreparationWaiter {
        var continuation: CheckedContinuation<AVAudioFormat, Error>?
        /// The format and prepare calls. Cancelled when the caller gives up, in case Speech listens.
        var worker: Task<Void, Never>?
        /// Set while the analyzer prepares, so giving up can ask it to shut down.
        var shutdown: (@MainActor () async -> Void)?
        private var abandoned: AbandonedPreparations?
        /// After giving up: the worker, plus the shutdown it asked for, that haven't returned.
        private var running = 0

        /// Returns false once an earlier outcome has resumed the caller.
        @discardableResult
        func resume(with result: Result<AVAudioFormat, Error>) -> Bool {
            guard let continuation else { return false }
            self.continuation = nil
            continuation.resume(with: result)
            return true
        }

        /// Ends the caller's wait while the work still runs. Asks a preparing analyzer to shut down
        /// on its own task, since the suspended worker can't, and counts the work until both the
        /// worker and that shutdown have returned. A shutdown can end the preparation and then
        /// hang itself.
        func giveUp(with error: Error, counting ledger: AbandonedPreparations) -> Bool {
            guard resume(with: .failure(error)) else { return false }
            worker?.cancel()
            abandoned = ledger
            ledger.outstanding += 1
            running = 1
            if let shutdown {
                running += 1
                Task {
                    await shutdown()
                    self.ended()
                }
            }
            return true
        }

        func workEnded() {
            shutdown = nil
            ended()
        }

        private func ended() {
            guard let abandoned else { return }
            running -= 1
            guard running == 0 else { return }
            abandoned.outstanding -= 1
            self.abandoned = nil
        }
    }

    /// Speech can hang while choosing a format or preparing, and it often ignores cancellation.
    /// Gives up after `limit` or on cancellation, passes the cancellation on to that work and,
    /// if the analyzer is preparing, asks it to shut down. A format that arrives later is not
    /// prepared, and a preparation that finishes later is shut down again; neither reaches the
    /// session. Later segments pass the session's `format`. While `abandoned` is full, fails as
    /// an analyzer failure without starting any work.
    static func prepare(_ segment: some AnalyzerPreparation, in known: AVAudioFormat? = nil,
                        within limit: Duration,
                        abandoned: AbandonedPreparations = .shared) async throws -> AVAudioFormat {
        guard abandoned.outstanding < abandoned.limit else {
            voiceLog.notice("Speech analyzer still busy with \(abandoned.outstanding, privacy: .public) abandoned preparations")
            throw VoiceFailure.analyzer
        }
        let waiter = PreparationWaiter()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiter.continuation = continuation
                let deadline = Task { @MainActor in
                    try await Task.sleep(for: limit)
                    if waiter.giveUp(with: VoiceFailure.analyzer, counting: abandoned) {
                        voiceLog.notice("Speech analyzer preparation timed out")
                    }
                }
                waiter.worker = Task { @MainActor in
                    defer { waiter.workEnded() }
                    do {
                        let found: AVAudioFormat? = if let known { known } else { await segment.preferredFormat() }
                        guard let format = found else { throw VoiceFailure.analyzer }
                        // The caller has given up, so don't load the model for a session that has ended.
                        guard waiter.continuation != nil else {
                            deadline.cancel()
                            return
                        }
                        waiter.shutdown = { await segment.cancelAnalyzer() }
                        try await segment.prepare(in: format)
                        deadline.cancel()
                        // Preparation can finish after the early shutdown. Both calls belong to
                        // the waiter and its slot stays taken until both return.
                        if !waiter.resume(with: .success(format)) { await segment.cancelAnalyzer() }
                    } catch {
                        deadline.cancel()
                        // A partial preparation may also need cleanup after a framework error.
                        // If a timeout or Stop already took ownership, it has requested shutdown.
                        _ = waiter.giveUp(with: error, counting: abandoned)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor in _ = waiter.giveUp(with: CancellationError(), counting: abandoned) }
        }
    }

    private(set) var voiceResults = VoiceRecording.Results()

    private func makeSegment(_ model: VoiceModel) -> VoiceSegment {
        let languageCode = model.locale.language.languageCode?.identifier
        return VoiceSegment(model: model, record: { [weak self] result in
            self?.voiceResults.append(result)
        }) { [weak self] words in
            guard let self else { return }
            self.transcript.segmentWords = words
            self.changed(self.transcript.words, languageCode)
        }
    }

    static func logResult(start: Double, end: Double, isFinal: Bool, finalThrough: Double, wordCount: Int) {
        voiceLog.debug("Result range \(start, privacy: .public)–\(end, privacy: .public) s, isFinal \(isFinal, privacy: .public), finalization time \(finalThrough, privacy: .public) s, word count \(wordCount, privacy: .public)")
    }

    private func openInput() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
              let device = Self.defaultInputDevice() else {
            report(.device)
            return
        }

        let engine = AVAudioEngine()
        let node = engine.inputNode
        let hardware = node.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else {
            report(.device)
            return
        }
        let format = node.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            report(.device)
            return
        }

        state = .warming
        route += 1
        let route = self.route
        // The tap can start delivering before engine.start() returns. Its packets
        // share the latency measured after startup, before narration reads the anchor.
        let latency = OSAllocatedUnfairLock(initialState: 0.0)
        let audio = self.audio
        audio.open(route: route)
        let tap: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void = { [weak self] buffer, time in
            do { try audio.append(buffer, at: time, route: route, latency: latency) }
            catch {
                Task { @MainActor [weak self] in
                    guard self?.input?.route == route else { return }
                    self?.fail(.conversion)
                }
            }
        }
        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.inputConfigurationChanged(route: route)
            }
        }
        node.installTap(onBus: 0, bufferSize: 2048, format: nil, block: tap)
        do { try engine.start() }
        catch {
            NotificationCenter.default.removeObserver(observer)
            engine.stop()
            node.removeTap(onBus: 0)
            audio.closeRoute()
            audio.discard(route: route)
            report(.engine)
            return
        }

        let started = ContinuousClock.now
        let hardwareFormat = node.inputFormat(forBus: 0)
        let tapFormat = node.outputFormat(forBus: 0)
        let presentationLatency = node.presentationLatency
        let hardwareDevice = node.auAudioUnit.deviceID
        let safetyOffset = Self.inputSafetyOffset(for: hardwareDevice == kAudioObjectUnknown ? device : hardwareDevice,
                                                 sampleRate: hardwareFormat.sampleRate)
        latency.withLock { $0 = max(0, presentationLatency.isFinite ? presentationLatency : 0) + safetyOffset }
        input = Input(route: route, device: device, engine: engine, node: node, observer: observer,
                      hardwareFormat: hardwareFormat, tapFormat: tapFormat, started: started)
        voiceLog.notice("Microphone engine started; input safety offset \(safetyOffset, privacy: .public) s")

        inputCheck = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) }
                catch { return }
                guard let self, self.input?.route == route else { return }
                let now = ContinuousClock.now
                let meter = self.audio.reading
                if let overrun = meter.overrunSince, now - overrun >= .seconds(2) {
                    self.currentSegment?.abortForBacklog()
                }
                let expired = meter.lastBuffer.map { now - $0 >= .seconds(2) } ?? (now - started >= .seconds(5))
                if expired {
                    self.stopInput()
                    self.report(.device)
                    return
                }
            }
        }
    }

    private static func defaultInputDevice() -> AudioDeviceID? {
        var address = defaultInputAddress
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func inputSafetyOffset(for device: AudioDeviceID, sampleRate: Double) -> Double {
        guard sampleRate.isFinite, sampleRate > 0 else { return 0 }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertySafetyOffset,
                                                 mScope: kAudioObjectPropertyScopeInput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var frames: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &frames)
        return status == noErr && size == MemoryLayout<UInt32>.size ? Double(frames) / sampleRate : 0
    }

    private func watchDefaultInput() {
        // A device switch can keep the same sample rate and channel count.
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, Self.defaultInputDevice() != self.input?.device else { return }
                self.restartInput()
            }
        }
        var address = Self.defaultInputAddress
        let status = AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener)
        if status == noErr {
            defaultInputListener = listener
        } else {
            voiceLog.notice("Default microphone observation unavailable")
        }
    }

    private func inputConfigurationChanged(route: Int) {
        guard let input, input.route == route else { return }
        // AVAudioEngine stops itself before posting this notification, so a "duplicate"
        // notification may only be ignored while the engine is still running.
        if input.engine.isRunning,
           ContinuousClock.now - input.started < .milliseconds(500),
           Self.defaultInputDevice() == input.device,
           input.node.inputFormat(forBus: 0) == input.hardwareFormat,
           input.node.outputFormat(forBus: 0) == input.tapFormat {
            return
        }
        restartInput()
    }

    private func restartInput() {
        guard routesEnabled, !finishing else { return }
        let now = ContinuousClock.now
        guard restarts.count(at: now) < 5 else {
            fail(.restartLimit)
            return
        }
        restarts.record(at: now)
        voiceLog.notice("Microphone configuration changed")
        stopInput()
        openInput()
    }

    private func report(_ failure: VoiceFailure) {
        state = .failed(failure)
        voiceLog.notice("\(failure.rawValue, privacy: .public)")
    }

    private func fail(_ failure: VoiceFailure) {
        report(failure)
        stopInput()
        stopWatchingDefaultInput()
        audio.finish(discarding: true)
        currentSegment?.abort()
    }

    private func stopInput() {
        inputCheck?.cancel()
        inputCheck = nil
        guard let input else { return }
        self.input = nil
        NotificationCenter.default.removeObserver(input.observer)
        input.engine.stop()
        input.node.removeTap(onBus: 0)
        audio.closeRoute()
        voiceLog.notice("Microphone engine stopped")
    }

    private func stopWatchingDefaultInput() {
        routesEnabled = false
        if let defaultInputListener {
            var address = Self.defaultInputAddress
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, defaultInputListener)
        }
        defaultInputListener = nil
    }

    func finish() {
        guard !finishing, analysis != nil else { return }
        finishing = true
        if !routesEnabled, currentSegment == nil {
            stop()
            return
        }
        let stopAt = ContinuousClock.now + (input == nil ? .zero : .milliseconds(250))
        finishTask = Task { [weak self] in
            do { try await Task.sleep(until: stopAt, clock: .continuous) }
            catch { return }
            guard let self else { return }
            self.stopInput()
            self.stopWatchingDefaultInput()
            self.audio.finish()
            do { try await Task.sleep(for: .seconds(3)) }
            catch { return }
            voiceLog.notice("Voice finish timed out")
            self.stop()
        }
    }

    func stop() {
        finishing = true
        stopInput()
        stopWatchingDefaultInput()
        audio.finish(discarding: true)
        analysis?.cancel()
        currentSegment?.abort()
        settle()
    }

    private func settle() {
        finishTask?.cancel()
        finishTask = nil
        analysis = nil
        currentSegment = nil
        waiter?.resume()
        waiter = nil
    }

    func wait() async {
        guard analysis != nil else { return }
        await withCheckedContinuation { waiter = $0 }
    }
}
