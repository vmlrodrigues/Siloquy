import Foundation
import SwiftData
import AppKit
import os
import LLMkit

@MainActor
protocol PromptLanguages: AnyObject {
    var current: DictationLanguage { get }
    var enabled: [DictationLanguage] { get }
}

extension DictationLanguageManager: PromptLanguages {}

@MainActor
class AIEnhancementService: ObservableObject {
    private let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "AIEnhancementService")
    private let defaults: UserDefaults
    private let languages: any PromptLanguages

    @Published var isEnhancementEnabled: Bool {
        didSet {
            #if !SILOQUY_REDESIGN
            defaults.set(isEnhancementEnabled, forKey: "isAIEnhancementEnabled")
            if isEnhancementEnabled && selectedPromptId == nil {
                selectedPromptId = customPrompts.first?.id
            }
            #endif
            NotificationCenter.default.post(name: .AppSettingsDidChange, object: nil)
            NotificationCenter.default.post(name: .enhancementToggleChanged, object: nil)
        }
    }

    /// When true, every new dictation starts with enhancement forced off and the user
    /// opts in per dictation. Persisted so it survives launches.
    @Published var resetEnhancementPerDictation: Bool {
        didSet {
            defaults.set(resetEnhancementPerDictation, forKey: "resetEnhancementPerDictation")
        }
    }

    #if SILOQUY_REDESIGN
    private nonisolated static let startsEnhancedKey = "startsEnhancedByDictationLanguage"
    private let retiredShortcutSlots: Int

    /// Preserve shortcut positions without loading saved instructions or
    /// trigger words, or rewriting the previous version's prompts.
    private struct LegacyPrompt: Decodable {
        let id: UUID
        let targetLanguage: String?
    }

    /// Older versions started enhanced only if the toggle was on *and* the
    /// next dictation wasn't going to reset it. Keep both legacy keys intact.
    nonisolated static func startsEnhanced(for language: DictationLanguage, defaults: UserDefaults = .standard) -> Bool {
        if let value = defaults.dictionary(forKey: startsEnhancedKey)?[language.id] as? Bool { return value }
        return defaults.bool(forKey: "isAIEnhancementEnabled") && !defaults.bool(forKey: "resetEnhancementPerDictation")
    }

    /// A removed destination is dormant. Keep the user's selection so adding
    /// it back restores translation, but never silently replace it with Refine.
    private func dormantTranslation(_ id: UUID?) -> Bool {
        guard let id else { return false }
        return DictationLanguage.available.contains {
            $0.translationPromptID == id && $0 != languages.current && !languages.enabled.contains($0)
        }
    }

    func sourcesTranslating(to destination: DictationLanguage) -> [DictationLanguage] {
        let map = defaults.dictionary(forKey: selectionByLanguageKey) as? [String: String] ?? [:]
        return languages.enabled.filter {
            $0 != destination && Self.startsEnhanced(for: $0, defaults: defaults)
                && map[$0.id].flatMap(UUID.init(uuidString:)) == destination.translationPromptID
        }
    }

    var startsEnhanced: Bool {
        get { !dormantTranslation(selectedPromptId) && Self.startsEnhanced(for: languages.current, defaults: defaults) }
        set {
            var map = defaults.dictionary(forKey: Self.startsEnhancedKey) ?? [:]
            map[languages.current.id] = newValue
            defaults.set(map, forKey: Self.startsEnhancedKey)
            DevUpgrade.rememberOutput(for: languages.current, prompt: selectedPromptId,
                                      enabled: newValue, in: defaults)
            // The live value may already match after a one-off shortcut.
            objectWillChange.send()
            applyPerDictationEnhancementDefault()
        }
    }

    func output(for state: RecordingState) -> CustomPrompt? {
        if state == .idle { return startsEnhanced ? activePrompt : nil }
        return isEnhancementEnabled ? livePrompt : nil
    }

    var writingModel: GemmaService { aiService.gemmaService }

    // A requested translation must never turn into an implicit instruction
    // to paste the source language. Keep the intent for stop-time recovery.
    var translationUnavailable: Bool {
        if case .error = writingModel.engineState { return true }
        return !isConfigured
    }

    /// A nil output means Original. Only idle selections change the default.
    func selectOutput(_ prompt: CustomPrompt?, for state: RecordingState) {
        if let prompt, !isAvailable(prompt) { return }
        switch state {
        case .idle:
            if let prompt { setActivePrompt(prompt) }
            startsEnhanced = prompt != nil
        case .recording:
            if let prompt { chooseLivePrompt(prompt) }
            else { isEnhancementEnabled = false }
        case .starting, .transcribing, .enhancing, .busy:
            break
        }
    }

    /// Option always re-enters Refine, even if a translation was saved or
    /// selected for this take. Two taps during startup can therefore change
    /// Translate → Original → Refine without ever showing an intermediate state.
    func toggleRecordingRefinement(taps: Int = 1) {
        guard taps > 0 else { return }
        let refine = taps.isMultiple(of: 2) ? isEnhancementEnabled : !isEnhancementEnabled
        selectOutput(refine ? PredefinedPrompts.refinePrompt() : nil, for: .recording)
    }

    /// The recorder can override Home for this recording only. Resolve the ID
    /// against the actions for the current language.
    @Published private(set) var livePromptID: UUID?

    var livePrompt: CustomPrompt? {
        guard let livePromptID else { return activePrompt }
        return promptSlots.first { $0?.id == livePromptID } ?? activePrompt
    }

    func chooseLivePrompt(_ prompt: CustomPrompt) {
        guard isAvailable(prompt) else { return }
        livePromptID = prompt.id
        isEnhancementEnabled = true
    }

    private func isAvailable(_ prompt: CustomPrompt) -> Bool {
        PredefinedPrompts.isBuiltIn(prompt) && promptSlots.contains { $0?.id == prompt.id }
    }

    /// A recorded language may have since been removed from the recorder.
    /// Even with just English enabled, a Swedish entry can be translated to it.
    func historyPrompts(for source: DictationLanguage) -> [CustomPrompt] {
        let destinations = languages.enabled.filter { $0.id != source.id }
        return [PredefinedPrompts.refinePrompt()]
            + destinations.map { CustomPrompt.translation(to: $0) }
    }
    #endif

    // Leave the original key untouched for people who go back to an older build.
    private static let promptsKey = "customPromptsV2"

    #if SILOQUY_REDESIGN
    @Published private(set) var selectedPromptId: UUID? {
        didSet { saveSelection() }
    }
    #else
    @Published var customPrompts: [CustomPrompt] {
        didSet {
            // The strip is derived from this. Without the rebuild, adding, editing or
            // deleting a prompt changed storage but not the tiles, their ⌘ keys, or the
            // text actually sent to the model.
            refreshPromptSlots()
            savePrompts()
        }
    }
    private func savePrompts() {
        if let encoded = try? JSONEncoder().encode(customPrompts) {
            defaults.set(encoded, forKey: Self.promptsKey)
        }
    }

    @Published var selectedPromptId: UUID? {
        didSet { saveSelection() }
    }
    #endif

    private func saveSelection() {
        defaults.set(selectedPromptId?.uuidString, forKey: "selectedPromptId")
        rememberSelectionForCurrentLanguage()
        NotificationCenter.default.post(name: .AppSettingsDidChange, object: nil)
        NotificationCenter.default.post(name: .promptSelectionChanged, object: nil)
    }

    @Published var englishVariant: EnglishVariant {
        didSet {
            defaults.set(englishVariant.rawValue, forKey: "englishVariant")
        }
    }

    /// Block observers are keyed by token; `removeObserver(self)` in deinit does not
    /// reach them.
    private var languageObservers: [NSObjectProtocol] = []

    var activePrompt: CustomPrompt? {
        guard let selectedPromptId else { return nil }
        #if SILOQUY_REDESIGN
        // A deliberate toggle may still use Refine while the default is Raw.
        if dormantTranslation(selectedPromptId) {
            return promptSlots.first { $0?.id == PredefinedPrompts.defaultPromptId } ?? nil
        }
        #endif
        return promptSlots.first { $0?.id == selectedPromptId } ?? nil
    }

    /// The prompts offered while dictating in the current language.
    ///
    /// Filtered, so ⌘1–⌘0 keep their meaning across a language switch: the tile in slot
    /// one is still "clean this up properly", now in the language being spoken. Muscle
    /// memory survives; content follows.
    ///
    /// Translation is filtered too, and inverts: translating into the language you are
    /// already speaking is a no-op, so that tile is hidden. Translation always means
    /// "out of the language I am speaking".
    /// Tiles in ⌘ order, with `nil` where a slot is reserved but has no tile.
    ///
    /// Every dictation language owns a permanent slot at the end of the strip, so ⌘5
    /// means the same destination wherever you are standing. The language you are
    /// currently speaking leaves its slot empty — closing the gap instead would shift
    /// every key below it, which is the failure this reservation exists to prevent, and
    /// drawing a dead tile there is the greyed-out tile it replaces.
    /// Stored, not computed. The recorder reads `activePrompt` on every audio-meter
    /// tick — about sixty times a second while you speak — and rebuilding this each
    /// time constructed a fresh translation prompt per language, each interpolating a
    /// few hundred characters, on the main actor during dictation. It changes only when
    /// the prompts or the language change, both of which are explicit events.
    @Published private(set) var promptSlots: [CustomPrompt?] = []

    #if SILOQUY_REDESIGN
    /// Settings keeps every action editable, even when its language isn't active.
    @Published private(set) var devShortcutPrompts: [CustomPrompt] = []
    #endif

    private func buildPromptSlots() -> [CustomPrompt?] {
        #if SILOQUY_REDESIGN
        // Leave gaps so the old ⌘-number shortcuts never change destinations.
        // A new profile starts with just Refine and the enabled languages.
        var slots: [CustomPrompt?] = [PredefinedPrompts.refinePrompt()]
        slots += Array(repeating: nil, count: retiredShortcutSlots)
        if languages.enabled.count > 1 {
            slots += languages.enabled.map { CustomPrompt.translation(to: $0) }
        }
        return slots
        #else
        let language = languages.current
        let languages = self.languages.enabled

        // The default writing action always occupies ⌘1, whatever the language.
        // Translation tiles are generated from the dictation languages, so a stored one
        // never belongs on the strip.
        let authoredAll = customPrompts.filter { $0.targetLanguage == nil }
        // Out-of-scope prompts hold their place as an empty slot rather than closing the
        // gap. Collapsing them made the authored block a different length per language,
        // which shifted every translation key below it — the exact failure the reserved
        // slots exist to prevent.
        let offered = authoredAll.map { $0.applies(to: language) ? $0 : nil }
        let authored: [CustomPrompt?] = (
            offered.filter { $0?.id == PredefinedPrompts.defaultPromptId }
            + offered.filter { $0?.id == PredefinedPrompts.assistantPromptId }
            + offered.filter { $0 == nil || ($0?.id != PredefinedPrompts.defaultPromptId && $0?.id != PredefinedPrompts.assistantPromptId) }
        )
        // With one language there is nowhere to translate to.
        guard languages.count > 1 else { return authored }

        let translations: [CustomPrompt?] = languages.map { destination in
            destination == language ? nil : CustomPrompt.translation(to: destination)
        }
        return authored + translations
        #endif
    }

    /// Drop a selection that no longer resolves, falling back to the default prompt.
    func validateSelection() {
        #if SILOQUY_REDESIGN
        if let livePromptID, !promptSlots.contains(where: { $0?.id == livePromptID }) {
            self.livePromptID = nil
        }
        if dormantTranslation(selectedPromptId) { return }
        #else
        guard isEnhancementEnabled else { return }
        #endif
        if selectedPromptId == nil || !allPrompts.contains(where: { $0.id == selectedPromptId }) {
            selectedPromptId = allPrompts.first(where: { $0.id == PredefinedPrompts.defaultPromptId })?.id
                ?? allPrompts.first?.id
        }
    }

    func refreshPromptSlots() {
        #if SILOQUY_REDESIGN
        let slots = buildPromptSlots()
        let prompts = slots.compactMap { $0 }
        if devShortcutPrompts != prompts { devShortcutPrompts = prompts }
        let language = languages.current
        let rebuilt = slots.map { prompt -> CustomPrompt? in
            guard let prompt, prompt.targetLanguage != language.id else { return nil }
            return prompt
        }
        #else
        let rebuilt = buildPromptSlots()
        let count = languages.enabled.count
        translationSlotStart = count > 1 ? max(0, rebuilt.count - count) : Int.max
        #endif
        // Compared by value. An edited prompt keeps its id by definition, so an
        // id-only check would drop every edit — including the one this rebuild exists
        // to propagate.
        if rebuilt != promptSlots { promptSlots = rebuilt }
        #if SILOQUY_REDESIGN
        if defaults === UserDefaults.standard {
            ShortcutStore.configureDevPrompts(slots, languages: languages.enabled)
        }
        #endif
    }

    #if !SILOQUY_REDESIGN
    /// Where the per-language translation slots begin. Anything before this index that
    /// is `nil` is a prompt scoped to another language; anything at or after it is the
    /// slot held by the language you are speaking.
    ///
    /// Stored alongside the strip rather than re-derived from the live language list:
    /// the list changes synchronously while the strip rebuilds a main-actor hop later,
    /// so a derived index disagreed with the array it indexed for at least one render —
    /// drawing an out-of-scope prompt's gap as a reserved tile, and going negative when
    /// the strip was shorter than the language count.
    @Published private(set) var translationSlotStart: Int = 0
    #endif

    /// The prompts actually offered right now, in ⌘ order, with reserved gaps removed.
    var allPrompts: [CustomPrompt] {
        promptSlots.compactMap { $0 }
    }

    private let selectionByLanguageKey = "selectedPromptByDictationLanguage"

    #if SILOQUY_REDESIGN
    private func migratePromptSelections() {
        let saved = defaults.dictionary(forKey: selectionByLanguageKey) as? [String: String] ?? [:]
        var map = DevUpgrade.previousSelections(saved, current: languages.current.id, selected: selectedPromptId)
        var starts = defaults.dictionary(forKey: Self.startsEnhancedKey) ?? [:]
        for (language, savedID) in map {
            let id = UUID(uuidString: savedID)
            if let id, PredefinedPrompts.isBuiltIn(id) { continue }
            // Assistant and the former local model already migrated to Refine.
            // Never silently run a different instruction for a custom default.
            if id.map(PredefinedPrompts.isRetired) != true {
                starts[language] = false
            }
            map[language] = PredefinedPrompts.defaultPromptId.uuidString
        }
        defaults.set(starts, forKey: Self.startsEnhancedKey)
        defaults.set(map, forKey: selectionByLanguageKey)
    }
    #endif

    private func rememberSelectionForCurrentLanguage() {
        guard let selectedPromptId else { return }
        var map = defaults.dictionary(forKey: selectionByLanguageKey) as? [String: String] ?? [:]
        map[languages.current.id] = selectedPromptId.uuidString
        defaults.set(map, forKey: selectionByLanguageKey)
    }

    /// Put the selection back where this language left it.
    ///
    /// Each language keeps its own choice, so switching to Portuguese and back to
    /// English returns you to the English prompt you were using rather than resetting.
    /// Falls back to the default when the remembered prompt no longer applies.
    func restoreSelectionForCurrentLanguage() {
        let language = languages.current
        let map = defaults.dictionary(forKey: selectionByLanguageKey) as? [String: String] ?? [:]

        #if SILOQUY_REDESIGN
        // A new language must never inherit another language's translation.
        let remembered = map[language.id].flatMap(UUID.init(uuidString:))
        let resolved = remembered.flatMap { id in
            dormantTranslation(id) || allPrompts.contains(where: { $0.id == id }) ? id : nil
        } ?? PredefinedPrompts.defaultPromptId
        if selectedPromptId != resolved || remembered != resolved { selectedPromptId = resolved }
        // Even an identical action can start in a different mode in this language.
        livePromptID = nil
        isEnhancementEnabled = startsEnhanced
        #else
        if let remembered = map[language.id].flatMap(UUID.init(uuidString:)),
           allPrompts.contains(where: { $0.id == remembered }) {
            if selectedPromptId != remembered { selectedPromptId = remembered }
            return
        }

        // Nothing remembered, or it belongs to another language now.
        if let current = selectedPromptId, allPrompts.contains(where: { $0.id == current }) {
            return
        }

        selectedPromptId = allPrompts.first(where: { $0.id == PredefinedPrompts.defaultPromptId })?.id
            ?? allPrompts.first?.id
        #endif
    }

    private let aiService: AIService
    private let customVocabularyService: CustomVocabularyService
    #if !SILOQUY_REDESIGN
    private var baseTimeout: TimeInterval {
        let stored = UserDefaults.standard.integer(forKey: "EnhancementTimeoutSeconds")
        return stored > 0 ? TimeInterval(stored) : 7
    }
    private let rateLimitInterval: TimeInterval = 1.0
    private var lastRequestTime: Date?
    #endif
    private let modelContext: ModelContext

    init(aiService: AIService = AIService(), modelContext: ModelContext, defaults: UserDefaults = .standard,
         languages: (any PromptLanguages)? = nil) {
        self.aiService = aiService
        self.modelContext = modelContext
        self.customVocabularyService = CustomVocabularyService.shared
        self.defaults = defaults
        let languageSource = languages ?? DictationLanguageManager.shared
        self.languages = languageSource

        self.resetEnhancementPerDictation = defaults.bool(forKey: "resetEnhancementPerDictation")
        #if SILOQUY_REDESIGN
        self.isEnhancementEnabled = Self.startsEnhanced(for: languageSource.current, defaults: defaults)
        #else
        self.isEnhancementEnabled = defaults.bool(forKey: "isAIEnhancementEnabled")
        #endif
        let savedVariant = defaults.string(forKey: "englishVariant") ?? ""
        self.englishVariant = EnglishVariant(rawValue: savedVariant) ?? .american
        let savedData = defaults.data(forKey: Self.promptsKey) ?? defaults.data(forKey: "customPrompts")
        #if SILOQUY_REDESIGN
        let saved = savedData.flatMap { try? JSONDecoder().decode([LegacyPrompt].self, from: $0) } ?? []
        let customIDs = Set(saved.compactMap { prompt -> UUID? in
            guard prompt.targetLanguage == nil, prompt.id != PredefinedPrompts.defaultPromptId,
                  !PredefinedPrompts.isRetired(prompt.id) else { return nil }
            return prompt.id
        })
        let reserveAssistant = defaults.bool(forKey: "reservedLegacyAssistantShortcut")
            || saved.contains { $0.id == PredefinedPrompts.assistantPromptId }
        self.retiredShortcutSlots = customIDs.count + (reserveAssistant ? 1 : 0)
        #else
        self.customPrompts = savedData.flatMap { try? JSONDecoder().decode([CustomPrompt].self, from: $0) } ?? []
        #endif
        // The global ID may belong to a different language or to 0.18.1.
        // Initialise the wrapper without firing saveSelection(), which would
        // overwrite the current language's choice before it can be restored.
        self._selectedPromptId = Published(initialValue: defaults.string(forKey: "selectedPromptId")
            .flatMap(UUID.init(uuidString:)))

        // Both signals matter now that the strip is stored: the active language decides
        // which slot is reserved, and the *set* of languages decides how many
        // translation tiles exist at all. Observing only the first left the strip stale
        // after adding or removing a language.
        for name in [Notification.Name.dictationLanguageDidChange, .dictationLanguagesDidChange] {
            languageObservers.append(NotificationCenter.default.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                #if SILOQUY_REDESIGN
                // The observer runs on the main queue. Finish the switch before
                // a shortcut or a new recording can consume the previous action.
                MainActor.assumeIsolated {
                    self?.refreshPromptSlots()
                    self?.restoreSelectionForCurrentLanguage()
                }
                #else
                Task { @MainActor in
                    self?.refreshPromptSlots()
                    self?.restoreSelectionForCurrentLanguage()
                }
                #endif
            })
        }

        #if !SILOQUY_REDESIGN
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAPIKeyChange),
            name: .aiProviderKeyChanged,
            object: nil
        )
        initializePredefinedPrompts()
        removeRetiredPrompts()
        removeStoredTranslationPrompts()
        // Property observers do not fire for assignments made during init, so build the
        // strip explicitly — after the cleanups, so it is not built from prompts that
        // are about to be deleted.
        refreshPromptSlots()
        // Only now is there a strip to validate against. Doing this earlier compared the
        // saved selection to an empty list, so it was discarded on every launch.
        validateSelection()
        #else
        refreshPromptSlots()
        migratePromptSelections()
        restoreSelectionForCurrentLanguage()
        #endif
    }

    /// Restore the default before any changes made for this recording.
    func applyPerDictationEnhancementDefault() {
        #if SILOQUY_REDESIGN
        livePromptID = nil
        if isEnhancementEnabled != startsEnhanced { isEnhancementEnabled = startsEnhanced }
        validateSelection()
        #else
        guard resetEnhancementPerDictation, isEnhancementEnabled else { return }
        isEnhancementEnabled = false
        #endif
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        languageObservers.forEach(NotificationCenter.default.removeObserver)
    }

    #if !SILOQUY_REDESIGN
    @objc private func handleAPIKeyChange() {
        DispatchQueue.main.async {
            self.objectWillChange.send()
            if !self.aiService.isAPIKeyValid {
                self.isEnhancementEnabled = false
            }
        }
    }
    #endif

    func getAIService() -> AIService? {
        return aiService
    }

    var isConfigured: Bool {
        #if SILOQUY_REDESIGN
        aiService.gemmaService.isModelDownloaded
        #else
        aiService.isAPIKeyValid
        #endif
    }

    #if SILOQUY_REDESIGN
    func warnIfEnhancementUnavailable(requested: Bool) {
        guard !isConfigured, requested else { return }
        NotificationManager.shared.showNotification(
            context: .recordingResult,
            title: "Kept your original wording. Download Gemma 4 E4B in Settings → Writing tools.",
            type: .warning,
            duration: 5
        )
    }
    #endif

    #if !SILOQUY_REDESIGN
    private func waitForRateLimit() async throws {
        if let lastRequest = lastRequestTime {
            let timeSinceLastRequest = Date().timeIntervalSince(lastRequest)
            if timeSinceLastRequest < rateLimitInterval {
                try await Task.sleep(nanoseconds: UInt64((rateLimitInterval - timeSinceLastRequest) * 1_000_000_000))
            }
        }
        lastRequestTime = Date()
    }

    #endif

    // The vocabulary and language are explicit preferences. Ambient text from
    // other applications must never be part of a dictation request.
    func getSystemMessage(transcriptionLanguageCode: String?, activePrompt: CustomPrompt?,
                          sourceLanguage: DictationLanguage? = nil) -> String {
        let dictationLanguage = sourceLanguage ?? languages.current
        #if SILOQUY_REDESIGN
        // A request may come from History or an in-flight retry. Resolve it
        // from the built-in identity and never use a saved instruction string.
        if let activePrompt, PredefinedPrompts.isBuiltIn(activePrompt),
           let id = activePrompt.targetLanguage, let target = DictationLanguage.named(id) {
            return TranslationPrompt.gemmaE4BText(from: dictationLanguage, to: target,
                                                 transcriptionLanguageCode: transcriptionLanguageCode)
                ?? TranslationPrompt.text(for: target.translationPhrase)
        }
        #endif
        let customVocabulary = customVocabularyService.getCustomVocabulary(from: modelContext)

        let customVocabularySection = if !customVocabulary.isEmpty {
            """


            The following are important vocabulary words, proper nouns, and technical terms. When these words or similar-sounding words appear in the <TRANSCRIPT>, ensure they are spelled EXACTLY as shown below:
            <CUSTOM_VOCABULARY>
            \(customVocabulary)
            </CUSTOM_VOCABULARY>
            """
        } else {
            ""
        }

        // When dictating in another language, the English-variant appendix is not just
        // irrelevant but actively wrong — "use Australian English spelling throughout"
        // is an instruction the model will try to honour on Portuguese text. Same
        // reasoning as the translation case below. In its place, name the language, so
        // the model does not quietly drift into English.
        let localizedPrompt = LocalizedEnhancementPrompts.systemPrompt(for: dictationLanguage)
        #if SILOQUY_REDESIGN
        let willUseLocalizedPrompt = localizedPrompt != nil
        #else
        // Whether the localised prompt will actually be sent, not merely whether one
        // exists. The two were decided separately, so a non-English dictation with the
        // custom prompt got an English prompt *and* no language
        // instruction — worse than either alone.
        let willUseLocalizedPrompt = localizedPrompt != nil
            && (activePrompt == nil
                || activePrompt?.id == PredefinedPrompts.defaultPromptId
                || activePrompt?.id == PredefinedPrompts.retiredLocalModelPromptId)
        #endif
        let languageSection: String
        if dictationLanguage != .english {
            // A language whose own prompt is being sent needs no hint appended: it is
            // already written in that language and states its own conventions.
            languageSection = willUseLocalizedPrompt ? "" :
                "\n\nLANGUAGE: The transcript is in \(dictationLanguage.englishName). "
                + "Reply in \(dictationLanguage.englishName) and never translate it. "
                + "Use that language's own conventions for numbers, currency, dates and times."
        } else {
            languageSection = englishVariant.promptInstruction.map {
                "\n\nLANGUAGE: \($0)"
            } ?? ""
        }

        let finalContextSection = customVocabularySection + languageSection

        #if SILOQUY_REDESIGN
        let refine = localizedPrompt ?? PredefinedPrompts.localModelPromptText(forModelID: GemmaService.currentSelectedModelID)
        return refine + finalContextSection
        #else
        // A Translation prompt (#25) replaces enhancement with "translate to X". The
        // custom-vocabulary and English-variant appendix would fight the target language
        // (e.g. appending "use Australian English spelling" while translating to Portuguese),
        // so translation only receives the translation instructions.
        if let activePrompt, let targetLanguageID = activePrompt.targetLanguage {
            if aiService.selectedProvider == .gemmaLocal,
               GemmaService.currentSelectedModelID == "gemma4-e4b",
               let targetLanguage = DictationLanguage.named(targetLanguageID),
               let prompt = TranslationPrompt.gemmaE4BText(
                   from: dictationLanguage,
                   to: targetLanguage,
                   transcriptionLanguageCode: transcriptionLanguageCode
               ) {
                return prompt
            }
            return activePrompt.promptText
        }

        // For the Local (On-device) provider, the default prompt is baked in per
        // model — the selected model silently gets the prompt that measured best
        // with it (#22). A user-created custom prompt still takes precedence.
        let usesDefaultPrompt = activePrompt == nil
            || activePrompt?.id == PredefinedPrompts.defaultPromptId
            || activePrompt?.id == PredefinedPrompts.retiredLocalModelPromptId
        // The clean-up prompt swaps with the language, so ⌘1 means "clean this up
        // properly" whatever you are speaking. Replaces the whole system message rather
        // than appending to it: the English wrapper carries English input/output
        // examples, and examples steer this model harder than instructions do, so
        // leaving them in place pulls the output back towards English.
        //
        // Ahead of the per-model default below, not after it: that default is an
        // English prompt tuned for the model, and the in-language prompts were measured
        // against this very model. The language is the stronger claim.
        if let localizedPrompt, usesDefaultPrompt {
            return localizedPrompt + finalContextSection
        }

        if aiService.selectedProvider == .gemmaLocal, usesDefaultPrompt {
            let modelID = GemmaService.currentSelectedModelID
            return PredefinedPrompts.localModelPromptText(forModelID: modelID) + finalContextSection
        }

        if let activePrompt = activePrompt {
            if activePrompt.id == PredefinedPrompts.assistantPromptId {
                return activePrompt.promptText + finalContextSection
            }
            return activePrompt.finalPromptText + finalContextSection
        } else {
            let defaultId = PredefinedPrompts.defaultPromptId
            // No force-unwrap: with the strip stored, every slot can legitimately be nil
            // (all prompts scoped to another language), and crashing here would land
            // after the user had already spoken.
            guard let defaultPrompt = allPrompts.first(where: { $0.id == defaultId }) ?? allPrompts.first else {
                return AIPrompts.customPromptTemplate.replacingOccurrences(of: "%@", with: "") + finalContextSection
            }
            return defaultPrompt.finalPromptText + finalContextSection
        }
        #endif
    }

    private func makeRequest(text: String, transcriptionLanguageCode: String?, prompt: CustomPrompt?,
                             sourceLanguage: DictationLanguage? = nil) async throws -> String {
        guard isConfigured else {
            throw EnhancementError.notConfigured
        }

        guard !text.isEmpty else {
            return ""
        }

        let formattedText = "\n<TRANSCRIPT>\n\(text)\n</TRANSCRIPT>"
        let systemMessage = getSystemMessage(transcriptionLanguageCode: transcriptionLanguageCode,
                                             activePrompt: prompt, sourceLanguage: sourceLanguage)

        #if SILOQUY_REDESIGN
        return try await requestGemma(formattedText, systemMessage: systemMessage)
        #else
        if aiService.selectedProvider == .ollama {
            do {
                let result = try await aiService.enhanceWithOllama(
                    text: formattedText,
                    systemPrompt: systemMessage,
                    timeout: baseTimeout
                )
                return AIEnhancementOutputFilter.filter(result)
            } catch {
                if let localError = error as? LocalAIError {
                    switch localError {
                    case .timeout:
                        throw EnhancementError.timeout
                    default:
                        throw EnhancementError.customError(localError.errorDescription ?? "An unknown Ollama error occurred.")
                    }
                } else {
                    throw EnhancementError.customError(error.localizedDescription)
                }
            }
        }

        if aiService.selectedProvider == .localCLI {
            do {
                let result = try await aiService.enhanceWithLocalCLI(systemPrompt: systemMessage, userPrompt: formattedText)
                return AIEnhancementOutputFilter.filter(result)
            } catch {
                if let localError = error as? LocalCLIError {
                    throw EnhancementError.customError(localError.errorDescription ?? "An unknown Local CLI error occurred.")
                } else {
                    throw EnhancementError.customError(error.localizedDescription)
                }
            }
        }
        if aiService.selectedProvider == .gemmaLocal {
            return try await requestGemma(formattedText, systemMessage: systemMessage)
        }

        try await waitForRateLimit()

        do {
            let result: String
            switch aiService.selectedProvider {
            case .anthropic:
                result = try await AnthropicLLMClient.chatCompletion(
                    apiKey: aiService.apiKey,
                    model: aiService.currentModel,
                    messages: [.user(formattedText)],
                    systemPrompt: systemMessage,
                    timeout: baseTimeout
                )
            default:
                guard let baseURL = URL(string: aiService.selectedProvider.baseURL) else {
                    throw EnhancementError.customError("\(aiService.selectedProvider.rawValue) has an invalid API endpoint URL. Please update it in AI settings.")
                }
                let temperature = aiService.currentModel.lowercased().hasPrefix("gpt-5") ? 1.0 : 0.3
                let reasoningEffort = ReasoningConfig.getReasoningParameter(
                    for: aiService.selectedProvider,
                    modelName: aiService.currentModel
                )
                let extraBody = ReasoningConfig.getExtraBodyParameters(
                    for: aiService.selectedProvider,
                    modelName: aiService.currentModel
                )
                result = try await OpenAILLMClient.chatCompletion(
                    baseURL: baseURL,
                    apiKey: aiService.apiKey,
                    model: aiService.currentModel,
                    messages: [.user(formattedText)],
                    systemPrompt: systemMessage,
                    temperature: temperature,
                    reasoningEffort: reasoningEffort,
                    extraBody: extraBody,
                    timeout: baseTimeout
                )
            }
            return AIEnhancementOutputFilter.filter(result.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch let error as LLMKitError {
            throw mapLLMKitError(error)
        } catch let error as EnhancementError {
            throw error
        } catch {
            throw EnhancementError.customError(error.localizedDescription)
        }
        #endif
    }

    private func requestGemma(_ formattedText: String, systemMessage: String) async throws -> String {
        do {
            #if SILOQUY_REDESIGN
            let result = try await aiService.enhanceWithGemma(text: formattedText, systemPrompt: systemMessage)
            #else
            let result = try await aiService.enhanceWithGemma(
                text: formattedText, systemPrompt: systemMessage, timeout: baseTimeout
            )
            #endif
            return AIEnhancementOutputFilter.filter(result)
        } catch {
            #if SILOQUY_REDESIGN
            if error is CancellationError { throw error }
            #endif
            if let gemmaError = error as? GemmaError {
                switch gemmaError {
                case .timeout:
                    throw EnhancementError.timeout
                #if SILOQUY_REDESIGN
                case .contextLimit:
                    throw WritingLimit.contextLimit
                #endif
                default:
                    throw EnhancementError.customError(gemmaError.errorDescription ?? "An unknown Gemma error occurred.")
                }
            } else {
                throw EnhancementError.customError(error.localizedDescription)
            }
        }
    }

    #if !SILOQUY_REDESIGN
    private func mapLLMKitError(_ error: LLMKitError) -> EnhancementError {
        switch error {
        case .missingAPIKey:
            return .notConfigured
        case .httpError(let statusCode, let message):
            if statusCode == 429 { return .rateLimitExceeded }
            if (500...599).contains(statusCode) { return .serverError }
            return .customError("HTTP \(statusCode): \(message)")
        case .noResultReturned:
            return .enhancementFailed
        case .networkError:
            return .networkError
        case .timeout:
            return .timeout
        case .invalidURL, .decodingError, .encodingError:
            return .customError(error.localizedDescription ?? "An unknown error occurred.")
        }
    }

    private var retryOnTimeout: Bool {
        UserDefaults.standard.bool(forKey: "EnhancementRetryOnTimeout")
    }

    private func makeRequestWithRetry(
        text: String,
        transcriptionLanguageCode: String?,
        prompt: CustomPrompt?,
        maxRetries: Int = 3,
        initialDelay: TimeInterval = 1.0
    ) async throws -> String {
        var retries = 0
        var currentDelay = initialDelay

        while retries < maxRetries {
            do {
                return try await makeRequest(text: text, transcriptionLanguageCode: transcriptionLanguageCode, prompt: prompt)
            } catch let error as EnhancementError {
                switch error {
                case .networkError, .serverError, .rateLimitExceeded:
                    retries += 1
                    if retries < maxRetries {
                        logger.warning("Request failed, retrying in \(currentDelay, privacy: .public)s... (Attempt \(retries, privacy: .public)/\(maxRetries, privacy: .public))")
                        try await Task.sleep(nanoseconds: UInt64(currentDelay * 1_000_000_000))
                        currentDelay *= 2
                    } else {
                        logger.error("Request failed after \(maxRetries, privacy: .public) retries.")
                        throw error
                    }
                case .timeout:
                    if retryOnTimeout {
                        retries += 1
                        if retries < maxRetries {
                            logger.warning("Request timed out, retrying immediately... (Attempt \(retries, privacy: .public)/\(maxRetries, privacy: .public))")
                        } else {
                            logger.error("Request timed out after \(maxRetries, privacy: .public) retries.")
                            throw error
                        }
                    } else {
                        logger.error("Request timed out, failing immediately (retry disabled).")
                        throw error
                    }
                default:
                    throw error
                }
            } catch {
                let nsError = error as NSError
                if nsError.domain == NSURLErrorDomain && [NSURLErrorNotConnectedToInternet, NSURLErrorTimedOut, NSURLErrorNetworkConnectionLost].contains(nsError.code) {
                    retries += 1
                    if retries < maxRetries {
                        logger.warning("Request failed with network error, retrying in \(currentDelay, privacy: .public)s... (Attempt \(retries, privacy: .public)/\(maxRetries, privacy: .public))")
                        try await Task.sleep(nanoseconds: UInt64(currentDelay * 1_000_000_000))
                        currentDelay *= 2
                    } else {
                        logger.error("Request failed after \(maxRetries, privacy: .public) retries with network error.")
                        throw EnhancementError.networkError
                    }
                } else {
                    throw error
                }
            }
        }

        throw EnhancementError.enhancementFailed
    }

    #endif

    /// Snapshot the action for this request. Files and history must not mutate
    /// the action or default used by the recorder, including across retries.
    func enhance(
        _ text: String, transcriptionLanguageCode: String? = nil, prompt: CustomPrompt? = nil,
        sourceLanguage: DictationLanguage? = nil
    ) async throws -> (String, TimeInterval, String?) {
        let startTime = Date()
        #if SILOQUY_REDESIGN
        let action = prompt ?? activePrompt
        if let action, !PredefinedPrompts.isBuiltIn(action) {
            throw EnhancementError.customError("This writing tool is no longer available.")
        }
        // Gemma already provides a length-aware time budget. Retrying a hung
        // generation three times would leave the user waiting for minutes.
        let result = try await makeRequest(text: text, transcriptionLanguageCode: transcriptionLanguageCode,
                                           prompt: action, sourceLanguage: sourceLanguage)
        try Task.checkCancellation()
        try WritingLimit.checkCompleteness(of: result, against: text)
        guard !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw EnhancementError.enhancementFailed
        }
        return (result, Date().timeIntervalSince(startTime), action?.devActionTitle ?? "Refine wording")
        #else
        let action = prompt ?? activePrompt
        let result = try await makeRequestWithRetry(
            text: text, transcriptionLanguageCode: transcriptionLanguageCode, prompt: action
        )
        return (result, Date().timeIntervalSince(startTime), action?.title)
        #endif
    }

    #if !SILOQUY_REDESIGN
    func addPrompt(title: String, promptText: String, icon: PromptIcon = "doc.text.fill", description: String? = nil, triggerWords: [String] = [], useSystemInstructions: Bool = true, dictationLanguage: String? = nil) {
        let newPrompt = CustomPrompt(title: title, promptText: promptText, icon: icon, description: description, isPredefined: false, triggerWords: triggerWords, useSystemInstructions: useSystemInstructions, dictationLanguage: dictationLanguage)
        customPrompts.append(newPrompt)
        if customPrompts.count == 1 {
            selectedPromptId = newPrompt.id
        }
    }

    func updatePrompt(_ prompt: CustomPrompt) {
        if let index = customPrompts.firstIndex(where: { $0.id == prompt.id }) {
            customPrompts[index] = prompt
        }
    }



    func deletePrompt(_ prompt: CustomPrompt) {
        customPrompts.removeAll { $0.id == prompt.id }
        if selectedPromptId == prompt.id {
            selectedPromptId = allPrompts.first?.id
        }
    }

    #endif

    func setActivePrompt(_ prompt: CustomPrompt) {
        #if SILOQUY_REDESIGN
        guard isAvailable(prompt) else { return }
        #endif
        selectedPromptId = prompt.id
    }

    #if !SILOQUY_REDESIGN
    /// Remove the retired "Local Model Default" prompt from existing installs (#48).
    ///
    /// `initializePredefinedPrompts` only ever appends, so dropping a prompt from the
    /// template list stops new installs seeing it but leaves it sitting in the stored
    /// list of everyone who already had it — still selectable, still occupying a
    /// ⌘-number slot. Anyone with it selected is moved to Default, which is what the
    /// on-device provider was already giving them.
    private func removeRetiredPrompts() {
        let retiredId = PredefinedPrompts.retiredLocalModelPromptId
        guard customPrompts.contains(where: { $0.id == retiredId }) else { return }

        if selectedPromptId == retiredId {
            selectedPromptId = PredefinedPrompts.defaultPromptId
        }
        customPrompts.removeAll { $0.id == retiredId }
        logger.notice("Removed the retired Local Model Default prompt (#48)")
    }

    /// Drop translation prompts stored by v0.13.x.
    ///
    /// Translation tiles are generated from your dictation languages now, so a stored
    /// one is dead weight: the strip does not show it, nothing can edit it, and it
    /// cannot be regenerated. `validateSelection` repoints the selection afterwards if
    /// it happened to point at one.
    private func removeStoredTranslationPrompts() {
        let count = customPrompts.count { $0.isTranslation }
        guard count > 0 else { return }
        customPrompts.removeAll { $0.isTranslation }
        logger.notice("Removed \(count, privacy: .public) stored translation prompt(s); translation tiles come from the dictation languages")
    }

    private func initializePredefinedPrompts() {
        let predefinedTemplates = PredefinedPrompts.createDefaultPrompts()

        for template in predefinedTemplates {
            if let existingIndex = customPrompts.firstIndex(where: { $0.id == template.id }) {
                var updatedPrompt = customPrompts[existingIndex]
                updatedPrompt = CustomPrompt(
                    id: updatedPrompt.id,
                    title: template.title,
                    promptText: template.promptText,
                    isActive: updatedPrompt.isActive,
                    icon: template.icon,
                    description: template.description,
                    isPredefined: true,
                    triggerWords: updatedPrompt.triggerWords,
                    useSystemInstructions: template.useSystemInstructions
                )
                customPrompts[existingIndex] = updatedPrompt
            } else {
                customPrompts.append(template)
            }
        }
    }
    #endif
}

