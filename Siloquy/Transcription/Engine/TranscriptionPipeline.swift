import Foundation
import SwiftData
import os

/// Handles the full post-recording pipeline:
/// transcribe → filter → format → word-replace → AI enhance → start paste + dismiss → save
@MainActor
class TranscriptionPipeline {
    private let modelContext: ModelContext
    private let serviceRegistry: TranscriptionServiceRegistry
    private let enhancementService: AIEnhancementService?
    #if !SILOQUY_REDESIGN
    private let promptDetectionService = PromptDetectionService()
    #endif
    private let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "TranscriptionPipeline")

    var licenseViewModel: LicenseViewModel

    #if SILOQUY_REDESIGN
    // Keep delivery separate from recognition. Tests exercise the complete
    // pipeline without touching the clipboard or showing a notification.
    var deliver: (String, () -> Bool) async -> CursorPaster.PasteResult = { text, shouldCancel in
        await CursorPaster.deliverDictation(text, shouldCancel: shouldCancel)
    }
    enum RefinementFailure {
        case missingModel, failed
        case limited(WritingLimit)

        var message: String {
            switch self {
            case .missingModel: "Kept your original wording. Download Gemma in Settings → Writing tools."
            case .failed: "Refinement failed. Kept your original wording."
            case .limited(let limit): "Kept your original wording. \(limit.advice)"
            }
        }
    }
    // The notification window holds one message. Keep the reason for raw
    // output with the action, including when a History save failed.
    enum DeliveryNotice: Equatable {
        case warning(String)
        case copy(text: String, title: String, rawFallback: Bool)
        case unsaved(text: String, title: String, rawFallback: Bool)
    }
    var reportDelivery: (DeliveryNotice) -> Void = { notice in
        switch notice {
        case .warning(let title):
            NotificationManager.shared.showNotification(context: .recordingResult, title: title, type: .warning, duration: 6)
        case let .copy(text, title, raw):
            CursorPaster.offerManualCopy(text, reason: title, rawFallback: raw, context: .recordingResult)
        case let .unsaved(text, title, raw):
            Task { @MainActor in
                UnsavedDictation.offer(text, title: title, copyLabel: raw ? "Copy original" : "Copy")
            }
        }
    }
    var reportRecognitionFailure: (Transcription, String) -> Void = { item, message in
        let retained = item.hasRecoverableRecording && DevRetentionPolicy.current != .history(minutes: 0)
        func open(_ destination: String) {
            WindowManager.shared.showMainWindow(at: destination)
        }
        NotificationManager.shared.showNotification(
            context: .recordingResult,
            title: message, type: .error, duration: 10,
            actionButton: ("Languages", { open(WorkspaceTab.languages.rawValue) }),
            secondaryButton: retained ? ("History", { open(ViewType.history.rawValue) }) : nil
        )
    }
    var recoverTranslation: (TranslationRecovery, AIEnhancementService, Transcription?) -> Void = { recovery, service, savedItem in
        recovery.offer(using: service, savedItem: savedItem)
    }
    var reportFilteredSpeech: (Transcription?) -> Void = { saved in
        let retained = saved?.hasRecoverableRecording == true && DevRetentionPolicy.current != .history(minutes: 0)
        NotificationManager.shared.showNotification(
            context: .recordingResult,
            title: retained ? "No words were left after filtering. Check the recording in History."
                            : "No words were left after filtering. Try dictating again.",
            type: .warning, duration: 8,
            actionButton: retained ? ("History", {
                WindowManager.shared.showMainWindow(at: ViewType.history.rawValue)
            }) : nil
        )
    }
    var reportSilence: () -> Void = {
        NotificationManager.shared.showNotification(context: .recordingResult, title: "No speech detected. Nothing was pasted.", type: .warning)
    }
    #endif

    init(
        modelContext: ModelContext,
        serviceRegistry: TranscriptionServiceRegistry,
        enhancementService: AIEnhancementService?
    ) {
        self.modelContext = modelContext
        self.serviceRegistry = serviceRegistry
        self.enhancementService = enhancementService
        self.licenseViewModel = LicenseViewModel()
    }

    /// Run the full pipeline for a given transcription record.
    /// - Parameters:
    ///   - transcription: The pending Transcription SwiftData object to populate and save.
    ///   - audioURL: The recorded audio file.
    ///   - model: The transcription model to use.
    ///   - session: An active streaming session if one was prepared, otherwise nil.
    ///   - onFinish: Reports the outcome to the recorder that owns this take.
    ///   - onDiscard: Releases this take's pending History row and audio once recognition has stopped.
    ///   - onStateChange: Called when the pipeline moves to a new recording state (e.g. `.enhancing`).
    ///   - shouldCancel: Returns true if the user requested cancellation.
    ///   - onCancel: Called when cancellation is detected to cancel active session state.
    ///   - onDismiss: Called as soon as paste is initiated to dismiss the recorder panel.
    func run(
        transcription: Transcription,
        audioURL: URL,
        model: any TranscriptionModel,
        session: TranscriptionSession?,
        onFinish: (DictationFinish) -> Void = { _ in },
        onDiscard: () -> Void = {},
        onStateChange: @escaping (RecordingState) -> Void,
        shouldCancel: () -> Bool,
        onCancel: @escaping () async -> Void,
        onDismiss: @escaping () async -> Void
    ) async {
        var finalPastedText: String?
        #if SILOQUY_REDESIGN
        var translationFailure: TranslationRecovery?
        var recognitionFailure: String?
        var refinementFailure: RefinementFailure?
        var failedPaste: (text: String, copyText: String, reason: String)?
        let sourceLanguage = transcription.dictationLanguageID.flatMap(DictationLanguage.named)
        // Keep the chosen output fixed, regardless of what the user says.
        let action = enhancementService?.output(for: .recording)
        transcription.recordOutput(action)
        // Immediate deletion deliberately starts detached. A previously saved
        // entry disappearing during a suspension is a different situation.
        let wasAttached = transcription.modelContext != nil
        var removed: Bool {
            transcription.isDeleted || (wasAttached && transcription.modelContext == nil)
        }
        #else
        let sourceLanguage: DictationLanguage? = nil
        var promptDetectionResult: PromptDetectionService.PromptDetectionResult?

        func restorePromptDetectionSettingsIfNeeded() async {
            if let result = promptDetectionResult,
               let enhancementService,
               result.shouldEnableAI {
                await promptDetectionService.restoreOriginalSettings(result, to: enhancementService)
            }
        }
        #endif
        var didInsertSessionMetric = false

        func finishCanceledTranscription() async {
            await onCancel()
            #if SILOQUY_REDESIGN
            if !removed { transcription.markAsCanceledTranscription() }
            onDiscard()
            #else
            await restorePromptDetectionSettingsIfNeeded()

            let canceledDuration: TimeInterval?
            if transcription.duration > 0 {
                canceledDuration = nil
            } else {
                let duration = await AudioFileMetadata.duration(for: audioURL)
                canceledDuration = duration > 0 ? duration : nil
            }

            transcription.markAsCanceledTranscription(
                duration: canceledDuration,
                modelName: transcription.transcriptionModelName ?? model.displayName
            )

            do {
                try modelContext.save()
            } catch {
                logger.error("Failed to save canceled transcription: \(error.localizedDescription, privacy: .public)")
            }
            #endif
        }

        if shouldCancel() {
            await finishCanceledTranscription()
            return
        }

        do {
            let transcriptionStart = Date()
            let result: TranscriptionResult
            if let session {
                result = try await session.transcribe(audioURL: audioURL)
            } else {
                result = try await serviceRegistry.transcribeWithLanguage(audioURL: audioURL, model: model)
            }
            var text = TranscriptionOutputFilter.filter(result.text, languageCode: result.languageCode)
            let transcriptionDuration = Date().timeIntervalSince(transcriptionStart)

            if shouldCancel() { await finishCanceledTranscription(); return }

            text = text.trimmingCharacters(in: .whitespacesAndNewlines)

            if UserDefaults.standard.bool(forKey: "IsTextFormattingEnabled") {
                text = WhisperTextFormatter.format(text)
            }

            text = WordReplacementService.shared.applyReplacements(to: text, using: modelContext)
            let cleanedText = TranscriptionOutputFilter.applyUserCleanupPreferences(text)

            let actualDuration = await AudioFileMetadata.duration(for: audioURL)

            #if SILOQUY_REDESIGN
            guard !removed else { await onDismiss(); return }
            if shouldCancel() { await finishCanceledTranscription(); return }
            #endif
            transcription.text = cleanedText
            transcription.duration = actualDuration
            transcription.transcriptionModelName = model.displayName
            transcription.transcriptionDuration = transcriptionDuration
            finalPastedText = cleanedText

            #if SILOQUY_REDESIGN
            guard !cleanedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                // Preserve a retryable failure under the user's retention policy.
                // Never paste unfiltered model output or count this as a success.
                if TranscriptionOutputFilter.hasPotentialSpeech(result.text) {
                    transcription.text = "Transcription Failed: No words were left after filtering."
                    transcription.transcriptionStatus = TranscriptionStatus.failed.rawValue
                    await onDismiss()
                    guard !removed else { return }
                    if shouldCancel() { await finishCanceledTranscription(); return }
                    let saved = saveTranscriptionAndPostCompletion()
                    onFinish(.noWords)
                    reportFilteredSpeech(wasAttached && saved ? transcription : nil)
                    return
                }
                onDiscard()
                await onDismiss()
                guard !shouldCancel() else { return }
                onFinish(.noWords)
                reportSilence()
                return
            }
            let textForAI = text
            let shouldEnhance = action != nil
            let canEnhance = action?.isTranslation == true
                ? enhancementService?.translationUnavailable == false
                : enhancementService?.isConfigured == true
            translationFailure = TranslationRecovery(
                requested: shouldEnhance, original: cleanedText, input: textForAI,
                action: action, sourceLanguage: sourceLanguage, languageCode: result.languageCode
            )
            if translationFailure != nil {
                // Translation is an explicit destination language. Only a successful
                // translation can provide the text to insert automatically.
                finalPastedText = nil
            } else if shouldEnhance {
                refinementFailure = .missingModel
            }
            #else
            if let enhancementService, enhancementService.isConfigured {
                let detectionResult = promptDetectionService.analyzeText(text, with: enhancementService)
                promptDetectionResult = detectionResult
                await promptDetectionService.applyDetectionResult(detectionResult, to: enhancementService)
            }

            let isSkipShortEnhancementEnabled = UserDefaults.standard.bool(forKey: "SkipShortEnhancement")
            let savedThreshold = UserDefaults.standard.integer(forKey: "ShortEnhancementWordThreshold")
            let shortEnhancementWordThreshold = savedThreshold > 0 ? savedThreshold : 3
            let shouldSkipEnhancement = isSkipShortEnhancementEnabled && WordCounter.count(in: text) <= shortEnhancementWordThreshold && !(promptDetectionResult?.shouldEnableAI == true)

            let shouldEnhance = enhancementService?.isEnhancementEnabled == true && !shouldSkipEnhancement
            let action: CustomPrompt? = nil
            let textForAI = promptDetectionResult?.processedText ?? text
            let canEnhance = enhancementService?.isConfigured == true
            #endif

            if let enhancementService, shouldEnhance, canEnhance {
                if shouldCancel() { await finishCanceledTranscription(); return }

                onStateChange(.enhancing)

                do {
                    let (enhancedText, enhancementDuration, promptName) = try await enhancementService.enhance(
                        textForAI, transcriptionLanguageCode: result.languageCode, prompt: action,
                        sourceLanguage: sourceLanguage
                    )
                    #if SILOQUY_REDESIGN
                    guard !removed else { await onDismiss(); return }
                    translationFailure = nil
                    refinementFailure = nil
                    #endif
                    transcription.enhancedText = enhancedText
                    transcription.aiEnhancementModelName = enhancementService.getAIService()?.currentModel
                    transcription.promptName = promptName
                    transcription.enhancementDuration = enhancementDuration
                    finalPastedText = enhancedText
                } catch {
                    #if SILOQUY_REDESIGN
                    guard !removed else { await onDismiss(); return }
                    if translationFailure != nil {
                        translationFailure?.limit = error as? WritingLimit
                    } else {
                        refinementFailure = (error as? WritingLimit).map(RefinementFailure.limited) ?? .failed
                    }
                    #else
                    let errorDescription = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                    transcription.enhancedText = "Enhancement failed: \(errorDescription)"
                    NotificationManager.shared.showNotification(
                        title: "Enhancement failed: \(errorDescription.prefix(80))",
                        type: .warning
                    )
                    #endif
                    if shouldCancel() { await finishCanceledTranscription(); return }
                }
            }

            transcription.transcriptionStatus = TranscriptionStatus.completed.rawValue
        } catch {
            #if SILOQUY_REDESIGN
            guard !removed else { await onDismiss(); return }
            #endif
            let errorDescription = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription

            #if SILOQUY_REDESIGN
            recognitionFailure = "\(model.displayName) couldn’t transcribe this recording."
            #endif
            if let nativeAppleError = error as? NativeAppleTranscriptionService.ServiceError,
               case .assetDownloadRequired = nativeAppleError {
                await DictationLanguageManager.shared.refreshInstalledAppleLocales()
                #if SILOQUY_REDESIGN
                recognitionFailure = errorDescription
                #else
                await MainActor.run {
                    NotificationManager.shared.showNotification(
                        title: errorDescription,
                        type: .error,
                        duration: 5.0
                    )
                }
                #endif
            }

            transcription.text = "Transcription Failed: \(errorDescription)"
            transcription.transcriptionStatus = TranscriptionStatus.failed.rawValue
        }

        @discardableResult func saveTranscriptionAndPostCompletion() -> Bool {
            if transcription.transcriptionStatus == TranscriptionStatus.completed.rawValue {
                do {
                    didInsertSessionMetric = try SessionMetricRecorder.recordRecorderSession(
                        transcription: transcription,
                        model: model,
                        in: modelContext
                    )
                } catch {
                    logger.error("Failed to record session metric: \(error.localizedDescription, privacy: .public)")
                }
            }

            do {
                try modelContext.save()
                if didInsertSessionMetric {
                    NotificationCenter.default.post(name: .sessionMetricsDidChange, object: nil)
                }
                #if !SILOQUY_REDESIGN
                NotificationCenter.default.post(name: .transcriptionCompleted, object: transcription)
                #endif
                return true
            } catch {
                logger.error("Failed to save transcription: \(error.localizedDescription, privacy: .public)")
                return false
            }
        }

        if shouldCancel() {
            await finishCanceledTranscription()
            return
        }

        #if SILOQUY_REDESIGN
        guard !removed else { await onDismiss(); return }
        #endif
        if var textToPaste = finalPastedText,
           transcription.transcriptionStatus == TranscriptionStatus.completed.rawValue {
            if case .trialExpired = licenseViewModel.licenseState {
                textToPaste = """
                    Your trial has expired. Please contact the original VoiceInk developer to upgrade.
                    \n\(textToPaste)
                    """
            }

            let appendSpace = UserDefaults.standard.bool(forKey: "AppendTrailingSpace")
            let pastedText = textToPaste + (appendSpace ? " " : "")
            #if SILOQUY_REDESIGN
            let result = await deliver(pastedText, shouldCancel)
            if !result.didPostPasteCommand {
                if shouldCancel() { await finishCanceledTranscription(); return }
                failedPaste = (textToPaste, pastedText, result.manualCopyReason)
            }
            if !shouldCancel() { onFinish(.wordsReady) }
            #else
            _ = await CursorPaster.pasteAtCursorAndWaitUntilPosted(pastedText)
            SoundManager.shared.playStopSound()
            #endif
        }

        #if !SILOQUY_REDESIGN
        await restorePromptDetectionSettingsIfNeeded()
        #endif
        await onDismiss()
        #if SILOQUY_REDESIGN
        guard !removed else { return }
        let saved = saveTranscriptionAndPostCompletion()
        // A detached recording saves metrics only. An attached row may still
        // contain just the pending recording on disk if the final save failed.
        let savedItem = wasAttached && saved ? transcription : nil
        if let failedPaste {
            // The notification takes its ideal size before AppKit shows it.
            // Give each explanation its own line so neither is truncated.
            let title = [refinementFailure?.message, failedPaste.reason].compactMap { $0 }.joined(separator: "\n")
            let raw = refinementFailure != nil
            if savedItem == nil {
                reportDelivery(.unsaved(text: failedPaste.text, title: title, rawFallback: raw))
            } else {
                reportDelivery(.copy(text: failedPaste.copyText, title: title, rawFallback: raw))
            }
        } else if let refinementFailure {
            reportDelivery(.warning(refinementFailure.message))
        } else if let recognitionFailure, !shouldCancel() {
            reportRecognitionFailure(transcription, recognitionFailure)
        } else if let translationFailure, let enhancementService, !shouldCancel() {
            onFinish(.wordsReady)
            recoverTranslation(translationFailure, enhancementService, savedItem)
        }
        #else
        saveTranscriptionAndPostCompletion()
        #endif
    }
}
