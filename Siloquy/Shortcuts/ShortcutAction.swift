import Foundation

enum ShortcutAction: Hashable {
    case primaryRecording
    case secondaryRecording
    case pasteLastTranscription
    case pasteLastEnhancement
    case retryLastTranscription
    case cancelRecorder
    case openHistoryWindow
    case quickAddToDictionary
    case toggleEnhancement
    #if SILOQUY_REDESIGN
    case copyLastTranscription
    case writingPrompt(UUID)
    /// A second physical key for the default output switch, never a saved preference.
    case miniRecorderAlternateOutput
    #endif
    /// Switch the language you dictate in. Fires before recording — see
    /// `DictationLanguageManager.select(_:)` for why it cannot apply mid-recording.
    case dictationLanguage(String)
    case miniRecorderEscape
    case miniRecorderPrompt(Int)

    var userDefaultsKey: String {
        "Shortcut_\(storageName)"
    }

    var isStored: Bool {
        switch self {
        case .miniRecorderEscape, .miniRecorderPrompt:
            return false
        #if SILOQUY_REDESIGN
        case .miniRecorderAlternateOutput:
            return false
        #endif
        default:
            return true
        }
    }

    var storageName: String {
        switch self {
        case .primaryRecording:
            return "primaryRecording"
        case .secondaryRecording:
            return "secondaryRecording"
        case .pasteLastTranscription:
            return "pasteLastTranscription"
        case .pasteLastEnhancement:
            return "pasteLastEnhancement"
        case .retryLastTranscription:
            return "retryLastTranscription"
        case .cancelRecorder:
            return "cancelRecorder"
        case .openHistoryWindow:
            return "openHistoryWindow"
        case .quickAddToDictionary:
            return "quickAddToDictionary"
        case .toggleEnhancement:
            return "toggleEnhancement"
        #if SILOQUY_REDESIGN
        case .copyLastTranscription:
            return "copyLastTranscription"
        case .miniRecorderAlternateOutput:
            return "miniRecorderAlternateOutput"
        case .writingPrompt(let id):
            return "writingPrompt_\(id.uuidString)"
        #endif
        case .dictationLanguage(let locale):
            return "dictationLanguage_\(locale)"
        case .miniRecorderEscape:
            return "miniRecorderEscape"
        case .miniRecorderPrompt(let index):
            return "miniRecorderPrompt_\(index)"
        }
    }

    var displayName: String {
        #if SILOQUY_REDESIGN
        switch self {
        case .primaryRecording: return "Start or stop dictation"
        case .secondaryRecording: return "Alternate dictation shortcut"
        case .cancelRecorder: return "Cancel dictation"
        case .toggleEnhancement, .miniRecorderAlternateOutput: return "Switch output during dictation"
        case .copyLastTranscription: return "Copy last transcription"
        case .pasteLastTranscription: return "Paste last original transcript"
        case .pasteLastEnhancement: return "Paste last result"
        case .retryLastTranscription: return "Retry last transcription"
        case .openHistoryWindow: return "Open History"
        case .quickAddToDictionary: return "Add to dictionary"
        case .dictationLanguage(let id): return DictationLanguage.named(id)?.nativeName ?? id
        case .writingPrompt, .miniRecorderPrompt: return "Writing tool"
        case .miniRecorderEscape: return "Cancel dictation"
        }
        #else
        switch self {
        case .primaryRecording:
            return "Primary Shortcut"
        case .secondaryRecording:
            return "Secondary Shortcut"
        case .pasteLastTranscription:
            return "Paste Last Transcription"
        case .pasteLastEnhancement:
            return "Paste Last Enhanced Transcription"
        case .retryLastTranscription:
            return "Retry Last Transcription"
        case .cancelRecorder:
            return "Cancel Recording"
        case .openHistoryWindow:
            return "Open History Window"
        case .quickAddToDictionary:
            return "Quick Add to Dictionary"
        case .toggleEnhancement:
            return "Toggle Enhancement"
        case .dictationLanguage(let locale):
            // Endonym, so the row reads the way a speaker of that language expects.
            let name = DictationLanguage.named(locale)?.nativeName ?? locale
            return "Dictate in \(name)"
        case .miniRecorderEscape:
            return "Mini Recorder Cancel"
        case .miniRecorderPrompt(let index):
            return "Select Prompt \(Self.displayNumber(forMiniRecorderIndex: index))"
        }
        #endif
    }

    static let globalUtilityActions: [Self] = {
        #if SILOQUY_REDESIGN
        return [.copyLastTranscription] + utilityActions
        #else
        return utilityActions
        #endif
    }()

    private static let utilityActions: [Self] = [
        .pasteLastTranscription,
        .pasteLastEnhancement,
        .retryLastTranscription,
        .openHistoryWindow,
        .quickAddToDictionary
    ]

    static let miniRecorderStoredActions: [Self] = [
        .cancelRecorder,
        .toggleEnhancement
    ]

    static let legacyKeyboardShortcutActions: [Self] = [
        .primaryRecording,
        .secondaryRecording,
        .pasteLastTranscription,
        .pasteLastEnhancement,
        .retryLastTranscription,
        .cancelRecorder,
        .openHistoryWindow,
        .quickAddToDictionary,
        .toggleEnhancement
    ]

    private static func displayNumber(forMiniRecorderIndex index: Int) -> String {
        index == 9 ? "10" : "\(index + 1)"
    }
}
