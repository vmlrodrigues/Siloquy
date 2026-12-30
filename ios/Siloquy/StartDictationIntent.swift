import AppIntents

/// Keep the foreground action available for existing shortcuts.
struct StartDictationIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Siloquy Dictation"
    static let description = IntentDescription("Open Siloquy and start recording. Run again to stop.")
    static let supportedModes: IntentModes = [.foreground(.immediate)]

    @MainActor
    func perform() async throws -> some IntentResult {
        try await DictationViewModel.shared.foregroundIntent()
        return .result()
    }
}

struct SiloquyShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: StartDictationIntent(),
            phrases: ["Start dictation in \(.applicationName)", "Dictate with \(.applicationName)"],
            shortTitle: "Record in Siloquy", systemImageName: "mic.fill"
        )
    }
}
