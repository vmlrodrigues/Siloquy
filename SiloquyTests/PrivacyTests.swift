import Foundation
import Testing
@testable import Siloquy

@MainActor
struct PrivacyTests {
    @Test func legacyPromptKeepsUserInstructionsButDropsContextFlags() throws {
        let data = Data("""
        {
            "id":"697EC589-B007-4AD8-B9B4-953DFAAC0B18",
            "title":"Notes", "promptText":"Write concise notes.",
            "isActive":true, "icon":"pencil", "isPredefined":false,
            "triggerWords":["notes"], "dictationLanguage":"sv-SE",
            "usesScreenContext":true, "usesClipboardContext":true
        }
        """.utf8)
        let prompt = try JSONDecoder().decode(CustomPrompt.self, from: data)
        #expect(prompt.dictationLanguage == "sv-SE")
        #expect(prompt.triggerWords == ["notes"])
        #expect(prompt.finalPromptText.contains("Write concise notes."))
        let encoded = String(decoding: try JSONEncoder().encode(prompt), as: UTF8.self)
        #expect(!encoded.contains("usesScreenContext"))
        #expect(!encoded.contains("usesClipboardContext"))
    }

    @Test func builtInPromptsNeverRequestAmbientText() {
        for prompt in PredefinedPrompts.createDefaultPrompts() {
            for tag in ["CURRENTLY_SELECTED_TEXT", "CLIPBOARD_CONTEXT", "CURRENT_WINDOW_CONTEXT"] {
                #expect(!prompt.finalPromptText.contains(tag))
            }
        }
    }

    @Test func legacyBackupsIgnoreRetiredProfilesAndKeepDictionary() throws {
        let data = Data("""
        {
            "version":"0.18.0",
            "powerModeConfigs":[{"name":"Notes","autoSendKey":"enter","appConfigs":[{}]}],
            "powerModeShortcuts":{"obsolete":true},
            "customEmojis":["📓"],
            "vocabularyWords":[{"word":"Siloquy"}]
        }
        """.utf8)
        let backup = try JSONDecoder().decode(BackupFile.self, from: data)
        #expect(backup.vocabularyWords?.first?.word == "Siloquy")
        #expect(BackupCategory(rawValue: "powerMode") == nil)
        #expect(ViewType(destination: "Power Mode") == nil)
        let encoded = String(decoding: try JSONEncoder().encode(backup), as: UTF8.self)
        #expect(!encoded.contains("powerMode"))
        #expect(!encoded.contains("customEmojis"))
        #expect(!encoded.contains("appConfigs"))
    }

    @Test func deletingOldRequestLeavesTextAndAudioIntact() {
        let transcription = Transcription(text: "hello", duration: 1, enhancedText: "Hello.", audioFileURL: "file:///test.wav")
        #expect(transcription.aiRequestSystemMessage == nil)
        #expect(transcription.aiRequestUserMessage == nil)
        transcription.aiRequestSystemMessage = "Legacy prompt"
        transcription.aiRequestUserMessage = "Legacy input"
        transcription.removeSavedRequest()
        #expect(transcription.aiRequestSystemMessage == nil)
        #expect(transcription.aiRequestUserMessage == nil)
        #expect(transcription.text == "hello")
        #expect(transcription.enhancedText == "Hello.")
        #expect(transcription.audioFileURL == "file:///test.wav")
    }
}
