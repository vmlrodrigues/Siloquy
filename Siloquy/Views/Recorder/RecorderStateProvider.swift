import Foundation

// Protocol for objects that provide live recorder state to the UI.
@MainActor
protocol RecorderStateProvider: AnyObject {
    var recordingState: RecordingState { get }
    #if SILOQUY_REDESIGN
    var recorderReadout: RecorderReadout { get }
    #endif
    var partialTranscript: String { get }
    var enhancementService: AIEnhancementService? { get }
}
