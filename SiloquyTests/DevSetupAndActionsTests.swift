#if SILOQUY_REDESIGN
import AVFoundation
import Combine
import SwiftData
import Testing
@testable import Siloquy

struct DevSetupAndActionsTests {
    @Test func practiceHasOneExitUntilMicrophoneIsAllowed() {
        let access = SetupProgress.access
        for status in [AVAuthorizationStatus.notDetermined, .restricted, .denied] {
            #expect(!access.allowsAdvance(microphone: status, recording: false))
        }
        #expect(SetupProgress.allCases == [.welcome, .access, .language, .practice])
        #expect(access.previous == .welcome)
        #expect(SetupProgress.language.previous == .access)
        #expect(SetupProgress.practice.previous == .language)
        #expect(access.allowsAdvance(microphone: .authorized, recording: false))
        #expect(!SetupProgress.practice.allowsAdvance(microphone: .authorized, recording: true))
        #expect(SetupProgress.practice.allowsAdvance(microphone: .authorized, recording: false))
    }

    @Test func firstLaunchAndInterruptedSetupShowTheGuide() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let fresh = SetupProgress.Readiness(microphone: .notDetermined, accessibility: false, languageReady: false)
        DevUpgrade.begin(in: defaults, domain: suite)
        fresh.prepareForLaunch(in: defaults)
        #expect(!SetupProgress.isComplete(in: defaults))
        #expect(SetupProgress.initialStep(defaults: defaults) == .welcome)
        defaults.set("Access", forKey: SetupProgress.stepKey)
        fresh.prepareForLaunch(in: defaults)
        #expect(SetupProgress.initialStep(defaults: defaults) == .access)
        #expect(!DevUpgrade.shouldPresent(in: defaults))
    }

    @Test func upgradeChecksLivePermissionsAndPreservesLegacyCompletion() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "hasCompletedOnboarding")
        DevUpgrade.begin(in: defaults, domain: suite)
        let working = SetupProgress.Readiness(microphone: .authorized, accessibility: true, languageReady: true)
        working.prepareForLaunch(in: defaults)
        #expect(SetupProgress.isComplete(in: defaults))
        let missing = SetupProgress.Readiness(microphone: .authorized, accessibility: false,
                                              languageReady: true, pane: .deviceControl)
        missing.prepareForLaunch(in: defaults)
        #expect(!SetupProgress.isComplete(in: defaults))
        #expect(SetupProgress.initialStep(defaults: defaults) == .access)
        #expect(defaults.bool(forKey: "hasCompletedOnboarding"))
        #expect(defaults.bool(forKey: SetupProgress.completionKey))
        #expect(DevUpgrade.shouldPresent(in: defaults))
        missing.rememberDeferrals(in: defaults)
        defaults.removeObject(forKey: SetupProgress.stepKey)
        missing.prepareForLaunch(in: defaults)
        #expect(SetupProgress.isComplete(in: defaults))
        working.prepareForLaunch(in: defaults)
        missing.prepareForLaunch(in: defaults)
        #expect(SetupProgress.initialStep(defaults: defaults) == .access)
    }

    @Test func missingSpeechAndRevokedMicrophoneAreSeparateFromOptionalAccessibility() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SetupProgress.completionKey)
        let waiting = SetupProgress.Readiness(microphone: .authorized, accessibility: false, languageReady: nil)
        waiting.rememberDeferrals(in: defaults)
        waiting.prepareForLaunch(in: defaults)
        #expect(SetupProgress.isComplete(in: defaults))
        let missing = SetupProgress.Readiness(microphone: .authorized, accessibility: false, languageReady: false)
        missing.prepareForLaunch(in: defaults)
        #expect(SetupProgress.initialStep(defaults: defaults) == .language)
        missing.rememberDeferrals(in: defaults)
        defaults.removeObject(forKey: SetupProgress.stepKey)
        let revoked = SetupProgress.Readiness(microphone: .denied, accessibility: false, languageReady: false)
        revoked.prepareForLaunch(in: defaults)
        #expect(SetupProgress.initialStep(defaults: defaults) == .access)
        revoked.rememberDeferrals(in: defaults)
        defaults.removeObject(forKey: SetupProgress.stepKey)
        revoked.prepareForLaunch(in: defaults)
        #expect(SetupProgress.isComplete(in: defaults))
    }

    @Test(arguments: [SetupProgress.language, .practice])
    func interruptedSetupRechecksAccessAndRespectsOnlyExplicitSkips(_ step: SetupProgress) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let revoked = SetupProgress.Readiness(microphone: .authorized, accessibility: false, languageReady: true)
        let granted = SetupProgress.Readiness(microphone: .authorized, accessibility: true, languageReady: true)
        defaults.set(step.rawValue, forKey: SetupProgress.stepKey)
        revoked.prepareForLaunch(in: defaults)
        #expect(SetupProgress.initialStep(defaults: defaults) == .access)
        #expect(revoked.requiresAccess(in: defaults, at: step))
        #expect(!revoked.requiresAccess(in: defaults, at: .language, downloading: true))

        revoked.recordAccessChoice(in: defaults)
        defaults.set(step.rawValue, forKey: SetupProgress.stepKey)
        revoked.prepareForLaunch(in: defaults)
        #expect(SetupProgress.initialStep(defaults: defaults) == step)
        #expect(!revoked.requiresAccess(in: defaults, at: step))
        // Grant in System Settings, return to Siloquy, then revoke again.
        granted.clearResolvedDeferrals(in: defaults)
        #expect(revoked.requiresAccess(in: defaults, at: step))
        revoked.prepareForLaunch(in: defaults)
        #expect(SetupProgress.initialStep(defaults: defaults) == .access)

        revoked.recordAccessChoice(in: defaults)
        defaults.set(step.rawValue, forKey: SetupProgress.stepKey)
        SetupProgress.Readiness(microphone: .denied, accessibility: false, languageReady: true)
            .prepareForLaunch(in: defaults)
        #expect(SetupProgress.initialStep(defaults: defaults) == .access)
    }

    @Test(arguments: [true, false])
    func appleInventoryEmitsOnceAfterBothAnswers(installedFirst: Bool) {
        let checked = CurrentValueSubject<Bool, Never>(false)
        let supported = CurrentValueSubject<Set<String>?, Never>(nil)
        var completions = 0
        let subscription = DictationLanguageManager.inventoryReady(checked: checked, supported: supported)
            .sink { completions += 1 }
        defer { subscription.cancel() }
        if installedFirst { checked.send(true) } else { supported.send([]) }
        #expect(completions == 0)
        if installedFirst { supported.send(["de-DE"]) } else { checked.send(true) }
        #expect(completions == 1)
        checked.send(true)
        supported.send([])
        #expect(completions == 1)
    }

    @MainActor @Test(arguments: [true, false])
    func delayedAppleResultRoutesUpgradesAndResumedPractice(installed: Bool) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "hasCompletedOnboarding")
        DevUpgrade.begin(in: defaults, domain: suite)
        let waiting = SetupProgress.Readiness(microphone: .authorized, accessibility: true,
                                              languageReady: nil, languageID: "de-DE")
        let result = SetupProgress.Readiness(microphone: .authorized, accessibility: true,
                                             languageReady: installed, languageID: "de-DE")
        let checked = CurrentValueSubject<Bool, Never>(false)
        let supported = CurrentValueSubject<Set<String>?, Never>(nil)
        let inventory = DictationLanguageManager.inventoryReady(checked: checked, supported: supported)
        var finished = 0
        let launch = SetupProgress.Launch(in: defaults, readiness: waiting, inventory: inventory,
                                          recheck: { result }, finished: { finished += 1 })
        #expect(launch.checking)
        #expect(defaults.string(forKey: SetupProgress.stepKey) == nil)
        checked.send(true)
        #expect(launch.checking)
        supported.send(["de-DE"])
        for await checking in launch.$checking.values where !checking { break }
        #expect(finished == 1)
        #expect(SetupProgress.isComplete(in: defaults) == installed)
        if !installed { #expect(SetupProgress.initialStep(defaults: defaults) == .language) }
        #expect(defaults.bool(forKey: "hasCompletedOnboarding"))
        #expect(DevUpgrade.shouldPresent(in: defaults))

        defaults.set(SetupProgress.practice.rawValue, forKey: SetupProgress.stepKey)
        let resume = try #require(waiting.prepareForLaunch(in: defaults))
        resume.resolve(in: defaults, result: result)
        #expect(SetupProgress.initialStep(defaults: defaults) == (installed ? .practice : .language))
    }

    @MainActor @Test func stalledSpeechInventoryCannotBlockStartupOrRedirectLater() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SetupProgress.completionKey)
        let waiting = SetupProgress.Readiness(microphone: .authorized, accessibility: true, languageReady: nil)
        let inventory = PassthroughSubject<Void, Never>()
        var checks = 0
        let launch = SetupProgress.Launch(in: defaults, readiness: waiting, inventory: inventory.eraseToAnyPublisher(),
                                          timeout: .milliseconds(10), recheck: { checks += 1; return waiting },
                                          finished: {})
        for await checking in launch.$checking.values where !checking { break }
        inventory.send(())
        await Task.yield()
        #expect(checks == 1)
        #expect(SetupProgress.isComplete(in: defaults))
    }

    @MainActor @Test func lateSpeechCheckCannotOverrideChangedSetupOrDeferrals() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: SetupProgress.completionKey)
        let waiting = SetupProgress.Readiness(microphone: .authorized, accessibility: true,
                                              languageReady: nil, languageID: "pt-PT")
        let missing = SetupProgress.Readiness(microphone: .authorized, accessibility: true,
                                              languageReady: false, languageID: "pt-PT")
        let launch = try #require(waiting.prepareForLaunch(in: defaults))
        launch.resolve(in: defaults, result: .init(microphone: .authorized, accessibility: true,
                                                   languageReady: false, languageID: "de-DE"))
        #expect(SetupProgress.isComplete(in: defaults))
        launch.resolve(in: defaults, result: nil) // An audio task has started.
        #expect(SetupProgress.isComplete(in: defaults))
        defaults.set(SetupProgress.welcome.rawValue, forKey: SetupProgress.stepKey)
        launch.resolve(in: defaults, result: missing)
        #expect(SetupProgress.initialStep(defaults: defaults) == .welcome)
        defaults.removeObject(forKey: SetupProgress.stepKey)
        missing.rememberDeferrals(in: defaults)
        let deferred = try #require(waiting.prepareForLaunch(in: defaults))
        deferred.resolve(in: defaults, result: missing)
        #expect(SetupProgress.isComplete(in: defaults))
        let other = SetupProgress.Readiness(microphone: .authorized, accessibility: true,
                                            languageReady: false, languageID: "es-ES")
        other.prepareForLaunch(in: defaults)
        #expect(SetupProgress.initialStep(defaults: defaults) == .language)
    }

    @MainActor @Test func setupWaitsForTheRequestedParakeetDownload() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        let model = try #require(TranscriptionModelRegistry.appModels
            .first { $0.name == swedish.requiredModelName } as? FluidAudioModel)
        var installed = false
        var selected = DictationLanguage.english
        let download = SetupProgress.Download()
        let manager = FluidAudioModelManager(defaults: defaults, modelsExist: { _ in installed },
            resetModels: { _ in Issue.record("Unexpected reset") }, downloadModels: { _, _ in
                #expect(!download.canFinish)
                await Task.yield()
                installed = true
            })
        download.start {
            await manager.downloadFluidAudioModel(model)
        } then: {
            if manager.isFluidAudioModelDownloaded(model) { selected = swedish }
        }
        #expect(!download.canFinish)
        download.start({ Issue.record("Double click started a second download") }, then: {})
        await download.task?.value
        #expect(selected == swedish)
        #expect(download.canFinish)
    }

    @MainActor @Test func cancelledSetupDownloadCannotClaimARetry() async throws {
        let download = SetupProgress.Download()
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        var release: CheckedContinuation<Void, Never>?
        download.start {
            // Simulate a provider that ignores cancellation until it has
            // finished writing the model to disk.
            await withCheckedContinuation { continuation in
                release = continuation
                signal.finish()
            }
        } then: {
            Issue.record("Cancelled request selected a language")
        }
        let task = try #require(download.task)
        for await _ in started {}
        download.cancel()
        #expect(download.canFinish)
        #expect(task.isCancelled)
        let (retry, finishRetry) = AsyncStream.makeStream(of: Void.self)
        var selected = false
        download.start {
            for await _ in retry {}
        } then: {
            selected = true
        }
        release?.resume()
        await task.value
        #expect(!download.canFinish)
        #expect(!selected)
        finishRetry.finish()
        await download.task?.value
        #expect(selected)
        #expect(download.canFinish)
    }

    @MainActor @Test func failedSetupDownloadAllowsFinishLaterAndRetry() async {
        let download = SetupProgress.Download()
        var installed = false
        var selected = false
        download.start {} then: { selected = installed }
        await download.task?.value
        #expect(download.canFinish)
        #expect(!selected)
        download.start { installed = true } then: { selected = installed }
        await download.task?.value
        #expect(download.canFinish)
        #expect(selected)
    }

    @Test func onlyRefineAndTranslationAreBuiltInWritingActions() throws {
        let prompts = PredefinedPrompts.createDefaultPrompts()
        #expect(prompts.map(\.id) == [PredefinedPrompts.defaultPromptId])
        let standard = try #require(prompts.first)
        #expect(standard.devActionTitle == "Refine wording")
        #expect(standard.title == "Default")
        let custom = CustomPrompt(title: "Default", promptText: "Make a list.")
        #expect(!PredefinedPrompts.isBuiltIn(custom))
        #expect(PredefinedPrompts.isBuiltIn(standard))
        for language in DictationLanguage.available {
            let translation = CustomPrompt.translation(to: language)
            #expect(PredefinedPrompts.isBuiltIn(translation))
            #expect(translation.devActionTitle == "Translate to \(language.tileName)")
            #expect(translation.id == language.translationPromptID)
        }
    }
}

