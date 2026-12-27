import SwiftUI

enum PracticeInstructions {
    static func record(button: String, key: String?, mode: RecordingShortcutManager.Mode,
                       recording: Bool, automaticPaste: Bool) -> String {
        guard let key else {
            return recording ? "Click Stop when you’re done." : "Click \(button) and say a sentence. Click Stop when you’re done."
        }
        let gesture = switch (mode, recording) {
        case (.hybrid, false): "Click \(button) or tap \(key) to start and stop. You can also hold it while speaking."
        case (.hybrid, true): "Click Stop, tap \(key) again or release it if you’re holding it."
        case (.toggle, false): "Click \(button) or tap \(key) to start. Tap it again to stop."
        case (.toggle, true): "Click Stop or tap \(key) again."
        case (.pushToTalk, false): "Click \(button) or hold \(key) while you speak. Release it to stop."
        case (.pushToTalk, true): "Click Stop or release \(key) if you’re holding it."
        }
        return automaticPaste ? gesture : "\(gesture)\nThis shortcut works only in this window until automatic paste is on."
    }

    enum Stage {
        case ready, recording(refine: Bool), processing, transcribed, comparing
    }

    static func outputLabel(_ key: Shortcut?, alternate: Shortcut?) -> String? {
        guard let key else { return nil }
        return alternate == nil ? key.instructionWithSymbol : "either Option key (⌥)"
    }

    static func microphone(system: String?, dictation: String?, savedUnavailable: Bool = false) -> String {
        guard let system, !system.isEmpty else { return "No system microphone available" }
        if savedUnavailable { return "Practice uses \(system) · Saved microphone unavailable" }
        guard let dictation, dictation != system else { return system }
        return "Practice uses \(system) · Dictation uses \(dictation)"
    }

    static func writingTools(downloaded: Bool, state: DownloadState, key: String?, stage: Stage) -> String {
        guard downloaded else {
            switch state {
            case .downloading:
                return "Wait here to try refinement, or start using Siloquy while the download continues in the background."
            case .error(let reason):
                return "\(reason) You can still dictate without writing tools."
            default:
                #if SILOQUY_REDESIGN
                let space = GemmaStorage.requiredSize(for: GemmaService.e4b)
                return "Allow \(space) of free space. Try refinement here or download later in Writing tools."
                #else
                return "Download to try refinement here, or get it later in Writing tools."
                #endif
            }
        }
        switch stage {
        case .comparing:
            return "Switch between Original and Refined above to compare your wording."
        case .processing:
            return "Your original wording stays available here."
        case .recording(refine: true):
            guard let key else { return "Choose Original above to keep your own wording." }
            return "Tap \(key) to switch back to Original."
        case .recording(refine: false):
            guard let key else { return "Choose Refined above to edit your wording when you stop." }
            return "Tap \(key) to refine this recording when you stop."
        case .transcribed:
            guard let key else { return "Click Refine wording to compare versions." }
            return "Click Refine wording now, or tap \(key) while recording next time."
        case .ready:
            guard let key else { return "Choose Refined while recording or refine your words afterwards." }
            return "Tap \(key) while recording to refine your wording."
        }
    }
}

struct SetupPracticeView: View {
    @ObservedObject var studio: PracticeSession
    @ObservedObject var gemma: GemmaService
    let language: DictationLanguage
    let recordingShortcut: Shortcut?
    let model: (any TranscriptionModel)?
    let automaticPaste: Bool
    @EnvironmentObject private var engine: VoiceInkEngine
    @EnvironmentObject private var shortcuts: RecordingShortcutManager
    @ObservedObject private var audio = AudioDeviceManager.shared

