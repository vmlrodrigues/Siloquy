import Foundation
import SwiftUI
import AVFoundation
import SwiftData
import os

@MainActor
class AudioTranscriptionManager: ObservableObject {
    static let shared = AudioTranscriptionManager()

    // MARK: - Published State

    @Published var queue: [AudioFileQueueItem] = []
    @Published var isProcessingQueue = false
    @Published var lastCompletedItemId: UUID?
    #if SILOQUY_REDESIGN
    @Published var fileOutput: FileOutput?
    @Published private(set) var isStopping = false
    @Published private(set) var isRetrying = false
    var isProcessingAudio: Bool { isProcessingQueue || isRetrying }

    func beginRetry() throws {
        guard !DictationLanguageManager.shared.isPreparingOffline else {
            throw EnhancementError.customError("Wait for offline setup to finish before retrying.")
        }
        guard !isProcessingAudio, !DictationLanguageManager.shared.recorderBusy else {
            throw EnhancementError.customError("Finish the current recording or file before retrying.")
        }
        isRetrying = true
    }

    func endRetry() {
        isRetrying = false
        DictationLanguageManager.shared.refreshSpeechModels()
    }

    var hasTemporaryResults: Bool { queue.contains(where: \.isTemporary) }

    /// Update snapshots on a successful History edit or undo. Temporary file
    /// results have no history ID and are never linked to another transcript.
    func refreshHistory(_ transcript: Transcription) {
        for item in queue where item.transcription?.historyID == transcript.id {
            item.transcription = item.transcription?.refreshed(from: transcript)
        }
    }

    func forgetHistory(_ ids: Set<UUID>) {
        guard !queue.isEmpty else { return }
        queue.removeAll { item in
            guard let id = item.transcription?.historyID else { return false }
            return ids.contains(id)
        }
        if let lastCompletedItemId, !queue.contains(where: { $0.id == lastCompletedItemId }) {
            self.lastCompletedItemId = nil
        }
        if queue.isEmpty { fileOutput = nil }
    }
    #endif

    // MARK: - Private

