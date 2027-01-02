#if SILOQUY_REDESIGN
import AppKit
import Carbon.HIToolbox
import SwiftUI
import Testing
@testable import Siloquy

@MainActor
struct DevUpgradeTests {
    private let suite = UUID().uuidString

    @Test func oldProfileOpensHomeOnceAndKeepsPrivacyAcrossLaunches() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "hasCompletedOnboarding")
        defaults.set("private", forKey: "LocalKeychain_ignored")
        defaults.set(["pt-PT": "apple-speech"], forKey: "dictationLanguageModels")
        DevUpgrade.begin(in: defaults, domain: suite)
        SetupProgress.registerDevDefaults(in: defaults)
        #expect(defaults.bool(forKey: SetupProgress.completionKey))
        #expect(!defaults.bool(forKey: "showLiveTextPreview"))
        #expect(DevUpgrade.shouldPresent(in: defaults))
        DevUpgrade.acknowledge(in: defaults)
        defaults.set(["pt-PT": "changed"], forKey: "dictationLanguageModels")
        defaults.set(true, forKey: "showLiveTextPreview")
        DevUpgrade.begin(in: defaults, domain: suite)
        SetupProgress.registerDevDefaults(in: defaults)
        #expect(defaults.bool(forKey: "showLiveTextPreview"))
        #expect(!DevUpgrade.shouldPresent(in: defaults))
        let snapshot = try #require(defaults.dictionary(forKey: DevUpgrade.snapshotKey))
        #expect(snapshot["LocalKeychain_ignored"] == nil)
        #expect(snapshot["dictationLanguageModels"] as? [String: String] == ["pt-PT": "apple-speech"])
    }

    @Test func freshInstallNeverGetsTheUpgradeSheet() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        DevUpgrade.begin(in: defaults, domain: suite)
        SetupProgress.registerDevDefaults(in: defaults)
        #expect(defaults.bool(forKey: "showLiveTextPreview"))
        #expect(!defaults.bool(forKey: SetupProgress.completionKey))
        defaults.set(true, forKey: SetupProgress.completionKey)
        DevUpgrade.begin(in: defaults, domain: suite)
        #expect(!DevUpgrade.shouldPresent(in: defaults))
        #expect(defaults.object(forKey: DevUpgrade.snapshotKey) == nil)
    }

    @Test func firstLaunchRestoresRecordingRecommendationsBeforeSetupAndKeepsLaterChoices() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        DevUpgrade.begin(in: defaults, domain: suite)
        SetupProgress.registerDevDefaults(in: defaults)
        let saved = try #require(defaults.persistentDomain(forName: suite))
        #expect(saved["RecorderType"] as? String == "notch")
        #expect(saved["IsMenuBarOnly"] as? Bool == true)
        #expect(saved["IsTextFormattingEnabled"] as? Bool == false)
        #expect(defaults.bool(forKey: "showLiveTextPreview"))
        #expect(defaults.bool(forKey: "resetEnhancementPerDictation"))

        defaults.set("mini", forKey: "RecorderType")
        defaults.set(false, forKey: "IsMenuBarOnly")
        defaults.set(true, forKey: "IsTextFormattingEnabled")
        // A second launch before finishing setup must leave later choices alone.
        DevUpgrade.begin(in: defaults, domain: suite)
        SetupProgress.registerDevDefaults(in: defaults)
        #expect(defaults.string(forKey: "RecorderType") == "mini")
        #expect(!defaults.bool(forKey: "IsMenuBarOnly"))
        #expect(defaults.bool(forKey: "IsTextFormattingEnabled"))
    }

    @Test func freshInstallFillsOnlyMissingPreferences() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("mini", forKey: "RecorderType")
        defaults.set(false, forKey: "IsMenuBarOnly")
        DevUpgrade.begin(in: defaults, domain: suite)
        let saved = try #require(defaults.persistentDomain(forName: suite))
        #expect(saved["RecorderType"] as? String == "mini")
        #expect(saved["IsMenuBarOnly"] as? Bool == false)
        #expect(saved["IsTextFormattingEnabled"] as? Bool == false)
    }

    @Test(arguments: ["hasCompletedOnboarding", "onboardingStarted", SetupProgress.stepKey])
    func upgradingOrResumingDoesNotChangeImplicitRecordingDefaults(marker: String) throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        if marker == SetupProgress.stepKey {
            defaults.set(SetupProgress.access.rawValue, forKey: marker)
        } else {
            defaults.set(true, forKey: marker)
        }
        DevUpgrade.begin(in: defaults, domain: suite)
        SetupProgress.registerDevDefaults(in: defaults)
        let saved = try #require(defaults.persistentDomain(forName: suite))
        #expect(saved["RecorderType"] == nil)
        #expect(saved["IsMenuBarOnly"] == nil)
        #expect(saved["IsTextFormattingEnabled"] == nil)
    }

    @Test func unchangedProfileHasNoExtraSettingsToReview() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "hasCompletedOnboarding")
        defaults.set(AIProvider.gemmaLocal.rawValue, forKey: "selectedAIProvider")
        defaults.set(GemmaService.e4b.id, forKey: "localModelSelectedID")
        DevUpgrade.begin(in: defaults, domain: suite)
        #expect(DevUpgrade.shouldPresent(in: defaults))
        #expect(!DevUpgrade.Summary(defaults).hasPersonalChanges)
    }

    @Test func originalUsersCanGetWritingToolsWithoutBeingRequiredToDownload() throws {
        let f = try GemmaUpdateTests.Fixture()
        defer { f.cleanUp() }
        let defaults = f.defaults
        defaults.set(true, forKey: "hasCompletedOnboarding")
        defaults.set(true, forKey: "resetEnhancementPerDictation")
        defaults.set(GemmaService.e4b.id, forKey: "localModelSelectedID")
        DevUpgrade.begin(in: defaults, domain: f.root.lastPathComponent)
        let summary = DevUpgrade.Summary(defaults)
        #expect(!summary.usedWriting)
        #expect(summary.writingSetup(for: f.service, startsEnhanced: false) == .optional)
        #expect(summary.writingSetup(for: f.service, startsEnhanced: true) == .restore)
        #expect(summary.nextStep(speechReady: true, canPrepareSpeech: false, translationNeedsSetup: false,
                                 microphoneUnavailable: false, hasRecordingOverride: false) == nil)
        let offer = UpgradeWritingTools(gemma: f.service, setup: .optional)
        let size = NSHostingController(rootView: offer).sizeThatFits(in: CGSize(width: 562, height: 400))
        #expect(size.width <= 562)
        #expect(size.height > 0 && size.height < 175)
        #expect(!f.service.isModelDownloaded)
        #expect((f.service.downloadStates[f.model.id] ?? .notDownloaded) == .notDownloaded)
        DevUpgrade.acknowledge(in: defaults)
        DevUpgrade.begin(in: defaults, domain: f.root.lastPathComponent)
        #expect(!DevUpgrade.shouldPresent(in: defaults))
        #expect(defaults.bool(forKey: "resetEnhancementPerDictation"))
    }

    @Test func upgradeOffersSetupOnlyForMissingOrUnusableWritingTools() throws {
        let f = try GemmaUpdateTests.Fixture()
        defer { f.cleanUp() }
        f.defaults.set(["localModelSelectedID": "gemma4-e2b"], forKey: DevUpgrade.snapshotKey)
        let summary = DevUpgrade.Summary(f.defaults)
        #expect(summary.writingSetup(for: f.service, startsEnhanced: false) == .restore)
        let legacy = f.local.deletingLastPathComponent().appendingPathComponent(try #require(f.model.legacyFilename))
        for file in [legacy, f.local, f.shared] {
            try Data("old".utf8).write(to: file)
            f.service.refreshDownloadStates()
            #expect(summary.writingSetup(for: f.service, startsEnhanced: false) == nil)
            #expect(summary.writingSetup(for: f.service, startsEnhanced: true) == nil)
            try FileManager.default.removeItem(at: file)
        }
    }

    @Test func aSingleShortcutNoticeStaysInlineUnlessThereIsMoreToReview() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let old = "Start or stop dictation leaves Right Command free in Dev."
        defaults.set([old], forKey: "DevUpgrade.v1.shortcutConflicts")
        let summary = DevUpgrade.Summary(defaults)
        #expect(summary.inlineShortcutNote(needsSetup: false) == "Dev keeps Right Command free for other apps.")
        #expect(summary.inlineShortcutNote(needsSetup: true) == nil)
        defaults.set([old, "Another conflict"], forKey: "DevUpgrade.v1.shortcutConflicts")
        #expect(DevUpgrade.Summary(defaults).inlineShortcutNote(needsSetup: false) == nil)
    }

    @Test func personalChangesExplainReplacementsOnlyForAffectedProfiles() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "hasCompletedOnboarding")
        defaults.set(["en-US": PredefinedPrompts.assistantPromptId.uuidString],
                     forKey: "selectedPromptByDictationLanguage")
        defaults.set(AIProvider.ollama.rawValue, forKey: "selectedAIProvider")
        defaults.set(Data("[{}]".utf8), forKey: "powerModeConfigurationsV2")
        DevUpgrade.begin(in: defaults, domain: suite)
        let summary = DevUpgrade.Summary(defaults)
        #expect(summary.hasPersonalChanges)
        #expect(summary.personalNotes.contains { $0.contains("Refine wording") })
        #expect(summary.personalNotes.contains { $0.contains("Ollama") })
        #expect(summary.personalNotes.contains { $0.contains("Power Mode") })
        #expect(summary.usedWriting)
    }

    @Test func savedInputNoticeMatchesTheActiveRouteWithoutCopyingDeviceDetails() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let device = PrioritizedDevice(id: "test-uid", name: "Test headset", priority: 1)
        for mode in AudioInputMode.allCases {
            defaults.removePersistentDomain(forName: suite)
            defaults.set(true, forKey: "hasCompletedOnboarding")
            defaults.audioInputModeRawValue = mode.rawValue
            defaults.selectedAudioDeviceUID = device.id
            defaults.prioritizedDevicesData = try JSONEncoder().encode([device])
            DevUpgrade.begin(in: defaults, domain: suite)
            let notices = DevUpgrade.Summary(defaults).personalNotes.joined()
            #expect(notices.contains("Follow macOS in Settings → General → Recording") == (mode != .systemDefault))
            #expect(!notices.contains(device.id))
            #expect(!notices.contains(device.name))
            let snapshot = try #require(defaults.dictionary(forKey: DevUpgrade.snapshotKey))
            #expect(snapshot[UserDefaults.Keys.selectedAudioDeviceUID] == nil)
            #expect(snapshot[UserDefaults.Keys.prioritizedDevices] == nil)
        }
    }

    @Test func onlyARealRecordingConflictChangesTheUpgradeAction() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let primary = ShortcutAction.primaryRecording.userDefaultsKey
        let reserved = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightCommand), modifierFlags: .command)
        let conflict = try #require(ShortcutStore.menuDefault(for: .openHistoryWindow))
        let valid = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightControl), modifierFlags: .control)
        for shortcut in [reserved, valid, conflict] {
            defaults.removePersistentDomain(forName: suite)
            defaults.set(true, forKey: "hasCompletedOnboarding")
            defaults.set(try JSONEncoder().encode(shortcut), forKey: primary)
            DevUpgrade.begin(in: defaults, domain: suite)
            let store = DevShortcutSettings(defaults: defaults)
            DevUpgrade.migrateShortcuts(in: defaults, store: store)
            func action(ready: Bool = true, supported: Bool = true, microphone: Bool = true,
                        translation: Bool = false) -> DevUpgrade.NextStep? {
                DevUpgrade.Summary(defaults).nextStep(speechReady: ready, canPrepareSpeech: supported,
                    translationNeedsSetup: translation, microphoneUnavailable: !microphone,
                    hasRecordingOverride: store.hasOverride(for: .primaryRecording))
            }
            #expect(action() == (shortcut == conflict ? .shortcut : nil))
            #expect(action(ready: false) == .speech)
            #expect(action(ready: false, supported: false) == .languages)
            #expect(action(microphone: false) == .microphone)
            #expect(action(translation: true) == .translation)
            DevUpgrade.acknowledge(in: defaults)
            #expect(action() == nil)
        }
    }

    @Test func upgradeLeavesOldPromptsInPlaceWithoutCopyingTheirContents() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "hasCompletedOnboarding")
        defaults.set(true, forKey: "showLiveTextPreview")
        defaults.set(Data(#"[{"title":"Mail","usesScreenContext":true},{"title":"Notes"}]"#.utf8),
                     forKey: "customPromptsV2")
        defaults.set("gemma4-e2b", forKey: "localModelSelectedID")
        defaults.set("appleScript", forKey: "pasteMethod")
        defaults.set(Data(#"[{"name":"USB"}]"#.utf8), forKey: "prioritizedDevices")
        DevUpgrade.begin(in: defaults, domain: suite)
        SetupProgress.registerDevDefaults(in: defaults)
        let changes = DevUpgrade.Summary(defaults)
        let snapshot = try #require(defaults.dictionary(forKey: DevUpgrade.snapshotKey))
        #expect(snapshot["customPromptsV2"] == nil)
        #expect(defaults.data(forKey: "customPromptsV2") != nil)
        #expect(!changes.personalNotes.contains { $0.contains("Mail") || $0.contains("Notes") })
        #expect(changes.hasPersonalChanges)
        #expect(changes.personalNotes.count == 3)
        #expect(changes.personalNotes.contains { $0.contains("microphone") })
        #expect(changes.personalNotes.contains { $0.contains("AppleScript") })
        #expect(changes.usedWriting)
        #expect(defaults.bool(forKey: "showLiveTextPreview"))
    }

    @Test func retiredCustomOutputExplainsRawWithoutRequiringGemma() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let oldPrompt = UUID().uuidString
        let english = DictationLanguage.english
        let swedish = try #require(DictationLanguage.named("sv-SE"))
        defaults.set(true, forKey: "hasCompletedOnboarding")
        defaults.set(oldPrompt, forKey: "selectedPromptId")
        defaults.set(true, forKey: "isAIEnhancementEnabled")
        DevUpgrade.begin(in: defaults, domain: suite)
        let summary = DevUpgrade.Summary(defaults)
        #expect(summary.personalNotes.contains { $0.contains("Original") })
        #expect(!summary.usedWriting)

        defaults.set([
            "selectedPromptByDictationLanguage": [english.id: oldPrompt, swedish.id: english.translationPromptID.uuidString],
            "startsEnhancedByDictationLanguage": [english.id: true, swedish.id: true]
        ], forKey: DevUpgrade.snapshotKey)
        let mixed = DevUpgrade.Summary(defaults)
        #expect(mixed.usedWriting)
        #expect(mixed.personalNotes.count == 1)

        defaults.set([
            "selectedPromptByDictationLanguage": [english.id: swedish.translationPromptID.uuidString],
            "SelectedLanguage": swedish.id, "selectedPromptId": oldPrompt,
            "isAIEnhancementEnabled": true
        ], forKey: DevUpgrade.snapshotKey)
        let partial = DevUpgrade.Summary(defaults)
        #expect(partial.personalNotes.contains { $0.contains("Original") })
        #expect(!partial.usedWriting)
    }

    @Test func compatibleAssignmentsMigrateOnceAndClearsWin() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = Shortcut.key(keyCode: UInt16(kVK_ANSI_P), modifierFlags: [.option, .command])
        let paste = RecommendedSettings.pasteLastEnhancementShortcut
        let pt = try #require(DictationLanguage.named("pt-PT"))
        let recording = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightControl), modifierFlags: .control)
        defaults.set(true, forKey: "hasCompletedOnboarding")
        defaults.set(try JSONEncoder().encode(key), forKey: ShortcutAction.dictationLanguage(pt.id).userDefaultsKey)
        defaults.set(try JSONEncoder().encode(paste), forKey: ShortcutAction.pasteLastEnhancement.userDefaultsKey)
        defaults.set(try JSONEncoder().encode(recording), forKey: ShortcutAction.primaryRecording.userDefaultsKey)
        defaults.set(true, forKey: ShortcutAction.toggleEnhancement.userDefaultsKey + "_cleared")
        DevUpgrade.begin(in: defaults, domain: suite)
        let store = DevShortcutSettings(defaults: defaults)
        store.configure([], languages: [.english, pt])
        DevUpgrade.migrateShortcuts(in: defaults, store: store)
        #expect(store.shortcut(for: .primaryRecording) == recording)
        #expect(store.shortcut(for: .pasteLastEnhancement) == paste)
        #expect(store.shortcut(for: .dictationLanguage(pt.id)) == key)
        #expect(store.shortcut(for: .toggleEnhancement) == nil)
        store.resetAll()
        DevUpgrade.migrateShortcuts(in: defaults, store: store)
        #expect(store.shortcut(for: .pasteLastEnhancement) == paste)
        #expect(defaults.data(forKey: ShortcutAction.pasteLastEnhancement.userDefaultsKey) != nil)
    }

    @Test func legacyRecordingAndOutputPairRespectsTheBuildDefaults() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let oldKey = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightCommand), modifierFlags: .command)
        let rightOption = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightOption), modifierFlags: .option)
        defaults.set(try JSONEncoder().encode(oldKey), forKey: ShortcutAction.primaryRecording.userDefaultsKey)
        defaults.set(try JSONEncoder().encode(rightOption), forKey: ShortcutAction.toggleEnhancement.userDefaultsKey)
        defaults.set("none", forKey: "secondaryRecordingShortcut")
        let store = DevShortcutSettings(defaults: defaults)
        #if LOCAL_BUILD
        let notes = store.importPreviousBindings(reservingRightCommand: true)
        #expect(notes.count == 2)
        #expect(!store.hasOverrides)
        #expect(store.shortcut(for: .primaryRecording) == rightOption)
        #expect(store.shortcut(for: .toggleEnhancement) == DevelopmentShortcuts.bindings[.toggleEnhancement])
        #endif
        // The beta can keep both compatible assignments.
        #expect(store.importPreviousBindings(reservingRightCommand: false).isEmpty)
        #expect(store.shortcut(for: .primaryRecording) == oldKey)
        #expect(store.shortcut(for: .toggleEnhancement) == rightOption)
    }

    @Test func upgradingKeepsAnExplicitlyClearedPasteShortcut() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: ShortcutAction.pasteLastEnhancement.userDefaultsKey + "_cleared")
        let store = DevShortcutSettings(defaults: defaults)
        #expect(store.importPreviousBindings(reservingRightCommand: false).isEmpty)
        #expect(DevShortcutSettings(defaults: defaults).shortcut(for: .pasteLastEnhancement) == nil)
        store.resetAll()
        #expect(store.shortcut(for: .pasteLastEnhancement) == RecommendedSettings.pasteLastEnhancementShortcut)
    }

    @Test func explicitClearsAndConflictsNeverStealDevKeys() throws {
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = DevShortcutSettings(defaults: defaults)
        let key = RecommendedSettings.pasteLastEnhancementShortcut
        // An older version could bind ⇧⌘R to another action before it became a default.
        defaults.set(try JSONEncoder().encode(key), forKey: ShortcutAction.retryLastTranscription.userDefaultsKey)
        #expect(store.importPreviousBindings(reservingRightCommand: true).isEmpty)
        #expect(store.shortcut(for: .pasteLastEnhancement) == nil)
        #expect(store.validationErrorForReset(.pasteLastEnhancement) != nil)
        let command = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightCommand), modifierFlags: .command)
        defaults.set(try JSONEncoder().encode(command), forKey: ShortcutAction.secondaryRecording.userDefaultsKey)
        defaults.set(true, forKey: ShortcutAction.primaryRecording.userDefaultsKey + "_cleared")
        defaults.set(try JSONEncoder().encode(key), forKey: ShortcutAction.pasteLastEnhancement.userDefaultsKey)
        let notes = store.importPreviousBindings(reservingRightCommand: true)
        #expect(notes.count == 2)
        #expect(store.shortcut(for: .primaryRecording) == nil)
        #expect(store.shortcut(for: .secondaryRecording) == nil)
        #expect(store.shortcut(for: .retryLastTranscription) == key)
        #expect(store.shortcut(for: .pasteLastEnhancement) == nil)
    }

    @Test func newBackupIsOpaqueToOldJSONReadersAndReadsOlderFiles() throws {
        let old = Data(#"{"version":"0.18.0","vocabularyWords":[{"word":"Siloquy"}]}"#.utf8)
        let previous = try DevSettingsArchive.decode(old)
        let data = try DevSettingsArchive.encode(previous)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(BackupFile.self, from: data) }
        let restored = try DevSettingsArchive.decode(data)
        #expect(restored.vocabularyWords?.first?.word == "Siloquy")
        let unknown = try PropertyListEncoder().encode(DevSettingsArchive(format: 99, settings: previous))
        #expect(throws: DevSettingsArchive.ArchiveError.self) { try DevSettingsArchive.decode(unknown) }
    }

    @Test func overlappingPastesRestoreOnlyTheMostRecentUserCopy() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        for interveningCopy in [false, true] {
            let chain = CursorPaster.Restoration()
            board.clearContents()
            board.setString("X", forType: .string)
            #expect(chain.prepare("A", on: board, id: "1"))
            if interveningCopy {
                board.clearContents()
                board.setString("Y", forType: .string)
            }
            #expect(chain.prepare("B", on: board, id: "2"))
            chain.restore(on: board, id: "1")
            #expect(board.string(forType: .string) == "B")
            chain.restore(on: board, id: "2")
            #expect(board.string(forType: .string) == (interveningCopy ? "Y" : "X"))
            #expect(board.string(forType: ClipboardManager.pasteSessionType) == nil)
            #expect(chain.prepare("C", on: board, id: "3"))
            board.clearContents()
            board.setString("new copy", forType: .string)
            chain.restore(on: board)
            #expect(board.string(forType: .string) == "new copy")
        }
    }

    @Test func pasteUsesTheCommandLayerWithoutChangingTheInputSource() throws {
        for (name, expected) in [("US", kVK_ANSI_V), ("Dvorak", kVK_ANSI_Period), ("DVORAK-QWERTYCMD", kVK_ANSI_V)] {
            let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout." + name]
            let matches = TISCreateInputSourceList(filter as CFDictionary, true).takeRetainedValue() as NSArray
            let item = try #require(matches.firstObject)
            let layout = item as! TISInputSource
            #expect(Shortcut.commandPasteKey(layout: layout) == UInt16(expected))
        }
    }
}
#endif
