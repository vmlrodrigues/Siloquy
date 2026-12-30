import Foundation
import SwiftData
import Speech
import Testing
@testable import Siloquy

struct DictationTests {
    @MainActor @Test func appleSpeechFailuresGiveSpecificRecoveryAdvice() {
        #expect(SpeechTranscriptionService.preparationError(SFSpeechError(.tooManyAssetLocalesAllocated),
            fallback: .languageDownload) == .languageCapacity)
        #expect(SpeechTranscriptionService.preparationError(SFSpeechError(.noModel),
            fallback: .transcription) == .language)
        #expect(SpeechTranscriptionService.preparationError(URLError(.notConnectedToInternet),
            fallback: .language) == .languageDownload)
        #expect(SpeechTranscriptionService.preparationError(SFSpeechError(.cannotAllocateUnsupportedLocale),
            fallback: .language) == .unsupported)
    }

    @Test func commonNamesAndRecordingLabels() throws {
        let chinese = LanguageChoice(.nano(.chinese))
        #expect(chinese.matches(" Mandarin ") && chinese.matches("普通话"))
        #expect(!chinese.matches("Cantonese"))
        let bengali = try #require(SpeechLanguage(rawValue: "bn-IN"))
        #expect(LanguageChoice(.apple(bengali)).matches("Bengali"))
        let hindi = DictationLanguage.apple(try #require(SpeechLanguage(rawValue: "hi-IN")))
        #expect(hindi.recordingBadge == "HI")
        #expect(hindi.practiceInstruction.contains("Hindi"))
        #expect(hindi.homeCaption.contains("Action Button"))
        #expect(DictationLanguage.nano(.portuguese).recordingBadge == "PT")
        #expect(DictationLanguage.nano(.automatic).recordingBadge == "Auto")
        #expect(DictationLanguage.nano(.automatic).practiceInstruction.contains("14 supported languages"))
        let attributes = DictationActivityAttributes(sessionID: UUID(), languageBadge: hindi.recordingBadge)
        let data = try JSONEncoder().encode(attributes)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["sessionID", "languageBadge"])
        #expect(json["languageBadge"] as? String == "HI")
    }

    @Test func protectActiveLanguageAndRecoveryWhenAppleSlotsFill() throws {
        let slots = ["hi-IN", "fr-FR", "de-DE", "ta-IN"].map { Locale(identifier: $0) }
        let target = Locale(identifier: "es-ES")
        let active: Set<String> = ["hi-IN", "ta-IN"]
        let full = SpeechReservations(reserved: slots, capacity: 4)
        let candidates = try full.releaseCandidates(for: target, protecting: active, recent: ["fr-FR"])
        #expect(candidates.map { $0.identifier(.bcp47) } == ["de-DE", "fr-FR"])
        #expect(try full.releaseCandidates(for: slots[0], protecting: active, recent: []).isEmpty)
        let free = SpeechReservations(reserved: slots, capacity: 5)
        #expect(try free.releaseCandidates(for: target, protecting: active, recent: []).isEmpty)
        let allProtected = SpeechReservations(reserved: [slots[0], slots[3]], capacity: 2)
        #expect(throws: DictationError.languageCapacity) {
            try allProtected.releaseCandidates(for: target, protecting: active, recent: [])
        }
        #expect(throws: DictationError.languageCapacity) {
            try SpeechReservations(reserved: [], capacity: 0).releaseCandidates(for: target, protecting: [], recent: [])
        }
    }

    @Test func appleRegionsFollowDeviceSupportAndCanBeSearchedByNativeName() throws {
        let choices = LanguageChoice.apple(
            supported: ["fr-FR", "fr-CA", "de-DE", "fr-CA", "zh-Hant-TW"].map { Locale(identifier: $0) },
            installed: ["fr_CA", "en_US"].map { Locale(identifier: $0) })
        #expect(Set(choices.map(\.id)) == ["fr-FR", "fr-CA", "de-DE", "zh-Hant-TW"])
        #expect(choices.filter { !$0.needsDownload }.map(\.id) == ["fr-CA"])
        #expect(choices.filter { $0.names.matches("  francais ") }.count == 2)
        #expect(choices.filter { $0.names.matches("germany") }.map(\.id) == ["de-DE"])
        #expect(choices.filter { $0.names.matches("deutsch") }.map(\.id) == ["de-DE"])
        #expect(LanguageChoice(.nano(.japanese)).names.matches("日本語"))
        #expect(LanguageChoice(.nano(.portuguese)).names.matches("PORTUGUES"))
        #expect(LanguageChoice.apple(supported: [], installed: [.current]).isEmpty)
    }

    @Test func savedRegionsAndOlderSessionCodesRemainCompatible() throws {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        for code in ["en-AU", "en-GB", "en-US", "pt-BR", "pt-PT", "fr-CA", "zh-Hant-TW", "sv-SE"] {
            let encoded = try encoder.encode(code)
            let language = try decoder.decode(SpeechLanguage.self, from: encoded)
            #expect(language.rawValue == code)
            #expect(try encoder.encode(language) == encoded)
        }
        #expect(SpeechLanguage(rawValue: "fr-CA")?.nanoHint == .french)
        #expect(SpeechLanguage(rawValue: "sv-SE")?.nanoHint == .automatic)
        #expect(SpeechLanguage.brazilian.nanoHint == .portuguese)
        #expect(SpeechLanguage.australian.nanoHint == .english)
        #expect(SpeechLanguage(rawValue: "not,a,locale") == nil)
        #expect(SpeechLanguage(rawValue: "=private") == nil)
    }

    @Test func catalogFollowsEngineAvailabilityAndKeepsRegionalSearch() throws {
        let apple = LanguageChoice.apple(
            supported: ["pt-PT", "pt-BR", "zh-CN", "zh-Hant-TW", "yue-CN", "hi-IN", "ta-IN", "en-AU"].map {
                Locale(identifier: $0)
            }, installed: [Locale(identifier: "hi-IN")])
        let choices = LanguageChoice.catalog(apple: apple)
        #expect(Set(choices.map(\.id)).count == choices.count)
        #expect(choices.first { $0.id == "hi-IN" }?.needsDownload == false)
        #expect(choices.first { $0.id == "ta-IN" }?.needsDownload == true)
        #expect(choices.contains { $0.id == "yue-CN" })
        #expect(choices.count == 17)
        #expect(choices.filter { $0.matches("Brazil") }.map(\.id) == ["pt"])
        #expect(choices.filter { $0.matches("Australia") }.map(\.id) == ["en"])
        #expect(choices.filter { $0.matches("Taiwan") }.map(\.id) == ["zh"])
        #expect(!choices.contains { $0.language.engine == .nano && $0.needsDownload })
        #expect(LanguageChoice.catalog(apple: []).count == 14)
    }

    @Test func recentLanguagesAreBoundedAndSkipAutoAndUnknownChoices() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["invalid", "pt", "pt", "auto", "nl", "ja", "en"], forKey: NanoLanguage.recentKey)
        let auto = DictationLanguage.nano(.automatic)
        let recent = auto.recents(in: defaults)
        #expect(recent == ["pt", "nl", "ja"])
        let hindi = DictationLanguage.apple(try #require(SpeechLanguage(rawValue: "hi-IN")))
        let updated = hindi.updatingRecents(recent)
        #expect(updated == ["hi-IN", "pt", "nl"])
        defaults.set(updated, forKey: DictationLanguage.recentKey)
        #expect(DictationLanguage.nano(.dutch).recents(in: defaults) == ["nl", "hi-IN", "pt"])
        #expect(auto.recents(in: defaults) == updated)
    }

    @Test func noOverlappingSessions() throws {
        var session = DictationSession()
        try session.begin(.shortcut, mode: .refined)
        let id = session.id
        #expect(throws: DictationError.busy) { try session.begin(.app, mode: .original) }
        #expect(session.mode == .refined)
        #expect(session.id == id)
        #expect(throws: DictationError.busy) { try session.stop(id: id) }
        session.started()
        try session.stop(id: id)
        #expect(throws: DictationError.busy) { try session.stop(id: id) }
        #expect(throws: DictationError.busy) { try session.begin(.shortcut, mode: .original) }
        session.refining()
        #expect(session.phase == .refining)
        #expect(!session.canToggle)
        session.finish()
        #expect(throws: DictationError.busy) { try session.begin(.practice, mode: .original) }
        session.reset()
        #expect(session.idle)
    }

    @Test func staleLiveActivityCannotStopNewRecording() throws {
        var session = DictationSession()
        try session.begin(.shortcut, mode: .original)
        let old = session.id
        session.reset()
        try session.begin(.shortcut, mode: .original)
        session.started()
        #expect(throws: DictationError.busy) { try session.stop(id: old) }
        #expect(session.recording)
    }

    @Test func practiceCannotRefine() throws {
        var session = DictationSession()
        try session.begin(.practice, mode: .refined)
        #expect(session.mode == .original)
        session.started()
        try session.stop(id: session.id)
        session.refining()
        #expect(session.phase == .transcribing)
    }

    @Test func emptySpeechIsNotAClipboardValue() {
        #expect(throws: DictationError.noSpeech) { try DictationResult(" \n ") }
    }

    @Test func refinementFallback() throws {
        let refused = try DictationResult(" Hello ", refined: " ")
        #expect(refused.text == "Hello")
        #expect(refused.refined == nil)
        let unchanged = try DictationResult("Hello", refined: "Hello")
        #expect(unchanged.refined != nil)
        #expect(!unchanged.changed)
        let corrected = try DictationResult("We, we should test.", refined: "We should test.")
        #expect(corrected.text == "We should test.")
        #expect(corrected.original == "We, we should test.")
    }

    @Test func onlyShorterRetentionIsDestructive() {
        #expect(HistoryRetention.day.shortens(.month))
        #expect(HistoryRetention.threeMonths.shortens(.forever))
        #expect(!HistoryRetention.forever.shortens(.year))
        #expect(!HistoryRetention.month.shortens(.week))
        #expect(!HistoryRetention.month.shortens(.month))
    }

    @MainActor @Test func respectsHistoryAndOriginal() throws {
        let store = try ModelContainer(for: DictationEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = store.mainContext
        let recent = DictationEntry(rawText: "one one", enhancedText: "one", usedEnhancement: true)
        context.insert(recent)
        let past = DictationEntry(rawText: "test", enhancedText: "", usedEnhancement: false)
        past.createdAt = Date(timeIntervalSince1970: 0)
        context.insert(past)
        try context.save()
        HistoryMaintenance.prune(context, retention: .forever)
        #expect(try context.fetchCount(FetchDescriptor<DictationEntry>()) == 2)
        HistoryMaintenance.prune(context, retention: .week)
        let rows = try context.fetch(FetchDescriptor<DictationEntry>())
        #expect(rows.count == 1)
        #expect(rows.first?.rawText == "one one")
        #expect(rows.first?.displayText == "one")
    }

    @MainActor @Test func cleanOnlyOwnedTemporaryAudio() throws {
        let files = FileManager.default
        let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: dir) }
        let owned = dir.appendingPathComponent("siloquy-\(UUID()).m4a")
        let other = dir.appendingPathComponent("example.m4a")
        try Data().write(to: owned)
        try Data().write(to: other)
        BackgroundAudioRecorder.cleanOrphans(in: dir)
        #expect(!files.fileExists(atPath: owned.path))
        #expect(files.fileExists(atPath: other.path))
    }

    @MainActor @Test func missingRecordingIndicatorDoesNotStartMicrophone() async {
        let recorder = BackgroundAudioRecorder()
        await #expect(throws: DictationError.interrupted) { try await recorder.start { false } }
        #expect(!recorder.isRecording)
        #expect(recorder.fileURL == nil)
    }

    @MainActor @Test func signedShortcutAndHostIntentAreBundled() throws {
        let url = try #require(ActionButtonGuide.shortcut)
        let header = try Data(contentsOf: url).prefix(4)
        #expect(header == Data("AEA1".utf8))
        let metadata = try #require(Bundle.main.url(forResource: "extract", withExtension: "actionsdata", subdirectory: "Metadata.appintents"))
        let data = try Data(contentsOf: metadata)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let actions = try #require(json["actions"] as? [String: [String: Any]])
        #expect(actions["ToggleBackgroundDictationIntent"]?["openAppWhenRun"] as? Bool == false)
        #expect(actions["StopDictationIntent"]?["isDiscoverable"] as? Bool == false)
        #expect(actions["ConfirmDictationCopyIntent"]?["openAppWhenRun"] as? Bool == false)
        #expect(actions["StartDictationIntent"] != nil)
    }

    @Test func liveActivityContainsNoContent() throws {
        let state = DictationActivityAttributes.ContentState(stage: .recording, startedAt: .now)
        let data = try JSONEncoder().encode(state)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(json.keys) == ["stage", "startedAt"])
    }

    @Test func onlyListeningHasALiveTimerAndStopControl() {
        let now = Date.now
        for stage in DictationActivityAttributes.ContentState.Stage.allCases {
            let state = DictationActivityAttributes.ContentState(stage: stage, startedAt: now)
            #expect(state.recordingStart == (stage == .recording ? now : nil))
        }
    }
}

