import Foundation

/// Caption timing and pointer rules. Attribution runs on a separate session snapshot.
public struct LiveWords {
    public struct Word: Equatable {
        public let text: String
        public let isFinal: Bool
    }

    public struct Landing: Equatable, Hashable, Sendable {
        public let marks: [MarkID]
        public let words: String

        package init(marks: [MarkID], words: String) {
            self.marks = marks
            self.words = words
        }
    }

    public enum Content: Equatable {
        case live([Word])
        case landed(Landing)
    }

    public enum Presentation: Equatable {
        case hidden(immediately: Bool)
        case showing(Content)
    }

    package struct AttributionRequest: Sendable {
        fileprivate let session: Session
        fileprivate let sortedWords: [TranscriptWord]
        fileprivate let revision: Int
        fileprivate let changedAt: TimeInterval

        package func resolve() -> AttributionResult {
            let assigned = FixList.attribution(session: session, sortedWords: sortedWords)
            var groups: [[Int]: (marks: [MarkID], words: String, isFinal: Bool)] = [:]
            for stroke in session.liveMarks {
                guard let attribution = assigned[stroke.id], !attribution.words.isEmpty else { continue }
                if groups[attribution.indices] != nil {
                    groups[attribution.indices]?.marks.append(stroke.id)
                } else {
                    groups[attribution.indices] = ([stroke.id], attribution.words, attribution.isFinal)
                }
            }
            let candidates = groups.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map { _, group in
                Candidate(landing: Landing(marks: group.marks, words: group.words),
                          since: changedAt, isFinal: group.isFinal)
            }
            return AttributionResult(revision: revision, candidates: candidates)
        }
    }

    package struct AttributionResult: Sendable {
        fileprivate let revision: Int
        fileprivate let candidates: [Candidate]
    }

    fileprivate struct Candidate: Sendable {
        let landing: Landing
        var since: TimeInterval
        let isFinal: Bool

        var settledAt: TimeInterval { isFinal ? since + settleInterval : .infinity }
    }

    private static let displayInterval = 0.2
    private static let attributionInterval = 0.25
    private static let settleInterval = 0.7
    private static let linger = 1.5
    private static let maxLiveWords = 40

    public private(set) var presentation: Presentation = .hidden(immediately: true)
    private var words: [Word] = []
    private var sourceWords: [TranscriptWord] = []
    private var languageCode: String?
    private var transcriptDirty = true
    private var marksDirty = true
    private var attributionDirty = true
    private var attributionRevision = 0
    private var attributionChangedAt: TimeInterval = -.infinity
    private var livePending = false
    private var lastSpeechAt: TimeInterval?
    private var landedInCurrentPause = false
    private var candidates: [Candidate] = []
    private var shown: Set<Landing> = []
    private var blockedByPointer = false
    private var nextDisplayAt: TimeInterval = -.infinity
    private var nextAttributionAt: TimeInterval = -.infinity
    private var nextLandingAt: TimeInterval = .infinity
    private var hideAt: TimeInterval = -.infinity

    public init() {}

    public mutating func transcriptDidChange() {
        transcriptDirty = true
        invalidateAttribution()
    }

    public mutating func marksDidChange() {
        marksDirty = true
        invalidateAttribution()
    }

    public mutating func penDown() {
        marksDidChange()
        if case .showing(.landed) = presentation { presentation = .hidden(immediately: true) }
    }

    public mutating func marksWereUndone(remaining: Set<MarkID>) {
        marksDidChange()
        if case .showing(.landed(let landing)) = presentation,
           !landing.marks.allSatisfy(remaining.contains) {
            presentation = .hidden(immediately: true)
        }
    }

    @discardableResult
    public mutating func update(session: Session, listening: Bool, at now: TimeInterval,
                                isPointerOver: Bool) -> Presentation {
        let newSpeech = readTranscript(session, listening: listening, at: now)
        if marksDirty {
            marksDirty = false
            attributionChangedAt = now
        }
        guard listening else {
            if lastSpeechAt != nil { invalidateAttribution() }
            presentation = .hidden(immediately: true)
            livePending = false
            lastSpeechAt = nil
            candidates.removeAll()
            nextLandingAt = .infinity
            blockedByPointer = false
            return presentation
        }

        if isPointerOver, case .showing = presentation { suppressForPointer() }
        if blockedByPointer {
            guard newSpeech, !isPointerOver else {
                livePending = false
                return presentation
            }
            blockedByPointer = false
        }

        if livePending, now >= nextDisplayAt {
            livePending = false
            show(.live(Array(words.suffix(Self.maxLiveWords))), at: now, isPointerOver: isPointerOver)
            return presentation
        }
        if !livePending, !attributionDirty, speechIsQuiet(at: now), now >= nextLandingAt {
            let settled = candidates.filter { $0.settledAt <= now }
            // Keep already-shown groups in word order. An older group that finalizes late cannot replace a newer one.
            if !landedInCurrentPause, let newest = settled.last?.landing, !shown.contains(newest) {
                show(.landed(newest), at: now, isPointerOver: isPointerOver)
                if blockedByPointer { return presentation }
                landedInCurrentPause = true
                hideAt = now + Self.linger
            }
            shown.formUnion(settled.map(\.landing))
            scheduleNextLanding()
        }
        if now >= hideAt, case .showing = presentation {
            presentation = .hidden(immediately: false)
        }
        return presentation
    }

