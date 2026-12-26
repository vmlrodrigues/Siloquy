#if SILOQUY_REDESIGN
import SwiftUI

struct DevLanguages: View {
    @ObservedObject private var languages = DictationLanguageManager.shared
    @EnvironmentObject private var models: TranscriptionModelManager
    @EnvironmentObject private var engine: VoiceInkEngine
    @ObservedObject private var files = AudioTranscriptionManager.shared
    @EnvironmentObject private var fluid: FluidAudioModelManager
    @EnvironmentObject private var whisper: WhisperModelManager
    @EnvironmentObject private var writing: AIEnhancementService
    @State private var removing: DictationLanguage?
    @AppStorage(PendingSetupLanguage.key) private var pendingLanguage: String?
    let manageWritingTools: () -> Void

    private var languageGuidance: String {
        if files.isProcessingAudio { return "Finish processing audio before switching languages." }
        if languages.isPreparingOffline { return "Finish preparing speech models before switching languages." }
        if engine.recordingState != .idle { return "Finish this dictation before switching languages." }
        return "Choose the language you’ll speak. Siloquy remembers a separate output for each one."
    }

    var body: some View {
        HStack {
            WorkspaceTitle("Languages")
            Spacer()
            if !languages.addable.isEmpty {
                Menu {
                    ForEach(languages.addable) { language in
                        Button("\(language.flag)  \(language.nativeName) · \(language.englishName)") {
                            languages.enable(language)
                        }
                    }
                } label: {
                    Label("Add language", systemImage: "plus")
                        .font(.system(size: 14, weight: .medium))
                        .padding(.horizontal, 16)
                        .frame(height: 38)
                        .background(Color.siloquyInk, in: Capsule())
                        .foregroundStyle(Color.siloquyPaper)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(engine.recordingState != .idle || files.isProcessingAudio || languages.isPreparingOffline)
            }
        }

        VStack(alignment: .leading, spacing: 0) {
            Text(languageGuidance)
                .foregroundStyle(Color.siloquySecondaryInk)
                .padding(.bottom, 16)
            Divider()
            ForEach(languages.enabled) { language in
                languageRow(language)
                Divider()
            }
        }
        .disabled(engine.recordingState != .idle || files.isProcessingAudio || languages.isPreparingOffline)
        .confirmationDialog(
            "Remove \(removing?.nativeName ?? "")?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible,
            presenting: removing
        ) { language in
            Button("Remove", role: .destructive) {
                languages.disable(language)
            }
        } message: { language in
            Text(removalMessage(for: language))
        }

        // Keep individual downloads one click away for new languages.
        // The combined action also handles working, older installations.
        if languages.isPreparingOffline || languages.offlinePreparation.count > 1 ||
            languages.offlinePreparation.contains(where: { item in
                item.languages.contains { languages.modelNameByLanguage[$0.id] != item.model.name }
            }) {
            DevOfflinePreparation()
        }

        VStack(alignment: .leading, spacing: 12) {
            Text("Write in another language").font(.headline)
            Text("Add the destination language above. On Home, keep the language you speak and choose the destination under Default output.")
                .foregroundStyle(Color.siloquySecondaryInk)
                .fixedSize(horizontal: false, vertical: true)
            Button("Manage writing tools", action: manageWritingTools)
                .buttonStyle(.link)
        }
    }

    private func removalMessage(for language: DictationLanguage) -> String {
        var message = language == languages.current
            ? "Dictation will switch to English." : "You can add this language again."
        if language == languages.current && !languages.isReady(.english) {
            message = "English will be selected, but it isn’t ready. You’ll need to download English or select another ready language before dictating."
        }
        let sources = writing.sourcesTranslating(to: language).map(\.nativeName)
        if !sources.isEmpty {
            message += " \(sources.joined(separator: ", ")) will use Original until you add \(language.nativeName) again or choose a different output."
        }
        return message + " Downloads stay on your Mac."
    }

    private func languageRow(_ language: DictationLanguage) -> some View {
        let state = languages.state(of: language)
        let active = languages.current == language && state.isReady &&
            state.selected?.name == models.currentTranscriptionModel?.name
        return HStack(spacing: 14) {
            Text(language.flag).font(.title2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(language.nativeName)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color.siloquyInk)
                    .accessibilityAddTraits(.isHeader)
                Text(state.selected?.displayName ?? "Unavailable on this Mac")
                    .foregroundStyle(Color.siloquySecondaryInk)
                if pendingLanguage == language.id && !active {
                    Text("Chosen during setup")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(Color.siloquySecondaryInk)
                }
            }
            Spacer()
            if active {
                Label("Active", systemImage: "checkmark.circle.fill")
                    .fontWeight(.medium)
                    .foregroundStyle(Color.siloquyInk)
            } else if state.isReady {
                Button("Use \(language.nativeName)") { languages.select(language) }
            } else if let speech = state.selected as? FluidAudioModel {
                speechDownload(speech)
            } else if languages.isDownloading(language) {
                ProgressView().controlSize(.small)
                Text("Downloading…")
            } else if state.selected?.provider == .nativeApple {
                Button("Download Apple Speech") { Task { await languages.download(language) } }
            } else if let speech = state.selected as? WhisperModel {
                if let progress = whisper.downloadProgress[speech.name + "_main"] {
                    DownloadProgressView(modelName: speech.name, downloadProgress: whisper.downloadProgress)
                        .frame(width: 190)
                        .accessibilityValue(progress.formatted(.percent))
                } else {
                    let error = whisper.downloadErrors[speech.name]
                    let repair = whisper.needsRepair.contains(speech.name)
                    Button(repair ? "Repair · \(speech.size)" : error == nil ? "Download · \(speech.size)" : "Retry download") {
                        Task { await whisper.downloadModel(speech) }
                    }
                    .help(error ?? (repair ? "The model is missing or unreadable. Download a fresh copy." : "Download \(speech.displayName) to this Mac"))
                }
            }
            if language.isRemovable {
                Button { removing = language } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove \(language.nativeName)")
                    .help("Remove \(language.nativeName)")
            }
        }
        .padding(.vertical, 16)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private func speechDownload(_ speech: FluidAudioModel) -> some View {
        if let status = fluid.downloadStatus(for: speech) {
            ParakeetDownloadProgress(status: status)
                .frame(width: 252)
            if fluid.canCancelLanguageDownload(speech) {
                Button("Cancel") { fluid.cancelLanguageDownload(speech) }
                    .accessibilityLabel("Cancel \(speech.displayName) download")
                    .help("Stop this download for all languages that use \(speech.displayName)")
            }
        } else {
            let error = fluid.setupGuidance(for: speech)
            let repair = fluid.needsRepair(speech)
            Button(repair ? "Repair · \(speech.size)" : error == nil ? "Download · \(speech.size)" : "Retry download") {
                fluid.startLanguageDownload(speech)
            }
            .help(error ?? "Download \(speech.displayName) to this Mac")
        }
    }
}
#endif
