import AppKit
import Combine
import Foundation
import SwiftUI
import os

#if canImport(Speech)
import Speech
#endif

#if SILOQUY_REDESIGN
/// A choice made in setup can outlive its window. Keep it separate from the
/// working dictation language until the user activates a verified model.
enum PendingSetupLanguage {
    static let key = "setup.pendingLanguage"

    static func remember(_ language: DictationLanguage, in defaults: UserDefaults) {
        defaults.set(language.id, forKey: key)
    }

    static func resume(in defaults: UserDefaults, current: DictationLanguage,
                       supported: (DictationLanguage) -> Bool) -> DictationLanguage {
        guard let id = defaults.string(forKey: key),
              let language = DictationLanguage.named(id), supported(language) else { return current }
        return language
    }

    static func resolve(_ language: DictationLanguage, in defaults: UserDefaults) {
        if defaults.string(forKey: key) == language.id { defaults.removeObject(forKey: key) }
    }
}
#endif

/// Owns the languages you dictate in, the transcription model each one uses, and the
/// switch between them.
///
/// The language is the unit of choice and the model hangs off it. `SelectedLanguage`
/// and `CurrentTranscriptionModel` still exist — the rest of the app reads them
/// everywhere — but they are now *derived*, rewritten together on every switch, rather
/// than being the place the truth lives. Keeping them as the source of truth allowed
/// the incoherent state of an English-only transcriber pointed at a Portuguese locale.
@MainActor
final class DictationLanguageManager: ObservableObject {
    static let shared = DictationLanguageManager()