@MainActor
struct DevOutputActionTests {
    private final class Languages: PromptLanguages {
        var current: DictationLanguage = .english
        var enabled: [DictationLanguage] = [.english]
        // mainContext does not keep its container alive after service() returns.
        var container: ModelContainer?
    }

    private let suite = UUID().uuidString
    private let languages = Languages()
    private let retired = CustomPrompt(id: PredefinedPrompts.assistantPromptId, title: "Assistant",
                                       promptText: "Answer", isPredefined: true, triggerWords: ["ask"])
    private let custom = CustomPrompt(title: "Assistant", promptText: "Make a list.", triggerWords: ["list"])

    private func service(_ defaults: UserDefaults) throws -> AIEnhancementService {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        let ai = AIService(defaults: defaults, modelDirectory: directory, automaticallyInitialize: false)
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: VocabularyWord.self, configurations: configuration)
        languages.container = container
        return AIEnhancementService(aiService: ai, modelContext: container.mainContext,
                                    defaults: defaults, languages: languages)
    }

    @Test func upgradeRetiresCustomActionsAndKeepsTranslationShortcuts() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let portuguese = try #require(DictationLanguage.named("pt-PT"))
        languages.enabled.append(portuguese)
        let builtin = CustomPrompt(id: PredefinedPrompts.defaultPromptId, title: "Default",
                                   promptText: "Old", isPredefined: true, triggerWords: ["refine"])
        let original = try JSONEncoder().encode([builtin, retired, custom])
        defaults.set(original, forKey: "customPrompts")
        defaults.set(true, forKey: "isAIEnhancementEnabled")
        defaults.set(false, forKey: "resetEnhancementPerDictation")
        defaults.set(retired.id.uuidString, forKey: "selectedPromptId")
        defaults.set(["en-US": retired.id.uuidString, "pt-PT": custom.id.uuidString,
                      "sv-SE": retired.id.uuidString], forKey: "selectedPromptByDictationLanguage")
        for _ in 0..<2 {
            let engine = try service(defaults)
            #expect(engine.activePrompt?.id == builtin.id)
            #expect(engine.output(for: .idle)?.id == builtin.id)
            #expect(engine.activePrompt?.triggerWords.isEmpty == true)
            #expect(engine.activePrompt?.promptText != builtin.promptText)
            #expect(engine.promptSlots.map { $0?.id } == [builtin.id, nil, nil, nil, portuguese.translationPromptID])
            let allIDs = [builtin.id, DictationLanguage.english.translationPromptID, portuguese.translationPromptID]
            #expect(engine.devShortcutPrompts.map(\.id) == allIDs)
            #expect(engine.allPrompts.map(\.id) == [builtin.id, portuguese.translationPromptID])
            let saved = defaults.dictionary(forKey: "selectedPromptByDictationLanguage") as? [String: String]
            #expect(saved?["sv-SE"] == builtin.id.uuidString)
            #expect(saved?["pt-PT"] == builtin.id.uuidString)
            #expect(!AIEnhancementService.startsEnhanced(for: portuguese, defaults: defaults))
            #expect(defaults.string(forKey: "selectedPromptId") == builtin.id.uuidString)
            #expect(defaults.data(forKey: "customPrompts") == original)
            #expect(defaults.data(forKey: "customPromptsV2") == nil)
        }
    }

    @Test func oldCustomDefaultBecomesRawUntilTheUserSelectsRefine() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(custom.id.uuidString, forKey: "selectedPromptId")
        defaults.set(["en-US": true], forKey: "startsEnhancedByDictationLanguage")
        let original = try JSONEncoder().encode([custom])
        defaults.set(original, forKey: "customPromptsV2")
        for _ in 0..<2 {
            let engine = try service(defaults)
            #expect(engine.output(for: .idle) == nil)
            #expect(engine.output(for: .recording) == nil)
            #expect(!FileOutput(service: engine).enhance)
            engine.toggleRecordingRefinement()
            #expect(engine.output(for: .recording)?.id == PredefinedPrompts.defaultPromptId)
            #expect(engine.output(for: .idle) == nil)
            #expect(defaults.data(forKey: "customPromptsV2") == original)
        }
    }

    @Test func partialLanguageMapRetiresOnlyTheInheritedCustomDefault() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        languages.enabled.append(swedish)
        defaults.set(custom.id.uuidString, forKey: "selectedPromptId")
        defaults.set([swedish.id: DictationLanguage.english.translationPromptID.uuidString],
                     forKey: "selectedPromptByDictationLanguage")
        defaults.set(["en-US": true, swedish.id: true], forKey: "startsEnhancedByDictationLanguage")
        let engine = try service(defaults)
        #expect(engine.output(for: .idle) == nil)
        languages.current = swedish
        engine.refreshPromptSlots()
        engine.restoreSelectionForCurrentLanguage()
        #expect(engine.output(for: .idle) == .translation(to: .english))
    }

    @Test func oldTriggerWordsAreIgnoredButPreservedForRollback() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = CustomPrompt(id: PredefinedPrompts.defaultPromptId, title: "Default",
                               promptText: "Old", isPredefined: true, triggerWords: ["refine"])
        let original = try JSONEncoder().encode([old, custom])
        defaults.set(original, forKey: "customPromptsV2")
        defaults.set(["hello"], forKey: "refineTriggerWords")
        let engine = try service(defaults)
        #expect(engine.activePrompt?.triggerWords.isEmpty == true)
        #expect(engine.allPrompts.allSatisfy { $0.triggerWords.isEmpty })
        #expect(engine.historyPrompts(for: .english).allSatisfy { $0.triggerWords.isEmpty })
        #expect(defaults.stringArray(forKey: "refineTriggerWords") == ["hello"])
        #expect(defaults.data(forKey: "customPromptsV2") == original)
    }

    @Test func eachLanguageRemembersRawAndItsLastActionAcrossLaunches() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "resetEnhancementPerDictation")
        let portuguese = try #require(DictationLanguage.named("pt-PT"))
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        languages.enabled += [portuguese, swedish]
        let engine = try service(defaults)
        let translation = CustomPrompt.translation(to: portuguese)
        engine.selectOutput(translation, for: .idle)
        #expect(engine.output(for: .idle) == translation)
        languages.current = swedish
        engine.refreshPromptSlots()
        engine.restoreSelectionForCurrentLanguage()
        #expect(engine.activePrompt?.id == PredefinedPrompts.defaultPromptId)
        #expect(!engine.isEnhancementEnabled)
        engine.selectOutput(translation, for: .idle)
        engine.selectOutput(nil, for: .idle)
        #expect(engine.output(for: .idle) == nil)
        #expect(engine.activePrompt == translation)
        #expect(defaults.bool(forKey: "resetEnhancementPerDictation"))
        #expect(AIEnhancementService.startsEnhanced(for: .english, defaults: defaults))
        #expect(!AIEnhancementService.startsEnhanced(for: swedish, defaults: defaults))

        let relaunched = try service(defaults)
        #expect(relaunched.activePrompt == translation)
        #expect(!relaunched.isEnhancementEnabled)
        languages.current = .english
        relaunched.refreshPromptSlots()
        relaunched.restoreSelectionForCurrentLanguage()
        #expect(relaunched.activePrompt == translation)
        #expect(relaunched.isEnhancementEnabled)
        languages.current = swedish
        relaunched.refreshPromptSlots()
        relaunched.restoreSelectionForCurrentLanguage()
        #expect(relaunched.activePrompt == translation)
        #expect(!relaunched.isEnhancementEnabled)
    }

    @Test func removedTranslationStaysDormantUntilRestoredOrReplaced() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        languages.enabled.append(swedish)
        let engine = try service(defaults)
        let translation = CustomPrompt.translation(to: swedish)
        engine.selectOutput(translation, for: .idle)
        #expect(engine.sourcesTranslating(to: swedish) == [.english])

        languages.enabled = [.english]
        engine.refreshPromptSlots()
        engine.restoreSelectionForCurrentLanguage()
        engine.applyPerDictationEnhancementDefault()
        #expect(engine.output(for: .idle) == nil)
        #expect(engine.output(for: .recording) == nil)
        #expect(!FileOutput(service: engine).enhance)

        let restarted = try service(defaults)
        #expect(restarted.output(for: .idle) == nil)
        languages.enabled.append(swedish)
        restarted.refreshPromptSlots()
        restarted.restoreSelectionForCurrentLanguage()
        #expect(restarted.output(for: .idle) == translation)
        languages.enabled = [.english]
        restarted.refreshPromptSlots()
        restarted.restoreSelectionForCurrentLanguage()
        restarted.selectOutput(restarted.activePrompt, for: .idle)
        languages.enabled.append(swedish)
        restarted.refreshPromptSlots()
        restarted.restoreSelectionForCurrentLanguage()
        #expect(restarted.output(for: .idle)?.id == PredefinedPrompts.defaultPromptId)
        #expect(restarted.sourcesTranslating(to: swedish).isEmpty)
    }

    @Test(arguments: [false, true])
    func optionRefinesPortugueseAcrossLanguageChangesAndRestarts(legacy: Bool) throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let portuguese = try #require(DictationLanguage.named("pt-PT"))
        let english = CustomPrompt.translation(to: .english)
        languages.enabled = [.english, portuguese]
        if legacy {
            defaults.set(true, forKey: "isAIEnhancementEnabled")
            defaults.set(true, forKey: "resetEnhancementPerDictation")
            defaults.set([portuguese.id: english.id.uuidString], forKey: "selectedPromptByDictationLanguage")
        }
        for _ in 0..<2 {
            languages.current = portuguese
            let engine = try service(defaults)
            let slots = engine.promptSlots.map { $0?.id }
            #expect(slots == [PredefinedPrompts.defaultPromptId, english.id, nil])
            if legacy { #expect(engine.activePrompt == english) }
            #expect(engine.output(for: .recording) == nil)
            engine.toggleRecordingRefinement()
            let refined = try #require(engine.output(for: .recording))
            #expect(refined.id == PredefinedPrompts.defaultPromptId)
            #expect(!refined.isTranslation)
            #expect(EmberOutput(source: portuguese, prompt: refined).label == "\(portuguese.flag) Refine")
            let message = engine.getSystemMessage(transcriptionLanguageCode: "pt", activePrompt: refined,
                                                  sourceLanguage: portuguese)
            #expect(message.hasPrefix(LocalizedEnhancementPrompts.portuguesePT))
            engine.toggleRecordingRefinement()
            #expect(engine.output(for: .recording) == nil)

            // The numbered shortcut explicitly chooses English for one take.
            engine.chooseLivePrompt(english)
            #expect(engine.output(for: .recording) == english)
            engine.toggleRecordingRefinement()
            #expect(engine.output(for: .recording) == nil)
            engine.toggleRecordingRefinement()
            #expect(engine.output(for: .recording) == refined)
            engine.applyPerDictationEnhancementDefault()
            #expect(engine.output(for: .recording) == nil)

            languages.current = .english
            engine.refreshPromptSlots()
            engine.restoreSelectionForCurrentLanguage()
            engine.selectOutput(refined, for: .idle)
            engine.toggleRecordingRefinement()
            #expect(engine.output(for: .recording) == nil)
            engine.toggleRecordingRefinement()
            #expect(engine.output(for: .recording) == refined)
            #expect(engine.output(for: .idle) == refined)
            languages.current = portuguese
            engine.refreshPromptSlots()
            engine.restoreSelectionForCurrentLanguage()
            #expect(engine.output(for: .idle) == nil)
            #expect(engine.promptSlots.map { $0?.id } == slots)
            if legacy { #expect(engine.activePrompt == english) }
        }
    }

    @Test func oneOffActionAndToggleNeverChangeTheNextRecording() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "resetEnhancementPerDictation")
        defaults.set(true, forKey: "isAIEnhancementEnabled")
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        languages.enabled.append(swedish)
        let translation = CustomPrompt.translation(to: swedish)
        let engine = try service(defaults)
        #expect(engine.startsEnhanced)
        let standard = try #require(engine.activePrompt)
        engine.selectOutput(translation, for: .recording)
        #expect(engine.livePrompt == translation)
        #expect(engine.activePrompt == standard)
        #expect(engine.output(for: .recording) == translation)
        #expect(engine.output(for: .idle) == standard)
        #expect(defaults.string(forKey: "selectedPromptId") == standard.id.uuidString)
        engine.selectOutput(nil, for: .recording)
        #expect(engine.output(for: .recording) == nil)
        #expect(engine.livePrompt == translation)
        engine.applyPerDictationEnhancementDefault()
        #expect(engine.isEnhancementEnabled)
        #expect(engine.livePromptID == nil)
        #expect(engine.livePrompt == standard)
        engine.selectOutput(nil, for: .idle)
        engine.selectOutput(translation, for: .recording)
        for state in [RecordingState.starting, .transcribing, .enhancing, .busy] {
            engine.selectOutput(standard, for: state)
            #expect(engine.livePrompt == translation)
            #expect(engine.activePrompt == standard)
        }
        #expect(engine.isEnhancementEnabled)
        #expect(!engine.startsEnhanced)
        engine.applyPerDictationEnhancementDefault()
        #expect(!engine.isEnhancementEnabled)
        #expect(engine.livePrompt == standard)
        #expect(!defaults.bool(forKey: "resetEnhancementPerDictation"))
    }

    @Test func legacyStartsEnhancedRequiresTheToggleOnAndNoReset() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for reset: Bool? in [nil, true, false] {
            for enabled: Bool? in [nil, true, false] {
                defaults.set(enabled, forKey: "isAIEnhancementEnabled")
                defaults.set(reset, forKey: "resetEnhancementPerDictation")
                SetupProgress.registerDevDefaults(in: defaults)
                let expected = enabled == true && reset != true
                #expect(AIEnhancementService.startsEnhanced(for: .english, defaults: defaults) == expected)
                #expect(defaults.persistentDomain(forName: suite)?["resetEnhancementPerDictation"] as? Bool == reset)
                #expect(defaults.persistentDomain(forName: suite)?["isAIEnhancementEnabled"] as? Bool == enabled)
            }
        }
        defaults.set(["en-US": true, "sv-SE": false], forKey: "startsEnhancedByDictationLanguage")
        #expect(AIEnhancementService.startsEnhanced(for: .english, defaults: defaults))
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        defaults.set(true, forKey: "isAIEnhancementEnabled")
        #expect(!AIEnhancementService.startsEnhanced(for: swedish, defaults: defaults))
    }

    @Test func historyUsesItsOwnLanguageAfterSwitchingOrRemovingALanguage() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        let scoped = CustomPrompt(title: "Notes", promptText: "Make notes", dictationLanguage: swedish.id)
        defaults.set(try JSONEncoder().encode([scoped, custom]), forKey: "customPromptsV2")
        let engine = try service(defaults)
        let original = engine.allPrompts
        let history = engine.historyPrompts(for: swedish)
        #expect(history.map(\.id) == [PredefinedPrompts.defaultPromptId, DictationLanguage.english.translationPromptID])
        let choices = DevOutputChoices(history)
        #expect(choices.translations == [.translation(to: .english)])
        let localized = try #require(LocalizedEnhancementPrompts.systemPrompt(for: swedish))
        let result = engine.getSystemMessage(transcriptionLanguageCode: "sv", activePrompt: choices.standard,
                                             sourceLanguage: swedish)
        #expect(result.hasPrefix(localized))
        let scopedMessage = engine.getSystemMessage(transcriptionLanguageCode: "sv", activePrompt: scoped,
                                                    sourceLanguage: swedish)
        #expect(scopedMessage == result)
        #expect(engine.allPrompts == original)
        #expect(engine.output(for: .idle) == nil)
        #expect(languages.current == .english)
    }

    @Test func savedInstructionsCannotReachTheModelEvenUsingABuiltInID() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = try service(defaults)
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        let forged = CustomPrompt(id: swedish.translationPromptID, title: "Notes",
                                  promptText: custom.promptText, targetLanguage: swedish.id)
        let message = engine.getSystemMessage(transcriptionLanguageCode: "en", activePrompt: forged)
        #expect(message == TranslationPrompt.text(for: swedish.translationPhrase))
        let forgedDefault = CustomPrompt(id: PredefinedPrompts.defaultPromptId, title: "Notes",
                                         promptText: custom.promptText)
        let standard = engine.getSystemMessage(transcriptionLanguageCode: "en", activePrompt: nil)
        #expect(engine.getSystemMessage(transcriptionLanguageCode: "en", activePrompt: forgedDefault) == standard)
        #expect(engine.getSystemMessage(transcriptionLanguageCode: "en", activePrompt: custom) == standard)
        do {
            _ = try await engine.enhance("Hello", prompt: custom)
            Issue.record("Retired action reached the model")
        } catch EnhancementError.customError {
            // Block retired actions before even checking for a model download.
        }
    }

    @Test func selectedTranslationSurvivesMissingGemma() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        languages.enabled.append(swedish)
        let engine = try service(defaults)
        engine.selectOutput(.translation(to: swedish), for: .idle)
        engine.applyPerDictationEnhancementDefault()
        #expect(!engine.isConfigured)
        #expect(engine.output(for: .recording)?.targetLanguage == swedish.id)
        #expect(engine.isEnhancementEnabled)
    }

    @Test func outputChoicesUseAvailableDestinationsAndPreserveShortcutOrder() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let engine = try service(defaults)
        let standard = try #require(engine.activePrompt)
        let portuguese = try #require(DictationLanguage.named("pt-PT"))
        let translation = CustomPrompt.translation(to: portuguese)
        #expect(DevOutputChoices(engine.allPrompts).ordered == [standard])
        languages.enabled.append(portuguese)
        engine.refreshPromptSlots()
        let choices = DevOutputChoices(engine.allPrompts)
        #expect(choices.ordered == [standard, translation])
        #expect(engine.promptSlots.map { $0?.id } == [standard.id, nil, translation.id])
        engine.selectOutput(translation, for: .idle)
        engine.selectOutput(nil, for: .idle)
        engine.toggleRecordingRefinement()
        #expect(engine.output(for: .recording) == standard)
        #expect(engine.output(for: .idle) == nil)
        languages.current = portuguese
        engine.refreshPromptSlots()
        engine.restoreSelectionForCurrentLanguage()
        let options = DevOutputChoices(engine.allPrompts)
        #expect(options.translations == [CustomPrompt.translation(to: .english)])
        engine.selectOutput(translation, for: .idle)
        #expect(engine.output(for: .idle) == nil)
    }

    @Test func staleCustomAndAssistantActionsCannotChangeLiveOrSavedChoices() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let portuguese = try #require(DictationLanguage.named("pt-PT"))
        languages.enabled.append(portuguese)
        let engine = try service(defaults)
        let translation = CustomPrompt.translation(to: portuguese)
        engine.selectOutput(translation, for: .idle)
        engine.selectOutput(nil, for: .idle)
        let invalid = CustomPrompt(id: translation.id, title: "Old prompt", promptText: custom.promptText)
        for action in [custom, retired, invalid] {
            engine.selectOutput(action, for: .idle)
            engine.selectOutput(action, for: .recording)
            engine.setActivePrompt(action)
            engine.chooseLivePrompt(action)
            #expect(engine.livePromptID == nil)
            #expect(engine.activePrompt == translation)
            #expect(engine.output(for: .idle) == nil)
            #expect(engine.output(for: .recording) == nil)
        }
    }
}
#endif

