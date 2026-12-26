import Foundation

/// A language you dictate *in* — as opposed to a language you translate *into*.
///
/// The distinction matters because they need opposite things. Translating into
/// Portuguese only changes the enhancement prompt; the microphone is still listening
/// to English. Dictating *in* Portuguese has to change the transcriber itself, and it
/// has to happen before recording starts, because by then the engine is already
/// running.
///
/// The language is therefore the unit the user chooses, and the transcription model
/// hangs off it — not the other way round. A single global "default model" is a
/// half-truth the moment there is more than one language, because it only ever
/// describes whichever language happens to be active.
struct DictationLanguage: Identifiable, Codable, Hashable {
    /// Canonical identity, always in the fullest form the app knows ("en-US", "pt-PT").
    ///
    /// Deliberately *not* the code handed to a transcriber: models disagree about the
    /// form they want, so the code is resolved per model by `languageCode(for:)`.
    let id: String
    /// Endonym: what speakers of the language call it. A Portuguese speaker looking
    /// for their language scans for "Português", not "Portuguese".
    let nativeName: String
    /// English name, for the settings list when browsing languages you don't speak.
    let englishName: String
    /// Short English name for a prompt tile, which fits about ten characters per line
    /// over two lines. "Portuguese (Portugal)" truncates to "To Portugues…", losing the
    /// word that says where the text is going; the flag carries the variant instead.
    let tileName: String
    let flag: String
    /// Models to try, best first, when this language is enabled and has no model yet.
    ///
    /// Explicit rather than inferred, because the obvious inference is wrong: Apple
    /// matches "en-US" exactly while Parakeet only matches the base "en", so a rule
    /// preferring exact matches would quietly demote the model that measured best on
    /// English.
    let preferredModelNames: [String]
    /// The clean-up prompt for this language, written in it.
    ///
    /// Declared here rather than looked up in a side table so a new language cannot be
    /// added without deciding: the field has to be filled in at the point of
    /// definition. Omitting an entry from a separate map was not a compile error, and
    /// the language silently got the English prompt — the defect the in-language
    /// prompts exist to fix. `nil` means English, which uses the app's own default
    /// prompt and its English-variant appendix.
    let cleanUpPrompt: String?
    /// How to name this language *to the model* when translating into it — more
    /// specific than the endonym, because "Portuguese" alone lets the model drift to
    /// the Brazilian norm.
    let translationPhrase: String
    /// Fixed id for this language's generated translation prompt.
    ///
    /// Derived tiles still have to be selectable and rememberable like any other
    /// prompt, and a fresh UUID each launch would lose the selection every time.
    let translationPromptID: UUID

    /// English is the built-in default and cannot be removed — the app has to be able
    /// to fall back to something, and removing your only language would strand you.
    var isRemovable: Bool { id != DictationLanguage.english.id }

    var displayName: String { nativeName }

    /// The language part alone: "pt" for "pt-PT". Models that don't distinguish
    /// dialects use this form.
    var baseCode: String {
        String(id.prefix(while: { $0 != "-" }))
    }
}

extension DictationLanguage {

    /// The code `model` expects for this language, or `nil` if it cannot transcribe it.
    ///
    /// Transcribers disagree about language codes: Apple ships a per-dialect asset and
    /// wants "pt-PT", while multilingual Whisper and Parakeet V3 use base codes
    /// such as "pt". Handing a model the wrong form does not fail
    /// loudly — `TranscriptionModelManager` silently substitutes a fallback, and the
    /// first sign is a transcript in the wrong language.
    func languageCode(for model: any TranscriptionModel) -> String? {
        let supported = TranscriptionLanguageSupport.languages(for: model)

        if supported[id] != nil { return id }
        if supported[baseCode] != nil { return baseCode }

        // A few providers spell dialects with underscores ("en_us").
        let underscored = id.lowercased().replacingOccurrences(of: "-", with: "_")
        if supported[underscored] != nil { return underscored }

        return nil
    }

    func isSupported(by model: any TranscriptionModel) -> Bool {
        languageCode(for: model) != nil
    }

    /// The Dev workspace has a single speech model for each language.
    /// Only a missing OS capability can displace the first recommendation.
    var requiredModelName: String? {
        #if SILOQUY_REDESIGN
        preferredModelNames.first
        #else
        nil
        #endif
    }

    func allows(_ model: any TranscriptionModel, appleSupported: Bool = true) -> Bool {
        #if SILOQUY_REDESIGN
        // Imported cloud models can share a display name or identifier with a
        // local one. Never admit them to the on-device dictation path.
        guard model.provider == .nativeApple || model.provider == .fluidAudio || model.provider == .whisper,
              let requiredModelName else { return false }
        let target = requiredModelName == Self.appleNative && !appleSupported ? Self.parakeetV3 : requiredModelName
        guard model.name == target else { return false }
        #endif
        return isSupported(by: model)
    }

