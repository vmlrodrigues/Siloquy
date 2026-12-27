#if SILOQUY_REDESIGN
import FluidAudio
import Testing
@testable import Siloquy

struct ParakeetSentenceJoinTests {
    private let prefix = "Send the files on Tuesday."
    private let remainder = "We start work tomorrow. Call Sam."

    @Test @MainActor func onlyEnglishV2UsesRecoveryWithOrWithoutLiveText() {
        #expect(!AgreementConfig().recoverJoinWord)
        for preview in [false, true] {
            let v2 = StreamingTranscriptionService.agreementConfig(for: "parakeet-tdt-0.6b-v2", hasPreview: preview)
            #expect(v2.recoverJoinWord)
            for name in ["parakeet-tdt-0.6b-v3", "unknown"] {
                let other = StreamingTranscriptionService.agreementConfig(for: name, hasPreview: preview)
                #expect(!other.recoverJoinWord)
            }
        }
    }

    private func words(_ text: String, from frame: Int = 0, lowConfidenceAt: Int? = nil) -> [TimedWord] {
        text.split(separator: " ").enumerated().map { index, word in
            let start = Double(frame + 3 * index) * ASRConstants.secondsPerEncoderFrame
            return TimedWord(text: String(word), startTime: start, endTime: start + 0.16,
                             confidence: index == lowConfidenceAt ? 0.2 : 0.95)
        }
    }

    private func afterCut(
        _ text: String? = nil, enabled: Bool = true, lowConfidenceAt: Int? = nil
    ) -> WordAgreementEngine {
        let config = AgreementConfig(recoverJoinWord: enabled)
        let engine = WordAgreementEngine(config: config)
        let full = words(text ?? "\(prefix) \(remainder)", lowConfidenceAt: lowConfidenceAt)
        for _ in 0...config.tokenConfirmationsNeeded {
            _ = engine.processTranscriptionResult(words: full)
        }
        #expect(engine.confirmedText == full.prefix(5).map(\.text).joined(separator: " "))
        #expect(engine.hypothesisStartTime == full[5].startTime)
        return engine
    }

    @Test func previewRestoresOneWordWithoutVotingOrMovingTheCut() {
        let engine = afterCut()
        let tail = words("Start work tomorrow. Call Sam.", from: 18)
        let seek = engine.hypothesisStartTime
        for _ in 0..<5 {
            #expect(engine.preview(words: tail) == "\(prefix) \(remainder)")
        }
        #expect(engine.confirmedText == prefix)
        #expect(engine.hypothesisStartTime == seek)
        let result = engine.processTranscriptionResult(words: tail)
        #expect(result.newlyConfirmedText.isEmpty)
        #expect(result.fullText == "\(prefix) \(remainder)")
        #expect(engine.preview(words: words(remainder, from: 15)) == result.fullText)
        engine.reset()
        #expect(engine.preview(words: tail) == "Start work tomorrow. Call Sam.")
    }

    @Test func repairIsCommittedOnceAndDoesNotMoveTheNextCut() {
        let initial = "\(prefix) We start work early tomorrow morning. Call Sam."
        let original = afterCut(initial, enabled: false)
        let engine = afterCut(initial)
        let tail = words("Start work early tomorrow morning. Call Sam. Pack lightly.", from: 18)
        var commits: [String] = []
        for _ in 0..<4 {
            let baseline = original.processTranscriptionResult(words: tail)
            let current = engine.processTranscriptionResult(words: tail)
            #expect(current.newlyConfirmedText.isEmpty == baseline.newlyConfirmedText.isEmpty)
            #expect(engine.hypothesisStartTime == original.hypothesisStartTime)
            #expect(engine.confirmedEndTime == original.confirmedEndTime)
            if !current.newlyConfirmedText.isEmpty { commits.append(current.newlyConfirmedText) }
        }
        #expect(commits == ["We start work early tomorrow morning."])
        let rest = engine.preview(words: Array(tail.dropFirst(5)))
        #expect(rest == "\(prefix) We start work early tomorrow morning. Call Sam. Pack lightly.")
    }

    @Test func stoppingRestoresTheWordOnlyWhenTokensAndFormattedTextAgree() {
        let engine = afterCut()
        let tokens = [
            TokenTiming(token: "▁Sta", tokenId: 1, startTime: 0.24, endTime: 0.32, confidence: 1),
            TokenTiming(token: "rt", tokenId: 2, startTime: 0.32, endTime: 0.4, confidence: 1),
            TokenTiming(token: "▁work", tokenId: 3, startTime: 0.48, endTime: 0.56, confidence: 1)
        ]
        let seek = engine.hypothesisStartTime
        let text = "Start work,  8:30 tomorrow!"
        #expect(engine.finalText(text, timings: tokens, timeOffset: seek) == "We start work,  8:30 tomorrow!")
        #expect(engine.finalText(text, timings: nil, timeOffset: seek) == text)
        #expect(engine.finalText(text, timings: tokens, timeOffset: 0) == text)
        #expect(engine.finalText(remainder, timings: tokens, timeOffset: seek) == remainder)
        #expect(engine.finalText("Start later.", timings: tokens, timeOffset: seek) == "Start later.")
        #expect(engine.confirmedText == prefix)
    }