#if SILOQUY_REDESIGN
extension DevOutputActionTests {
    @Test func outputAndRememberedToolReturnTogetherAfterRollback() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let pt = try #require(DictationLanguage.named("pt-PT"))
        let en = DictationLanguage.english
        languages.enabled = [en, pt]
        languages.current = pt
        defaults.set(true, forKey: "hasCompletedOnboarding")
        defaults.set(false, forKey: "isAIEnhancementEnabled")
        let promptKey = "selectedPromptByDictationLanguage"
        let original = [pt.id: en.translationPromptID.uuidString, en.id: PredefinedPrompts.defaultPromptId.uuidString]
        defaults.set(original, forKey: promptKey)
        DevUpgrade.begin(in: defaults, domain: suite)
        let first = try service(defaults)
        #expect(first.output(for: .idle) == nil)
        first.selectOutput(PredefinedPrompts.refinePrompt(), for: .idle)
        first.selectOutput(.translation(to: en), for: .recording)
        languages.current = en
        first.refreshPromptSlots()
        first.restoreSelectionForCurrentLanguage()
        first.selectOutput(.translation(to: pt), for: .idle)
        first.selectOutput(nil, for: .idle)

        for round in 0..<2 {
            // Match the keys restored and cleared by the signed 0.18.1 build.
            defaults.set(original, forKey: promptKey)
            defaults.set(true, forKey: "Siloquy.rollback.reentry")
            defaults.removeObject(forKey: DevUpgrade.snapshotKey)
            defaults.removeObject(forKey: "DevUpgrade.v1.initialized")
            DevUpgrade.begin(in: defaults, domain: suite)
            #expect(defaults.object(forKey: "Siloquy.rollback.reentry") == nil)
            let snapshot = try #require(defaults.dictionary(forKey: DevUpgrade.snapshotKey))
            #expect(snapshot[promptKey] as? [String: String] == original)
            languages.current = en
            let returned = try service(defaults)
            #expect(returned.output(for: .idle) == nil)
            #expect(returned.activePrompt?.id == pt.translationPromptID)
            languages.current = pt
            returned.refreshPromptSlots()
            returned.restoreSelectionForCurrentLanguage()
            let expected = round == 0 ? PredefinedPrompts.defaultPromptId : en.translationPromptID
            #expect(returned.output(for: .idle)?.id == expected)
            returned.selectOutput(.translation(to: en), for: .idle)
        }
    }

    @Test func olderBetaSwitchCannotReactivateLegacyTranslation() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let pt = try #require(DictationLanguage.named("pt-PT"))
        languages.enabled = [.english, pt]
        languages.current = pt
        defaults.set(true, forKey: "hasCompletedOnboarding")
        defaults.set(true, forKey: "Siloquy.rollback.reentry")
        defaults.set(true, forKey: "resetEnhancementPerDictation")
        defaults.set(true, forKey: "isAIEnhancementEnabled")
        defaults.set([pt.id: true], forKey: "startsEnhancedByDictationLanguage")
        defaults.set([pt.id: DictationLanguage.english.translationPromptID.uuidString],
                     forKey: "selectedPromptByDictationLanguage")
        DevUpgrade.begin(in: defaults, domain: suite)
        let writer = try service(defaults)
        #expect(writer.output(for: .idle) == nil)
        #expect(writer.activePrompt?.id == DictationLanguage.english.translationPromptID)
        writer.selectOutput(PredefinedPrompts.refinePrompt(), for: .idle)
        DevUpgrade.begin(in: defaults, domain: suite)
        let reopened = try service(defaults)
        #expect(reopened.output(for: .idle)?.id == PredefinedPrompts.defaultPromptId)
    }
}
#endif