    /// Call with the OS-compatible catalogue, including models that have yet to
    /// download. Missing Apple assets should offer a download for that locale.
    func allowedModels(from candidates: [any TranscriptionModel]) -> [any TranscriptionModel] {
        #if SILOQUY_REDESIGN
        let appleSupported = candidates.contains { $0.provider == .nativeApple && isSupported(by: $0) }
        return candidates.filter { allows($0, appleSupported: appleSupported) }
        #else
        return candidates.filter { isSupported(by: $0) }
        #endif
    }

    enum ModelSelectionContext {
        case newLanguage
        case existingLanguage(currentModelName: String?)
    }

    /// Resolve the target model. During an upgrade the language manager can
    /// keep a previously installed local engine running until this one loads.
    func resolveModel(
        from candidates: [any TranscriptionModel],
        selectedName: String?,
        readyModelNames: Set<String>,
        context: ModelSelectionContext = .newLanguage
    ) -> (any TranscriptionModel)? {
        let compatible = allowedModels(from: candidates)
        #if SILOQUY_REDESIGN
        return compatible.first
        #else
        if let selectedName,
           let selected = compatible.first(where: { $0.name == selectedName }) {
            return selected
        }
        if case .existingLanguage(let currentModelName) = context {
            if let currentModelName,
               let current = compatible.first(where: { $0.name == currentModelName }) {
                return current
            }
            let ready = compatible.filter { readyModelNames.contains($0.name) }
            for name in preferredModelNames {
                if let model = ready.first(where: { $0.name == name }) { return model }
            }
            if let model = ready.first { return model }
        }
        for name in preferredModelNames {
            if let recommended = compatible.first(where: { $0.name == name }) {
                return recommended
            }
        }
        return compatible.first(where: { readyModelNames.contains($0.name) }) ?? compatible.first
        #endif
    }

    #if SILOQUY_REDESIGN
    /// Only a previously selected, compatible, installed local model qualifies.
    /// A matching name from an imported endpoint is never a local engine.
    func workingModel(
        named name: String?, in catalogue: [any TranscriptionModel],
        ready: Set<String>, installedAppleLocales: Set<String>
    ) -> (any TranscriptionModel)? {
        guard let name, ready.contains(name),
              let saved = catalogue.first(where: { $0.name == name }),
              let model = TranscriptionModelRegistry.builtInModel(matching: saved),
              isSupported(by: model),
              model.provider != .nativeApple || installedAppleLocales.contains(id) else { return nil }
        return model
    }
    #endif

    /// Another offered language shares this one's base code, so a model that only
    /// understands the base cannot tell them apart — "pt-PT" and "pt-BR" both become
    /// "pt". Where there is no sibling, dropping the region loses nothing worth saying.
    var variantSiblings: [DictationLanguage] {
        DictationLanguage.available.filter { $0.id != id && $0.baseCode == baseCode }
    }

    /// Parakeet v2 measured better on English than v3 did (v3 trades English accuracy
    /// for multilingual coverage), so English prefers the specialist model.
    static let english = DictationLanguage(
        id: "en-US",
        nativeName: "English",
        englishName: "English", tileName: "English",
        flag: "🇬🇧",
        preferredModelNames: ["parakeet-tdt-0.6b-v2", appleNative],
        cleanUpPrompt: nil,
        translationPhrase: "English",
        translationPromptID: UUID(uuidString: "00000000-0000-0000-0000-0000000000E1")!
    )

    /// `TranscriptionModel.name` for Apple's SpeechAnalyzer — the model's own name, not
    /// its provider ("Native Apple"), which is what `CurrentTranscriptionModel` stores.
    static let appleNative = "apple-speech"
    static let parakeetV3 = "parakeet-tdt-0.6b-v3"

    #if SILOQUY_REDESIGN
    private static let portugueseModel = parakeetV3
    #else
    private static let portugueseModel = appleNative
    #endif