#if DEBUG && targetEnvironment(simulator)
@MainActor
struct ShortcutTests {
    @Test func appleLanguagePreparationMustSucceedBeforeSwitching() async throws {
        let model = DictationViewModel(testShortcut: { "Example" }, save: { _ in true })
        let original = model.selectedLanguage
        let replacement = try #require(SpeechLanguage(rawValue: original.id == "hi-IN" ? "ta-IN" : "hi-IN"))
        model.simulateLanguagePreparation = { throw DictationError.language }
        await #expect(throws: DictationError.language) { try await model.selectAppleLanguage(replacement, install: true) }
        #expect(model.selectedLanguage == original)
        model.simulateLanguagePreparation = { [weak model] in
            _ = try await model?.shortcut()
        }
        try await model.selectAppleLanguage(replacement, install: true)
        #expect(model.selectedLanguage == original && model.session.recording)
        await model.cancel()
        #expect(model.selectedLanguage == .apple(replacement) && model.switchingTo == nil)
        model.simulateLanguagePreparation = {}
        let cancelled = Task { try await model.selectAppleLanguage(replacement, install: true) }
        cancelled.cancel()
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(model.selectedLanguage == .apple(replacement))
        try await model.selectAppleLanguage(replacement, install: false)
        #expect(model.selectedLanguage == .apple(replacement) && model.languageReady)
    }

