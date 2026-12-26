import Foundation
import FluidAudio
import AppKit
import os
#if SILOQUY_REDESIGN
import CoreML
#endif

struct FluidAudioDownloadStatus: Equatable {
    enum Phase: Equatable {
        case checking
        case downloading
        case preparing
    }

    let startedAt: Date
    private(set) var phase: Phase = .checking
    private(set) var fractionCompleted = 0.0

    init(startedAt: Date = .now) {
        self.startedAt = startedAt
    }

    var message: String {
        switch phase {
        case .checking: "Checking files…"
        case .downloading: transferFraction == nil ? "Finishing download…" : "Downloading"
        case .preparing: "Preparing on this Mac…"
        }
    }

    // FluidAudio assigns 0…0.5 to transfer, weighted by size when available.
    // One file can account for over 95% of the download. The last few requests
    // can take time even when the known bytes round to 100%. Show activity
    // during that final 1% and while Core ML loads each component.
    var transferFraction: Double? {
        guard phase == .downloading else { return nil }
        let fraction = fractionCompleted * 2
        return fraction < 0.99 ? fraction : nil
    }

    mutating func update(_ progress: DownloadUtils.DownloadProgress) {
        switch progress.phase {
        case .listing:
            // The SDK can restart after a failed load. Keep the elapsed time.
            phase = .checking
            fractionCompleted = 0
        case .downloading(_, let total) where total > 0:
            guard progress.fractionCompleted.isFinite, phase != .preparing else { return }
            // Coalesce frequent byte callbacks at one tenth of a percent.
            let fraction = min(0.5, max(0, progress.fractionCompleted))
            fractionCompleted = max(fractionCompleted, (fraction * 2_000).rounded(.down) / 2_000)
            phase = .downloading
        case .downloading, .compiling:
            // A zero file count is the SDK's signal that the files are cached.
            phase = .preparing
            fractionCompleted = max(fractionCompleted, min(1, progress.fractionCompleted))
        }
    }
}

@MainActor
class FluidAudioModelManager: ObservableObject {
    @Published private var downloadStatuses: [String: FluidAudioDownloadStatus] = [:]
    @Published private var downloadErrors: [String: String] = [:]
    private var downloadGuidance: [String: String] = [:]
    private var activeDownloadIDs: [String: UUID] = [:]
    private static let errorsKey = "FluidAudioModelDownloadErrors"
    private let defaults: UserDefaults
    private let modelsExist: (AsrModelVersion) -> Bool
    private let resetModels: (AsrModelVersion) throws -> Void
    private let downloadModels: (AsrModelVersion, DownloadUtils.ProgressHandler?) async throws -> Void

    var onModelDeleted: ((String) -> Void)?
    var onModelsChanged: (() -> Void)?