    @Test func insufficientEvidenceLeavesTheNewPassAlone() {
        let engine = afterCut()
        for (text, frame) in [("Start", 18), ("Start later.", 18), ("Finish work.", 18),
                              ("Start work.", 16), ("Start work.", 20), ("We start work.", 18)] {
            #expect(engine.preview(words: words(text, from: frame)) == "\(prefix) \(text)")
        }
        let tail = words("Start work.", from: 18)
        for index in 5...7 {
            #expect(afterCut(lowConfidenceAt: index).preview(words: tail) == "\(prefix) Start work.")
        }
        #expect(afterCut(enabled: false).preview(words: tail) == "\(prefix) Start work.")
        #expect(engine.preview(words: words("Start work.", from: 17)) == "\(prefix) We start work.")
        #expect(engine.preview(words: words("Start work.", from: 19)) == "\(prefix) We start work.")
    }

    @Test func preservesSpokenRepetitionsWithoutInventingAnEchoAcrossTheCut() {
        for text in ["We we start work.", "We start we start work.", "WE, start work."] {
            #expect(afterCut().preview(words: words(text, from: 18)) == "\(prefix) \(text)")
        }
        for ending in ["Who do you mean, WE?", "On the count we START.", "Tomorrow morning we start work."] {
            let engine = afterCut("\(ending) \(remainder)")
            #expect(engine.preview(words: words("Start work.", from: 18)) == "\(ending) Start work.")
        }
        let repeated = afterCut("\(prefix) We we start now. Call Sam.")
        #expect(repeated.preview(words: words("We start.", from: 18)) == "\(prefix) We start.")
    }

    @Test func theNextCutDiscardsOldEvidenceEvenIfTheNewContextIsTooShort() {
        let engine = afterCut("\(prefix) We start work early tomorrow morning. Yes.")
        let tail = words("Start work early tomorrow morning. Yes. No.", from: 18)
        for _ in 0..<4 {
            _ = engine.processTranscriptionResult(words: tail)
        }
        let committed = "\(prefix) We start work early tomorrow morning."
        #expect(engine.confirmedText == committed)
        #expect(engine.preview(words: words("Start work.", from: 18)) == "\(committed) Start work.")
    }

    @Test func preservesNamesAndAcronymsAfterTheRestoredWord() {
        for name in ["Sam", "NASA", "iOS"] {
            let engine = afterCut("\(prefix) Ask \(name) about that. Call back.")
            let tail = words("\(name) about that.", from: 18)
            #expect(engine.preview(words: tail) == "\(prefix) Ask \(name) about that.")
        }
    }

    private func stop(_ engine: WordAgreementEngine, _ tail: [TimedWord], text: String? = nil) -> String {
        let seek = engine.hypothesisStartTime
        let timings = tail.enumerated().map { index, word in
            TokenTiming(token: "▁" + word.text, tokenId: index, startTime: word.startTime - seek,
                        endTime: word.endTime - seek, confidence: word.confidence)
        }
        return engine.finalText(text ?? tail.map(\.text).joined(separator: " "), timings: timings, timeOffset: seek)
    }

    @Test func revisedSentencesCannotInheritStaleWords() {
        for change in ["Share this with the whole team.", "Share this with everyone."] {
            let engine = afterCut("\(prefix) Never share this with anyone. Call Sam.")
            let tail = words(change, from: 18)
            #expect(engine.preview(words: tail) == "\(prefix) \(change)")
            #expect(stop(engine, tail) == change)
        }
        let engine = afterCut()
        let changed = "Start work early tomorrow morning. Call Sam. Pack lightly."
        for _ in 0..<4 {
            let result = engine.processTranscriptionResult(words: words(changed, from: 18))
            #expect(result.fullText == "\(prefix) \(changed)")
        }
        #expect(engine.confirmedText == "\(prefix) Start work early tomorrow morning.")
    }

    @Test func conflictingPassRetiresTheJoinEvenWhenTheOldTimingReturns() {
        let sentence = "Share this with anyone."
        let expected = words(sentence, from: 18)
        for contradiction in [words(sentence, from: 15), words("Share this with everyone.", from: 18),
                              words("Never share this with everyone.", from: 15)] {
            let engine = afterCut("\(prefix) Never share this with anyone. Call Sam.")
            _ = engine.preview(words: contradiction)
            #expect(stop(engine, expected) == "Never share this with anyone.")
            _ = engine.processTranscriptionResult(words: contradiction)
            #expect(engine.preview(words: expected) == "\(prefix) \(sentence)")
            #expect(stop(engine, expected) == sentence)
        }
    }