    @Test func shortRecordingDuringDownloadPreservesOldTakeAndSwitchesNext() async throws {
        let model = DictationViewModel(testShortcut: { "Test" }, save: { _ in true })
        let old = model.selectedLanguage
        let next = try #require(SpeechLanguage(rawValue: old.id == "hi-IN" ? "ta-IN" : "hi-IN"))
        model.simulateLanguagePreparation = { [weak model] in
            _ = try await model?.shortcut()
            _ = try await model?.shortcut()
        }
        try await model.selectAppleLanguage(next, install: true)
        #expect(model.diagnostics.runs.first?.languageCode == old.id)
        #expect(model.selectedLanguage == .apple(next))
        _ = try await model.shortcut()
        _ = try await model.shortcut()
        #expect(model.diagnostics.runs.first?.languageCode == next.rawValue)
    }

    @Test func lastSelectionWinsEvenIfFirstReturnsLate() async throws {
        let model = DictationViewModel(testShortcut: { "Test" }, save: { _ in true })
        let first = try #require(SpeechLanguage(rawValue: "hi-IN"))
        let second = try #require(SpeechLanguage(rawValue: "ta-IN"))
        model.simulateLanguagePreparation = { [weak model] in
            model?.simulateLanguagePreparation = {}
            try await model?.selectAppleLanguage(second, install: true)
        }
        await #expect(throws: CancellationError.self) { try await model.selectAppleLanguage(first, install: true) }
        #expect(model.selectedLanguage == .apple(second))
        model.simulateLanguagePreparation = { [weak model] in model?.cancelLanguageSwitch() }
        await #expect(throws: CancellationError.self) { try await model.selectAppleLanguage(first, install: true) }
        #expect(model.selectedLanguage == .apple(second) && model.switchFailure == nil)
        model.simulateLanguagePreparation = { throw DictationError.languageCapacity }
        await #expect(throws: DictationError.languageCapacity) { try await model.selectAppleLanguage(first, install: true) }
        #expect(model.switchFailure?.contains("slots") == true)
        #expect(model.selectedLanguage == .apple(second) && model.switchingTo == nil)
    }

