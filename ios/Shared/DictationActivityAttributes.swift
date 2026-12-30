import Foundation
import ActivityKit

enum NanoRecordingLimit {
    static let maximumFrames = 16_000 * 60 * 30
    // Leave one second for AAC packet alignment and encoder priming.
    static let stopAfter = TimeInterval(maximumFrames / 16_000) - 1
    static let warnAfter = stopAfter - 60
    static var stopTime: String {
        String(format: "%d:%02d", Int(stopAfter) / 60, Int(stopAfter) % 60)
    }
}

/// Deliberately excludes the text and the name of the destination app.
struct DictationActivityAttributes: ActivityAttributes {
    let sessionID: UUID
    var languageBadge: String?
    struct ContentState: Codable, Hashable {
        enum Stage: String, Codable, CaseIterable {
            case starting = "Starting…"
            case recording = "Listening"
            case transcribing = "Transcribing…"
            case refining = "Refining…"
            case handoff = "Sent to Shortcuts"
            case ready = "Text ready"
            case original = "Original ready"
            case saved = "Saved to History"
            case failed = "Open Siloquy"
            case empty = "No speech detected"
            case interrupted = "Interrupted"
            case cancelled = "Cancelled"
        }
        let stage: Stage
        let startedAt: Date
        var nearingLimit: Bool?

        // The elapsed timer and stop action always appear and disappear together.
        var recordingStart: Date? { stage == .recording ? startedAt : nil }
    }
}
