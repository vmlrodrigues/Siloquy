#if SILOQUY_REDESIGN
import FluidAudio
import Foundation

/// A fresh install is self-contained. An optional update only owns the
/// encoder and leaves the user's original installation available for fallback.
struct ParakeetRevisionStore: Sendable {
    let baseline: URL
    let active: URL
    let original: ParakeetRevision
    let update: ParakeetRevision?
    var components = ParakeetRevision.multilingualComponents
    var previousInstallations = ParakeetInstallation.supported
    // A Dev process may read a shared production cache but must never write it.
    var canRefreshBaseline = true

    typealias Progress = @Sendable (Double) -> Void
    var download: @Sendable (URL, URL, Int64, @escaping Progress) async throws -> Void = {
        try await PinnedModelTransfer.download(from: $0, to: $1, bytes: $2, progress: $3)
    }
    var validate: (@Sendable (URL, URL) async throws -> Void)?

    var supported: [ParakeetInstallation] {
        guard let update else { return [] }
        let target = ParakeetInstallation(revision: update, components: components)
        return [target] + previousInstallations.filter { $0.revision.id != update.id }
    }

    var activeRevision: ParakeetRevision? {
        ParakeetInstallation.verifiedRevision(in: active, complete: false, refreshReceipt: true, supported: supported)
    }

    var bundledRevision: ParakeetRevision? {
        ParakeetInstallation.bundledRevision(in: baseline, refreshReceipt: canRefreshBaseline, supported: supported)
    }

    var hasBundledReceipt: Bool {
        FileManager.default.fileExists(atPath: baseline.appendingPathComponent("revision").path)
    }

    var hasV3: Bool {
        // An invalid full install must not accidentally use a stray legacy encoder.
        hasBundledReceipt ? bundledRevision != nil : AsrModels.modelsExist(at: baseline, version: .v3)
    }

    /// Offline only. The SDK's download-and-load path retries against main
    /// on a load failure, even when the model was already installed.
    func loadV2() async throws -> AsrModels {
        guard AsrModels.modelsExist(at: baseline, version: .v2) else { throw CocoaError(.fileReadNoSuchFile) }
        return try await Self.load(
            baseline: baseline, encoder: baseline.appendingPathComponent(original.encoder), version: .v2
        )
    }

    /// Only explicit setup or repair may fetch a full model. A V2 repair
    /// can replace an unloadable installation with all its paths present.
    func install(version: AsrModelVersion, progress: DownloadUtils.ProgressHandler?) async throws {
        guard canRefreshBaseline else { throw CocoaError(.fileWriteNoPermission) }
        if version == .v3 && hasV3 { return }
        let manager = FileManager.default
        let staging = try stagingDirectory(for: baseline)
        defer { try? manager.removeItem(at: staging) }
        try await prepare(in: staging, version: version, complete: true, beforeTrial: {
            progress?(.init(fractionCompleted: 0.5, phase: .compiling(modelName: version == .v2 ? "Parakeet V2" : "Parakeet V3")))
        }) { fraction in
            progress?(.init(fractionCompleted: fraction * 0.5, phase: .downloading(completedFiles: 0, totalFiles: 1)))
        }

        try Task.checkCancellation()
        if version == .v3 && hasV3 { return }
        if manager.fileExists(atPath: baseline.path) {
            // A previous interrupted setup or explicit retry can leave an
            // incomplete directory. Replace it only after the trial succeeds.
            _ = try manager.replaceItemAt(baseline, withItemAt: staging, options: .usingNewMetadataOnly)
        } else {
            try manager.moveItem(at: staging, to: baseline)
        }
        if version == .v3 && bundledRevision == nil { throw CocoaError(.fileReadCorruptFile) }
    }

    /// Use temporary storage on the destination volume. An interrupted
    /// transfer shouldn't leave a permanent second model in Application Support.
    func stagingDirectory(for destination: URL? = nil) throws -> URL {
        let target = destination ?? active
        let manager = FileManager.default
        try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        return try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
    }

    func prepare(in staging: URL, version: AsrModelVersion = .v3, complete: Bool = false,
                 beforeTrial: @MainActor @Sendable () async throws -> Void = {},
                 progress: @escaping Progress) async throws {
        let revision: ParakeetRevision
        let repository: URL
        switch version {
        case .v2 where complete && update == nil:
            revision = original
            repository = URL(string: "https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v2-coreml/resolve")!
        case .v3:
            guard let update else { throw CocoaError(.featureUnsupported) }
            revision = update
            repository = URL(string: "https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v3-coreml/resolve")!
        default:
            throw CocoaError(.featureUnsupported)
        }
        let companions = complete ? components : []
        let files = revision.manifest(including: companions)
        let total = files.reduce(Int64(0)) { $0 + $1.bytes }
        let manager = FileManager.default
        let encoder = staging.appendingPathComponent(revision.encoder, isDirectory: true)
        // The "important usage" estimate can report zero in restricted processes.
        if let free = try staging.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           free < total { throw CocoaError(.fileWriteOutOfSpace) }
        var transferred: Int64 = 0
        for file in files {
            try Task.checkCancellation()
            let remote = repository.appendingPathComponent(revision.commit).appendingPathComponent(file.path)
            let destination = staging.appendingPathComponent(file.path)
            try manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let offset = transferred
            try await download(remote, destination, file.bytes) { fraction in
                progress((Double(offset) + fraction * Double(file.bytes)) / Double(total))
            }
            transferred += file.bytes
        }
        progress(1)
        let verified = try await revision.verify(in: staging, including: companions)
        try Task.checkCancellation()
        try await beforeTrial()
        let directory = complete ? staging : baseline
        if let validate {
            try await validate(directory, encoder)
        } else {
            try await Self.validateModel(baseline: directory, encoder: encoder, version: version)
        }
        try Task.checkCancellation()
        guard verified == revision.snapshot(in: staging, including: companions) else { throw CocoaError(.fileReadCorruptFile) }
        if version == .v3 {
            try ParakeetInstallation.receipt(revision, files: verified)
                .write(to: staging.appendingPathComponent("revision"), options: .atomic)
        }
    }

    /// Commit in the same actor turn as the final cancellation and source
    /// checks. Staging and active share a volume, so the move is atomic.
    func activate(_ staging: URL, replacing source: [LocalModelFile]) throws {
        try Task.checkCancellation()
        guard let update, original.snapshot(in: baseline) == source, activeRevision == nil,
              let candidate = update.snapshot(in: staging),
              try Data(contentsOf: staging.appendingPathComponent("revision")) == ParakeetInstallation.receipt(update, files: candidate)
        else { throw CocoaError(.fileReadCorruptFile) }
        try removeUpdate() // Discard an incomplete or corrupt previous revision.
        try FileManager.default.moveItem(at: staging, to: active)
    }

    func removeUpdate() throws {
        guard update != nil, FileManager.default.fileExists(atPath: active.path) else { return }
        try FileManager.default.removeItem(at: active)
    }

    static func load(baseline: URL, encoder: URL, version: AsrModelVersion = .v3) async throws -> AsrModels {
        try await ParakeetInstallation.load(baseline: baseline, encoder: encoder, version: version)
    }

    private static func validateModel(baseline: URL, encoder: URL, version: AsrModelVersion) async throws {
        let models = try await load(baseline: baseline, encoder: encoder, version: version)
        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        var state = TdtDecoderState.make(decoderLayers: await manager.decoderLayerCount)
        // Exercise the encoder, decoder and joint together without using a recording.
        _ = try await manager.transcribe([Float](repeating: 0, count: 16_000), decoderState: &state)
        await manager.cleanup()
    }
}
#endif