    package mutating func takeAttributionRequest(session: Session, drawing: Bool, at now: TimeInterval) -> AttributionRequest? {
        guard !drawing, attributionDirty, !transcriptDirty, !marksDirty, !blockedByPointer,
              speechIsQuiet(at: now), now >= nextAttributionAt, !session.strokes.isEmpty else { return nil }
        nextAttributionAt = now + Self.attributionInterval
        return AttributionRequest(session: session, sortedWords: sourceWords,
                                  revision: attributionRevision, changedAt: attributionChangedAt)
    }

    package mutating func acceptAttribution(_ result: AttributionResult) {
        guard attributionDirty, result.revision == attributionRevision, lastSpeechAt != nil else { return }
        attributionDirty = false

        let previous = Dictionary(uniqueKeysWithValues: candidates.map { ($0.landing, $0.since) })
        candidates = result.candidates.map { candidate in
            var candidate = candidate
            candidate.since = previous[candidate.landing] ?? candidate.since
            return candidate
        }
        if case .showing(.landed(let landing)) = presentation,
           !candidates.contains(where: { $0.landing == landing }) {
            presentation = .hidden(immediately: true)
        }
        scheduleNextLanding()
    }

    private mutating func readTranscript(_ session: Session, listening: Bool, at now: TimeInterval) -> Bool {
        guard transcriptDirty else { return false }
        transcriptDirty = false
        let sorted = Aligner.sortedWords(session.words, onlyFinal: false)
        if languageCode != session.transcriptLanguageCode ||
            !sorted.elementsEqual(sourceWords, by: { $0.text == $1.text && $0.start == $1.start && $0.end == $1.end }) {
            attributionChangedAt = now
        }
        sourceWords = sorted
        languageCode = session.transcriptLanguageCode
        let latest = sorted.flatMap { word in
            word.text.split(whereSeparator: \.isWhitespace).map { Word(text: String($0), isFinal: word.isFinal) }
        }
        let changed = latest.suffix(Self.maxLiveWords) != words.suffix(Self.maxLiveWords)
        // A pure withdrawal or a change in finality, casing or punctuation is not fresh speech.
        var previous = words.makeIterator()
        let newSpeech = latest.contains { word in
            while let old = previous.next() {
                if old.text == word.text || Self.speechKey(old.text) == Self.speechKey(word.text) { return false }
            }
            return true
        }
        words = latest
        guard listening else { return false }
        if words.isEmpty {
            livePending = false
            if case .showing(.live) = presentation { presentation = .hidden(immediately: false) }
            return false
        }
        if newSpeech {
            lastSpeechAt = now
            landedInCurrentPause = false
            livePending = true
            hideAt = now + Self.linger
        } else if changed {
            if case .showing(.live) = presentation { livePending = true }
            if livePending { hideAt = now + Self.linger }
        }
        return newSpeech
    }

    private static func speechKey(_ text: String) -> String {
        text.trimmingCharacters(in: .punctuationCharacters).lowercased()
    }

    private func speechIsQuiet(at now: TimeInterval) -> Bool {
        guard let lastSpeechAt else { return false }
        return now >= lastSpeechAt + Self.settleInterval
    }

    private mutating func invalidateAttribution() {
        attributionDirty = true
        attributionRevision += 1
    }

    private mutating func scheduleNextLanding() {
        nextLandingAt = candidates.reduce(.infinity) { next, candidate in
            shown.contains(candidate.landing) ? next : min(next, candidate.settledAt)
        }
    }

    private mutating func show(_ content: Content, at now: TimeInterval, isPointerOver: Bool) {
        if isPointerOver {
            suppressForPointer()
        } else {
            presentation = .showing(content)
            nextDisplayAt = now + Self.displayInterval
        }
    }

    private mutating func suppressForPointer() {
        blockedByPointer = true
        livePending = false
        presentation = .hidden(immediately: true)
    }
}
