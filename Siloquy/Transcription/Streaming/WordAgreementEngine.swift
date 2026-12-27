import FluidAudio
import Foundation

// MARK: - Data Types

struct TimedWord {
    let text: String
    let normalizedText: String
    let startTime: Double
    let endTime: Double
    let confidence: Float

    init(text: String, startTime: Double, endTime: Double, confidence: Float = 1.0) {
        self.text = text
        self.normalizedText = Self.normalize(text)
        self.startTime = startTime
        self.endTime = endTime
        self.confidence = confidence
    }

    private static func normalize(_ text: String) -> String {
        String(text.lowercased()
            .replacingOccurrences(of: "-", with: " ")
            .filter { $0.isLetter || $0.isNumber || $0.isWhitespace })
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct AgreementConfig {
    var transcribeIntervalSeconds: Double = 1.0
    var livePreview: Bool = false
    var recoverJoinWord: Bool = false
    var tokenConfirmationsNeeded: Int = 3
    var minWordsToConfirm: Int = 5
    // Passes below this threshold are shown as hypothesis but don't count toward confirmation.
    var minPassConfidence: Float = 0.15
    // All words in the last 3 positions before a sentence boundary must meet this threshold to be confirmed.
    var minWordConfidence: Float = 0.6

    /// Only spend spare time between normal passes on preview. Leave slower
    /// Macs room for the regular pass, which can actually confirm words.
    func previewDelay(after lastWork: Duration) -> Duration? {
        let half = Duration.seconds(transcribeIntervalSeconds / 2)
        guard livePreview, lastWork < half / 2 else { return nil }
        return half
    }
}

struct AgreementResult {
    let fullText: String
    let newlyConfirmedText: String
}

// MARK: - Word Agreement Engine

final class WordAgreementEngine {

    private let config: AgreementConfig

    private var confirmedWords: [TimedWord] = []
    private var previousWords: [TimedWord] = []
    private var join: SentenceJoin?
    private var consecutiveAgreementCount: Int = 0
    private var isFirstPass: Bool = true

    private(set) var confirmedEndTime: Double = 0.0
    // Start time of the first unconfirmed word; used as the audio seek/trim point after confirmation.
    private(set) var hypothesisStartTime: Double = 0.0

    var confirmedText: String {
        confirmedWords.map(\.text).joined(separator: " ")
    }

    init(config: AgreementConfig = AgreementConfig()) {
        self.config = config
    }

    func reset() {
        confirmedWords = []
        previousWords = []
        join = nil
        consecutiveAgreementCount = 0
        isFirstPass = true
        confirmedEndTime = 0.0
        hypothesisStartTime = 0.0
    }

    /// Showing an extra hypothesis must not count as a vote to finalise a
    /// sentence, change the seek point or discard any audio.
    func preview(words: [TimedWord]) -> String {
        makeResult(hypothesisWords: words, newlyConfirmedWords: []).fullText
    }

    private func repairingJoin(_ words: [TimedWord]) -> [TimedWord] {
        guard let join, join.canRestore(in: words) else { return words }
        if let run = join.repeatedWords {
            return Array(run) + words.dropFirst(run.count - 1)
        }
        let next = words[0]
        let restored = TimedWord(text: join.correctedCase(next.text), startTime: next.startTime,
                                 endTime: next.endTime, confidence: next.confidence)
        return [join.first, restored] + words.dropFirst()
    }

    func finalText(_ text: String, timings: [TokenTiming]?, timeOffset: Double) -> String {
        guard let join, let timings else { return text }
        let words = Self.mergeTokensToWords(timings, timeOffset: timeOffset)
        guard join.canRestore(in: words) else { return text }
        // The recogniser's formatted text can differ from its token sequence.
        guard let next = text.split(maxSplits: 1, whereSeparator: { $0.isWhitespace }).first,
              next.startIndex == text.startIndex, join.matchesFormattedPrefix(text, words: words)
        else { return text }
        if let run = join.repeatedWords {
            let survivors = text.split(maxSplits: run.count - 1, whereSeparator: { $0.isWhitespace })
            let end = survivors[run.count - 2].endIndex
            return run.map(\.text).joined(separator: " ") + text[end...]
        }
        return join.first.text + " " + join.correctedCase(String(next)) + text[next.endIndex...]
    }

    // Compare current pass words against previous pass to find stable agreements.
    func processTranscriptionResult(words: [TimedWord], resultConfidence: Float = 1.0) -> AgreementResult {
        guard !words.isEmpty else {
            return makeResult(hypothesisWords: [], newlyConfirmedWords: [])
        }

        if isFirstPass {
            isFirstPass = false
            previousWords = words
            return makeResult(hypothesisWords: words, newlyConfirmedWords: [])
        }

        // Low-confidence pass: show as hypothesis but don't count toward agreement.
        if resultConfidence < config.minPassConfidence {
            consecutiveAgreementCount = 0
            previousWords = words
            return makeResult(hypothesisWords: words, newlyConfirmedWords: [])
        }

        if join?.contradicts(words) == true { join = nil }
        let prior = previousWords
        let commonPrefix = findLongestCommonPrefix(current: words, previous: prior)
        previousWords = words

        if commonPrefix.count >= config.minWordsToConfirm {
            consecutiveAgreementCount += 1
        } else {
            consecutiveAgreementCount = 0
            return makeResult(hypothesisWords: words, newlyConfirmedWords: [])
        }

        guard consecutiveAgreementCount >= config.tokenConfirmationsNeeded else {
            return makeResult(hypothesisWords: words, newlyConfirmedWords: [])
        }

        let confirmUpTo = applyPunctuationRule(words: Array(words.prefix(commonPrefix.count)))

        guard confirmUpTo > 0 else {
            return makeResult(hypothesisWords: words, newlyConfirmedWords: [])
        }

        // All 3 words at the confirmation boundary must meet the minimum confidence threshold.
        let boundaryWords = Array(words.prefix(confirmUpTo).suffix(3))
        let minBoundaryConfidence = boundaryWords.map(\.confidence).min() ?? 1.0
        guard minBoundaryConfidence >= config.minWordConfidence else {
            return makeResult(hypothesisWords: words, newlyConfirmedWords: [])
        }

        // Repair the output only. Feeding a reconstructed word into later
        // votes would change the next cut and could count the word twice.
        let newlyConfirmed = repairingJoin(Array(words.prefix(confirmUpTo)))
        let hypothesis = Array(words.dropFirst(confirmUpTo))
        confirmedWords.append(contentsOf: newlyConfirmed)
        if config.recoverJoinWord {
            join = SentenceJoin(confirmed: confirmedWords, agreed: commonPrefix.dropFirst(confirmUpTo),
                                prior: prior.dropFirst(confirmUpTo),
                                minConfidence: config.minWordConfidence)
        }
        if let lastConfirmed = newlyConfirmed.last {
            confirmedEndTime = lastConfirmed.endTime
        }

        hypothesisStartTime = hypothesis.first?.startTime ?? confirmedEndTime

        // Remaining hypothesis words already appeared in this pass, so start their count at 1.
        consecutiveAgreementCount = hypothesis.isEmpty ? 0 : 1
        previousWords = hypothesis
        isFirstPass = hypothesis.isEmpty

        return makeResult(hypothesisWords: hypothesis, newlyConfirmedWords: newlyConfirmed)
    }

    // MARK: - Token-to-Word Merging

    // Merge SentencePiece sub-word tokens into whole words. Tokens starting with `▁` mark boundaries.
    static func mergeTokensToWords(_ timings: [TokenTiming], timeOffset: Double = 0.0) -> [TimedWord] {
        guard !timings.isEmpty else { return [] }

        var words: [TimedWord] = []
        var currentText = ""
        var wordStart = 0.0
        var wordEnd = 0.0
        var currentConfidences: [Float] = []

        for timing in timings {
            let token = timing.token

            if token.hasPrefix("▁") || token.hasPrefix(" ") {
                if !currentText.isEmpty {
                    let avgConfidence = currentConfidences.isEmpty ? 1.0 :
                        currentConfidences.reduce(0, +) / Float(currentConfidences.count)
                    words.append(TimedWord(
                        text: currentText,
                        startTime: wordStart + timeOffset,
                        endTime: wordEnd + timeOffset,
                        confidence: avgConfidence
                    ))
                }
                let stripped = token.trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: "▁", with: "")
                currentText = stripped
                wordStart = timing.startTime
                wordEnd = timing.endTime
                currentConfidences = [timing.confidence]
            } else {
                if currentText.isEmpty {
                    wordStart = timing.startTime
                }
                currentText += token
                wordEnd = timing.endTime
                currentConfidences.append(timing.confidence)
            }
        }

        if !currentText.isEmpty {
            let avgConfidence = currentConfidences.isEmpty ? 1.0 :
                currentConfidences.reduce(0, +) / Float(currentConfidences.count)
            words.append(TimedWord(
                text: currentText,
                startTime: wordStart + timeOffset,
                endTime: wordEnd + timeOffset,
                confidence: avgConfidence
            ))
        }

        return words
    }

    // MARK: - Private

    private func findLongestCommonPrefix(current: [TimedWord], previous: [TimedWord]) -> [TimedWord] {
        let minCount = min(current.count, previous.count)
        var prefixLength = 0

        for i in 0..<minCount {
            if current[i].normalizedText == previous[i].normalizedText {
                prefixLength = i + 1
            } else {
                break
            }
        }

        return Array(current.prefix(prefixLength))
    }

    // Confirms at sentence boundaries; needs 3 enders, keeps last 2 sentences as hypothesis.
    private func applyPunctuationRule(words: [TimedWord]) -> Int {
        guard !words.isEmpty else { return 0 }

        let sentenceEnders: Set<Character> = [".", "!", "?", ";"]

        var punctuationIndices: [Int] = []
        for i in 0..<words.count {
            if let lastChar = words[i].text.last, sentenceEnders.contains(lastChar) {
                punctuationIndices.append(i)
            }
        }

        // Need at least 3 sentence enders — the latest 2 sentences always stay as hypothesis
        guard punctuationIndices.count >= 3 else { return 0 }

        let cutIndex = punctuationIndices[punctuationIndices.count - 3]

        let confirmCount = cutIndex + 1

        // Require minimum word count to avoid confirming tiny fragments
        guard confirmCount >= config.minWordsToConfirm else { return 0 }

        return confirmCount
    }

    private func makeResult(hypothesisWords: [TimedWord], newlyConfirmedWords: [TimedWord]) -> AgreementResult {
        let confirmedText = confirmedWords.map(\.text).joined(separator: " ")
        let displayed = newlyConfirmedWords.isEmpty ? repairingJoin(hypothesisWords) : hypothesisWords
        let hypothesisText = displayed.map(\.text).joined(separator: " ")
        let newlyConfirmedText = newlyConfirmedWords.map(\.text).joined(separator: " ")

        var fullParts: [String] = []
        if !confirmedText.isEmpty { fullParts.append(confirmedText) }
        if !hypothesisText.isEmpty { fullParts.append(hypothesisText) }
        let fullText = fullParts.joined(separator: " ")

        return AgreementResult(
            fullText: fullText,
            newlyConfirmedText: newlyConfirmedText
        )
    }
}

// The candidate and its neighbours must have agreed in two passes before
// trimming. The timestamps are absolute, including after the trim.
private struct SentenceJoin {
    private let context: [TimedWord]
    private let minConfidence: Float
    private let repeatedCount: Int
    private let overlapsPrevious: Bool

