#if SILOQUY_REDESIGN
import Foundation
import Testing
@testable import Siloquy

@MainActor
struct DevSpeechPreparationTests {
    private let catalogue = TranscriptionModelRegistry.appModels

    @Test func individualParakeetCancelOnlyStopsTheMatchingLanguagesTask() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let v3 = try #require(catalogue.first { $0.name == DictationLanguage.parakeetV3 } as? FluidAudioModel)
        let v2 = try #require(catalogue.first { $0.name == "parakeet-tdt-0.6b-v2" } as? FluidAudioModel)
        let manager = FluidAudioModelManager(defaults: defaults, modelsExist: { _ in false },
            resetModels: { _ in Issue.record("Unexpected reset") },
            downloadModels: { _, _ in try await Task.sleep(for: .seconds(3)) })
        let setup = Task { await manager.downloadFluidAudioModel(v2) }
        defer { setup.cancel() }
        let individual = try #require(manager.startLanguageDownload(v3))
        defer { individual.cancel() }
        for _ in 0..<100 where !manager.isFluidAudioModelDownloading(v3) || !manager.isFluidAudioModelDownloading(v2) {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(manager.isFluidAudioModelDownloading(v2))
        #expect(manager.isFluidAudioModelDownloading(v3))
        #expect(manager.startLanguageDownload(v3) == nil)
        #expect(manager.startLanguageDownload(v2) == nil)
        #expect(!manager.canCancelLanguageDownload(v2))
        #expect(manager.canCancelLanguageDownload(v3))
        manager.cancelLanguageDownload(v2)
        manager.cancelLanguageDownload(v3)
        #expect(!manager.canCancelLanguageDownload(v3))
        await individual.value
        #expect(!manager.isFluidAudioModelDownloading(v3))
        #expect(manager.downloadError(for: v3)?.contains("cancelled") == true)
        #expect(manager.isFluidAudioModelDownloading(v2))
        setup.cancel()
        await setup.value
    }

    @Test func recheckAppleForRecommendedAndLegacyAssignments() throws {
        let pt = try #require(DictationLanguage.named("pt-PT"))
        let de = try #require(DictationLanguage.named("de-DE"))
        #expect(DevSpeechPreparation.needsAppleCheck(for: pt, assigned: DictationLanguage.appleNative))
        #expect(DevSpeechPreparation.needsAppleCheck(for: de, assigned: nil))
        #expect(!DevSpeechPreparation.needsAppleCheck(for: pt, assigned: DictationLanguage.parakeetV3))
        #expect(!DevSpeechPreparation.needsAppleCheck(for: .english, assigned: nil))
    }

    @Test func parakeetLoadFailureOffersRepairOnlyForTheAffectedVersion() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let v3 = try #require(catalogue.first { $0.name == DictationLanguage.parakeetV3 } as? FluidAudioModel)
        let v2 = try #require(catalogue.first { $0.name == "parakeet-tdt-0.6b-v2" } as? FluidAudioModel)
        let pt = try #require(DictationLanguage.named("pt-PT"))
        let manager = FluidAudioModelManager(defaults: defaults, modelsExist: { _ in true })
        var changes = 0
        manager.onModelsChanged = { changes += 1 }
        manager.reportLoadFailure(CancellationError(), for: .v3)
        manager.reportLoadFailure(URLError(.timedOut), for: .v3)
        #expect(changes == 0)
        #expect(manager.isFluidAudioModelDownloaded(v3))

        manager.reportLoadFailure(CocoaError(.fileReadCorruptFile), for: .v3)
        #expect(changes == 1)
        #expect(manager.isFluidAudioModelDownloaded(v2))
        #expect(!manager.isFluidAudioModelDownloaded(v3))
        #expect(manager.needsRepair(v3))
        let ready = Set([v2, v3].filter { manager.isFluidAudioModelDownloaded($0) }.map(\.name))
        let repair = DevSpeechPreparation.plan(for: [pt], target: { _ in v3 }, active: { _ in v3.name },
                                                ready: ready, installedAppleLocales: [])
        #expect(repair.first?.requiresDownload == true)

