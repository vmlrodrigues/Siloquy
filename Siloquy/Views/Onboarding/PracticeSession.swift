import AppKit
import AVFoundation
import Carbon.HIToolbox

/// Practice only observes events delivered to the frontmost setup window.
/// It works before Accessibility is granted and never installs a global tap.
struct PracticeShortcut {
    enum Action: Equatable { case toggle, toggleRefinement, remindOutputKey, cancel, interrupted, warn, consume }
    private var held: (binding: Shortcut, start: TimeInterval)?
    private var pending: (modifier: Shortcut, action: Action)?
    private var firstEscape: TimeInterval?

    mutating func handle(_ type: NSEvent.EventType, code: UInt16, flags: NSEvent.ModifierFlags,
                         time: TimeInterval, binding: Shortcut?, secondary: Shortcut? = nil,
                         cancel: Shortcut? = nil, output: Shortcut? = nil, outputAlternate: Shortcut? = nil,
                         mode: RecordingShortcutManager.Mode,
                         secondaryMode: RecordingShortcutManager.Mode? = nil, recording: Bool,
                         refinementAvailable: Bool = false) -> Action? {
        func pressed(_ shortcut: Shortcut) -> Bool {
            shortcut.isModifierOnly
                ? type == .flagsChanged && shortcut.matchesModifierEvent(keyCode: code, modifierFlags: flags)
                : type == .keyDown && shortcut.matchesKeyEvent(keyCode: code, modifierFlags: flags)
        }
        // A held recording key contributes its own flags. Preserve the side
        // of the control key, even if both physical Option keys are down.
        let heldKey = held?.binding
        let remaining = flags.subtracting(heldKey?.modifierFlags ?? [])
        func pressedControlModifier(_ key: Shortcut) -> Bool {
            type == .flagsChanged && code != heldKey?.keyCode &&
                (pressed(key) || key.matchesModifierEvent(keyCode: code, modifierFlags: remaining))
        }
        // Wait for release so a chord starting with a modifier doesn't
        // discard, stop or change the output of a take.
        if let pending, type == .flagsChanged || type == .keyDown {
            self.pending = nil
            if type == .flagsChanged, pending.modifier.shouldReleaseModifierEvent(keyCode: code, modifierFlags: flags) {
                if pending.action == .toggleRefinement || pending.action == .remindOutputKey {
                    // Preserve the recording key and its original press time.
                    return recording && refinementAvailable ? pending.action : nil
                }
                self = Self()
                return recording ? pending.action : nil
            }
        }
        if recording, let cancel, cancel.isModifierOnly ? pressedControlModifier(cancel) : pressed(cancel) {
            if cancel.isModifierOnly {
                pending = (cancel, .cancel)
                return .consume
            }
            self = Self()
            return .cancel
        }
        #if SILOQUY_REDESIGN
        let escape = code == kVK_Escape && Shortcut.normalizedModifierFlags(flags, forKeyCode: code).isEmpty
        #else
        let escape = code == kVK_Escape
        #endif
        if recording, cancel == nil, type == .keyDown, escape {
            if let firstEscape, time - firstEscape <= 1.5 {
                self = Self()
                return .cancel
            }
            firstEscape = time
            return .warn
        }
        if let held {
            // When both Option keys are down the shared Option flag can
            // still be set on release. Check the held key's side first.
            let released = held.binding.isModifierOnly
                ? type == .flagsChanged && held.binding.shouldReleaseModifierEvent(keyCode: code, modifierFlags: flags)
                : type == .keyUp && code == held.binding.keyCode
            if released {
                self.held = nil
                let mode = held.binding == secondary ? secondaryMode ?? mode : mode
                if recording && (mode == .pushToTalk || (mode == .hybrid && time - held.start >= 0.5)) {
                    return .toggle
                }
                return nil
            }
        }
        let keys = [binding, secondary].compactMap { $0 }
        if let key = keys.first(where: pressed) {
            if let held {
                guard held.binding.isModifierOnly, !key.isModifierOnly else { return nil }
                // A chord starting with the other recording key is one gesture.
                self.held = (key, time)
                return .consume
            }
            firstEscape = nil
            if recording {
                #if SILOQUY_REDESIGN
                // Let an ordinary shortcut like Option–E pass through without
                // stopping a hands-free take, just as in the live recorder.
                let waitsForRelease = key.isModifierOnly
                #else
                let chords = [binding, secondary, cancel].compactMap { $0 }.filter { !$0.isModifierOnly }
                let waitsForRelease = key.isModifierOnly && chords.contains { $0.modifierFlags.contains(key.modifierFlags) }
                #endif
                if waitsForRelease {
                    pending = (key, .toggle)
                    return .consume
                }
                return .toggle
            }
            held = (key, time)
            return .toggle
        }
        if recording, refinementAvailable, let output {
            if output.isModifierOnly, pressedControlModifier(output) {
                pending = (output, .toggleRefinement)
                return .consume
            }
            if let outputAlternate, pressedControlModifier(outputAlternate) {
                pending = (outputAlternate, .toggleRefinement)
                return .consume
            }
            if !output.isModifierOnly {
                // Keep ordinary Command shortcuts available during a hold.
                let commandHeld = heldKey?.isModifierOnly == true && heldKey?.modifierFlags == .command
                if type == .keyDown, !(commandHeld && output.modifierFlags.contains(.command)),
                   pressed(output) || output.matchesKeyEvent(keyCode: code, modifierFlags: remaining) {
                    return .toggleRefinement
                }
                if let heldKey, heldKey.isModifierOnly, type == .flagsChanged, code != heldKey.keyCode,
                   output.modifierFlags.isSuperset(of: Shortcut.normalizedModifierFlags(remaining, forKeyCode: code)) {
                    return nil // Pressing or releasing the modifiers of an output chord.
                }
            }
        }
        if recording, let output, type == .flagsChanged, output.isSingleModifierOnly,
           output.modifierFlags == .option, code != heldKey?.keyCode, code != output.keyCode,
           code == kVK_RightOption || code == kVK_Option {
            // A custom, side-specific binding still owns only its chosen side.
            // Keep a held recording intact while Gemma is downloading.
            let pressedOption = Shortcut.modifierOnly(keyCode: code, modifierFlags: .option)
            if refinementAvailable, pressedControlModifier(pressedOption) {
                pending = (pressedOption, .remindOutputKey)
                return .consume
            }
            return nil
        }
        guard let held else { return nil }
        // Even before the model is ready, don't discard a take if the
        // user tries the output modifier while holding the recording key.
        if type == .flagsChanged, held.binding.isModifierOnly,
           let output, output.isModifierOnly, output.keyCode == code, code != held.binding.keyCode {
            return nil
        }
        if held.binding.isModifierOnly && (type == .keyDown || type == .flagsChanged) {
            // Pass the chord through to the application.
            self = Self()
            if recording { return .interrupted }
        }
        return nil
    }
}