    /// Languages the app knows how to name and flag. A *candidate* list, not a promise:
    /// what can actually be transcribed depends on the models installed, so
    /// `DictationLanguageManager` filters it at runtime.
    static let available: [DictationLanguage] = [
        english,
        DictationLanguage(id: "pt-PT", nativeName: "Português", englishName: "Portuguese (Portugal)", tileName: "Portuguese", flag: "🇵🇹", preferredModelNames: [portugueseModel], cleanUpPrompt: LocalizedEnhancementPrompts.portuguesePT, translationPhrase: "European Portuguese (as spoken in Portugal)", translationPromptID: UUID(uuidString: "00000000-0000-0000-0000-0000000000E2")!),
        DictationLanguage(id: "pt-BR", nativeName: "Português (Brasil)", englishName: "Portuguese (Brazil)", tileName: "Portuguese (BR)", flag: "🇧🇷", preferredModelNames: [portugueseModel], cleanUpPrompt: LocalizedEnhancementPrompts.portugueseBR, translationPhrase: "Brazilian Portuguese", translationPromptID: UUID(uuidString: "00000000-0000-0000-0000-0000000000E3")!),
        DictationLanguage(id: "es-ES", nativeName: "Español", englishName: "Spanish", tileName: "Spanish", flag: "🇪🇸", preferredModelNames: [appleNative], cleanUpPrompt: LocalizedEnhancementPrompts.spanishES, translationPhrase: "Spanish (as spoken in Spain)", translationPromptID: UUID(uuidString: "00000000-0000-0000-0000-0000000000E4")!),
        // Apple's current SpeechTranscriber coverage omits Dutch and Swedish. Both
        // use Parakeet v3, while English keeps the v2 specialist.
        DictationLanguage(id: "nl-NL", nativeName: "Nederlands", englishName: "Dutch", tileName: "Dutch", flag: "🇳🇱", preferredModelNames: [parakeetV3], cleanUpPrompt: LocalizedEnhancementPrompts.dutch, translationPhrase: "Dutch", translationPromptID: UUID(uuidString: "00000000-0000-0000-0000-0000000000E9")!),
        DictationLanguage(id: "sv-SE", nativeName: "Svenska", englishName: "Swedish", tileName: "Swedish", flag: "🇸🇪", preferredModelNames: [parakeetV3], cleanUpPrompt: LocalizedEnhancementPrompts.swedish, translationPhrase: "Swedish (as spoken in Sweden)", translationPromptID: UUID(uuidString: "00000000-0000-0000-0000-0000000000EA")!),
        DictationLanguage(
            id: "ru-RU", nativeName: "Русский", englishName: "Russian", tileName: "Russian", flag: "🇷🇺",
            preferredModelNames: [parakeetV3],
            cleanUpPrompt: LocalizedEnhancementPrompts.russian,
            translationPhrase: "Russian",
            translationPromptID: UUID(uuidString: "00000000-0000-0000-0000-0000000000EB")!
        ),
        DictationLanguage(
            id: "af-ZA", nativeName: "Afrikaans", englishName: "Afrikaans", tileName: "Afrikaans", flag: "🇿🇦",
            preferredModelNames: ["ggml-large-v3-turbo-q5_0"],
            cleanUpPrompt: LocalizedEnhancementPrompts.afrikaans,
            translationPhrase: "Afrikaans",
            translationPromptID: UUID(uuidString: "00000000-0000-0000-0000-0000000000EC")!
        ),
        DictationLanguage(
            id: "uk-UA", nativeName: "Українська", englishName: "Ukrainian", tileName: "Ukrainian", flag: "🇺🇦",
            preferredModelNames: ["ggml-large-v3-turbo-q5_0"],
            cleanUpPrompt: LocalizedEnhancementPrompts.ukrainian,
            translationPhrase: "Ukrainian",
            translationPromptID: UUID(uuidString: "00000000-0000-0000-0000-0000000000ED")!
        ),
        DictationLanguage(id: "fr-FR", nativeName: "Français", englishName: "French", tileName: "French", flag: "🇫🇷", preferredModelNames: [appleNative], cleanUpPrompt: LocalizedEnhancementPrompts.french, translationPhrase: "French", translationPromptID: UUID(uuidString: "00000000-0000-0000-0000-0000000000E6")!),
        DictationLanguage(id: "de-DE", nativeName: "Deutsch", englishName: "German", tileName: "German", flag: "🇩🇪", preferredModelNames: [appleNative], cleanUpPrompt: LocalizedEnhancementPrompts.german, translationPhrase: "German", translationPromptID: UUID(uuidString: "00000000-0000-0000-0000-0000000000E7")!),
        DictationLanguage(id: "it-IT", nativeName: "Italiano", englishName: "Italian", tileName: "Italian", flag: "🇮🇹", preferredModelNames: [appleNative], cleanUpPrompt: LocalizedEnhancementPrompts.italian, translationPhrase: "Italian", translationPromptID: UUID(uuidString: "00000000-0000-0000-0000-0000000000E8")!),
    ]

    static func named(_ id: String) -> DictationLanguage? {
        available.first { $0.id == id }
    }
}
