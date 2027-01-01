#if SILOQUY_REDESIGN
import AppKit
import SwiftData
import SwiftUI
import Testing
@testable import Siloquy

@MainActor
struct DevRecoveryTests {
    @Test func partialBackupsOnlyOfferSupportedSettings() throws {
        #expect(BackupCategory(rawValue: "prompts") == nil)
        for json in [#"{"vocabularyWords":[{"word":"test"}]}"#,
                     #"{"customPrompts":[],"generalSettings":{"isTranscriptionCleanupEnabled":true}}"#,
                     #"{"generalSettings":{"primaryRecordingShortcutModeRawValue":"toggle"}}"#] {
            let backup = try JSONDecoder().decode(BackupFile.self, from: Data(json.utf8))
            let preview = DevBackupPreview(backup)
            #expect(!preview.summary.contains("prompts"))
            #expect(!preview.categories.contains(.general))
            #expect(preview.categories.contains(.dictionary) == (backup.vocabularyWords != nil))
        }
    }

    @Test func exportedGeneralSettingsExcludeDeletionRulesAndDevicePreferences() throws {
        let json = """
        {"isTranscriptionCleanupEnabled":true,"transcriptionRetentionMinutes":0,
         "isAudioCleanupEnabled":true,"audioRetentionPeriod":1,"launchAtLoginEnabled":true,
         "primaryRecordingShortcutModeRawValue":"toggle","restoreClipboardAfterPaste":false}
        """
        let preferences = try JSONDecoder().decode(GeneralBackup.self, from: Data(json.utf8))
        let encoded = try JSONEncoder().encode(preferences)
        let fields = try JSONDecoder().decode([String: Bool].self, from: encoded)
        #expect(fields == ["restoreClipboardAfterPaste": false])
    }