    private static func frames(_ time: Double) -> Double {
        (time / ASRConstants.secondsPerEncoderFrame).rounded()
    }

    // Preserve apostrophes here. "We'll" and "well" are different evidence.
    private static func key(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "’", with: "'")
            .trimmingCharacters(in: .punctuationCharacters)
    }

    private static func matches(_ word: TimedWord, _ expected: TimedWord) -> Bool {
        abs(frames(word.startTime - expected.startTime)) <= 1 && key(word.text) == key(expected.text)
    }

    init?(confirmed: [TimedWord], agreed: ArraySlice<TimedWord>,
          prior: ArraySlice<TimedWord>, minConfidence: Float) {
        // Keep enough context for a triple emphasis plus two following words.
        let start = Array(agreed.prefix(5))
        guard start.count >= 3, let last = confirmed.last,
              start[0].startTime >= last.startTime else { return nil }
        let initial = Self.key(start[0].text)
        let count = start.prefix { Self.key($0.text) == initial }.count
        let overlap = (1...min(confirmed.count, start.count)).contains { length in
            confirmed.suffix(length).map(\.normalizedText) == start.prefix(length).map(\.normalizedText)
        }
        let required = max(count + 2, overlap ? 4 : 3)
        guard start.count >= required, prior.count >= required else { return nil }
        for (index, pair) in zip(start, prior).prefix(required).enumerated() {
            let (word, earlier) = pair
            guard !word.normalizedText.isEmpty, Self.matches(word, earlier) else { return nil }
            if index > 0 && index < count {
                // A recogniser can be uncertain about the second occurrence.
                // Require two independent onsets in both passes nonetheless.
                guard max(word.confidence, earlier.confidence) >= minConfidence,
                      Self.frames(word.startTime - start[index - 1].startTime) >= 2,
                      Self.frames(earlier.startTime - prior[prior.startIndex + index - 1].startTime) >= 2
                else { return nil }
            } else if min(word.confidence, earlier.confidence) < minConfidence {
                return nil
            }
        }
        if overlap {
            guard Self.frames(start[0].startTime - last.startTime) >= 2,
                  Self.frames(last.endTime - start[0].startTime) <= 0 else { return nil }
        }
        context = start
        self.minConfidence = minConfidence
        repeatedCount = count
        overlapsPrevious = overlap
    }