    @Test func recoveryCanBeRetriedAfterRelaunchWithoutBlockingNewDictations() async throws {
        let journal = ShortcutCheckpoint.Store(url: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let item = ShortcutCheckpoint(id: UUID(), date: .now, language: .portuguese, state: .recording, engine: .apple)
        defer { journal.clear(); journal.retry.clear(); try? FileManager.default.removeItem(at: item.audioURL) }
        try journal.put(item)
        try Data([1]).write(to: item.audioURL)
        let initial = DictationViewModel(testShortcut: { throw DictationError.language }, save: { _ in false }, checkpoint: journal)
        await #expect(throws: DictationError.recoveryPending) { _ = try await initial.shortcut() }
        #expect(journal.read() == nil && journal.retry.read()?.id == item.id)
        #expect(FileManager.default.fileExists(atPath: item.audioURL.path))
        var saves = 0
        let restored = DictationViewModel(testShortcut: { "Recovered" }, save: { _ in saves += 1; return true }, checkpoint: journal)
        let selected = restored.selectedLanguage
        #expect(restored.pendingRecovery?.id == item.id)
        _ = try await restored.shortcut()
        #expect(restored.session.recording)
        await restored.cancel()
        #expect(journal.retry.read()?.id == item.id)
        restored.simulateLanguagePreparation = { throw DictationError.languageDownload }
        await restored.retryRecovery()
        #expect(restored.recoveryFailure != nil && saves == 0)
        restored.simulateLanguagePreparation = {}
        await restored.retryRecovery()
        await restored.retryRecovery()
        #expect(saves == 1 && restored.selectedLanguage == selected && !restored.copyPending)
        #expect(restored.diagnostics.runs.first?.languageCode == "pt-PT")
        #expect(restored.pendingRecovery == nil && journal.retry.read() == nil)
        #expect(!FileManager.default.fileExists(atPath: item.audioURL.path))
    }

    @Test func losingAppleFilesAtStopOffersRecoveryOnce() async throws {
        let journal = ShortcutCheckpoint.Store(url: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        defer { journal.clear(); journal.retry.clear() }
        var available = false
        let model = DictationViewModel(testShortcut: {
            guard available else { throw DictationError.language }
            return "Recovered"
        }, save: { _ in true }, checkpoint: journal)
        model.simulateLanguagePreparation = {}
        let hindi = try #require(SpeechLanguage(rawValue: "hi-IN"))
        try await model.selectAppleLanguage(hindi, install: false)
        _ = try await model.shortcut()
        let prior = try #require(journal.read())
        defer { try? FileManager.default.removeItem(at: prior.audioURL) }
        try Data([1]).write(to: prior.audioURL)
        await model.cancel(interruption: true)
        #expect(model.pendingRecovery?.language == hindi && !model.languageReady)
        #expect(journal.read() == nil && journal.retry.read()?.id == prior.id)
        #expect(FileManager.default.fileExists(atPath: prior.audioURL.path))
        let deadline = model.pendingRecovery?.expires
        await model.retryRecovery()
        #expect(model.pendingRecovery?.expires == deadline && !model.languageReady)
        available = true
        await model.retryRecovery()
        #expect(model.pendingRecovery == nil && model.languageReady)
        #expect(model.selectedLanguage == .apple(hindi) && model.issue == .interruptedSaved)
        #expect(!FileManager.default.fileExists(atPath: prior.audioURL.path))
    }

    @Test func discardOrExpireRecoveryRemovesOnlyItsOwnAudio() async throws {
        for mode in 0...2 {
            let journal = ShortcutCheckpoint.Store(url: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString))
            let item = ShortcutCheckpoint(id: UUID(), date: .now, language: .portuguese, state: .awaitingSpeech, engine: .apple)
            defer { journal.retry.clear(); try? FileManager.default.removeItem(at: item.audioURL) }
            try journal.retry.put(item)
            try Data([1]).write(to: item.audioURL)
            let model = DictationViewModel(testShortcut: { "Unexpected" }, save: { _ in false }, checkpoint: journal)
            model.expireRecovery(now: item.expires.addingTimeInterval(-1))
            #expect(model.pendingRecovery != nil)
            if mode == 0 { model.discardRecovery() }
            if mode == 1 { model.expireRecovery(now: item.expires) }
            if mode == 2 { #expect(journal.retry.read(now: item.expires) == nil) }
            #expect(!FileManager.default.fileExists(atPath: item.audioURL.path))
            #expect(journal.retry.read() == nil)
        }
    }

    @Test func activityStopThenActionButtonCopyRemainIndependent() async throws {
        var saves = 0
        var cues = 0
        let model = DictationViewModel(testShortcut: { "Same text" }, save: { _ in saves += 1; return true },
                                       playCopyCue: { _ in cues += 1 })
        _ = try await model.shortcut()
        let button = StopDictationIntent(id: model.session.id)
        let id = try #require(UUID(uuidString: button.sessionID))
        try await model.finishFromActivity(id)
        model.confirmCopy(of: "Same text")
        #expect(saves == 1 && cues == 0 && !model.copyPending && !model.resultCopied)
        #expect(model.diagnostics.runs.first?.outcome == .saved)
        _ = try await model.shortcut()
        try await model.finishFromActivity(id)
        #expect(model.session.recording)
        let returned = try await model.shortcut()
        #expect(returned == "Same text" && model.copyPending && cues == 0)
        model.confirmCopy(of: "Same text")
        #expect(saves == 2 && cues == 1 && model.resultCopied)
    }

    @Test func pasteSignalRequiresOneMatchingConfirmationPerCopy() async throws {
        var vibrations = 0
        var canSave = true
        let model = DictationViewModel(testShortcut: { "Same phrase" }, save: { _ in canSave },
                                       playCopyCue: { _ in vibrations += 1 })
        for expected in 1...2 {
            _ = try await model.shortcut()
            _ = try await model.shortcut()
            #expect(!model.resultCopied)
            model.confirmCopy(of: "Stale phrase")
            #expect(vibrations == expected - 1)
            model.confirmCopy(of: "Same phrase")
            model.confirmCopy(of: "Same phrase")
            #expect(vibrations == expected)
            #expect(model.resultCopied)
            #expect(model.diagnostics.runs.first?.outcome == .copied)
            canSave = false // A successful copy is independent of History.
        }
        model.forgetResult()
        #expect(!model.resultCopied)
    }

    @Test func noPasteSignalForSavedCancelledInterruptedOrUnconfirmedText() async throws {
        var vibrations = 0
        let model = DictationViewModel(testShortcut: { "Sample" }, save: { _ in true },
                                       playCopyCue: { _ in vibrations += 1 })
        _ = try await model.shortcut()
        _ = try await model.shortcut() // Shortcuts never confirmed this copy.
        _ = try await model.shortcut()
        model.confirmCopy(of: "Sample")
        await model.cancel()
        _ = try await model.shortcut()
        try await model.finishFromActivity(model.session.id)
        model.confirmCopy(of: "Sample")
        _ = try await model.shortcut()
        await model.cancel(interruption: true)
        model.confirmCopy(of: "Sample")
        #expect(!model.resultCopied && vibrations == 0)
    }

    @Test func onlyStopReturnsText() async throws {
        var saved: [String] = []
        let model = DictationViewModel(testShortcut: { " Test. " }, save: { saved.append($0.text); return true })
        let start = try await model.shortcut()
        #expect(start == nil)
        #expect(model.session.recording)
        #expect(saved.isEmpty)
        let stop = try await model.shortcut()
        #expect(stop == "Test.")
        #expect(saved == ["Test."])
        #expect(!model.shortcutUsed)
        #expect(model.copyPending)
        model.confirmCopy(of: "An unrelated result")
        #expect(!model.shortcutUsed)
        model.confirmCopy(of: "Test.")
        #expect(model.shortcutUsed)
        #expect(!model.copyPending)
        #expect(model.session.idle)
        model.expireResult(before: .distantFuture)
        #expect(model.result == nil)
    }

    @Test func silenceAndFailureAreRetryable() async throws {
        var attempts = 0
        var saved = 0
        var vibrations = 0
        let model = DictationViewModel(testShortcut: {
            attempts += 1
            if attempts == 1 { return "  " }
            if attempts == 2 { throw DictationError.transcription }
            return "Try again."
        }, save: { _ in saved += 1; return true }, playCopyCue: { _ in vibrations += 1 })
        for error in [DictationError.noSpeech, .transcription] {
            _ = try await model.shortcut()
            await #expect(throws: error) { _ = try await model.shortcut() }
            #expect(model.session.idle)
            #expect(model.issue == error)
            #expect(!model.shortcutUsed)
            #expect(saved == 0)
        }
        _ = try await model.shortcut()
        let stop = try await model.shortcut()
        #expect(stop == "Try again.")
        #expect(saved == 1)
        #expect(vibrations == 0)
    }

    @Test func lockScreenOnlySavesMatchingRecording() async throws {
        var saves = 0
        let model = DictationViewModel(testShortcut: { "Text" }, save: { _ in saves += 1; return true })
        _ = try await model.shortcut()
        let id = model.session.id
        try await model.finishFromActivity(UUID())
        #expect(model.session.recording)
        try await model.finishFromActivity(id)
        try await model.finishFromActivity(id)
        #expect(saves == 1)
        #expect(!model.shortcutUsed)
        #expect(model.session.idle)
    }

    @Test func noFalseSavedMessageAndRecoveryAfterDatabaseError() async throws {
        let model = DictationViewModel(testShortcut: { "Recovery" }, save: { _ in false })
        _ = try await model.shortcut()
        let id = model.session.id
        await #expect(throws: DictationError.save) { try await model.finishFromActivity(id) }
        #expect(model.result?.text == "Recovery")
        #expect(!model.showingSavedResult)
        _ = try await model.shortcut()
        let text = try await model.shortcut()
        #expect(text == "Recovery")
    }

    @Test func overlappingPressCannotStealWork() async throws {
        var resume: CheckedContinuation<String, Never>?
        let model = DictationViewModel(testShortcut: {
            await withCheckedContinuation { resume = $0 }
        }, save: { _ in true })
        _ = try await model.shortcut()
        let stop = Task { try await model.shortcut() }
        while resume == nil { await Task.yield() }
        await #expect(throws: DictationError.busy) { _ = try await model.shortcut() }
        resume?.resume(returning: "One.")
        let output = try await stop.value
        #expect(output == "One.")
        #expect(model.session.idle)
    }
}
#endif

@MainActor
struct BackgroundReviewTests {
    @Test func shortcutSaveEnforcesRetentionWithoutOpeningHome() throws {
        let container = try ModelContainer(for: DictationEntry.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let expired = DictationEntry(rawText: "Expired", enhancedText: "", usedEnhancement: false)
        expired.createdAt = .now.addingTimeInterval(-3 * 86400)
        context.insert(expired)
        try context.save()
        let recent = try DictationResult("Recent")
        #expect(Persistence.save(recent, in: context, retention: .forever))
        #expect(try context.fetchCount(FetchDescriptor<DictationEntry>()) == 2)
        #expect(Persistence.save(recent, in: context, retention: .day))
        let retained = try context.fetch(FetchDescriptor<DictationEntry>())
        #expect(retained.map(\.rawText) == ["Recent", "Recent"])
    }

    private func store() -> ShortcutCheckpoint.Store {
        .init(url: FileManager.default.temporaryDirectory.appendingPathComponent("review-\(UUID()).json"))
    }

    @Test func checkpointExpiresAndContainsNoDictation() throws {
        let journal = store()
        defer { journal.clear() }
        let now = Date()
        let item = ShortcutCheckpoint(id: UUID(), date: now, language: .australian, state: .recording)
        try journal.put(item)
        #expect(journal.read() == item)
        let object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: journal.url)) as? [String: Any])
        #expect(Set(object.keys) == ["date", "language", "id", "state"])
        #expect(journal.read(now: now.addingTimeInterval(8 * 3600)) == nil)
        #expect(!FileManager.default.fileExists(atPath: journal.url.path))
        try journal.put(.init(id: item.id, date: now, language: .australian, state: .saved))
        #expect(journal.read(now: now.addingTimeInterval(301)) == nil)
    }

