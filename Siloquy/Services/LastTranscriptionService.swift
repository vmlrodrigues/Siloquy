import Foundation
import SwiftData

#if SILOQUY_REDESIGN
@MainActor
#endif
class LastTranscriptionService: ObservableObject {
    
    static func getLastTranscription(from modelContext: ModelContext) -> Transcription? {
        var descriptor = FetchDescriptor<Transcription>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        descriptor.fetchLimit = 1
        
        do {
            let transcriptions = try modelContext.fetch(descriptor)
            #if SILOQUY_REDESIGN
            guard let last = transcriptions.first,
                  TranscriptionAutoCleanupService.shared.allowsLast(last, in: modelContext) else { return nil }
            return last
            #else
            return transcriptions.first
            #endif
        } catch {
            print("Error fetching last transcription: \(error)")
            return nil
        }
    }
    
    #if SILOQUY_REDESIGN
    private static func canUseHistory() -> Bool {
        guard DevRetentionPolicy.current != .history(minutes: 0) else {
            NotificationManager.shared.showNotification(
                context: .recording,
                title: "Immediate deletion is on. Your last dictation wasn’t saved.", type: .warning
            )
            return false
        }
        return true
    }
    #endif

    // Only use the most recent row. Falling back to an earlier recording could
    // paste unrelated private text after cancellation or while work is pending.
    private static func lastText(from modelContext: ModelContext, raw: Bool = false) -> String? {
        #if SILOQUY_REDESIGN
        guard canUseHistory() else { return nil }
        #endif
        let last = getLastTranscription(from: modelContext)
        #if SILOQUY_REDESIGN
        let text = raw ? last?.historyRawText : last?.historyText
        #else
        let text = !raw && last?.enhancedText?.isEmpty == false ? last?.enhancedText : last?.text
        #endif
        guard let text else {
            Task { @MainActor in
                NotificationManager.shared.showNotification(
                    context: .recording,
                    title: "No transcription available",
                    type: .error
                )
            }
            return nil
        }
        return text
    }

    static func copyLastTranscription(from modelContext: ModelContext) {
        guard let textToCopy = lastText(from: modelContext) else { return }
        let success = ClipboardManager.copyToClipboard(textToCopy)
        
        Task { @MainActor in
            if success {
                NotificationManager.shared.showNotification(
                    context: .recording,
                    title: "Last transcription copied",
                    type: .success
                )
            } else {
                NotificationManager.shared.showNotification(
                    context: .recording,
                    title: "Failed to copy transcription",
                    type: .error
                )
            }
        }
    }

    static func pasteLastTranscription(from modelContext: ModelContext) {
        guard let textToPaste = lastText(from: modelContext, raw: true) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            CursorPaster.pasteAtCursor(textToPaste)
        }
    }
    
    static func pasteLastEnhancement(from modelContext: ModelContext) {
        guard let textToPaste = lastText(from: modelContext) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            CursorPaster.pasteAtCursor(textToPaste)
        }
    }
    
    static var missingLanguageMessage: String {
        #if SILOQUY_REDESIGN
        "Finish setting up your dictation language in Languages."
        #else
        "No transcription model selected"
        #endif
    }

    static func retryLastTranscription(from modelContext: ModelContext, transcriptionModelManager: TranscriptionModelManager, serviceRegistry: TranscriptionServiceRegistry, enhancementService: AIEnhancementService?) {
        Task { @MainActor in
            #if SILOQUY_REDESIGN
            guard canUseHistory() else { return }
            guard let lastTranscription = getLastTranscription(from: modelContext) else {
                NotificationManager.shared.showNotification(context: .recording, title: "No recent recording to retry", type: .warning)
                return
            }
            // retry(_:copy:) resolves and validates the audio, including moved libraries.
            #else
            guard let lastTranscription = getLastTranscription(from: modelContext),
                  let audioURLString = lastTranscription.audioFileURL,
                  let audioURL = URL(string: audioURLString),
                  FileManager.default.fileExists(atPath: audioURL.path) else {
                NotificationManager.shared.showNotification(
                    context: .recording,
                    title: "Cannot retry: Audio file not found",
                    type: .error
                )
                return
            }

            guard let currentModel = transcriptionModelManager.currentTranscriptionModel else {
                NotificationManager.shared.showNotification(
                    context: .recording,
                    title: Self.missingLanguageMessage,
                    type: .error
                )
                return
            }
            #endif

            let transcriptionService = AudioTranscriptionService(
                modelContext: modelContext,
                serviceRegistry: serviceRegistry,
                enhancementService: enhancementService
            )
            do {
                #if SILOQUY_REDESIGN
                guard let newTranscription = try await transcriptionService.retry(lastTranscription, copy: true),
                      canUseHistory(), TranscriptionAutoCleanupService.shared.canSelect(newTranscription) else { return }
                guard let textToCopy = newTranscription.historyText else {
                    NotificationManager.shared.showNotification(context: .recording, title: "No speech detected", type: .warning)
                    return
                }
                guard ClipboardManager.copyToClipboard(textToCopy) else {
                    NotificationManager.shared.showNotification(context: .recording, title: "Couldn’t copy the transcription", type: .error)
                    return
                }
                #else
                let newTranscription = try await transcriptionService.retranscribeAudio(from: audioURL, using: currentModel)
                let textToCopy = newTranscription.enhancedText?.isEmpty == false ? newTranscription.enhancedText! : newTranscription.text
                ClipboardManager.copyToClipboard(textToCopy)
                #endif

                NotificationManager.shared.showNotification(
                    context: .recording,
                    title: "Copied to clipboard",
                    type: .success
                )
            } catch {
                NotificationManager.shared.showNotification(
                    context: .recording,
                    title: "Retry failed: \(error.localizedDescription)",
                    type: .error
                )
            }
        }
    }
}
