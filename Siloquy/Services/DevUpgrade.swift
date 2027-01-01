#if SILOQUY_REDESIGN
import Foundation

/// This migration only reads the current app's own preferences. Older releases
/// and a development build can run side by side without sharing their keys.
enum DevUpgrade {
    static let snapshotKey = "DevUpgrade.v1.previousSettings"
    private static let initialized = "DevUpgrade.v1.initialized"
    private static let acknowledged = "DevUpgrade.v1.acknowledged"
    private static let keyConflicts = "DevUpgrade.v1.shortcutConflicts"
    private static let recordingConflict = "DevUpgrade.v1.recordingConflict"
    private static let savedInputMode = "DevUpgrade.v1.microphoneMode"
    private static let rollbackReentry = "Siloquy.rollback.reentry"
    private static let outputChoices = "DevUpgrade.v1.outputChoices"

    // 0.18.1 rewrites the prompt map but knows nothing about per-language
    // switches. Keep each explicit Home choice together across that rewrite.
    // A temporary change in the recorder must never enter this map.
    static func rememberOutput(for language: DictationLanguage, prompt: UUID?, enabled: Bool,
                               in defaults: UserDefaults) {
        var choices = defaults.dictionary(forKey: outputChoices) ?? [:]
        choices[language.id] = [
            "prompt": (prompt ?? PredefinedPrompts.defaultPromptId).uuidString,
            "enabled": enabled
        ] as [String: Any]
        defaults.set(choices, forKey: outputChoices)
    }

    private static func restoreOutputsAfterRollback(in defaults: UserDefaults) {
        guard defaults.bool(forKey: rollbackReentry) else { return }
        var prompts = defaults.dictionary(forKey: "selectedPromptByDictationLanguage") as? [String: String] ?? [:]
        // Older betas left unpaired switches. Fall back to the restored legacy
        // settings for those languages, just as on the original upgrade.
        var starts: [String: Bool] = [:]
        for (language, value) in defaults.dictionary(forKey: outputChoices) ?? [:] {
            guard let source = DictationLanguage.named(language),
                  let choice = value as? [String: Any],
                  let enabled = choice["enabled"] as? Bool,
                  let prompt = (choice["prompt"] as? String).flatMap(UUID.init(uuidString:)),
                  PredefinedPrompts.isBuiltIn(prompt), prompt != source.translationPromptID else { continue }
            prompts[language] = prompt.uuidString
            starts[language] = enabled
        }
        defaults.set(prompts, forKey: "selectedPromptByDictationLanguage")
        defaults.set(starts, forKey: "startsEnhancedByDictationLanguage")
        defaults.removeObject(forKey: rollbackReentry)
    }

