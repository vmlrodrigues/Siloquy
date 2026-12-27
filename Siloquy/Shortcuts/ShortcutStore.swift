import Foundation
import Carbon.HIToolbox
import os

/// Right Command stays available to other dictation apps in Dev.
enum DevelopmentShortcuts {
    #if LOCAL_BUILD
    static let recording = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightOption), modifierFlags: .option)
    #else
    static let recording = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightCommand), modifierFlags: .command)
    #endif

    static let bindings: [ShortcutAction: Shortcut] = [
        .primaryRecording: recording,
        .pasteLastEnhancement: RecommendedSettings.pasteLastEnhancementShortcut,
        .toggleEnhancement: .modifierOnly(keyCode: UInt16(kVK_Option), modifierFlags: [.option])
    ]
    #if SILOQUY_REDESIGN
    static func usesRightCommand(_ shortcut: Shortcut) -> Bool {
        shortcut.matchesModifierEvent(keyCode: UInt16(kVK_RightCommand), modifierFlags: .command)
    }
    #endif
}

enum ShortcutStore {
    static let shortcutDidChange = Notification.Name("ShortcutStoreShortcutDidChange")

    /// Recorder defaults, indexed by the slot before filtering for language.
    static let promptShortcuts: [ShortcutAction: Shortcut] = {
        let keys = [
            kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
            kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9, kVK_ANSI_0
        ]
        var shortcuts: [ShortcutAction: Shortcut] = [:]
        for (index, keyCode) in keys.enumerated() {
            shortcuts[.miniRecorderPrompt(index)] = .key(keyCode: UInt16(keyCode), modifierFlags: [.command])
        }
        return shortcuts
    }()

    #if SILOQUY_REDESIGN
    static let devSettings = DevShortcutSettings(defaults: .standard) {
        // Changing one shortcut can also free up another prompt's default key.
        NotificationCenter.default.post(name: shortcutDidChange, object: nil)
    }

    static func configureDevPrompts(_ prompts: [CustomPrompt?], languages: [DictationLanguage]) {
        devSettings.configure(prompts, languages: languages)
    }

    static func menuDefault(for action: ShortcutAction) -> Shortcut? {
        switch action {
        case .copyLastTranscription: return .key(keyCode: UInt16(kVK_ANSI_C), modifierFlags: [.shift, .command])
        case .openHistoryWindow: return .key(keyCode: UInt16(kVK_ANSI_H), modifierFlags: [.shift, .command])
        default: return nil
        }
    }

    static func defaultShortcut(for action: ShortcutAction) -> Shortcut? { devSettings.defaultBindings[action] }
    static func hasOverride(for action: ShortcutAction) -> Bool { devSettings.hasOverride(for: action) }
    static var hasAnyDevOverrides: Bool { devSettings.hasOverrides }
    static func validationErrorForReset(_ action: ShortcutAction) -> ShortcutValidationError? {
        devSettings.validationErrorForReset(action)
    }
    static func resetShortcut(for action: ShortcutAction) { devSettings.resetShortcut(for: action) }
    static func resetDevShortcuts() { devSettings.resetAll() }
    #endif

    static func shortcut(for action: ShortcutAction) -> Shortcut? {
        #if SILOQUY_REDESIGN
        return devSettings.shortcut(for: action)
        #else
        guard action.isStored else {
            return nil
        }

        guard !isShortcutCleared(for: action) else {
            return nil
        }

        return rawShortcut(for: action)
        #endif
    }

    static func setShortcut(_ shortcut: Shortcut?, for action: ShortcutAction) {
        #if SILOQUY_REDESIGN
        devSettings.setShortcut(shortcut, for: action)
        #else
        guard action.isStored else {
            return
        }

        if let shortcut, ShortcutValidator.validationError(for: shortcut, action: action) != nil {
            return
        }

        if let shortcut,
           let data = try? JSONEncoder().encode(shortcut) {
            UserDefaults.standard.set(data, forKey: action.userDefaultsKey)
            UserDefaults.standard.removeObject(forKey: clearedUserDefaultsKey(for: action))
            ShortcutMigration.removeLegacyCustomRecordingShortcut(for: action)
            ShortcutMigration.removeLegacyKeyboardShortcut(for: action)
        } else {
            UserDefaults.standard.removeObject(forKey: action.userDefaultsKey)
            UserDefaults.standard.set(true, forKey: clearedUserDefaultsKey(for: action))
            ShortcutMigration.removeLegacyCustomRecordingShortcut(for: action)
            ShortcutMigration.removeLegacyKeyboardShortcut(for: action)
        }

        NotificationCenter.default.post(
            name: shortcutDidChange,
            object: action
        )
        #endif
    }

