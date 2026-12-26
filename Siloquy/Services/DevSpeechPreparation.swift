#if SILOQUY_REDESIGN
import Foundation
#if canImport(Speech)
import Speech
#endif

/// One download per local engine. Apple supplies a separate asset per locale.
struct DevSpeechPreparation: Identifiable {
    let model: any TranscriptionModel
    var languages: [DictationLanguage]
    let requiresDownload: Bool
    var id: String { model.provider == .nativeApple ? model.name + languages[0].id : model.name }
    var names: String { languages.map(\.nativeName).joined(separator: ", ") }

    /// A returning user may still be using Apple Speech until a replacement
    /// loads. macOS can reclaim those assets while the main window is closed.
    static func needsAppleCheck(for language: DictationLanguage, assigned: String?) -> Bool {
        language.requiredModelName == DictationLanguage.appleNative || assigned == DictationLanguage.appleNative
    }

    static func plan(for enabled: [DictationLanguage],
                     target: (DictationLanguage) -> (any TranscriptionModel)?,
                     active: (DictationLanguage) -> String?,
                     ready: Set<String>, installedAppleLocales: Set<String>) -> [Self] {
        var plan = [Self]()
        for language in enabled {
            guard let model = target(language) else { continue }
            let installed = ready.contains(model.name)
                && (model.provider != .nativeApple || installedAppleLocales.contains(language.id))
            guard !installed || active(language) != model.name else { continue }
            let item = Self(model: model, languages: [language], requiresDownload: !installed)
            if let index = plan.firstIndex(where: { $0.id == item.id }) {
                plan[index].languages.append(language)
            } else {
                plan.append(item)
            }
        }
        return plan
    }

    // The speech catalogue reports approximate sizes. Allow for temporary
    // copies while installing one at a time. Apple manages its own storage.
    var estimatedBytes: Int64 {
        guard requiresDownload else { return 0 }
        if let speech = model as? FluidAudioModel { return speech.name == DictationLanguage.parakeetV3 ? 494 << 20 : 474 << 20 }
        if let speech = model as? WhisperModel { return speech.estimatedBytes }
        return 0
    }

    static func spaceNeeded(for plan: [Self]) -> Int64 {
        let sizes = plan.map(\.estimatedBytes)
        return sizes.reduce(0, +) + (sizes.max() ?? 0)
    }

    static func checkSpace(for bytes: Int64, at directory: URL) throws {
        guard bytes > 0 else { return }
        if let free = try directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free < bytes {
            throw CocoaError(.fileWriteOutOfSpace)
        }
    }

    @MainActor
    func prepare(fluid: FluidAudioModelManager, whisper: WhisperModelManager,
                 manager: DictationLanguageManager) async throws {
        try Task.checkCancellation()
        if let speech = model as? FluidAudioModel {
            // A directory may exist without being loadable. A successful
            // download also completes the SDK's load before returning.
            try await fluid.prepareForOfflineUse(speech)
        } else if let speech = model as? WhisperModel {
            if whisper.isUsable(speech.name) {
                try await whisper.verifyInstalledModel(speech)
            } else {
                await whisper.downloadModel(speech)
                guard whisper.isUsable(speech.name) else { throw VoiceInkEngineError.modelLoadFailed }
            }
        } else {
            #if canImport(Speech) && ENABLE_NATIVE_SPEECH_ANALYZER
            guard #available(macOS 26, *), let language = languages.first else {
                throw VoiceInkEngineError.modelLoadFailed
            }
            if !manager.installedAppleLocales.contains(language.id) { await manager.download(language) }
            try Task.checkCancellation()
            guard manager.installedAppleLocales.contains(language.id) else { throw VoiceInkEngineError.modelLoadFailed }
            let transcriber = SpeechTranscriber(locale: Locale(identifier: language.id), preset: .progressiveTranscription)
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            do {
                try await analyzer.prepareToAnalyze(in: nil)
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
            await analyzer.cancelAndFinishNow()
            #else
            throw VoiceInkEngineError.modelLoadFailed
            #endif
        }
    }
}

extension WhisperModel {
    var estimatedBytes: Int64 {
        switch name {
        case "ggml-large-v3-turbo-q5_0": 547 << 20
        case "ggml-large-v3-turbo": 1_500 << 20
        case "ggml-large-v2", "ggml-large-v3": 2_900 << 20
        case "ggml-base", "ggml-base.en": 142 << 20
        default: 75 << 20
        }
    }
}
#endif