    static func isReturning(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: "hasCompletedOnboarding") || defaults.bool(forKey: SetupProgress.completionKey)
    }

    static func isLegacyProfile(_ defaults: UserDefaults) -> Bool {
        guard defaults.bool(forKey: "hasCompletedOnboarding") else { return false }
        #if LOCAL_BUILD
        return defaults.object(forKey: SetupProgress.completionKey) == nil
        #else
        return !defaults.bool(forKey: initialized)
        #endif
    }

    static func begin(in defaults: UserDefaults, domain: String) {
        guard !defaults.bool(forKey: initialized) else { return }
        // Read persisted choices only. AppDefaults has already registered the
        // 0.18 fallbacks, which still apply to users who skipped recommendations.
        let saved = defaults.persistentDomain(forName: domain) ?? [:]
        if isReturning(defaults) {
            if defaults.object(forKey: snapshotKey) == nil {
                // Only preferences at risk of being rewritten. Never clone the
                // full defaults domain (which can contain secrets), audio or text history.
                let keys: Set<String> = [
                    "dictationLanguagesEnabled", "dictationLanguageModels", "dictationLanguageCurrent",
                    "CurrentTranscriptionModel", "SelectedLanguage", "selectedPromptByDictationLanguage",
                    "startsEnhancedByDictationLanguage", "selectedPromptId", "isAIEnhancementEnabled",
                    "resetEnhancementPerDictation", "showLiveTextPreview",
                    "primaryRecordingShortcutMode", "secondaryRecordingShortcutMode", "DevShortcutOverrides",
                    "isMiddleClickToggleEnabled",
                    "localModelSelectedID", "selectedAIProvider", "pasteMethod", "useAppleScriptPaste",
                    "primaryRecordingShortcut", "secondaryRecordingShortcut"
                ]
                let snapshot = saved.filter {
                    keys.contains($0.key) || $0.key.hasPrefix("Shortcut_")
                }
                defaults.set(snapshot, forKey: snapshotKey)
                if let data = saved["prioritizedDevices"] as? Data,
                   let list = try? JSONSerialization.jsonObject(with: data) as? [Any], !list.isEmpty {
                    defaults.set(true, forKey: "DevUpgrade.v1.hadMicrophoneList")
                }
                // Store only the kind of input, never hardware names or UIDs.
                let mode = defaults.audioInputModeRawValue.flatMap(AudioInputMode.init(rawValue:))
                let priorities = defaults.prioritizedDevicesData.flatMap {
                    try? JSONDecoder().decode([PrioritizedDevice].self, from: $0)
                } ?? []
                let choice = DevMicrophoneChoice.restored(mode: mode ?? .systemDefault,
                                                          uid: defaults.selectedAudioDeviceUID, priorities: priorities)
                if choice != .followSystem { defaults.set(mode?.rawValue, forKey: savedInputMode) }
            }
            if isLegacyProfile(defaults) {
                // The effective old default was off. Persist it before the new
                // registration so it stays off on the second launch too.
                defaults.set(saved["showLiveTextPreview"] as? Bool ?? false, forKey: "showLiveTextPreview")
                defaults.set(true, forKey: SetupProgress.completionKey)
            }
        } else {
            // Seed the remaining recording recommendations once, before the
            // menu and recorder managers read their initial values. A replay
            // or an interrupted older setup must keep its previous defaults.
            if !defaults.bool(forKey: "onboardingStarted"), saved[SetupProgress.stepKey] == nil {
                if saved["RecorderType"] == nil { defaults.set("notch", forKey: "RecorderType") }
                if saved["IsMenuBarOnly"] == nil { defaults.set(true, forKey: "IsMenuBarOnly") }
                if saved["IsTextFormattingEnabled"] == nil { defaults.set(false, forKey: "IsTextFormattingEnabled") }
            }
            // A fresh install, including an unfinished setup, has no upgrade.
            acknowledge(in: defaults)
            defaults.set([String](), forKey: keyConflicts)
        }
        // Snapshot the legacy settings first so the next rollback can restore
        // any changes made while running 0.18.1.
        restoreOutputsAfterRollback(in: defaults)
        defaults.set(true, forKey: initialized)
    }

    static func migrateShortcuts(in defaults: UserDefaults, store: DevShortcutSettings) {
        guard defaults.object(forKey: keyConflicts) == nil else { return }
        #if LOCAL_BUILD
        let reserve = true
        #else
        let reserve = false
        #endif
        let notes = store.importPreviousBindings(reservingRightCommand: reserve)
        // A deliberate clear or Dev's reserved Right Command is not a failed migration.
        if !notes.isEmpty, !store.hasOverride(for: .primaryRecording),
           let data = defaults.data(forKey: ShortcutAction.primaryRecording.userDefaultsKey) {
            let key = try? JSONDecoder().decode(Shortcut.self, from: data)
            let reserved = reserve && key.map(DevelopmentShortcuts.usesRightCommand) == true
            defaults.set(!reserved, forKey: recordingConflict)
        }
        defaults.set(notes, forKey: keyConflicts)
    }

    static func shouldPresent(in defaults: UserDefaults) -> Bool {
        defaults.bool(forKey: initialized) && !defaults.bool(forKey: acknowledged)
    }

    static func acknowledge(in defaults: UserDefaults) {
        defaults.set(true, forKey: acknowledged)
    }

    /// Older versions could keep a global action when the current language
    /// had no entry. Retire that custom choice without copying a translation
    /// from a different language or overwriting an explicit preference.
    static func previousSelections(_ map: [String: String], current: String, selected: UUID?) -> [String: String] {
        guard map[current] == nil, let selected else { return map }
        let custom = !PredefinedPrompts.isBuiltIn(selected) && !PredefinedPrompts.isRetired(selected)
        guard map.isEmpty || custom else { return map }
        var selections = map
        selections[current] = selected.uuidString
        return selections
    }

    enum NextStep: Equatable {
        case speech, languages, translation, microphone, shortcut
    }

    struct Summary {
        let shortcutNotes: [String]
        let personalNotes: [String]
        let usedWriting: Bool
        private let needsRecordingShortcut: Bool

        /// Original is a starting preference. Someone who chose it can still
        /// switch to refinement or translation for an individual dictation.
        enum WritingSetup {
            case optional, restore
        }

        @MainActor
        func writingSetup(for gemma: GemmaService, startsEnhanced: Bool) -> WritingSetup? {
            guard gemma.needsSetup else { return nil }
            if usedWriting || startsEnhanced { return .restore }
            return gemma.isModelDownloaded ? nil : .optional
        }

        /// Only the user's active workflow can take priority over dismissal.
        /// Replaying the summary must not turn old notices into new conflicts.
        func nextStep(speechReady: Bool, canPrepareSpeech: Bool, translationNeedsSetup: Bool,
                      microphoneUnavailable: Bool, hasRecordingOverride: Bool) -> NextStep? {
            if !speechReady { return canPrepareSpeech ? .speech : .languages }
            if microphoneUnavailable { return .microphone }
            if translationNeedsSetup { return .translation }
            if needsRecordingShortcut && !hasRecordingOverride { return .shortcut }
            return nil
        }

        var hasPersonalChanges: Bool {
            !shortcutNotes.isEmpty || !personalNotes.isEmpty
        }

        /// Keep a single key change beside its action on the overview.
        /// Downloads and longer lists get their own space.
        func inlineShortcutNote(needsSetup: Bool) -> String? {
            guard !needsSetup, shortcutNotes.count == 1, personalNotes.isEmpty
            else { return nil }
            return shortcutNotes.first
        }

        init(_ defaults: UserDefaults) {
            let previous = defaults.dictionary(forKey: snapshotKey) ?? [:]
            needsRecordingShortcut = shouldPresent(in: defaults) && defaults.bool(forKey: recordingConflict)
            let notes = defaults.stringArray(forKey: keyConflicts) ?? []
            // Older Dev builds saved the whole message, including a menu label.
            shortcutNotes = notes.map { note in
                note.hasSuffix(" leaves Right Command free in Dev.")
                    ? "Dev keeps Right Command free for other apps." : note
            }
            var changes: [String] = []
            if let data = defaults.data(forKey: "powerModeConfigurationsV2"),
               let configurations = try? JSONSerialization.jsonObject(with: data) as? [Any], !configurations.isEmpty {
                changes.append("Your Power Mode rules no longer run, including any that sent text automatically.")
            }
            // Only IDs are needed. Never include prompt text or titles in upgrade notes.
            let current = (DictationLanguage.named(previous["dictationLanguageCurrent"] as? String ?? "")
                ?? DictationLanguage.named(previous["SelectedLanguage"] as? String ?? "")
                ?? .english).id
            let selections = DevUpgrade.previousSelections(
                previous["selectedPromptByDictationLanguage"] as? [String: String] ?? [:],
                current: current, selected: (previous["selectedPromptId"] as? String).flatMap(UUID.init(uuidString:))
            )
            let ids = selections.compactMapValues(UUID.init(uuidString:))
            if ids.values.contains(PredefinedPrompts.assistantPromptId) {
                changes.append("Your saved Assistant choice changed to Refine wording. You can change it on Home.")
            }
            let custom = ids.filter { !PredefinedPrompts.isBuiltIn($0.value) && !PredefinedPrompts.isRetired($0.value) }
            if !custom.isEmpty {
                changes.append("Languages that used a custom prompt now use Original. You can choose a different output on Home.")
            }
            let input = defaults.string(forKey: savedInputMode).flatMap(AudioInputMode.init(rawValue:))
            if input == .custom {
                changes.append("Dictation waits for your chosen microphone if it disconnects. To switch automatically, choose Follow macOS in Settings → Recording and microphone.")
            } else if input == .prioritized {
                changes.append("Your microphone priority list keeps its saved order. If none are connected, dictation waits. To use another input, choose Follow macOS in Settings → Recording and microphone.")
            } else if defaults.bool(forKey: "DevUpgrade.v1.hadMicrophoneList") {
                changes.append("You can still use your saved microphone priority list, but you can’t edit its order here.")
            }
            let pasteMethod = previous["pasteMethod"] as? String
            if pasteMethod == "appleScript" || (pasteMethod == nil && previous["useAppleScriptPaste"] as? Bool == true) {
                changes.append("Automatic paste now uses ⌘V instead of AppleScript.")
            }
            let provider = previous["selectedAIProvider"] as? String
            let otherProvider = provider.map { $0 != AIProvider.gemmaLocal.rawValue } ?? false
            let otherModel = (previous["localModelSelectedID"] as? String).map { $0 != GemmaService.e4b.id } ?? false
            if otherProvider, let provider, !provider.isEmpty {
                changes.append("Gemma 4 E4B replaces \(provider) for writing on this Mac.")
            } else if otherModel {
                changes.append("Your writing model changed to Gemma 4 E4B.")
            }
            personalNotes = changes
            let starts = previous["startsEnhancedByDictationLanguage"] as? [String: Bool] ?? [:]
            let wasEnabled = previous["isAIEnhancementEnabled"] as? Bool == true &&
                previous["resetEnhancementPerDictation"] as? Bool != true
            usedWriting = starts.contains { $0.value && custom[$0.key] == nil }
                || (custom[current] == nil && (starts[current] ?? wasEnabled))
                || (custom.isEmpty && (otherProvider || otherModel))
        }
    }
}
#endif