    static func shortcuts(for actions: [ShortcutAction]) -> [ShortcutAction: Shortcut] {
        actions.reduce(into: [:]) { result, action in
            if let shortcut = shortcut(for: action) {
                result[action] = shortcut
            }
        }
    }

    #if !SILOQUY_REDESIGN
    static func rawShortcut(for action: ShortcutAction) -> Shortcut? {
        UserDefaults.standard.data(forKey: action.userDefaultsKey)
            .flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) }
    }

    static func isShortcutCleared(for action: ShortcutAction) -> Bool {
        UserDefaults.standard.bool(forKey: clearedUserDefaultsKey(for: action))
    }

    private static func clearedUserDefaultsKey(for action: ShortcutAction) -> String {
        "\(action.userDefaultsKey)_cleared"
    }
    #endif
}

#if SILOQUY_REDESIGN
/// Persist only a user's choices. An explicit clear suppresses the default
/// even when an action moves to another slot. Menu defaults stay app-local.
final class DevShortcutSettings {
    private struct Override: Codable {
        let shortcut: Shortcut?
    }

    private let key = "DevShortcutOverrides"
    private let defaults: UserDefaults
    private let didChange: () -> Void
    private var overrides: [String: Override]
    private let retiredOverrides: [String: Override]
    private static let fixedActions = [ShortcutAction.primaryRecording, .secondaryRecording]
        + ShortcutAction.globalUtilityActions + ShortcutAction.miniRecorderStoredActions
    private static let supportedKeys: Set<String> = {
        var actions = fixedActions + [.writingPrompt(PredefinedPrompts.defaultPromptId)]
        for language in DictationLanguage.available {
            actions += [.dictationLanguage(language.id), .writingPrompt(language.translationPromptID)]
        }
        return Set(actions.map(\.storageName))
    }()
    private var actions = DevShortcutSettings.fixedActions
    private var dormantLanguage: ShortcutAction?
    private var promptNames: [ShortcutAction: String] = [:]
    private(set) var defaultBindings = DevelopmentShortcuts.bindings
    // Preferences are edited from Settings. Diagnostics can read a binding off-main.
    private let bindings = OSAllocatedUnfairLock(initialState: [ShortcutAction: Shortcut]())

