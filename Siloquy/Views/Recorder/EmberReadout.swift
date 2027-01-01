#if SILOQUY_REDESIGN
import SwiftUI

/// Per-take UI state, shared by the floating and notch panels. Timing starts
/// when the microphone opens and stops before recognition or writing begins.
@MainActor
final class RecorderReadout: ObservableObject {
    @Published var transcript = ""
    @Published private(set) var waitingForMic = false
    private(set) var startedAt: ContinuousClock.Instant?
    private var stoppedAt: ContinuousClock.Instant?

    /// Show the cue as soon as the selected input is known. The engine
    /// switches to the timer and plays the sound together on readiness.
    func watchStartup(of input: RecordingInput) {
        waitingForMic = input.isBluetooth
    }

    func transition(to state: RecordingState, now: ContinuousClock.Instant = .now) {
        switch state {
        case .recording:
            clear()
            startedAt = now
        case .transcribing, .enhancing:
            if waitingForMic { waitingForMic = false }
            // The recogniser can revise the last words when it closes the stream.
            // Keep the duration, but never present the last partial as final.
            if !transcript.isEmpty { transcript = "" }
            if stoppedAt == nil { stoppedAt = now }
        case .idle, .starting, .busy:
            clear()
        }
    }

    func clear() {
        if waitingForMic { waitingForMic = false }
        if !transcript.isEmpty { transcript = "" }
        startedAt = nil
        stoppedAt = nil
    }

    func elapsed(at now: ContinuousClock.Instant = .now) -> String {
        guard let startedAt else { return "0:00" }
        let seconds = max(0, Int(startedAt.duration(to: stoppedAt ?? now).components.seconds))
        if seconds < 3600 { return String(format: "%d:%02d", seconds / 60, seconds % 60) }
        return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}

enum EmberPlacement: Equatable {
    case floating
    case notch(cameraWidth: CGFloat, menuHeight: CGFloat)

    static let shadowMargin: CGFloat = 16
    static let shoulder: CGFloat = 13
    static let outputTrailingInset: CGFloat = 11
    private static let translationWing: CGFloat = 120

    var isNotch: Bool {
        if case .notch = self { return true }
        return false
    }

    var rowHeight: CGFloat {
        switch self {
        case .floating: return 42
        case .notch(_, let height): return max(38, height + 6)
        }
    }

    var gap: CGFloat {
        switch self {
        case .floating: return 6
        case .notch(let cameraWidth, _): return max(140, cameraWidth)
        }
    }

    /// NotchShape bends inwards at the top. Keep the shoulders outside
    /// the usable width, and keep both controls clear of the actual camera.
    func width(expanded: Bool, output: EmberOutput? = nil) -> CGFloat {
        // Both sides of the camera need equal space. A translation such as
        // EN → PT-BR needs room for both codes, the chevron and the button insets.
        let translating = output?.prompt?.isTranslation == true
        let showsFlag = output.map { $0.source != .english } ?? false
        switch self {
        case .floating:
            if expanded { return 338 }
            if translating { return gap + 2 * Self.translationWing }
            return showsFlag ? 216 : 192
        case .notch:
            let wing: CGFloat = expanded || translating ? Self.translationWing : (showsFlag ? 112 : 102)
            return gap + 2 * (wing + Self.shoulder)
        }
    }

    var panelSize: CGSize {
        CGSize(width: width(expanded: true) + 2 * Self.shadowMargin,
               height: rowHeight + 72 + 2 * Self.shadowMargin)
    }
}

struct EmberOutput {
    let source: DictationLanguage
    let prompt: CustomPrompt?
    var needsSetup = false

    var warning: String? {
        guard needsSetup, let prompt else { return nil }
        return prompt.isTranslation
            ? "Translation needs Gemma. Choose Original."
            : "Refinement needs Gemma. Choose Original."
    }

    private func code(_ language: DictationLanguage) -> String {
        // The two Portuguese destinations should never look identical.
        language.id == "pt-BR" ? "PT-BR" : language.baseCode.uppercased()
    }

    var label: String {
        if warning != nil { return "Unavailable" }
        if let target = prompt?.targetLanguage, let language = DictationLanguage.named(target) {
            return "\(code(source)) → \(code(language))"
        }
        let action = prompt == nil ? "Original" : "Refine"
        return source == .english ? action : "\(source.flag) \(action)"
    }

    var description: String {
        let name = "\(source.nativeName) · \(prompt?.devActionTitle ?? "Original")"
        return warning.map { "\(name). \($0)" } ?? name
    }

    func status(for state: RecordingState, waitingForMic: Bool = false) -> String? {
        switch state {
        case .starting: return waitingForMic ? "Starting mic" : "Starting"
        case .transcribing: return "Transcribing"
        case .enhancing: return prompt?.isTranslation == true ? "Translating" : "Refining"
        case .idle, .busy, .recording: return nil
        }
    }
}
#endif
