import AppKit
import Carbon.HIToolbox
import Testing
@testable import Siloquy

struct SetupTests {
    #if SILOQUY_REDESIGN
    @MainActor
    @Test func unitTestsRunWithoutAnInteractiveDevWindowOrDockTile() {
        #expect(NSApplication.shared.activationPolicy() == .prohibited)
        #expect(!NSApplication.shared.windows.contains { $0.isVisible && $0.level == .normal })
    }

    @Test func shortcutInstructionsSpellOutSidesAndKeepChordsCompact() {
        #if LOCAL_BUILD
        #expect(DevelopmentShortcuts.bindings[.primaryRecording]?.instructionLabel == "Right Option")
        #else
        #expect(DevelopmentShortcuts.bindings[.primaryRecording]?.instructionLabel == "Right Command")
        #endif
        #expect(DevelopmentShortcuts.bindings[.toggleEnhancement]?.instructionLabel == "Left Option")
        let chord = Shortcut.key(keyCode: UInt16(kVK_F6), modifierFlags: [.control, .command])
        #expect(chord.instructionLabel == "⌃⌘F6")
    }

    @Test func practiceUsesTheGestureOfTheKeyThatStartedRecording() {
        var shortcut = PracticeShortcut()
        let other = Shortcut.key(keyCode: UInt16(kVK_ANSI_T), modifierFlags: .control)
        func event(_ type: NSEvent.EventType, time: TimeInterval) -> PracticeShortcut.Action? {
            shortcut.handle(type, code: UInt16(kVK_ANSI_T), flags: .control, time: time,
                            binding: binding, secondary: other, mode: .toggle, secondaryMode: .pushToTalk,
                            recording: type == .keyUp)
        }
        #expect(event(.keyDown, time: 1) == .toggle)
        #expect(event(.keyUp, time: 1.1) == .toggle)
    }

