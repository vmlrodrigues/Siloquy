#if SILOQUY_REDESIGN
import Foundation

/// These are the optional replacements the app knows how to install. A model
/// that isn't present (or doesn't match a known earlier file) is never offered.
enum ModelUpdate: String, CaseIterable, Identifiable, Hashable {
    case gemma, parakeet
    var id: String { rawValue }

    var title: String {
        switch self {
        case .gemma: GemmaService.e4b.displayName
        case .parakeet: "Parakeet V3"
        }
    }

    var revision: String {
        switch self {
        case .gemma: GemmaService.e4b.downloadSHA256 ?? GemmaService.e4b.filename
        case .parakeet: FluidAudioModelManager.multilingualRevisionID
        }
    }

    var bytes: Int64 {
        switch self {
        case .gemma: GemmaService.e4b.fileSizeBytes
        case .parakeet: ParakeetRevision.multilingualInt8.bytes
        }
    }

    var size: String { LocalModel.formattedSize(bytes) }

    static var speechModels: [FluidAudioModel] {
        TranscriptionModelRegistry.appModels.compactMap { $0 as? FluidAudioModel }
    }

    static var multilingual: FluidAudioModel? {
        speechModels.first { $0.name == DictationLanguage.parakeetV3 }
    }

    // The language manager can keep a working legacy assignment during
    // migration. The recommended model alone doesn't say who uses V3.
    struct SpeechUsage {
        let languages: [String]
        let englishUsesV2: Bool

        init(enabled: [DictationLanguage], selected: (DictationLanguage) -> String?) {
            var names: [String] = []
            var englishOnV2 = false
            for language in enabled {
                guard let model = selected(language) else { continue }
                if model == DictationLanguage.parakeetV3 {
                    names.append(language.englishName)
                } else if language == .english, model == "parakeet-tdt-0.6b-v2" {
                    englishOnV2 = true
                }
            }
            languages = names
            englishUsesV2 = englishOnV2
        }

        @MainActor init(_ manager: DictationLanguageManager) {
            self.init(enabled: manager.enabled) { manager.model(for: $0)?.name }
        }

        var detail: String {
            guard !languages.isEmpty else { return "None of your enabled languages currently use V3." }
            let names = languages.formatted(.list(type: .and).locale(Locale(identifier: "en")))
            return "Updates dictation in \(names)." + (englishUsesV2 ? " English uses V2." : "")
        }
    }

    @MainActor
    static func parakeetInUse(_ languages: DictationLanguageManager) -> Bool {
        languages.enabled.contains { languages.model(for: $0)?.name == DictationLanguage.parakeetV3 }
    }

    enum Phase: Equatable {
        case available, warmingUp, downloading(Double), waiting, verifying, installed, unavailable
        case checking, checkFailed, needsRepair
        case failed(String)

        var inProgress: Bool {
            switch self {
            case .downloading, .waiting, .verifying: true
            default: false
            }
        }

        var canStart: Bool {
            switch self {
            case .available, .failed: true
            default: false
            }
        }

        var isPending: Bool { canStart || inProgress || self == .warmingUp }

        func appearsOnHome(inUse: Bool) -> Bool { isPending && (inUse || inProgress) }

        var requiresAttention: Bool { self == .checkFailed || self == .needsRepair || self == .unavailable }

        var progress: Double? {
            guard case .downloading(let fraction) = self else { return nil }
            return fraction.isFinite ? max(0, min(1, fraction)) : 0
        }
    }

    func homeStatus(_ phase: Phase) -> String {
        if let progress = phase.progress { return "\(title) \(Int(progress * 100))%" }
        switch phase {
        case .waiting: return "\(title) waiting to install"
        case .verifying: return "Checking \(title)…"
        case .failed: return "\(title) update failed"
        case .warmingUp: return "Loading \(title)…"
        default: return title
        }
    }

    var settingsName: String {
        switch self {
        case .gemma: "Writing tools"
        case .parakeet: "Languages"
        }
    }