@MainActor
final class PracticeSession: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var refineRequested = false
    @Published private(set) var busy = false
    @Published private(set) var raw = ""
    @Published private(set) var enhanced = ""
    @Published private(set) var message: String?
    @Published private(set) var levels = [CGFloat](repeating: 0, count: 42)
    @Published private(set) var seconds = 0
    @Published var showEnhanced = false

    private var recorder: AVAudioRecorder?
    private var meter: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var monitor: Any?
    private var shortcut = PracticeShortcut()
    private var warning: Task<Void, Never>?

    func listen(mode: RecordingShortcutManager.Mode, secondaryMode: RecordingShortcutManager.Mode? = nil,
                output: Shortcut?, outputAlternate: Shortcut?, gemma: GemmaService, toggle: @escaping () -> Void) {
        stopListening()
        #if SILOQUY_REDESIGN
        let secondary = ShortcutStore.shortcut(for: .secondaryRecording)
        let cancel = ShortcutStore.shortcut(for: .cancelRecorder)
        #else
        let secondary: Shortcut? = nil
        let cancel: Shortcut? = nil
        #endif
        let primary = ShortcutStore.shortcut(for: .primaryRecording)
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .keyUp]) { [weak self] event in
            guard let self, NSApp.isActive, NSApp.keyWindow?.identifier?.rawValue == "com.victorrodrigues.siloquy.onboardingWindow",
                  !self.busy, event.type == .flagsChanged || !event.isARepeat else { return event }
            // A download can finish while this window (or a take) is open.
            #if SILOQUY_REDESIGN
            let canRefine = self.isRecording && !gemma.needsSetup
            #else
            let canRefine = false
            #endif
            let action = self.shortcut.handle(event.type, code: event.keyCode, flags: event.modifierFlags,
                                              time: event.timestamp, binding: primary, secondary: secondary, cancel: cancel,
                                              output: output, outputAlternate: outputAlternate,
                                              mode: mode, secondaryMode: secondaryMode,
                                              recording: self.isRecording, refinementAvailable: canRefine)
            switch action {
            case .toggle: toggle()
            case .toggleRefinement: self.toggleRefinement()
            case .remindOutputKey:
                if let output { self.showWarning("Use \(output.instructionWithSymbol) to switch versions.") }
            case .consume: break
            case .cancel, .interrupted:
                self.clearRecording()
                if action == .interrupted { return event }
                #if SILOQUY_REDESIGN
                SoundManager.shared.playFinish(.noWords)
                #endif
            case .warn: self.showWarning("Press Escape again to discard")
            case nil: return event
            }
            return nil
        }
    }

    private func showWarning(_ text: String) {
        message = text
        warning?.cancel()
        warning = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { self?.message = nil }
        }
    }

    private func stopListening() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        shortcut = PracticeShortcut()
    }

    func toggleRefinement() {
        guard isRecording else { return }
        warning?.cancel()
        message = nil
        refineRequested.toggle()
    }

    func toggle(model: any TranscriptionModel, engine: VoiceInkEngine, gemma: GemmaService, language: DictationLanguage) {
        guard !busy, SetupProgress.permitsPractice(model.provider), engine.recordingState == .idle else { return }
        if let recorder {
            let url = recorder.url
            let refine = refineRequested
            stop()
            // Bypass the regular pipeline entirely. No history, clipboard,
            // statistics, external provider or paste.
            busy = true
            operation = Task { [weak self] in
                let text: String
                do {
                    // Remove the audio before waiting for the optional model.
                    defer { PracticeSession.discardAudio(url) }
                    try Task.checkCancellation()
                    text = try await engine.serviceRegistry.transcribe(audioURL: url, model: model)
                } catch {
                    guard !Task.isCancelled else { return }
                    self?.message = "Couldn’t transcribe this take. Check the language download and try again."
                    self?.busy = false
                    return
                }
                guard !Task.isCancelled, let self else { return }
                await self.receiveTranscript(text, refine: refine, gemma: gemma, language: language)
                guard !Task.isCancelled else { return }
                #if SILOQUY_REDESIGN
                SoundManager.shared.playFinish(self.raw.isEmpty ? .noWords : .wordsReady)
                #endif
                self.busy = false
            }
            return
        }

        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            message = "Go back and allow microphone access to try dictation."
            return
        }
        raw = ""
        enhanced = ""
        showEnhanced = false
        message = nil
        levels = Array(repeating: 0, count: levels.count)
        seconds = 0
        #if SILOQUY_REDESIGN
        let url: URL
        do {
            url = try TranscriptionAutoCleanupService.shared.recordingURL(for: .history(minutes: 0))
        } catch {
            message = "Couldn’t prepare a temporary recording. Check storage and try again."
            shortcut = PracticeShortcut()
            return
        }
        #else
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("practice-\(UUID().uuidString).wav")
        #endif
        do {
            let recorder = try AVAudioRecorder(url: url, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000.0,
                AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
            ])
            recorder.isMeteringEnabled = true
            guard recorder.record(forDuration: 30) else { throw CocoaError(.fileWriteUnknown) }
            self.recorder = recorder
            isRecording = true
            meter = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(55))
                    guard !Task.isCancelled, let self, let input = self.recorder else { break }
                    if !input.isRecording {
                        self.toggle(model: model, engine: engine, gemma: gemma, language: language)
                        break
                    }
                    input.updateMeters()
                    self.seconds = Int(input.currentTime)
                    self.levels = self.levels.dropFirst() + [CGFloat(max(0, min(1, (input.averagePower(forChannel: 0) + 54) / 54)))]
                }
            }
        } catch {
            Self.discardAudio(url)
            message = "Couldn’t start recording. Check your Mac’s sound input."
            shortcut = PracticeShortcut()
        }
    }

    func receiveTranscript(_ text: String, refine: Bool, gemma: GemmaService, language: DictationLanguage) async {
        raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty {
            message = "No speech detected. Try another take."
        } else if refine {
            await refineWording(gemma: gemma, language: language)
        }
    }

    func enhance(gemma: GemmaService, language: DictationLanguage) {
        guard !busy, !isRecording, !raw.isEmpty else { return }
        busy = true
        message = nil
        operation = Task { [weak self] in
            guard !Task.isCancelled else { return }
            await self?.refineWording(gemma: gemma, language: language)
            if !Task.isCancelled { self?.busy = false }
        }
    }

    private func refineWording(gemma: GemmaService, language: DictationLanguage) async {
        let prompt = language.cleanUpPrompt ?? PredefinedPrompts.localModelPromptText(forModelID: gemma.selectedModelID)
        let source = "\n<TRANSCRIPT>\n\(raw)\n</TRANSCRIPT>"
        do {
            let text = try await gemma.enhance(source, withSystemPrompt: prompt)
            guard !Task.isCancelled else { return }
            let filtered = AIEnhancementOutputFilter.filter(text)
            #if SILOQUY_REDESIGN
            try WritingLimit.checkCompleteness(of: filtered, against: raw)
            #endif
            enhanced = filtered
            showEnhanced = !enhanced.isEmpty
            if enhanced.isEmpty { message = "No edit returned. Your original is still here." }
        } catch {
            guard !Task.isCancelled else { return }
            #if SILOQUY_REDESIGN
            let reason: String
            if case GemmaError.contextLimit = error {
                reason = WritingLimit.contextLimit.advice
            } else {
                reason = (error as? WritingLimit)?.advice ?? "Couldn’t refine the wording."
            }
            message = "\(reason) Your original is still here."
            #else
            message = "Cleanup failed. Your original is still here."
            #endif
        }
    }

    private func stop() {
        warning?.cancel()
        message = nil
        meter?.cancel()
        recorder?.stop()
        recorder = nil
        isRecording = false
        refineRequested = false
        shortcut = PracticeShortcut()
    }

    func clearRecording() {
        let url = recorder?.url
        stop()
        if let url { Self.discardAudio(url) }
    }

    private static func discardAudio(_ url: URL) {
        #if SILOQUY_REDESIGN
        TranscriptionAutoCleanupService.shared.discardRecording(at: url)
        #else
        try? FileManager.default.removeItem(at: url)
        #endif
    }

    func discard() {
        stopListening()
        operation?.cancel()
        operation = nil
        busy = false
        clearRecording()
        raw = ""
        enhanced = ""
        showEnhanced = false
    }
}
