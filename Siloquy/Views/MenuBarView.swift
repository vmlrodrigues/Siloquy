import SwiftUI
import LaunchAtLogin

struct MenuBarView: View {
    @EnvironmentObject var engine: VoiceInkEngine
    @EnvironmentObject var recorderUIManager: RecorderUIManager
    @EnvironmentObject var transcriptionModelManager: TranscriptionModelManager
    @EnvironmentObject var whisperModelManager: WhisperModelManager
    @EnvironmentObject var recordingShortcutManager: RecordingShortcutManager
    @EnvironmentObject var menuBarManager: MenuBarManager
    @EnvironmentObject var updaterViewModel: UpdaterViewModel
    @EnvironmentObject var enhancementService: AIEnhancementService
    #if !SILOQUY_REDESIGN
    @EnvironmentObject var aiService: AIService
    #endif
    @ObservedObject var audioDeviceManager = AudioDeviceManager.shared
    #if SILOQUY_REDESIGN
    @ObservedObject private var shortcuts = DevShortcutHints.shared
    @ObservedObject private var languages = DictationLanguageManager.shared
    @ObservedObject private var files = AudioTranscriptionManager.shared
    #endif
    #if !LOCAL_BUILD
    @State private var launchAtLoginEnabled = LaunchAtLogin.isEnabled
    #endif
    
    #if SILOQUY_REDESIGN
    private var recorderAction: String {
        switch engine.recordingState {
        case .idle: "Start dictation"
        case .recording: "Stop dictation"
        case .starting: "Cancel dictation"
        case .transcribing: "Transcribing…"
        case .enhancing: "Enhancing…"
        case .busy: "Working…"
        }
    }
    #endif

    #if SILOQUY_REDESIGN
    private let retryTitle = ShortcutAction.retryLastTranscription.displayName
    private let copyTitle = ShortcutAction.copyLastTranscription.displayName
    private let settingsTitle = "Settings…"
    #else
    private let retryTitle = "Retry Last Transcription"
    private let copyTitle = "Copy Last Transcription"
    private let settingsTitle = "Settings"
    #endif

