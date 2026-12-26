import Foundation

enum BackupCategory: String, CaseIterable, Hashable {
    case general
    #if !SILOQUY_REDESIGN
    case prompts
    #endif
    case dictionary
    #if !SILOQUY_REDESIGN
    case customModels
    #endif

    var title: String {
        switch self {
        case .general:
            return "General Settings"
        #if !SILOQUY_REDESIGN
        case .prompts:
            return "Custom Prompts"
        #endif
        case .dictionary:
            return "Dictionary"
        #if !SILOQUY_REDESIGN
        case .customModels:
            return "Custom Model Definitions"
        #endif
        }
    }
}

struct CustomModelBackup: Codable {
    let id: UUID
    let name: String
    let displayName: String
    let description: String
    let apiEndpoint: String
    let modelName: String
    let isMultilingualModel: Bool
    let supportedLanguages: [String: String]
    let apiKey: String?

    init(model: CustomCloudModel) {
        self.id = model.id
        self.name = model.name
        self.displayName = model.displayName
        self.description = model.description
        self.apiEndpoint = model.apiEndpoint
        self.modelName = model.modelName
        self.isMultilingualModel = model.isMultilingualModel
        self.supportedLanguages = model.supportedLanguages
        self.apiKey = nil
    }

    #if !SILOQUY_REDESIGN
    func makeModel() -> CustomCloudModel {
        let model = CustomCloudModel(
            id: id,
            name: name,
            displayName: displayName,
            description: description,
            apiEndpoint: apiEndpoint.trimmingCharacters(in: .whitespacesAndNewlines),
            modelName: modelName.trimmingCharacters(in: .whitespacesAndNewlines),
            isMultilingual: isMultilingualModel,
            supportedLanguages: supportedLanguages
        )

        if let apiKey, !apiKey.isEmpty {
            APIKeyManager.shared.saveCustomModelAPIKey(apiKey, forModelId: id)
        }

        return model
    }
    #endif
}

struct GeneralBackup: Codable {
    // Omit machine-specific settings from both sides of the Dev file format.
    // This also protects older versions that still restore deletion rules.
    #if !SILOQUY_REDESIGN
    let primaryRecordingShortcut: ShortcutBackup?
    let secondaryRecordingShortcut: ShortcutBackup?
    let pasteLastTranscriptionShortcut: ShortcutBackup?
    let pasteLastEnhancementShortcut: ShortcutBackup?
    let retryLastTranscriptionShortcut: ShortcutBackup?
    let cancelRecorderShortcut: ShortcutBackup?
    let openHistoryWindowShortcut: ShortcutBackup?
    let quickAddToDictionaryShortcut: ShortcutBackup?
    let toggleEnhancementShortcut: ShortcutBackup?
    let primaryRecordingShortcutRawValue: String?
    let secondaryRecordingShortcutRawValue: String?
    let primaryRecordingShortcutModeRawValue: String?
    let secondaryRecordingShortcutModeRawValue: String?
    let isMiddleClickToggleEnabled: Bool?
    let middleClickActivationDelay: Int?
    let launchAtLoginEnabled: Bool?
    #endif
    let isMenuBarOnly: Bool?
    let recorderType: String?
    #if !SILOQUY_REDESIGN
    let isTranscriptionCleanupEnabled: Bool?
    let transcriptionRetentionMinutes: Int?
    let isAudioCleanupEnabled: Bool?
    let audioRetentionPeriod: Int?
    #endif

    let isSoundFeedbackEnabled: Bool?
    let isSystemMuteEnabled: Bool?
    #if !SILOQUY_REDESIGN
    let isPauseMediaEnabled: Bool?
    let audioResumptionDelay: Double?
    #endif
    let isTextFormattingEnabled: Bool?
    let punctuationCleanupMode: PunctuationCleanupMode?
    let removePunctuation: Bool?
    let lowercaseTranscription: Bool?
    #if !SILOQUY_REDESIGN
    let isExperimentalFeaturesEnabled: Bool?
    #endif
    let restoreClipboardAfterPaste: Bool?
    let clipboardRestoreDelay: Double?
}

struct WordBackup: Codable {
    let word: String

    init(word: String) {
        self.word = word
    }
}

struct BackupFile: Codable {
    let version: String
    #if SILOQUY_REDESIGN
    let hasLegacyPrompts: Bool
    private enum LegacyKeys: String, CodingKey { case customPrompts }
    #else
    let customPrompts: [CustomPrompt]
    #endif
    let vocabularyWords: [WordBackup]?
    let wordReplacements: [String: String]?
    let generalSettings: GeneralBackup?
    let customCloudModels: [CustomModelBackup]?

