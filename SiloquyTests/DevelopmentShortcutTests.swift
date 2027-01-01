import AppKit
import Carbon.HIToolbox
import IOKit.hidsystem
import os
import Testing
@testable import Siloquy

struct DevelopmentShortcutTests {
    @Test func defaultRecordingKeyMatchesTheBuild() throws {
        let shortcut = try #require(DevelopmentShortcuts.bindings[.primaryRecording])
        #if LOCAL_BUILD
        #expect(shortcut.matchesModifierEvent(keyCode: UInt16(kVK_RightOption), modifierFlags: [.option]))
        #expect(!shortcut.matchesModifierEvent(keyCode: UInt16(kVK_Option), modifierFlags: [.option]))
        #expect(!shortcut.matchesModifierEvent(keyCode: UInt16(kVK_RightCommand), modifierFlags: [.command]))
        #else
        #expect(shortcut.matchesModifierEvent(keyCode: UInt16(kVK_RightCommand), modifierFlags: .command))
        #expect(!shortcut.matchesModifierEvent(keyCode: UInt16(kVK_Command), modifierFlags: .command))
        #expect(!shortcut.matchesModifierEvent(keyCode: UInt16(kVK_RightOption), modifierFlags: .option))
        #endif
        #expect(!shortcut.matchesModifierEvent(keyCode: UInt16(kVK_RightOption), modifierFlags: [.option, .command]))
    }

    @Test func storedOutputDefaultStillUsesLeftOption() throws {
        let enhancement = try #require(DevelopmentShortcuts.bindings[.toggleEnhancement])
        #expect(enhancement.matchesModifierEvent(keyCode: UInt16(kVK_Option), modifierFlags: [.option]))
        #expect(!enhancement.matchesModifierEvent(keyCode: UInt16(kVK_RightOption), modifierFlags: [.option]))
        // No custom cancel shortcut, so the recorder keeps double Escape.
        #expect(DevelopmentShortcuts.bindings[.cancelRecorder] == nil)
    }

    @MainActor
    @Test func hybridKeepsATapLiveAndStopsAHoldOnRelease() async {
        for duration in [0.1, 0.75] {
            var recording = false
            let handler = RecordingShortcutModeHandler(
                logger: Logger(),
                canHandleShortcutAction: { true },
                isRecorderVisible: { recording },
                recordingState: { recording ? .recording : .idle },
                toggleMiniRecorder: { recording.toggle() },
                cancelRecording: { _ in recording = false }
            )
            await handler.handleKeyDown(action: .primaryRecording, eventTime: 1, mode: .hybrid)
            #expect(recording)
            await handler.handleKeyUp(action: .primaryRecording, eventTime: 1 + duration, mode: .hybrid)
            #expect(recording == (duration < 0.5))
        }
    }

    #if SILOQUY_REDESIGN
    private let suite = UUID().uuidString

