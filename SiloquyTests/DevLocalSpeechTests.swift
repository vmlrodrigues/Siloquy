#if SILOQUY_REDESIGN
import Foundation
import Testing
@testable import Siloquy

@MainActor
struct DevLocalSpeechTests {
    @Test func whisperUsesOnlyTheBuiltInHintForTheRequestLanguage() {
        SpeechRequest.$languageCode.withValue("en") {
            let prompt = WhisperPrompt()
            #expect(prompt.transcriptionPrompt == "Hello, how are you doing? Nice to meet you.")
            SpeechRequest.$languageCode.withValue("uk") {
                prompt.updateTranscriptionPrompt()
                #expect(prompt.transcriptionPrompt.isEmpty)
                #expect(WhisperPrompt.builtInPrompt(for: SpeechRequest.selectedLanguage).isEmpty)
            }
            #expect(WhisperPrompt.builtInPrompt(for: SpeechRequest.selectedLanguage).hasPrefix("Hello"))
        }
        #expect(WhisperPrompt.builtInPrompt(for: nil).isEmpty)
    }

    @Test func onlyBuiltInSpeechModelsReachDev() {
        let models = TranscriptionModelRegistry.appModels
        #expect(models.allSatisfy {
            $0 is NativeAppleModel || $0 is FluidAudioModel || $0 is WhisperModel
        })
        let names = Set(models.map(\.name))
        #expect(names.count == models.count)
        #expect(names.contains("parakeet-tdt-0.6b-v2"))
        #expect(names.contains("parakeet-tdt-0.6b-v3"))
        #expect(names.contains("apple-speech"))
        #expect(names.contains("ggml-large-v3-turbo-q5_0"))
    }

    @Test func sameNameCustomEndpointCannotClaimALocalModel() throws {
        let parakeet = try #require(TranscriptionModelRegistry.appModels.first { $0.name == "parakeet-tdt-0.6b-v3" })
        let custom = CustomCloudModel(
            name: parakeet.name, displayName: parakeet.displayName, description: "",
            apiEndpoint: "https://example.invalid", modelName: parakeet.name
        )
        #expect(TranscriptionModelRegistry.builtInModel(matching: parakeet)?.id == parakeet.id)
        #expect(TranscriptionModelRegistry.builtInModel(matching: custom) == nil)
    }

    @Test func oldBackupIgnoresCloudDefinitionsAndKeepsDictionary() throws {
        let data = Data("""
        {
            "version":"0.18.0",
            "customCloudModels":[{"apiEndpoint":"https://example.invalid", "apiKey":"ignored"}],
            "vocabularyWords":[{"word":"Siloquy"}]
        }
        """.utf8)
        let backup = try JSONDecoder().decode(BackupFile.self, from: data)
        #expect(BackupCategory(rawValue: "customModels") == nil)
        #expect(backup.customCloudModels == nil)
        #expect(backup.vocabularyWords?.first?.word == "Siloquy")
        let encoded = String(decoding: try JSONEncoder().encode(backup), as: UTF8.self)
        #expect(!encoded.contains("customCloudModels"))
        #expect(!encoded.contains("apiKey"))
    }
}
#endif