    #if DEBUG && targetEnvironment(simulator)
    @Test func secondPressCancelsPendingStart() async throws {
        var resume: CheckedContinuation<Void, Never>?
        let journal = store()
        defer { journal.clear() }
        let model = DictationViewModel(testShortcut: { "Unexpected" }, save: { _ in false }, checkpoint: journal, startup: {
            await withCheckedContinuation { resume = $0 }
        })
        let first = Task { try await model.shortcut() }
        while resume == nil { await Task.yield() }
        #expect(model.session.phase == .starting)
        let second = try await model.shortcut()
        #expect(second == nil)
        resume?.resume()
        let start = try await first.value
        #expect(start == nil)
        #expect(model.session.idle)
        #expect(model.issue == nil)
        #expect(journal.read() == nil)
    }

    @Test func restartConsumesStopOnceAndRecoversOnlyMatchingFile() async throws {
        let journal = store()
        defer { journal.clear() }
        let first = DictationViewModel(testShortcut: { "Unused" }, save: { _ in false }, checkpoint: journal)
        _ = try await first.shortcut()
        let prior = try #require(journal.read())
        try Data("Synthetic".utf8).write(to: prior.audioURL)
        defer { try? FileManager.default.removeItem(at: prior.audioURL) }
        var saved = [String]()
        let after = DictationViewModel(testShortcut: { "Recover me" }, save: { saved.append($0.text); return true }, checkpoint: journal)
        try await after.finishFromActivity(UUID())
        #expect(journal.read() != nil)
        await #expect(throws: DictationError.interruptedSaved) { _ = try await after.shortcut() }
        #expect(saved == ["Recover me"])
        #expect(!after.copyPending)
        #expect(!FileManager.default.fileExists(atPath: prior.audioURL.path))
        #expect(after.session.idle)
        #expect(journal.read() == nil)
        _ = try await after.shortcut()
        #expect(after.session.recording)
        await after.cancel()
        #expect(journal.read() == nil)
        #expect(saved == ["Recover me"])
    }

