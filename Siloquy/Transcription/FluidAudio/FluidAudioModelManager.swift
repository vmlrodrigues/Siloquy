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
    #if SILOQUY_REDESIGN
    private let verifyModels: (AsrModelVersion) async throws -> Void
    #endif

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

    // Dev may read a shared copy, but installs and repairs must stay private.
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
        #if SILOQUY_REDESIGN
        let store = Self.store(for: version)
        if version == .v2 {
            return try await store.loadV2()
        }
        if version == .v3 {
            // Prewarming, practice and transcription can all arrive here.
            // They must stay offline, even if an installation needs repair.
            if store.hasBundledReceipt {
                guard let bundled = store.bundledRevision else { throw CocoaError(.fileReadCorruptFile) }
                return try await ParakeetRevisionStore.load(
                    baseline: store.baseline, encoder: store.baseline.appendingPathComponent(bundled.encoder)
                )
            }
            guard AsrModels.modelsExist(at: store.baseline, version: .v3) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            if let revision = store.activeRevision {
                do {
                    return try await ParakeetRevisionStore.load(
                        baseline: store.baseline, encoder: store.active.appendingPathComponent(revision.encoder)
                    )
                } catch {
                    try Task.checkCancellation()
                    // If both encoders fail (e.g. damaged vocabulary) the
                    // common files need repair. Keep the opt-in intact.
                    let fallback = try await ParakeetRevisionStore.load(
                        baseline: store.baseline, encoder: store.baseline.appendingPathComponent(store.original.encoder)
                    )
                    try Task.checkCancellation()
                    guard store.activeRevision?.id == revision.id else { return fallback }
                    try? store.removeUpdate()
                    await DictationLanguageManager.shared.parakeet?.revisionLoadFailed()
                    return fallback
                }
            }
            // This loader never modifies the cache, so a shared original is safe to read.
            return try await ParakeetRevisionStore.load(
                baseline: store.baseline, encoder: store.baseline.appendingPathComponent(store.original.encoder)
            )
        }
        throw CocoaError(.featureUnsupported)
        #else
        let directory = writableDirectory(for: version)
        #if LOCAL_BUILD
        let source = availableDirectory(for: version)
        if source != directory, AsrModels.modelsExist(at: source, version: version) {
            try seedDevCache(from: source, to: directory)
        }
        #endif
        return try await AsrModels.downloadAndLoad(to: directory, version: version, progressHandler: progress)
        #endif
    }

    init(
        defaults: UserDefaults = .standard,
        modelsExist: @escaping (AsrModelVersion) -> Bool = { version in
            #if SILOQUY_REDESIGN
            if version == .v3 { return FluidAudioModelManager.store(for: version).hasV3 }
            #endif
            return AsrModels.modelsExist(at: FluidAudioModelManager.availableDirectory(for: version), version: version)
        },
        resetModels: @escaping (AsrModelVersion) throws -> Void = { version in
            #if SILOQUY_REDESIGN
            // The pinned V2 installer keeps the old copy until its replacement passes a trial.
            if version == .v2 { return }
            try FluidAudioModelManager.store(for: version).removeUpdate()
            #endif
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
        downloadModels: ((AsrModelVersion, DownloadUtils.ProgressHandler?) async throws -> Void)? = nil
    ) {
        self.defaults = defaults
        self.downloadErrors = defaults.dictionary(forKey: Self.errorsKey) as? [String: String] ?? [:]
        self.modelsExist = modelsExist
        self.resetModels = resetModels
        self.downloadModels = downloadModels ?? { version, progress in
            #if SILOQUY_REDESIGN
            try await FluidAudioModelManager.store(for: version, writable: true)
                .install(version: version, progress: progress)
            #else
            _ = try await FluidAudioModelManager.loadModels(for: version, progress: progress)
            #endif
        }
        #if SILOQUY_REDESIGN
        self.verifyModels = { version in
            if let downloadModels { return try await downloadModels(version, nil) }
            _ = try await FluidAudioModelManager.loadModels(for: version)
        }
        #endif
    }

    // MARK: - Query helpers

    func isFluidAudioModelDownloaded(named modelName: String) -> Bool {
        // Paths can exist before loading/validation finishes, or after it fails.
        guard downloadErrors[modelName] == nil, downloadStatuses[modelName] == nil else { return false }
        guard let version = Self.modelVersionMap[modelName] else { return false }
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
    @Published private var revisions: [String: ParakeetRevisionStatus] = [:]
    @Published private(set) var revisionRefresh = 0
    private var revisionTasks: [String: Task<Void, Never>] = [:]
    private struct OriginalCheck {
        let files: [LocalModelFile]
        let check: Task<Bool, Error>
        var mismatch = false
    }
    private var originalChecks: [String: OriginalCheck] = [:]
    var matchesOriginal: @Sendable (ParakeetRevision, [LocalModelFile]) throws -> Bool = {
        try $0.matches($1, cancellable: true)
    }
    private var receiptChecks: [String: (key: InstalledRevisionKey, check: Task<ParakeetRevision?, Never>)] = [:]
    var revisionStore: (AsrModelVersion) -> ParakeetRevisionStore = { FluidAudioModelManager.store(for: $0) }
    var isIdle: @MainActor () -> Bool = { true }

    /// Languages can be closed and reopened mid-download, and two languages
    /// can share one model. Only own tasks started from an individual row.
    @Published private var languageDownloads: [String: Task<Void, Never>] = [:]

    var hasActiveDownloads: Bool {
        !downloadStatuses.isEmpty || !languageDownloads.isEmpty || !revisionTasks.isEmpty
    }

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
        guard !isFluidAudioModelDownloading(model) else { return false }
        let version = Self.asrVersion(for: model.name)
        if downloadErrors[model.name] != nil && modelsExist(version) { return true }
        guard version == .v3 else { return false }
        let store = revisionStore(version)
        return store.hasBundledReceipt && store.bundledRevision == nil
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
            try Task.checkCancellation()
            try await verifyModels(version)
            try Task.checkCancellation()
        } catch {
            reportLoadFailure(error, for: version)
            throw error
        }
    }
    #endif

    func downloadFluidAudioModel(_ model: FluidAudioModel) async {
        guard let version = Self.modelVersionMap[model.name] else {
            setDownloadError("This speech model isn’t available in this version of Siloquy.", for: model.name)
            return
        }
        if isFluidAudioModelDownloading(model) {
            return
        }
        if isFluidAudioModelDownloaded(model) {
            onModelsChanged?()
            return
        }

        let modelName = model.name
        #if SILOQUY_REDESIGN
        clearRevision(for: modelName)
        #endif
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

        let progressHandler: DownloadUtils.ProgressHandler = { [weak self] progress in
            Task { @MainActor [weak self] in
                self?.updateDownloadProgress(progress, for: modelName, downloadID: downloadID)
            }
        }

        do {
            if isRetry {
                // Clear only failed installations whose loader would skip repair
                // when the Core ML directories still exist.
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
            #if SILOQUY_REDESIGN
            clearRevision(for: model.name)
            try revisionStore(Self.asrVersion(for: model.name)).removeUpdate()
            #endif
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

#if SILOQUY_REDESIGN
struct ParakeetRevisionStatus: Equatable {
    let latestRevision: String
    let updateSize: Int64
    var installedRevision: String?
    var isChecking = false
    var isUpdating = false
    var isWaitingForIdle = false
    var progress: Double?
    var canRestore = false
    var error: String?
    var updateAvailable: Bool {
        // Only the verified original can currently accept an encoder-only
        // replacement. A known older revised install can still run offline.
        source != nil && !canRestore && installedRevision != nil && installedRevision != latestRevision && updateSize > 0
    }

    fileprivate var operation: UUID?
    fileprivate var source: [LocalModelFile]?

    init(_ store: ParakeetRevisionStore) {
        latestRevision = (store.update ?? store.original).id
        updateSize = store.update?.bytes ?? 0
    }
}

extension FluidAudioModelManager {
    private enum RevisionError: LocalizedError {
        case busy
        var errorDescription: String? { "Finish recording or transcribing before restoring the original model." }
    }

    nonisolated static let multilingualRevisionID = ParakeetRevision.multilingualInt8.id

    nonisolated private static func store(for version: AsrModelVersion, writable: Bool = false) -> ParakeetRevisionStore {
        let baseline = writable ? writableDirectory(for: version) : availableDirectory(for: version)
        let root = AppContainer.supportDirectory.appendingPathComponent("Parakeet/Revisions", isDirectory: true)
        return ParakeetRevisionStore(
            baseline: baseline, active: root.appendingPathComponent(baseline.lastPathComponent, isDirectory: true),
            original: version == .v2 ? .english : .multilingual,
            update: version == .v3 ? .multilingualInt8 : nil,
            components: version == .v2 ? ParakeetRevision.englishComponents : ParakeetRevision.multilingualComponents,
            canRefreshBaseline: baseline == writableDirectory(for: version)
        )
    }

    nonisolated static func activeRevision(for version: AsrModelVersion) -> String? {
        guard version == .v3 else { return nil }
        let store = store(for: version)
        if store.hasBundledReceipt { return store.bundledRevision.map { "bundled/" + $0.id } }
        guard AsrModels.modelsExist(at: store.baseline, version: version) else { return nil }
        return store.activeRevision?.id ?? store.original.id
    }

    /// File identities, not offer state. Progress updates should not restart
    /// a lookup, but replacing an encoder or reverting to V3's original must.
    struct InstalledRevisionKey: Equatable {
        fileprivate let original: [LocalModelFile]
        fileprivate let receipt: LocalModelFile?
        fileprivate let revised: [LocalModelFile]
        let complete: Bool
    }

    enum RevisionEntry: Equatable {
        case installed(InstalledRevisionKey)
        case needsRepair
    }

    /// A restore can leave readiness unchanged. A permissions fix can
    /// even leave the file identity unchanged. Retry visible lookups
    /// without invalidating verified files or known digest mismatches.
    func refreshRevisionEntries() {
        revisionRefresh &+= 1
    }

    /// A failed load can leave a complete model on disk. Keep it visible
    /// without running a full readiness check or rewriting a restored receipt.
    func revisionEntry(for model: FluidAudioModel) -> RevisionEntry? {
        guard let version = Self.modelVersionMap[model.name],
              downloadStatuses[model.name] == nil else { return nil }
        let store = revisionStore(version)
        let complete = version == .v3 && store.hasBundledReceipt
        guard complete || modelsExist(version) else { return nil }
        if downloadErrors[model.name] != nil { return .needsRepair }
        let received = version == .v3 ? ParakeetInstallation.readReceipt(
            in: complete ? store.baseline : store.active, complete: complete, supported: store.supported
        ) : nil
        if complete && received == nil { return .needsRepair }
        let original = complete ? [] : store.original.files.compactMap {
            LocalModelFile(store.baseline.appendingPathComponent(store.original.encoder).appendingPathComponent($0.path))
        }
        return .installed(InstalledRevisionKey(original: original, receipt: received?.record,
                                               revised: received?.files ?? [], complete: complete))
    }

    func installedRevisionKey(for model: FluidAudioModel) -> InstalledRevisionKey? {
        guard case .installed(let key) = revisionEntry(for: model) else { return nil }
        return key
    }

    /// Settings must never create an update offer, repair files or discard
    /// a user's choice. Follow the same encoder precedence as loadModels.
    func installedRevision(for model: FluidAudioModel) async -> ParakeetRevision? {
        let name = model.name
        guard !Task.isCancelled, let key = installedRevisionKey(for: model),
              let version = Self.modelVersionMap[name] else { return nil }
        let store = revisionStore(version)
        if key.receipt != nil {
            if receiptChecks[name]?.key != key {
                receiptChecks[name] = (key, Task.detached(priority: .utility) {
                    ParakeetInstallation.verifiedRevision(in: key.complete ? store.baseline : store.active,
                        complete: key.complete, refreshReceipt: false, supported: store.supported)
                })
            }
            guard let check = receiptChecks[name]?.check else { return nil }
            let revised = await check.value
            // Retry a temporary read failure when Settings refreshes.
            // ParakeetInstallation already caches confirmed digest failures.
            if revised == nil, receiptChecks[name]?.check == check { receiptChecks[name] = nil }
            guard !Task.isCancelled, key == installedRevisionKey(for: model) else { return nil }
            if key.complete || revised != nil { return revised }
        }
        guard let verified = try? await verifiedOriginal(for: name, in: store), verified == key.original,
              !Task.isCancelled, key == installedRevisionKey(for: model) else { return nil }
        return store.original
    }

    // Share an in-flight digest with the launch scan and all language rows.
    // Remember a stable mismatch too, so opening Settings repeatedly doesn't
    // re-read a large unknown encoder. Check again can retry a completed miss.
    private func verifiedOriginal(for name: String, in store: ParakeetRevisionStore,
                                  retry: Bool = false) async throws -> [LocalModelFile] {
        guard let files = store.original.snapshot(in: store.baseline) else { throw CocoaError(.fileReadCorruptFile) }
        if revisions[name]?.source == files { return files }
        let check: Task<Bool, Error>
        if let prior = originalChecks[name], prior.files == files, !(retry && prior.mismatch) {
            check = prior.check
        } else {
            check = Task.detached(priority: .utility) { [matchesOriginal] in
                let matches = try matchesOriginal(store.original, files)
                guard store.original.snapshot(in: store.baseline) == files else { throw CocoaError(.fileReadCorruptFile) }
                return matches
            }
            originalChecks[name] = OriginalCheck(files: files, check: check)
        }
        let matches: Bool
        do {
            matches = try await check.value
        } catch {
            if originalChecks[name]?.check == check { originalChecks[name] = nil }
            throw error
        }
        guard matches else {
            if originalChecks[name]?.check == check { originalChecks[name]?.mismatch = true }
            throw CocoaError(.fileReadCorruptFile)
        }
        return files
    }

    func revisionStatus(for model: FluidAudioModel) -> ParakeetRevisionStatus {
        let store = revisionStore(Self.asrVersion(for: model.name))
        var status = revisions[model.name] ?? ParakeetRevisionStatus(store)
        guard isFluidAudioModelDownloaded(model) else { return ParakeetRevisionStatus(store) }
        if let bundled = store.bundledRevision {
            var installed = ParakeetRevisionStatus(store)
            installed.installedRevision = bundled.id
            return installed
        }
        let active = store.activeRevision
        status.canRestore = active != nil
        status.installedRevision = active?.id ?? (status.source == nil ? nil : store.original.id)
        if active == nil, status.updateAvailable, !status.isUpdating, status.error == nil,
           FileManager.default.fileExists(atPath: store.active.appendingPathComponent("revision").path) {
            status.error = Self.revisionFailure(CocoaError(.fileReadCorruptFile))
        }
        return status
    }

    /// A local, offline check against known revisions. An unfamiliar export
    /// can keep running but never qualifies for replacement.
    func checkRevision(for model: FluidAudioModel, retry: Bool = true) async {
        let name = model.name
        guard let version = Self.modelVersionMap[name], isFluidAudioModelDownloaded(model),
              revisions[name]?.operation == nil else { return }
        let store = revisionStore(version)
        if version == .v3 {
            guard !store.hasBundledReceipt, canReuseVocabulary(in: store) else { return }
        }
        if let source = revisions[name]?.source, source == store.original.snapshot(in: store.baseline) { return }
        let id = UUID()
        var status = ParakeetRevisionStatus(store)
        status.operation = id
        status.isChecking = true
        revisions[name] = status
        do {
            status.source = try await verifiedOriginal(for: name, in: store, retry: retry)
            try Task.checkCancellation()
        } catch {
            status.source = nil
            if !Task.isCancelled { status.error = "Couldn’t verify the installed encoder. Your model is unchanged." }
        }
        guard revisions[name]?.operation == id else { return }
        status.isChecking = false
        status.operation = nil
        revisions[name] = status
    }

    /// The update only replaces the encoder. A broken vocabulary needs a
    /// full repair, and downloading the same encoder again cannot fix it.
    private func canReuseVocabulary(in store: ParakeetRevisionStore) -> Bool {
        do {
            _ = try ParakeetInstallation.vocabulary(in: store.baseline, version: .v3)
            return true
        } catch {
            guard !Task.isCancelled else { return false }
            let name = DictationLanguage.parakeetV3
            var status = revisions[name] ?? ParakeetRevisionStatus(store)
            status.source = nil
            status.error = "Couldn’t verify the installed vocabulary. Your model is unchanged."
            revisions[name] = status
            reportLoadFailure(error, for: .v3)
            return false
        }
    }

    @discardableResult
    func startRevisionUpdate(_ model: FluidAudioModel) -> Task<Void, Never>? {
        let name = model.name
        guard let version = Self.modelVersionMap[name], version == .v3,
              var status = revisions[name], status.operation == nil,
              let source = status.source, revisionStatus(for: model).updateAvailable else { return nil }
        let store = revisionStore(version)
        // The offer may have been left open while the files changed.
        guard canReuseVocabulary(in: store) else { return nil }
        let id = UUID()
        status.operation = id
        status.isUpdating = true
        status.error = nil
        status.progress = 0
        revisions[name] = status
        let task = Task { [self] in
            defer {
                if revisions[name]?.operation == id {
                    revisionTasks[name] = nil
                    revisions[name]?.operation = nil
                    revisions[name]?.isUpdating = false
                    revisions[name]?.progress = nil
                }
            }
            do {
                try Task.checkCancellation()
                let staging = try store.stagingDirectory()
                defer { try? FileManager.default.removeItem(at: staging) }
                // First use can seed a private Dev copy between the initial
                // revision check and the update, or during the transfer.
                var verified = source
                if verified != store.original.snapshot(in: store.baseline) {
                    verified = try await store.original.verify(in: store.baseline)
                }
                try await store.prepare(in: staging, beforeTrial: {
                    try await self.waitForIdle(name, operation: id)
                }) { [weak self] value in
                    Task { @MainActor [weak self] in
                        guard let self, self.revisions[name]?.operation == id,
                              let previous = self.revisions[name]?.progress, value > previous else { return }
                        self.revisions[name]?.progress = value < 1 ? value : nil
                    }
                }
                let current = revisionStore(version)
                if current.baseline != store.baseline {
                    verified = try await current.original.verify(in: current.baseline)
                }
                try await waitForIdle(name, operation: id)
                guard isFluidAudioModelDownloaded(model) else { return }
                try current.activate(staging, replacing: verified)
                revisions[name]?.source = verified
                onModelsChanged?()
            } catch {
                guard revisions[name]?.operation == id, !Task.isCancelled else { return }
                // A trial loads the shared vocabulary, which may have changed
                // during the transfer. Distinguish that from a bad candidate.
                if case CocoaError.fileReadCorruptFile = error,
                   !canReuseVocabulary(in: revisionStore(version)) { return }
                revisions[name]?.error = Self.revisionFailure(error)
            }
        }
        revisionTasks[name] = task
        return task
    }

    nonisolated static func revisionFailure(_ error: Error) -> String {
        switch error {
        case CocoaError.fileWriteOutOfSpace:
            "Free up some space on this Mac, then retry the update."
        case CocoaError.fileReadCorruptFile:
            "Couldn’t verify the update. Your original model is still available."
        case URLError.notConnectedToInternet, URLError.networkConnectionLost, URLError.timedOut:
            "The connection was interrupted. Check your network and try again."
        default:
            "Couldn’t install the update. The original model is still available."
        }
    }

    func cancelRevisionUpdate(_ model: FluidAudioModel) {
        revisionTasks[model.name]?.cancel()
    }

    /// Recording can also start while Core ML tests the candidate.
    private func waitForIdle(_ name: String, operation: UUID) async throws {
        defer {
            if revisions[name]?.operation == operation, revisions[name]?.isWaitingForIdle == true {
                revisions[name]?.isWaitingForIdle = false
            }
        }
        while true {
            try Task.checkCancellation()
            guard revisions[name]?.operation == operation else { throw CancellationError() }
            if isIdle() { return }
            if revisions[name]?.isWaitingForIdle == false { revisions[name]?.isWaitingForIdle = true }
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    func restoreOriginalRevision(_ model: FluidAudioModel) throws {
        guard Self.modelVersionMap[model.name] == .v3,
              revisions[model.name]?.operation == nil,
              revisionStatus(for: model).canRestore else { return }
        guard isIdle() else { throw RevisionError.busy }
        let store = revisionStore(.v3)
        guard let source = revisions[model.name]?.source, source == store.original.snapshot(in: store.baseline)
        else { throw CocoaError(.fileReadCorruptFile) }
        try store.removeUpdate()
        revisions[model.name]?.error = nil
        onModelsChanged?()
    }

    private func clearRevision(for name: String) {
        revisionTasks.removeValue(forKey: name)?.cancel()
        originalChecks.removeValue(forKey: name)?.check.cancel()
        receiptChecks[name] = nil
        revisions[name] = nil
    }

    private func revisionLoadFailed() {
        let name = DictationLanguage.parakeetV3
        if revisions[name] == nil { revisions[name] = ParakeetRevisionStatus(revisionStore(.v3)) }
        revisions[name]?.error = "Couldn’t load the update. Switched back to the original model."
    }
}
#endif