    @Test func practiceAcceptsAlternateShortcutAndCustomCancel() {
        var shortcut = PracticeShortcut()
        let secondary = Shortcut.key(keyCode: UInt16(kVK_ANSI_T), modifierFlags: .control)
        let cancel = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightShift), modifierFlags: .shift)
        func event(_ type: NSEvent.EventType, _ code: Int, _ flags: NSEvent.ModifierFlags,
                   _ time: TimeInterval, recording: Bool = true) -> PracticeShortcut.Action? {
            shortcut.handle(type, code: UInt16(code), flags: flags, time: time, binding: nil,
                            secondary: secondary, cancel: cancel, mode: .hybrid, recording: recording)
        }
        #expect(event(.flagsChanged, kVK_RightOption, .option, 0, recording: false) == nil)
        #expect(event(.keyDown, kVK_ANSI_T, .control, 1, recording: false) == .toggle)
        #expect(event(.keyUp, kVK_ANSI_T, [], 2) == .toggle)
        #expect(event(.keyDown, kVK_ANSI_T, .control, 3, recording: false) == .toggle)
        #expect(event(.keyUp, kVK_ANSI_T, [], 3.1) == nil)
        #expect(event(.keyDown, kVK_Escape, [], 4) == nil)
        #expect(event(.flagsChanged, kVK_RightShift, .shift, 5) == .consume)
        #expect(event(.keyDown, kVK_ANSI_A, .shift, 5.1) == nil)
        #expect(event(.flagsChanged, kVK_RightShift, [], 5.2) == nil)
        #expect(event(.flagsChanged, kVK_RightShift, .shift, 6) == .consume)
        #expect(event(.flagsChanged, kVK_RightShift, [], 6.1) == .cancel)
    }

    @Test func practiceDoesNotStopBeforeAChordUsingTheRecordingModifier() {
        var shortcut = PracticeShortcut()
        let cancel = Shortcut.key(keyCode: UInt16(kVK_ANSI_X), modifierFlags: .option)
        func event(_ type: NSEvent.EventType, _ code: Int, _ flags: NSEvent.ModifierFlags,
                   _ time: TimeInterval) -> PracticeShortcut.Action? {
            shortcut.handle(type, code: UInt16(code), flags: flags, time: time, binding: binding,
                            cancel: cancel, mode: .hybrid, recording: true)
        }
        #expect(event(.flagsChanged, kVK_RightOption, .option, 0) == .consume)
        #expect(event(.keyDown, kVK_ANSI_X, .option, 0.1) == .cancel)
        #expect(event(.flagsChanged, kVK_RightOption, .option, 1) == .consume)
        #expect(event(.flagsChanged, kVK_RightOption, [], 1.1) == .toggle)
    }
    #endif

    @Test func onlyOnDeviceProvidersMayReceivePracticeAudio() {
        for provider in ModelProvider.allCases {
            #expect(SetupProgress.permitsPractice(provider) == [.fluidAudio, .whisper, .nativeApple].contains(provider))
        }
    }

    @Test func freshDevPrefersParakeetAndNeverReplacesSavedChoices() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        SetupProgress.registerDevDefaults(in: defaults)
        #expect(defaults.string(forKey: "selectedAIProvider") == AIProvider.gemmaLocal.rawValue)
        #expect(defaults.bool(forKey: "resetEnhancementPerDictation"))
        #expect(defaults.dictionary(forKey: "dictationLanguageModels")?["en-US"] as? String == "parakeet-tdt-0.6b-v2")
        defaults.set(["en-US": "ggml-large-v3"], forKey: "dictationLanguageModels")
        defaults.set(AIProvider.ollama.rawValue, forKey: "selectedAIProvider")
        defaults.set(false, forKey: "resetEnhancementPerDictation")
        SetupProgress.registerDevDefaults(in: defaults)
        #expect(defaults.dictionary(forKey: "dictationLanguageModels")?["en-US"] as? String == "ggml-large-v3")
        #expect(defaults.string(forKey: "selectedAIProvider") == AIProvider.ollama.rawValue)
        #expect(!defaults.bool(forKey: "resetEnhancementPerDictation"))
    }

    @Test func setupResumesWithoutDependingOnOldStepIndices() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(SetupProgress.initialStep(defaults: defaults) == .welcome)
        defaults.set(true, forKey: "onboardingStarted")
        defaults.set(3, forKey: "onboardingPermissionIndex")
        #expect(SetupProgress.initialStep(defaults: defaults) == .access)
        defaults.set(true, forKey: "hasCompletedOnboarding")
        #expect(SetupProgress.initialStep(defaults: defaults) == .welcome)
        defaults.set(SetupProgress.practice.rawValue, forKey: "setupStep")
        #expect(SetupProgress.initialStep(defaults: defaults) == .practice)
        defaults.set("not-a-step", forKey: "setupStep")
        #expect(SetupProgress.initialStep(defaults: defaults) == .welcome)
    }

    private let binding = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightOption), modifierFlags: .option)

    @Test func rightCommandAndLeftOptionAreIgnoredInPractice() {
        var shortcut = PracticeShortcut()
        for (key, flags) in [(kVK_RightCommand, NSEvent.ModifierFlags.command), (kVK_Option, .option)] {
            let event = shortcut.handle(.flagsChanged, code: UInt16(key), flags: flags, time: 0,
                                        binding: binding, mode: .hybrid, recording: false)
            #expect(event == nil)
        }
    }

    @Test func tappingOutputDuringPracticePreservesTheHeldTake() {
        let command = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightCommand), modifierFlags: .command)
        let output = Shortcut.modifierOnly(keyCode: UInt16(kVK_Option), modifierFlags: .option)
        var shortcut = PracticeShortcut()
        func change(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ time: Double) -> PracticeShortcut.Action? {
            shortcut.handle(.flagsChanged, code: code, flags: flags, time: time, binding: command,
                            output: output, mode: .hybrid, recording: time > 0)
        }
        #expect(change(command.keyCode, .command, 0) == .toggle)
        #expect(change(output.keyCode, [.command, .option], 1) == nil)
        #expect(change(output.keyCode, .command, 1.1) == nil)
        #expect(change(command.keyCode, [], 2) == .toggle)
    }

    @Test func tapTogglesAndHoldStopsOnRelease() {
        var shortcut = PracticeShortcut()
        func press(_ time: TimeInterval, recording: Bool = false) -> PracticeShortcut.Action? {
            shortcut.handle(.flagsChanged, code: UInt16(kVK_RightOption), flags: .option,
                            time: time, binding: binding, mode: .hybrid, recording: recording)
        }
        func release(_ time: TimeInterval) -> PracticeShortcut.Action? {
            shortcut.handle(.flagsChanged, code: UInt16(kVK_RightOption), flags: [],
                            time: time, binding: binding, mode: .hybrid, recording: true)
        }
        #expect(press(0) == .toggle)
        #expect(release(0.2) == nil)
        #if SILOQUY_REDESIGN
        #expect(press(1, recording: true) == .consume)
        let accent = shortcut.handle(.keyDown, code: UInt16(kVK_ANSI_E), flags: .option,
                                     time: 1.1, binding: binding, mode: .hybrid, recording: true)
        #expect(accent == nil)
        #expect(release(1.2) == nil)
        #expect(press(2, recording: true) == .consume)
        #expect(release(2.1) == .toggle)
        #else
        #expect(press(2, recording: true) == .toggle)
        #expect(release(2.1) == nil)
        #endif
        #expect(press(4) == .toggle)
        #expect(release(5.2) == .toggle)
    }

    @Test func chordsCancelAndEscapeRequiresTwoPresses() {
        var shortcut = PracticeShortcut()
        _ = shortcut.handle(.flagsChanged, code: UInt16(kVK_RightOption), flags: .option,
                            time: 0, binding: binding, mode: .hybrid, recording: false)
        let chord = shortcut.handle(.keyDown, code: UInt16(kVK_Space), flags: .option,
                                    time: 0.1, binding: binding, mode: .hybrid, recording: true)
        #expect(chord == .interrupted)
        func escape(_ time: TimeInterval) -> PracticeShortcut.Action? {
            shortcut.handle(.keyDown, code: UInt16(kVK_Escape), flags: [],
                            time: time, binding: binding, mode: .hybrid, recording: true)
        }
        #expect(escape(1) == .warn)
        #expect(escape(3) == .warn)
        #expect(escape(3.4) == .cancel)
    }
}
