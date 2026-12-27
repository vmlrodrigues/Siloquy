#if SILOQUY_REDESIGN
import AVFoundation
import SwiftUI

struct DevHome: View {
    let openLanguages: () -> Void
    let updates: [ModelUpdate]
    let reviewUpdates: () -> Void
    let show: (ViewType) -> Void
    @EnvironmentObject private var models: TranscriptionModelManager
    @EnvironmentObject private var engine: VoiceInkEngine
    @EnvironmentObject private var recordingKeys: RecordingShortcutManager
    @EnvironmentObject private var enhancement: AIEnhancementService
    @EnvironmentObject private var ai: AIService
    @EnvironmentObject private var fluid: FluidAudioModelManager
    @ObservedObject private var files = AudioTranscriptionManager.shared
    @ObservedObject private var devices = AudioDeviceManager.shared
    @ObservedObject private var languages = DictationLanguageManager.shared
    @ObservedObject private var shortcuts = DevShortcutHints.shared
    @State private var microphone = AVCaptureDevice.authorizationStatus(for: .audio)
    @AppStorage(PendingSetupLanguage.key) private var pendingLanguage: String?
    private var access: DictationAccess { shortcuts.access }

    var body: some View {
        let state = languages.state(of: languages.current)
        let active = models.currentTranscriptionModel
        let ready = state.isReady && active != nil && state.selected?.name == active?.name
        let taskTitle = currentTaskTitle(ready: ready)
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    WorkspaceTitle(taskTitle ?? shortcuts.homeTitle)
                    guidance(ready: ready)
                        .font(.system(size: 15))
                        .lineSpacing(3)
                        .foregroundStyle(Color.siloquySecondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 18) {
                        if engine.recordingState == .idle, !languages.isPreparingOffline, !files.isProcessingAudio,
                           !ready || microphone != .authorized {
                            Button("Continue setup") {
                                NotificationCenter.default.post(name: .replaySetup, object: SetupProgress.access)
                            }
                            .buttonStyle(SetupAction())
                            Button("Transcribe a file") { show(.transcribeAudio) }.buttonStyle(.link)
                        } else {
                            if taskTitle == nil {
                                Group {
                                    if shortcuts.canRestart {
                                        ShortcutRestartButton()
                                    } else if shortcuts.needsPermissionReview {
                                        Button("Review permissions") { show(.permissions) }
                                    }
                                }
                                .buttonStyle(.link)
                                .font(.system(size: 14, weight: .medium))
                            }
                            Button {
                                show(.transcribeAudio)
                            } label: {
                                Label(files.isProcessingQueue ? "View file progress" : "Transcribe a file", systemImage: "waveform.badge.plus")
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 14, weight: .medium))
                            .disabled(languages.isPreparingOffline || files.isRetrying)
                        }
                    }
                    .padding(.top, 12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if engine.recordingState == .recording {
                    LiveLevel(recorder: engine.recorder)
                        .frame(width: 280, height: 185)
                } else {
                    SetupKeyArt(shortcut: shortcuts.available ? shortcuts.recording : nil)
                        .frame(width: 280, height: 185)
                }
            }

