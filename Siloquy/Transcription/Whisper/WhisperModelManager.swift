import Foundation
import os
import SwiftUI

// MARK: - WhisperModelFile

struct WhisperModelFile: Identifiable {
    let id = UUID()
    let name: String
    let url: URL
    var coreMLEncoderURL: URL? // Path to the unzipped .mlmodelc directory
    var isCoreMLDownloaded: Bool { coreMLEncoderURL != nil }
}

// MARK: - WhisperModelManager

@MainActor
class WhisperModelManager: ObservableObject {
    @Published var availableModels: [WhisperModelFile] = []
    @Published var downloadProgress: [String: Double] = [:]
    #if SILOQUY_REDESIGN
    @Published private(set) var downloadErrors: [String: String] = [:]
    @Published private(set) var needsRepair: Set<String> = []
    private var invalidFiles: [String: Date] = [:]
    #endif
    private var progressIDs: [String: UUID] = [:]
    @Published var whisperContext: WhisperContext?
    @Published var isModelLoaded = false
    @Published var loadedWhisperModel: WhisperModelFile?
    @Published var isModelLoading = false

    let modelsDirectory: URL
    let whisperPrompt = WhisperPrompt()

    /// Called when a model is deleted, passing the model name.
    /// TranscriptionModelManager listens to clear currentTranscriptionModel if needed.
    var onModelDeleted: ((String) -> Void)?

    /// Called after a new model is added (downloaded or imported) so
    /// TranscriptionModelManager can rebuild allAvailableModels.
    var onModelsChanged: (() -> Void)?

