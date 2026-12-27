import Foundation
import CoreML
import AVFoundation
import FluidAudio
import os.log

class FluidAudioTranscriptionService: TranscriptionService {
    private var asrManager: AsrManager?
    private var vadManager: VadManager?
    private var activeVersion: AsrModelVersion?
    #if SILOQUY_REDESIGN
    private var activeRevision: String?
    private let revisionCache = ParakeetModelCache<AsrModels>()
    #else
    private var cachedModels: AsrModels?
    private var loadingTask: (version: AsrModelVersion, task: Task<AsrModels, Error>)?
    #endif
    private let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "FluidAudioTranscriptionService")

    private func version(for model: any TranscriptionModel) -> AsrModelVersion {
        FluidAudioModelManager.asrVersion(for: model.name)
    }

    static func languageHint(from selectedLanguage: String?, model: any TranscriptionModel) -> Language? {
        guard model.provider == .fluidAudio else {
            return nil
        }
        return FluidAudioModelManager.languageHint(from: selectedLanguage, for: model.name)
    }

    /// The explicit ASR selection, including V3's intentionally unfiltered ru/uk modes.
    static func explicitLanguageCode(from selectedLanguage: String?, model: any TranscriptionModel) -> String? {
        guard model.provider == .fluidAudio,
              let selectedLanguage,
              selectedLanguage != "auto",
              model.supportedLanguages[selectedLanguage] != nil,
              Language(rawValue: selectedLanguage) != nil else { return nil }

        if FluidAudioModelManager.asrVersion(for: model.name) == .v2 {
            return selectedLanguage == "en" ? selectedLanguage : nil
        }
        return selectedLanguage
    }

    private func ensureModelsLoaded(for version: AsrModelVersion) async throws {
        #if SILOQUY_REDESIGN
        let revision = FluidAudioModelManager.activeRevision(for: version)
        if asrManager != nil, activeVersion == version, activeRevision == revision { return }
        #else
        if asrManager != nil, activeVersion == version { return }
        #endif

        // Clean up existing manager but preserve cachedModels for reuse
        await asrManager?.cleanup()
        asrManager = nil
        vadManager = nil
        activeVersion = nil

        let models = try await getOrLoadModels(for: version)

        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        #if SILOQUY_REDESIGN
        // A background warmup can straddle activation or rollback.
        guard revision == FluidAudioModelManager.activeRevision(for: version) else {
            await manager.cleanup()
            try Task.checkCancellation()
            return try await ensureModelsLoaded(for: version)
        }
        activeRevision = revision
        #endif
        self.asrManager = manager
        self.activeVersion = version
    }

    // Returns cached models or loads from disk; deduplicates concurrent loads
    func getOrLoadModels(for version: AsrModelVersion) async throws -> AsrModels {
        #if SILOQUY_REDESIGN
        do {
            return try await revisionCache.models(for: version, revision: {
                FluidAudioModelManager.activeRevision(for: version)
            }) {
                try await FluidAudioModelManager.loadModels(for: version)
            }
        } catch {
            await DictationLanguageManager.shared.parakeet?.reportLoadFailure(error, for: version)
            throw error
        }
        #else
        if let cached = cachedModels, cached.version == version {
            return cached
        }

        // Deduplicate concurrent loads for the same version
        if let (existingVersion, existingTask) = loadingTask, existingVersion == version {
            return try await existingTask.value
        }

        let task = Task {
            try await FluidAudioModelManager.loadModels(for: version)
        }
        loadingTask = (version, task)

        do {
            let models = try await task.value
            self.cachedModels = models
            // Only clear if we're still the current loading task
            if loadingTask?.version == version {
                self.loadingTask = nil
            }
            return models
        } catch {
            // Only clear if we're still the current loading task
            if loadingTask?.version == version {
                self.loadingTask = nil
            }
            throw error
        }
        #endif
    }

    func loadModel(for model: FluidAudioModel) async throws {
        try await ensureModelsLoaded(for: version(for: model))
    }

    func transcribe(audioURL: URL, model: any TranscriptionModel) async throws -> String {
        (try await transcribeWithLanguage(audioURL: audioURL, model: model)).text
    }

    func transcribeWithLanguage(audioURL: URL, model: any TranscriptionModel) async throws -> TranscriptionResult {
        let targetVersion = version(for: model)
        try await ensureModelsLoaded(for: targetVersion)

        guard let asrManager = asrManager else {
            throw ASRError.notInitialized
        }

        #if SILOQUY_REDESIGN
        let selectedLanguage = SpeechRequest.selectedLanguage
        #else
        let selectedLanguage = UserDefaults.standard.string(forKey: "SelectedLanguage")
        #endif
        let languageHint = Self.languageHint(from: selectedLanguage, model: model)
        let languageCode = Self.explicitLanguageCode(from: selectedLanguage, model: model)
        let audioSamples = try readAudioSamples(from: audioURL)

        let durationSeconds = Double(audioSamples.count) / 16000.0
        let isVADEnabled = AppDefaults.detectsSpeech

        var speechAudio = audioSamples
        if durationSeconds >= 20.0, isVADEnabled {
            let vadConfig = VadConfig(defaultThreshold: 0.7)
            if vadManager == nil {
                do {
                    vadManager = try await VadManager(config: vadConfig)
                } catch {
                    logger.notice("VAD init failed; falling back to full audio: \(error.localizedDescription, privacy: .public)")
                    vadManager = nil
                }
            }

            if let vadManager {
                do {
                    let segments = try await vadManager.segmentSpeechAudio(audioSamples)
                    speechAudio = segments.isEmpty ? audioSamples : segments.flatMap { $0 }
                } catch {
                    logger.notice("VAD segmentation failed; using full audio: \(error.localizedDescription, privacy: .public)")
                    speechAudio = audioSamples
                }
            }
        }

        // Pad with 1s of silence to capture final punctuation at sequence boundary
        let trailingSilenceSamples = 16_000
        let maxSingleChunkSamples = 240_000
        if speechAudio.count + trailingSilenceSamples <= maxSingleChunkSamples {
            speechAudio += [Float](repeating: 0, count: trailingSilenceSamples)
        }

        var decoderState = TdtDecoderState.make(decoderLayers: await asrManager.decoderLayerCount)
        let result = try await asrManager.transcribe(
            speechAudio,
            decoderState: &decoderState,
            language: languageHint
        )

        return TranscriptionResult(
            text: TextNormalizer.shared.normalizeSentence(result.text),
            languageCode: languageCode
        )
    }

    private func readAudioSamples(from url: URL) throws -> [Float] {
        do {
            let data = try Data(contentsOf: url)
            guard data.count > 44 else {
                throw ASRError.invalidAudioData
            }

            let floats = stride(from: 44, to: data.count, by: 2).map {
                return data[$0..<$0 + 2].withUnsafeBytes {
                    let short = Int16(littleEndian: $0.load(as: Int16.self))
                    return max(-1.0, min(Float(short) / 32767.0, 1.0))
                }
            }

            return floats
        } catch {
            throw ASRError.invalidAudioData
        }
    }

    // Releases ASR/VAD resources but preserves cached models for reuse
    func cleanup() async {
        if let manager = asrManager {
            await manager.cleanup()
        }
        asrManager = nil
        vadManager = nil
        activeVersion = nil
    }

}

#if SILOQUY_REDESIGN
/// Streaming and background warmup share a load. Serialize cache decisions
/// with activation, while Core ML work runs off the main actor.
@MainActor
final class ParakeetModelCache<Model: Sendable> {
    private struct Key: Equatable {
        let version: AsrModelVersion
        let revision: String?
    }

    private var cached: (key: Key, model: Model)?
    private var loading: (key: Key, id: UUID, task: Task<Model, Error>)?

    nonisolated init() {}

    func models(for version: AsrModelVersion, revision: () -> String?,
                load: @escaping @Sendable () async throws -> Model) async throws -> Model {
        while true {
            let key = Key(version: version, revision: revision())
            if cached?.key == key, let cached { return cached.model }
            if loading?.key != key {
                loading = (key, UUID(), Task { try await load() })
            }
            guard let request = loading else { continue }
            let result = await request.task.result
            let ownsLoad = loading?.id == request.id
            if ownsLoad { loading = nil }
            // Discard both models and failures from a superseded load.
            guard key.revision == revision() else {
                try Task.checkCancellation()
                continue
            }
            let model = try result.get()
            if ownsLoad { cached = (key, model) }
            return model
        }
    }
}
#endif