    @MainActor
    func phase(gemma: GemmaService, fluid: FluidAudioModelManager) -> Phase {
        switch self {
        case .gemma:
            let state = gemma.downloadStates[GemmaService.e4b.id]
            if gemma.isUpdatingModel {
                if gemma.waitingForIdle { return .waiting }
                if gemma.isCheckingDownload { return .verifying }
                if case .downloading(let fraction) = state { return .downloading(fraction) }
            }
            if case .error = gemma.engineState, gemma.isModelDownloaded { return .needsRepair }
            guard !gemma.needsSetup else { return .unavailable }
            if gemma.updateCheckFailed { return .checkFailed }
            guard gemma.updateAvailable else {
                return gemma.didInstallUpdate ? .installed : .unavailable
            }
            if gemma.engineState == .initializing { return .warmingUp }
            if case .error(let error) = state { return .failed(error) }
            return .available
        case .parakeet:
            guard let model = Self.multilingual else { return .unavailable }
            if fluid.needsRepair(model) { return .needsRepair }
            let status = fluid.revisionStatus(for: model)
            if status.isChecking { return .checking }
            if status.isWaitingForIdle { return .waiting }
            if status.isUpdating { return status.progress.map(Phase.downloading) ?? .verifying }
            if status.installedRevision == status.latestRevision { return .installed }
            guard status.updateAvailable else { return status.error == nil ? .unavailable : .checkFailed }
            if case let error? = status.error { return .failed(error) }
            return .available
        }
    }

    @MainActor
    static func pending(gemma: GemmaService, fluid: FluidAudioModelManager, speechInUse: Bool = true) -> [Self] {
        allCases.filter { model in
            let phase = model.phase(gemma: gemma, fluid: fluid)
            // Keep an explicitly started transfer reachable even if the
            // user removes its last language while downloading.
            return phase.appearsOnHome(inUse: model != .parakeet || speechInUse)
        }
    }

    @MainActor
    static func manualResults(gemma: GemmaService, fluid: FluidAudioModelManager) -> [Self] {
        allCases.filter { model in
            let phase = model.phase(gemma: gemma, fluid: fluid)
            return phase.isPending || phase == .checkFailed || phase == .needsRepair || phase == .checking
        }
    }

    @MainActor
    func check(gemma: GemmaService, fluid: FluidAudioModelManager, retry: Bool = true) async {
        switch self {
        case .gemma: await gemma.checkForModelUpdate(retry: retry)
        case .parakeet:
            if let model = Self.multilingual { await fluid.checkRevision(for: model, retry: retry) }
            if !Task.isCancelled { fluid.refreshRevisionEntries() }
        }
    }
}

/// Announce a catalogue revision once, even across unrelated app upgrades.
/// An interrupted scan, a hidden window or a preview doesn't count as a view.
enum ModelUpdateNotice {
    private static let key = "ModelUpdateNotice.seen"

    static func registerInstall(in defaults: UserDefaults, returning: Bool) {
        guard !returning, defaults.object(forKey: key) == nil else { return }
        acknowledge(ModelUpdate.allCases, in: defaults)
    }

    static func unseen(_ offers: [ModelUpdate], in defaults: UserDefaults) -> Bool {
        let seen = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        return offers.contains { seen[$0.id] != $0.revision }
    }

    static func acknowledge(_ offers: [ModelUpdate], in defaults: UserDefaults) {
        var seen = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        for model in offers { seen[model.id] = model.revision }
        defaults.set(seen, forKey: key)
    }

    static func shouldPresent(_ offers: [ModelUpdate], in defaults: UserDefaults,
                              idle: Bool, onHome: Bool, presentingSheet: Bool) -> Bool {
        idle && onHome && !presentingSheet && unseen(offers, in: defaults)
    }

    @MainActor
    static func check(gemma: GemmaService, fluid: FluidAudioModelManager) async {
        // V2 has no update target. Don't read its entire encoder on launch.
        for model in ModelUpdate.allCases {
            if Task.isCancelled { return }
            await model.check(gemma: gemma, fluid: fluid, retry: false)
        }
    }
}
#endif