#if SILOQUY_REDESIGN
/// Both writing tools should preserve the content. A model can finish normally
/// even when it has returned only the opening paragraphs of a long dictation.
enum WritingLimit: LocalizedError, Equatable {
    case contextLimit
    case incompleteOutput

    static func checkCompleteness(of result: String, against source: String) throws {
        // Leave ordinary dictations, edits and translations alone. Require an
        // extreme reduction in *both* measures so compound words or a change
        // of alphabet alone can't turn a valid translation into a failure.
        guard result.count * 4 < source.count else { return }
        let words = WordCounter.count(in: source)
        if words >= 600, WordCounter.count(in: result) * 4 < words {
            throw WritingLimit.incompleteOutput
        }
    }

    var advice: String {
        switch self {
        case .contextLimit: "Too long to process at once. Try shorter sections."
        case .incompleteOutput: "The result looks incomplete. Try shorter sections."
        }
    }

    var errorDescription: String? { advice }
}
#endif

enum EnhancementError: Error {
    case notConfigured
    case invalidResponse
    case enhancementFailed
    case networkError
    case serverError
    case rateLimitExceeded
    case timeout
    case customError(String)
}

extension EnhancementError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .notConfigured:
            #if SILOQUY_REDESIGN
            return "Download Gemma 4 E4B in Settings → Writing tools."
            #else
            return "AI provider not configured. Please check your API key."
            #endif
        case .invalidResponse:
            return "Invalid response from AI provider."
        case .enhancementFailed:
            return "AI enhancement failed to process the text."
        case .networkError:
            return "Network connection failed. Check your internet."
        case .serverError:
            return "The AI provider's server encountered an error. Please try again later."
        case .rateLimitExceeded:
            return "Rate limit exceeded. Please try again later."
        case .timeout:
            #if SILOQUY_REDESIGN
            return "Gemma took too long. Try again or use a shorter passage."
            #else
            return "Enhancement request timed out. Check your connection or increase the timeout duration."
            #endif
        case .customError(let message):
            return message
        }
    }
}
