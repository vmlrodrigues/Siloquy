#if SILOQUY_REDESIGN
import AppKit
import Carbon.HIToolbox
import IOKit.hidsystem
import Testing
@testable import Siloquy

/// Feed the same event path as the app without tapping the user's keyboard.
@MainActor
struct DevShortcutRuntimeTests {
    private let rightOption = UInt16(kVK_RightOption)
    private let leftOption = UInt16(kVK_Option)
    private let key = UInt16(kVK_ANSI_P)

    @Test func freshInstallUsesTheDisplayedShortcutForRecordingAndPractice() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DevShortcutSettings(defaults: defaults)
        store.configure([], languages: [.english])
        let shortcut = try #require(store.shortcut(for: .primaryRecording))
        #if LOCAL_BUILD
        let expected = Shortcut.modifierOnly(keyCode: rightOption, modifierFlags: .option)
        let label = "Right Option"
        #else
        let expected = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightCommand), modifierFlags: .command)
        let label = "Right Command"
        #endif
        #expect(shortcut == expected)
        #expect(shortcut.instructionLabel == label)
        #expect(SetupProgress.welcomeShortcut(shortcut.instructionLabel).contains(label))
        let source = ShortcutEventSource(usesGlobalTap: false)
        let monitor = ShortcutMonitor(source: source)
        defer { monitor.stop() }
        var presses = [ShortcutAction]()
        monitor.start(shortcuts: [.primaryRecording: shortcut], interruptibleActions: [.primaryRecording],
                      onKeyDown: { action, _ in presses.append(action) }, onKeyUp: { _, _ in })
        var practice = PracticeShortcut()
        for time in [1.0, 2.0] {
            let held = expected.modifierFlags
            source.send(kind: .flagsChanged, keyCode: expected.keyCode, modifierFlags: held, eventTime: time)
            source.send(kind: .flagsChanged, keyCode: expected.keyCode, modifierFlags: [], eventTime: time + 0.1)
            let down = practice.handle(.flagsChanged, code: expected.keyCode, flags: held,
                                       time: time, binding: shortcut, mode: .hybrid, recording: time == 2)
            let up = practice.handle(.flagsChanged, code: expected.keyCode, flags: [],
                                     time: time + 0.1, binding: shortcut, mode: .hybrid, recording: true)
            #expect(down == (time == 1 ? .toggle : .consume))
            #expect(up == (time == 1 ? nil : .toggle))
            await drainEvents()
        }
        #expect(presses == [.primaryRecording, .primaryRecording])
    }

    private func drainEvents() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    @Test func quitChordPassesThroughTheRecordingShortcut() async {
        let source = ShortcutEventSource(usesGlobalTap: false)
        let monitor = ShortcutMonitor(source: source)
        defer { monitor.stop() }
        let q = UInt16(kVK_ANSI_Q)
        let command = UInt16(kVK_RightCommand)
        let quit = Shortcut.key(keyCode: q, modifierFlags: .command)
        #expect(ShortcutValidator.keyValidationError(for: quit, action: .primaryRecording) == .reservedBySystem)
        var started = false
        monitor.start(shortcuts: [.primaryRecording: .modifierOnly(keyCode: command, modifierFlags: .command)],
                      interruptibleActions: [.primaryRecording], onKeyDown: { _, _ in started = true },
                      onKeyUp: { _, _ in })
        source.send(kind: .flagsChanged, keyCode: command, modifierFlags: .command, eventTime: 1)
        #expect(!source.send(kind: .keyDown, keyCode: q, modifierFlags: .command, eventTime: 1.04))
        #expect(!source.send(kind: .keyUp, keyCode: q, modifierFlags: .command, eventTime: 1.08))
        source.send(kind: .flagsChanged, keyCode: command, modifierFlags: [], eventTime: 1.09)
        await drainEvents()
        #expect(!started)
    }

    @Test func commandChordsNeverTurnAnIncidentalStartIntoDictation() async throws {
        let source = ShortcutEventSource(usesGlobalTap: false)
        let global = ShortcutMonitor(source: source)
        let recorder = ShortcutMonitor(source: source)
        defer { global.stop(); recorder.stop() }
        let command = UInt16(kVK_RightCommand)
        let one = UInt16(kVK_ANSI_1)
        let prompt = ShortcutAction.writingPrompt(UUID())
        var calls = [String]()
        var alreadyRecording = false
        global.start(
            shortcuts: [.primaryRecording: .modifierOnly(keyCode: command, modifierFlags: .command)],
            interruptibleActions: [.primaryRecording], canStartHold: { !alreadyRecording },
            onKeyDown: { _, _ in calls.append("start") }, onKeyUp: { _, _ in calls.append("release") },
            onShortcutInterrupted: { _, _ in calls.append("cancel") }
        )
        func change(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ time: Double) {
            source.send(kind: .flagsChanged, keyCode: code, modifierFlags: flags, eventTime: time)
        }
        func digit(_ time: Double) -> Bool {
            let down = source.send(kind: .keyDown, keyCode: one, modifierFlags: .command, eventTime: time)
            let up = source.send(kind: .keyUp, keyCode: one, modifierFlags: .command, eventTime: time + 0.01)
            #expect(down == up)
            return down
        }
        change(command, .command, 0)
        #expect(!digit(0.06))
        change(command, [], 0.09)
        await drainEvents()
        #expect(calls.isEmpty)

        // The recorder installs its prompt keys after a start. Even after
        // that transition the same physical press must still pass ⌘1 on.
        for delay in [0.23, 1.2] {
            change(command, .command, 2)
            try await Task.sleep(for: .milliseconds(180))
            await drainEvents()
            #expect(calls == ["start"])
            recorder.start(shortcuts: [prompt: .key(keyCode: one, modifierFlags: .command)],
                           onKeyDown: { _, _ in calls.append("refine") }, onKeyUp: { _, _ in })
            #expect(!digit(2 + delay))
            #expect(!digit(2.1 + delay))
            change(command, [], 2.2 + delay)
            await drainEvents()
            #expect(calls == ["start", "cancel", "release"])
            calls.removeAll()
        }

        change(command, .command, 5)
        try await Task.sleep(for: .milliseconds(180))
        change(UInt16(kVK_Shift), [.command, .shift], 5.2)
        change(UInt16(kVK_Shift), .command, 5.25)
        change(command, [], 5.3)
        await drainEvents()
        #expect(calls == ["start", "cancel", "release"])
        calls.removeAll()

        // An intentional prompt shortcut in a hands-free take still works.
        alreadyRecording = true
        change(command, .command, 6)
        #expect(digit(6.1))
        change(command, [], 6.2)
        await drainEvents()
        #expect(calls == ["refine"])
    }

    @Test func holdingCommandAllowsEitherOptionWithoutRelaxingGlobalBindings() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DevShortcutSettings(defaults: defaults)
        #if LOCAL_BUILD
        store.setShortcut(.modifierOnly(keyCode: UInt16(kVK_Control), modifierFlags: .control), for: .primaryRecording)
        #endif
        let bindings = MiniRecorderShortcutManager.recorderBindings(state: .recording, prompts: [], settings: store)
        #expect(bindings[.miniRecorderAlternateOutput]?.keyCode == rightOption)
        #expect(MiniRecorderShortcutManager.recorderBindings(state: .transcribing, prompts: [], settings: store).isEmpty)
        let source = ShortcutEventSource(usesGlobalTap: false)
        let global = ShortcutMonitor(source: source)
        let recorder = ShortcutMonitor(source: source)
        defer { global.stop(); recorder.stop() }
        let command = UInt16(kVK_RightCommand)
        let flags = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | UInt(NX_DEVICERCMDKEYMASK))
        var calls = [ShortcutAction]()
        var cancelled = false
        global.start(shortcuts: [.primaryRecording: .modifierOnly(keyCode: command, modifierFlags: .command)],
                     interruptibleActions: [.primaryRecording],
                     onKeyDown: { action, _ in calls.append(action) }, onKeyUp: { _, _ in },
                     onShortcutInterrupted: { _, _ in cancelled = true })
        source.send(kind: .flagsChanged, keyCode: command, modifierFlags: flags, eventTime: 0)
        try await Task.sleep(for: .milliseconds(180))
        recorder.start(shortcuts: bindings,
                       onKeyDown: { action, _ in calls.append(action) }, onKeyUp: { _, _ in })
        source.send(kind: .flagsChanged, keyCode: leftOption, modifierFlags: [flags, .option], eventTime: 1)
        source.send(kind: .flagsChanged, keyCode: leftOption, modifierFlags: flags, eventTime: 1.1)
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: [flags, .option], eventTime: 1.3)
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: flags, eventTime: 1.4)
        source.send(kind: .flagsChanged, keyCode: command, modifierFlags: [], eventTime: 2)
        // In a tap-to-talk recording, an Option chord still belongs to the editor.
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: .option, eventTime: 3)
        #expect(!source.send(kind: .keyDown, keyCode: key, modifierFlags: .option, eventTime: 3.1))
        source.send(kind: .keyUp, keyCode: key, modifierFlags: .option, eventTime: 3.2)
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: [], eventTime: 3.3)
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: .option, eventTime: 4)
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: [], eventTime: 4.1)
        await drainEvents()
        #expect(!cancelled)
        #expect(calls == [.primaryRecording, .toggleEnhancement, .miniRecorderAlternateOutput, .miniRecorderAlternateOutput])
    }

    @Test func earlyOptionTapSurvivesStartupAndLongerChordsReachTheEditor() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = DevShortcutSettings(defaults: defaults)
        #if LOCAL_BUILD
        settings.setShortcut(.modifierOnly(keyCode: UInt16(kVK_Control), modifierFlags: .control),
                             for: .primaryRecording)
        #endif
        let prompts = [PredefinedPrompts.refinePrompt()]
        settings.configure(prompts, languages: [.english])
        let early = MiniRecorderShortcutManager.recorderBindings(state: .starting, prompts: prompts, settings: settings)
        let live = MiniRecorderShortcutManager.recorderBindings(state: .recording, prompts: prompts, settings: settings)
        #expect(early[.toggleEnhancement]?.keyCode == leftOption)
        #expect(early[.miniRecorderAlternateOutput]?.keyCode == rightOption)
        #expect(early[.writingPrompt(PredefinedPrompts.defaultPromptId)] == nil)
        #expect(live[.writingPrompt(PredefinedPrompts.defaultPromptId)] != nil)
        let source = ShortcutEventSource(usesGlobalTap: false)
        let global = ShortcutMonitor(source: source)
        let recorder = ShortcutMonitor(source: source)
        defer { global.stop(); recorder.stop() }
        let command = UInt16(kVK_RightCommand)
        var actions = [ShortcutAction]()
        var cancellations = 0
        global.start(shortcuts: [.primaryRecording: .modifierOnly(keyCode: command, modifierFlags: .command)],
                     interruptibleActions: [.primaryRecording],
                     onKeyDown: { action, _ in actions.append(action) }, onKeyUp: { _, _ in },
                     onShortcutInterrupted: { _, _ in cancellations += 1 })
        func change(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ time: Double) {
            #expect(!source.send(kind: .flagsChanged, keyCode: code, modifierFlags: flags, eventTime: time))
        }
        change(command, .command, 0)
        try await Task.sleep(for: .milliseconds(180))
        recorder.start(shortcuts: early, onKeyDown: { action, _ in actions.append(action) }, onKeyUp: { _, _ in })
        change(rightOption, [.command, .option], 0.20)
        change(rightOption, .command, 0.26)
        change(leftOption, [.command, .option], 0.31)
        #expect(recorder.addRecorderBindings(live))
        change(leftOption, .command, 0.34)
        await drainEvents()
        #expect(actions == [.primaryRecording, .miniRecorderAlternateOutput, .toggleEnhancement])
        #expect(cancellations == 0)
        change(command, [], 0.39)
        await drainEvents()

        actions.removeAll()
        change(command, .command, 1)
        try await Task.sleep(for: .milliseconds(180))
        recorder.start(shortcuts: early, onKeyDown: { action, _ in actions.append(action) }, onKeyUp: { _, _ in })
        change(rightOption, [.command, .option], 1.20)
        for kind in [ShortcutMonitor.EventKind.keyDown, .keyUp] {
            #expect(!source.send(kind: kind, keyCode: key, modifierFlags: [.command, .option], eventTime: 1.30))
        }
        change(rightOption, .command, 1.35)
        change(command, [], 1.39)
        await drainEvents()
        #expect(cancellations == 1)
        #expect(actions == [.primaryRecording])

        settings.setShortcut(.key(keyCode: key, modifierFlags: [.command, .shift]), for: .toggleEnhancement)
        let custom = MiniRecorderShortcutManager.recorderBindings(state: .starting, prompts: prompts, settings: settings)
        #expect(custom[.toggleEnhancement] == nil)
        #expect(custom[.miniRecorderAlternateOutput] == nil)
    }

    @Test func processingReleasesWritingToolKeysToTheFrontmostApp() {
        let retired = CustomPrompt(title: "List", promptText: "Make a list")
        let prompts = [PredefinedPrompts.refinePrompt(), .translation(to: .english), retired]
        for state in [RecordingState.starting, .transcribing, .enhancing, .busy] {
            #expect(MiniRecorderShortcutManager.activeActions(state: state, prompts: prompts) == [.cancelRecorder])
        }
        let live = MiniRecorderShortcutManager.activeActions(state: .recording, prompts: prompts)
        #expect(!live.contains(.writingPrompt(retired.id)))
        #expect(live.contains(.writingPrompt(PredefinedPrompts.defaultPromptId)))
        #expect(live.contains(.writingPrompt(DictationLanguage.english.translationPromptID)))
        #expect(live.contains(.toggleEnhancement))
        #expect(live.contains(.cancelRecorder))
    }

    @Test func holdingTheRecordingKeyAllowsCommandsWithoutExpandingGlobalShortcuts() async {
        let source = ShortcutEventSource(usesGlobalTap: false)
        let global = ShortcutMonitor(source: source)
        let recorder = ShortcutMonitor(source: source)
        defer { global.stop(); recorder.stop() }
        let one = UInt16(kVK_ANSI_1)
        let escape = UInt16(kVK_Escape)
        let prompt = ShortcutAction.writingPrompt(UUID())
        var actions: [ShortcutAction] = []
        var interruptions = 0
        global.start(
            shortcuts: [
                .primaryRecording: .modifierOnly(keyCode: rightOption, modifierFlags: .option),
                .pasteLastEnhancement: .key(keyCode: key, modifierFlags: .command)
            ],
            interruptibleActions: [.primaryRecording],
            onKeyDown: { action, _ in actions.append(action) },
            onKeyUp: { _, _ in },
            onShortcutInterrupted: { _, _ in interruptions += 1 }
        )
        recorder.start(
            shortcuts: [
                .miniRecorderEscape: .key(keyCode: escape, modifierFlags: []),
                prompt: .key(keyCode: one, modifierFlags: .command)
            ],
            onKeyDown: { action, _ in actions.append(action) },
            onKeyUp: { _, _ in }
        )
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: .option, eventTime: 1)
        #expect(source.send(kind: .keyDown, keyCode: one, modifierFlags: [.command, .option], eventTime: 1.6))
        source.send(kind: .keyUp, keyCode: one, modifierFlags: .option, eventTime: 1.7)
        #expect(source.send(kind: .keyDown, keyCode: escape, modifierFlags: .option, eventTime: 1.8))
        source.send(kind: .keyUp, keyCode: escape, modifierFlags: .option, eventTime: 1.9)
        #expect(!source.send(kind: .keyDown, keyCode: key, modifierFlags: [.command, .option], eventTime: 2.5))
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: [], eventTime: 3)
        await drainEvents()
        #expect(actions == [.primaryRecording, prompt, .miniRecorderEscape])
        #expect(interruptions == 0)
    }

    @Test func explicitRecorderChordWinsOverAHoldAdjustedChord() async {
        let source = ShortcutEventSource(usesGlobalTap: false)
        let global = ShortcutMonitor(source: source)
        let recorder = ShortcutMonitor(source: source)
        defer { global.stop(); recorder.stop() }
        let ordinary = ShortcutAction.writingPrompt(UUID())
        let exact = ShortcutAction.writingPrompt(UUID())
        var actions: [ShortcutAction] = []
        global.start(
            shortcuts: [.primaryRecording: .modifierOnly(keyCode: rightOption, modifierFlags: .option)],
            interruptibleActions: [.primaryRecording],
            onKeyDown: { _, _ in }, onKeyUp: { _, _ in }
        )
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: .option, eventTime: 1)
        recorder.start(
            shortcuts: [
                ordinary: .key(keyCode: key, modifierFlags: .command),
                exact: .key(keyCode: key, modifierFlags: [.option, .command])
            ],
            onKeyDown: { action, _ in actions.append(action) },
            onKeyUp: { _, _ in }
        )
        #expect(source.send(kind: .keyDown, keyCode: key, modifierFlags: [.command, .option], eventTime: 1.6))
        source.send(kind: .keyUp, keyCode: key, modifierFlags: .option, eventTime: 1.7)
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: [], eventTime: 2)
        await drainEvents()
        #expect(actions == [exact])
    }

    @Test func recordingStartsImmediatelyUnlessItsModifierIsShared() async {
        let source = ShortcutEventSource(usesGlobalTap: false)
        let recording = ShortcutMonitor(source: source)
        let languages = ShortcutMonitor(source: source)
        defer { recording.stop(); languages.stop() }
        var actions: [ShortcutAction] = []
        recording.start(
            shortcuts: [.primaryRecording: .modifierOnly(keyCode: rightOption, modifierFlags: .option)],
            interruptibleActions: [.primaryRecording],
            onKeyDown: { action, _ in actions.append(action) },
            onKeyUp: { _, _ in }
        )
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: .option, eventTime: 1)
        await drainEvents()
        #expect(actions == [.primaryRecording])
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: [], eventTime: 2)

        let portuguese = ShortcutAction.dictationLanguage("pt-PT")
        languages.start(
            shortcuts: [portuguese: .key(keyCode: key, modifierFlags: .option)],
            onKeyDown: { action, _ in actions.append(action) },
            onKeyUp: { _, _ in }
        )
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: .option, eventTime: 3)
        source.send(kind: .keyDown, keyCode: key, modifierFlags: .option, eventTime: 3.05)
        source.send(kind: .keyUp, keyCode: key, modifierFlags: .option, eventTime: 3.1)
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: [], eventTime: 3.2)
        await drainEvents()
        #expect(actions == [.primaryRecording, portuguese])

        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: .option, eventTime: 4)
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: [], eventTime: 4.05)
        await drainEvents()
        #expect(actions == [.primaryRecording, portuguese, .primaryRecording])
    }

    @Test func promptChordDoesNotAlsoToggleEnhancement() async {
        let source = ShortcutEventSource(usesGlobalTap: false)
        let recorder = ShortcutMonitor(source: source)
        defer { recorder.stop() }
        let prompt = ShortcutAction.writingPrompt(UUID())
        var actions: [ShortcutAction] = []
        recorder.start(
            shortcuts: [
                .toggleEnhancement: .modifierOnly(keyCode: leftOption, modifierFlags: .option),
                prompt: .key(keyCode: key, modifierFlags: [.option, .shift])
            ],
            onKeyDown: { action, _ in actions.append(action) },
            onKeyUp: { _, _ in }
        )
        source.send(kind: .flagsChanged, keyCode: leftOption, modifierFlags: .option, eventTime: 1)
        source.send(kind: .flagsChanged, keyCode: UInt16(kVK_Shift), modifierFlags: [.option, .shift], eventTime: 1.1)
        source.send(kind: .keyDown, keyCode: key, modifierFlags: [.option, .shift], eventTime: 1.2)
        source.send(kind: .keyUp, keyCode: key, modifierFlags: [.option, .shift], eventTime: 1.3)
        source.send(kind: .flagsChanged, keyCode: UInt16(kVK_Shift), modifierFlags: .option, eventTime: 1.4)
        source.send(kind: .flagsChanged, keyCode: leftOption, modifierFlags: [], eventTime: 1.5)
        await drainEvents()
        #expect(actions == [prompt])

        source.send(kind: .flagsChanged, keyCode: leftOption, modifierFlags: .option, eventTime: 2)
        source.send(kind: .flagsChanged, keyCode: leftOption, modifierFlags: [], eventTime: 2.1)
        await drainEvents()
        #expect(actions == [prompt, .toggleEnhancement])
    }

    @Test func unassignedTypingChordCannotStopAMenuRecording() async {
        let source = ShortcutEventSource(usesGlobalTap: false)
        let recording = ShortcutMonitor(source: source)
        defer { recording.stop() }
        var stops = 0
        recording.start(
            shortcuts: [.primaryRecording: .modifierOnly(keyCode: rightOption, modifierFlags: .option)],
            interruptibleActions: [.primaryRecording], canStartHold: { false },
            onKeyDown: { _, _ in stops += 1 }, onKeyUp: { _, _ in }
        )
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: .option, eventTime: 1)
        await drainEvents()
        #expect(stops == 0)
        #expect(!source.send(kind: .keyDown, keyCode: UInt16(kVK_ANSI_E), modifierFlags: .option, eventTime: 1.5))
        source.send(kind: .keyUp, keyCode: UInt16(kVK_ANSI_E), modifierFlags: .option, eventTime: 1.6)
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: [], eventTime: 2)
        await drainEvents()
        #expect(stops == 0)
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: .option, eventTime: 3)
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: [], eventTime: 3.1)
        await drainEvents()
        #expect(stops == 1)
    }

    @Test func slowPromptChordDoesNotStopHandsFreeRecording() async throws {
        let source = ShortcutEventSource(usesGlobalTap: false)
        let recording = ShortcutMonitor(source: source)
        let recorder = ShortcutMonitor(source: source)
        defer { recording.stop(); recorder.stop() }
        let prompt = ShortcutAction.writingPrompt(UUID())
        var actions: [ShortcutAction] = []
        recording.start(
            shortcuts: [.primaryRecording: .modifierOnly(keyCode: rightOption, modifierFlags: .option)],
            interruptibleActions: [.primaryRecording],
            canStartHold: { false },
            onKeyDown: { action, _ in actions.append(action) },
            onKeyUp: { _, _ in }
        )
        recorder.start(
            shortcuts: [prompt: .key(keyCode: key, modifierFlags: .option)],
            onKeyDown: { action, _ in actions.append(action) },
            onKeyUp: { _, _ in }
        )
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: .option, eventTime: 1)
        try await Task.sleep(for: .milliseconds(175))
        #expect(actions.isEmpty)
        source.send(kind: .keyDown, keyCode: key, modifierFlags: .option, eventTime: 1.2)
        #expect(!source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: [], eventTime: 1.3))
        #expect(source.send(kind: .keyUp, keyCode: key, modifierFlags: [], eventTime: 1.4))
        await drainEvents()
        #expect(actions == [prompt])

        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: .option, eventTime: 2)
        source.send(kind: .flagsChanged, keyCode: rightOption, modifierFlags: [], eventTime: 2.1)
        await drainEvents()
        #expect(actions == [prompt, .primaryRecording])
    }

    @Test func rebindingDropsQueuedEventsAndDevKeepsRightCommandFree() async {
        let source = ShortcutEventSource(usesGlobalTap: false)
        let monitor = ShortcutMonitor(source: source)
        defer { monitor.stop() }
        let rightCommand = UInt16(kVK_RightCommand)
        let rightFlags = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | UInt(NX_DEVICERCMDKEYMASK))
        var actions: [ShortcutAction] = []
        monitor.start(
            shortcuts: [.pasteLastTranscription: .key(keyCode: key, modifierFlags: .command)],
            onKeyDown: { action, _ in actions.append(action) },
            onKeyUp: { _, _ in }
        )
        #if LOCAL_BUILD
        #expect(!source.send(kind: .keyDown, keyCode: key, modifierFlags: rightFlags, eventTime: 1))
        #endif
        #expect(!source.send(kind: .keyDown, keyCode: key, modifierFlags: .command, eventTime: 1.5, isRepeat: true))
        #expect(source.send(kind: .keyDown, keyCode: key, modifierFlags: .command, eventTime: 2))
        #expect(!source.send(kind: .flagsChanged, keyCode: rightCommand, modifierFlags: rightFlags, eventTime: 2.1))
        monitor.stop()
        #expect(!source.send(kind: .keyUp, keyCode: key, modifierFlags: .command, eventTime: 2.2))
        monitor.start(
            shortcuts: [.secondaryRecording: .modifierOnly(keyCode: rightCommand, modifierFlags: .command)],
            interruptibleActions: [.secondaryRecording],
            onKeyDown: { action, _ in actions.append(action) },
            onKeyUp: { _, _ in }
        )
        source.send(kind: .flagsChanged, keyCode: rightCommand, modifierFlags: rightFlags, eventTime: 3)
        source.send(kind: .flagsChanged, keyCode: rightCommand, modifierFlags: [], eventTime: 3.1)
        await drainEvents()
        #expect(actions == [.secondaryRecording])
    }
}
#endif
