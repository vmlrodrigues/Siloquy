#if SILOQUY_REDESIGN
import Foundation
import Testing
@testable import Siloquy

struct LivePreviewTests {
    @Test func previewUsesOnlySpareTimeBetweenRegularPasses() {
        var config = AgreementConfig()
        #expect(config.previewDelay(after: .zero) == nil)
        config.livePreview = true
        #expect(config.previewDelay(after: .zero) == .milliseconds(500))
        #expect(config.previewDelay(after: .milliseconds(100)) == .milliseconds(500))
        #expect(config.previewDelay(after: .milliseconds(250)) == nil)
        #expect(config.previewDelay(after: .seconds(2)) == nil)
    }

    @Test func previewCannotCommitWordsOrChangeWhereTheFinalPassStarts() {
        let config = AgreementConfig(livePreview: true)
        let engine = WordAgreementEngine(config: config)
        let words = "Send the files on Tuesday. Review the changes. Merge tomorrow."
            .split(separator: " ").enumerated().map {
                TimedWord(text: String($0.element), startTime: Double($0.offset), endTime: Double($0.offset + 1))
            }
        let correction = TimedWord(text: "Wednesday.", startTime: 4, endTime: 5)
        var revised = words
        revised[4] = correction
        for _ in 0..<config.tokenConfirmationsNeeded {
            #expect(engine.preview(words: revised).contains("Wednesday."))
            #expect(engine.processTranscriptionResult(words: words).newlyConfirmedText.isEmpty)
            #expect(engine.confirmedEndTime == 0)
            #expect(engine.hypothesisStartTime == 0)
        }
        let confirmed = engine.processTranscriptionResult(words: words)
        #expect(confirmed.newlyConfirmedText == "Send the files on Tuesday.")
        #expect(engine.hypothesisStartTime == 5)
        #expect(engine.preview(words: Array(words.dropFirst(5))) == confirmed.fullText)
        #expect(engine.confirmedEndTime == 5)
        #expect(engine.hypothesisStartTime == 5)
        engine.reset()
        #expect(engine.preview(words: [correction]) == "Wednesday.")
    }
}
#endif
