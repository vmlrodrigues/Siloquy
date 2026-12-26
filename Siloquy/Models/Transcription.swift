import Foundation
import SwiftData

enum TranscriptionStatus: String, Codable {
    case pending
    case completed
    case failed
    case canceled
}

// SwiftData omits fields declared inside a conditional in @Model from
// schemaMetadata. Keep the Dev-only column out of the production store.
#if SILOQUY_REDESIGN
@Model
final class Transcription {
    var id: UUID
    var text: String
    var enhancedText: String?
    var timestamp: Date
    var duration: TimeInterval
    var audioFileURL: String?
    var transcriptionModelName: String?
    var aiEnhancementModelName: String?
    var promptName: String?
    var transcriptionDuration: TimeInterval?
    var enhancementDuration: TimeInterval?
    // Legacy request and Power Mode fields are retained for old records.
    var aiRequestSystemMessage: String?
    var aiRequestUserMessage: String?
    var powerModeName: String?
    var powerModeEmoji: String?
    var transcriptionStatus: String?
    /// Full source locale, including the dialect. Older entries have no locale.
    var dictationLanguageID: String?
    /// The recorder's requested output, independent of the current Home setting
    /// and any later rewrite. A missing value means an older, unknown choice.
    var recordedOutput: String?
    /// Preserve earlier beta records for rollback. New recordings leave this empty.
    var recordedTriggerData: Data?

    fileprivate init(id: UUID, text: String, timestamp: Date, duration: TimeInterval) {
        self.id = id
        self.text = text
        self.timestamp = timestamp
        self.duration = duration
    }
}
#else
@Model
final class Transcription {
    var id: UUID
    var text: String
    var enhancedText: String?
    var timestamp: Date
    var duration: TimeInterval
    var audioFileURL: String?
    var transcriptionModelName: String?
    var aiEnhancementModelName: String?
    var promptName: String?
    var transcriptionDuration: TimeInterval?
    var enhancementDuration: TimeInterval?
    // Legacy request and Power Mode fields are retained for old records.
    var aiRequestSystemMessage: String?
    var aiRequestUserMessage: String?
    var powerModeName: String?
    var powerModeEmoji: String?
    var transcriptionStatus: String?

    fileprivate init(id: UUID, text: String, timestamp: Date, duration: TimeInterval) {
        self.id = id
        self.text = text
        self.timestamp = timestamp
        self.duration = duration
    }
}
#endif

extension Transcription {
    static let canceledTranscriptionText = "The transcription was canceled."

    convenience init(text: String,
                     duration: TimeInterval,
                     enhancedText: String? = nil,
                     audioFileURL: String? = nil,
                     transcriptionModelName: String? = nil,
                     aiEnhancementModelName: String? = nil,
                     promptName: String? = nil,
                     transcriptionDuration: TimeInterval? = nil,
                     enhancementDuration: TimeInterval? = nil,
                     transcriptionStatus: TranscriptionStatus = .pending) {
        self.init(id: UUID(), text: text, timestamp: Date(), duration: duration)
        self.enhancedText = enhancedText
        self.audioFileURL = audioFileURL
        self.transcriptionModelName = transcriptionModelName
        self.aiEnhancementModelName = aiEnhancementModelName
        self.promptName = promptName
        self.transcriptionDuration = transcriptionDuration
        self.enhancementDuration = enhancementDuration
        self.transcriptionStatus = transcriptionStatus.rawValue
    }

    func removeSavedRequest() {
        aiRequestSystemMessage = nil
        aiRequestUserMessage = nil
    }

    func markAsCanceledTranscription(
        duration: TimeInterval? = nil,
        modelName: String? = nil
    ) {
        text = Self.canceledTranscriptionText
        enhancedText = nil
        transcriptionStatus = TranscriptionStatus.canceled.rawValue
        if let duration {
            self.duration = duration
        }
        if let modelName {
            transcriptionModelName = modelName
        }
        transcriptionDuration = nil
        enhancementDuration = nil
        aiEnhancementModelName = nil
        promptName = nil
        removeSavedRequest()
    }
}