        var resetV3 = false
        let relaunched = FluidAudioModelManager(defaults: defaults, modelsExist: { _ in true },
            resetModels: { resetV3 = $0 == .v3 }, downloadModels: { _, _ in })
        #expect(relaunched.needsRepair(v3))
        try await relaunched.prepareForOfflineUse(v3)
        #expect(resetV3)
        #expect(relaunched.isFluidAudioModelDownloaded(v3))
        #expect(!relaunched.needsRepair(v3))
    }

    @Test func cancelledParakeetVerificationLeavesInstalledModelAvailable() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = try #require(catalogue.first { $0.name == DictationLanguage.parakeetV3 } as? FluidAudioModel)
        let manager = FluidAudioModelManager(defaults: defaults, modelsExist: { _ in true },
            resetModels: { _ in Issue.record("Unexpected reset") },
            downloadModels: { _, _ in throw CancellationError() })
        await #expect(throws: CancellationError.self) { try await manager.prepareForOfflineUse(model) }
        #expect(manager.isFluidAudioModelDownloaded(model))
        #expect(!manager.needsRepair(model))
    }

    @Test(arguments: [
        ("pt-PT", "apple-speech", "parakeet-tdt-0.6b-v3"),
        ("sv-SE", "ggml-large-v3-turbo-q5_0", "parakeet-tdt-0.6b-v3"),
        // 0.18 could assign Apple Speech before the onboarding download.
        ("en-US", "apple-speech", "parakeet-tdt-0.6b-v2"),
        ("en-US", "ggml-large-v3-turbo-q5_0", "parakeet-tdt-0.6b-v2"),
        ("uk-UA", "parakeet-tdt-0.6b-v3", "ggml-large-v3-turbo-q5_0")
    ])
    func existingLocalModelBridgesUpgradeUntilReplacementIsVerified(_ pair: (id: String, old: String, target: String)) throws {
        let language = try #require(DictationLanguage.named(pair.id))
        for ready in [Set([pair.old]), Set([pair.old, pair.target])] {
            let operating = language.workingModel(named: pair.old, in: catalogue, ready: ready,
                                                  installedAppleLocales: [pair.id])
            #expect(operating?.name == pair.old)
            let pending = DevSpeechPreparation.plan(
                for: [language], target: { $0.allowedModels(from: catalogue).first },
                active: { _ in operating?.name }, ready: ready, installedAppleLocales: [pair.id])
            #expect(pending.count == 1)
            #expect(pending.first?.model.name == pair.target)
            #expect(pending.first?.requiresDownload == !ready.contains(pair.target))
        }
        let complete = DevSpeechPreparation.plan(
            for: [language], target: { $0.allowedModels(from: catalogue).first },
            active: { _ in pair.target }, ready: [pair.old, pair.target], installedAppleLocales: [pair.id])
        #expect(complete.isEmpty)
    }

    @Test func incompatibleMissingAndRemoteModelsCannotBeUsedDuringUpgrade() throws {
        let pt = try #require(DictationLanguage.named("pt-PT"))
        let apple = DictationLanguage.appleNative
        let en = "parakeet-tdt-0.6b-v2"
        #expect(pt.workingModel(named: apple, in: catalogue, ready: [apple], installedAppleLocales: ["en-US"]) == nil)
        #expect(pt.workingModel(named: en, in: catalogue, ready: [en], installedAppleLocales: []) == nil)
        #expect(pt.workingModel(named: DictationLanguage.parakeetV3, in: catalogue, ready: [], installedAppleLocales: []) == nil)
        let cloud = CustomCloudModel(name: apple, displayName: apple, description: "", apiEndpoint: "https://example.invalid",
                                     modelName: apple, supportedLanguages: [pt.id: pt.nativeName])
        #expect(pt.workingModel(named: apple, in: [cloud], ready: [apple], installedAppleLocales: [pt.id]) == nil)
    }

    @Test func sharedDownloadsCountOnceWhileAppleNeedsEachLocale() throws {
        let enabled = try ["pt-PT", "pt-BR", "sv-SE", "de-DE", "it-IT", "uk-UA", "af-ZA"]
            .map { id in try #require(DictationLanguage.named(id)) }
        let plan = DevSpeechPreparation.plan(
            for: enabled, target: { $0.allowedModels(from: catalogue).first },
            active: { $0.requiredModelName }, ready: [DictationLanguage.appleNative], installedAppleLocales: [])
        #expect(plan.map { $0.languages.count } == [3, 1, 1, 2])
        #expect(Set(plan.map(\.id)).count == 4)
        // V3 now needs the largest staging copy, even when three locales share it.
        #expect(DevSpeechPreparation.spaceNeeded(for: plan) == 2 * ParakeetRevision.multilingualDownloadBytes + 574_041_195)
        #expect(DevSpeechPreparation.spaceNeeded(for: []) == 0)
    }

    @Test func englishAndPortugueseUseSeparateFreshDownloadSizes() throws {
        let portuguese = try #require(DictationLanguage.named("pt-PT"))
        let plan = DevSpeechPreparation.plan(
            for: [.english, portuguese], target: { $0.allowedModels(from: catalogue).first },
            active: { _ in nil }, ready: [], installedAppleLocales: [])
        let english = try #require(plan.first { $0.id == "parakeet-tdt-0.6b-v2" })
        let multilingual = try #require(plan.first { $0.id == DictationLanguage.parakeetV3 })
        #expect(english.languages.map(\.id) == [DictationLanguage.english.id])
        #expect(multilingual.languages.map(\.id) == [portuguese.id])
        #expect(english.estimatedBytes == 464_413_250)
        #expect(english.downloadSize == "464 MB")
        #expect(multilingual.estimatedBytes == 632_169_729)
        #expect(multilingual.downloadSize == "632 MB")
        #expect(ModelUpdate.parakeet.size == "595 MB")

        let cached = DevSpeechPreparation.plan(
            for: [portuguese], target: { _ in multilingual.model }, active: { _ in nil },
            ready: [multilingual.id], installedAppleLocales: [])
        let verification = try #require(cached.first)
        #expect(verification.estimatedBytes == 0)
        #expect(verification.downloadSize == nil)
    }

    @Test func cachedParakeetMustLoadBeforeMigrationSucceeds() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let v3 = try #require(catalogue.first { $0.name == DictationLanguage.parakeetV3 } as? FluidAudioModel)
        var calls = 0
        var reset = false
        let manager = FluidAudioModelManager(defaults: defaults, modelsExist: { _ in true },
            resetModels: { _ in reset = true }, downloadModels: { _, _ in
                calls += 1
                if calls == 1 { throw VoiceInkEngineError.modelLoadFailed }
            })
        await #expect(throws: VoiceInkEngineError.self) { try await manager.prepareForOfflineUse(v3) }
        #expect(!manager.isFluidAudioModelDownloaded(v3))
        #expect(!reset)
        try await manager.prepareForOfflineUse(v3)
        #expect(reset && calls == 2)
        #expect(manager.isFluidAudioModelDownloaded(v3))
    }

    @Test func whisperRefreshRejectsTruncatedMissingAndFailedModels() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = "ggml-large-v3-turbo-q5_0"
        let url = root.appendingPathComponent(name + ".bin")
        let whisper = WhisperModelManager(modelsDirectory: root)
        whisper.createModelsDirectoryIfNeeded()
        let fluid = FluidAudioModelManager(modelsExist: { _ in false })
        let manager = TranscriptionModelManager(whisperModelManager: whisper, fluidAudioModelManager: fluid)
        try Data([0]).write(to: url)
        manager.refreshUsableModels()
        #expect(!manager.usableModelNames.contains(name))
        #expect(whisper.needsRepair.contains(name))

        // Sparse temporary file. Exercise the fast disk checks without
        // attempting C++ inference or fetching a real model.
        let file = try FileHandle(forWritingTo: url)
        try file.truncate(atOffset: 547 << 20)
        manager.refreshUsableModels()
        #expect(!manager.usableModelNames.contains(name))
        try file.seek(toOffset: 0)
        try file.write(contentsOf: Data([0x6c, 0x6d, 0x67, 0x67]))
        try file.close()
        manager.refreshUsableModels()
        #expect(manager.usableModelNames.contains(name))
        whisper.markForRepair(name)
        manager.refreshUsableModels()
        #expect(!manager.usableModelNames.contains(name))
        #expect(whisper.needsRepair.contains(name))
        let relaunched = WhisperModelManager(modelsDirectory: root)
        relaunched.loadAvailableModels()
        #expect(relaunched.needsRepair.contains(name))
        #expect(!relaunched.isUsable(name))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 42)], ofItemAtPath: url.path)
        manager.refreshUsableModels()
        #expect(manager.usableModelNames.contains(name))
        try FileManager.default.removeItem(at: url)
        manager.refreshUsableModels()
        #expect(!manager.usableModelNames.contains(name))
        #expect(whisper.needsRepair.contains(name))
    }
}
#endif
