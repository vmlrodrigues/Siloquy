#if SILOQUY_REDESIGN
import AppKit
import Carbon.HIToolbox
import IOKit.hidsystem
import Testing
@testable import Siloquy

struct SetupPracticeTests {
    private let command = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightCommand), modifierFlags: .command)
    private let option = Shortcut.modifierOnly(keyCode: UInt16(kVK_Option), modifierFlags: .option)

    private let rightOption = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightOption), modifierFlags: .option)

    @Test func practiceDistinguishesSystemInputFromSavedDictationMicrophone() {
        #expect(PracticeInstructions.microphone(system: "MacBook", dictation: "MacBook") == "MacBook")
        #expect(PracticeInstructions.microphone(system: "MacBook", dictation: "AirPods")
                == "Practice uses MacBook · Dictation uses AirPods")
        #expect(PracticeInstructions.microphone(system: "MacBook", dictation: nil, savedUnavailable: true)
                == "Practice uses MacBook · Saved microphone unavailable")
        #expect(PracticeInstructions.microphone(system: nil, dictation: "AirPods") == "No system microphone available")
    }

    @Test func practiceExplainsTheButtonGestureAndLocalScope() {
        let tap = PracticeInstructions.record(button: "Record", key: command.instructionWithSymbol, mode: .hybrid,
                                              recording: false, automaticPaste: true)
        #expect(tap.contains("Click Record") && tap.contains("tap Right Command\u{a0}⌘") && tap.contains("hold"))
        let hold = PracticeInstructions.record(button: "Record", key: rightOption.instructionWithSymbol, mode: .pushToTalk,
                                               recording: false, automaticPaste: false)
        #expect(hold.contains("hold Right Option\u{a0}⌥") && hold.contains("only in this window"))
        let stop = PracticeInstructions.record(button: "Stop", key: "⌃F6", mode: .toggle,
                                               recording: true, automaticPaste: false)
        #expect(stop.contains("Click Stop") && stop.contains("tap ⌃F6"))
        let unbound = PracticeInstructions.record(button: "Try again", key: nil, mode: .hybrid,
                                                  recording: false, automaticPaste: false)
        #expect(unbound.contains("Click Try again") && !unbound.contains("shortcut"))
    }

    @Test func practiceExplainsFreeSpaceAndHowToContinueWhenTheDownloadFails() throws {
        let offer = PracticeInstructions.writingTools(downloaded: false, state: .notDownloaded, key: nil, stage: .ready)
        #expect(offer.contains("5.8 GB of free space"))
        #expect(offer.contains("later in Writing tools"))
        do {
            try GemmaStorage.checkSpace(for: GemmaService.e4b, available: 4_000_000_000)
            Issue.record("The download needs extra room to prepare Gemma")
        } catch let error as GemmaError {
            let failure = PracticeInstructions.writingTools(downloaded: false, state: .error(error.localizedDescription),
                                                             key: nil, stage: .ready)
            #expect(failure.contains("5.8 GB free"))
            #expect(failure.contains("try again"))
            #expect(failure.contains("still dictate without writing tools"))
        }
    }

    @Test func writingToolsTeachTheConfiguredShortcutOnlyWhenReady() {
        func hint(_ state: DownloadState, key: String? = "⌃F6", stage: PracticeInstructions.Stage = .ready) -> String {
            PracticeInstructions.writingTools(downloaded: state == .downloaded, state: state,
                                               key: key, stage: stage)
        }
        #expect(!hint(.notDownloaded).contains("⌃F6"))
        let progress = hint(.downloading(0.45))
        #expect(progress.contains("Wait here to try refinement") && progress.contains("background"))
        #expect(!progress.contains("⌃F6"))
        #expect(hint(.downloaded).contains("⌃F6 while recording"))
        let active = hint(.downloaded, key: option.instructionWithSymbol, stage: .recording(refine: true))
        #expect(active == "Tap Left Option\u{a0}⌥ to switch back to Original.")
        let inactive = hint(.downloaded, key: option.instructionWithSymbol, stage: .recording(refine: false))
        #expect(inactive.contains("Left Option\u{a0}⌥") && inactive.contains("when you stop"))
        #expect(hint(.downloaded, key: nil, stage: .recording(refine: false)).contains("Choose Refined"))
        #expect(hint(.downloaded, key: nil, stage: .recording(refine: true)).contains("Choose Original"))
        #expect(hint(.downloaded, key: nil, stage: .transcribed).contains("Click Refine wording"))
        #expect(hint(.downloaded, stage: .comparing).contains("Original and Refined"))
        #expect(!hint(.downloaded, stage: .processing).contains("⌃F6"))
    }

    @Test func outputDuringAHoldPreservesTheStopGestureInBetaAndDev() {
        for key in [command, rightOption] {
            var practice = PracticeShortcut()
            func change(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ time: Double) -> PracticeShortcut.Action? {
                practice.handle(.flagsChanged, code: code, flags: flags, time: time, binding: key,
                                output: option, mode: .hybrid, recording: time > 0, refinementAvailable: true)
            }
            #expect(change(key.keyCode, key.modifierFlags, 0) == .toggle)
            #expect(change(option.keyCode, key.modifierFlags.union(.option), 1) == .consume)
            #expect(change(option.keyCode, key.modifierFlags, 1.1) == .toggleRefinement)
            #expect(change(key.keyCode, [], 1.2) == .toggle)
        }
    }

    @Test func practiceExplainsBothOptionsOnlyWhenBothCanSwitchOutput() {
        let either = PracticeInstructions.outputLabel(option, alternate: rightOption)
        #expect(either == "either Option key (⌥)")
        let active = PracticeInstructions.writingTools(downloaded: true, state: .downloaded,
                                                        key: either, stage: .recording(refine: true))
        #expect(active == "Tap either Option key (⌥) to switch back to Original.")
        #expect(PracticeInstructions.outputLabel(option, alternate: nil) == option.instructionWithSymbol)
        #expect(PracticeInstructions.outputLabel(rightOption, alternate: nil) == rightOption.instructionWithSymbol)
        #expect(PracticeInstructions.outputLabel(nil, alternate: nil) == nil)
    }

    @Test func bothOptionsSwitchOutputDuringATappedOrHeldCommandRecording() {
        let commandFlags = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | UInt(NX_DEVICERCMDKEYMASK))
        for holding in [true, false] {
            var practice = PracticeShortcut()
            func change(_ key: Shortcut, _ flags: NSEvent.ModifierFlags, _ time: Double) -> PracticeShortcut.Action? {
                practice.handle(.flagsChanged, code: key.keyCode, flags: flags, time: time, binding: command,
                                output: option, outputAlternate: rightOption, mode: .hybrid,
                                recording: time > 0, refinementAvailable: true)
            }
            #expect(change(command, commandFlags, 0) == .toggle)
            if !holding { #expect(change(command, [], 0.1) == nil) }
            let flags: NSEvent.ModifierFlags = holding ? commandFlags : []
            for (key, side, time) in [(rightOption, NX_DEVICERALTKEYMASK, 1.0), (option, NX_DEVICELALTKEYMASK, 1.2)] {
                let down = NSEvent.ModifierFlags(rawValue: flags.union(.option).rawValue | UInt(side))
                #expect(change(key, down, time) == .consume)
                #expect(change(key, flags, time + 0.1) == .toggleRefinement)
            }
            if !holding { #expect(change(command, commandFlags, 1.4) == .consume) }
            #expect(change(command, [], 1.5) == .toggle)
        }
    }

    @Test func rightOptionKeepsItsRecordingOrCancelAssignment() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = DevShortcutSettings(defaults: defaults)
        settings.setShortcut(command, for: .primaryRecording)
        #expect(settings.outputAlternate == rightOption)
        for owner in [ShortcutAction.secondaryRecording, .primaryRecording, .cancelRecorder] {
            var practice = PracticeShortcut()
            settings.setShortcut(rightOption, for: owner)
            #expect(settings.outputAlternate == nil)
            func change(_ key: Shortcut, _ flags: NSEvent.ModifierFlags, _ time: Double) -> PracticeShortcut.Action? {
                practice.handle(.flagsChanged, code: key.keyCode, flags: flags, time: time,
                                binding: settings.shortcut(for: .primaryRecording),
                                secondary: settings.shortcut(for: .secondaryRecording),
                                cancel: settings.shortcut(for: .cancelRecorder),
                                output: settings.shortcut(for: .toggleEnhancement),
                                outputAlternate: settings.outputAlternate, mode: .hybrid,
                                recording: time > 0, refinementAvailable: true)
            }
            let primary = try #require(settings.shortcut(for: .primaryRecording))
            #expect(change(primary, primary.modifierFlags, 0) == .toggle)
            let holding = owner == .cancelRecorder
            if !holding { #expect(change(primary, [], 0.1) == nil) }
            let held: NSEvent.ModifierFlags = holding ? .command : []
            #expect(change(rightOption, held.union(.option), 1) == .consume)
            #expect(change(rightOption, held, 1.1) == (holding ? .cancel : .toggle))
            settings.setShortcut(nil, for: owner)
            settings.setShortcut(command, for: .primaryRecording)
        }
    }

    @Test func customOptionGivesAHintForTheOtherSideWithoutChangingOutputOrStoppingAHeldTake() {
        for (assigned, other) in [(option, rightOption), (rightOption, option)] {
            for holding in [true, false] {
                var practice = PracticeShortcut()
                func change(_ key: Shortcut, _ flags: NSEvent.ModifierFlags, _ time: Double) -> PracticeShortcut.Action? {
                    practice.handle(.flagsChanged, code: key.keyCode, flags: flags, time: time, binding: command,
                                    output: assigned, mode: .hybrid, recording: time > 0, refinementAvailable: true)
                }
                #expect(change(command, .command, 0) == .toggle)
                if !holding { #expect(change(command, [], 0.1) == nil) }
                let modifiers: NSEvent.ModifierFlags = holding ? .command : []
                #expect(change(other, modifiers.union(.option), 1) == .consume)
                #expect(change(other, modifiers, 1.1) == .remindOutputKey)
                #expect(change(assigned, modifiers.union(.option), 1.2) == .consume)
                #expect(change(assigned, modifiers, 1.3) == .toggleRefinement)
                if !holding { #expect(change(command, .command, 1.4) == .consume) }
                #expect(change(command, [], 1.5) == .toggle)
            }
        }
    }

    @MainActor
    @Test func eitherOptionWorksAsSoonAsGemmaArrivesDuringAHeldTake() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let gemma = FakeGemma(defaults: defaults, modelDirectory: directory, fixedModel: GemmaService.e4b,
                              automaticallyInitialize: false)
        var practice = PracticeShortcut()
        func change(_ key: Shortcut, _ flags: NSEvent.ModifierFlags, _ time: Double) -> PracticeShortcut.Action? {
            practice.handle(.flagsChanged, code: key.keyCode, flags: flags, time: time, binding: command,
                            output: option, outputAlternate: rightOption, mode: .pushToTalk,
                            recording: time > 0, refinementAvailable: !gemma.needsSetup)
        }
        #expect(change(command, .command, 0) == .toggle)
        #expect(change(rightOption, [.command, .option], 0.1) == nil)
        #expect(change(rightOption, .command, 0.2) == nil)
        try Data("fixture".utf8).write(to: gemma.modelPath(for: GemmaService.e4b))
        gemma.refreshDownloadStates()
        #expect(change(rightOption, [.command, .option], 0.3) == .consume)
        #expect(change(rightOption, .command, 0.4) == .toggleRefinement)
        #expect(change(command, [], 0.5) == .toggle)
    }

    @Test(arguments: [kVK_Option, kVK_RightOption])
    func outputNeedsARecordingAReadyModelAndAnUninterruptedTap(_ keyCode: Int) {
        var practice = PracticeShortcut()
        func change(_ flags: NSEvent.ModifierFlags, recording: Bool = true, ready: Bool = true) -> PracticeShortcut.Action? {
            practice.handle(.flagsChanged, code: UInt16(keyCode), flags: flags, time: 0, binding: command,
                            output: option, outputAlternate: rightOption, mode: .toggle,
                            recording: recording, refinementAvailable: ready)
        }
        #expect(change(.option, recording: false) == nil)
        #expect(change([], recording: false) == nil)
        #expect(change(.option, ready: false) == nil)
        #expect(change([]) == nil)
        #expect(change(.option) == .consume)
        #expect(change([], ready: false) == nil)
        #expect(change(.option) == .consume)
        let typed = practice.handle(.keyDown, code: UInt16(kVK_ANSI_E), flags: .option, time: 1, binding: command,
                                    output: option, outputAlternate: rightOption, mode: .toggle,
                                    recording: true, refinementAvailable: true)
        #expect(typed == nil)
        #expect(change([]) == nil)
        #expect(change(.option) == .consume)
        #expect(change([]) == .toggleRefinement)
    }

    @Test func aCustomOutputChordAlsoWorksDuringPushToTalk() {
        var practice = PracticeShortcut()
        let chord = Shortcut.key(keyCode: UInt16(kVK_F6), modifierFlags: .control)
        func event(_ type: NSEvent.EventType, _ code: Int, _ flags: NSEvent.ModifierFlags, _ time: Double) -> PracticeShortcut.Action? {
            practice.handle(type, code: UInt16(code), flags: flags, time: time, binding: command,
                            output: chord, mode: .pushToTalk, recording: time > 0, refinementAvailable: true)
        }
        #expect(event(.flagsChanged, kVK_RightCommand, .command, 0) == .toggle)
        #expect(event(.flagsChanged, kVK_Control, [.command, .control], 1) == nil)
        #expect(event(.keyDown, kVK_F6, [.command, .control], 1.1) == .toggleRefinement)
        #expect(event(.keyUp, kVK_F6, [.command, .control], 1.2) == nil)
        #expect(event(.flagsChanged, kVK_Control, .command, 1.3) == nil)
        #expect(event(.flagsChanged, kVK_RightCommand, [], 1.4) == .toggle)
    }

    @MainActor
    private final class FakeGemma: GemmaService {
        var transcripts: [String] = []
        var fail = false

        override func enhance(_ text: String, withSystemPrompt systemPrompt: String, timeout: TimeInterval) async throws -> String {
            transcripts.append(text)
            if fail { throw CocoaError(.fileNoSuchFile) }
            return "<think>hidden</think>Olá."
        }
    }

    @MainActor
    @Test func onlyRefineTheRequestedTakeAndKeepTheOriginalOnFailure() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let gemma = FakeGemma(defaults: defaults, modelDirectory: directory, fixedModel: GemmaService.e4b,
                              automaticallyInitialize: false)
        let language = try #require(DictationLanguage.available.first { $0.id == "pt-PT" })
        let studio = PracticeSession()
        await studio.receiveTranscript("  ", refine: true, gemma: gemma, language: language)
        #expect(studio.raw.isEmpty && gemma.transcripts.isEmpty)
        studio.discard()
        await studio.receiveTranscript("Olá", refine: false, gemma: gemma, language: language)
        #expect(studio.raw == "Olá" && gemma.transcripts.isEmpty)
        studio.discard()
        await studio.receiveTranscript("  Olá  ", refine: true, gemma: gemma, language: language)
        #expect(gemma.transcripts == ["\n<TRANSCRIPT>\nOlá\n</TRANSCRIPT>"])
        #expect(studio.raw == "Olá" && studio.enhanced == "Olá." && studio.showEnhanced)
        studio.discard()
        #expect(studio.raw.isEmpty && studio.enhanced.isEmpty && !studio.showEnhanced)
        gemma.fail = true
        await studio.receiveTranscript("Teste", refine: true, gemma: gemma, language: language)
        #expect(studio.raw == "Teste" && studio.enhanced.isEmpty && !studio.showEnhanced)
        #expect(studio.message?.contains("original") == true)
        studio.discard()
        gemma.fail = false
        let long = Array(repeating: "Teste", count: 750).joined(separator: " ")
        await studio.receiveTranscript(long, refine: true, gemma: gemma, language: language)
        #expect(studio.raw == long && studio.enhanced.isEmpty && !studio.showEnhanced)
        #expect(studio.message?.contains(WritingLimit.incompleteOutput.advice) == true)
    }
}
#endif