#if SILOQUY_REDESIGN
extension Transcription {
    func recordDictation(source: DictationLanguage, action: CustomPrompt?) {
        dictationLanguageID = source.id
        recordOutput(action)
    }

    func recordOutput(_ action: CustomPrompt?) {
        recordedOutput = action?.id.uuidString ?? "raw"
    }

    @MainActor var hasRecoverableRecording: Bool {
        guard modelContext != nil, !isDeleted, let audioFileURL else { return false }
        return TranscriptionAutoCleanupService.shared.playableRecording(audioFileURL) != nil
    }

    var historyLanguage: DictationLanguage? {
        dictationLanguageID.flatMap(DictationLanguage.named)
    }

    /// Undo is session-only. It must
    /// restore the model and timing along with the words, without saving a
    /// second permanent copy or overwriting newer work from another window.
    struct HistoryVersion: Equatable {
        let text: String?
        let model: String?
        let prompt: String?
        let duration: TimeInterval?
        let languageID: String?

        func withLanguage(_ language: DictationLanguage) -> Self {
            Self(text: text, model: model, prompt: prompt, duration: duration, languageID: language.id)
        }
    }

    var historyVersion: HistoryVersion {
        get {
            HistoryVersion(text: enhancedText, model: aiEnhancementModelName, prompt: promptName,
                           duration: enhancementDuration, languageID: dictationLanguageID)
        }
        set {
            enhancedText = newValue.text
            aiEnhancementModelName = newValue.model
            promptName = newValue.prompt
            enhancementDuration = newValue.duration
            dictationLanguageID = newValue.languageID
        }
    }

    @MainActor
    func replaceHistoryVersion(_ expected: HistoryVersion, with update: HistoryVersion, raw: String?,
                               files: AudioTranscriptionManager) throws -> Bool {
        guard let context = modelContext, !isDeleted, historyStatus != .pending, historyRawText == raw,
              historyVersion == expected else { return false }
        historyVersion = update
        do {
            try context.save()
        } catch {
            historyVersion = expected
            throw error
        }
        files.refreshHistory(self)
        return true
    }

    /// Older imports and retries saved a finished transcript with the default
    /// pending status. A live recording may already have text while Gemma runs,
    /// so text alone cannot tell us whether it is ready to copy.
    var historyStatus: TranscriptionStatus {
        guard let transcriptionStatus else { return .completed }
        let status = TranscriptionStatus(rawValue: transcriptionStatus) ?? .failed
        guard status == .pending, transcriptionDuration != nil else { return status }
        // Audio cleanup clears the path but preserves the transcript and timing.
        guard let audioFileURL else { return .completed }
        guard let file = URL(string: audioFileURL), file.isFileURL else { return status }
        let name = file.lastPathComponent
        return name.hasPrefix("transcribed_") || name.hasPrefix("retranscribed_") ? .completed : status
    }

    var historyRawText: String? {
        guard historyStatus == .completed, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    var historyEnhancedText: String? {
        guard historyStatus == .completed, let enhancedText,
              !enhancedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        // Earlier builds stored this diagnostic as enhanced output. Preserve
        // legitimate output starting with the same words when it has metadata.
        if enhancedText.hasPrefix("Enhancement failed: "), enhancementDuration == nil,
           aiEnhancementModelName == nil, promptName == nil { return nil }
        return enhancedText
    }

    var historyText: String? { historyEnhancedText ?? historyRawText }

    // A later edit can differ from the original recording action. Use the
    // saved result's name, leaving older custom actions unclassified.
    var historyResultLabel: String {
        if promptName == "Refine wording" { return "Refined" }
        if let promptName, DictationLanguage.available.contains(where: { promptName == "Translate to \($0.tileName)" }) {
            return "Translated"
        }
        return "Enhanced"
    }

    var historyCopyLabel: String {
        historyEnhancedText == nil ? "Copy original" : "Copy \(historyResultLabel.lowercased()) text"
    }

    var historyLabel: String {
        switch historyStatus {
        case .pending: "Processing"
        case .canceled: "Cancelled"
        case .failed: "Failed"
        case .completed: historyEnhancedText != nil ? historyResultLabel : historyRawText != nil ? "Original" : "No speech"
        }
    }
}
#endif
