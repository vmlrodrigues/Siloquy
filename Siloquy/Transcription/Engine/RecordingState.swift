import Foundation

enum RecordingState: Equatable {
    case idle
    case starting
    case recording
    case transcribing
    case enhancing
    case busy
}

/// A recording started by the first key of a chord was never a dictation.
enum RecordingCancellation {
    case standard
    case cancelShortcut
    case interruptedShortcut
}