    private let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "FluidAudioModelManager")

    // Add new Fluid Audio models here when support is added.
    nonisolated private static let modelVersionMap: [String: AsrModelVersion] = [
        "parakeet-tdt-0.6b-v2": .v2,
        "parakeet-tdt-0.6b-v3": .v3,
    ]

    nonisolated static func asrVersion(for modelName: String) -> AsrModelVersion {
        modelVersionMap[modelName] ?? .v3
    }

    nonisolated static func languageHint(from languageCode: String?, for modelName: String) -> Language? {
        // FluidAudio filters scripts when given a language hint. Let V3 detect
        // Russian and Ukrainian so it can retain Latin product names and commands.
        guard asrVersion(for: modelName) == .v3,
              let languageCode,
              let hint = Language(rawValue: languageCode),
              hint != .russian,
              hint != .ukrainian
        else { return nil }

        return hint
    }

    // FluidAudio can delete an entire model directory on a load failure,
    // even outside our explicit retry path. Dev must only load private files.
    nonisolated private static func writableDirectory(for version: AsrModelVersion) -> URL {
        let shared = AsrModels.defaultCacheDirectory(for: version)
        #if LOCAL_BUILD
        return AppContainer.supportDirectory.appendingPathComponent("Parakeet", isDirectory: true)
            .appendingPathComponent(shared.lastPathComponent, isDirectory: true)
        #else
        return shared
        #endif
    }

    nonisolated private static func availableDirectory(for version: AsrModelVersion) -> URL {
        let local = writableDirectory(for: version)
        #if LOCAL_BUILD
        if !FileManager.default.fileExists(atPath: local.path) {
            return AsrModels.defaultCacheDirectory(for: version)
        }
        #endif
        return local
    }

    #if LOCAL_BUILD
    /// Stage a private copy so cancellation or an incomplete copy cannot make
    /// the SDK think a half-copied model is ready. APFS can clone these files.
    nonisolated static func seedDevCache(from source: URL, to destination: URL) throws {
        let files = FileManager.default
        guard !files.fileExists(atPath: destination.path) else { return }
        let parent = destination.deletingLastPathComponent()
        try files.createDirectory(at: parent, withIntermediateDirectories: true)
        let staging = parent.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? files.removeItem(at: staging) }
        try files.copyItem(at: source.resolvingSymlinksInPath(), to: staging)
        if !files.fileExists(atPath: destination.path) {
            try files.moveItem(at: staging, to: destination)
        }
    }
    #endif

    nonisolated static func loadModels(
        for version: AsrModelVersion, progress: DownloadUtils.ProgressHandler? = nil
    ) async throws -> AsrModels {
        let directory = writableDirectory(for: version)
        #if LOCAL_BUILD
        let source = availableDirectory(for: version)
        if source != directory, AsrModels.modelsExist(at: source, version: version) {
            try seedDevCache(from: source, to: directory)
        }
        #endif
        return try await AsrModels.downloadAndLoad(to: directory, version: version, progressHandler: progress)
    }

    init(
        defaults: UserDefaults = .standard,
        modelsExist: @escaping (AsrModelVersion) -> Bool = { version in
            AsrModels.modelsExist(at: FluidAudioModelManager.availableDirectory(for: version), version: version)
        },
        resetModels: @escaping (AsrModelVersion) throws -> Void = { version in
            let directory = FluidAudioModelManager.writableDirectory(for: version)
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
            #if LOCAL_BUILD
            // The SDK may already have removed the broken Dev copy. Keep it
            // from re-seeding the same files from the shared cache on retry.
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            #endif
        },
        downloadModels: @escaping (AsrModelVersion, DownloadUtils.ProgressHandler?) async throws -> Void = { version, progress in
            _ = try await FluidAudioModelManager.loadModels(for: version, progress: progress)
        }
    ) {
        self.defaults = defaults
        self.downloadErrors = defaults.dictionary(forKey: Self.errorsKey) as? [String: String] ?? [:]
        self.modelsExist = modelsExist
        self.resetModels = resetModels
        self.downloadModels = downloadModels
    }

    // MARK: - Query helpers

    func isFluidAudioModelDownloaded(named modelName: String) -> Bool {
        // Paths can exist before loading/validation finishes, or after it fails.
        guard downloadErrors[modelName] == nil, downloadStatuses[modelName] == nil else { return false }
        let version = FluidAudioModelManager.asrVersion(for: modelName)
        return modelsExist(version)
    }

    func isFluidAudioModelDownloaded(_ model: FluidAudioModel) -> Bool {
        isFluidAudioModelDownloaded(named: model.name)
    }

    func isFluidAudioModelDownloading(_ model: FluidAudioModel) -> Bool {
        downloadStatuses[model.name] != nil
    }

    func downloadStatus(for model: FluidAudioModel) -> FluidAudioDownloadStatus? {
        downloadStatuses[model.name]
    }

    func downloadError(for model: FluidAudioModel) -> String? {
        downloadErrors[model.name]
    }

    // Keep paths and response bodies out of the first-run instructions.
    func setupGuidance(for model: FluidAudioModel) -> String? {
        guard downloadErrors[model.name] != nil else { return nil }
        return downloadGuidance[model.name] ?? "Couldn’t prepare \(model.displayName). Retry to download a fresh copy."
    }

    private static func guidance(for error: Error, model: FluidAudioModel) -> String? {
        switch error {
        case CocoaError.fileWriteOutOfSpace:
            return "Free up some space on this Mac, then retry the download."
        case URLError.timedOut:
            return "The download timed out. Check your connection and try again."
        case is URLError:
            return "Couldn’t download \(model.displayName). Check your connection and try again."
        case is DownloadUtils.HuggingFaceDownloadError:
            return "The download server couldn’t provide the files. Try again in a few minutes."
        default:
            return nil
        }
    }

    // MARK: - Download

    #if SILOQUY_REDESIGN
    /// Languages can be closed and reopened mid-download, and two languages
    /// can share one model. Only own tasks started from an individual row.
    @Published private var languageDownloads: [String: Task<Void, Never>] = [:]

    @discardableResult
    func startLanguageDownload(_ model: FluidAudioModel) -> Task<Void, Never>? {
        guard languageDownloads[model.name] == nil,
              !isFluidAudioModelDownloading(model) else { return nil }
        let task = Task {
            defer { languageDownloads[model.name] = nil }
            guard !Task.isCancelled else { return }
            await downloadFluidAudioModel(model)
        }
        languageDownloads[model.name] = task
        return task
    }

    func canCancelLanguageDownload(_ model: FluidAudioModel) -> Bool {
        languageDownloads[model.name]?.isCancelled == false
    }

    func cancelLanguageDownload(_ model: FluidAudioModel) {
        guard let task = languageDownloads[model.name], !task.isCancelled else { return }
        objectWillChange.send()
        task.cancel()
    }

    func needsRepair(_ model: FluidAudioModel) -> Bool {
        downloadErrors[model.name] != nil && modelsExist(Self.asrVersion(for: model.name))
    }

    /// A complete set of paths does not guarantee loadable Core ML weights or
    /// a valid vocabulary. Only invalidate the affected version for loader
    /// errors, never for cancelled work, transport errors or bad audio.
    func reportLoadFailure(_ error: Error, for version: AsrModelVersion) {
        guard !Task.isCancelled,
              let name = Self.modelVersionMap.first(where: { $0.value == version })?.key,
              downloadStatuses[name] == nil, downloadErrors[name] == nil else { return }
        switch error {
        case AsrModelsError.loadingFailed, AsrModelsError.modelCompilationFailed, AsrModelsError.modelNotFound,
             ASRError.modelLoadFailed, ASRError.modelCompilationFailed, VoiceInkEngineError.modelLoadFailed,
             CocoaError.fileReadCorruptFile, CocoaError.fileReadNoSuchFile:
            break
        default:
            let failure = error as NSError
            guard failure.domain == MLModelErrorDomain,
                  failure.code != MLModelError.predictionCancelled.rawValue else { return }
        }
        setDownloadError("The model couldn’t be loaded. Download a fresh copy.", for: name)
        onModelsChanged?()
    }

    /// Checking a cached model during migration must run the same loader
    /// as a new download. Merely checking that its paths exist is insufficient.
    func prepareForOfflineUse(_ model: FluidAudioModel) async throws {
        if !isFluidAudioModelDownloaded(model) {
            await downloadFluidAudioModel(model)
            guard isFluidAudioModelDownloaded(model) else { throw VoiceInkEngineError.modelLoadFailed }
            return
        }
        let version = Self.asrVersion(for: model.name)
        do {
            // The SDK responds to any load error by deleting and downloading
            // the cache again. Let an installed copy finish verification even
            // if setup is cancelled, then skip committing its assignment.
            try Task.checkCancellation()
            try await Task { try await downloadModels(version, nil) }.value
            try Task.checkCancellation()
        } catch {
            reportLoadFailure(error, for: version)
            throw error
        }
    }
    #endif

    func downloadFluidAudioModel(_ model: FluidAudioModel) async {
        if isFluidAudioModelDownloading(model) {
            return
        }
        if isFluidAudioModelDownloaded(model) {
            onModelsChanged?()
            return
        }

        let modelName = model.name
        let isRetry = downloadErrors[modelName] != nil
        // Keep the persisted failure until success, including if the app quits mid-retry.
        downloadErrors[modelName] = nil
        let downloadID = UUID()
        activeDownloadIDs[modelName] = downloadID
        downloadStatuses[modelName] = FluidAudioDownloadStatus()
        defer {
            clearDownloadStatus(for: modelName, downloadID: downloadID)
            onModelsChanged?()
        }

        let version = FluidAudioModelManager.asrVersion(for: modelName)
        let progressHandler: DownloadUtils.ProgressHandler = { [weak self] progress in
            Task { @MainActor [weak self] in
                self?.updateDownloadProgress(progress, for: modelName, downloadID: downloadID)
            }
        }

        do {
            if isRetry {
                // The SDK's download gate only checks CoreML paths, so even an
                // incomplete cache (e.g. missing vocabulary) can skip fetching forever.
                // Repair this failed version whether its cache is complete or partial.
                try resetModels(version)
            }
            try await downloadModels(version, progressHandler)
            setDownloadError(nil, for: modelName)
        } catch {
            #if SILOQUY_REDESIGN
            if Task.isCancelled || error is CancellationError {
                // A partially written cache must pass the loader before use.
                setDownloadError("Download cancelled. Try again to finish setup.", for: modelName)
                return
            }
            #endif
            setDownloadError(error.localizedDescription, for: modelName, guidance: Self.guidance(for: error, model: model))
            logger.error("❌ FluidAudio download failed for \(modelName, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - Delete

    func deleteFluidAudioModel(_ model: FluidAudioModel) {
        let cacheDirectory = Self.writableDirectory(for: Self.asrVersion(for: model.name))

        do {
            if FileManager.default.fileExists(atPath: cacheDirectory.path) {
                try FileManager.default.removeItem(at: cacheDirectory)
            }
            setDownloadError(nil, for: model.name)
        } catch {
            // Silently ignore removal errors
        }

        // Notify TranscriptionModelManager to clear currentTranscriptionModel if it matches
        onModelDeleted?(model.name)
    }

    // MARK: - Finder

    func showFluidAudioModelInFinder(_ model: FluidAudioModel) {
        let cacheDirectory = Self.availableDirectory(for: Self.asrVersion(for: model.name))

        if FileManager.default.fileExists(atPath: cacheDirectory.path) {
            NSWorkspace.shared.selectFile(cacheDirectory.path, inFileViewerRootedAtPath: "")
        }
    }

    // MARK: - Private helpers

    private func setDownloadError(_ error: String?, for modelName: String, guidance: String? = nil) {
        downloadGuidance[modelName] = guidance
        downloadErrors[modelName] = error
        // Another model may be retrying concurrently: its persisted failure must
        // survive until that model succeeds, even while its visible error is cleared.
        var errors = defaults.dictionary(forKey: Self.errorsKey) as? [String: String] ?? [:]
        errors[modelName] = error
        defaults.set(errors, forKey: Self.errorsKey)
    }

    private func clearDownloadStatus(for modelName: String, downloadID: UUID) {
        guard activeDownloadIDs[modelName] == downloadID else { return }
        activeDownloadIDs[modelName] = nil
        downloadStatuses[modelName] = nil
    }

    private func updateDownloadProgress(_ progress: DownloadUtils.DownloadProgress, for modelName: String, downloadID: UUID) {
        guard activeDownloadIDs[modelName] == downloadID, var status = downloadStatuses[modelName] else { return }
        status.update(progress)
        if status != downloadStatuses[modelName] {
            downloadStatuses[modelName] = status
        }
    }
}
