import Foundation

/// Represents a single audio file in the transcription queue.
enum QueueItemStatus: Equatable {
    case pending
    case processing(phase: ProcessingPhase)
    case completed
    case failed(message: String)

    enum ProcessingPhase: String {
        case loading = "Loading model..."
        case processingAudio = "Processing audio..."
        case transcribing = "Transcribing..."
        case enhancing = "Enhancing..."
    }

    var isTerminal: Bool {
        switch self {
        case .completed, .failed: return true
        default: return false
        }
    }
}

@MainActor
class AudioFileQueueItem: Identifiable, ObservableObject {
    let id = UUID()
    let url: URL
    let filename: String

    @Published var status: QueueItemStatus = .pending
    #if SILOQUY_REDESIGN
    /// File results can outlive their History row. Never dereference a deleted model.
    struct Result {
        let historyID: UUID?
        let text: String
        let enhancedText: String?
        let duration: TimeInterval
        let transcriptionModelName: String?
        let promptName: String?
        let historyResultLabel: String
        // A successful edit hides the original warning. Undo can bring it
        // back, even after an intervening change to the source language.
        private let originalWritingWarning: String?
        var writingWarning: String? { enhancedText == nil ? originalWritingWarning : nil }
        var historyText: String { enhancedText ?? text }

        init(_ transcript: Transcription, saved: Bool, writingWarning: String? = nil) {
            originalWritingWarning = writingWarning
            historyID = saved ? transcript.id : nil
            text = transcript.historyRawText ?? ""
            enhancedText = transcript.historyEnhancedText
            duration = transcript.duration
            transcriptionModelName = transcript.transcriptionModelName
            promptName = transcript.promptName
            historyResultLabel = transcript.historyResultLabel
        }

        func refreshed(from transcript: Transcription) -> Self {
            Self(transcript, saved: true, writingWarning: originalWritingWarning)
        }
    }
    @Published var transcription: Result?
    var isTemporary: Bool { transcription != nil && transcription?.historyID == nil }
    #else
    @Published var transcription: Transcription?
    #endif

    init(url: URL) {
        self.url = url
        self.filename = url.lastPathComponent
    }
}
