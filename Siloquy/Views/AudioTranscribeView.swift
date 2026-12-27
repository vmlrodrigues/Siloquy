import SwiftUI
import SwiftData
import UniformTypeIdentifiers

struct AudioTranscribeView: View {
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var engine: VoiceInkEngine
    @EnvironmentObject private var enhancementService: AIEnhancementService
    @StateObject private var transcriptionManager = AudioTranscriptionManager.shared
    @State private var isDropTargeted = false
    #if SILOQUY_REDESIGN
    @Environment(\.workspaceNavigation) private var navigation
    @ObservedObject private var languages = DictationLanguageManager.shared
    @EnvironmentObject private var ai: AIService
    @State private var confirmClear = false
    #else
    @State private var isEnhancementEnabled = false
    @State private var selectedPromptId: UUID?
    #endif
    @State private var expandedItemId: UUID?

    var body: some View {
        Group {
            if transcriptionManager.queue.isEmpty {
                emptyStateView
            } else {
                queueFormView
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if SILOQUY_REDESIGN
        .background(Color.siloquyPaper)
        .alert("Discard temporary transcripts?", isPresented: $confirmClear) {
            Button("Cancel", role: .cancel) {}
            Button("Clear list", role: .destructive) { clearList() }
        } message: {
            Text("Temporary results aren’t in History. Copy or save them before clearing this list. Your original files won’t change.")
        }
        #else
        .background(Color(NSColor.controlBackgroundColor))
        #endif
        .onDrop(of: [.fileURL, .data, .audio, .movie], isTargeted: $isDropTargeted) { providers in
            handleDroppedFiles(providers)
            return true
        }
        .overlay {
            if isDropTargeted && !transcriptionManager.queue.isEmpty {
                dropOverlay
            }
        }
        #if !SILOQUY_REDESIGN
        .onReceive(NotificationCenter.default.publisher(for: .openFileForTranscription)) { notification in
            if let url = notification.userInfo?["url"] as? URL {
                transcriptionManager.addToQueue(urls: [url])
            }
        }
        #endif
        .onChange(of: transcriptionManager.lastCompletedItemId) { _, newId in
            if let newId {
                withAnimation(.easeInOut(duration: 0.3)) {
                    expandedItemId = newId
                }
            }
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        #if SILOQUY_REDESIGN
        VStack(spacing: 16) {
            Image(systemName: "waveform.badge.plus")
                .font(.system(size: 36, weight: .medium))
                .foregroundStyle(Color.siloquyAccent)
                .accessibilityHidden(true)
            Text("Drop audio or video here")
                .font(.system(size: 30, weight: .semibold, design: .serif))
                .foregroundStyle(Color.siloquyInk)
            Text("Transcribe in \(languages.current.nativeName) on this Mac.")
                .font(.title3).foregroundStyle(.secondary)
            Button("Choose files…", action: selectFiles)
                .buttonStyle(SetupAction())
                .padding(.top, 6)
            Text("You can review the files and choose the output before starting.")
                .foregroundStyle(.secondary)
        }
        .padding(40)
        .frame(maxWidth: 570)
        .background(Color.siloquyAccent.opacity(isDropTargeted ? 0.09 : 0), in: .rect(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .strokeBorder(isDropTargeted ? Color.siloquyAccent : Color.secondary.opacity(0.4),
                              style: StrokeStyle(lineWidth: 1.5, dash: [6]))
        }
        #else
        VStack(spacing: 0) {
            Spacer()

            ZStack {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(.windowBackgroundColor).opacity(0.4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .strokeBorder(
                                style: StrokeStyle(lineWidth: 2, dash: [8])
                            )
                            .foregroundColor(isDropTargeted ? .accentColor : .gray.opacity(0.5))
                    )
                    .animation(.easeInOut(duration: 0.15), value: isDropTargeted)

                VStack(spacing: 14) {
                    Image(systemName: "arrow.down.doc")
                        .font(.system(size: 32))
                        .foregroundColor(isDropTargeted ? .accentColor : .gray)

                    Text("Drop audio or video files here")
                        .font(.headline)

                    Text("or")
                        .foregroundColor(.secondary)

                    Button("Choose Files") {
                        selectFiles()
                    }
                    .buttonStyle(.bordered)
                }
                .padding(32)
            }
            .frame(maxWidth: 480, maxHeight: 200)

            Text("Supports WAV, MP3, M4A, AIFF, MP4, MOV, AAC, FLAC, CAF, AMR, OGG, OPUS, 3GP")
                .font(.caption)
                .foregroundColor(.secondary)
                .padding(.top, 12)

            Spacer()
        }
        .padding()
        #endif
    }

    // MARK: - Queue Form View

    private var queueFormView: some View {
        VStack(spacing: 0) {
            topBar
            #if SILOQUY_REDESIGN
            if let setup = requiredSetup {
                HStack {
                    Text(setup.reason).foregroundStyle(.secondary)
                    Button(setup.action) {
                        if setup.needsLanguage {
                            navigation?.wrappedValue.navigate(to: .languages)
                        } else {
                            navigation?.wrappedValue.show(.enhancement)
                        }
                    }
                    .buttonStyle(.link)
                }
                .padding(.bottom, 12)
            }
            if transcriptionManager.hasTemporaryResults || DevRetentionPolicy.current == .history(minutes: 0) {
                Text("Temporary results stay here until you clear the list or quit. Copy or save them to keep them.")
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 12)
            }
            #endif
            Divider()

            let canRetry = canStart
            Form {
                ForEach(transcriptionManager.queue) { item in
                    Section {
                        AudioFileRow(
                            item: item,
                            isExpanded: expandedItemId == item.id,
                            onToggleExpand: {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    expandedItemId = expandedItemId == item.id ? nil : item.id
                                }
                            },
                            onRemove: {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    transcriptionManager.removeFromQueue(id: item.id)
                                    if expandedItemId == item.id { expandedItemId = nil }
                                }
                            },
                            canRetry: canRetry,
                            onRetry: {
                                transcriptionManager.startProcessing(modelContext: modelContext, engine: engine,
                                                                     retrying: item.id)
                            }
                        )
                    }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .safeAreaInset(edge: .bottom) {
                Text("Drop files anywhere to add more")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }
        }
    }

    // MARK: - Top Bar

    private var canStart: Bool {
        #if SILOQUY_REDESIGN
        return !transcriptionManager.isProcessingAudio && engine.recordingState == .idle
            && !languages.isPreparingOffline && requiredSetup == nil
        #else
        return !transcriptionManager.isProcessingQueue
        #endif
    }

    #if SILOQUY_REDESIGN
    private func clearList() {
        transcriptionManager.clearAll()
        expandedItemId = nil
    }

    private var fileOutput: FileOutput {
        transcriptionManager.fileOutput ?? FileOutput(service: enhancementService)
    }

    private var outputUnavailable: Bool {
        fileOutput.enhance && fileOutput.action(from: enhancementService.allPrompts) == nil
    }

    private var requiredSetup: (reason: String, action: String, needsLanguage: Bool)? {
        if !languages.isReady(languages.current) {
            return ("Set up \(languages.current.nativeName) before transcribing.", "Manage languages", true)
        }
        if outputUnavailable {
            let translation = DictationLanguage.available.contains { $0.translationPromptID == fileOutput.promptID }
            return ("Your previous file output is unavailable. Choose another output.",
                    translation ? "Manage languages" : "Manage writing tools", translation)
        }
        if fileOutput.enhance && ai.gemmaService.needsSetup {
            return ("Set up Gemma 4 E4B or choose Original.", "Manage writing tools", false)
        }
        return nil
    }

    private var topBar: some View {
        let options = fileOutput
        return HStack(spacing: 14) {
            Button("Add files…", action: selectFiles)
            Text("Language · \(languages.current.nativeName)").foregroundStyle(.secondary)
            Spacer()
            let prompts = enhancementService.allPrompts
            let choices = DevOutputChoices(prompts)
            Picker("File output", selection: Binding<UUID?>(
                get: { options.enhance ? options.promptID : nil },
                set: { id in transcriptionManager.fileOutput = FileOutput(enhance: id != nil, promptID: id) }
            )) {
                if outputUnavailable, let id = options.promptID {
                    Text("Output unavailable").tag(Optional(id)).disabled(true)
                }
                Text("Original").tag(nil as UUID?)
                ForEach(choices.ordered) { prompt in
                    Text(prompt.devActionTitle).tag(Optional(prompt.id))
                }
            }
            .frame(maxWidth: 290)
            .disabled(transcriptionManager.isProcessingQueue)
            .help("Applies only to this batch of files.")
            if transcriptionManager.isProcessingQueue {
                Button(transcriptionManager.isStopping ? "Stopping…" : "Stop") {
                    transcriptionManager.cancelProcessing()
                }
                .disabled(transcriptionManager.isStopping)
            } else {
                Button("Clear list") {
                    if transcriptionManager.hasTemporaryResults {
                        confirmClear = true
                    } else {
                        clearList()
                    }
                }
                .help("Remove files from this list. Saved transcripts stay in History.")
                if transcriptionManager.hasPendingItems {
                    Button("Transcribe") {
                        transcriptionManager.startProcessing(modelContext: modelContext, engine: engine)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canStart)
                }
            }
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 12)
    }
    #else
    private var topBar: some View {
        HStack(spacing: 10) {
            Text("\(transcriptionManager.queue.count) file\(transcriptionManager.queue.count == 1 ? "" : "s")")
                .font(.subheadline)
                .foregroundColor(.secondary)

            Button {
                selectFiles()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .medium))
                    Text("Add")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundColor(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(Color.secondary.opacity(0.12))
                )
            }
            .buttonStyle(.plain)
            .help("Add files")

            Spacer()

            enhancementControls

            if transcriptionManager.isProcessingQueue {
                Button {
                    transcriptionManager.cancelProcessing()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10, weight: .medium))
                        Text("Cancel")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundColor(.red)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule()
                            .fill(Color.red.opacity(0.12))
                    )
                }
                .buttonStyle(.plain)
                .help("Cancel transcription")
            } else if transcriptionManager.hasPendingItems {
                Button {
                    transcriptionManager.startProcessing(modelContext: modelContext, engine: engine)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10, weight: .medium))
                        Text("Start")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        Capsule()
                            .fill(Color(.controlAccentColor))
                            .shadow(color: Color(.controlAccentColor).opacity(0.2), radius: 2, x: 0, y: 1)
                    )
                }
                .buttonStyle(.plain)
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    transcriptionManager.clearAll()
                    expandedItemId = nil
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "xmark.bin")
                        .font(.system(size: 12, weight: .medium))
                    Text("Clear")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundColor(.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(Color.secondary.opacity(0.12))
                )
            }
            .buttonStyle(.plain)
            .help("Clear all items")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private var enhancementControls: some View {
        HStack(spacing: 8) {
            Toggle("AI Enhancement", isOn: $isEnhancementEnabled)
                .toggleStyle(.switch)
                .controlSize(.small)
                .onChange(of: isEnhancementEnabled) { _, newValue in
                    enhancementService.isEnhancementEnabled = newValue
                }

            if isEnhancementEnabled && !enhancementService.allPrompts.isEmpty {
                Divider().frame(height: 16)

                let promptBinding = Binding<UUID>(
                    get: {
                        selectedPromptId ?? enhancementService.allPrompts.first?.id ?? UUID()
                    },
                    set: { newValue in
                        selectedPromptId = newValue
                        enhancementService.selectedPromptId = newValue
                    }
                )

                Picker("Prompt", selection: promptBinding) {
                    ForEach(enhancementService.allPrompts) { prompt in
                        Text(prompt.title).tag(prompt.id)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
        .onAppear {
            isEnhancementEnabled = enhancementService.isEnhancementEnabled
            selectedPromptId = enhancementService.selectedPromptId
        }
    }

    #endif

    // MARK: - Drop Overlay

    private var dropOverlay: some View {
        RoundedRectangle(cornerRadius: 12)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8]))
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.accentColor.opacity(0.06))
            )
            .overlay {
                Text("Drop to add files")
                    .font(.subheadline.weight(.medium))
                    .foregroundColor(.accentColor)
            }
            .padding(16)
            .transition(.opacity)
            .animation(.easeInOut(duration: 0.15), value: isDropTargeted)
    }

    // MARK: - File Handling

    private func selectFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.audio, .movie]

        if panel.runModal() == .OK {
            transcriptionManager.addToQueue(urls: panel.urls)
        }
    }

    private func handleDroppedFiles(_ providers: [NSItemProvider]) {
        let typeIdentifiers = [
            UTType.fileURL.identifier,
            UTType.audio.identifier,
            UTType.movie.identifier,
            UTType.data.identifier,
            "public.file-url"
        ]

        for provider in providers {
            for typeIdentifier in typeIdentifiers {
                if provider.hasItemConformingToTypeIdentifier(typeIdentifier) {
                    provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, error in
                        if let error = error {
                            print("Error loading dropped file: \(error)")
                            return
                        }

                        var fileURL: URL?

                        if let url = item as? URL {
                            fileURL = url
                        } else if let data = item as? Data {
                            if let url = URL(dataRepresentation: data, relativeTo: nil) {
                                fileURL = url
                            } else if let urlString = String(data: data, encoding: .utf8),
                                      let url = URL(string: urlString) {
                                fileURL = url
                            }
                        } else if let urlString = item as? String {
                            fileURL = URL(string: urlString)
                        }

                        if let finalURL = fileURL {
                            DispatchQueue.main.async {
                                self.transcriptionManager.addToQueue(urls: [finalURL])
                            }
                        }
                    }
                    break
                }
            }
        }
    }
}