    // A normal pass can retire the evidence. Preview passes never vote.
    func contradicts(_ words: [TimedWord]) -> Bool {
        guard words.count >= 2, words.prefix(2).allSatisfy({ $0.confidence >= minConfidence })
        else { return false }
        let intact = zip(words, context).enumerated().allSatisfy { index, pair in
            index < 3 ? Self.matches(pair.0, pair.1) : Self.key(pair.0.text) == Self.key(pair.1.text)
        }
        return !intact && !canRestore(in: words)
    }

    func canRestore(in words: [TimedWord]) -> Bool {
        let required = max(repeatedCount + 1, overlapsPrevious ? 3 : 2)
        guard words.count >= required, words.prefix(required).allSatisfy({ $0.confidence >= minConfidence })
        else { return false }
        // Constrain timing near the gap. Later words can drift, but "Share
        // this with everyone" must not inherit "Never" from "... with anyone".
        let limit = min(words.count, context.count - 1)
        for index in (repeatedCount - 1)..<limit {
            let word = words[index], expected = context[index + 1]
            if index < max(3, required) {
                guard Self.matches(word, expected) else { return false }
            } else if Self.key(word.text) != Self.key(expected.text) {
                return false
            }
        }

        if repeatedCount == 1 {
            let onset = words[0].startTime
            return Self.frames(onset - context[0].startTime) >= 2
                && Self.frames(context[0].endTime - onset) <= 1
        }
        // Either copy may have disappeared. Match the surviving occurrences
        // in order, then the two words following the run. Never shorten a run.
        var expected = 0
        for (index, word) in words.prefix(repeatedCount - 1).enumerated() {
            if index > 0 && Self.frames(word.startTime - words[index - 1].startTime) < 2 { return false }
            if !Self.matches(word, context[expected]) { expected += 1 }
            guard expected < repeatedCount, Self.matches(word, context[expected]) else { return false }
            expected += 1
        }
        return true
    }

    var first: TimedWord { context[0] }

    // The missing occurrence may be the last one. Prepending the first
    // would duplicate its comma and misplace the onsets in the stored words.
    var repeatedWords: ArraySlice<TimedWord>? {
        repeatedCount > 1 ? context.prefix(repeatedCount) : nil
    }

    func matchesFormattedPrefix(_ text: String, words: [TimedWord]) -> Bool {
        let count = min(words.count, context.count - 1)
        let prefix = text.split(maxSplits: count, whereSeparator: { $0.isWhitespace }).prefix(count)
        return prefix.map { Self.key(String($0)) } == words.prefix(count).map { Self.key($0.text) }
    }

    // Only undo capitalisation introduced by starting a fresh sentence.
    func correctedCase(_ text: String) -> String {
        let second = context[1]
        guard let last = first.text.last, !".!?;".contains(last),
              second.text.first?.isLowercase == true, text.first?.isUppercase == true,
              second.normalizedText != "i",
              text.dropFirst().trimmingCharacters(in: .punctuationCharacters)
                == second.text.dropFirst().trimmingCharacters(in: .punctuationCharacters) else { return text }
        return text.prefix(1).lowercased() + text.dropFirst()
    }
}