    let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "WhisperModelManager")

    init(modelsDirectory: URL) {
        self.modelsDirectory = modelsDirectory
        #if SILOQUY_REDESIGN
        if let data = try? Data(contentsOf: failureRecord),
           let failures = try? PropertyListDecoder().decode([String: Date].self, from: data) {
            invalidFiles = failures
        }
        #endif
    }

    // MARK: - Model Directory Management

    func createModelsDirectoryIfNeeded() {
        do {
            try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true, attributes: nil)
        } catch {
            logError("Error creating models directory", error)
        }
    }

    func loadAvailableModels() {
        #if SILOQUY_REDESIGN
        let models = TranscriptionModelRegistry.appModels.compactMap { $0 as? WhisperModel }
        var repairs = needsRepair
        var available = [WhisperModelFile]()
        for model in models {
            let url = modelsDirectory.appendingPathComponent(model.filename)
            let present = FileManager.default.fileExists(atPath: url.path)
            let previous = availableModels.first { $0.url == url }
            guard present, Self.isValidModel(at: url, model: model),
                  !failedToLoad(model.name, at: url) else {
                if present || previous != nil { repairs.insert(model.name) }
                continue
            }
            repairs.remove(model.name)
            available.append(previous ?? WhisperModelFile(name: model.name, url: url))
        }
        if availableModels.map(\.url) != available.map(\.url) { availableModels = available }
        if repairs != needsRepair { needsRepair = repairs }
        #else
        do {
            let fileURLs = try FileManager.default.contentsOfDirectory(at: modelsDirectory, includingPropertiesForKeys: nil)
            availableModels = fileURLs.compactMap { url in
                guard url.pathExtension == "bin" else { return nil }
                return WhisperModelFile(name: url.deletingPathExtension().lastPathComponent, url: url)
            }
        } catch {
            logError("Error loading available models", error)
        }
        #endif
    }

    #if SILOQUY_REDESIGN
    // Keep the failure with this installation. Relaunching cannot turn a
    // rejected model into a working one, but replacing its file can.
    private var failureRecord: URL { modelsDirectory.appendingPathComponent("RejectedModels.plist") }

    private func saveFailures() {
        guard let data = try? PropertyListEncoder().encode(invalidFiles) else { return }
        try? data.write(to: failureRecord, options: .atomic)
    }

    /// Fast checks before each use. The real loader still verifies the model
    /// after a download and can reject an intact header with damaged weights.
    nonisolated static func isValidModel(at url: URL, model: WhisperModel) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let count = values.fileSize,
              let revision = WhisperRevision.named(model.name),
              Int64(count) >= revision.minimumInstalledBytes,
              let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        // GGML_FILE_MAGIC, little-endian.
        return (try? file.read(upToCount: 4)) == Data([0x6c, 0x6d, 0x67, 0x67])
    }

    private func failedToLoad(_ name: String, at url: URL) -> Bool {
        guard let failed = invalidFiles[name] else { return false }
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate == failed
    }

    func isUsable(_ name: String) -> Bool {
        availableModels.contains { $0.name == name } && !needsRepair.contains(name)
    }

    func markForRepair(_ name: String) {
        guard let file = availableModels.first(where: { $0.name == name }) else { return }
        invalidFiles[name] = (try? file.url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        saveFailures()
        needsRepair.insert(name)
        availableModels.removeAll { $0.name == name }
        onModelsChanged?()
    }

    func verifyInstalledModel(_ model: WhisperModel) async throws {
        let file = modelsDirectory.appendingPathComponent(model.filename)
        do {
            guard Self.isValidModel(at: file, model: model) else { throw VoiceInkEngineError.modelLoadFailed }
            let context = try await WhisperContext.createContext(path: file.path)
            await context.releaseResources()
        } catch {
            try Task.checkCancellation()
            markForRepair(model.name)
            throw error
        }
    }
    #endif

    // MARK: - Model Loading

    func loadModel(_ model: WhisperModelFile) async throws {
        guard whisperContext == nil else { return }

        isModelLoading = true
        defer { isModelLoading = false }

        do {
            whisperContext = try await WhisperContext.createContext(path: model.url.path)

            #if SILOQUY_REDESIGN
            let currentPrompt = WhisperPrompt.builtInPrompt(for: SpeechRequest.selectedLanguage)
            #else
            let currentPrompt = UserDefaults.standard.string(forKey: "TranscriptionPrompt") ?? whisperPrompt.transcriptionPrompt
            #endif
            await whisperContext?.setPrompt(currentPrompt)

            isModelLoaded = true
            loadedWhisperModel = model
        } catch {
            #if SILOQUY_REDESIGN
            markForRepair(model.name)
            #endif
            throw VoiceInkEngineError.modelLoadFailed
        }
    }

    // MARK: - Model Download & Management

    func downloadModel(_ model: WhisperModel) async {
        // Several languages can share a download, even across setup and Languages.
        let key = model.name + "_main"
        guard downloadProgress[key] == nil else { return }
        #if SILOQUY_REDESIGN
        downloadErrors[model.name] = nil
        #endif
        let request = UUID()
        progressIDs[model.name] = request
        downloadProgress[key] = 0
        defer {
            progressIDs[model.name] = nil
            downloadProgress[key] = nil
        }
        do {
            guard let revision = WhisperRevision.named(model.name) else { throw CocoaError(.featureUnsupported) }
            #if SILOQUY_REDESIGN
            try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
            try DevSpeechPreparation.checkSpace(for: revision.downloadBytes * 2, at: modelsDirectory)
            #endif
            let whisperModel = try await revision.install(in: modelsDirectory) { [weak self] value in
                Task { @MainActor [weak self] in
                    guard let self, self.progressIDs[model.name] == request else { return }
                    self.downloadProgress[key] = max(value, self.downloadProgress[key] ?? 0)
                }
            }
            #if SILOQUY_REDESIGN
            if invalidFiles.removeValue(forKey: model.name) != nil { saveFailures() }
            needsRepair.remove(model.name)
            #endif
            availableModels.removeAll { $0.name == model.name }
            availableModels.append(whisperModel)
            onModelsChanged?()

            if revision.encoder != nil {
                WhisperModelWarmupCoordinator.shared.scheduleWarmup(for: model, whisperModelManager: self)
            }
        } catch {
            #if SILOQUY_REDESIGN
            downloadErrors[model.name] = Task.isCancelled ? nil : error.localizedDescription
            #else
            logError("Failed to download model", error)
            #endif
        }
    }

    func deleteModel(_ model: WhisperModelFile) async {
        do {
            try FileManager.default.removeItem(at: model.url)

            if let coreMLURL = model.coreMLEncoderURL {
                try? FileManager.default.removeItem(at: coreMLURL)
            } else {
                let coreMLDir = modelsDirectory.appendingPathComponent("\(model.name)-encoder.mlmodelc")
                if FileManager.default.fileExists(atPath: coreMLDir.path) {
                    try? FileManager.default.removeItem(at: coreMLDir)
                }
            }

            availableModels.removeAll { $0.id == model.id }

            // Notify TranscriptionModelManager to clear currentTranscriptionModel if it matches
            onModelDeleted?(model.name)
        } catch {
            logError("Error deleting model: \(model.name)", error)
        }
    }

    func unloadModel() {
        Task {
            await whisperContext?.releaseResources()
            whisperContext = nil
            isModelLoaded = false
        }
    }

    func clearDownloadedModels() async {
        for model in availableModels {
            do {
                try FileManager.default.removeItem(at: model.url)
            } catch {
                logError("Error deleting model during cleanup", error)
            }
        }
        availableModels.removeAll()
    }

    // MARK: - Resource Management

    /// Releases the WhisperContext and resets model-loaded state.
    /// Does NOT call serviceRegistry.cleanup() — that is VoiceInkEngine's responsibility.
    func cleanupResources() async {
        logger.notice("WhisperModelManager.cleanupResources: releasing whisper context")
        await whisperContext?.releaseResources()
        whisperContext = nil
        isModelLoaded = false
        logger.notice("WhisperModelManager.cleanupResources: completed")
    }

    // MARK: - Import Local Model

    func importWhisperModel(from sourceURL: URL) async {
        guard sourceURL.pathExtension.lowercased() == "bin" else { return }

        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let destinationURL = modelsDirectory.appendingPathComponent("\(baseName).bin")

        if FileManager.default.fileExists(atPath: destinationURL.path) {
            await NotificationManager.shared.showNotification(
                title: "A model named \(baseName).bin already exists",
                type: .warning,
                duration: 4.0
            )
            return
        }

        do {
            try FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)

            let newWhisperModel = WhisperModelFile(name: baseName, url: destinationURL)
            availableModels.append(newWhisperModel)

            onModelsChanged?()

            await NotificationManager.shared.showNotification(
                title: "Imported \(destinationURL.lastPathComponent)",
                type: .success,
                duration: 3.0
            )
        } catch {
            logError("Failed to import local model", error)
            await NotificationManager.shared.showNotification(
                title: "Failed to import model: \(error.localizedDescription)",
                type: .error,
                duration: 5.0
            )
        }
    }

    // MARK: - Helpers

    private func logError(_ message: String, _ error: Error) {
        logger.error("❌ \(message, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
}

// MARK: - WhisperModelProvider

extension WhisperModelManager: WhisperModelProvider {}

// MARK: - Download Progress View

struct DownloadProgressView: View {
    let modelName: String
    let downloadProgress: [String: Double]
    var isOptimizing = false

    @Environment(\.colorScheme) private var colorScheme

    private var totalProgress: Double {
        isOptimizing ? 1 : (downloadProgress[modelName + "_main"] ?? 0)
    }

    private var downloadPhase: String {
        isOptimizing ? "Optimizing model for your device" : "Downloading \(modelName) Model"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(downloadPhase)
                    .lineLimit(1)

                Spacer()

                Text("\(Int(totalProgress * 100))%")
                    .fontDesign(.monospaced)
            }
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(Color(.secondaryLabelColor))

            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color(.separatorColor).opacity(0.3))
                        .frame(height: 6)

                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color(.controlAccentColor))
                        .frame(width: max(0, min(geometry.size.width * totalProgress, geometry.size.width)), height: 6)
                }
            }
            .frame(height: 6)
        }
        .padding(.vertical, 4)
        .animation(.smooth, value: totalProgress)
    }
}
