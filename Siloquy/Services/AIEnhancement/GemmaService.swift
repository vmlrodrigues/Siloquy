import Foundation
import SwiftUI
import Combine
import CryptoKit
import LiteRTLM
import os

// MARK: - Local Model Catalogue

struct LocalModel: Identifiable {
    let id: String
    let displayName: String
    let detail: String          // shown below the name (compact metadata)
    let blurb: String           // one-line "what it's good for", shown in the picker
    let filename: String        // stored filename on disk
    let downloadURL: URL
    let fileSizeBytes: Int64
    let downloadSHA256: String?
    /// Appended verbatim to every user message (e.g. " /no_think" for Qwen3).
    let messageSuffix: String?

    init(id: String, displayName: String, detail: String, blurb: String = "", filename: String,
         downloadURL: URL, fileSizeBytes: Int64, downloadSHA256: String? = nil, messageSuffix: String? = nil) {
        self.id = id
        self.displayName = displayName
        self.detail = detail
        self.blurb = blurb
        self.filename = filename
        self.downloadURL = downloadURL
        self.fileSizeBytes = fileSizeBytes
        self.downloadSHA256 = downloadSHA256
        self.messageSuffix = messageSuffix
    }

    var formattedSize: String {
        let gb = Double(fileSizeBytes) / 1_073_741_824
        if gb >= 1 { return String(format: "%.1f GB", gb) }
        return String(format: "%.0f MB", Double(fileSizeBytes) / 1_048_576)
    }
}

// MARK: - Per-model download state

enum DownloadState: Equatable {
    case notDownloaded
    case downloading(Double)    // 0–1
    case downloaded
    case error(String)

    static func == (lhs: DownloadState, rhs: DownloadState) -> Bool {
        switch (lhs, rhs) {
        case (.notDownloaded, .notDownloaded): return true
        case (.downloading(let a), .downloading(let b)): return abs(a - b) < 0.001
        case (.downloaded, .downloaded): return true
        case (.error(let a), .error(let b)): return a == b
        default: return false
        }
    }
}

// MARK: - Engine state (applies to the active/selected model)

enum EngineState: Equatable {
    case notReady
    case initializing
    case ready
    case error(String)
}

// MARK: - GemmaService

@MainActor
class GemmaService: ObservableObject {

    // MARK: - Catalogue

    #if SILOQUY_REDESIGN
    // #107. The same filename on main can change underneath a released build.
    // Update the revision, byte count and SHA-256 together after testing LiteRT.
    private nonisolated static let e4bDownload = (
        revision: "f254b5ba6e36f7d89cc7892e268e9877bc20f0a0",
        bytes: Int64(3_659_530_240),
        sha256: "0b2a8980ce155fd97673d8e820b4d29d9c7d99b8fa6806f425d969b145bd52e0"
    )
    #else
    private nonisolated static let e4bDownload = (revision: "main", bytes: Int64(3_659_530_240), sha256: nil as String?)
    #endif

    nonisolated static let e4b = LocalModel(
        id: "gemma4-e4b",
        displayName: "Gemma 4 E4B",
        detail: "3.4 GB · Google · recommended",
        blurb: "The recommended model — clearly the strongest dictation cleanup in our testing. Needs ~4 GB of free memory; best on Macs with 16 GB or more.",
        filename: "gemma4-e4b-it.litertlm",
        downloadURL: URL(string: "https://huggingface.co/litert-community/gemma-4-E4B-it-litert-lm/resolve/\(e4bDownload.revision)/gemma-4-E4B-it.litertlm")!,
        fileSizeBytes: e4bDownload.bytes,
        downloadSHA256: e4bDownload.sha256
    )

    nonisolated static let catalog: [LocalModel] = [
        e4b,
        LocalModel(
            id: "gemma4-e2b",
            displayName: "Gemma 4 E2B",
            detail: "2.4 GB · Google · low-RAM fallback",
            blurb: "Lighter and faster for lower-memory Macs. Less reliable than E4B — give its output a quick glance, and pair it with a simple prompt.",
            filename: "gemma4-e2b-it.litertlm",
            downloadURL: URL(string: "https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it.litertlm")!,
            fileSizeBytes: 2_588_147_712
        ),
    ]

    /// Prompt resolution must use the same model as the engine, including when
    /// Dev is running beside an older set of saved preferences.
    nonisolated static var currentSelectedModelID: String {
        #if SILOQUY_REDESIGN
        e4b.id
        #else
        UserDefaults.standard.string(forKey: "localModelSelectedID") ?? catalog.first!.id
        #endif
    }