    var body: some View {
        VStack {
            #if SILOQUY_REDESIGN
            if engine.recordingState == .starting {
                Button(recorderAction) {
                    let startID = engine.activeRecordingStartID
                    Task { @MainActor in
                        guard let startID, engine.activeRecordingStartID == startID else { return }
                        await recorderUIManager.cancelRecording()
                    }
                }
            } else {
                Button(recorderAction) { recorderUIManager.handleToggleMiniRecorder() }
                    .disabled(engine.recordingState != .recording &&
                              (engine.recordingState != .idle || files.isProcessingAudio || languages.isPreparingOffline))
            }
            Button("Open \(AppContainer.displayName)") { menuBarManager.openMainWindowAndNavigate(to: "Home") }
            if shortcuts.needsAccessReview {
                Divider()
                Text("Shortcuts and automatic paste are off")
                Button("Review permissions…") {
                    menuBarManager.openMainWindowAndNavigate(to: ViewType.permissions.rawValue)
                }
                Button("Keep using manual copy") { shortcuts.keepManualCopy() }
            }
            #else
            Button("Toggle Recorder") {
                recorderUIManager.handleToggleMiniRecorder()
            }
            #endif

            Divider()

            #if SILOQUY_REDESIGN
            Menu("Dictation language · \(languages.current.nativeName)") {
                ForEach(languages.enabled) { language in
                    Button {
                        languages.select(language)
                    } label: {
                        if languages.current == language && languages.isReady(language) &&
                            languages.model(for: language)?.name == transcriptionModelManager.currentTranscriptionModel?.name {
                            Label(language.nativeName, systemImage: "checkmark")
                        } else {
                            Text(language.nativeName)
                        }
                    }
                    .disabled(!languages.isReady(language) || engine.recordingState != .idle ||
                              files.isProcessingAudio || languages.isPreparingOffline)
                }
                Divider()
                Button("Manage languages…") {
                    menuBarManager.openMainWindowAndNavigate(to: "Languages")
                }
            }
            #else
            Menu {
                ForEach(transcriptionModelManager.usableModels, id: \.id) { model in
                    Button {
                        Task {
                            transcriptionModelManager.setDefaultTranscriptionModel(model)
                        }
                    } label: {
                        HStack {
                            Text(model.displayName)
                            if transcriptionModelManager.currentTranscriptionModel?.id == model.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }

                Divider()

                Button("Manage Models") {
                    menuBarManager.openMainWindowAndNavigate(to: "AI Models")
                }
            } label: {
                HStack {
                    Text("Transcription Model: \(transcriptionModelManager.currentTranscriptionModel?.displayName ?? "None")")
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10))
                }
            }
            
            #endif

            Divider()
            
            #if SILOQUY_REDESIGN
            DevOutputMenu(inMenuBar: true, openLanguages: {
                menuBarManager.openMainWindowAndNavigate(to: "Languages")
            }, manageWritingTools: {
                menuBarManager.openMainWindowAndNavigate(to: "Enhancement")
            })
            #else
            Toggle("AI Enhancement", isOn: $enhancementService.isEnhancementEnabled)

            Menu {
                ForEach(enhancementService.allPrompts) { prompt in
                    Button {
                        enhancementService.setActivePrompt(prompt)
                    } label: {
                        HStack {
                            Image(systemName: prompt.icon)
                                .foregroundColor(.accentColor)
                            Text(prompt.title)
                            if enhancementService.selectedPromptId == prompt.id {
                                Spacer()
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack {
                    Text("Prompt: \(enhancementService.activePrompt?.title ?? "None")")
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10))
                }
            }
            
            Menu {
                ForEach(aiService.connectedProviders, id: \.self) { provider in
                    Button {
                        aiService.selectedProvider = provider
                    } label: {
                        HStack {
                            Text(provider.rawValue)
                            if aiService.selectedProvider == provider {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }

                if aiService.connectedProviders.isEmpty {
                    Text("No providers connected")
                        .foregroundColor(.secondary)
                }
            } label: {
                HStack {
                    Text("AI Provider: \(aiService.selectedProvider.rawValue)")
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10))
                }
            }
            
            Menu {
                ForEach(aiService.availableModels, id: \.self) { model in
                    Button {
                        aiService.selectModel(model)
                    } label: {
                        HStack {
                            Text(model)
                            if aiService.currentModel == model {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }

                if aiService.availableModels.isEmpty {
                    Text("No models available")
                        .foregroundColor(.secondary)
                }
            } label: {
                HStack {
                    Text("AI Model: \(aiService.currentModel)")
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10))
                }
            }
            
            LanguageSelectionView(transcriptionModelManager: transcriptionModelManager, displayMode: .menuItem, whisperPrompt: whisperModelManager.whisperPrompt)
            #endif

            #if SILOQUY_REDESIGN
            DevMicrophoneMenu()
            #else
            Menu {
                ForEach(audioDeviceManager.availableDevices, id: \.id) { device in
                    Button {
                        audioDeviceManager.selectDeviceAndSwitchToCustomMode(id: device.id)
                    } label: {
                        HStack {
                            Text(device.name)
                            if audioDeviceManager.getCurrentDevice() == device.id {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }

                if audioDeviceManager.availableDevices.isEmpty {
                    Text("No devices available")
                        .foregroundColor(.secondary)
                }
            } label: {
                HStack {
                    Text("Audio Input")
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10))
                }
            }

            #endif
            Divider()

            Button(retryTitle) {
                LastTranscriptionService.retryLastTranscription(
                    from: engine.modelContext,
                    transcriptionModelManager: transcriptionModelManager,
                    serviceRegistry: engine.serviceRegistry,
                    enhancementService: enhancementService
                )
            }

            Button(copyTitle) {
                LastTranscriptionService.copyLastTranscription(from: engine.modelContext)
            }
            #if SILOQUY_REDESIGN
            .keyboardShortcut(ShortcutStore.hasOverride(for: .copyLastTranscription) ? nil : KeyboardShortcut("c", modifiers: [.command, .shift]))
            #else
            .keyboardShortcut("c", modifiers: [.command, .shift])
            #endif
            
            Button("History") {
                #if SILOQUY_REDESIGN
                menuBarManager.openMainWindowAndNavigate(to: "History")
                #else
                menuBarManager.openHistoryWindow()
                #endif
            }
            #if SILOQUY_REDESIGN
            .keyboardShortcut(ShortcutStore.hasOverride(for: .openHistoryWindow) ? nil : KeyboardShortcut("h", modifiers: [.command, .shift]))
            #else
            .keyboardShortcut("h", modifiers: [.command, .shift])
            #endif
            
            Button(settingsTitle) {
                menuBarManager.openMainWindowAndNavigate(to: "Settings")
            }
            .keyboardShortcut(",", modifiers: .command)
            
            #if !LOCAL_BUILD
            Button(menuBarManager.isMenuBarOnly ? "Show Dock Icon" : "Hide Dock Icon") {
                menuBarManager.toggleMenuBarOnly()
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
            
            Toggle("Launch at Login", isOn: $launchAtLoginEnabled)
                .onChange(of: launchAtLoginEnabled) { oldValue, newValue in
                    LaunchAtLogin.isEnabled = newValue
                }
            
            Divider()
            
            Button("Check for Updates") {
                updaterViewModel.checkForUpdates()
            }
            .disabled(!updaterViewModel.canCheckForUpdates)
            #endif
            
            #if SILOQUY_REDESIGN
            Menu("Help and Support") {
                Button("Getting started") { SiloquyGuide.setup.open() }
                Button("Keyboard shortcuts") { SiloquyGuide.shortcuts.open() }
                Button("Writing tools") { SiloquyGuide.writingTools.open() }
                Button("Troubleshooting") { SiloquyGuide.help.open() }
                Divider()
                Button("Contact support", action: EmailSupport.openSupportEmail)
            }
            #else
            Button("Help and Support") {
                EmailSupport.openSupportEmail()
            }
            #endif
            
            Divider()

            Button("Quit Siloquy") {
                NSApplication.shared.terminate(nil)
            }
        }
    }
}
