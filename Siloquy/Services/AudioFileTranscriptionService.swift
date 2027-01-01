import Foundation
import SwiftUI
import AVFoundation
import SwiftData
import os

@MainActor
class AudioTranscriptionService: ObservableObject {
    @Published var isTranscribing = false
    @Published var currentError: TranscriptionError?

    private let modelContext: ModelContext
    private let enhancementService: AIEnhancementService?
    #if !SILOQUY_REDESIGN
    private let promptDetectionService = PromptDetectionService()
    #endif
    private let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "AudioTranscriptionService")
    private let serviceRegistry: TranscriptionServiceRegistry

    enum TranscriptionError: Error {
        case noAudioFile
        case transcriptionFailed
        case modelNotLoaded
        case invalidAudioFormat
    }

    #if SILOQUY_REDESIGN
    struct DiscardedRetry: LocalizedError {
        var errorDescription: String? { "Immediate deletion is on. The retry was discarded." }
    }
    #endif

    init(modelContext: ModelContext, engine: VoiceInkEngine) {
        self.modelContext = modelContext
        self.enhancementService = engine.enhancementService
        self.serviceRegistry = TranscriptionServiceRegistry(modelProvider: engine.whisperModelManager, modelsDirectory: engine.whisperModelManager.modelsDirectory, modelContext: modelContext)
    }

    init(modelContext: ModelContext, serviceRegistry: TranscriptionServiceRegistry, enhancementService: AIEnhancementService?) {
        self.modelContext = modelContext
        self.enhancementService = enhancementService
        self.serviceRegistry = serviceRegistry
    }
    
    #if SILOQUY_REDESIGN
    /// Retry Last must reproduce the recording, even after Home or History
    /// changed. Older entries may lack the language or stable output ID.
    struct RetryRequest {
        let source: DictationLanguage
        let action: CustomPrompt?
        let needsConfirmation: Bool

        init(original: Transcription, current: DictationLanguage, choices: [CustomPrompt],
             fallback: CustomPrompt?) {
            source = original.historyLanguage ?? current
            let saved = original.recordedOutput
            // Early beta builds prefixed some output IDs. Reuse the action
            // but keep every word in the new transcription.
            let identifier = saved.map { $0.hasPrefix("voice.") ? String($0.dropFirst("voice.".count)) : $0 }
            let id = identifier.flatMap(UUID.init(uuidString:))
            let available = choices.filter(PredefinedPrompts.isBuiltIn)
            let known = available.first { $0.id == id }
            let raw = saved == "raw"
            // A recording made with a retired action needs a confirmed fallback.
            action = raw ? nil : known ?? fallback.flatMap { candidate in
                available.first { $0.id == candidate.id }
            }
            needsConfirmation = original.historyLanguage == nil || (!raw && known == nil)
        }

        enum Choice { case requested, raw, cancel }
        enum Reason: Equatable { case missingSettings, unavailable, failed, limited(WritingLimit) }

        func initialChoice(writingReady: Bool, ask: (Reason) -> Choice) -> Choice {
            if action != nil && !writingReady { return ask(.unavailable) }
            return needsConfirmation ? ask(.missingSettings) : .requested
        }

        @MainActor func confirm(_ reason: Reason, copy: Bool) -> Choice {
            let alert = NSAlert()
            let effect = copy ? "save a new transcript and copy it to your clipboard." : "save a new transcript in History."
            switch reason {
            case .missingSettings:
                alert.messageText = "Retry in \(source.nativeName) with \(action?.devActionTitle ?? "Original")?"
                alert.informativeText = "Some original settings are unavailable. This will " + effect
                alert.addButton(withTitle: "Retry")
            case .unavailable, .failed, .limited:
                if case .limited(let limit) = reason {
                    alert.messageText = limit.advice
                } else {
                    alert.messageText = reason == .unavailable ? "Gemma needs setup." : "Gemma couldn’t finish this retry."
                }
                alert.informativeText = "Use the original words in \(source.nativeName) without refinement or translation? This will " + effect
                alert.addButton(withTitle: reason == .unavailable ? "Retry without writing tools" : "Save original")
            }
            alert.addButton(withTitle: "Cancel")
            NSApp.activate(ignoringOtherApps: true)
            guard alert.runModal() == .alertFirstButtonReturn else { return .cancel }
            return reason == .missingSettings ? .requested : .raw
        }

        @MainActor func applyOutput(to item: Transcription, text: String, languageCode: String?,
                                    choice: Choice, using service: AIEnhancementService?,
                                    onFailure: (Reason) -> Choice) async throws -> Bool {
            guard choice != .cancel else { return false }
            item.recordDictation(source: source, action: nil)
            guard choice == .requested, let action else { return true }
            guard let service else { return onFailure(.failed) == .raw }
            do {
                let (enhanced, time, prompt) = try await service.enhance(
                    text, transcriptionLanguageCode: languageCode, prompt: action, sourceLanguage: source
                )
                guard !enhanced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw EnhancementError.invalidResponse
                }
                item.recordOutput(action)
                item.enhancedText = enhanced
                item.enhancementDuration = time
                item.aiEnhancementModelName = service.getAIService()?.currentModel
                item.promptName = prompt
                return true
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                return onFailure((error as? WritingLimit).map(Reason.limited) ?? .failed) == .raw
            }
        }
    }

    func retry(_ original: Transcription, copy: Bool) async throws -> Transcription? {
        let languages = DictationLanguageManager.shared
        let cleanup = TranscriptionAutoCleanupService.shared
        let files = AudioTranscriptionManager.shared
        guard cleanup.canSelect(original),
              let path = original.audioFileURL, let url = cleanup.playableRecording(path) else {
            throw EnhancementError.customError("The recording is no longer available.")
        }
        guard DevRetentionPolicy.current != .history(minutes: 0) else { throw DiscardedRetry() }
        try files.beginRetry()
        isTranscribing = true
        defer { files.endRetry(); isTranscribing = false }

        let source = original.historyLanguage ?? languages.current
        let languageID = original.dictationLanguageID
        func stillAvailable() -> Bool {
            cleanup.canSelect(original) && original.audioFileURL == path && cleanup.playableRecording(path) == url &&
                original.dictationLanguageID == languageID && DevRetentionPolicy.current != .history(minutes: 0)
        }
        await languages.refreshSpeechModels(for: source)
        guard stillAvailable() else { return nil }
        let request = RetryRequest(
            original: original, current: languages.current,
            choices: enhancementService?.historyPrompts(for: source) ?? [],
            fallback: source == languages.current ? enhancementService?.output(for: .idle) : nil
        )
        let state = languages.state(of: source)
        guard state.isReady, let model = state.selected, let code = source.languageCode(for: model) else {
            throw EnhancementError.customError("Set up \(source.nativeName) in Languages before retrying.")
        }
        let ready = enhancementService?.isConfigured == true &&
            enhancementService?.getAIService()?.gemmaService.needsSetup != true
        let choice = request.initialChoice(writingReady: ready) { reason in
            request.confirm(reason, copy: copy)
        }
        guard choice != .cancel, stillAvailable() else { return nil }
        let start = Date()
        let result = try await SpeechRequest.$languageCode.withValue(code) {
            try await serviceRegistry.transcribeWithLanguage(audioURL: url, model: model)
        }
        let elapsed = Date().timeIntervalSince(start)
        var text = TranscriptionOutputFilter.filter(result.text, languageCode: result.languageCode)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if UserDefaults.standard.bool(forKey: "IsTextFormattingEnabled") {
            text = WhisperTextFormatter.format(text)
        }
        text = WordReplacementService.shared.applyReplacements(to: text, using: modelContext)
        let raw = TranscriptionOutputFilter.applyUserCleanupPreferences(text)
        guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if TranscriptionOutputFilter.hasPotentialSpeech(result.text) {
                throw EnhancementError.customError("No words were left after filtering. Check the recording in History.")
            }
            throw EnhancementError.customError("No speech detected.")
        }
        let duration = CMTimeGetSeconds(try await AVURLAsset(url: url).load(.duration))
        let transcription = Transcription(
            text: raw, duration: duration, transcriptionModelName: model.displayName,
            transcriptionDuration: elapsed, transcriptionStatus: .completed
        )
        guard stillAvailable(), try await request.applyOutput(
            to: transcription, text: text, languageCode: result.languageCode,
            choice: choice, using: enhancementService,
            onFailure: { reason in stillAvailable() ? request.confirm(reason, copy: copy) : .cancel }
        ) else { return nil }
        // Never recreate an item the user deleted while recognition was running.
        try Task.checkCancellation()
        let policy = DevRetentionPolicy.current
        guard policy != .history(minutes: 0) else { throw DiscardedRetry() }
        guard stillAvailable() else {
            throw EnhancementError.customError("The original recording changed or was removed.")
        }
        let destination = try cleanup.recordingURL(for: policy, isImport: true)
        defer { cleanup.finishedRecording(at: destination) }
        transcription.audioFileURL = destination.absoluteString
        do {
            try FileManager.default.copyItem(at: url, to: destination)
            _ = try AudioTranscriptionManager.finishFile(transcription, policy: policy, in: modelContext)
        } catch {
            cleanup.discardRecording(at: destination)
            throw error
        }
        return transcription
    }
    #else
    func retranscribeAudio(from url: URL, using model: any TranscriptionModel) async throws -> Transcription {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw TranscriptionError.noAudioFile
        }
        
        await MainActor.run {
            isTranscribing = true
        }
        
        do {
            let transcriptionStart = Date()
            let result = try await serviceRegistry.transcribeWithLanguage(audioURL: url, model: model)
            let transcriptionDuration = Date().timeIntervalSince(transcriptionStart)
            var text = TranscriptionOutputFilter.filter(result.text, languageCode: result.languageCode)
            text = text.trimmingCharacters(in: .whitespacesAndNewlines)

            if UserDefaults.standard.bool(forKey: "IsTextFormattingEnabled") {
                text = WhisperTextFormatter.format(text)
            }

            text = WordReplacementService.shared.applyReplacements(to: text, using: modelContext)
            logger.notice("✅ Word replacements applied")
            let cleanedText = TranscriptionOutputFilter.applyUserCleanupPreferences(text)

            let audioAsset = AVURLAsset(url: url)
            let duration = CMTimeGetSeconds(try await audioAsset.load(.duration))
            let recordingsDirectory = AppContainer.supportDirectory
                .appendingPathComponent("Recordings")
            
            let fileName = "retranscribed_\(UUID().uuidString).wav"
            let permanentURL = recordingsDirectory.appendingPathComponent(fileName)
            
            do {
                try FileManager.default.copyItem(at: url, to: permanentURL)
            } catch {
                logger.error("❌ Failed to create permanent copy of audio: \(error.localizedDescription, privacy: .public)")
                isTranscribing = false
                throw error
            }
            
            let permanentURLString = permanentURL.absoluteString

            // Apply prompt detection for trigger words
            let originalText = cleanedText
            var promptDetectionResult: PromptDetectionService.PromptDetectionResult? = nil

            if let enhancementService = enhancementService, enhancementService.isConfigured {
                let detectionResult = await promptDetectionService.analyzeText(text, with: enhancementService)
                promptDetectionResult = detectionResult
                await promptDetectionService.applyDetectionResult(detectionResult, to: enhancementService)
            }

            // Apply AI enhancement if enabled
            if let enhancementService = enhancementService,
               enhancementService.isEnhancementEnabled,
               enhancementService.isConfigured {
                do {
                    let textForAI = promptDetectionResult?.processedText ?? text
                    let (enhancedText, enhancementDuration, promptName) = try await enhancementService.enhance(
                        textForAI, transcriptionLanguageCode: result.languageCode
                    )
                    let newTranscription = Transcription(
                        text: originalText,
                        duration: duration,
                        enhancedText: enhancedText,
                        audioFileURL: permanentURLString,
                        transcriptionModelName: model.displayName,
                        aiEnhancementModelName: enhancementService.getAIService()?.currentModel,
                        promptName: promptName,
                        transcriptionDuration: transcriptionDuration,
                        enhancementDuration: enhancementDuration
                    )
                    modelContext.insert(newTranscription)
                    do {
                        try modelContext.save()
                        NotificationCenter.default.post(name: .transcriptionCreated, object: newTranscription)
                        NotificationCenter.default.post(name: .transcriptionCompleted, object: newTranscription)
                    } catch {
                        logger.error("❌ Failed to save transcription: \(error.localizedDescription, privacy: .public)")
                    }

                    // Restore original prompt settings if AI was temporarily enabled
                    if let result = promptDetectionResult,
                       result.shouldEnableAI {
                        await promptDetectionService.restoreOriginalSettings(result, to: enhancementService)
                    }

                    await MainActor.run {
                        isTranscribing = false
                    }

                    return newTranscription
                } catch {
                    let newTranscription = Transcription(
                        text: originalText,
                        duration: duration,
                        audioFileURL: permanentURLString,
                        transcriptionModelName: model.displayName,
                        promptName: nil,
                        transcriptionDuration: transcriptionDuration
                    )
                    modelContext.insert(newTranscription)
                    do {
                        try modelContext.save()
                        NotificationCenter.default.post(name: .transcriptionCreated, object: newTranscription)
                        NotificationCenter.default.post(name: .transcriptionCompleted, object: newTranscription)
                    } catch {
                        logger.error("❌ Failed to save transcription: \(error.localizedDescription, privacy: .public)")
                    }

                    await MainActor.run {
                        isTranscribing = false
                    }

                    return newTranscription
                }
            } else {
                let newTranscription = Transcription(
                    text: originalText,
                    duration: duration,
                    audioFileURL: permanentURLString,
                    transcriptionModelName: model.displayName,
                    promptName: nil,
                    transcriptionDuration: transcriptionDuration
                )
                modelContext.insert(newTranscription)
                do {
                    try modelContext.save()
                    NotificationCenter.default.post(name: .transcriptionCompleted, object: newTranscription)
                } catch {
                    logger.error("❌ Failed to save transcription: \(error.localizedDescription, privacy: .public)")
                }

                await MainActor.run {
                    isTranscribing = false
                }

                return newTranscription
            }
        } catch {
            logger.error("❌ Transcription failed: \(error.localizedDescription, privacy: .public)")
            currentError = .transcriptionFailed
            isTranscribing = false
            throw error
        }
    }
    #endif
}
