#if SILOQUY_REDESIGN
import SwiftUI

/// Keep output choices separate from the recorder's stable, sparse shortcut slots.
struct DevOutputChoices {
    let standard: CustomPrompt?
    let translations: [CustomPrompt]

    var ordered: [CustomPrompt] { [standard].compactMap { $0 } + translations }

    init(_ prompts: [CustomPrompt]) {
        let builtIns = prompts.filter(PredefinedPrompts.isBuiltIn)
        standard = builtIns.first { !$0.isTranslation }
        translations = builtIns.filter(\.isTranslation)
    }
}

struct DevOutputMenu: View {
    var inMenuBar = false
    let openLanguages: () -> Void
    let manageWritingTools: () -> Void
    @EnvironmentObject private var engine: VoiceInkEngine
    @EnvironmentObject private var service: AIEnhancementService
    @EnvironmentObject private var ai: AIService
    @ObservedObject private var languages = DictationLanguageManager.shared

    private var writingToolsTitle: String {
        let title = "Manage writing tools"
        let gemma = ai.gemmaService
        guard engine.recordingState == .idle, !gemma.needsSetup else { return title }
        if gemma.isUpdatingModel { return title + " · Updating Gemma" }
        guard gemma.updateAvailable, gemma.engineState != .initializing else { return title }
        if case .error = gemma.downloadStates[GemmaService.e4b.id] { return title + " · Update failed" }
        return title + " · Update available"
    }

    var body: some View {
        let state = engine.recordingState
        let choices = DevOutputChoices(service.allPrompts)
        let selected = service.output(for: state)
        let unavailable = state == .recording && selected != nil && ai.gemmaService.needsSetup
        let name = unavailable ? (selected?.isTranslation == true ? "Translation needs Gemma" : "Refinement needs Gemma")
                               : selected?.devActionTitle ?? "Original"
        let title = state == .idle ? "Default output" : "This dictation"
        Menu {
            outputRow(nil, selected: selected, state: state)
            if let standard = choices.standard {
                outputRow(standard, selected: selected, state: state)
            }
            if !choices.translations.isEmpty {
                Divider()
                ForEach(choices.translations) { outputRow($0, selected: selected, state: state) }
            }
            if inMenuBar, state == .idle {
                Divider()
                if choices.translations.isEmpty {
                    Button("Add a language to translate…", action: openLanguages)
                }
                Button(writingToolsTitle + "…", action: manageWritingTools)
            }
        } label: {
            let current = unavailable ? name : selected?.flagIcon.map { "\($0)  \(name)" } ?? name
            if inMenuBar {
                Text("\(title) · \(current.count > 30 ? String(current.prefix(29)) + "…" : current)")
            } else {
                Text(current).lineLimit(1).truncationMode(.tail)
            }
        }
        .fixedSize(horizontal: !inMenuBar && name.count < 32, vertical: true)
        .accessibilityLabel(title)
        .accessibilityValue(name)
        .disabled(state != .idle && state != .recording)

        if !inMenuBar {
            Button("Manage writing tools", action: manageWritingTools)
                .buttonStyle(.link)
                .fixedSize(horizontal: false, vertical: true)
            DevOutputHint(gemma: ai.gemmaService, language: languages.current, output: selected,
                          alternate: state == .idle ? service.activePrompt : service.livePrompt,
                          state: state)
        }
    }

    private func outputRow(_ prompt: CustomPrompt?, selected: CustomPrompt?, state: RecordingState) -> some View {
        let title = prompt?.devActionTitle ?? "Original"
        let flag = prompt?.flagIcon.map { "\($0)  " } ?? ""
        let checked = prompt?.id == selected?.id
        return Button {
            // A menu can stay open while the recording shortcut is pressed.
            guard state == engine.recordingState else { return }
            service.selectOutput(prompt, for: state)
        } label: {
            if checked {
                Label(flag + title, systemImage: "checkmark")
            } else {
                Text(flag + title)
            }
        }
        .accessibilityAddTraits(checked ? .isSelected : [])
    }
}

private struct DevOutputHint: View {
    @ObservedObject var gemma: GemmaService
    @ObservedObject private var shortcuts = DevShortcutHints.shared
    let language: DictationLanguage
    let output: CustomPrompt?
    let alternate: CustomPrompt?
    let state: RecordingState

    var body: some View {
        Text(description)
            .foregroundStyle(output != nil && gemma.needsSetup ? Color.orange : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var description: String {
        if state == .recording && output?.isTranslation == true && gemma.needsSetup {
            return "Choose Original to use your own words. Otherwise, nothing will be pasted automatically."
        }
        if !gemma.isUpdatingModel, case .downloading = gemma.downloadStates[GemmaService.e4b.id] {
            return "Gemma is downloading. You can keep dictating with Original."
        }
        if !gemma.isModelDownloaded {
            return output == nil ? "Download Gemma to refine or translate your words." : "Download Gemma to use this output."
        }
        if case .error = gemma.engineState {
            return "Gemma couldn’t load. Retry or repair it in Writing tools."
        }
        let toggle = shortcuts.availableLabel(for: .toggleEnhancement)
        if state == .recording {
            guard let toggle else { return "Changes apply only to this dictation." }
            let other = output == nil ? alternate?.devActionTitle ?? "Refine wording" : "Original"
            return "Tap \(toggle) for “\(other)” just this time."
        }
        if let target = output?.targetLanguage, let destination = DictationLanguage.named(target) {
            return "Speak \(language.tileName). Siloquy translates into \(destination.tileName)."
        }
        if output?.id == PredefinedPrompts.defaultPromptId {
            return "Removes repetition and improves grammar while keeping your meaning."
        }
        guard state == .idle, let toggle else { return "Keeps your wording without AI edits." }
        if let alternate, alternate.id != PredefinedPrompts.defaultPromptId {
            return "No AI edits. Tap \(toggle) while speaking for “\(alternate.devActionTitle)”."
        }
        return "No AI edits. Tap \(toggle) while speaking to refine your words."
    }
}
#endif