    @Test func missingOrUnreadableFileDoesNotArmTheMicrophone() async throws {
        for missing in [true, false] {
            let journal = store()
            let item = ShortcutCheckpoint(id: UUID(), date: .now, language: .portuguese, state: .recording)
            try journal.put(item)
            defer { journal.clear(); try? FileManager.default.removeItem(at: item.audioURL) }
            if !missing { try Data().write(to: item.audioURL) }
            let model = DictationViewModel(testShortcut: { throw DictationError.transcription }, save: { _ in false }, checkpoint: journal)
            await #expect(throws: DictationError.interrupted) { _ = try await model.shortcut() }
            #expect(model.session.idle)
            #expect(!model.copyPending)
            #expect(model.result == nil)
            #expect(journal.read() == nil)
            #expect(!FileManager.default.fileExists(atPath: item.audioURL.path))
        }
    }

    @Test func interruptSavesOnceButCancelDiscards() async throws {
        let journal = store()
        defer { journal.clear() }
        var saves = 0
        let model = DictationViewModel(testShortcut: { "Partial" }, save: { _ in saves += 1; return true }, checkpoint: journal)
        _ = try await model.shortcut()
        await model.cancel(interruption: true)
        #expect(saves == 1)
        #expect(!model.copyPending)
        #expect(model.issue == .interruptedSaved)
        #expect(journal.read()?.state == .saved)
        await #expect(throws: DictationError.interruptedSaved) { _ = try await model.shortcut() }
        #expect(model.session.idle)
        _ = try await model.shortcut()
        await model.cancel()
        #expect(saves == 1)
        #expect(journal.read() == nil)
    }

