#if SILOQUY_REDESIGN
import AppKit
import SwiftUI

enum ShortcutRestart {
    // Launch Services would otherwise just activate the instance that's
    // quitting. Pass the exact bundle as an argument, including for Dev.
    static func relauncher(bundle: URL, pid: Int32) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", """
            i=0
            while kill -0 "$1" 2>/dev/null; do
                [ "$i" -lt 100 ] || exit 1
                /bin/sleep 0.1
                i=$((i + 1))
            done
            exec /usr/bin/open "$2"
            """, "siloquy-restart", String(pid), bundle.path]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.environment = ["PATH": "/usr/bin:/bin"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    enum Blocker: String {
        case recording = "Finish dictating before restarting."
        case results = "Copy or dismiss temporary results before restarting."
        case files = "Finish or clear your file queue before restarting."
        case models = "Wait for writing tools and speech models to finish before restarting."
        case launch = "Couldn’t restart automatically. Quit and reopen Siloquy."
    }

    static func blocker(recording: Bool, temporaryResults: Bool, files: Bool, models: Bool) -> Blocker? {
        if recording { return .recording }
        if temporaryResults { return .results }
        if files { return .files }
        if models { return .models }
        return nil
    }

    @MainActor
    static func perform(stillNeeded: () -> Bool, check: () -> Blocker?,
                        schedule: () throws -> Void, quit: () -> Void) -> Blocker? {
        guard stillNeeded() else { return nil }
        if let blocker = check() { return blocker }
        do { try schedule() } catch { return .launch }
        quit()
        return nil
    }
}

struct ShortcutRestartButton: View {
    @EnvironmentObject private var manager: RecordingShortcutManager
    @EnvironmentObject private var engine: VoiceInkEngine
    @EnvironmentObject private var ai: AIService
    @EnvironmentObject private var fluid: FluidAudioModelManager
    @EnvironmentObject private var whisper: WhisperModelManager
    @State private var message: ShortcutRestart.Blocker?

    var body: some View {
        Button("Restart Siloquy") {
            message = ShortcutRestart.perform(stillNeeded: {
                manager.updateShortcutStatus()
                return DevShortcutHints.shared.canRestart
            }, check: {
                let files = AudioTranscriptionManager.shared
                let languages = DictationLanguageManager.shared
                return ShortcutRestart.blocker(
                    recording: engine.recordingState != .idle,
                    temporaryResults: files.hasTemporaryResults || NotificationManager.shared.hasResultAction,
                    files: files.isProcessingAudio || files.hasPendingItems,
                    models: languages.isPreparingOffline || !languages.downloadingLanguages.isEmpty ||
                        fluid.hasActiveDownloads || !whisper.downloadProgress.isEmpty || ai.gemmaService.hasActiveWork)
            }, schedule: {
                guard let executable = Bundle.main.executableURL,
                      FileManager.default.isExecutableFile(atPath: executable.path) else {
                    throw CocoaError(.fileNoSuchFile)
                }
                try ShortcutRestart.relauncher(bundle: Bundle.main.bundleURL,
                                              pid: ProcessInfo.processInfo.processIdentifier).run()
            }, quit: { NSApp.terminate(nil) })
        }
        .help("Quit and reopen Siloquy to try activating shortcuts again.")
        .popover(isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Text(message?.rawValue ?? "")
                .frame(width: 230, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding()
        }
    }
}
#endif