    private enum CodingKeys: String, CodingKey {
        case version, vocabularyWords, wordReplacements, generalSettings, customCloudModels
        #if !SILOQUY_REDESIGN
        case customPrompts
        #endif
    }

    #if SILOQUY_REDESIGN
    init(version: String, vocabularyWords: [WordBackup]?, wordReplacements: [String: String]?, generalSettings: GeneralBackup?) {
        self.version = version
        self.vocabularyWords = vocabularyWords
        self.wordReplacements = wordReplacements
        self.generalSettings = generalSettings
        self.hasLegacyPrompts = false
        self.customCloudModels = nil
    }
    #else
    init(version: String, customPrompts: [CustomPrompt], vocabularyWords: [WordBackup]?, wordReplacements: [String: String]?, generalSettings: GeneralBackup?, customCloudModels: [CustomModelBackup]?) {
        self.version = version
        self.customPrompts = customPrompts
        self.vocabularyWords = vocabularyWords
        self.wordReplacements = wordReplacements
        self.generalSettings = generalSettings
        self.customCloudModels = customCloudModels
    }
    #endif

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(String.self, forKey: .version) ?? "0.0.0"
        vocabularyWords = try container.decodeIfPresent([WordBackup].self, forKey: .vocabularyWords)
        wordReplacements = try container.decodeIfPresent([String: String].self, forKey: .wordReplacements)
        generalSettings = try container.decodeIfPresent(GeneralBackup.self, forKey: .generalSettings)
        #if SILOQUY_REDESIGN
        // A preview can warn about skipped prompts without decoding their
        // contents or carrying them into the next backup.
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        hasLegacyPrompts = (try? legacy.nestedUnkeyedContainer(forKey: .customPrompts))?.isAtEnd == false
        // Ignore legacy endpoints and credentials without even decoding them.
        customCloudModels = nil
        #else
        customPrompts = try container.decodeIfPresent([CustomPrompt].self, forKey: .customPrompts) ?? []
        customCloudModels = try container.decodeIfPresent([CustomModelBackup].self, forKey: .customCloudModels)
        #endif
    }
}

#if SILOQUY_REDESIGN
/// The v0.18 JSON decoder accepts even an empty object as a full backup.
/// A binary plist envelope makes old imports fail before they can change anything.
struct DevSettingsArchive: Codable {
    let format: Int
    let settings: BackupFile

    static func encode(_ settings: BackupFile) throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(Self(format: 1, settings: settings))
    }

    static func decode(_ data: Data) throws -> BackupFile {
        guard data.starts(with: "bplist".utf8) else {
            return try JSONDecoder().decode(BackupFile.self, from: data)
        }
        let archive = try PropertyListDecoder().decode(Self.self, from: data)
        guard archive.format == 1 else { throw ArchiveError.unsupported }
        return archive.settings
    }

    enum ArchiveError: LocalizedError {
        case unsupported
        var errorDescription: String? { "This backup needs a newer version of Siloquy." }
    }
}

extension GeneralBackup {
    /// Match the settings Dev actually restores. A backup containing just
    /// production shortcuts or retention settings has no applicable preferences.
    var hasDevSettings: Bool {
        isMenuBarOnly != nil || recorderType != nil || isSoundFeedbackEnabled != nil ||
        isSystemMuteEnabled != nil || isTextFormattingEnabled != nil ||
        punctuationCleanupMode != nil || removePunctuation != nil ||
        lowercaseTranscription != nil || restoreClipboardAfterPaste != nil ||
        clipboardRestoreDelay != nil
    }
}

struct DevBackupPreview {
    private let hasLegacyPrompts: Bool
    let categories: Set<BackupCategory>

    init(_ backup: BackupFile) {
        hasLegacyPrompts = backup.hasLegacyPrompts
        var available = Set<BackupCategory>()
        if backup.generalSettings?.hasDevSettings == true { available.insert(.general) }
        if backup.vocabularyWords?.isEmpty == false || backup.wordReplacements?.isEmpty == false {
            available.insert(.dictionary)
        }
        self.categories = available
    }

    var summary: String {
        var lines: [String] = []
        if hasLegacyPrompts {
            lines.append("Siloquy no longer imports custom prompts.")
        }
        if categories.isEmpty {
            lines.append("No dictionary entries or supported preferences were found. Nothing changed.")
        }
        if categories.contains(.dictionary) {
            lines.append("Dictionary · Add new words and replacements. Keep existing entries.")
        }
        if categories.contains(.general) {
            lines.append("Preferences · Apply supported settings. Keep this Mac’s shortcuts, login and deletion rules.")
        }
        return lines.joined(separator: "\n\n")
    }
}
#endif
