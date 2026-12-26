import Testing
@testable import Siloquy

@MainActor
struct DictationLanguageTests {
    private func model(_ name: String) throws -> any TranscriptionModel {
        try #require(TranscriptionModelRegistry.appModels.first { $0.name == name })
    }

    #if SILOQUY_REDESIGN
    @Test(arguments: ["pt-PT", "pt-BR"])
    func portugueseAlwaysUsesV3EvenWithLegacyAssignments(_ id: String) throws {
        let language = try #require(DictationLanguage.named(id))
        let apple = try model("apple-speech")
        let v3 = try model("parakeet-tdt-0.6b-v3")
        let whisper = try model("ggml-large-v3")
        #expect(language.languageCode(for: v3) == "pt")
        #expect(language.preferredModelNames == [v3.name])
        #expect(!language.allows(apple))
        #expect(!language.allows(whisper))
        #expect(language.allows(v3))
        for saved in [nil, apple.name, whisper.name, v3.name] {
            for ready in [Set([apple.name, whisper.name]), Set([v3.name])] {
                #expect(language.resolveModel(
                    from: [apple, whisper, v3], selectedName: saved, readyModelNames: ready,
                    context: .existingLanguage(currentModelName: apple.name)
                )?.name == v3.name)
            }
        }
        #expect(language.resolveModel(
            from: [apple, whisper], selectedName: apple.name, readyModelNames: [apple.name]
        ) == nil)
        #expect(language.resolveModel(
            from: [apple, whisper, v3], selectedName: nil, readyModelNames: []
        )?.name == v3.name)
    }

    @Test func portugueseKeepsRegionalWritingPrompts() throws {
        let pt = try #require(DictationLanguage.named("pt-PT"))
        let br = try #require(DictationLanguage.named("pt-BR"))
        #expect(pt.cleanUpPrompt == LocalizedEnhancementPrompts.portuguesePT)
        #expect(br.cleanUpPrompt == LocalizedEnhancementPrompts.portugueseBR)
        #expect(pt.translationPhrase != br.translationPhrase)
    }

    @Test func everyDevLanguageUsesOneLocalModelDespiteSavedOrDownloadedAlternatives() throws {
        let catalogue = TranscriptionModelRegistry.appModels
        #expect(catalogue.allSatisfy { SetupProgress.permitsPractice($0.provider) })
        for language in DictationLanguage.available {
            let expected = try #require(language.preferredModelNames.first)
            let alternative = try #require(catalogue.first { $0.name != expected && language.isSupported(by: $0) })
            let choices = language.allowedModels(from: catalogue)
            #expect(choices.map(\.name) == [expected])
            let selected = try #require(language.resolveModel(
                from: catalogue, selectedName: alternative.name,
                readyModelNames: [alternative.name],
                context: .existingLanguage(currentModelName: alternative.name)
            ))
            #expect(selected.name == expected)
            #expect(SetupProgress.permitsPractice(selected.provider))
        }
    }

    @Test func englishRequiresV2EvenWhenOnlyOtherModelsAreInstalled() throws {
        let english = DictationLanguage.english
        let v2 = try model("parakeet-tdt-0.6b-v2")
        let apple = try model("apple-speech")
        let v3 = try model("parakeet-tdt-0.6b-v3")
        let candidates = [apple, v3]
        #expect(english.requiredModelName == v2.name)
        #expect(english.resolveModel(from: candidates, selectedName: apple.name, readyModelNames: [apple.name]) == nil)
        #expect(english.resolveModel(
            from: candidates + [v2], selectedName: apple.name, readyModelNames: [apple.name, v3.name]
        )?.name == v2.name)
    }

    @Test(arguments: ["fr-FR", "de-DE", "es-ES", "it-IT"])
    func appleLocaleSupportControlsTheV3FallbackIndependentlyOfDownloads(_ id: String) throws {
        let language = try #require(DictationLanguage.named(id))
        let apple = try model("apple-speech")
        let v3 = try model("parakeet-tdt-0.6b-v3")
        let whisper = try model("ggml-large-v3")
        #expect(language.allowedModels(from: [v3, apple, whisper]).map(\.name) == [apple.name])
        #expect(language.resolveModel(
            from: [v3, apple, whisper], selectedName: v3.name, readyModelNames: [v3.name]
        )?.name == apple.name)
        #expect(language.resolveModel(
            from: [whisper, v3], selectedName: apple.name, readyModelNames: [whisper.name]
        )?.name == v3.name)
        #expect(language.resolveModel(
            from: [whisper], selectedName: whisper.name, readyModelNames: [whisper.name]
        ) == nil)
        #expect(DictationLanguageManager.languageForChange(
            code: language.baseCode, model: v3, current: .english, enabled: [.english, language],
            assignments: [id: v3.name], appleSupportedLocales: []
        ) == language)
        #expect(DictationLanguageManager.languageForChange(
            code: language.baseCode, model: v3, current: .english, enabled: [.english, language],
            assignments: [id: v3.name], appleSupportedLocales: [id]
        ) == nil)
    }

    @Test func aCloudModelCannotImpersonateTheRequiredLocalModel() throws {
        let language = try #require(DictationLanguage.named("sv-SE"))
        let v3 = try model("parakeet-tdt-0.6b-v3")
        let cloud = CustomCloudModel(name: v3.name, displayName: v3.displayName, description: "",
                                     apiEndpoint: "https://example.invalid", modelName: v3.name,
                                     supportedLanguages: v3.supportedLanguages)
        #expect(language.isSupported(by: cloud))
        #expect(language.resolveModel(from: [cloud], selectedName: v3.name, readyModelNames: [v3.name]) == nil)
        #expect(language.resolveModel(
            from: [cloud, v3], selectedName: v3.name, readyModelNames: [v3.name]
        )?.provider == .fluidAudio)
    }

    @Test func sharedPortugueseModelKeepsTheSelectedRegionAndAcceptsRealChanges() throws {
        let pt = try #require(DictationLanguage.named("pt-PT"))
        let br = try #require(DictationLanguage.named("pt-BR"))
        let v3 = try model("parakeet-tdt-0.6b-v3")
        let apple = try model("apple-speech")
        let enabled: [DictationLanguage] = [.english, pt, br]
        let assignments = [pt.id: v3.name, br.id: v3.name]
        #expect(DictationLanguageManager.languageForChange(
            code: "pt", model: v3, current: br, enabled: enabled, assignments: assignments
        ) == br)
        #expect(DictationLanguageManager.languageForChange(
            code: "pt-PT", model: apple, current: br, enabled: enabled, assignments: assignments
        ) == nil)
        #expect(DictationLanguageManager.languageForChange(
            code: "pt", model: v3, current: .english, enabled: enabled,
            assignments: [pt.id: apple.name, br.id: v3.name]
        ) == br)
    }
    #endif

    @Test func swedishUsesTheModelsActualLanguageCoverage() throws {
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        #expect(swedish.languageCode(for: try model("parakeet-tdt-0.6b-v3")) == "sv")
        #expect(swedish.languageCode(for: try model("ggml-large-v3")) == "sv")
        #expect(swedish.languageCode(for: try model("parakeet-tdt-0.6b-v2")) == nil)
        #expect(swedish.languageCode(for: try model("apple-speech")) == nil)
        #expect(TranscriptionLanguageSupport.validLanguageOrFallback(
            "sv", for: try model("parakeet-tdt-0.6b-v3")
        ) == "sv")
    }

    @Test func missingV3RemainsSwedishRecommendationDespiteOtherDownloads() throws {
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        let candidates = try [model("ggml-large-v3"), model("parakeet-tdt-0.6b-v2"), model("parakeet-tdt-0.6b-v3")]
        let ready: Set<String> = ["ggml-large-v3", "parakeet-tdt-0.6b-v2"]
        let selected = try #require(swedish.resolveModel(from: candidates, selectedName: nil, readyModelNames: ready))
        #expect(selected.name == "parakeet-tdt-0.6b-v3")
        #expect(!ready.contains(selected.name))

        let afterDownload = ready.union(["parakeet-tdt-0.6b-v3"])
        #expect(swedish.resolveModel(from: candidates, selectedName: selected.name, readyModelNames: afterDownload)?.name == selected.name)
        #expect(afterDownload.contains(selected.name))
    }

    #if !SILOQUY_REDESIGN
    @Test func explicitCompatibleChoiceIsPreservedEvenIfRemovedFromDisk() throws {
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        let candidates = try [model("parakeet-tdt-0.6b-v3"), model("ggml-large-v3")]
        #expect(swedish.resolveModel(
            from: candidates, selectedName: "ggml-large-v3", readyModelNames: ["parakeet-tdt-0.6b-v3"]
        )?.name == "ggml-large-v3")
    }
    #endif

    @Test func incompatibleSavedModelCannotBecomeTheSwedishModel() throws {
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        let englishOnly = try model("parakeet-tdt-0.6b-v2")
        let v3 = try model("parakeet-tdt-0.6b-v3")
        #expect(swedish.resolveModel(
            from: [englishOnly, v3], selectedName: englishOnly.name, readyModelNames: [englishOnly.name]
        )?.name == v3.name)
        #expect(swedish.resolveModel(
            from: [englishOnly], selectedName: englishOnly.name, readyModelNames: [englishOnly.name]
        ) == nil)
    }

    @Test func englishKeepsV2WhenV3IsAlsoAvailable() throws {
        let v2 = try model("parakeet-tdt-0.6b-v2")
        let v3 = try model("parakeet-tdt-0.6b-v3")
        #expect(DictationLanguage.english.resolveModel(
            from: [v3, v2], selectedName: nil, readyModelNames: [v2.name, v3.name]
        )?.name == v2.name)
    }

    @Test func russianRecommendsV3AndSupportsMultilingualWhisper() throws {
        let russian = try #require(DictationLanguage.named("ru-RU"))
        let v2 = try model("parakeet-tdt-0.6b-v2")
        let v3 = try model("parakeet-tdt-0.6b-v3")
        let whisper = try model("ggml-large-v3-turbo")
        let models = [v2, whisper, v3]

        #expect(russian.languageCode(for: v3) == "ru")
        #expect(russian.languageCode(for: whisper) == "ru")
        #expect(russian.languageCode(for: v2) == nil)
        #expect(TranscriptionLanguageSupport.validLanguageOrFallback("ru", for: v3) == "ru")
        #expect(russian.resolveModel(
            from: models, selectedName: nil, readyModelNames: [v2.name, whisper.name]
        )?.name == v3.name, "Recommend V3 even when it needs downloading")
        #if !SILOQUY_REDESIGN
        #expect(russian.resolveModel(
            from: models, selectedName: whisper.name, readyModelNames: [v3.name]
        )?.name == whisper.name, "Preserve an explicit compatible choice")
        #endif
    }

    @Test func russianAndUkrainianV3AvoidScriptFiltering() throws {
        let russian = try #require(DictationLanguage.named("ru-RU"))
        let ukrainian = try #require(DictationLanguage.named("uk-UA"))
        let v3 = try model("parakeet-tdt-0.6b-v3")
        let russianCode = try #require(russian.languageCode(for: v3))
        let ukrainianCode = try #require(ukrainian.languageCode(for: v3))

        #expect(FluidAudioTranscriptionService.languageHint(from: russianCode, model: v3) == nil)
        #expect(FluidAudioTranscriptionService.languageHint(from: ukrainianCode, model: v3) == nil)
        #expect(FluidAudioTranscriptionService.languageHint(from: "pl", model: v3) == .polish)
    }

    @Test func russianUsesLocalizedCleanupAndGeneratesATranslationTile() throws {
        let russian = try #require(DictationLanguage.named("ru-RU"))
        let prompt = CustomPrompt.translation(to: russian)

        #expect(russian.nativeName == "Русский")
        #expect(russian.cleanUpPrompt == LocalizedEnhancementPrompts.russian)
        #expect(prompt.title == "To Russian")
        #expect(prompt.targetLanguage == "ru-RU")
        #expect(prompt.promptText == TranslationPrompt.text(for: "Russian"))
        #expect(prompt.id == russian.translationPromptID)
    }

    @Test(arguments: ["af-ZA", "uk-UA"])
    func newLanguagesRecommendMultilingualWhisper(_ id: String) throws {
        let language = try #require(DictationLanguage.named(id))
        let recommended = try model("ggml-large-v3-turbo-q5_0")
        let englishOnly = try model("ggml-base.en")
        let alternative = try model("ggml-large-v3")
        let parakeet = try model("parakeet-tdt-0.6b-v3")
        let models = [englishOnly, parakeet, alternative, recommended]

        #expect(language.languageCode(for: recommended) == language.baseCode)
        #expect(language.languageCode(for: englishOnly) == nil)
        #expect(language.languageCode(for: parakeet) == (id == "uk-UA" ? "uk" : nil))
        #expect(language.resolveModel(
            from: models, selectedName: nil, readyModelNames: [parakeet.name, alternative.name]
        )?.name == recommended.name)
        #if !SILOQUY_REDESIGN
        #expect(language.resolveModel(
            from: models, selectedName: alternative.name, readyModelNames: [recommended.name]
        )?.name == alternative.name)
        #endif
    }

    @Test(arguments: ["af-ZA", "uk-UA"])
    func newLanguagesUseLocalizedCleanupAndTranslation(_ id: String) throws {
        let language = try #require(DictationLanguage.named(id))
        let cleanup = id == "af-ZA" ? LocalizedEnhancementPrompts.afrikaans : LocalizedEnhancementPrompts.ukrainian
        let target = id == "af-ZA" ? "Afrikaans" : "Ukrainian"
        let prompt = CustomPrompt.translation(to: language)

        #expect(LocalizedEnhancementPrompts.systemPrompt(for: language) == cleanup)
        #expect(prompt.title == "To \(target)")
        #expect(prompt.targetLanguage == id)
        #expect(prompt.promptText == TranslationPrompt.text(for: target))
        #expect(prompt.id == language.translationPromptID)
    }

    @Test(arguments: [
        ("en-US", "af-ZA", "en"), ("af-ZA", "en-US", "af"),
        ("en-US", "uk-UA", "en"), ("uk-UA", "en-US", "uk"),
        ("en-US", "af-ZA", "en-AU"), ("en-US", "uk-UA", "en_US")
    ])
    func gemmaTranslationPromptNamesBothLanguages(_ route: (source: String, target: String, transcriptionCode: String)) throws {
        let source = try #require(DictationLanguage.named(route.source))
        let target = try #require(DictationLanguage.named(route.target))
        let prompt = try #require(TranslationPrompt.gemmaE4BText(
            from: source, to: target, transcriptionLanguageCode: route.transcriptionCode
        ))

        #expect(prompt.contains("from \(source.englishName) into \(target.translationPhrase)"))
        #expect(prompt.contains("Docs/Plan.md"))
        #expect(prompt.contains("git status"))
    }

    @Test(arguments: [("en-US", "ru-RU"), ("ru-RU", "en-US"), ("af-ZA", "uk-UA"), ("uk-UA", "pt-PT")])
    func otherLanguagePairsKeepTheirExistingTranslationPrompt(_ pair: (String, String)) throws {
        let source = try #require(DictationLanguage.named(pair.0))
        let target = try #require(DictationLanguage.named(pair.1))

        #expect(TranslationPrompt.gemmaE4BText(
            from: source, to: target, transcriptionLanguageCode: source.baseCode
        ) == nil)
    }

    @Test(arguments: ["ru", "auto", "en", "", nil] as [String?])
    func gemmaTranslationUsesGenericPromptWhenAfrikaansTileDoesNotMatchTranscription(_ code: String?) throws {
        let source = try #require(DictationLanguage.named("af-ZA"))
        #expect(TranslationPrompt.gemmaE4BText(
            from: source, to: .english, transcriptionLanguageCode: code
        ) == nil)
    }

    @Test func swedishHasItsOwnCleanupAndStableTranslationIdentity() throws {
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        #expect(swedish.nativeName == "Svenska")
        #expect(swedish.cleanUpPrompt == LocalizedEnhancementPrompts.swedish)
        #expect(swedish.cleanUpPrompt != nil)
        #expect(swedish.translationPhrase == "Swedish (as spoken in Sweden)")
        let ids = DictationLanguage.available.map(\.translationPromptID)
        #expect(Set(ids).count == ids.count)
    }

    #if !SILOQUY_REDESIGN
    @Test func legacyBackfillKeepsTheCurrentCompatibleModel() throws {
        let v2 = try model("parakeet-tdt-0.6b-v2")
        let whisper = try model("ggml-large-v3")
        #expect(DictationLanguage.english.resolveModel(
            from: [v2, whisper], selectedName: nil, readyModelNames: [v2.name, whisper.name],
            context: .existingLanguage(currentModelName: whisper.name)
        )?.name == whisper.name)
        #expect(DictationLanguage.english.resolveModel(
            from: [v2, whisper], selectedName: v2.name, readyModelNames: [whisper.name],
            context: .existingLanguage(currentModelName: whisper.name)
        )?.name == v2.name, "An explicit per-language assignment still wins")
    }

    @Test func legacyBackfillUsesAnInstalledFallbackWithoutACompatibleCurrentModel() throws {
        let v2 = try model("parakeet-tdt-0.6b-v2")
        let whisper = try model("ggml-large-v3")
        for currentName in [nil, "removed-model"] as [String?] {
            #expect(DictationLanguage.english.resolveModel(
                from: [v2, whisper], selectedName: nil, readyModelNames: [whisper.name],
                context: .existingLanguage(currentModelName: currentName)
            )?.name == whisper.name)
        }
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        let v3 = try model("parakeet-tdt-0.6b-v3")
        #expect(swedish.resolveModel(
            from: [v2, v3, whisper], selectedName: nil, readyModelNames: [v2.name, whisper.name],
            context: .existingLanguage(currentModelName: v2.name)
        )?.name == whisper.name, "Ignore an incompatible legacy model")
        #expect(swedish.resolveModel(
            from: [v3, whisper], selectedName: nil, readyModelNames: [whisper.name]
        )?.name == v3.name, "New Swedish still recommends V3")
    }
    #endif
}