    @Test func pasteLastResultDefaultsToShiftCommandRAndRespectsEdits() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let action = ShortcutAction.pasteLastEnhancement
        let key = Shortcut.key(keyCode: UInt16(kVK_ANSI_R), modifierFlags: [.shift, .command])
        let settings = DevShortcutSettings(defaults: defaults)
        #expect(ShortcutAction.globalUtilityActions.contains(action))
        let active = try #require(settings.shortcut(for: action))
        #expect(active == key)
        #expect(active.matchesKeyEvent(keyCode: UInt16(kVK_ANSI_R), modifierFlags: [.shift, .command]))
        #expect(!active.matchesKeyEvent(keyCode: UInt16(kVK_ANSI_R), modifierFlags: .command))
        #expect(!settings.hasOverride(for: action))
        let custom = Shortcut.key(keyCode: UInt16(kVK_ANSI_R), modifierFlags: [.control, .option])
        settings.setShortcut(custom, for: action)
        let reopened = DevShortcutSettings(defaults: defaults)
        #expect(reopened.shortcut(for: action) == custom)
        reopened.setShortcut(nil, for: action)
        let cleared = DevShortcutSettings(defaults: defaults)
        cleared.configure([], languages: [.english])
        #expect(cleared.shortcut(for: action) == nil)
        cleared.resetShortcut(for: action)
        #expect(DevShortcutSettings(defaults: defaults).shortcut(for: action) == key)
    }

    @Test func eitherOptionIsOnlyTheDefaultWhenTheOtherSideIsFree() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = DevShortcutSettings(defaults: defaults)
        let right = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightOption), modifierFlags: .option)
        let left = Shortcut.modifierOnly(keyCode: UInt16(kVK_Option), modifierFlags: .option)
        #if LOCAL_BUILD
        #expect(settings.outputAlternate == nil)
        #else
        #expect(settings.outputAlternate == right)
        #endif
        #expect(!ShortcutAction.miniRecorderAlternateOutput.isStored)
        settings.setShortcut(.modifierOnly(keyCode: UInt16(kVK_Control), modifierFlags: .control), for: .primaryRecording)
        #expect(settings.outputAlternate == right)
        for owner in [ShortcutAction.secondaryRecording, .cancelRecorder] {
            settings.setShortcut(right, for: owner)
            #expect(settings.outputAlternate == nil)
            #expect(settings.shortcut(for: owner) == right)
            settings.resetShortcut(for: owner)
            #expect(settings.outputAlternate == right)
        }
        settings.setShortcut(left, for: .toggleEnhancement)
        #expect(settings.outputAlternate == nil)
        settings.setShortcut(right, for: .toggleEnhancement)
        #expect(settings.outputAlternate == nil)
        settings.setShortcut(nil, for: .toggleEnhancement)
        #expect(settings.outputAlternate == nil)
        settings.resetShortcut(for: .toggleEnhancement)
        #expect(settings.outputAlternate == right)
        settings.setShortcut(nil, for: .toggleEnhancement)
        settings.setShortcut(left, for: .cancelRecorder)
        #expect(settings.outputAlternate == nil)
    }

    @MainActor
    @Test func existingRecordingGesturesSurviveWithoutRestoringOldKeys() async throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        typealias Mode = RecordingShortcutManager.Mode
        #expect(Mode.saved(for: .primaryRecording, in: defaults) == .hybrid)
        defaults.set("toggle", forKey: "hotkeyMode1")
        defaults.set("pushToTalk", forKey: "primaryRecordingShortcutMode")
        defaults.set("toggle", forKey: "hotkeyMode2")
        defaults.set("rightCommand", forKey: "selectedHotkey")
        for action in [ShortcutAction.primaryRecording, .secondaryRecording] {
            let mode = Mode.saved(for: action, in: defaults)
            #expect(mode == (action == .primaryRecording ? .pushToTalk : .toggle))
            var recording = false
            let handler = RecordingShortcutModeHandler(
                logger: Logger(), canHandleShortcutAction: { true }, isRecorderVisible: { recording },
                recordingState: { recording ? .recording : .idle },
                toggleMiniRecorder: { recording.toggle() }, cancelRecording: { _ in recording = false }
            )
            await handler.handleKeyDown(action: action, eventTime: 1, mode: mode)
            #expect(recording)
            await handler.handleKeyUp(action: action, eventTime: mode == .pushToTalk ? 1.1 : 2, mode: mode)
            #expect(recording == (mode == .toggle))
        }
        #expect(defaults.string(forKey: "selectedHotkey") == "rightCommand")
        #expect(defaults.object(forKey: ShortcutAction.primaryRecording.userDefaultsKey) == nil)
    }

    @MainActor
    @Test func shortcutStopsSessionsStartedFromMenuOrAutomation() async {
        for initial in [RecordingState.recording, .starting] {
            var state = initial
            var toggles = 0
            var cancellations = 0
            let handler = RecordingShortcutModeHandler(
                logger: Logger(),
                canHandleShortcutAction: { true },
                isRecorderVisible: { state != .idle },
                recordingState: { state },
                toggleMiniRecorder: {
                    toggles += 1
                    state = state == .idle ? .recording : .idle
                },
                cancelRecording: { reason in
                    #expect(reason == .stopDuringStartup)
                    cancellations += 1
                    state = .idle
                }
            )
            await handler.handleKeyDown(action: .secondaryRecording, eventTime: 1, mode: .hybrid)
            await handler.handleKeyUp(action: .secondaryRecording, eventTime: 1.1, mode: .hybrid)
            #expect(state == .idle)
            #expect(toggles == (initial == .recording ? 1 : 0))
            #expect(cancellations == (initial == .starting ? 1 : 0))
        }
    }

    @MainActor
    @Test func releasingAHoldWhileStartingCancelsButATapKeepsStarting() async {
        for duration in [0.1, 0.5, 0.85] {
            var state = RecordingState.idle
            var cancellations = 0
            let handler = RecordingShortcutModeHandler(
                logger: Logger(),
                canHandleShortcutAction: { true },
                isRecorderVisible: { state != .idle },
                recordingState: { state },
                toggleMiniRecorder: { state = .starting },
                cancelRecording: { reason in
                    #expect(reason == .stopDuringStartup)
                    state = .idle
                    cancellations += 1
                }
            )
            await handler.handleKeyDown(action: .primaryRecording, eventTime: 1, mode: .hybrid)
            await handler.handleKeyUp(action: .primaryRecording, eventTime: 1 + duration, mode: .hybrid)
            #expect(state == (duration < 0.5 ? .starting : .idle))
            #expect(cancellations == (duration < 0.5 ? 0 : 1))
        }
    }

    @MainActor
    @Test func rapidSecondTapStopsWithoutStartingAgainWhenReleased() async {
        var state = RecordingState.idle
        let handler = RecordingShortcutModeHandler(
            logger: Logger(),
            canHandleShortcutAction: { true },
            isRecorderVisible: { state != .idle },
            recordingState: { state },
            toggleMiniRecorder: { state = state == .idle ? .recording : .idle },
            cancelRecording: { _ in state = .idle }
        )
        await handler.handleKeyDown(action: .primaryRecording, eventTime: 1, mode: .hybrid)
        await handler.handleKeyUp(action: .primaryRecording, eventTime: 1.1, mode: .hybrid)
        #expect(state == .recording)
        await handler.handleKeyDown(action: .secondaryRecording, eventTime: 1.2, mode: .hybrid)
        #expect(state == .idle)
        await handler.handleKeyUp(action: .secondaryRecording, eventTime: 2, mode: .hybrid)
        #expect(state == .idle)
    }

    @Test func earlierBetaKeepsRightOptionWhenRightCommandAlreadyHasAnOwner() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let command = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightCommand), modifierFlags: .command)
        let option = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightOption), modifierFlags: .option)
        for owner in [ShortcutAction.toggleEnhancement, .cancelRecorder, .secondaryRecording] {
            let previous = [owner.storageName: ["shortcut": command]]
            defaults.set(try JSONEncoder().encode(previous), forKey: "DevShortcutOverrides")
            for _ in 0..<2 {
                let store = DevShortcutSettings(defaults: defaults)
                store.configure([], languages: [.english])
                #expect(store.shortcut(for: .primaryRecording) == option)
                #expect(store.shortcut(for: owner) == command)
                #if LOCAL_BUILD
                #expect(!store.hasOverride(for: .primaryRecording))
                #else
                #expect(store.hasOverride(for: .primaryRecording))
                #expect(store.validationErrorForReset(.primaryRecording) != nil)
                #endif
            }
            let restored = DevShortcutSettings(defaults: defaults)
            restored.resetAll()
            #expect(restored.shortcut(for: .primaryRecording) == DevelopmentShortcuts.recording)
        }
    }

    @Test func earlierBetaExplicitRecordingClearIsNeverReassigned() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let command = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightCommand), modifierFlags: .command)
        let previous = [ShortcutAction.cancelRecorder.storageName: ["shortcut": command],
                        ShortcutAction.primaryRecording.storageName: [:]]
        defaults.set(try JSONEncoder().encode(previous), forKey: "DevShortcutOverrides")
        let store = DevShortcutSettings(defaults: defaults)
        #expect(store.shortcut(for: .primaryRecording) == nil)
        #expect(store.shortcut(for: .cancelRecorder) == command)
    }

    @Test func overridesAndClearsSurviveRelaunchWithoutTouchingLegacyBindings() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let oldKey = ShortcutAction.primaryRecording.userDefaultsKey
        let legacy = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightCommand), modifierFlags: [.command])
        let original = try JSONEncoder().encode(legacy)
        defaults.set(original, forKey: oldKey)
        let settings = DevShortcutSettings(defaults: defaults)
        for action in ShortcutAction.legacyKeyboardShortcutActions + [.copyLastTranscription] {
            #expect(settings.shortcut(for: action) == DevelopmentShortcuts.bindings[action])
        }
        let chord = Shortcut.key(keyCode: UInt16(kVK_ANSI_T), modifierFlags: [.control, .option])
        settings.setShortcut(chord, for: .primaryRecording)
        settings.setShortcut(nil, for: .toggleEnhancement)
        settings.setShortcut(legacy, for: .secondaryRecording)
        let restored = DevShortcutSettings(defaults: defaults)
        #expect(restored.shortcut(for: .primaryRecording) == chord)
        #expect(restored.shortcut(for: .secondaryRecording) == legacy)
        #expect(restored.shortcut(for: .toggleEnhancement) == nil)
        restored.resetShortcut(for: .toggleEnhancement)
        #expect(restored.shortcut(for: .toggleEnhancement) == DevelopmentShortcuts.bindings[.toggleEnhancement])
        restored.resetAll()
        #expect(!restored.hasOverrides)
        #expect(restored.shortcut(for: .primaryRecording) == DevelopmentShortcuts.bindings[.primaryRecording])
        #expect(restored.shortcut(for: .secondaryRecording) == nil)
        #expect(defaults.data(forKey: oldKey) == original)
    }

    @Test func defaultDigitsAreReservedOnlyByAssignedWritingTools() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = DevShortcutSettings(defaults: defaults)
        let keys = [
            kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
            kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0
        ]
        let languages = DictationLanguage.available
        let prompts = [PredefinedPrompts.refinePrompt()] + languages.map { CustomPrompt.translation(to: $0) }
        try #require(prompts.count > keys.count)
        settings.configure(prompts, languages: languages)
        #expect(ShortcutStore.promptShortcuts.count == keys.count)
        for (index, code) in keys.enumerated() {
            let prompt = Shortcut.key(keyCode: UInt16(code), modifierFlags: [.command])
            let free = Shortcut.key(keyCode: UInt16(code), modifierFlags: [.option])
            let action = ShortcutAction.writingPrompt(prompts[index].id)
            #expect(settings.shortcut(for: action) == prompt)
            #expect(settings.validationError(for: prompt, action: .pasteLastTranscription) == .alreadyUsedBy(prompts[index].devActionTitle))
            #expect(settings.validationError(for: free, action: .pasteLastTranscription) == nil)
            settings.setShortcut(nil, for: action)
            #expect(settings.validationError(for: prompt, action: .pasteLastTranscription) == nil)
        }
        let eleventh = ShortcutAction.writingPrompt(prompts[10].id)
        let replacement = Shortcut.key(keyCode: UInt16(kVK_F8), modifierFlags: [])
        #expect(settings.shortcut(for: eleventh) == nil)
        settings.setShortcut(replacement, for: eleventh)
        #expect(settings.shortcut(for: eleventh) == replacement)
        settings.setShortcut(nil, for: eleventh)
        settings.configure([prompts[0], prompts[10]], languages: [.english, languages[9]])
        #expect(settings.shortcut(for: eleventh) == nil)
        settings.resetShortcut(for: eleventh)
        #expect(settings.shortcut(for: eleventh) == ShortcutStore.promptShortcuts[.miniRecorderPrompt(1)])
    }

    @Test func retiredPromptShortcutsLeaveGapsAndReleaseTheirBindings() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let retired = CustomPrompt(title: "List", promptText: "Test")
        let custom = ShortcutAction.writingPrompt(retired.id)
        let oldChord = Shortcut.key(keyCode: UInt16(kVK_ANSI_L), modifierFlags: [.command, .option])
        let key = "DevShortcutOverrides"
        defaults.set(try JSONEncoder().encode([custom.storageName: ["shortcut": oldChord]]), forKey: key)
        let store = DevShortcutSettings(defaults: defaults)
        let portuguese = try #require(DictationLanguage.named("pt-PT"))
        let translation = CustomPrompt.translation(to: portuguese)
        store.configure([PredefinedPrompts.refinePrompt(), nil, retired, .translation(to: .english), translation],
                        languages: [.english, portuguese])
        #expect(!store.hasOverrides)
        #expect(store.shortcut(for: custom) == nil)
        #expect(store.shortcut(for: .writingPrompt(translation.id)) == ShortcutStore.promptShortcuts[.miniRecorderPrompt(4)])
        let three = try #require(ShortcutStore.promptShortcuts[.miniRecorderPrompt(2)])
        store.setShortcut(three, for: custom)
        #expect(store.shortcut(for: custom) == nil)
        #expect(store.validationError(for: three, action: .pasteLastTranscription) == nil)

        defaults.set(try JSONEncoder().encode(oldChord), forKey: ShortcutAction.pasteLastTranscription.userDefaultsKey)
        #expect(store.importPreviousBindings(reservingRightCommand: true).isEmpty)
        #expect(store.shortcut(for: .pasteLastTranscription) == oldChord)
        let restored = DevShortcutSettings(defaults: defaults)
        restored.configure([PredefinedPrompts.refinePrompt(), nil, nil, .translation(to: .english), translation],
                           languages: [.english, portuguese])
        #expect(restored.shortcut(for: .pasteLastTranscription) == oldChord)
        #expect(restored.shortcut(for: custom) == nil)
        restored.resetAll()
        #expect(!restored.hasOverrides)
        let saved = try #require(defaults.data(forKey: key))
        let archived = try JSONDecoder().decode([String: [String: Shortcut]].self, from: saved)
        #expect(archived[custom.storageName]?["shortcut"] == oldChord)
    }

    @Test func translationOverridesFollowTheDestinationAndProtectAssignedKeys() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let portuguese = try #require(DictationLanguage.named("pt-PT"))
        let languages: [DictationLanguage] = [.english, portuguese]
        let refine = PredefinedPrompts.refinePrompt()
        let english = CustomPrompt.translation(to: .english)
        let translation = CustomPrompt.translation(to: portuguese)
        let action = ShortcutAction.writingPrompt(translation.id)
        let settings = DevShortcutSettings(defaults: defaults)
        settings.configure([refine, english, translation], languages: languages)
        let three = Shortcut.key(keyCode: UInt16(kVK_ANSI_3), modifierFlags: [.command])
        #expect(settings.shortcut(for: action) == three)
        let override = Shortcut.key(keyCode: UInt16(kVK_ANSI_L), modifierFlags: [.option, .command])
        settings.setShortcut(override, for: action)
        settings.setShortcut(three, for: .pasteLastTranscription)
        let restored = DevShortcutSettings(defaults: defaults)
        restored.configure([refine, translation, english], languages: [portuguese, .english])
        #expect(restored.shortcut(for: action) == override)
        #expect(restored.shortcut(for: .writingPrompt(english.id)) == nil)
        #expect(restored.shortcut(for: .pasteLastTranscription) == three)
        restored.setShortcut(nil, for: .pasteLastTranscription)
        #expect(restored.shortcut(for: .writingPrompt(english.id)) == three)
        restored.configure([refine], languages: [.english])
        #expect(!restored.hasOverride(for: action))
        #expect(restored.validationError(for: override, action: .pasteLastTranscription) == nil)
    }

    @Test func menuKeysRemainLocalUntilExplicitlyAssignedAndRespectClearAndReset() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = DevShortcutSettings(defaults: defaults)
        for action in [ShortcutAction.copyLastTranscription, .openHistoryWindow] {
            let key = try #require(ShortcutStore.menuDefault(for: action))
            #expect(settings.shortcut(for: action) == nil)
            #expect(settings.validationError(for: key, action: .cancelRecorder) == .alreadyUsedBy(action.displayName))
            settings.setShortcut(nil, for: action)
            settings.setShortcut(key, for: .cancelRecorder)
            #expect(settings.validationErrorForReset(action) == .alreadyUsedBy(ShortcutAction.cancelRecorder.displayName))
            settings.resetShortcut(for: action)
            #expect(settings.hasOverride(for: action))
            settings.resetShortcut(for: .cancelRecorder)
            settings.resetShortcut(for: action)
            #expect(!settings.hasOverrides)
            #expect(settings.shortcut(for: .cancelRecorder) == nil)
        }
    }

    @Test func recordingCanInheritAClearedOrReassignedMenuDefault() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = ShortcutAction.openHistoryWindow
        let recording = try #require(ShortcutStore.menuDefault(for: history))
        let replacement = Shortcut.key(keyCode: UInt16(kVK_ANSI_J), modifierFlags: [.option, .command])
        defaults.set(try JSONEncoder().encode(recording), forKey: ShortcutAction.primaryRecording.userDefaultsKey)
        defaults.set(try JSONEncoder().encode(replacement), forKey: history.userDefaultsKey)
        for cleared in [false, true] {
            defaults.removeObject(forKey: "DevShortcutOverrides")
            defaults.set(cleared, forKey: history.userDefaultsKey + "_cleared")
            let store = DevShortcutSettings(defaults: defaults)
            let notes = store.importPreviousBindings(reservingRightCommand: true)
            #expect(notes.isEmpty)
            let restored = DevShortcutSettings(defaults: defaults)
            #expect(restored.hasOverride(for: history))
            #expect(restored.shortcut(for: history) == (cleared ? nil : replacement))
            #expect(restored.shortcut(for: .primaryRecording) == recording)
            #expect(restored.validationErrorForReset(history) == .alreadyUsedBy(ShortcutAction.primaryRecording.displayName))
        }
    }

    @Test func rejectedMenuAssignmentRestoresItsDefaultAndProtectsRecording() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let history = try #require(ShortcutStore.menuDefault(for: .openHistoryWindow))
        let copy = try #require(ShortcutStore.menuDefault(for: .copyLastTranscription))
        let record = try #require(DevelopmentShortcuts.bindings[.primaryRecording])
        defaults.set(try JSONEncoder().encode(copy), forKey: ShortcutAction.openHistoryWindow.userDefaultsKey)
        defaults.set(try JSONEncoder().encode(history), forKey: ShortcutAction.primaryRecording.userDefaultsKey)
        defaults.set(try JSONEncoder().encode(record), forKey: ShortcutAction.toggleEnhancement.userDefaultsKey)
        let store = DevShortcutSettings(defaults: defaults)
        let notes = store.importPreviousBindings(reservingRightCommand: false)
        #expect(notes.count == 3)
        #expect(!store.hasOverrides)
        #expect(store.shortcut(for: .primaryRecording) == record)
    }

    @Test func singleLanguageShortcutIsDormantUntilAnotherLanguageReturns() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = DevShortcutSettings(defaults: defaults)
        let portuguese = try #require(DictationLanguage.named("pt-PT"))
        let both = [DictationLanguage.english, portuguese]
        let action = ShortcutAction.dictationLanguage(DictationLanguage.english.id)
        let chord = Shortcut.key(keyCode: UInt16(kVK_ANSI_E), modifierFlags: [.option, .command])
        settings.configure([], languages: both)
        settings.setShortcut(chord, for: action)
        settings.configure([], languages: [.english])
        #expect(settings.shortcut(for: action) == nil)
        #expect(settings.validationError(for: chord, action: .pasteLastEnhancement) == nil)
        settings.configure([], languages: both)
        #expect(settings.shortcut(for: action) == chord)
        settings.configure([], languages: [.english])
        settings.setShortcut(chord, for: .pasteLastEnhancement)
        settings.configure([], languages: both)
        #expect(settings.shortcut(for: action) == nil)
        #expect(settings.shortcut(for: .pasteLastEnhancement) == chord)
    }

    @Test func validationCoversLanguageUtilityAndRecordingConflicts() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = DevShortcutSettings(defaults: defaults)
        let portuguese = try #require(DictationLanguage.named("pt-PT"))
        let action = ShortcutAction.dictationLanguage(portuguese.id)
        settings.configure([], languages: [.english, portuguese])
        let option = try #require(DevelopmentShortcuts.bindings[.primaryRecording])
        for global in ShortcutAction.globalUtilityActions + [action] {
            #expect(settings.validationError(for: option, action: global) == .requiresKeyCombination)
        }
        let chord = Shortcut.key(keyCode: UInt16(kVK_ANSI_P), modifierFlags: [.option, .command])
        settings.setShortcut(chord, for: action)
        settings.setShortcut(chord, for: .primaryRecording)
        #expect(settings.shortcut(for: .primaryRecording) == option)
        #expect(settings.validationError(for: chord, action: .pasteLastTranscription) == .alreadyUsedBy(action.displayName))
        settings.configure([], languages: [.english])
        #expect(settings.validationError(for: chord, action: .pasteLastTranscription) == nil)
        let paste = Shortcut.key(keyCode: UInt16(kVK_ANSI_V), modifierFlags: [.command])
        #expect(settings.validationError(for: paste, action: .primaryRecording) == .reservedBySystem)
        let plain = Shortcut.key(keyCode: UInt16(kVK_ANSI_A), modifierFlags: [])
        #expect(settings.validationError(for: plain, action: .primaryRecording) == .plainKeyRequiresModifier)
    }

    @Test func onlyLocalBuildsPassRightCommandChordsThrough() {
        let key = UInt16(kVK_ANSI_1)
        let shortcut = Shortcut.key(keyCode: key, modifierFlags: [.command])
        let right = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | UInt(NX_DEVICERCMDKEYMASK))
        let left = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.command.rawValue | UInt(NX_DEVICELCMDKEYMASK))
        #if LOCAL_BUILD
        #expect(!shortcut.matchesKeyEvent(keyCode: key, modifierFlags: right))
        #else
        #expect(shortcut.matchesKeyEvent(keyCode: key, modifierFlags: right))
        #endif
        #expect(shortcut.matchesKeyEvent(keyCode: key, modifierFlags: left))
    }
    #endif
}
