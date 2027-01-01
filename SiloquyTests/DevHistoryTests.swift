#if SILOQUY_REDESIGN
import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Siloquy

struct DevHistoryTests {
    @MainActor
    @Test func recentSectionRefreshesWhileHomeStaysOpen() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Transcription.self, configurations: config)
        let context = container.mainContext
        let first = Transcription(text: "First", duration: 1, transcriptionStatus: .completed)
        first.timestamp = Date().addingTimeInterval(-10)
        context.insert(first)
        try context.save()
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 400),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var height: CGFloat = 0
        let root = DevRecentHistory { _ in }
            .modelContainer(container)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        let host = NSHostingView(rootView: root)
        window.contentView = host
        func waitUntil(_ ready: () -> Bool) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(3))
            repeat {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            } while !ready() && ContinuousClock.now < deadline
            try #require(ready())
        }
        try await waitUntil { height > 0 }
        let pending = Transcription(text: "", duration: 1)
        context.insert(pending)
        try context.save()
        let oneRow = height
        pending.text = "Second"
        pending.transcriptionStatus = TranscriptionStatus.completed.rawValue
        try context.save()
        try await waitUntil { height > oneRow + 35 }
        context.delete(pending)
        try context.save()
        try await waitUntil { height == oneRow }
    }

    @MainActor
    @Test func recentDictationsScanPastOldPlaceholdersWithoutChangingHistory() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Transcription.self, configurations: config)
        let context = container.mainContext
        let now = Date()
        var age = 0
        @discardableResult
        func add(_ text: String, _ status: TranscriptionStatus = .completed) -> Transcription {
            let entry = Transcription(text: text, duration: 1, transcriptionStatus: status)
            entry.timestamp = now.addingTimeInterval(-Double(age))
            age += 1
            context.insert(entry)
            return entry
        }
        let cancelled = add(Transcription.canceledTranscriptionText, .canceled)
        let silent = add("")
        add("Recognition failed", .failed)
        add("In progress", .pending)
        let live = add("Still recording", .pending)
        live.transcriptionDuration = 1
        live.audioFileURL = "file:///recording.wav"
        add("").enhancedText = "Enhancement failed: unavailable"
        for _ in 0..<27 { add(" \n\t") }
        try context.save()
        #expect(try DevRecentHistory.recentDictations(in: context).isEmpty)

        let spoken = add("Cancelled")
        spoken.transcriptionStatus = nil
        let imported = add("No speech", .pending)
        imported.transcriptionDuration = 1
        imported.audioFileURL = "file:///transcribed_test.wav"
        let enhanced = add("")
        enhanced.enhancedText = "Only the refined text remains"
        let oldest = add("Older recording")
        try context.save()
        #expect(try DevRecentHistory.recentDictations(in: context).map(\.id) == [spoken.id, imported.id, enhanced.id])
        #expect(try context.fetchCount(FetchDescriptor<Transcription>()) == age)
        #expect(cancelled.historyStatus == .canceled && silent.text.isEmpty)
        #expect(!context.hasChanges)
        context.delete(spoken)
        try context.save()
        #expect(try DevRecentHistory.recentDictations(in: context).map(\.id) == [imported.id, enhanced.id, oldest.id])
    }

    @MainActor
    @Test(arguments: [true, false])
    func fileWarningSurvivesLanguageChangeAndUndo(translation: Bool) throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Transcription.self, configurations: config)
        let entry = Transcription(text: "Olá", duration: 1)
        let files = AudioTranscriptionManager()
        let file = AudioFileQueueItem(url: URL(filePath: "/example.wav"))
        file.transcription = try AudioTranscriptionManager.finishFile(
            entry, policy: .keep, in: container.mainContext, refinementRequested: !translation,
            writingLimit: translation ? .incompleteOutput : nil
        )
        files.queue = [file]
        let warning = try #require(file.transcription?.writingWarning)
        let portuguese = try #require(DictationLanguage.named("pt-PT"))
        let original = entry.historyVersion
        let corrected = original.withLanguage(portuguese)
        #expect(try entry.replaceHistoryVersion(original, with: corrected, raw: "Olá", files: files))
        #expect(file.transcription?.writingWarning == warning)
        let valid = Transcription.HistoryVersion(text: translation ? "Hello" : "Olá!", model: "Gemma",
            prompt: translation ? "Translate" : "Refine", duration: 0.4, languageID: portuguese.id)
        #expect(try entry.replaceHistoryVersion(corrected, with: valid, raw: "Olá", files: files))
        #expect(file.transcription?.writingWarning == nil)
        #expect(try entry.replaceHistoryVersion(valid, with: corrected, raw: "Olá", files: files))
        #expect(file.transcription?.writingWarning == warning)
        #expect(file.transcription?.historyText == "Olá")
    }

    @MainActor
    @Test func editsAndUndoRefreshTheMatchingFileResult() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Transcription.self, configurations: config)
        let context = container.mainContext
        let entry = Transcription(text: "hej", duration: 1, enhancedText: "Hej!", aiEnhancementModelName: "Old",
                                  promptName: "Refine", enhancementDuration: 0.4, transcriptionStatus: .completed)
        #expect(entry.historyLanguage == nil)
        context.insert(entry)
        try context.save()
        let manager = AudioTranscriptionManager()
        let file = AudioFileQueueItem(url: URL(filePath: "/example.wav"))
        file.transcription = .init(entry, saved: true)
        let temporary = AudioFileQueueItem(url: URL(filePath: "/temporary.wav"))
        temporary.transcription = .init(entry, saved: false)
        manager.queue = [file, temporary]
        let previous = entry.historyVersion
        let update = Transcription.HistoryVersion(text: "Hello!", model: "Gemma", prompt: "Translate",
                                                  duration: 0.2, languageID: "sv-SE")
        let changed = try entry.replaceHistoryVersion(previous, with: update, raw: "hej", files: manager)
        #expect(changed)
        let otherContext = ModelContext(container)
        let saved = try #require(otherContext.fetch(FetchDescriptor<Transcription>()).first)
        #expect(saved.historyLanguage?.id == "sv-SE")
        #expect(saved.historyVersion == update)
        #expect(file.transcription?.historyText == "Hello!")
        #expect(file.transcription?.promptName == "Translate")
        #expect(temporary.transcription?.historyText == "Hej!")
        let conflict = try entry.replaceHistoryVersion(previous, with: previous, raw: "hej", files: manager)
        #expect(!conflict)
        #expect(entry.historyVersion == update)
        let restored = try entry.replaceHistoryVersion(update, with: previous, raw: "hej", files: manager)
        #expect(restored)
        #expect(entry.historyVersion == previous)
        #expect(entry.historyRawText == "hej")
        #expect(file.transcription?.historyText == "Hej!")
        #expect(file.transcription?.promptName == "Refine")
    }

    @MainActor
    @Test func changeOriginalLanguageAfterReopenKeepsTheWordsAndAllowsUndo() throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Transcription.self, configurations: config)
        let entry = Transcription(text: "hej", duration: 1, enhancedText: "Hello!", promptName: "Translate",
                                  transcriptionStatus: .completed)
        entry.dictationLanguageID = DictationLanguage.english.id
        container.mainContext.insert(entry)
        try container.mainContext.save()
        let context = ModelContext(container)
        let saved = try #require(context.fetch(FetchDescriptor<Transcription>()).first)
        let files = AudioTranscriptionManager()
        let before = saved.historyVersion
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        let after = before.withLanguage(swedish)
        let changed = try saved.replaceHistoryVersion(before, with: after, raw: "hej", files: files)
        #expect(changed)
        #expect(saved.historyLanguage == swedish)
        #expect(saved.historyText == "Hello!")
        #expect(saved.promptName == "Translate")
        let undone = try saved.replaceHistoryVersion(after, with: before, raw: "hej", files: files)
        #expect(undone)
        #expect(saved.historyVersion == before)
    }

    @Test func csvPreservesLegacyPowerModeColumnAndEscaping() {
        let old = Transcription(text: "old", duration: 2, transcriptionStatus: .completed)
        old.powerModeName = "  Review  "
        old.powerModeEmoji = "📋"
        let new = Transcription(text: "new", duration: 3, transcriptionStatus: .completed)
        let service = VoiceInkCSVExportService()
        let rows = service.generateCSV(for: [old, new]).split(separator: "\n")
            .map { $0.split(separator: ",", omittingEmptySubsequences: false) }
        #expect(rows.map(\.count) == [10, 10, 10])
        #expect(rows.map { $0[5] } == ["Power Mode", "📋 Review", ""])
        #expect(rows[0][9] == "Duration")
        old.powerModeName = "A, B"
        new.text = "Say \"hello\""
        let quoted = service.generateCSV(for: [old, new])
        #expect(quoted.contains("\"📋 A, B\""))
        #expect(quoted.contains("\"Say \"\"hello\"\"\""))
    }

    @Test func previewAndClipboardPreferEnhancedWithoutLosingRaw() {
        let item = Transcription(text: "raw", duration: 3, enhancedText: "Enhanced.", transcriptionStatus: .completed)
        #expect(item.historyText == "Enhanced.")
        #expect(item.historyRawText == "raw")
        #expect(item.historyLabel == "Enhanced")
        item.enhancedText = " \n"
        #expect(item.historyText == "raw")
        #expect(item.historyLabel == "Original")
        item.text = "   "
        #expect(item.historyText == nil)
        #expect(item.historyLabel == "No speech")
    }

    @Test func historyNamesTheCurrentResultWithoutChangingTheRecordedAction() {
        let item = Transcription(text: "hello", duration: 2, enhancedText: "Hello.", transcriptionStatus: .completed)
        item.recordOutput(nil)
        item.promptName = PredefinedPrompts.refinePrompt().devActionTitle
        #expect(item.historyLabel == "Refined")
        #expect(item.historyCopyLabel == "Copy refined text")
        item.promptName = CustomPrompt.translation(to: .english).devActionTitle
        #expect(item.historyLabel == "Translated")
        #expect(item.historyCopyLabel == "Copy translated text")
        item.promptName = "Old custom prompt"
        #expect(item.historyLabel == "Enhanced")
        item.enhancedText = nil
        #expect(item.historyLabel == "Original")
        #expect(item.historyCopyLabel == "Copy original")
        #expect(item.recordedOutput == "raw")
    }

    @Test func legacyFailureIsNeverCopiedOrCountedAsEnhanced() {
        let diagnostic = "Enhancement failed: synthetic error"
        let item = Transcription(text: "raw", duration: 1, enhancedText: diagnostic, transcriptionStatus: .completed)
        #expect(item.historyText == "raw")
        #expect(item.historyEnhancedText == nil)
        #expect(item.historyLabel == "Original")
        #expect(item.enhancedText == diagnostic)
        // A legitimate enhancement can itself be a description of an error.
        item.enhancementDuration = 0.2
        #expect(item.historyEnhancedText == diagnostic)
    }

    @Test func cancelledFailedAndLiveRecordingsHaveNoClipboardText() {
        for status in [TranscriptionStatus.canceled, .failed, .pending] {
            let item = Transcription(text: "placeholder", duration: 3, enhancedText: "placeholder",
                                     audioFileURL: "file:///recordings/current.wav",
                                     transcriptionDuration: 1, transcriptionStatus: status)
            #expect(item.historyRawText == nil)
            #expect(item.historyEnhancedText == nil)
            #expect(item.historyText == nil)
        }
    }

    @Test func olderImportsAndRetriesRemainUsableAfterAudioCleanup() {
        for prefix in ["transcribed_", "retranscribed_"] {
            let item = Transcription(text: "finished", duration: 1,
                                     audioFileURL: "file:///recordings/\(prefix)example.wav",
                                     transcriptionDuration: 0.15)
            #expect(item.historyText == "finished")
            #expect(item.historyStatus == .completed)
            #expect(item.transcriptionStatus == "pending")
            item.audioFileURL = nil
            #expect(item.historyText == "finished")
        }
    }

    @MainActor
    @Test func latestCancelledRecordingNeverFallsBackToOlderPrivateText() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Transcription.self, configurations: configuration)
        let context = container.mainContext
        let older = Transcription(text: "private sample", duration: 1, transcriptionStatus: .completed)
        let latest = Transcription(text: Transcription.canceledTranscriptionText, duration: 1, transcriptionStatus: .canceled)
        older.timestamp = latest.timestamp.addingTimeInterval(-1)
        context.insert(older)
        context.insert(latest)
        try context.save()
        let last = try #require(LastTranscriptionService.getLastTranscription(from: context))
        #expect(last.id == latest.id)
        #expect(last.historyText == nil)
    }
}
#endif