    @Test func delayedConfirmationMustMatchCurrentResult() async throws {
        var attempts = 0
        let model = DictationViewModel(testShortcut: { attempts += 1; return "Sample \(attempts)" }, save: { _ in true })
        for _ in 0..<2 { _ = try await model.shortcut(); _ = try await model.shortcut() }
        model.confirmCopy(of: "Sample 1")
        #expect(model.copyPending && !model.shortcutUsed)
        model.confirmCopy(of: "Sample 2")
        #expect(!model.copyPending && model.shortcutUsed)
        _ = try await model.shortcut()
        _ = try await model.shortcut()
        #expect(model.copyPending)
    }

    @Test func stopRacingAnInterruptionDoesNotCopyOrConsumeTwoPresses() async throws {
        let journal = store()
        defer { journal.clear() }
        var saves = 0
        let model = DictationViewModel(testShortcut: { "Partial" }, save: { _ in saves += 1; return true }, checkpoint: journal)
        _ = try await model.shortcut()
        model.interrupt()
        await #expect(throws: DictationError.interruptedSaved) { _ = try await model.shortcut() }
        #expect(model.session.idle)
        #expect(!model.copyPending)
        #expect(journal.read() == nil)
        _ = try await model.shortcut()
        await Task.yield()
        #expect(saves == 1)
        #expect(model.session.recording)
        await model.cancel()
    }

    @Test func temporaryAudioSurvivesUntilSaveAndIsThenRemoved() async throws {
        let journal = store()
        defer { journal.clear() }
        var recording: URL?
        let model = DictationViewModel(testShortcut: { "Synthetic" }, save: { _ in
            #expect(recording.map { FileManager.default.fileExists(atPath: $0.path) } == true)
            return true
        }, checkpoint: journal)
        _ = try await model.shortcut()
        let url = try #require(journal.read()?.audioURL)
        recording = url
        try Data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        _ = try await model.shortcut()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(journal.read() == nil)
    }
    #endif
}
