#if SILOQUY_REDESIGN
import SwiftUI
import SwiftData

struct HistoryTranscriptText: View {
    let text: String

    var body: some View {
        let content = Text(verbatim: text)
            .textSelection(.enabled)
            .lineSpacing(3)
            .frame(maxWidth: .infinity, alignment: .leading)
        ViewThatFits(in: .vertical) {
            content.fixedSize(horizontal: false, vertical: true)
            ScrollView { content }.frame(height: 280)
        }
        .frame(maxHeight: 280, alignment: .topLeading)
        // A grouped Form can stretch short text after measuring the row,
        // pushing playback controls outside the card.
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Text actions remain available after the recording has been cleaned up.
/// Each expansion starts on the same version shown in the collapsed preview.
struct DevHistoryDetail: View {
    let transcription: Transcription
    var onInfoTap: (() -> Void)?
    @EnvironmentObject private var enhancement: AIEnhancementService
    @State private var showRaw = false
    @State private var enhancing = false
    @State private var failure: String?
    @ObservedObject private var cleanup = TranscriptionAutoCleanupService.shared

    private var audioURL: URL? {
        guard let path = transcription.audioFileURL else { return nil }
        return cleanup.playableRecording(path)
    }

    var body: some View {
        let raw = transcription.historyRawText
        let enhanced = transcription.historyEnhancedText
        let showingRaw = enhanced == nil || (showRaw && raw != nil)
        let audio = audioURL
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if raw != nil && enhanced != nil {
                    Picker("Version", selection: $showRaw) {
                        Text("Original").tag(true)
                        Text(transcription.historyLabel).tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 204)
                } else {
                    Text(transcription.historyLabel).fontWeight(.medium)
                }
                Spacer()
                if enhancing {
                    ProgressView().controlSize(.small)
                    Text("Enhancing…").foregroundStyle(.secondary)
                } else if cleanup.canSelect(transcription) {
                    if let previous = cleanup.previousVersion(of: transcription) {
                        let current = transcription.historyVersion
                        Button("Undo") {
                            if save(current, as: previous, raw: raw) { cleanup.forgetEdit(transcription.id) }
                        }
                        .help("Restore the previous result")
                    }
                    if let raw, let ai = enhancement.getAIService() {
                        DevHistoryActions(gemma: ai.gemmaService, source: transcription.historyLanguage,
                                          changeLanguage: changeLanguage) { action, source in
                            enhance(raw, with: action, source: source)
                        }
                    } else if audio != nil {
                        HistoryLanguageMenu(source: transcription.historyLanguage, choose: changeLanguage)
                    }
                }
                if let text = showingRaw ? raw : enhanced {
                    CopyIconButton(textToCopy: text)
                        .accessibilityLabel(showingRaw ? "Copy original" : transcription.historyCopyLabel)
                }
                if audio == nil, let onInfoTap {
                    Button(action: onInfoTap) { Image(systemName: "info.circle") }
                        .buttonStyle(.plain)
                        .help("View details")
                        .accessibilityLabel("View details")
                }
            }
            if let failure {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
            }
            if let text = showingRaw ? raw : enhanced {
                HistoryTranscriptText(text: text)
            } else if transcription.historyStatus == .failed {
                Text(verbatim: transcription.text).foregroundStyle(.secondary)
            }
            if let audio {
                AudioPlayerView(url: audio, transcription: transcription, onInfoTap: onInfoTap)
            }
        }
    }

