import Foundation

enum RecordingState: Equatable {
    case idle
    case starting
    case recording
    case transcribing
    case enhancing
    case busy
}

enum RecordingCancellation {
    case standard
    case cancelShortcut
    /// The first key of a chord was never a dictation.
    case interruptedShortcut
    /// A second tap or push-to-talk release while the microphone was starting.
    case stopDuringStartup
    /// The microphone delivered no usable audio before the startup deadline.
    case noInput
    /// A device or session failed after capture may have started.
    case inputFailure
}