            if !updates.isEmpty {
                ModelUpdateLink(models: updates, phase: { $0.phase(gemma: ai.gemmaService, fluid: fluid) },
                                review: reviewUpdates)
            }
            Divider()
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 8) {
                    Label("Dictation language", systemImage: "globe")
                        .font(.system(size: 15, weight: .semibold))
                    Menu {
                        ForEach(languages.enabled) { language in
                            Button {
                                languages.select(language)
                            } label: {
                                if language == languages.current {
                                    Label(language.nativeName, systemImage: "checkmark")
                                } else {
                                    Text(language.nativeName)
                                }
                            }
                            .disabled(!languages.isReady(language))
                        }
                    } label: {
                        Text("\(languages.current.flag)  \(languages.current.nativeName)")
                    }
                    .accessibilityLabel("Dictation language")
                    .accessibilityValue(languages.current.nativeName)
                    .fixedSize()
                    .disabled(engine.recordingState != .idle || files.isProcessingAudio || languages.isPreparingOffline)
                    Button("Manage languages", action: openLanguages)
                        .buttonStyle(.link)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Label(engine.recordingState == .idle ? "Default output" : "This dictation",
                          systemImage: "sparkles")
                        .font(.system(size: 15, weight: .semibold))
                    DevOutputMenu(openLanguages: openLanguages, manageWritingTools: { show(.enhancement) })
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
        }

        DevRecentHistory(show: show)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                microphone = AVCaptureDevice.authorizationStatus(for: .audio)
            }
    }

    private func currentTaskTitle(ready: Bool) -> String? {
        switch engine.recordingState {
        case .idle:
            if languages.isPreparingOffline { return "Preparing offline dictation…" }
            if files.isRetrying { return "Retrying recording…" }
            if files.isProcessingQueue { return files.isStopping ? "Stopping file transcription…" : "Transcribing files…" }
            guard ready, microphone == .authorized, devices.microphoneUnavailableReason == nil else { return "Finish setup." }
            if shortcuts.canRestart { return nil }
            if let prompt = enhancement.output(for: .idle), ai.gemmaService.needsSetup {
                return prompt.isTranslation ? "Translation needs setup." : "Writing tools need setup."
            }
            return nil
        case .starting: return "Starting the mic…"
        case .recording: return "Listening…"
        case .transcribing: return "Transcribing…"
        case .enhancing: return enhancement.livePrompt?.isTranslation == true ? "Translating…" : "Enhancing…"
        case .busy: return "Working…"
        }
    }

    @ViewBuilder
    private func guidance(ready: Bool) -> some View {
        if languages.isPreparingOffline {
            Text("Wait for offline setup to finish before dictating.")
            Button("View progress in Languages", action: openLanguages)
                .buttonStyle(.link)
        } else if files.isProcessingAudio {
            Text(files.isRetrying ? "You can dictate again when the retry finishes."
                : "To dictate, wait for the files to finish or stop the batch.")
        } else if engine.recordingState == .idle && microphone != .authorized {
            Text("Allow microphone access to start dictating. You can still transcribe a file.")
        } else if engine.recordingState == .idle && !ready {
            let language = languages.enabled.first { $0.id == pendingLanguage } ?? languages.current
            Text("Finish setting up \(language.nativeName) for offline dictation on this Mac.")
        } else if let reason = devices.microphoneUnavailableReason {
            Button(reason) { show(.audioInput) }.buttonStyle(.link)
        } else if engine.recordingState == .idle, let problem = shortcuts.problem {
            Text(problem.explanation)
            if problem == .keystrokes {
                Text("Use **Start dictation** in the menu bar, then choose **Copy**.")
            } else {
                Text("Use **Start dictation** in the menu bar.")
            }
        } else if engine.recordingState == .idle, enhancement.output(for: .idle) != nil, ai.gemmaService.needsSetup {
            Text("Choose Original to dictate now, or set up Gemma for this output.")
            Button("Open writing tools") { show(.enhancement) }.buttonStyle(.link)
        } else if !access.allowed {
            if engine.recordingState == .recording {
                Text("Choose Stop dictation in the menu bar, then choose Copy.")
            } else if engine.recordingState != .idle {
                Text("Choose Copy when your text is ready.")
            } else if shortcuts.needsPermissionReview {
                Text("Shortcuts and automatic paste need permission in macOS.")
                Text("Use **Start dictation** in the menu bar, then choose **Copy**.")
            } else {
                Text("Use **Start dictation** in the menu bar, then choose **Copy** and press ⌘V.")
            }
        } else if !shortcuts.available && engine.recordingState != .idle {
            Text(engine.recordingState == .recording
                 ? "Choose Stop dictation in the menu bar when you finish."
                 : "Keep the text field selected for automatic paste.")
        } else if engine.recordingState == .idle && !shortcuts.available && shortcuts.recording != nil {
            Text("Choose **Start dictation** in the menu bar. Keep the text field selected for automatic paste.")
        } else if engine.recordingState == .idle {
            if let key = shortcuts.recording?.instructionWithSymbol {
                HomeShortcutInstruction(key: key, mode: recordingKeys.displayedRecordingMode)
            } else {
                Text("Use the menu bar to start and stop dictation.")
                Button("Set a recording shortcut") { show(.shortcuts) }
                    .buttonStyle(.link)
            }
        } else {
            let cancel = shortcuts.label(for: .cancelRecorder) ?? "Escape twice"
            if engine.recordingState == .recording {
                Text("Change output for this dictation below.\nPress \(cancel) to cancel.")
            } else {
                Text("Press \(cancel) to cancel.")
            }
        }
    }
}

struct HomeShortcutInstruction: View {
    let key: String
    let mode: RecordingShortcutManager.Mode

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(key)
                .font(.system(size: 21, weight: .semibold))
                .foregroundStyle(Color.siloquyInk)
            Text("Click in a text field. \(mode.instructions)")
                .font(.system(size: 15))
                .foregroundStyle(Color.siloquySecondaryInk)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

/// Observe the high-frequency meter only while recording, and only here.
private struct LiveLevel: View {
    @ObservedObject var recorder: Recorder

    var body: some View {
        let level = recorder.audioMeter.averagePower
        HStack(spacing: 5) {
            ForEach(0..<31, id: \.self) { i in
                let envelope = 1 - abs(CGFloat(i - 15)) / 16
                Capsule()
                    .fill(Color.siloquyAccent)
                    .frame(width: 4, height: 5 + 168 * envelope * CGFloat(level))
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Microphone level")
        .accessibilityValue(level.formatted(.percent.precision(.fractionLength(0))))
    }
}
#endif