    private var inputLabel: String {
        let system = audio.getSystemDefaultDeviceName()
        #if SILOQUY_REDESIGN
        let saved = audio.microphoneChoice != .followSystem
        return PracticeInstructions.microphone(system: system, dictation: saved ? audio.microphoneSummary : nil,
                                               savedUnavailable: saved && audio.microphoneUnavailableReason != nil)
        #else
        return PracticeInstructions.microphone(system: system, dictation: nil)
        #endif
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("Give it a go.").font(.system(size: 52, weight: .medium, design: .serif)).tracking(-1.7)
                    .fixedSize()
                Spacer()
                let input = inputLabel
                VStack(alignment: .trailing, spacing: 4) {
                    Text("\(language.nativeName) · \(model?.displayName ?? "Model unavailable")")
                    Label(input, systemImage: "mic")
                        .font(.system(size: 13))
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(Color.siloquySecondaryInk)
                        .lineLimit(2)
                        .help(input)
                }
                .font(.system(size: 14, weight: .medium))
            }
            Text(instruction)
                .font(.system(size: 16)).foregroundStyle(Color.siloquyInk.opacity(0.78))
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
                if studio.isRecording {
                    HStack(alignment: .center, spacing: 5) {
                        ForEach(studio.levels.indices, id: \.self) { index in
                            Capsule().fill(Color.siloquyAccent).frame(width: 6, height: 4 + studio.levels[index] * 70)
                        }
                    }
                    .accessibilityLabel("Microphone level")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if studio.raw.isEmpty {
                    Text(model == nil ? "Go back to choose a downloaded language." : studio.busy
                         ? "Writing it down…" : practiceQuestion)
                        .font(.system(size: 23, design: .serif).italic())
                        .foregroundStyle(Color.siloquyInk.opacity(0.6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        Text(studio.showEnhanced ? studio.enhanced : studio.raw)
                            .font(.system(size: 20, design: .serif)).lineSpacing(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                HStack(spacing: 16) {
                    Button(action: toggle) {
                        Label(recordButton, systemImage: studio.isRecording ? "stop.fill" : "mic.fill")
                    }
                    .controlSize(.large)
                    .disabled(studio.busy || model == nil)
                    if studio.busy { ProgressView().controlSize(.small).accessibilityLabel(instruction) }
                    if let message = studio.message {
                        Text(message).font(.callout)
                    } else if studio.isRecording {
                        Text("Listening · \(studio.seconds)s / 30s").monospacedDigit()
                    } else {
                        Text("This recording stays on your Mac and out of History.").foregroundStyle(Color.siloquyInk.opacity(0.7))
                    }
                    Spacer()
                    #if SILOQUY_REDESIGN
                    if studio.isRecording && !gemma.needsSetup {
                        if studio.refineRequested {
                            Label("Refinement on", systemImage: "wand.and.stars")
                                .font(.callout.weight(.semibold))
                        }
                        versionPicker("Output for this recording", selection: Binding(
                            get: { studio.refineRequested },
                            set: { if $0 != studio.refineRequested { studio.toggleRefinement() } }
                        ))
                    } else if !studio.enhanced.isEmpty {
                        versionPicker("Compare versions", selection: $studio.showEnhanced)
                    }
                    #else
                    if !studio.enhanced.isEmpty {
                        Picker("Version", selection: $studio.showEnhanced) {
                            Text("Raw").tag(false)
                            Text("Enhanced").tag(true)
                        }
                        .labelsHidden().pickerStyle(.segmented).frame(width: 170)
                    }
                    #endif
                }
            }
            .padding(20).frame(height: 180)
            .background(studio.refineRequested ? Color.siloquyAccent.opacity(0.08) : Color.siloquyInk.opacity(0.045),
                        in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18)
                .stroke(studio.refineRequested ? Color.siloquyAccent : Color.siloquyInk.opacity(0.13)))
            if let local = gemma.selectedModel {
                #if SILOQUY_REDESIGN
                if gemma.isDownloaded(local) && gemma.needsSetup {
                    DevGemmaStatus(gemma: gemma)
                } else {
                    writingTools(local)
                }
                #else
                writingTools(local)
                #endif
            }
        }
        .onAppear {
            studio.listen(mode: shortcuts.primaryRecordingShortcutMode,
                          secondaryMode: shortcuts.secondaryRecordingShortcutMode,
                          output: outputKey, outputAlternate: outputAlternate, gemma: gemma, toggle: toggle)
        }
        .onDisappear { studio.discard() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            // A key-up can land in a different app. Never leave the microphone open.
            if studio.isRecording { studio.clearRecording() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            studio.discard()
        }
    }

    #if SILOQUY_REDESIGN
    private var stage: PracticeInstructions.Stage {
        if studio.isRecording { return .recording(refine: studio.refineRequested) }
        if studio.busy { return .processing }
        if !studio.enhanced.isEmpty { return .comparing }
        return studio.raw.isEmpty ? .ready : .transcribed
    }

    private func versionPicker(_ label: String, selection: Binding<Bool>) -> some View {
        Picker(label, selection: selection) {
            Text("Original").tag(false)
            Text("Refined").tag(true)
        }
        .labelsHidden().pickerStyle(.segmented).controlSize(.large).frame(width: 185)
    }
    #endif

    private var practiceQuestion: String {
        switch language.baseCode {
        case "pt": "O que farias se tivesses um dia livre?"
        case "es": "¿Qué harías con un día libre?"
        case "nl": "Wat zou je doen met een vrije dag?"
        case "sv": "Vad skulle du göra om du hade en ledig dag?"
        case "ru": "Как бы ты провёл свободный день?"
        case "af": "Wat sou jy met ’n vrye dag doen?"
        case "uk": "Як би ти провів вільний день?"
        case "fr": "Que ferais-tu si tu avais une journée de libre ?"
        case "de": "Was würdest du an einem freien Tag machen?"
        case "it": "Cosa faresti se avessi un giorno libero?"
        default: "What’s the first thing you’d do with a day off?"
        }
    }

    private var outputKey: Shortcut? {
        #if SILOQUY_REDESIGN
        ShortcutStore.shortcut(for: .toggleEnhancement)
        #else
        nil
        #endif
    }

    private var outputAlternate: Shortcut? {
        #if SILOQUY_REDESIGN
        ShortcutStore.devSettings.outputAlternate
        #else
        nil
        #endif
    }

    private var recordButton: String {
        studio.isRecording ? "Stop" : studio.raw.isEmpty ? "Record" : "Try again"
    }

    private var instruction: String {
        if studio.busy {
            return studio.raw.isEmpty ? "Turning your speech into text…" : "Refining your wording on this Mac…"
        }
        #if SILOQUY_REDESIGN
        let mode = shortcuts.displayedRecordingMode
        #else
        let mode = shortcuts.primaryRecordingShortcutMode
        #endif
        return PracticeInstructions.record(button: recordButton, key: recordingShortcut?.instructionWithSymbol, mode: mode,
                                           recording: studio.isRecording, automaticPaste: automaticPaste)
    }

    private func toggle() {
        if let model { studio.toggle(model: model, engine: engine, gemma: gemma, language: language) }
    }

    private func writingTools(_ local: LocalModel) -> some View {
        let state = gemma.downloadStates[local.id] ?? .notDownloaded
        let downloaded = gemma.isDownloaded(local)
        return HStack(spacing: 12) {
            Image(systemName: "wand.and.stars").font(.title2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                #if SILOQUY_REDESIGN
                let key = PracticeInstructions.outputLabel(outputKey, alternate: outputAlternate)
                Text("Optional writing tools · \(local.displayName)").font(.system(size: 15, weight: .semibold))
                Text(PracticeInstructions.writingTools(downloaded: downloaded, state: state, key: key, stage: stage))
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(Color.siloquyInk.opacity(0.78))
                #else
                Text("Optional cleanup · \(local.displayName)").font(.system(size: 15, weight: .semibold))
                if case .error = state {
                    Text("Download failed. You can still dictate without cleanup.")
                } else {
                    Text("Polish a take locally. Compare it with your own words.")
                }
                #endif
            }
            Spacer()
            if downloaded {
                if gemma.engineState == .initializing {
                    ProgressView().controlSize(.small)
                    Text("Loading…")
                } else if studio.raw.isEmpty {
                    Label("Ready", systemImage: "checkmark.circle")
                } else if studio.enhanced.isEmpty {
                    #if SILOQUY_REDESIGN
                    let title = "Refine wording"
                    #else
                    let title = "Enhance this take"
                    #endif
                    Button(title) { studio.enhance(gemma: gemma, language: language) }
                        .disabled(studio.busy)
                }
            } else if case .downloading(let value) = state {
                #if SILOQUY_REDESIGN
                let checking = gemma.isCheckingDownload
                #else
                let checking = false
                #endif
                if checking {
                    ProgressView().controlSize(.small)
                    Text("Checking download…")
                } else {
                    ProgressView(value: value).frame(width: 95)
                        .accessibilityLabel("Downloading \(local.displayName)")
                    Text(value, format: .percent.precision(.fractionLength(0))).monospacedDigit().accessibilityHidden(true)
                }
                Button("Cancel") { gemma.cancelDownload(for: local) }
            } else {
                #if SILOQUY_REDESIGN
                if case .error = state {
                    Button("Retry download") { gemma.startDownload(for: local) }
                } else {
                    Button("Download \(local.formattedSize)") { gemma.startDownload(for: local) }
                }
                #else
                Button("Download \(local.formattedSize)") { gemma.startDownload(for: local) }
                #endif
            }
        }
        .controlSize(.large)
    }
}