    // MARK: - Published state

    /// Download state for each model, keyed by LocalModel.id
    @Published var downloadStates: [String: DownloadState] = [:]

    /// Which model is selected (will be used for enhancement)
    @Published private(set) var selectedModelID: String

    /// Engine state for the currently selected model
    @Published var engineState: EngineState = .notReady

    // MARK: - Private

    private var engine: Engine?
    private var engineModelID: String?          // model the current engine was built from
    private var initialization: (id: UUID, modelID: String, task: Task<Void, Never>)?
    private var initializationWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    // UserDefaults is thread-safe, but this SDK does not mark it Sendable.
    nonisolated(unsafe) private let preferences: UserDefaults
    nonisolated private let fixedModel: LocalModel?
    nonisolated let modelDirectory: URL
    nonisolated private let readOnlyModelDirectory: URL?
    private var activationObserver: AnyCancellable?
    private let loadEngine: @Sendable (String) async throws -> Engine
    private let generate: @Sendable (Engine, String, String) async throws -> String
    private var downloadTasks: [String: Task<Void, Error>] = [:]
    /// The live URLSession per active download, kept reachable so cancelDownload can actually
    /// stop the network transfer (cancelling the Swift Task alone does not) — #30.
    private var downloadSessions: [String: URLSession] = [:]
    private var isGenerating = false            // single-flight: the engine runs one generation at a time
    private let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "GemmaService")

    // MARK: - Computed helpers (called from non-actor contexts too)

    nonisolated func modelPath(for model: LocalModel) -> URL {
        let local = modelDirectory.appendingPathComponent(model.filename)
        if let fallback = readOnlyModelDirectory?.appendingPathComponent(model.filename),
           !FileManager.default.fileExists(atPath: local.path),
           FileManager.default.fileExists(atPath: fallback.path) {
            return fallback
        }
        return local
    }

    nonisolated func isDownloaded(_ model: LocalModel) -> Bool {
        FileManager.default.fileExists(atPath: modelPath(for: model).path)
    }

    var selectedModel: LocalModel? {
        Self.catalog.first { $0.id == selectedModelID }
    }

    /// True when the selected model's file is present on disk.
    nonisolated var isModelDownloaded: Bool {
        if let fixedModel { return isDownloaded(fixedModel) }
        let id = preferences.string(forKey: "localModelSelectedID")
        let model = Self.catalog.first { $0.id == id } ?? Self.catalog.first!
        return isDownloaded(model)
    }

    // MARK: - Init

    nonisolated init(
        defaults: UserDefaults = .standard,
        modelDirectory: URL? = nil,
        readOnlyModelDirectory: URL? = nil,
        fixedModel: LocalModel? = nil,
        automaticallyInitialize: Bool = true,
        loadEngine: @escaping @Sendable (String) async throws -> Engine = {
            try await LocalEngineLoader.shared.load(modelPath: $0)
        },
        generate: @escaping @Sendable (Engine, String, String) async throws -> String = {
            try await GemmaService.generate(using: $0, text: $1, systemPrompt: $2)
        }
    ) {
        self.preferences = defaults
        let shared = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Siloquy/Models", isDirectory: true)
        #if LOCAL_BUILD
        // Reuse installed models without allowing a stale Download, Import
        // or Delete action to overwrite files owned by the released app.
        self.modelDirectory = modelDirectory ?? AppContainer.supportDirectory.appendingPathComponent("Models", isDirectory: true)
        self.readOnlyModelDirectory = modelDirectory == nil ? shared : readOnlyModelDirectory
        #else
        self.modelDirectory = modelDirectory ?? shared
        self.readOnlyModelDirectory = readOnlyModelDirectory
        #endif
        self.loadEngine = loadEngine
        self.generate = generate
        self.fixedModel = fixedModel
        if let fixedModel {
            // Pin only this instance. Leave earlier model preferences intact.
            _selectedModelID = Published(initialValue: fixedModel.id)
        } else {
            // Migrate selections pointing at removed catalog entries (#23).
            let savedID = defaults.string(forKey: "localModelSelectedID")
            let validID = savedID.flatMap { id in Self.catalog.first(where: { $0.id == id })?.id }
                          ?? Self.catalog.first!.id
            if validID != savedID {
                defaults.set(validID, forKey: "localModelSelectedID")
            }
            _selectedModelID = Published(initialValue: validID)
        }

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.refreshDownloadStates()
            self.activationObserver = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
                .sink { [weak self] _ in
                    Task { @MainActor in self?.refreshDownloadStates() }
                }
            // Auto-init engine if the selected model is already downloaded
            if automaticallyInitialize, let selected = self.selectedModel, self.isDownloaded(selected) {
                await self.initializeEngine()
            }
        }
    }

    // MARK: - Selection

    private func permits(_ model: LocalModel) -> Bool {
        fixedModel == nil || fixedModel?.id == model.id
    }

    func selectModel(_ model: LocalModel) async {
        guard fixedModel == nil, model.id != selectedModelID else { return }
        selectedModelID = model.id
        preferences.set(model.id, forKey: "localModelSelectedID")

        // Tear down engine if it was built for a different model
        if engineModelID != model.id {
            discardEngine()
        }

        if isDownloaded(model) {
            await initializeEngine()
        }
    }

    // MARK: - Download

    #if SILOQUY_REDESIGN
    private var downloadIDs: [String: UUID] = [:]

    var needsSetup: Bool {
        if case .error = engineState { return true }
        return !isModelDownloaded
    }

    func repairModel() {
        guard let model = selectedModel, case .error = engineState,
              !isGenerating, initialization == nil, isDownloaded(model) else { return }
        beginDownload(for: model)
    }

    /// Check only newly downloaded files. Stream off the main actor so Cancel
    /// remains available without loading several gigabytes into memory.
    nonisolated private static func verifyDownload(_ source: URL, for model: LocalModel) async throws {
        try Task.checkCancellation()
        let size = try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber
        guard let size, size.int64Value == model.fileSizeBytes else {
            throw GemmaError.downloadFailed("The file size doesn’t match the expected model. Try downloading it again.")
        }
        guard let expected = model.downloadSHA256 else { return }
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        var hash = SHA256()
        while true {
            try Task.checkCancellation()
            let data = try autoreleasepool { try file.read(upToCount: 4 * 1024 * 1024) }
            guard let chunk = data, !chunk.isEmpty else { break }
            hash.update(data: chunk)
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == expected else {
            throw GemmaError.downloadFailed("The model failed its integrity check. Try downloading it again.")
        }
    }

    /// Verify the replacement before touching the local copy. The shared
    /// production directory is only a read fallback, never a destination.
    func installDownload(_ source: URL, for model: LocalModel,
                         validate: (URL) -> Bool = { Capabilities(modelPath: $0.path) != nil }) async throws {
        let id = downloadIDs[model.id]
        try await Self.verifyDownload(source, for: model)
        try Task.checkCancellation()
        guard downloadIDs[model.id] == id else { throw CancellationError() }
        guard validate(source) else {
            throw GemmaError.downloadFailed("The downloaded model is incomplete or unreadable.")
        }
        guard !isGenerating, initialization == nil else { throw GemmaError.busy }
        let manager = FileManager.default
        let destination = modelDirectory.appendingPathComponent(model.filename)
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: source)
        } else {
            try manager.moveItem(at: source, to: destination)
        }
        if selectedModelID == model.id { discardEngine() }
    }
    #endif

    func refreshDownloadStates() {
        for model in Self.catalog where permits(model) {
            let state = downloadStates[model.id]
            if case .downloading = state { continue }
            let installed = isDownloaded(model)
            #if SILOQUY_REDESIGN
            // A failed repair deliberately keeps the previous file. Its
            // presence alone doesn't make the error go away on activation.
            if installed, case .error = state, case .error = engineState { continue }
            #endif
            if !installed {
                if engineModelID == model.id || initialization?.modelID == model.id {
                    discardEngine()
                }
                if case .error = state { continue }
            }
            let refreshed: DownloadState = installed ? .downloaded : .notDownloaded
            if state != refreshed { downloadStates[model.id] = refreshed }
        }
    }

    func startDownload(for model: LocalModel) {
        guard permits(model) else { return }
        refreshDownloadStates()
        guard !isDownloaded(model) else { return }
        beginDownload(for: model)
    }

    private func beginDownload(for model: LocalModel) {
        if case .downloading = downloadStates[model.id] { return }
        downloadTasks[model.id]?.cancel()
        #if SILOQUY_REDESIGN
        downloadIDs[model.id] = UUID()
        downloadStates[model.id] = .downloading(0)
        #endif
        downloadTasks[model.id] = Task {
            #if SILOQUY_REDESIGN
            guard !Task.isCancelled else { return }
            let id = downloadIDs[model.id]
            defer {
                if downloadIDs[model.id] == id {
                    downloadIDs[model.id] = nil
                    downloadTasks[model.id] = nil
                }
            }
            #endif
            do {
                try await performDownload(for: model)
            } catch is CancellationError {
                #if SILOQUY_REDESIGN
                guard downloadIDs[model.id] == id else { return }
                downloadStates[model.id] = isDownloaded(model) ? .downloaded : .notDownloaded
                #else
                self.downloadStates[model.id] = .notDownloaded
                #endif
            } catch {
                #if SILOQUY_REDESIGN
                guard downloadIDs[model.id] == id else { return }
                #endif
                self.downloadStates[model.id] = .error(error.localizedDescription)
            }
        }
    }

    func cancelDownload(for model: LocalModel) {
        guard permits(model) else { return }
        downloadTasks[model.id]?.cancel()
        downloadTasks[model.id] = nil
        // Actually stop the transfer. Cancelling the Swift Task leaves the URLSession
        // download running, so progress kept advancing and Cancel did nothing (#30).
        downloadSessions[model.id]?.invalidateAndCancel()
        downloadSessions[model.id] = nil
        #if SILOQUY_REDESIGN
        downloadIDs[model.id] = nil
        downloadStates[model.id] = isDownloaded(model) ? .downloaded : .notDownloaded
        #else
        downloadStates[model.id] = .notDownloaded
        #endif
    }

    private func performDownload(for model: LocalModel) async throws {
        try FileManager.default.createDirectory(at: modelDirectory, withIntermediateDirectories: true)
        #if SILOQUY_REDESIGN
        let id = downloadIDs[model.id]
        if let available = try modelDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, available < model.fileSizeBytes {
            throw GemmaError.downloadFailed("Free up \(model.formattedSize) on this Mac and try again.")
        }
        #endif
        downloadStates[model.id] = .downloading(0)

        let downloadedURL: URL
        do {
            downloadedURL = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                let delegate = ModelDownloadDelegate(
                    continuation: continuation,
                    onProgress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            // Ignore late callbacks after a cancel (session cleared) so a
                            // stale tick can't overwrite the "not downloaded" state.
                            guard let self, self.downloadSessions[model.id] != nil else { return }
                            #if SILOQUY_REDESIGN
                            guard self.downloadIDs[model.id] == id else { return }
                            #endif
                            self.downloadStates[model.id] = .downloading(progress)
                        }
                    }
                )
                let config = URLSessionConfiguration.default
                config.timeoutIntervalForResource = 3600
                let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
                delegate.session = session
                downloadSessions[model.id] = session
                session.downloadTask(with: model.downloadURL).resume()
            }
        } catch {
            #if SILOQUY_REDESIGN
            guard downloadIDs[model.id] == id else { throw CancellationError() }
            #endif
            downloadSessions[model.id] = nil
            // An invalidated/cancelled session surfaces as URLError.cancelled — treat it as a
            // cancellation so the catch in startDownload returns to "not downloaded" cleanly.
            if error is CancellationError || (error as? URLError)?.code == .cancelled {
                throw CancellationError()
            }
            throw error
        }
        #if SILOQUY_REDESIGN
        defer { try? FileManager.default.removeItem(at: downloadedURL) }
        guard downloadIDs[model.id] == id else { throw CancellationError() }
        downloadSessions[model.id] = nil
        try Task.checkCancellation()
        try await installDownload(downloadedURL, for: model)
        #else
        downloadSessions[model.id] = nil
        try Task.checkCancellation()
        let dest = modelDirectory.appendingPathComponent(model.filename)
        if FileManager.default.fileExists(atPath: dest.path) {
            try FileManager.default.removeItem(at: dest)
        }
        try FileManager.default.moveItem(at: downloadedURL, to: dest)
        #endif
        downloadStates[model.id] = .downloaded

        // Auto-init engine if this became the selected model
        if model.id == selectedModelID {
            await initializeEngine()
        }
    }

    // MARK: - Import

    func importModel(from sourceURL: URL, as model: LocalModel) {
        guard permits(model) else { return }
        do {
            try FileManager.default.createDirectory(at: modelDirectory, withIntermediateDirectories: true)
            let dest = modelDirectory.appendingPathComponent(model.filename)
            guard sourceURL.resolvingSymlinksInPath() != dest.resolvingSymlinksInPath() else {
                refreshDownloadStates()
                return
            }
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: sourceURL, to: dest)
            downloadStates[model.id] = .downloaded
            if model.id == selectedModelID {
                discardEngine()
                Task { await self.initializeEngine() }
            }
        } catch {
            downloadStates[model.id] = .error("Import failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Delete

    func deleteModel(_ model: LocalModel) {
        guard permits(model) else { return }
        if engineModelID == model.id || initialization?.modelID == model.id {
            discardEngine()
        }
        try? FileManager.default.removeItem(at: modelDirectory.appendingPathComponent(model.filename))
        downloadStates[model.id] = isDownloaded(model) ? .downloaded : .notDownloaded
    }

    // MARK: - Engine Initialization

    func initializeEngine() async {
        guard !Task.isCancelled else { return }
        guard let model = selectedModel, isDownloaded(model) else { return }
        #if SILOQUY_REDESIGN
        if case .downloading = downloadStates[model.id] { return }
        #endif

        // Already warm for this model
        if engineModelID == model.id, engineState == .ready { return }

        // Callers share service-owned warm-up. Cancelling one waiter must not
        // cancel the load or change readiness for other callers (#70).
        if let pending = initialization, pending.modelID == model.id {
            await waitForInitialization(pending.id)
            return
        }

        // Different model — tear down first
        if engineModelID != model.id {
            discardEngine()
        }

        engineState = .initializing
        let path = modelPath(for: model).path
        let modelID = model.id
        let id = UUID()
        let task = Task { @MainActor [weak self, loadEngine] in
            defer {
                if self?.initialization?.id == id {
                    self?.initialization = nil
                    self?.resumeInitializationWaiters()
                }
            }
            do {
                let newEngine = try await loadEngine(path)
                try Task.checkCancellation()
                guard let self, self.initialization?.id == id else { return }
                guard self.selectedModelID == modelID, self.isDownloaded(model) else {
                    self.engineState = .notReady
                    return
                }
                self.engine = newEngine
                self.engineModelID = modelID
                self.engineState = .ready
            } catch {
                guard let self, self.initialization?.id == id else { return }
                self.engineState = error is CancellationError ? .notReady
                    : .error("Engine init failed: \(error.localizedDescription)")
            }
        }
        initialization = (id, modelID, task)
        await waitForInitialization(id)
    }

    /// A caller may stop waiting without cancelling the service-owned load.
    /// Registration, completion and cancellation all run on the main actor,
    /// so each continuation is removed and resumed exactly once.
    private func waitForInitialization(_ id: UUID) async {
        let waiterID = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, initialization?.id == id else {
                    continuation.resume()
                    return
                }
                initializationWaiters[waiterID] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.initializationWaiters.removeValue(forKey: waiterID)?.resume()
            }
        }
    }

    private func resumeInitializationWaiters() {
        let waiters = initializationWaiters.values
        initializationWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    // MARK: - Engine recovery

    /// Tear the engine down so the next enhancement rebuilds a clean one.
    ///
    /// A local generation cancelled mid-decode (e.g. by a timeout) can leave the in-process
    /// LiteRT-LM engine wedged — every later request then hangs until the app is restarted.
    /// There's no reliable way to "unstick" it in place, so we drop the engine and let the
    /// next call reinitialise a fresh one.
    private func resetEngine(ifCurrent failedEngine: Engine) {
        // A generation can finish after selection has started a newer load.
        // Its failure owns only the engine captured by that generation.
        guard engine === failedEngine else { return }
        logger.notice("Resetting Gemma engine after a failed/timed-out generation; it will rebuild on the next request.")
        discardEngine()
    }

    private func discardEngine() {
        initialization?.task.cancel()
        initialization = nil
        resumeInitializationWaiters()
        engine = nil
        engineModelID = nil
        engineState = .notReady
    }

    // MARK: - Enhancement

    func enhance(_ text: String, withSystemPrompt systemPrompt: String, timeout: TimeInterval = 30) async throws -> String {
        guard let model = selectedModel, isDownloaded(model) else {
            throw GemmaError.modelNotDownloaded
        }

        // Single-flight: the in-process engine runs one generation at a time. A second
        // concurrent request (e.g. a new recording started mid-enhancement) would contend for
        // the same engine and corrupt both, so reject rather than overlap.
        guard !isGenerating else {
            throw GemmaError.busy
        }
        isGenerating = true
        defer { isGenerating = false }

        if engine == nil || engineState != .ready {
            await initializeEngine()
        }
        try Task.checkCancellation()
        guard selectedModelID == model.id else { throw CancellationError() }

        guard let engine, engineState == .ready else {
            throw GemmaError.initializationFailed("Engine is not available")
        }

        // Apply any model-specific message transformation (e.g. /no_think for Qwen3)
        let userText: String
        if let suffix = selectedModel?.messageSuffix {
            userText = text + suffix
        } else {
            userText = text
        }

        // Local inference is compute-bound with no network latency, so the caller's
        // network-oriented timeout (7s by default) is far too short and kills healthy long
        // dictations mid-decode — which is what wedges the engine. Give generation a generous,
        // length-aware budget instead; resetEngine() below is the safety net for a genuinely
        // hung engine.
        let localBudget = min(300, max(60, Double(userText.count) / 12))
        let effectiveTimeout = max(timeout, localBudget)

        do {
            return try await withThrowingTaskGroup(of: String.self) { group in
                group.addTask { [generate] in
                    try await generate(engine, userText, systemPrompt)
                }
                group.addTask {
                    try await Task.sleep(nanoseconds: UInt64(effectiveTimeout * 1_000_000_000))
                    throw GemmaError.timeout
                }
                guard let result = try await group.next() else {
                    group.cancelAll()
                    throw GemmaError.initializationFailed("No result returned from engine")
                }
                group.cancelAll()
                return result
            }
        } catch {
            // Timed out or errored mid-generation. A cancelled native generation can leave the
            // engine wedged, so tear it down — the next call rebuilds a clean engine and recovers
            // automatically (this previously required an app restart).
            resetEngine(ifCurrent: engine)
            throw error
        }
    }

    nonisolated private static func generate(using engine: Engine, text: String, systemPrompt: String) async throws -> String {
        let convConfig = ConversationConfig(systemMessage: Message(systemPrompt, role: .system))
        let conversation = try await engine.createConversation(with: convConfig)
        // Cancelling AsyncThrowingStream can finish iteration normally. Stop
        // native inference and throw so recovery does not reuse a busy engine.
        defer {
            if Task.isCancelled { try? conversation.cancel() }
        }
        try Task.checkCancellation()
        var result = ""
        for try await chunk in conversation.sendMessageStream(Message(text)) {
            result += chunk.toString
        }
        try Task.checkCancellation()
        return result
    }
}