    @Test func bothNeighboursNeedMatchingTimesConfidenceAndSpelling() {
        let engine = afterCut()
        let displaced = words("Start", from: 18) + words("work.", from: 24)
        #expect(stop(engine, displaced) == "Start work.")
        for index in 0...1 {
            #expect(stop(engine, words("Start work.", from: 18, lowConfidenceAt: index)) == "Start work.")
        }
        let heard = words("Share this with anyone.", from: 18)
        let changed = "Share this with everyone."
        #expect(stop(afterCut("\(prefix) Never share this with anyone. Call Sam."), heard, text: changed) == changed)
        let drift = words("Share this with", from: 18) + words("anyone.", from: 29)
        let engineWithDrift = afterCut("\(prefix) Never share this with anyone. Call Sam.")
        #expect(stop(engineWithDrift, drift) == "Never share this with anyone.")
        let contraction = afterCut("\(prefix) Perhaps we'll see tomorrow. Call Sam.")
        #expect(stop(contraction, words("Well see tomorrow.", from: 18)) == "Well see tomorrow.")
    }

    @Test func eitherOccurrenceCanDropWithoutLosingTheIntentionalDouble() {
        let sentence = "That that is true is obvious."
        for dropped in 0...1 {
            let engine = afterCut("\(prefix) \(sentence) Call Sam.")
            var tail = words("\(sentence) Call Sam. Pack lightly.", from: 15)
            tail.remove(at: dropped)
            #expect(stop(engine, tail) == "\(sentence) Call Sam. Pack lightly.")
            #expect(engine.preview(words: tail) == "\(prefix) \(sentence) Call Sam. Pack lightly.")
            var commits: [String] = []
            for _ in 0..<4 {
                let result = engine.processTranscriptionResult(words: tail)
                if !result.newlyConfirmedText.isEmpty { commits.append(result.newlyConfirmedText) }
            }
            #expect(commits == [sentence])
            #expect(engine.confirmedText == "\(prefix) \(sentence)")
        }
    }

    @Test func restoreAtMostOneDistinctOccurrenceWithoutShorteningALongerRun() {
        let engine = afterCut("\(prefix) Go, go, go before it rains. Call Sam.")
        let spoken = "Go, go, go before it rains."
        let full = words(spoken, from: 15)
        for dropped in 0...2 {
            var tail = full
            tail.remove(at: dropped)
            #expect(stop(engine, tail) == spoken)
            #expect(engine.preview(words: tail) == "\(prefix) \(spoken)")
        }
        #expect(stop(engine, Array(full.dropFirst()), text: "Go, go   before it rains!") == "Go, go, go   before it rains!")
        for unchanged in [spoken, "Go, go, go, go before it rains."] {
            #expect(stop(engine, words(unchanged, from: 15)) == unchanged)
        }
        let simultaneous = words("Go,", from: 16) + words("go", from: 16) + Array(full.dropFirst(3))
        #expect(stop(engine, simultaneous) == "Go, go before it rains.")
    }

    @Test func repeatedPhraseAcrossASentenceNeedsIndependentAudio() {
        let ending = "The ticket says New York."
        let engine = afterCut("\(ending) New York is our destination. Call Sam.")
        #expect(stop(engine, words("York is our destination.", from: 18)) == "New York is our destination.")
        #expect(stop(engine, words("York is", from: 18)) == "York is")
        let config = AgreementConfig(recoverJoinWord: true)
        let overlapping = WordAgreementEngine(config: config)
        let sameAudio = words(ending) + words("New York is our destination. Call Sam.", from: 10)
        for _ in 0...config.tokenConfirmationsNeeded {
            _ = overlapping.processTranscriptionResult(words: sameAudio)
        }
        #expect(stop(overlapping, words("York is our destination.", from: 13)) == "York is our destination.")
    }

    @Test func bothPassesMustHaveDistinctOnsetsBeforeRestoringARepeat() {
        for ambiguousPass in [2, 3] {
            let engine = WordAgreementEngine(config: AgreementConfig(recoverJoinWord: true))
            for pass in 0...3 {
                let second = pass == ambiguousPass ? 16 : 18
                let full = words("\(prefix) That") + words("that", from: second)
                    + words("is true is obvious. Call Sam.", from: 21)
                _ = engine.processTranscriptionResult(words: full)
            }
            let tail = words("That", from: 15) + words("is true is obvious.", from: 21)
            #expect(stop(engine, tail) == "That is true is obvious.")
        }
    }
}
#endif