    init(defaults: UserDefaults, didChange: @escaping () -> Void = {}) {
        self.defaults = defaults
        self.didChange = didChange
        let saved = defaults.data(forKey: key)
            .flatMap { try? JSONDecoder().decode([String: Override].self, from: $0) } ?? [:]
        // Keep older Dev bindings on disk for rollback. Retired actions must
        // never claim a key, even during the first import of other shortcuts.
        retiredOverrides = saved.filter { !Self.supportedKeys.contains($0.key) }
        overrides = saved.filter { Self.supportedKeys.contains($0.key) }
        #if !LOCAL_BUILD
        // Earlier betas recorded with Right Option and allowed another
        // action to own Right Command. Keep both assignments across the
        // default change, including when the other action is temporarily off.
        let primary = ShortcutAction.primaryRecording.storageName
        let previous = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightOption), modifierFlags: .option)
        let assigned = overrides.values.compactMap(\.shortcut)
        if overrides[primary] == nil,
           assigned.contains(where: DevelopmentShortcuts.usesRightCommand),
           !assigned.contains(where: { $0.matchesModifierEvent(keyCode: previous.keyCode, modifierFlags: .option) }) {
            overrides[primary] = Override(shortcut: previous)
            save()
        }
        #endif
        rebuildBindings()
    }

    func configure(_ slots: [CustomPrompt?], languages: [DictationLanguage]) {
        var names: [ShortcutAction: String] = [:]
        var inherited = DevelopmentShortcuts.bindings
        var updated = Self.fixedActions + languages.map { .dictationLanguage($0.id) }
        for (index, prompt) in slots.enumerated() {
            guard let prompt, PredefinedPrompts.isBuiltIn(prompt) else { continue }
            if let target = prompt.targetLanguage {
                guard languages.count > 1, languages.contains(where: { $0.id == target }) else { continue }
            }
            let action = ShortcutAction.writingPrompt(prompt.id)
            updated.append(action)
            names[action] = prompt.devActionTitle
            inherited[action] = ShortcutStore.promptShortcuts[.miniRecorderPrompt(index)]
        }
        promptNames = names
        guard updated != actions || inherited != defaultBindings else { return }
        actions = updated
        // The remaining language is hidden when there is nowhere to
        // switch. Keep its key for later without reserving it in Settings.
        dormantLanguage = languages.count == 1 ? .dictationLanguage(languages[0].id) : nil
        defaultBindings = inherited
        // Removing a language also frees its keys.
        let validKeys = Set(actions.map(\.storageName))
        let oldCount = overrides.count
        overrides = overrides.filter { validKeys.contains($0.key) }
        if overrides.count != oldCount { save() }
        rebuildBindings()
        didChange()
    }

    var hasOverrides: Bool { !overrides.isEmpty }

    // The release records with Right Command, so either Option key can switch
    // output. Dev normally records with Right Option. An explicit binding,
    // including one imported from 0.18, always takes precedence.
    var outputAlternate: Shortcut? {
        guard !hasOverride(for: .toggleEnhancement) else { return nil }
        let right = Shortcut.modifierOnly(keyCode: UInt16(kVK_RightOption), modifierFlags: .option)
        return bindings.withLock { active in
            guard active[.toggleEnhancement] != nil,
                  !active.values.contains(where: { $0.matchesModifierEvent(keyCode: right.keyCode, modifierFlags: .option) })
            else { return nil }
            return right
        }
    }

    /// Run once after the enabled languages and prompt slots are known.
    /// Read the old keys without writing back into v0.18's store.
    func importPreviousBindings(reservingRightCommand: Bool) -> [String] {
        var conflicts: [String] = []
        var imported = overrides
        for action in actions where !hasOverride(for: action) {
            let key = action.userDefaultsKey
            if defaults.bool(forKey: key + "_cleared") ||
                (action == .secondaryRecording && defaults.string(forKey: "secondaryRecordingShortcut") == "none") {
                if fallback(for: action) != nil {
                    imported[action.storageName] = Override(shortcut: nil)
                }
                continue
            }
            guard let data = defaults.data(forKey: key) else { continue }
            let label = promptNames[action] ?? action.displayName
            guard let shortcut = try? JSONDecoder().decode(Shortcut.self, from: data) else {
                conflicts.append("\(label) needs a new shortcut.")
                continue
            }
            if reservingRightCommand && DevelopmentShortcuts.usesRightCommand(shortcut) {
                conflicts.append("Dev keeps Right Command free for other apps.")
                continue
            }
            let duplicate = imported.values.contains { $0.shortcut?.conflicts(with: shortcut) == true }
            if duplicate || ShortcutValidator.keyValidationError(for: shortcut, action: action) != nil {
                conflicts.append("\(label) couldn’t use \(shortcut.instructionLabel).")
                continue
            }
            imported[action.storageName] = Override(shortcut: shortcut)
        }

        // Resolve menu keys after every explicit clear and reassignment. A
        // rejected reassignment can itself restore another menu default.
        var menus = actions.filter { ShortcutStore.menuDefault(for: $0) != nil }
        while let index = menus.firstIndex(where: { imported[$0.storageName] == nil }) {
            let menu = menus.remove(at: index)
            guard let key = ShortcutStore.menuDefault(for: menu),
                  let owner = actions.first(where: { !hasOverride(for: $0) &&
                      imported[$0.storageName]?.shortcut?.conflicts(with: key) == true
                  }) else { continue }
            imported.removeValue(forKey: owner.storageName)
            conflicts.append("\(promptNames[owner] ?? owner.displayName) couldn’t use \(key.instructionLabel).")
        }
        // Preserve the recorder's fallback if the previous recording key
        // failed either validation pass (including Dev's Right Command rule).
        if imported[ShortcutAction.primaryRecording.storageName] == nil,
           let record = defaultBindings[.primaryRecording] {
            for action in actions where !hasOverride(for: action) {
                if imported[action.storageName]?.shortcut?.matchesModifierEvent(
                    keyCode: record.keyCode, modifierFlags: record.modifierFlags
                ) == true {
                    imported.removeValue(forKey: action.storageName)
                    conflicts.append("\(record.instructionLabel) is already used for dictation.")
                }
            }
        }
        overrides = imported
        commit()
        return conflicts.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    func hasOverride(for action: ShortcutAction) -> Bool { overrides[action.storageName] != nil }
    func shortcut(for action: ShortcutAction) -> Shortcut? { bindings.withLock { $0[action] } }

    func validationError(for shortcut: Shortcut, action: ShortcutAction) -> ShortcutValidationError? {
        if let error = ShortcutValidator.keyValidationError(for: shortcut, action: action) { return error }
        for other in actions where other != action {
            let menuKey = hasOverride(for: other) ? nil : ShortcutStore.menuDefault(for: other)
            if let existing = self.shortcut(for: other) ?? menuKey, existing.conflicts(with: shortcut) {
                return .alreadyUsedBy(promptNames[other] ?? other.displayName)
            }
        }
        return nil
    }

    func validationErrorForReset(_ action: ShortcutAction) -> ShortcutValidationError? {
        guard let shortcut = fallback(for: action) else { return nil }
        return validationError(for: shortcut, action: action)
    }

    private func fallback(for action: ShortcutAction) -> Shortcut? {
        defaultBindings[action] ?? ShortcutStore.menuDefault(for: action)
    }

    private func releaseDormantKey(_ shortcut: Shortcut?) {
        guard let shortcut, let dormantLanguage,
              overrides[dormantLanguage.storageName]?.shortcut?.conflicts(with: shortcut) == true else { return }
        overrides.removeValue(forKey: dormantLanguage.storageName)
    }

    func setShortcut(_ shortcut: Shortcut?, for action: ShortcutAction) {
        guard actions.contains(action), action != dormantLanguage else { return }
        if let shortcut, validationError(for: shortcut, action: action) != nil { return }
        releaseDormantKey(shortcut)
        // Even an unnumbered prompt may acquire a default when moved up.
        if shortcut != nil || promptNames[action] != nil || fallback(for: action) != nil {
            overrides[action.storageName] = Override(shortcut: shortcut)
        } else {
            overrides.removeValue(forKey: action.storageName)
        }
        commit()
    }

    func resetShortcut(for action: ShortcutAction) {
        guard validationErrorForReset(action) == nil else { return }
        releaseDormantKey(fallback(for: action))
        overrides.removeValue(forKey: action.storageName)
        commit()
    }

    func resetAll() {
        overrides.removeAll()
        commit()
    }

    private func commit() {
        save()
        rebuildBindings()
        didChange()
    }

    private func save() {
        let saved = retiredOverrides.merging(overrides) { _, current in current }
        if saved.isEmpty {
            defaults.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(saved) {
            defaults.set(data, forKey: key)
        }
    }

    private func rebuildBindings() {
        var resolved: [ShortcutAction: Shortcut] = [:]
        for action in actions where action != dormantLanguage {
            resolved[action] = overrides[action.storageName]?.shortcut
        }
        // Explicit choices win if an inserted or reordered prompt would
        // otherwise claim a key the user has already assigned elsewhere.
        for (action, shortcut) in defaultBindings where !hasOverride(for: action) {
            if !resolved.values.contains(where: { $0.conflicts(with: shortcut) }) {
                resolved[action] = shortcut
            }
        }
        bindings.withLock { [resolved] in $0 = resolved }
    }
}
#endif
