#if LOCAL_BUILD && SILOQUY_REDESIGN
import FluidAudio
import Foundation

/// Each trial owns its engines. No language assignment, live dictation cache,
/// recording, or persisted model selection is changed by a comparison.
actor ParakeetTrial {
    enum Variant: String, CaseIterable, Sendable, Hashable {
        case english, original, revised

        var version: AsrModelVersion { self == .english ? .v2 : .v3 }
        var folder: String { self == .english ? Repo.parakeetV2.folderName : Repo.parakeetV3.folderName }
    }

    typealias Decode = @Sendable ([Float], Language?) async throws -> String
    typealias Loader = @Sendable (Variant) async throws -> Decode
    private let load: Loader
    private var engines: [Variant: Task<Decode, Error>] = [:]

    init(testDirectory: URL?) {
        let files = Files(testDirectory: testDirectory)
        load = { variant in
            let models = try await files.models(for: variant)
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            let layers = await manager.decoderLayerCount
            return { samples, hint in
                var state = TdtDecoderState.make(decoderLayers: layers)
                let result = try await manager.transcribe(samples, decoderState: &state, language: hint)
                return TextNormalizer.shared.normalizeSentence(result.text)
            }
        }
    }

    init(load: @escaping Loader) { self.load = load }

    /// File sizes and the activation receipt are cheap to inspect on the UI
    /// thread. Verification of the actual contents happens before Core ML load.
    static func hasCandidate(testDirectory: URL?) -> Bool {
        !Files(testDirectory: testDirectory).candidates.isEmpty
    }

    func prepare(_ variant: Variant) async throws {
        _ = try await decoder(for: variant)
    }

    private func decoder(for variant: Variant) async throws -> Decode {
        try Task.checkCancellation()
        if let existing = engines[variant] { return try await existing.value }
        let task = Task { [load] in
            let decode = try await load(variant)
            try Task.checkCancellation()
            // Pay first-inference costs before starting the same-take timer.
            _ = try await decode([Float](repeating: 0, count: 16_000), nil)
            return decode
        }
        engines[variant] = task
        do {
            return try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
        } catch {
            engines[variant] = nil
            throw error
        }
    }

    func transcribe(_ samples: [Float], variant: Variant, language: String) async throws
        -> (text: String, milliseconds: Double) {
        guard !samples.isEmpty else { throw ASRError.invalidAudioData }
        let decode = try await decoder(for: variant)
        try Task.checkCancellation()
        let hint = FluidAudioModelManager.languageHint(from: language, for: variant.folder)
        // Match FluidAudioTranscriptionService's one-second tail without
        // forcing a second inference window for takes longer than 14 seconds.
        var audio = samples
        if audio.count + 16_000 <= 240_000 { audio += [Float](repeating: 0, count: 16_000) }
        let start = DispatchTime.now().uptimeNanoseconds
        let text = try await decode(audio, hint)
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        try Task.checkCancellation()
        return (text, Double(elapsed) / 1_000_000)
    }

    struct Files: Sendable {
        let testDirectory: URL?
        var dev = AppContainer.supportDirectory.appendingPathComponent("Parakeet", isDirectory: true)
        var installed = AsrModels.defaultCacheDirectory(for: .v3).deletingLastPathComponent()

        private var v3Store: ParakeetRevisionStore {
            let folder = Variant.revised.folder
            let active = dev.appendingPathComponent("Revisions").appendingPathComponent(folder)
            return ParakeetRevisionStore(
                baseline: dev.appendingPathComponent(folder), active: active,
                original: .multilingual, update: .multilingualInt8
            )
        }

        var candidates: [URL] {
            let store = v3Store
            if store.bundledRevision != nil { return [store.baseline] }
            var locations: [URL] = store.activeRevision == nil ? [] : [store.active]
            if let testDirectory, testDirectory.isFileURL,
               ParakeetRevision.multilingualInt8.snapshot(in: testDirectory) != nil {
                locations.append(testDirectory)
            }
            return locations
        }

        func models(for variant: Variant) async throws -> AsrModels {
            if variant == .revised, let revision = v3Store.bundledRevision {
                let directory = v3Store.baseline
                _ = try await revision.verify(in: directory, including: v3Store.components)
                return try await ParakeetRevisionStore.load(
                    baseline: directory, encoder: directory.appendingPathComponent(revision.encoder)
                )
            }
            let original: ParakeetRevision = variant == .english ? .english : .multilingual
            let locations = [dev, installed].map { $0.appendingPathComponent(variant.folder) }
                .filter { AsrModels.modelsExist(at: $0, version: variant.version) }
            let baseline = try await verified(original, in: locations)
            let encoder: URL
            if variant == .revised {
                let revision = ParakeetRevision.multilingualInt8
                let directory = try await verified(revision, in: candidates)
                encoder = directory.appendingPathComponent(revision.encoder)
            } else {
                encoder = baseline.appendingPathComponent(original.encoder)
            }
            try Task.checkCancellation()
            return try await ParakeetRevisionStore.load(baseline: baseline, encoder: encoder, version: variant.version)
        }

        func verified(_ revision: ParakeetRevision, in locations: [URL]) async throws -> URL {
            for directory in locations {
                try Task.checkCancellation()
                if (try? await revision.verify(in: directory)) != nil { return directory }
            }
            try Task.checkCancellation()
            throw CocoaError(locations.isEmpty ? .fileReadNoSuchFile : .fileReadCorruptFile)
        }
    }
}
#endif
