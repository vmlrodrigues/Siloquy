#if SILOQUY_REDESIGN
import Foundation
import SwiftData
import Testing
@testable import Siloquy

// Preserve the v0.18 schema independently of the app's current @Model.
private enum PreviousHistory {
    @Model
    final class Transcription {
        var id: UUID
        var text: String
        var enhancedText: String?
        var timestamp: Date
        var duration: TimeInterval
        var audioFileURL: String?
        var transcriptionModelName: String?
        var aiEnhancementModelName: String?
        var promptName: String?
        var transcriptionDuration: TimeInterval?
        var enhancementDuration: TimeInterval?
        var aiRequestSystemMessage: String?
        var aiRequestUserMessage: String?
        var powerModeName: String?
        var powerModeEmoji: String?
        var transcriptionStatus: String?

        init(id: UUID) {
            self.id = id
            timestamp = Date()
            duration = 2.5
            text = "synthetic raw"
            enhancedText = "Synthetic result."
            powerModeName = "Legacy mode"
            transcriptionStatus = "completed"
        }
    }
}

@MainActor
struct DevUpgradeStoreTests {
    @Test func previousHistorySurvivesUpgradeAndRetryMetadataSurvivesReopen() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("test.store")
        let id = UUID()
        let legacyMarker = Data(#"{"word":"Polish","position":"start"}"#.utf8)
        func configuration() -> ModelConfiguration {
            ModelConfiguration(url: url, cloudKitDatabase: .none)
        }
        do {
            let old = try ModelContainer(for: PreviousHistory.Transcription.self, configurations: configuration())
            old.mainContext.insert(PreviousHistory.Transcription(id: id))
            try old.mainContext.save()
        }
        do {
            let current = try ModelContainer(for: Transcription.self, configurations: configuration())
            let entries = try current.mainContext.fetch(FetchDescriptor<Transcription>())
            #expect(entries.count == 1)
            let entry = try #require(entries.first)
            #expect(entry.id == id)
            #expect(entry.text == "synthetic raw")
            #expect(entry.enhancedText == "Synthetic result.")
            #expect(entry.powerModeName == "Legacy mode")
            #expect(entry.dictationLanguageID == nil)
            #expect(entry.recordedOutput == nil)
            #expect(entry.recordedTriggerData == nil)
            entry.dictationLanguageID = "sv-SE"
            entry.recordOutput(nil)
            let triggered = Transcription(text: "Polish, send it.", duration: 1, transcriptionStatus: .completed)
            triggered.recordedOutput = "voice." + PredefinedPrompts.defaultPromptId.uuidString
            triggered.recordedTriggerData = legacyMarker
            current.mainContext.insert(triggered)
            try current.mainContext.save()
        }
        let reopened = try ModelContainer(for: Transcription.self, configurations: configuration())
        let entries = try reopened.mainContext.fetch(FetchDescriptor<Transcription>())
        let entry = try #require(entries.first { $0.id == id })
        #expect(entry.dictationLanguageID == "sv-SE")
        #expect(entry.recordedOutput == "raw")
        let triggered = try #require(entries.first { $0.id != id })
        #expect(triggered.recordedTriggerData == legacyMarker)
        #expect(triggered.recordedOutput == "voice." + PredefinedPrompts.defaultPromptId.uuidString)
    }
}
#endif