    private func enhance(_ raw: String, with prompt: CustomPrompt, source: DictationLanguage) {
        guard !enhancing else { return }
        enhancing = true
        failure = nil
        let previous = transcription.historyVersion
        Task { @MainActor in
            defer { enhancing = false }
            do {
                let (output, duration, name) = try await enhancement.enhance(
                    raw, transcriptionLanguageCode: source.baseCode, prompt: prompt, sourceLanguage: source
                )
                let update = Transcription.HistoryVersion(
                    text: output, model: GemmaService.e4b.displayName, prompt: name, duration: duration,
                    languageID: source.id
                )
                if save(previous, as: update, raw: raw) {
                    cleanup.rememberEdit(of: transcription, previous: previous)
                }
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func changeLanguage(_ source: DictationLanguage) {
        guard cleanup.canSelect(transcription), source != transcription.historyLanguage else { return }
        let previous = transcription.historyVersion
        let oldSelection = showRaw
        if save(previous, as: previous.withLanguage(source), raw: transcription.historyRawText) {
            showRaw = oldSelection
            cleanup.rememberEdit(of: transcription, previous: previous)
        }
    }

    private func save(_ previous: Transcription.HistoryVersion, as update: Transcription.HistoryVersion,
                      raw: String?) -> Bool {
        do {
            guard try transcription.replaceHistoryVersion(previous, with: update, raw: raw, files: .shared) else {
                failure = "This dictation changed. Try again."
                return false
            }
            failure = nil
            showRaw = false
            return true
        } catch {
            failure = "Couldn’t save the result. Try again."
            return false
        }
    }
}

private struct HistoryLanguageMenu: View {
    let source: DictationLanguage?
    let choose: (DictationLanguage) -> Void

    var body: some View {
        Menu(source == nil ? "Original language…" : "Change original language") {
            ForEach(DictationLanguage.available) { language in
                Button { choose(language) } label: {
                    if language == source {
                        Label(language.nativeName, systemImage: "checkmark")
                    } else {
                        Text("\(language.flag)  \(language.nativeName)")
                    }
                }
            }
        }
        .fixedSize()
        .help("Set the spoken language for this recording. The text stays the same.")
    }
}

/// A deliberate action on one item. Never enable the recorder or change its prompt.
private struct DevHistoryActions: View {
    @ObservedObject var gemma: GemmaService
    let source: DictationLanguage?
    let changeLanguage: (DictationLanguage) -> Void
    let perform: (CustomPrompt, DictationLanguage) -> Void
    @EnvironmentObject private var enhancement: AIEnhancementService
    @State private var showSetup = false

    var body: some View {
        if gemma.needsSetup {
            Menu {
                Button("Set up writing tools…") { showSetup = true }
                Divider()
                HistoryLanguageMenu(source: source, choose: changeLanguage)
            } label: {
                Label("Set up writing tools…", systemImage: "sparkles")
            } primaryAction: {
                showSetup = true
            }
            .popover(isPresented: $showSetup) {
                DevGemmaStatus(gemma: gemma)
                    .padding()
                    .frame(width: 460)
            }
        } else if let source {
            let choices = DevOutputChoices(enhancement.historyPrompts(for: source))
            if let standard = choices.standard {
                Menu {
                    actions(choices, for: source)
                    Divider()
                    HistoryLanguageMenu(source: source, choose: changeLanguage)
                } label: {
                    Label(standard.devActionTitle, systemImage: "sparkles")
                } primaryAction: {
                    perform(standard, source)
                }
                .fixedSize()
                .help("Refine the original in \(source.tileName) or translate it.")
            }
        } else {
            // An older item can be labelled for Retry without rewriting it.
            Menu("Original language…") {
                ForEach(DictationLanguage.available) { language in
                    Menu("\(language.flag)  \(language.nativeName)") {
                        Button("Set original language") { changeLanguage(language) }
                        Divider()
                        actions(DevOutputChoices(enhancement.historyPrompts(for: language)), for: language)
                    }
                }
            }
            .fixedSize()
            .help("Set the spoken language, refine the wording or translate this older dictation.")
        }
    }

    private func actions(_ choices: DevOutputChoices, for language: DictationLanguage) -> some View {
        ForEach(choices.ordered) { prompt in
            Button(prompt.devActionTitle) { perform(prompt, language) }
        }
    }
}
#endif
