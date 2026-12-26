#if SILOQUY_REDESIGN
import Testing
@testable import Siloquy

struct DevFillerWordTests {
    @Test(arguments: ["pt", "pt-PT", "pt-BR", "pt_BR", "de-DE", "auto", "unknown", ""])
    func preservesRealWordsOutsideEnglish(_ language: String) {
        let text = "Um café e um pastel, por favor."
        let filtered = TranscriptionOutputFilter.filter(
            text, languageCode: language, fillerWords: FillerWordManager.defaultFillerWords
        )
        #expect(filtered == text)
    }

    @Test func unconfirmedLanguageKeepsWordsButStillRemovesNoise() {
        let filtered = TranscriptionOutputFilter.filter(
            "[noise] Um minuto.  ", languageCode: nil, fillerWords: ["um"]
        )
        #expect(filtered == "Um minuto.")
    }

    @Test(arguments: ["en", "en-US", "en_GB", "EN-AU"])
    func englishRetainsFillerPreference(_ language: String) {
        let text = "Um, just a moment."
        #expect(TranscriptionOutputFilter.filter(text, languageCode: language, fillerWords: ["um"]) == "just a moment.")
        #expect(TranscriptionOutputFilter.filter(text, languageCode: language, fillerWords: []) == text)
    }
}
#endif