    private let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "DictationLanguage")
    private let enabledKey = "dictationLanguagesEnabled"
    private let modelsKey = "dictationLanguageModels"
    private let currentLanguageKey = "dictationLanguageCurrent"

    /// The languages offered for switching, in the order shown. English is always first
    /// and always present.
    @Published private(set) var enabled: [DictationLanguage] = []
    /// The language the next dictation will use.
    @Published private(set) var current: DictationLanguage = .english
    /// Which model transcribes each language, keyed by `DictationLanguage.id`.
    @Published private(set) var modelNameByLanguage: [String: String] = [:]
    /// Locales Apple can transcribe on this machine, or `nil` until the first check
    /// finishes. Empty on an OS too old for SpeechAnalyzer.
    @Published private(set) var appleSupportedLocales: Set<String>?
    /// Apple locales whose assets are actually on this Mac. "Apple Speech is
    /// downloaded" is not a fact — each locale ships its own asset, so readiness is a
    /// property of the language, not of the framework.
    @Published private(set) var installedAppleLocales: Set<String> = []
    /// Languages with a download in flight, so the row can show progress instead of
    /// offering the button again.
    @Published private(set) var downloadingLanguages: Set<String> = []
    /// Mirrors `TranscriptionModelManager.usableModelNames`, which owns the expensive
    /// computation and its invalidation. Held here so views observing this manager
    /// redraw when model availability changes.
    @Published private(set) var readyModelNames: Set<String> = []
    private var cancellables = Set<AnyCancellable>()
    private var appleLocaleRefreshGeneration = 0
    #if SILOQUY_REDESIGN
    private var lastAppliedAppleRefresh = 0
    private var preparationTask: Task<Void, Never>?
    @Published private(set) var isStoppingPreparation = false
    @Published private(set) var isPreparingOffline = false
    @Published private(set) var preparationIssue: String?
    @Published private(set) var preparingModelName: String?
    @Published private(set) var checkedAppleLocales = false
    /// Setup needs both answers. A window activation can finish its installed
    /// check while the initial supported-locale query is still running.
    var appleInventoryReady: Bool { checkedAppleLocales && appleSupportedLocales != nil }
    var initialAppleInventory: AnyPublisher<Void, Never> {
        Self.inventoryReady(checked: $checkedAppleLocales, supported: $appleSupportedLocales)
    }

    nonisolated static func inventoryReady(
        checked: some Publisher<Bool, Never>, supported: some Publisher<Set<String>?, Never>
    ) -> AnyPublisher<Void, Never> {
        checked.combineLatest(supported).first { $0 && $1 != nil }.map { _ in () }.eraseToAnyPublisher()
    }

    private let returningUser = DevUpgrade.isReturning()
    var recorderBusy: Bool {
        guard let recorderState else { return false }
        return recorderState.recordingState != .idle
    }
    var parakeet: FluidAudioModelManager? { modelManager?.fluidAudioModelManager }
    #endif

    /// Switching a language switches the transcription model, and that has to go through
    /// the engine rather than straight to `UserDefaults`: the engine also updates its
    /// in-memory model, tears down the previous one, and normalises the language code.
    private weak var engine: (any DictationModelProvider)?
    /// Consulted for `usableModels` — models actually downloaded, or authorised with an
    /// API key. Offering a model that cannot run would fail only once you had spoken.
    private weak var modelManager: TranscriptionModelManager?
    /// Consulted only to refuse a switch while the microphone is open.
    private weak var recorderState: (any RecorderStateProvider)?
    private var externalChangeObserver: NSObjectProtocol?

    private init() {
        enabled = loadEnabled()
        modelNameByLanguage = UserDefaults.standard.dictionary(forKey: modelsKey) as? [String: String] ?? [:]
        // Read our own key, not SelectedLanguage: that one holds whatever code the
        // chosen transcriber wants ("nl" for Parakeet, "pt-PT" for Apple), which is not
        // a DictationLanguage.id and so could never be resolved back. Falling back to it
        // keeps upgrades from an earlier build working.
        current = DictationLanguage.named(UserDefaults.standard.string(forKey: currentLanguageKey) ?? "")
            ?? DictationLanguage.named(UserDefaults.standard.string(forKey: "SelectedLanguage") ?? "")
            ?? .english
        Task {
            await loadAppleSupportedLocales()
            await refreshInstalledAppleLocales()
            await reconcileAppleReservations()
        }
    }

    func configure(engine: any DictationModelProvider, modelManager: TranscriptionModelManager) {
        self.engine = engine
        self.modelManager = modelManager
        self.recorderState = engine as? any RecorderStateProvider
        modelManager.refreshUsableModels()
        readyModelNames = modelManager.usableModelNames
        // Upgrade legacy assignments only after the installed models and the saved
        // global model have been restored by the caller.
        backfillMissingModels()

        // Push the restored language out before listening for anyone else's writes. At
        // launch `TranscriptionModelManager` normalises whatever `SelectedLanguage`
        // holds and posts a change; adopting that would overwrite the language we just
        // restored with the fallback it happened to pick.
        // Follow the owner rather than recomputing or listening on .AppSettingsDidChange,
        // which is posted by prompt selection and enhancement toggles — it fired the
        // Keychain walk on every ⌘1–⌘0 press during dictation, which is the cost this
        // was meant to remove.
        modelManager.$usableModelNames
            .removeDuplicates()
            .dropFirst() // The initial set is already loaded above.
            .sink { [weak self] names in
                guard let self else { return }
                self.readyModelNames = names
                #if SILOQUY_REDESIGN
                // The model manager publishes while rebuilding its catalogue.
                // Finish that refresh before restoring a newly downloaded model.
                Task { @MainActor [weak self] in self?.applyCurrentLanguage() }
                #endif
            }
            .store(in: &cancellables)

        applyCurrentLanguage()

        // `SelectedLanguage` has other writers — the menu-bar picker and
        // TranscriptionModelManager normalising the code after
        // a model change. Each left `current` stale, so the prompt, the recorder badge
        // and the menu-bar flag described a different language from the one being
        // transcribed. Adopting their change here fixes all three at once, rather than
        // teaching each writer about this manager.
        externalChangeObserver = NotificationCenter.default.addObserver(
            forName: .languageDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.adoptExternalLanguageChange() }
        }
    }

    /// Reconcile the restored engine with the language policy before the first recording.
    private func applyCurrentLanguage() {
        #if SILOQUY_REDESIGN
        guard let modelManager, let engine else { return }
        guard !recorderBusy, !AudioTranscriptionManager.shared.isProcessingAudio else { return }
        if !checkedAppleLocales, modelNameByLanguage[current.id] == DictationLanguage.appleNative { return }
        #endif
        let state = state(of: current)
        guard let model = state.selected, let code = current.languageCode(for: model) else {
            #if SILOQUY_REDESIGN
            modelManager.clearCurrentTranscriptionModel()
            #endif
            return
        }
        #if SILOQUY_REDESIGN
        // A missing asset must never leave an unrelated engine active.
        if !state.isReady {
            modelManager.clearCurrentTranscriptionModel()
        } else if engine.currentTranscriptionModel?.name != model.name ||
                  engine.currentTranscriptionModel?.provider != model.provider {
            engine.setDefaultTranscriptionModel(model)
        }
        #endif
        UserDefaults.standard.set(code, forKey: "SelectedLanguage")
        UserDefaults.standard.set(current.id, forKey: currentLanguageKey)
        logger.notice("Restored dictation language \(self.current.id, privacy: .public) as \(code, privacy: .public)")
    }

    /// Re-derive `current` from whatever another component just wrote.
    ///
    /// No-ops when the change came from `select()`, which sets `current` before posting.
    private func adoptExternalLanguageChange() {
        guard let code = UserDefaults.standard.string(forKey: "SelectedLanguage"),
              let model = engine?.currentTranscriptionModel else { return }

        #if SILOQUY_REDESIGN
        // A temporary local upgrade assignment can legitimately be outside
        // the fixed catalogue. Ignore our own change notification.
        if self.model(for: current)?.name == model.name, current.languageCode(for: model) == code { return }
        let match = Self.languageForChange(code: code, model: model, current: current,
                                           enabled: enabled, assignments: modelNameByLanguage,
                                           appleSupportedLocales: appleSupportedLocales)
        if match.flatMap({ self.model(for: $0)?.name }) != model.name {
            applyCurrentLanguage()
            return
        }
        #else
        let match = enabled.first { $0.languageCode(for: model) == code && $0.id == modelNameByLanguage.first(where: { $0.value == model.name })?.key }
            ?? enabled.first { $0.languageCode(for: model) == code }
        #endif
        guard let match, match != current else { return }

        current = match
        UserDefaults.standard.set(match.id, forKey: currentLanguageKey)
        logger.notice("Adopted external language change → \(match.id, privacy: .public)")
        NotificationCenter.default.post(name: .dictationLanguageDidChange, object: nil)
    }

    #if SILOQUY_REDESIGN
    /// Both Portuguese variants report "pt" on Parakeet. A notification from
    /// select() must keep the chosen region, even if both use the same model.
    static func languageForChange(
        code: String, model: any TranscriptionModel, current: DictationLanguage,
        enabled: [DictationLanguage], assignments: [String: String],
        appleSupportedLocales: Set<String>? = nil
    ) -> DictationLanguage? {
        let matches = enabled.filter {
            $0.allows(model, appleSupported: appleSupportedLocales?.contains($0.id) ?? true) &&
                $0.languageCode(for: model) == code
        }
        if matches.contains(current), assignments[current.id] == model.name { return current }
        return matches.first { assignments[$0.id] == model.name } ?? matches.first
    }
    #endif

    // MARK: - What this machine can actually transcribe

    /// Apple's locale coverage varies by OS version, so the candidate list in
    /// `DictationLanguage.available` is filtered against what is really there. Offering
    /// a language Apple cannot transcribe fails only once the user has stopped
    /// speaking — far too late to be a useful error.
    private func loadAppleSupportedLocales() async {
        #if SILOQUY_REDESIGN
        defer {
            // The OS may report a narrower list than the static catalogue.
            // Re-evaluate even saved assignments as soon as we know.
            backfillMissingModels()
            applyCurrentLanguage()
        }
        #endif
        guard #available(macOS 26, *) else {
            appleSupportedLocales = []
            return
        }

        #if canImport(Speech) && ENABLE_NATIVE_SPEECH_ANALYZER
        let identifiers = await Set(SpeechTranscriber.supportedLocales.map { $0.identifier(.bcp47) })
        appleSupportedLocales = identifiers
        logger.notice("Apple Speech can transcribe \(identifiers.count, privacy: .public) locales")
        #if !SILOQUY_REDESIGN
        backfillMissingModels()
        #endif
        #else
        appleSupportedLocales = []
        #endif
    }

    // MARK: - Models per language

    /// Include supported models that still need a download. A missing Parakeet
    /// installation must leave Portuguese available so setup can fetch it.
    func candidateModels(for language: DictationLanguage) -> [any TranscriptionModel] {
        guard let modelManager else { return [] }

        let available = modelManager.allAvailableModels.filter { model in
            guard modelManager.isAvailableOnCurrentOS(model) else { return false }

            // Until the OS check returns, trust the model's own table. Reporting
            // "unsupported" during that window would empty the picker at launch and,
            // worse, make the startup backfill resolve no model at all.
            if model.provider == .nativeApple, let supported = appleSupportedLocales {
                return supported.contains(language.id)
            }

            return true
        }
        return language.allowedModels(from: available)
    }

    func model(for language: DictationLanguage) -> (any TranscriptionModel)? {
        state(of: language).selected
    }

    func setModel(_ model: any TranscriptionModel, for language: DictationLanguage) {
        #if SILOQUY_REDESIGN
        guard candidateModels(for: language).contains(where: { $0.name == model.name && $0.provider == model.provider }) else {
            logger.error("Rejected model override for \(language.id, privacy: .public)")
            return
        }
        #else
        guard language.isSupported(by: model) else {
            logger.error("\(model.name, privacy: .public) cannot transcribe \(language.id, privacy: .public)")
            return
        }
        #endif
        modelNameByLanguage[language.id] = model.name
        UserDefaults.standard.set(modelNameByLanguage, forKey: modelsKey)
        logger.notice("\(language.id, privacy: .public) → \(model.name, privacy: .public)")

        // Changing the model of the language you are currently in has to take effect
        // now, not at the next switch.
        if language == current {
            select(language)
        }
    }

    /// A legacy preference stays on disk until preparation validates the
    /// replacement. Do not overwrite Apple assignments during locale discovery.
    private func backfillMissingModels() {
        guard modelManager != nil else { return }
        var assignments = modelNameByLanguage
        for language in enabled {
            #if SILOQUY_REDESIGN
            if returningUser {
                let saved = assignments[language.id] ?? (language == current ? engine?.currentTranscriptionModel?.name : nil)
                if let saved, let old = modelManager?.allAvailableModels.first(where: { $0.name == saved }),
                   language.isSupported(by: old) {
                    assignments[language.id] = saved
                    continue
                }
            }
            #else
            guard assignments[language.id] == nil else { continue }
            #endif
            let model = language.resolveModel(
                from: candidateModels(for: language),
                selectedName: nil,
                readyModelNames: readyModelNames,
                context: .existingLanguage(currentModelName:
                    language == current ? engine?.currentTranscriptionModel?.name : nil)
            )
            assignments[language.id] = model?.name
        }
        modelNameByLanguage = assignments
        UserDefaults.standard.set(modelNameByLanguage, forKey: modelsKey)
    }

    /// Whether this language can be transcribed here at all.
    func isTranscribable(_ language: DictationLanguage) -> Bool {
        !candidateModels(for: language).isEmpty
    }

    /// Whether dictating in this language would work right now.
    ///
    /// Distinct from `isTranscribable`: German is transcribable — Apple supports it and
    /// the framework is installed — but not *ready* until its asset is downloaded.
    /// Conflating the two is what let a language be selected and then fail at the one
    /// moment an error is useless, after you had already spoken.
    func isReady(_ language: DictationLanguage) -> Bool {
        state(of: language).isReady
    }

    /// The model this language needs but which is not installed, if that is what is
    /// standing in the way.
    func missingModel(for language: DictationLanguage) -> (any TranscriptionModel)? {
        state(of: language).missing
    }

    /// Everything a language row needs, resolved once.
    ///
    /// The row used to ask four separate questions that each re-derived the same two
    /// lists; this walks the models once and answers all of them.
    struct LanguageState {
        let candidates: [any TranscriptionModel]
        let usable: [any TranscriptionModel]
        let selected: (any TranscriptionModel)?
        let isReady: Bool
        let missing: (any TranscriptionModel)?
    }

    func state(of language: DictationLanguage) -> LanguageState {
        var candidates = candidateModels(for: language)
        var selected = language.resolveModel(
            from: candidates,
            selectedName: modelNameByLanguage[language.id],
            readyModelNames: readyModelNames
        )

        #if SILOQUY_REDESIGN
        if returningUser, let old = language.workingModel(
            named: modelNameByLanguage[language.id], in: modelManager?.allAvailableModels ?? [],
            ready: readyModelNames, installedAppleLocales: installedAppleLocales
        ), old.name != selected?.name, old.provider != .nativeApple || appleSupportedLocales?.contains(language.id) != false {
            // This is a temporary operating model, never a second picker choice.
            candidates = [old]
            selected = old
        }
        #endif
        let usable = candidates.filter { readyModelNames.contains($0.name) }
        guard let selected else {
            return LanguageState(candidates: candidates, usable: usable, selected: nil, isReady: false, missing: nil)
        }

        let installed = usable.contains { $0.name == selected.name }
        let ready = installed
            && (selected.provider != .nativeApple || installedAppleLocales.contains(language.id))
        return LanguageState(
            candidates: candidates,
            usable: usable,
            selected: selected,
            isReady: ready,
            missing: installed ? nil : selected
        )
    }

    func isDownloading(_ language: DictationLanguage) -> Bool {
        downloadingLanguages.contains(language.id)
    }

    #if SILOQUY_REDESIGN
    func refreshSpeechModels() {
        modelManager?.refreshUsableModels()
        applyCurrentLanguage()
    }

    func needsAppleCheck(for language: DictationLanguage) -> Bool {
        DevSpeechPreparation.needsAppleCheck(for: language, assigned: modelNameByLanguage[language.id])
    }

    func refreshSpeechModels(for language: DictationLanguage) async {
        if needsAppleCheck(for: language) {
            await refreshInstalledAppleLocales()
        } else {
            refreshSpeechModels()
        }
    }

    var offlinePreparation: [DevSpeechPreparation] {
        DevSpeechPreparation.plan(for: enabled,
            target: { self.candidateModels(for: $0).first },
            active: { self.modelNameByLanguage[$0.id] },
            ready: readyModelNames, installedAppleLocales: installedAppleLocales)
    }

    var needsOfflinePreparation: Bool { isPreparingOffline || !offlinePreparation.isEmpty }

    func prepareForOfflineUse(fluid: FluidAudioModelManager, whisper: WhisperModelManager) {
        guard !isPreparingOffline, !recorderBusy, !AudioTranscriptionManager.shared.isProcessingAudio else { return }
        isPreparingOffline = true
        preparationIssue = nil
        // Setup can outlive the upgrade sheet. Languages shares its progress
        // and can stop it even after the user dismisses that sheet.
        preparationTask = Task { await runPreparation(fluid: fluid, whisper: whisper) }
    }

    func cancelOfflinePreparation() {
        guard isPreparingOffline else { return }
        isStoppingPreparation = true
        preparationTask?.cancel()
    }

    private func runPreparation(fluid: FluidAudioModelManager, whisper: WhisperModelManager) async {
        defer {
            preparationTask = nil
            preparingModelName = nil
            isStoppingPreparation = false
            isPreparingOffline = false
            refreshSpeechModels()
        }
        guard !Task.isCancelled else { return }
        await refreshInstalledAppleLocales()
        guard !Task.isCancelled else { return }
        let plan = offlinePreparation
        do {
            try DevSpeechPreparation.checkSpace(
                for: DevSpeechPreparation.spaceNeeded(for: plan), at: whisper.modelsDirectory
            )
        } catch {
            preparationIssue = "Couldn’t reserve enough space. Check free storage and try again."
            return
        }
        for item in plan {
            guard !Task.isCancelled else { return }
            guard !recorderBusy, !AudioTranscriptionManager.shared.isProcessingAudio else {
                preparationIssue = "Finish dictating or processing audio, then try again."
                return
            }
            preparingModelName = item.model.name
            do {
                try await item.prepare(fluid: fluid, whisper: whisper, manager: self)
            } catch {
                guard !Task.isCancelled else { return }
                preparationIssue = "Couldn’t prepare \(item.names). \(error.localizedDescription)"
                return
            }
            guard !Task.isCancelled else { return }
            guard !recorderBusy, !AudioTranscriptionManager.shared.isProcessingAudio else {
                preparationIssue = "Finish dictating or processing audio, then try again."
                return
            }
            modelManager?.refreshUsableModels()
            guard readyModelNames.contains(item.model.name) else {
                preparationIssue = "Couldn’t verify \(item.names). Try again."
                return
            }
            // Commit the new model only after a real load. A failed or
            // interrupted download leaves the existing selection untouched.
            var assignments = modelNameByLanguage
            for language in item.languages where enabled.contains(language)
                && candidateModels(for: language).first?.name == item.model.name {
                assignments[language.id] = item.model.name
            }
            if assignments != modelNameByLanguage {
                modelNameByLanguage = assignments
                UserDefaults.standard.set(assignments, forKey: modelsKey)
            }
            applyCurrentLanguage()
            await reconcileAppleReservations()
        }
    }
    #endif

    /// Keep a reservation for every enabled Apple language.
    ///
    /// A reservation is what stops macOS reclaiming an installed locale, and up to
    /// `maximumReservedLocales` can be held. Releasing them all before claiming one —
    /// which is what the single-language code did — leaves every other language
    /// unreserved and eligible for eviction, so downloading Spanish silently uninstalls
    /// Portuguese. Reserve the set, not the latest one.
    /// - Parameter extraLocale: one more locale to keep reserved, for a download the
    ///   user has just asked for. An identifier rather than a `DictationLanguage`
    ///   because the menu bar's picker offers every locale Apple supports, not only
    ///   the ones you can set as a dictation language.
    func reconcileAppleReservations(includingLocale extraLocale: String? = nil) async {
        guard #available(macOS 26, *) else { return }
        #if canImport(Speech) && ENABLE_NATIVE_SPEECH_ANALYZER
        var wanted: [String] = enabled
            .filter { model(for: $0)?.provider == .nativeApple }
            .map(\.id)
        if let extraLocale {
            let normalized = Locale(identifier: extraLocale).identifier(.bcp47)
            if !wanted.contains(normalized) { wanted.insert(normalized, at: 0) }
        }

        // The active language first, so if there are more languages than slots the one
        // being used keeps its reservation. Partitioned rather than sorted: a predicate
        // of the form `lhs == current` reports x < x as true, which is not a strict weak
        // ordering — Swift leaves the result unspecified and can trap in debug builds.
        wanted = wanted.filter { $0 == current.id } + wanted.filter { $0 != current.id }
        #if SILOQUY_REDESIGN
        // Don't trade an installed locale for an active but missing one.
        // Until both OS checks finish, no reservation can be safely released.
        guard appleInventoryReady, modelManager != nil else { return }
        wanted = wanted.filter { installedAppleLocales.contains($0) }
            + wanted.filter { !installedAppleLocales.contains($0) }
        #endif
        let keep = Set(wanted.prefix(AssetInventory.maximumReservedLocales))

        let reserved = await AssetInventory.reservedLocales
        for locale in reserved where !keep.contains(locale.identifier(.bcp47)) {
            _ = await AssetInventory.release(reservedLocale: locale)
        }

        let stillReserved = Set(await AssetInventory.reservedLocales.map { $0.identifier(.bcp47) })
        for id in keep where !stillReserved.contains(id) {
            _ = try? await AssetInventory.reserve(locale: Locale(identifier: id))
        }

        logger.notice("Reserved Apple locales: \(keep.sorted().joined(separator: ", "), privacy: .public)")
        #endif
    }

    func refreshInstalledAppleLocales() async {
        #if SILOQUY_REDESIGN
        modelManager?.refreshUsableModels()
        #endif
        #if canImport(Speech) && ENABLE_NATIVE_SPEECH_ANALYZER
        if #available(macOS 26, *) {
            appleLocaleRefreshGeneration += 1
            let generation = appleLocaleRefreshGeneration
            let installed = await Set(SpeechTranscriber.installedLocales.map { $0.identifier(.bcp47) })
            // An earlier window refresh can finish after a newer download.
            #if SILOQUY_REDESIGN
            // Never discard a fresh preflight just because another check
            // started. Only a newer, completed result can supersede it.
            guard generation > lastAppliedAppleRefresh else { return }
            lastAppliedAppleRefresh = generation
            #else
            guard generation == appleLocaleRefreshGeneration else { return }
            #endif
            if installedAppleLocales != installed { installedAppleLocales = installed }
        }
        #endif
        #if SILOQUY_REDESIGN
        let firstCheck = !checkedAppleLocales
        if firstCheck { checkedAppleLocales = true }
        applyCurrentLanguage()
        if firstCheck { await reconcileAppleReservations() }
        #endif
    }

    /// Fetch the Apple asset for this language. Never started automatically: these are
    /// large, and a click on a language should not begin a download the user did not
    /// ask for.
    func download(_ language: DictationLanguage) async {
        guard #available(macOS 26, *) else { return }
        #if canImport(Speech) && ENABLE_NATIVE_SPEECH_ANALYZER
        guard !downloadingLanguages.contains(language.id) else { return }
        downloadingLanguages.insert(language.id)
        defer { downloadingLanguages.remove(language.id) }

        let locale = Locale(identifier: language.id)
        let transcriber = SpeechTranscriber(
            locale: locale,
            transcriptionOptions: [],
            reportingOptions: [],
            attributeOptions: []
        )

        do {
            await reconcileAppleReservations(includingLocale: language.id)

            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
            await refreshInstalledAppleLocales()
            logger.notice("Downloaded Apple asset for \(language.id, privacy: .public)")
        } catch {
            #if SILOQUY_REDESIGN
            guard !Task.isCancelled else { return }
            #endif
            logger.error("Download failed for \(language.id, privacy: .public): \(error.localizedDescription, privacy: .public)")
            NotificationManager.shared.showNotification(
                title: "Couldn't download \(language.nativeName): \(error.localizedDescription)",
                type: .error
            )
        }
        #endif
    }

    // MARK: - The enabled list

    private func loadEnabled() -> [DictationLanguage] {
        let ids = UserDefaults.standard.stringArray(forKey: enabledKey) ?? []
        let restored = ids.compactMap(DictationLanguage.named)
        // English is the floor: it is what the app falls back to, so it can never be
        // absent no matter what is in storage.
        return restored.contains(.english) ? restored : [.english] + restored
    }

    private func persistEnabled() {
        UserDefaults.standard.set(enabled.map(\.id), forKey: enabledKey)
    }

    #if SILOQUY_REDESIGN
    // A menu or removal confirmation can stay open while a shortcut starts
    // a session. Check again here before changing assignments or shortcuts.
    private func canEditLanguages() -> Bool {
        guard !recorderBusy, !AudioTranscriptionManager.shared.isProcessingAudio, !isPreparingOffline else {
            NotificationManager.shared.showNotification(
                title: "Finish dictation, transcription or offline setup before changing languages.", type: .warning
            )
            return false
        }
        return true
    }
    #endif

    func enable(_ language: DictationLanguage) {
        #if SILOQUY_REDESIGN
        guard canEditLanguages() else { return }
        #endif
        guard !enabled.contains(language) else { return }
        // New languages use their recommendation; startup migration uses readiness.
        if let model = model(for: language) {
            modelNameByLanguage[language.id] = model.name
        }
        enabled.append(language)
        persistEnabled()
        backfillMissingModels()
        NotificationCenter.default.post(name: .dictationLanguagesDidChange, object: nil)
        logger.notice("Enabled dictation language \(language.id, privacy: .public)")
        Task { await reconcileAppleReservations() }
    }

    func disable(_ language: DictationLanguage) {
        #if SILOQUY_REDESIGN
        guard canEditLanguages() else { return }
        #endif
        guard language.isRemovable else { return }
        #if SILOQUY_REDESIGN
        PendingSetupLanguage.resolve(language, in: .standard)
        #endif
        enabled.removeAll { $0 == language }
        modelNameByLanguage.removeValue(forKey: language.id)
        persistEnabled()
        UserDefaults.standard.set(modelNameByLanguage, forKey: modelsKey)
        ShortcutStore.setShortcut(nil, for: .dictationLanguage(language.id))
        // Don't leave the app set to a language you can no longer reach. Assign first:
        // select() has several guards that can refuse (mid-recording, model missing),
        // and refusing would otherwise strand `current` on a language that is no longer
        // in `enabled` — which then removes the reserved ⌘ slot and shifts every
        // translation key.
        if current == language {
            current = .english
            UserDefaults.standard.set(DictationLanguage.english.id, forKey: currentLanguageKey)
            #if SILOQUY_REDESIGN
            // The user can remove the active language without having the
            // English model downloaded. Do not keep its old engine around.
            if !isReady(.english) { applyCurrentLanguage() }
            #endif
            select(.english)
        }
        NotificationCenter.default.post(name: .dictationLanguagesDidChange, object: nil)
        logger.notice("Disabled dictation language \(language.id, privacy: .public)")
        Task { await reconcileAppleReservations() }
    }

    /// Languages not yet enabled that this machine can actually transcribe.
    ///
    /// An already-enabled language is never dropped from `enabled` even if it stops
    /// being transcribable — that would silently discard the user's shortcut. The row
    /// surfaces the problem instead; only the *offer* of a new broken language is
    /// withheld.
    var addable: [DictationLanguage] {
        DictationLanguage.available.filter { !enabled.contains($0) && isTranscribable($0) }
    }

    // MARK: - Switching

    /// Point the app at a language: its model and its language code, together.
    ///
    /// Called before recording. Switching mid-recording is not offered, because the
    /// engine is already capturing by then and the choice would silently not apply.
    func select(_ language: DictationLanguage) {
        #if SILOQUY_REDESIGN
        guard !isPreparingOffline else {
            NotificationManager.shared.showNotification(
                context: .recording,
                title: "Wait for offline setup to finish before switching languages.", type: .warning
            )
            return
        }
        if AudioTranscriptionManager.shared.isProcessingAudio {
            NotificationManager.shared.showNotification(
                context: .recording,
                title: "Finish transcribing files before switching languages.", type: .warning
            )
            return
        }
        #endif
        guard enabled.contains(language) else {
            logger.notice("Ignoring switch to \(language.id, privacy: .public) — not enabled")
            return
        }

        guard let engine else {
            logger.error("Cannot switch to \(language.id, privacy: .public) — no engine configured")
            return
        }

        // The transcriber is chosen when recording starts and cannot be swapped
        // underneath a live session. Letting the settings change anyway is worse than
        // refusing: the language would read as Portuguese while an English transcriber
        // kept running, so the live preview would show one language being mangled into
        // another with nothing to explain why.
        if let state = recorderState?.recordingState, state != .idle {
            logger.notice("Refusing switch to \(language.id, privacy: .public) — recorder is \(String(describing: state), privacy: .public)")
            NotificationManager.shared.showNotification(
                context: .recording,
                title: "Finish or cancel this dictation before switching to \(language.nativeName)",
                type: .warning
            )
            return
        }

        guard let model = model(for: language) else {
            logger.error("No usable model for \(language.id, privacy: .public)")
            return
        }

        // Refuse rather than let the failure surface after a whole dictation. The row
        // says the same thing, but a shortcut can be pressed from anywhere.
        guard isReady(language) else {
            logger.notice("Refusing switch to \(language.id, privacy: .public) — asset not downloaded")
            NotificationManager.shared.showNotification(
                context: .recording,
                title: "Download \(language.nativeName) before dictating in it",
                type: .warning
            )
            return
        }

        guard let code = language.languageCode(for: model) else {
            logger.error("\(model.name, privacy: .public) cannot transcribe \(language.id, privacy: .public)")
            return
        }

        // Order matters. Setting the model normalises `SelectedLanguage` to whatever
        // that model accepts, so our own code has to be written afterwards or it is
        // immediately overwritten by the fallback.
        engine.setDefaultTranscriptionModel(model)
        UserDefaults.standard.set(code, forKey: "SelectedLanguage")
        UserDefaults.standard.set(language.id, forKey: currentLanguageKey)
        current = language
        #if SILOQUY_REDESIGN
        PendingSetupLanguage.resolve(language, in: .standard)
        #endif

        // The model that was loaded is not necessarily the one about to be used.
        Task { await engine.cleanupModelResources() }

        // `.languageDidChange` is the existing signal the rest of the app listens to;
        // the model switch above posts one carrying the fallback code, so this one has
        // to follow to leave listeners on the language actually chosen.
        NotificationCenter.default.post(name: .languageDidChange, object: nil)
        NotificationCenter.default.post(name: .dictationLanguageDidChange, object: nil)

        // Only worth a flash when there is a choice to be ambiguous about — but then
        // always, whatever has focus. Suppressing it while Siloquy was in front assumed
        // you could see the change in the app; that only holds on the Dictation Models
        // section, and everywhere else — Dashboard, History, AI Enhancement — shows no
        // language state at all, so the switch happened silently (#54). The HUD is a
        // non-activating panel, so it cannot take focus from the window underneath.
        if enabled.count > 1 {
            DictationLanguageHUD.shared.show(language)
        }

        logger.notice("Dictation language → \(language.id, privacy: .public) as \(code, privacy: .public) via \(model.name, privacy: .public)")
    }

    func select(id: String) {
        guard let language = DictationLanguage.named(id) else { return }
        select(language)
    }

    /// True when the app is set to dictate in something other than English — used to
    /// suppress the English-specific parts of the enhancement prompt, which would
    /// otherwise instruct the model to apply English spelling rules to another language.
    var isNonEnglish: Bool { current != .english }
}

extension Notification.Name {
    /// The active language changed — the recorder and prompt resolution follow this.
    static let dictationLanguageDidChange = Notification.Name("dictationLanguageDidChange")
    /// The set of enabled languages changed — shortcut monitoring follows this.
    static let dictationLanguagesDidChange = Notification.Name("dictationLanguagesDidChange")
}