    @Test func olderBackupsSkipPromptsWithoutReadingOrReexportingTheirContents() throws {
        // A legacy entry may not even match today's prompt schema.
        let settings: [String: Any] = [
            "version": "0.18.0",
            "customPrompts": [["title": "Private title", "promptText": "Private instructions"]],
            "vocabularyWords": [["word": "Siloquy"]],
            "generalSettings": ["restoreClipboardAfterPaste": false]
        ]
        let json = try JSONSerialization.data(withJSONObject: settings)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["format": 1, "settings": settings],
                                                       format: .binary, options: 0)
        for data in [json, plist] {
            let backup = try DevSettingsArchive.decode(data)
            let preview = DevBackupPreview(backup)
            #expect(preview.categories == [.general, .dictionary])
            #expect(preview.summary.contains("no longer imports custom prompts"))
            #expect(!preview.summary.contains("Private"))
            let exported = try DevSettingsArchive.encode(backup)
            let archive = try PropertyListSerialization.propertyList(from: exported, format: nil)
            let envelope = try #require(archive as? [String: Any])
            let fields = try #require(envelope["settings"] as? [String: Any])
            #expect(Set(fields.keys) == ["version", "vocabularyWords", "generalSettings"])
            let restored = try DevSettingsArchive.decode(exported)
            #expect(!restored.hasLegacyPrompts)
            #expect(restored.vocabularyWords?.first?.word == "Siloquy")
            #expect(restored.generalSettings?.restoreClipboardAfterPaste == false)
        }
    }

    @Test func promptOnlyBackupsExplainWhyNothingWillBeImported() throws {
        let data = Data(#"{"customPrompts":[{"title":"Private title"}]}"#.utf8)
        let preview = DevBackupPreview(try DevSettingsArchive.decode(data))
        #expect(preview.categories.isEmpty)
        #expect(preview.summary.contains("no longer imports custom prompts"))
        #expect(!preview.summary.contains("Private"))
    }

    @Test func e4bDownloadMatchesTestedRevision() {
        // #107. Metadata from the published file, independent of the service defaults.
        let model = GemmaService.e4b
        #expect(model.downloadURL.absoluteString == "https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm/resolve/b36a48015f01c40eb6f973fc4dd3b7e67d1f734e/gemma-4-E4B-it.litertlm")
        #expect(model.fileSizeBytes == 3_486_040_064)
        #expect(model.downloadSHA256 == "5fe10535721076d52470ace26f54952b1648fbbaf5e56f707e5432a74dc5bd1d")
        #expect(model.previousVersions.contains {
            $0.bytes == 3_659_530_240 &&
            $0.sha256 == "0b2a8980ce155fd97673d8e820b4d29d9c7d99b8fa6806f425d969b145bd52e0"
        })
    }

    @Test func repairChecksDownloadsBeforeReplacingOnlyTheDevCopy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let local = root.appendingPathComponent("Dev")
        try FileManager.default.createDirectory(at: local, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("new")
        let model = LocalModel(id: GemmaService.e4b.id, displayName: "Test", detail: "",
                               filename: GemmaService.e4b.filename, downloadURL: source, fileSizeBytes: 4,
                               downloadSHA256: "770e607624d689265ca6c44884d0807d9b054d23c473c106c72be9de08b7376c")
        let shared = root.appendingPathComponent(model.filename)
        let destination = local.appendingPathComponent(model.filename)
        try Data("shared".utf8).write(to: shared)
        let service = GemmaService(modelDirectory: local, readOnlyModelDirectory: root,
                                   fixedModel: model, automaticallyInitialize: false)
        service.engineState = .error("damaged file")
        #expect(service.needsSetup)
        #expect(service.modelPath(for: model) == shared)
        service.repairModel()
        #expect(service.downloadStates[model.id] == .downloading(0))
        service.cancelDownload(for: model)
        service.downloadStates[model.id] = .error("failed repair")
        service.refreshDownloadStates()
        #expect(service.downloadStates[model.id] == .error("failed repair"))
        for invalid in ["bad", "evil", "extra"] {
            try Data(invalid.utf8).write(to: source)
            await #expect(throws: GemmaError.self) {
                try await service.installDownload(source, for: model, validate: { _ in
                    Issue.record("Invalid download reached LiteRT")
                    return true
                })
            }
            #expect(!FileManager.default.fileExists(atPath: destination.path))
        }
        try Data("good".utf8).write(to: source)
        try await service.installDownload(source, for: model, validate: { _ in true })
        #expect(service.modelPath(for: model) == destination)
        #expect(try Data(contentsOf: destination) == Data("good".utf8))

        try Data("dev".utf8).write(to: destination)
        try Data("evil".utf8).write(to: source)
        await #expect(throws: GemmaError.self) {
            try await service.installDownload(source, for: model, validate: { _ in true })
        }
        try Data("good".utf8).write(to: source)
        await #expect(throws: GemmaError.self) {
            try await service.installDownload(source, for: model, validate: { _ in false })
        }
        let cancelled = Task { @MainActor in
            try await service.installDownload(source, for: model, validate: { _ in true })
        }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try Data(contentsOf: destination) == Data("dev".utf8))
        try await service.installDownload(source, for: model, validate: { _ in true })
        #expect(try Data(contentsOf: destination) == Data("good".utf8))
        #expect(try Data(contentsOf: shared) == Data("shared".utf8))
        #expect(service.engineState == .notReady)
    }

    private final class TestSession: TranscriptionSession, WhisperModelProvider, PromptLanguages {
        let isModelLoaded = false
        let whisperContext: WhisperContext? = nil
        let loadedWhisperModel: WhisperModelFile? = nil
        let availableModels: [WhisperModelFile] = []
        let current = DictationLanguage.english
        var transcription = "Test words"
        var failsRecognition = false
        var enabled: [DictationLanguage] { DictationLanguage.available }
        func prepare(model: any TranscriptionModel) async throws -> ((Data) -> Void)? { nil }
        func transcribe(audioURL: URL) async throws -> TranscriptionResult {
            if failsRecognition { throw VoiceInkEngineError.transcriptionFailed }
            return TranscriptionResult(text: transcription, languageCode: "en")
        }
        func cancel() {}
    }

    /// Exercise the real filtering, validation and error mapping without a model.
    private final class StubGemma: AIService {
        var reply: Result<String, GemmaError>?
        var requests = 0

        override func enhanceWithGemma(text: String, systemPrompt: String, timeout: TimeInterval) async throws -> String {
            requests += 1
            return try #require(reply).get()
        }
    }

    private final class Writing: AIEnhancementService {
        enum Outcome { case unavailable, failure, success, raw }
        var outcome = Outcome.unavailable
        var duringEnhancement: (() throws -> Void)?
        var input: String?
        var receivedPrompt: CustomPrompt?
        private var useStub: Bool { (getAIService() as? StubGemma)?.reply != nil }
        override var isConfigured: Bool { useStub || outcome != .unavailable }
        override func enhance(_ text: String, transcriptionLanguageCode: String?, prompt: CustomPrompt?,
                              sourceLanguage: DictationLanguage?) async throws -> (String, TimeInterval, String?) {
            #expect(sourceLanguage == .english)
            input = text
            receivedPrompt = prompt
            try duringEnhancement?()
            if useStub {
                return try await super.enhance(text, transcriptionLanguageCode: transcriptionLanguageCode,
                                               prompt: prompt, sourceLanguage: sourceLanguage)
            }
            guard outcome == .success else { throw EnhancementError.timeout }
            return ("Testord", 0.5, prompt?.title)
        }
    }

    /// Each recording gets a private settings domain and a disposable store.
    /// No audio, model downloads, system paste events or real dictations.
    @MainActor
    private struct Scenario {
        let suite = UUID().uuidString
        let defaults: UserDefaults
        let session = TestSession()
        let directory: URL
        let container: ModelContainer
        var context: ModelContext { container.mainContext }
        let gemma: StubGemma
        let service: Writing
        let pipeline: TranscriptionPipeline

        private static func store(_ config: ModelConfiguration) throws -> ModelContainer {
            try ModelContainer(for: Transcription.self, SessionMetric.self, VocabularyWord.self,
                               WordReplacement.self, configurations: config)
        }

        init(readOnlyEntry: Transcription? = nil, legacyTriggerWords: [String] = []) throws {
            let name = suite
            defaults = try #require(UserDefaults(suiteName: name))
            if !legacyTriggerWords.isEmpty { defaults.set(legacyTriggerWords, forKey: "refineTriggerWords") }
            directory = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            if let readOnlyEntry {
                // Reopen a real row so it stays attached even when saving fails.
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let url = directory.appendingPathComponent("History.store")
                do {
                    let seed = try Self.store(ModelConfiguration(url: url, cloudKitDatabase: .none))
                    seed.mainContext.insert(readOnlyEntry)
                    try seed.mainContext.save()
                }
                container = try Self.store(ModelConfiguration(url: url, allowsSave: false, cloudKitDatabase: .none))
                container.mainContext.autosaveEnabled = false
            } else {
                container = try Self.store(ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none))
            }
            let context = container.mainContext
            gemma = StubGemma(defaults: defaults, modelDirectory: directory, automaticallyInitialize: false)
            service = Writing(aiService: gemma, modelContext: context, defaults: defaults, languages: session)
            let registry = TranscriptionServiceRegistry(modelProvider: session, modelsDirectory: directory, modelContext: context)
            pipeline = TranscriptionPipeline(modelContext: context, serviceRegistry: registry, enhancementService: service)
        }

        func finish() {
            withExtendedLifetime(container) { defaults.removePersistentDomain(forName: suite) }
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @Test func severeOmissionsRequireALongSourceAndBothLengthSignals() throws {
        let words = String(repeating: "inventory ", count: 750)
        #expect(throws: WritingLimit.incompleteOutput) {
            try WritingLimit.checkCompleteness(of: String(repeating: "inventory ", count: 20), against: words)
        }
        // Short dictations, ordinary edits and translations with long compound
        // words or shorter spellings must not be mistaken for a missing ending.
        try WritingLimit.checkCompleteness(of: "Yes.", against: "Well, I mean, yes, that's right.")
        try WritingLimit.checkCompleteness(of: String(repeating: "inventory ", count: 550), against: words)
        try WritingLimit.checkCompleteness(of: String(repeating: "Bestandsaufnahme ", count: 150), against: words)
        try WritingLimit.checkCompleteness(of: String(repeating: "ja ", count: 200), against: words)
    }

    @Test(arguments: [WritingLimit.contextLimit, .incompleteOutput], [true, false])
    func longDictationsKeepTheOriginalAndExplainTheFailure(limit: WritingLimit, translate: Bool) async throws {
        let test = try Scenario()
        defer { test.finish() }
        let words = (1...168).map { "Section \($0) has five boxes of supplies on the shelf." }.joined(separator: " ")
        test.session.transcription = words
        let short = words.split(separator: " ").prefix(270).joined(separator: " ")
        // Filtering must run before the length check.
        test.gemma.reply = limit == .contextLimit ? .failure(.contextLimit) : .success("<think>\(words)</think>\(short)")
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        let action = translate ? CustomPrompt.translation(to: swedish) : PredefinedPrompts.refinePrompt()
        test.service.selectOutput(action, for: .recording)
        let item = Transcription(text: "", duration: 1)
        item.dictationLanguageID = test.session.current.id
        test.context.insert(item)
        var recovery: TranslationRecovery?
        var pasted = [String]()
        var notices = [TranscriptionPipeline.DeliveryNotice]()
        test.pipeline.deliver = { text, _ in
            pasted.append(text.trimmingCharacters(in: .whitespacesAndNewlines))
            return .commandPosted
        }
        test.pipeline.recoverTranslation = { sample, _, saved in
            #expect(saved === item)
            recovery = sample
        }
        test.pipeline.reportDelivery = { notices.append($0) }
        await test.pipeline.run(transcription: item, audioURL: test.directory.appendingPathComponent("synthetic.wav"),
                                model: try #require(TranscriptionModelRegistry.appModels.first), session: test.session,
                                onStateChange: { _ in }, shouldCancel: { false }, onCancel: {}, onDismiss: {})
        let verification = ModelContext(test.container)
        let saved = try #require(verification.fetch(FetchDescriptor<Transcription>()).first)
        #expect(saved.historyRawText == item.text)
        #expect(item.text.contains("168"))
        #expect(saved.enhancedText == nil && saved.promptName == nil)
        #expect(limit.localizedDescription.contains("shorter sections"))
        if translate {
            #expect(pasted.isEmpty && notices.isEmpty)
            let offer = try #require(recovery)
            #expect(offer.original == item.text)
            #expect(offer.limit == limit)
            let result = await offer.retryTranslation(using: test.service, item: item, expected: item.historyVersion)
            #expect(result == .limited(limit))
        } else {
            #expect(recovery == nil)
            #expect(pasted == [item.text])
            #expect(notices == [.warning("Kept your original wording. \(limit.advice)")])
        }
        #expect(test.gemma.requests == 1)
    }

    @Test func retryAndHistoryLeaveTheLastGoodVersionIntactAfterALengthError() async throws {
        let test = try Scenario()
        defer { test.finish() }
        let item = Transcription(text: "Original words", duration: 1, enhancedText: "Previous", transcriptionStatus: .completed)
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        let action = CustomPrompt.translation(to: swedish)
        item.recordDictation(source: .english, action: action)
        test.context.insert(item)
        try test.context.save()
        let expected = item.historyVersion
        let recovery = try #require(TranslationRecovery(requested: true, original: item.text, input: item.text,
                                                        action: action, sourceLanguage: .english, languageCode: "en"))
        test.gemma.reply = .failure(.contextLimit)
        let result = await recovery.retryTranslation(using: test.service, item: item, expected: expected)
        #expect(result == .limited(.contextLimit))
        #expect(item.historyVersion == expected)
        let request = AudioTranscriptionService.RetryRequest(original: item, current: .english, choices: [action], fallback: nil)
        let retry = Transcription(text: item.text, duration: 1)
        let accepted = try await request.applyOutput(to: retry, text: item.text, languageCode: "en",
                                                     choice: .requested, using: test.service) { reason in
            #expect(reason == .limited(.contextLimit))
            return .raw
        }
        #expect(accepted && retry.recordedOutput == "raw")
        #expect(retry.enhancedText == nil && retry.text == item.text)
        #expect(item.historyVersion == expected)
    }

    @Test func longFileTranslationKeepsAnExplicitlyLabelledOriginal() throws {
        let test = try Scenario()
        defer { test.finish() }
        let action = CustomPrompt.translation(to: try #require(DictationLanguage.named("sv-SE")))
        for policy in [DevRetentionPolicy.keep, .history(minutes: 0)] {
            let item = Transcription(text: "Original", duration: 1)
            item.recordDictation(source: .english, action: action)
            let result = try AudioTranscriptionManager.finishFile(
                item, policy: policy, in: test.context, writingLimit: .incompleteOutput
            )
            #expect(result.writingWarning?.contains("Original only") == true)
            #expect(result.writingWarning?.contains("shorter sections") == true)
            #expect(result.enhancedText == nil && result.historyText == item.text)
            #expect((result.historyID != nil) == (policy == .keep))
        }
    }

    @Test func fileRefinementFallbackOnlyPromisesAPersistedOriginalAfterSaving() throws {
        let test = try Scenario()
        defer { test.finish() }
        var warnings = [String]()
        func finish(_ policy: DevRetentionPolicy, enhanced: String? = nil) throws -> AudioFileQueueItem.Result {
            let entry = Transcription(text: "Original", duration: 1, enhancedText: enhanced)
            return try AudioTranscriptionManager.finishFile(entry, policy: policy, in: test.context,
                                                            refinementRequested: true) { warnings.append($0) }
        }
        let temporary = try finish(.history(minutes: 0))
        #expect(temporary.historyID == nil)
        #expect(warnings.count == 1 && warnings[0].contains("Copy the original") && !warnings[0].contains("Saved"))
        warnings.removeAll()
        let kept = try finish(.keep)
        #expect(kept.historyID != nil)
        #expect(warnings.count == 1 && warnings[0].contains("Saved the original transcript to History"))
        warnings.removeAll()
        _ = try finish(.keep, enhanced: "Refined")
        #expect(warnings.isEmpty)
    }

    @Test func fileHistoryWriteFailureNeverClaimsTheOriginalWasSaved() throws {
        let test = try Scenario(readOnlyEntry: Transcription(text: "Existing", duration: 1))
        defer { test.finish() }
        let original = Transcription(text: "Original", duration: 1)
        var warnings = [String]()
        #expect(throws: (any Error).self) {
            _ = try AudioTranscriptionManager.finishFile(original, policy: .keep, in: test.context,
                                                         refinementRequested: true) { warnings.append($0) }
        }
        #expect(warnings.isEmpty)
    }

    @Test func failedTranslationWithReadOnlyHistoryProtectsOriginal() async throws {
        let pending = Transcription(text: "", duration: 0)
        pending.dictationLanguageID = DictationLanguage.english.id
        let test = try Scenario(readOnlyEntry: pending)
        defer { test.finish() }
        let item = try #require(test.context.fetch(FetchDescriptor<Transcription>()).first)
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        test.service.selectOutput(.translation(to: swedish), for: .idle)
        test.service.outcome = .failure
        test.service.applyPerDictationEnhancementDefault()
        var original: String?
        var savedItem: Transcription?
        test.pipeline.deliver = { _, _ in
            Issue.record("Pasted after translation failed")
            return .commandPosted
        }
        test.pipeline.recoverTranslation = { recovery, _, row in
            original = recovery.original
            savedItem = row
        }
        await test.pipeline.run(transcription: item, audioURL: test.directory.appendingPathComponent("synthetic.wav"),
                                model: try #require(TranscriptionModelRegistry.appModels.first), session: test.session,
                                onStateChange: { _ in }, shouldCancel: { false }, onCancel: {}, onDismiss: {})
        #expect(item.modelContext != nil)
        #expect(test.context.hasChanges)
        #expect(savedItem == nil)
        let words = try #require(item.historyRawText)
        test.context.rollback()
        #expect(item.text.isEmpty)
        #expect(original == words)
    }

    @Test(arguments: [true, false])
    func translationRetryKeepsTheResultWhenHistoryIsReadOnly(readOnly: Bool) async throws {
        let original = Transcription(text: "Test words", duration: 1, transcriptionStatus: .completed)
        original.dictationLanguageID = DictationLanguage.english.id
        let test = try Scenario(readOnlyEntry: readOnly ? original : nil)
        defer { test.finish() }
        if !readOnly {
            test.context.insert(original)
            try test.context.save()
        }
        let item = try #require(test.context.fetch(FetchDescriptor<Transcription>()).first)
        let expected = item.historyVersion
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        let recovery = try #require(TranslationRecovery(requested: true, original: item.text, input: item.text,
                                                        action: .translation(to: swedish), sourceLanguage: .english,
                                                        languageCode: "en"))
        test.service.outcome = .success
        let result = await recovery.retryTranslation(using: test.service, item: item, expected: expected)
        if readOnly {
            #expect(result == .unsaved("Testord"))
            #expect(item.historyVersion == expected)
        } else {
            #expect(result == .saved(item.historyVersion))
        }
        let verification = ModelContext(test.container)
        let saved = try #require(verification.fetch(FetchDescriptor<Transcription>()).first)
        #expect(saved.historyRawText == "Test words")
        #expect(saved.historyEnhancedText == (readOnly ? nil : "Testord"))
    }

    @Test func translationRetryRespectsCancellationEditsAndDeletion() async throws {
        let test = try Scenario()
        defer { test.finish() }
        let item = Transcription(text: "Test words", duration: 1, transcriptionStatus: .completed)
        item.dictationLanguageID = DictationLanguage.english.id
        test.context.insert(item)
        try test.context.save()
        let expected = item.historyVersion
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        let recovery = try #require(TranslationRecovery(requested: true, original: item.text, input: item.text,
                                                        action: .translation(to: swedish), sourceLanguage: .english,
                                                        languageCode: "en"))
        func retry() async -> TranslationRecovery.RetryResult {
            await recovery.retryTranslation(using: test.service, item: item, expected: expected)
        }
        test.service.outcome = .failure
        #expect(await retry() == .failed)
        test.service.outcome = .success
        test.service.duringEnhancement = { throw CancellationError() }
        #expect(await retry() == .cancelled)
        #expect(item.historyVersion == expected)
        test.service.duringEnhancement = { item.enhancedText = "Newer edit" }
        #expect(await retry() == .cancelled)
        #expect(item.historyEnhancedText == "Newer edit")
        let context = test.context
        context.rollback()
        test.service.outcome = .failure
        test.service.duringEnhancement = { item.text = "Changed original" }
        #expect(await retry() == .cancelled)
        context.rollback()
        test.service.outcome = .success
        test.service.duringEnhancement = {
            context.delete(item)
            try context.save()
        }
        #expect(await retry() == .cancelled)
        #expect(try context.fetchCount(FetchDescriptor<Transcription>()) == 0)
    }

    @Test(arguments: [true, false])
    func onlySuccessfulTranslationsReachAutomaticPaste(keepHistory: Bool) async throws {
        let test = try Scenario()
        defer { test.finish() }
        let session = test.session
        let directory = test.directory
        let service = test.service
        let pipeline = test.pipeline
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        let model = try #require(TranscriptionModelRegistry.appModels.first)
        service.selectOutput(.translation(to: swedish), for: .idle)
        for outcome in [Writing.Outcome.unavailable, .failure, .success, .raw] {
            service.outcome = outcome
            service.applyPerDictationEnhancementDefault()
            if outcome == .raw { service.selectOutput(nil, for: .recording) }
            let item = Transcription(text: "", duration: 0)
            item.dictationLanguageID = session.current.id
            if keepHistory {
                test.context.insert(item)
                try test.context.save()
            }
            var pasted: [String] = []
            var recovery: TranslationRecovery?
            pipeline.deliver = { text, _ in
                pasted.append(text.trimmingCharacters(in: .whitespaces))
                return .commandPosted
            }
            pipeline.recoverTranslation = { sample, _, savedItem in
                recovery = sample
                if keepHistory { #expect(savedItem === item) }
                else { #expect(savedItem == nil) }
            }
            await pipeline.run(transcription: item, audioURL: directory.appendingPathComponent("synthetic.wav"),
                               model: model, session: session, onStateChange: { _ in }, shouldCancel: { false },
                               onCancel: {}, onDismiss: {})
            #expect(item.historyStatus == .completed)
            switch outcome {
            case .unavailable, .failure:
                #expect(pasted.isEmpty)
                #expect(recovery?.original == item.historyRawText)
                #expect(recovery?.action.targetLanguage == swedish.id)
                #expect(recovery?.sourceLanguage == .english)
            case .success:
                #expect(pasted == ["Testord"])
                #expect(recovery == nil)
            case .raw:
                #expect(pasted == [item.text])
                #expect(recovery == nil)
            }
        }
    }

    @Test(arguments: ["menu", "shortcut", "default", "failedEngine"])
    func unavailableTranslationDuringRecordingProtectsTheOriginal(_ path: String) async throws {
        let test = try Scenario()
        defer { test.finish() }
        let action = CustomPrompt.translation(to: try #require(DictationLanguage.named("pt-PT")))
        let service = test.service
        let saved = path == "default" ? action : nil
        service.selectOutput(saved, for: .idle)
        service.applyPerDictationEnhancementDefault()
        if path == "failedEngine" {
            service.outcome = .success
            service.writingModel.engineState = .error("unreadable")
        }
        switch path {
        case "default": break
        case "shortcut": service.chooseLivePrompt(action)
        default: service.selectOutput(action, for: .recording)
        }
        #expect(service.translationUnavailable)
        #expect(service.output(for: .idle) == saved)
        let selected = try #require(service.output(for: .recording))
        #expect(selected == action)
        #expect(EmberOutput(source: .english, prompt: selected, needsSetup: service.writingModel.needsSetup)
            .warning?.contains("Translation needs Gemma") == true)
        var pasted = [String]()
        var recoveries = [TranslationRecovery]()
        test.pipeline.deliver = { text, _ in pasted.append(text); return .commandPosted }
        test.pipeline.recoverTranslation = { recovery, _, _ in recoveries.append(recovery) }
        let model = try #require(TranscriptionModelRegistry.appModels.first)
        func stop() async {
            let item = Transcription(text: "", duration: 1)
            item.dictationLanguageID = test.session.current.id
            await test.pipeline.run(transcription: item, audioURL: test.directory.appendingPathComponent("sample.wav"),
                model: model, session: test.session, onStateChange: { _ in }, shouldCancel: { false },
                onCancel: {}, onDismiss: {})
        }
        await stop()
        #expect(pasted.isEmpty)
        #expect(recoveries.map(\.action) == [action])
        #expect(service.input == nil)
        service.selectOutput(nil, for: .recording)
        await stop()
        #expect(pasted.count == 1)
        #expect(recoveries.count == 1)
        #expect(service.output(for: .idle) == saved)
    }

    @Test(arguments: [false, true])
    func optionAfterTranslationUsesRefinementDelivery(gemmaReady: Bool) async throws {
        let test = try Scenario()
        defer { test.finish() }
        let model = try #require(TranscriptionModelRegistry.appModels.first)
        let translation = CustomPrompt.translation(to: try #require(DictationLanguage.named("pt-PT")))
        test.service.outcome = gemmaReady ? .success : .unavailable
        test.service.selectOutput(translation, for: .idle)
        test.service.selectOutput(nil, for: .idle)
        test.service.applyPerDictationEnhancementDefault()
        test.service.toggleRecordingRefinement()

        var pasted: [String] = []
        test.pipeline.deliver = { text, _ in
            pasted.append(text.trimmingCharacters(in: .whitespaces))
            return .commandPosted
        }
        test.pipeline.recoverTranslation = { _, _, _ in Issue.record("Option requested a translation") }
        test.pipeline.reportDelivery = { _ in }
        let item = Transcription(text: "", duration: 1)
        item.dictationLanguageID = test.session.current.id
        await test.pipeline.run(transcription: item, audioURL: test.directory.appendingPathComponent("synthetic.wav"),
                                model: model, session: test.session, onStateChange: { _ in },
                                shouldCancel: { false }, onCancel: {}, onDismiss: {})
        #expect(item.recordedOutput == PredefinedPrompts.defaultPromptId.uuidString)
        #expect(test.service.receivedPrompt?.id == (gemmaReady ? PredefinedPrompts.defaultPromptId : nil))
        #expect(pasted == [gemmaReady ? "Testord" : item.text])
        #expect(test.service.output(for: .idle) == nil)
    }

    @Test(arguments: ["Hello", "Hello Grace", "Say hello"])
    func oldTriggersCannotChangeRawOrStripWordsFromRefinement(_ words: String) async throws {
        let test = try Scenario(legacyTriggerWords: ["hello"])
        defer { test.finish() }
        let model = try #require(TranscriptionModelRegistry.appModels.first)
        test.session.transcription = words
        test.service.selectOutput(nil, for: .idle)
        test.pipeline.reportDelivery = { _ in Issue.record("Unexpected delivery warning") }
        for outcome in [Writing.Outcome.unavailable, .success] {
            test.service.outcome = outcome
            for refine in [false, true] where !refine || outcome == .success {
                test.service.applyPerDictationEnhancementDefault()
                if refine { test.service.selectOutput(PredefinedPrompts.refinePrompt(), for: .recording) }
                var pasted: [String] = []
                test.pipeline.deliver = { text, _ in
                    pasted.append(text.trimmingCharacters(in: .whitespaces))
                    return .commandPosted
                }
                let item = Transcription(text: "", duration: 1)
                item.dictationLanguageID = test.session.current.id
                await test.pipeline.run(transcription: item, audioURL: test.directory.appendingPathComponent("synthetic.wav"),
                                        model: model, session: test.session, onStateChange: { _ in },
                                        shouldCancel: { false }, onCancel: {}, onDismiss: {})
                #expect(item.text.lowercased() == words.lowercased())
                #expect(item.recordedOutput == (refine ? PredefinedPrompts.defaultPromptId.uuidString : "raw"))
                #expect(item.recordedTriggerData == nil)
                #expect(test.service.input?.lowercased() == (refine ? words.lowercased() : nil))
                #expect(pasted == [refine ? "Testord" : item.text])
                #expect(test.service.output(for: .idle) == nil)
            }
        }
    }

    @Test func translationKeepsAllWordsAndDeletedOrSilentItemsNeverPaste() async throws {
        let test = try Scenario(legacyTriggerWords: ["words", "hello"])
        defer { test.finish() }
        let session = test.session
        let directory = test.directory
        let service = test.service
        let pipeline = test.pipeline
        let context = test.context
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        let model = try #require(TranscriptionModelRegistry.appModels.first)
        service.selectOutput(.translation(to: swedish), for: .idle)
        var pasted: [String] = []
        var recovery: TranslationRecovery?
        var silence = 0
        var finishes: [DictationFinish] = []
        pipeline.deliver = { text, _ in
            pasted.append(text.trimmingCharacters(in: .whitespaces))
            return .commandPosted
        }
        pipeline.recoverTranslation = { sample, _, _ in recovery = sample }
        pipeline.reportSilence = { silence += 1 }

        func dictate(_ item: Transcription) async {
            finishes.removeAll()
            item.dictationLanguageID = session.current.id
            await pipeline.run(transcription: item, audioURL: directory.appendingPathComponent("synthetic.wav"),
                               model: model, session: session, onFinish: { finishes.append($0) },
                               onStateChange: { _ in }, shouldCancel: { false },
                               onCancel: {}, onDismiss: {})
        }
        for text in ["Test words", "Words test", "Hello"] {
            session.transcription = text
            for outcome in [Writing.Outcome.unavailable, .failure, .success] {
                service.outcome = outcome
                service.applyPerDictationEnhancementDefault()
                pasted = []
                recovery = nil
                let item = Transcription(text: "", duration: 0)
                await dictate(item)
                #expect(finishes == [.wordsReady])
                #expect(item.recordedOutput == swedish.translationPromptID.uuidString)
                if outcome == .success {
                    #expect(pasted == ["Testord"])
                    #expect(service.receivedPrompt?.targetLanguage == swedish.id)
                    #expect(service.input?.lowercased() == text.lowercased())
                } else {
                    #expect(pasted.isEmpty)
                    #expect(recovery?.input.lowercased() == text.lowercased())
                }
            }
        }
        for outcome in [Writing.Outcome.success, .failure] {
            pasted = []
            recovery = nil
            service.outcome = outcome
            let item = Transcription(text: "", duration: 0)
            context.insert(item)
            try context.save()
            service.duringEnhancement = {
                context.delete(item)
                try context.save()
            }
            await dictate(item)
            #expect(finishes.isEmpty)
            #expect(pasted.isEmpty)
            #expect(recovery == nil)
        }
        service.duringEnhancement = nil
        session.transcription = "   "
        service.selectOutput(nil, for: .recording)
        await dictate(Transcription(text: "", duration: 0))
        #expect(pasted.isEmpty)
        #expect(silence == 1)
        #expect(finishes == [.noWords])
    }

    @Test(arguments: [true, false], [true, false])
    func refinementProducesOneNoticeAfterDelivery(keepHistory: Bool, automatic: Bool) async throws {
        let test = try Scenario()
        defer { test.finish() }
        let model = try #require(TranscriptionModelRegistry.appModels.first)
        let reason = "Automatic paste is off."
        let pipeline = test.pipeline
        var notices: [TranscriptionPipeline.DeliveryNotice] = []
        var delivered = ""
        var dismissed = false
        pipeline.deliver = { text, _ in
            delivered = text
            return automatic ? .commandPosted : .manualCopy(reason)
        }
        pipeline.reportDelivery = {
            #expect(dismissed)
            notices.append($0)
        }
        for outcome in [Writing.Outcome.unavailable, .failure, .success, .raw] {
            notices.removeAll()
            delivered = ""
            dismissed = false
            test.service.outcome = outcome
            test.service.selectOutput(outcome == .raw ? nil : PredefinedPrompts.refinePrompt(), for: .recording)
            let item = Transcription(text: "", duration: 1)
            item.dictationLanguageID = test.session.current.id
            if keepHistory { test.context.insert(item) }
            var finishes: [DictationFinish] = []
            await pipeline.run(transcription: item, audioURL: test.directory.appendingPathComponent("synthetic.wav"),
                               model: model, session: test.session, onFinish: { finishes.append($0) },
                               onStateChange: { _ in }, shouldCancel: { false },
                               onCancel: {}, onDismiss: { dismissed = true })
            #expect(finishes == [.wordsReady])
            let text = outcome == .success ? "Testord" : item.text
            #expect(delivered.trimmingCharacters(in: .whitespaces) == text)
            let warning: String?
            switch outcome {
            case .unavailable: warning = "Kept your original wording. Download Gemma in Settings → Writing tools."
            case .failure: warning = "Refinement failed. Kept your original wording."
            case .success, .raw: warning = nil
            }
            if automatic {
                #expect(notices == (warning.map { [.warning($0)] } ?? []))
            } else {
                let title = warning.map { $0 + "\n" + reason } ?? reason
                let expected: TranscriptionPipeline.DeliveryNotice = keepHistory
                    ? .copy(text: delivered, title: title, rawFallback: warning != nil)
                    : .unsaved(text: text, title: title, rawFallback: warning != nil)
                #expect(notices == [expected])
            }
        }
    }

    @Test func rawFallbackAndPasteReasonFitNextToTheCopyButton() {
        let warning = TranscriptionPipeline.RefinementFailure.missingModel.message
        let reason = "Limited access prevents automatic paste."
        let notice = NSHostingView(rootView: AppNotificationView(
            title: warning + "\n" + reason, type: .warning, duration: 10,
            onClose: {}, onTap: nil, actionButton: ("Copy original", {})
        ))
        #expect(notice.fittingSize.height > 46)
        #expect(notice.fittingSize.width < 750)
    }

    @Test func failedSaveAndMissingGemmaOfferOneDurableCopyOfRawText() async throws {
        let pending = Transcription(text: "", duration: 1)
        pending.dictationLanguageID = DictationLanguage.english.id
        let test = try Scenario(readOnlyEntry: pending)
        defer { test.finish() }
        let item = try #require(test.context.fetch(FetchDescriptor<Transcription>()).first)
        test.service.selectOutput(PredefinedPrompts.refinePrompt(), for: .recording)
        test.pipeline.deliver = { _, _ in .manualCopy("Limited access prevents automatic paste.") }
        var notices: [TranscriptionPipeline.DeliveryNotice] = []
        test.pipeline.reportDelivery = { notices.append($0) }
        await test.pipeline.run(transcription: item, audioURL: test.directory.appendingPathComponent("synthetic.wav"),
                                model: try #require(TranscriptionModelRegistry.appModels.first), session: test.session,
                                onStateChange: { _ in }, shouldCancel: { false }, onCancel: {}, onDismiss: {})
        #expect(notices.count == 1)
        guard case let .unsaved(text, title, true) = notices.first else {
            Issue.record("Missing durable recovery for raw text")
            return
        }
        #expect(text == item.text)
        #expect(title.contains("Gemma") && title.contains("Limited access"))
    }

    @Test func privatePasteFailureProtectsTheActualResultAndRecognitionFailureIsVisible() async throws {
        let test = try Scenario()
        defer { test.finish() }
        let session = test.session
        let directory = test.directory
        let service = test.service
        let pipeline = test.pipeline
        let context = test.context
        let model = try #require(TranscriptionModelRegistry.appModels.first { $0.provider == .fluidAudio })
        var attempts = 0
        var savedCopies = 0
        var recovered: [String] = []
        var failures: [String] = []
        var finishes: [DictationFinish] = []
        var dismissed = false
        pipeline.deliver = { _, _ in
            attempts += 1
            return .commandNotPosted
        }
        pipeline.reportDelivery = { notice in
            #expect(dismissed)
            switch notice {
            case .unsaved(let text, _, false): recovered.append(text)
            case .copy(_, _, false): savedCopies += 1
            default: Issue.record("Unexpected refinement warning")
            }
        }
        pipeline.reportRecognitionFailure = { item, message in
            #expect(dismissed)
            #expect(!item.hasRecoverableRecording)
            failures.append(message)
        }
        func run(saved: Bool = false) async -> Transcription {
            dismissed = false
            let item = Transcription(text: "", duration: 0)
            item.dictationLanguageID = session.current.id
            if saved { context.insert(item) }
            await pipeline.run(transcription: item, audioURL: directory.appendingPathComponent("synthetic.wav"),
                               model: model, session: session, onFinish: { finishes.append($0) },
                               onStateChange: { _ in }, shouldCancel: { false },
                               onCancel: {}, onDismiss: { dismissed = true })
            return item
        }
        service.outcome = .success
        service.selectOutput(nil, for: .recording)
        let raw = await run()
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        service.selectOutput(.translation(to: swedish), for: .recording)
        _ = await run()
        service.selectOutput(PredefinedPrompts.refinePrompt(), for: .recording)
        _ = await run()
        #expect(try context.fetchCount(FetchDescriptor<Transcription>()) == 0)
        _ = await run(saved: true)
        #expect(finishes == Array(repeating: .wordsReady, count: 4))
        finishes.removeAll()
        session.failsRecognition = true
        let failed = await run()
        #expect(finishes.isEmpty)
        #expect(failed.historyStatus == .failed)
        #expect(failures.count == 1)
        #expect(attempts == 4)
        #expect(savedCopies == 1)
        #expect(recovered == [raw.text, "Testord", "Testord"])
    }

    @Test func cancelBeforePasteDoesNotPostKeysOrOfferToRecoverDiscardedText() async throws {
        let test = try Scenario()
        defer { test.finish() }
        let model = try #require(TranscriptionModelRegistry.appModels.first)
        let item = Transcription(text: "", duration: 1)
        item.dictationLanguageID = test.session.current.id
        test.service.selectOutput(nil, for: .recording)
        var cancelled = false
        var finished = false
        test.pipeline.deliver = { _, shouldCancel in
            await CursorPaster.postPaste(whileCurrent: { !shouldCancel() }, commandDown: { cancelled = true },
                                         pasteDown: { Issue.record("Paste after cancellation") },
                                         pasteUp: {}, commandUp: {})
        }
        test.pipeline.reportDelivery = { _ in Issue.record("Recovery after cancellation") }
        await test.pipeline.run(transcription: item, audioURL: test.directory.appendingPathComponent("synthetic.wav"),
                                model: model, session: test.session, onFinish: { _ in Issue.record("Extra cue after cancellation") },
                                onStateChange: { _ in }, shouldCancel: { cancelled },
                                onCancel: { finished = true }, onDismiss: {})
        #expect(finished)
        #expect(item.historyStatus == .canceled)
    }

    @Test func unsavedTextSurvivesAnUnsuccessfulCopyAndDiscardNeverCopies() {
        var decisions = [Bool]()
        var copies = [String]()
        UnsavedDictation.decide("private", chooseCopy: { retry in
            decisions.append(retry)
            return true
        }, copy: { text in
            copies.append(text)
            return copies.count > 1
        })
        #expect(decisions == [false, true])
        #expect(copies == ["private", "private"])
        UnsavedDictation.decide("discard", chooseCopy: { _ in false }, copy: { _ in
            Issue.record("Discard attempted to copy")
            return true
        })
    }

    @Test func clipboardChangeDuringCommandDownReleasesCommandWithoutPasting() async {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.setString("before", forType: .string)
        let chain = CursorPaster.Restoration()
        #expect(chain.prepare("dictation", on: board, id: "first"))
        let count = board.changeCount
        var events = [String]()
        let result = await CursorPaster.postPaste(whileCurrent: { board.changeCount == count }, commandDown: {
            events.append("down")
            board.clearContents()
            board.setString("other copy", forType: .string)
        }, pasteDown: { events.append("V") }, pasteUp: { events.append("release V") },
           commandUp: { events.append("up") })
        #expect(result == .commandNotPosted)
        #expect(events == ["down", "up"])
        chain.restore(on: board, id: "first")
        #expect(!chain.hasPendingSnapshot)
        #expect(board.string(forType: .string) == "other copy")
        #expect(chain.prepare("newer", on: board, id: "second"))
        chain.restore(on: board, id: "first")
        #expect(chain.hasPendingSnapshot)
        chain.restore(on: board, id: "second")
        #expect(board.string(forType: .string) == "other copy")
    }

    @Test func retryKeepsTheOriginalActionAndAllWordsFromEarlierBetaRecordings() async throws {
        let test = try Scenario()
        defer { test.finish() }
        let session = test.session
        let service = test.service
        let words = "Hello, please send this tomorrow."
        let original = Transcription(text: words, duration: 1)
        original.dictationLanguageID = session.current.id
        let oldMarker = Data(#"{"word":"Hello","position":"start"}"#.utf8)
        let oldOutput = "voice." + PredefinedPrompts.defaultPromptId.uuidString
        original.recordedOutput = oldOutput
        original.recordedTriggerData = oldMarker
        let request = AudioTranscriptionService.RetryRequest(
            original: original, current: session.current, choices: service.historyPrompts(for: .english), fallback: nil
        )
        #expect(request.action?.id == PredefinedPrompts.defaultPromptId)
        #expect(!request.needsConfirmation)
        let retry = Transcription(text: words, duration: 1)
        service.outcome = .success
        let saved = try await request.applyOutput(to: retry, text: words, languageCode: "en",
                                                  choice: .requested, using: service, onFailure: { _ in .cancel })
        #expect(saved)
        #expect(service.input == words)
        #expect(retry.recordedOutput == PredefinedPrompts.defaultPromptId.uuidString)
        #expect(retry.recordedTriggerData == nil)
        #expect(original.recordedTriggerData == oldMarker)
        #expect(original.recordedOutput == oldOutput)
    }

    @Test func retryAsRawRequiresConsentWhenWritingIsUnavailableOrFails() async throws {
        let test = try Scenario()
        defer { test.finish() }
        let service = test.service
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        for action in [PredefinedPrompts.refinePrompt(), CustomPrompt.translation(to: swedish)] {
            let original = Transcription(text: "", duration: 2, transcriptionStatus: .failed)
            original.recordDictation(source: .english, action: action)
            let request = AudioTranscriptionService.RetryRequest(
                original: original, current: swedish, choices: [action], fallback: nil
            )
            #expect(request.initialChoice(writingReady: true, ask: { _ in .cancel }) == .requested)
            #expect(request.initialChoice(writingReady: false, ask: { _ in .cancel }) == .cancel)
            let raw = request.initialChoice(writingReady: false) { reason in
                #expect(reason == .unavailable)
                return .raw
            }
            let item = Transcription(text: "Original", duration: 2)
            let accepted = try await request.applyOutput(to: item, text: item.text, languageCode: "en",
                                                        choice: raw, using: nil, onFailure: { _ in .cancel })
            #expect(accepted && item.recordedOutput == "raw")
            #expect(item.historyLanguage == .english)
            service.outcome = .failure
            for choice in [AudioTranscriptionService.RetryRequest.Choice.cancel, .raw] {
                let result = try await request.applyOutput(to: item, text: item.text, languageCode: "en",
                                                          choice: .requested, using: service, onFailure: { _ in choice })
                #expect(result == (choice == .raw))
                #expect(item.enhancedText == nil)
                #expect(item.text == "Original")
                #expect(original.recordedOutput == action.id.uuidString)
            }
        }
    }

    @Test func retryUsesOriginalActionAndLocaleEvenAfterChangingHome() async throws {
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        let action = CustomPrompt.translation(to: .english)
        let original = Transcription(text: "Test", duration: 2)
        let all = PredefinedPrompts.createDefaultPrompts() + [action]
        func request(_ prompts: [CustomPrompt]) -> AudioTranscriptionService.RetryRequest {
            .init(original: original, current: .english, choices: prompts, fallback: all.first)
        }
        #expect(request(all).needsConfirmation)
        original.recordDictation(source: swedish, action: action)
        original.markAsCanceledTranscription()
        #expect(request(all).source == swedish)
        #expect(request(all).action == action)
        #expect(!request(all).needsConfirmation)
        #expect(request([]).needsConfirmation)
        original.recordOutput(nil)
        #expect(request(all).action == nil)
        #expect(!request(all).needsConfirmation)
        let current = SpeechRequest.selectedLanguage
        await SpeechRequest.$languageCode.withValue(swedish.baseCode) {
            await Task.yield()
            #expect(SpeechRequest.selectedLanguage == "sv")
        }
        #expect(SpeechRequest.selectedLanguage == current)
    }

    private final class InterruptedStream: StreamingTranscriptionProvider {
        let (transcriptionEvents, continuation) = AsyncStream.makeStream(of: StreamingTranscriptionEvent.self)
        var onSend: (@MainActor () -> Void)?
        var onCommit: (@MainActor () -> Void)?

        func connect(model: any TranscriptionModel, language: String?) async throws {}
        func sendAudioChunk(_ data: Data) async throws { await onSend?() }
        func commit() async throws {
            continuation.yield(.confirmed(text: "First part"))
            guard let onCommit else { throw StreamingTranscriptionError.timeout }
            await onCommit()
            continuation.yield(.committed(text: "Late result"))
        }
        func disconnect() async { continuation.finish() }
    }

    private final class Stream: StreamingTranscriptionService {
        let providerStub = InterruptedStream()

        override func createProvider(for model: any TranscriptionModel) -> StreamingTranscriptionProvider {
            providerStub
        }
    }

    private actor Fallback: TranscriptionService {
        private(set) var calls = 0

        func transcribe(audioURL: URL, model: any TranscriptionModel) async throws -> String {
            calls += 1
            return "First part and final sentence"
        }
    }

    private func connectedSession(_ stream: Stream, fallback: Fallback) async throws -> StreamingTranscriptionSession {
        let session = StreamingTranscriptionSession(streamingService: stream, fallbackService: fallback)
        let model = try #require(TranscriptionModelRegistry.appModels.first { $0.provider == .fluidAudio })
        _ = try await session.prepare(model: model)
        for _ in 0..<100 {
            if stream.isActive { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(stream.isActive)
        return session
    }

    @Test func failedFinalDecodeRetriesTheEntireRecording() async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Transcription.self, configurations: config)
        let stream = Stream(modelContext: container.mainContext)
        let fallback = Fallback()
        let session = try await connectedSession(stream, fallback: fallback)
        let result = try await session.transcribe(audioURL: URL(fileURLWithPath: "/synthetic.wav"))
        #expect(result.text == "First part and final sentence")
        #expect(await fallback.calls == 1)
    }

    @Test(arguments: [true, false])
    func cancelledStreamNeverRetriesTheRecording(duringDrain: Bool) async throws {
        let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Transcription.self, configurations: config)
        let stream = Stream(modelContext: container.mainContext)
        let fallback = Fallback()
        let session = try await connectedSession(stream, fallback: fallback)
        // #110. Cancel the session from inside the provider while the caller
        // is suspended, without cancelling the transcription task itself.
        if duringDrain {
            stream.providerStub.onSend = { [weak session] in session?.cancel() }
        }
        stream.providerStub.onCommit = { [weak session] in
            if duringDrain { Issue.record("Committed audio after cancellation") }
            session?.cancel()
        }
        stream.sendAudioChunk(Data([0, 0]))
        await #expect(throws: CancellationError.self) {
            try await session.transcribe(audioURL: URL(fileURLWithPath: "/synthetic.wav"))
        }
        #expect(await fallback.calls == 0)
        #expect(!stream.isActive)
    }
}
#endif
