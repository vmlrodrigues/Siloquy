import AppIntents
import Foundation

struct StopDictationIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop and Save Dictation"
    static let supportedModes: IntentModes = [.background]
    static let isDiscoverable = false
    @Parameter(title: "Recording") var sessionID: String

    init() {}
    init(id: UUID) { sessionID = id.uuidString }

    // LiveActivityIntent runs in the host. Await persistence before the system
    // releases the assertion. There is no enclosing Copy action on this route.
    func perform() async throws -> some IntentResult {
        #if SILOQUY_HOST
        if let id = UUID(uuidString: sessionID) {
            try await DictationViewModel.shared.finishFromActivity(id)
        }
        #endif
        return .result()
    }
}