// MARK: - URLSession Download Delegate

private final class ModelDownloadDelegate: NSObject, URLSessionDownloadDelegate {
    private let continuation: CheckedContinuation<URL, Error>
    private let onProgress: (Double) -> Void
    var session: URLSession?

    init(continuation: CheckedContinuation<URL, Error>, onProgress: @escaping (Double) -> Void) {
        self.continuation = continuation
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        if let httpResponse = downloadTask.response as? HTTPURLResponse,
           !(200..<300).contains(httpResponse.statusCode) {
            let code = httpResponse.statusCode
            let msg: String
            switch code {
            case 401: msg = "HTTP 401: Authentication required. The model may be gated."
            case 403: msg = "HTTP 403: Access denied. Accept the model licence on Hugging Face."
            default:  msg = "HTTP \(code): \(HTTPURLResponse.localizedString(forStatusCode: code))"
            }
            continuation.resume(throwing: GemmaError.downloadFailed(msg))
            self.session = nil
            return
        }
        let stableURL = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString + ".litertlm")
        do {
            try FileManager.default.moveItem(at: location, to: stableURL)
            continuation.resume(returning: stableURL)
        } catch {
            continuation.resume(throwing: error)
        }
        self.session = nil
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            continuation.resume(throwing: error)
            self.session = nil
        }
    }
}

// MARK: - Error Types

enum GemmaError: Error, LocalizedError {
    case modelNotDownloaded
    case downloadFailed(String)
    case initializationFailed(String)
    case timeout
    case busy

    var errorDescription: String? {
        switch self {
        case .modelNotDownloaded:
            #if SILOQUY_REDESIGN
            return "Download Gemma 4 E4B in Settings → Writing tools."
            #else
            return "No local model downloaded. Please download one in Settings → AI Provider."
            #endif
        case .downloadFailed(let msg):
            return "Download failed: \(msg)"
        case .initializationFailed(let msg):
            return "Engine initialisation failed: \(msg)"
        case .timeout:
            return "Local model enhancement timed out"
        case .busy:
            return "The local model is already processing another request."
        }
    }
}