    private var processingTask: Task<Void, Never>?
    private var processingGeneration: UInt64 = 0
    private let audioProcessor = AudioProcessor()
    private let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "AudioTranscriptionManager")

    init() {}

    // MARK: - Queue Management

    /// Add one or more audio file URLs to the queue. Invalid files are silently skipped.
    func addToQueue(urls: [URL]) {
        for url in urls {
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            guard SupportedMedia.isSupported(url: url) else { continue }

            // Avoid adding the same file path twice if it's already pending/processing
            let path = url.standardizedFileURL.path
            if queue.contains(where: { $0.url.standardizedFileURL.path == path && !$0.status.isTerminal }) {
                continue
            }

            let item = AudioFileQueueItem(url: url)
            queue.append(item)
        }
    }

    /// Remove a pending item from the queue.
    func removeFromQueue(id: UUID) {
        guard let index = queue.firstIndex(where: { $0.id == id }) else { return }
        let item = queue[index]

        // Only allow removing pending items
        guard case .pending = item.status else { return }

        queue.remove(at: index)
        #if SILOQUY_REDESIGN
        if queue.isEmpty { fileOutput = nil }
        #endif
    }

    /// Clear all items from the queue, cancelling any in-progress work.
    func clearAll() {
        cancelProcessing()
        queue.removeAll()
        lastCompletedItemId = nil
        #if SILOQUY_REDESIGN
        fileOutput = nil
        #endif
    }

    // Snapshot only the files the user asked to process. A retry keeps its
    // original error until the model has been checked and work actually starts.
    func itemsForProcessing(retrying id: UUID?) -> [AudioFileQueueItem] {
        guard !isProcessingQueue else { return [] }
        if let id {
            guard let item = queue.first(where: { $0.id == id }),
                  case .failed = item.status else { return [] }
            return [item]
        }
        return queue.filter { $0.status == .pending }
    }

    func startProcessing(modelContext: ModelContext, engine: VoiceInkEngine, retrying id: UUID? = nil) {
        let items = itemsForProcessing(retrying: id)
        guard !items.isEmpty else { return }
        #if SILOQUY_REDESIGN
        guard engine.recordingState == .idle, !isRetrying else {
            NotificationManager.shared.showNotification(title: "Finish the current recording or retry before transcribing files.", type: .warning)
            return
        }
        let languages = DictationLanguageManager.shared
        guard !languages.isPreparingOffline else {
            NotificationManager.shared.showNotification(title: "Wait for offline setup to finish before transcribing.", type: .warning)
            return
        }
        let source = languages.current
        let options = fileOutput ?? FileOutput(service: engine.enhancementService)
        let action = options.action(from: engine.enhancementService?.allPrompts ?? [])
        if options.enhance && action == nil {
            NotificationManager.shared.showNotification(title: "That file output is unavailable. Choose another output.", type: .warning)
            return
        }
        if options.enhance && engine.enhancementService?.getAIService()?.gemmaService.needsSetup != false {
            NotificationManager.shared.showNotification(
                title: "Choose Original or set up the selected output in Settings → Writing tools.", type: .warning
            )
            return
        }
        fileOutput = options
        #else
        let action: CustomPrompt? = nil
        #endif
        isProcessingQueue = true
        processingGeneration &+= 1
        let generation = processingGeneration

        processingTask = Task { [weak self] in
            guard let self else { return }

            for item in items {
                guard !Task.isCancelled else { break }
                guard self.queue.contains(where: { $0 === item }) else { continue }
                #if SILOQUY_REDESIGN
                // A long queue can outlive a system-managed Apple asset.
                // Pin each file's verified model and code without switching Home.
                await languages.refreshSpeechModels(for: source)
                guard !Task.isCancelled else { break }
                guard self.queue.contains(where: { $0 === item }) else { continue }
                let state = languages.state(of: source)
                guard state.isReady, let selected = state.selected, let code = source.languageCode(for: selected) else {
                    NotificationManager.shared.showNotification(title: "Set up \(source.nativeName) in Languages.", type: .warning)
                    break
                }
                await SpeechRequest.$languageCode.withValue(code) {
                    await self.processItem(item, modelContext: modelContext, engine: engine, action: action, model: selected)
                }
                #else
                await self.processItem(item, modelContext: modelContext, engine: engine, action: action,
                                       model: engine.transcriptionModelManager.currentTranscriptionModel)
                #endif
            }

            if self.processingGeneration == generation {
                #if SILOQUY_REDESIGN
                self.isStopping = false
                self.processingTask = nil
                #endif
                self.isProcessingQueue = false
                #if SILOQUY_REDESIGN
                languages.refreshSpeechModels()
                #endif
            }
        }
    }

    func cancelProcessing() {
        #if SILOQUY_REDESIGN
        // Keep the queue busy until the in-flight transcriber has actually stopped.
        guard isProcessingQueue else { return }
        isStopping = true
        processingTask?.cancel()
        #else
        processingTask?.cancel()
        processingTask = nil
        isProcessingQueue = false

        // Reset any in-progress items back to pending
        for item in queue {
            if case .processing = item.status {
                item.status = .pending
            }
        }
        #endif
    }

    var hasPendingItems: Bool {
        queue.contains { if case .pending = $0.status { return true }; return false }
    }

    // MARK: - Private

    private func processItem(_ item: AudioFileQueueItem, modelContext: ModelContext, engine: VoiceInkEngine,
                             action: CustomPrompt?, model: (any TranscriptionModel)?) async {
        #if SILOQUY_REDESIGN
        let sourceLanguage = DictationLanguageManager.shared.current
        #else
        let sourceLanguage: DictationLanguage? = nil
        #endif
        let previousStatus = item.status
        let serviceRegistry = TranscriptionServiceRegistry(
            modelProvider: engine.whisperModelManager,
            modelsDirectory: engine.whisperModelManager.modelsDirectory,
            modelContext: modelContext
        )

        do {
            guard let currentModel = model else {
                throw TranscriptionError.noModelSelected
            }

            // Phase: Loading
            item.status = .processing(phase: .loading)
            try Task.checkCancellation()

            // Phase: Processing Audio
            item.status = .processing(phase: .processingAudio)

            let accessing = item.url.startAccessingSecurityScopedResource()
            defer { if accessing { item.url.stopAccessingSecurityScopedResource() } }

            let samples = try await audioProcessor.processAudioToSamples(item.url)
            try Task.checkCancellation()

            let audioAsset = AVURLAsset(url: item.url)
            let duration = CMTimeGetSeconds(try await audioAsset.load(.duration))

            #if SILOQUY_REDESIGN
            let policy = DevRetentionPolicy.current
            let permanentURL = try TranscriptionAutoCleanupService.shared.recordingURL(for: policy, isImport: true)
            var keepRecording = false
            defer {
                if !keepRecording { TranscriptionAutoCleanupService.shared.discardRecording(at: permanentURL) }
            }
            #else
            let recordingsDirectory = AppContainer.supportDirectory
                .appendingPathComponent("Recordings")

            let fileName = "transcribed_\(UUID().uuidString).wav"
            let permanentURL = recordingsDirectory.appendingPathComponent(fileName)

            try FileManager.default.createDirectory(at: recordingsDirectory, withIntermediateDirectories: true)
            #endif
            try audioProcessor.saveSamplesAsWav(samples: samples, to: permanentURL)
            try Task.checkCancellation()

            // Phase: Transcribing
            item.status = .processing(phase: .transcribing)
            let transcriptionStart = Date()
            let result = try await serviceRegistry.transcribeWithLanguage(audioURL: permanentURL, model: currentModel)
            let transcriptionDuration = Date().timeIntervalSince(transcriptionStart)
            var text = TranscriptionOutputFilter.filter(result.text, languageCode: result.languageCode)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)

            if UserDefaults.standard.bool(forKey: "IsTextFormattingEnabled") {
                text = WhisperTextFormatter.format(text)
            }

            text = WordReplacementService.shared.applyReplacements(to: text, using: modelContext)
            let cleanedText = TranscriptionOutputFilter.applyUserCleanupPreferences(text)
            try Task.checkCancellation()

            // Handle enhancement if enabled
            var transcription: Transcription

            #if SILOQUY_REDESIGN
            guard !cleanedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw EnhancementError.customError("No speech detected.")
            }
            var writingLimit: WritingLimit?
            let shouldEnhance = action != nil
            if action?.isTranslation == true && engine.enhancementService?.isConfigured != true {
                throw EnhancementError.notConfigured
            }
            #else
            let shouldEnhance = engine.enhancementService?.isEnhancementEnabled == true
            #endif
            if let enhancementService = engine.enhancementService,
               shouldEnhance,
               enhancementService.isConfigured {
                item.status = .processing(phase: .enhancing)
                do {
                    let (enhancedText, enhancementDuration, promptName) = try await enhancementService.enhance(
                        text, transcriptionLanguageCode: result.languageCode, prompt: action,
                        sourceLanguage: sourceLanguage
                    )
                    transcription = Transcription(
                        text: cleanedText,
                        duration: duration,
                        enhancedText: enhancedText,
                        audioFileURL: permanentURL.absoluteString,
                        transcriptionModelName: currentModel.displayName,
                        aiEnhancementModelName: enhancementService.getAIService()?.currentModel,
                        promptName: promptName,
                        transcriptionDuration: transcriptionDuration,
                        enhancementDuration: enhancementDuration
                    )
                } catch {
                    try Task.checkCancellation()
                    #if SILOQUY_REDESIGN
                    writingLimit = error as? WritingLimit
                    if action?.isTranslation == true && writingLimit == nil {
                        throw EnhancementError.customError("Translation failed. Retry or choose Original.")
                    }
                    let fallback: String? = nil
                    #else
                    let fallback: String? = "Enhancement failed: \(error.localizedDescription)"
                    #endif
                    logger.error("Enhancement failed: \(error.localizedDescription, privacy: .public)")
                    transcription = Transcription(
                        text: cleanedText,
                        duration: duration,
                        enhancedText: fallback,
                        audioFileURL: permanentURL.absoluteString,
                        transcriptionModelName: currentModel.displayName,
                        promptName: nil,
                        transcriptionDuration: transcriptionDuration
                    )
                }
            } else {
                transcription = Transcription(
                    text: cleanedText,
                    duration: duration,
                    audioFileURL: permanentURL.absoluteString,
                    transcriptionModelName: currentModel.displayName,
                    promptName: nil,
                    transcriptionDuration: transcriptionDuration
                )
            }

            try Task.checkCancellation()
            #if SILOQUY_REDESIGN
            transcription.dictationLanguageID = sourceLanguage.id
            transcription.recordOutput(action)
            item.transcription = try Self.finishFile(transcription, policy: policy, in: modelContext,
                                                     refinementRequested: shouldEnhance && action?.isTranslation != true,
                                                     writingLimit: writingLimit) { message in
                NotificationManager.shared.showNotification(title: message, type: .warning, duration: 5)
            }
            keepRecording = !item.isTemporary
            #else
            modelContext.insert(transcription)
            try modelContext.save()
            NotificationCenter.default.post(name: .transcriptionCreated, object: transcription)
            NotificationCenter.default.post(name: .transcriptionCompleted, object: transcription)

            item.transcription = transcription
            #endif
            item.status = .completed
            lastCompletedItemId = item.id

        } catch {
            if Task.isCancelled {
                // Stopping a retry must not enrol the failed file in the next batch.
                item.status = previousStatus
            } else {
                logger.error("Transcription error: \(error.localizedDescription, privacy: .public)")
                item.status = .failed(message: error.localizedDescription)
            }
        }

        await serviceRegistry.cleanup()
    }

    #if SILOQUY_REDESIGN
    /// Immediate deletion means the file result belongs only to the open list.
    /// Don't persist it briefly or leave the working copy of the audio behind.
    static func finishFile(_ transcript: Transcription, policy: DevRetentionPolicy, in context: ModelContext,
                           refinementRequested: Bool = false,
                           writingLimit: WritingLimit? = nil,
                           warn: (String) -> Void = { _ in }) throws -> AudioFileQueueItem.Result {
        transcript.transcriptionStatus = TranscriptionStatus.completed.rawValue
        let warning = writingLimit.map { "Original only. \($0.advice)" }
            ?? (refinementRequested && transcript.historyEnhancedText == nil ? "Couldn’t refine this file." : nil)
        if case .history(let minutes) = policy, minutes <= 0 {
            if let warning { warn("\(warning)\nCopy the original before clearing the list.") }
            return .init(transcript, saved: false, writingWarning: warning)
        }
        context.insert(transcript)
        do {
            try context.save()
        } catch {
            context.delete(transcript)
            throw error
        }
        let result = AudioFileQueueItem.Result(transcript, saved: true, writingWarning: warning)
        if let warning { warn("\(warning)\nSaved the original transcript to History.") }
        NotificationCenter.default.post(name: .transcriptionCreated, object: transcript)
        NotificationCenter.default.post(name: .transcriptionCompleted, object: transcript)
        return result
    }
    #endif
}

enum TranscriptionError: Error, LocalizedError {
    case noModelSelected
    case transcriptionCancelled

    var errorDescription: String? {
        switch self {
        case .noModelSelected:
            #if SILOQUY_REDESIGN
            return "Finish setting up your dictation language in Languages."
            #else
            return "No transcription model selected"
            #endif
        case .transcriptionCancelled:
            return "Transcription was cancelled"
        }
    }
}


#if SILOQUY_REDESIGN
/// A file queue owns its output settings independently of the live recorder.
struct FileOutput: Equatable {
    var enhance: Bool
    var promptID: UUID?

    init(enhance: Bool, promptID: UUID?) {
        self.enhance = enhance
        self.promptID = promptID
    }

    @MainActor init(service: AIEnhancementService?) {
        let output = service?.output(for: .idle)
        self.init(enhance: output != nil, promptID: output?.id)
    }

    func action(from prompts: [CustomPrompt]) -> CustomPrompt? {
        guard enhance else { return nil }
        return prompts.first { $0.id == promptID && PredefinedPrompts.isBuiltIn($0) }
    }
}
#endif
