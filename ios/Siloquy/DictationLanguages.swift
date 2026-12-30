import Foundation

/// Persist the same hints as earlier builds, including the Auto setting.
enum NanoLanguage: String, Codable, CaseIterable {
    case automatic = "auto"
    case arabic = "ar", chinese = "zh", dutch = "nl", english = "en"
    case french = "fr", german = "de", greek = "el", italian = "it"
    case japanese = "ja", korean = "ko", polish = "pl", portuguese = "pt"
    case spanish = "es", vietnamese = "vi"

    static let key = "nanoLanguage"
    static let recentKey = "recentNanoLanguages"

    static func preferred(in defaults: UserDefaults = .standard) -> Self {
        Self(rawValue: defaults.string(forKey: key) ?? "") ?? .automatic
    }

    var name: String {
        self == .automatic ? "Auto" : LanguageNames.english.localizedString(forLanguageCode: rawValue) ?? rawValue
    }
}

/// Store one BCP 47 string, as in earlier releases. The phone supplies the list
/// of choices. History must also decode when an installed language disappears.
struct SpeechLanguage: RawRepresentable, Codable, Identifiable, Hashable {
    let rawValue: String

    init?(rawValue: String) {
        guard rawValue.utf8.count <= 64,
              rawValue.wholeMatch(of: #/[A-Za-z]{2,3}(-[A-Za-z0-9]{1,8})*/#) != nil else { return nil }
        self.rawValue = rawValue
    }

    static let australian = Self(rawValue: "en-AU")!
    static let british = Self(rawValue: "en-GB")!
    static let american = Self(rawValue: "en-US")!
    static let portuguese = Self(rawValue: "pt-PT")!
    static let brazilian = Self(rawValue: "pt-BR")!
    static let key = "speechLanguage"
    static func preferred(in defaults: UserDefaults = .standard) -> Self {
        if let saved = defaults.string(forKey: key), let match = Self(rawValue: saved) { return match }
        return Locale.preferredLanguages.compactMap(Self.init(rawValue:)).first ?? .american
    }

    var id: String { rawValue }
    var name: String { LanguageNames.english.localizedString(forIdentifier: rawValue) ?? rawValue }
    var nanoHint: NanoLanguage {
        let code = Locale(identifier: rawValue).language.languageCode?.identifier ?? ""
        return NanoLanguage(rawValue: code) ?? .automatic
    }
}

struct LanguageNames {
    static let english = Locale(identifier: "en")
    let name: String
    let native: String?
    private let terms: [String]

    init(code: String, name: String) {
        self.name = name
        let local = Locale(identifier: code)
        let original = local.localizedString(forIdentifier: code)
        native = original?.caseInsensitiveCompare(name) == .orderedSame ? nil : original
        let base = local.language.languageCode?.identifier ?? code
        terms = [name, original, Locale.current.localizedString(forIdentifier: code), code].compactMap { $0 }
            + (Self.otherNames[base] ?? [])
    }

    private static let otherNames = [
        "zh": ["Mandarin", "普通话", "普通話", "国语", "國語"],
        "yue": ["Cantonese", "粤语", "粵語", "廣東話"],
        "bn": ["Bengali", "Bangla"], "nl": ["Dutch", "Nederlands"],
        "el": ["Greek", "Hellenic"], "fa": ["Persian", "Farsi"],
        "fil": ["Tagalog", "Filipino"], "nb": ["Norwegian", "Bokmål"]
    ]

    func matches(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || terms.contains { $0.localizedStandardContains(text) }
    }
}

enum DictationLanguage: Identifiable, Equatable {
    case nano(NanoLanguage)
    case apple(SpeechLanguage)

    var engine: SpeechEngine {
        switch self {
        case .nano: .nano
        case .apple: .apple
        }
    }

    var hint: NanoLanguage? {
        if case .nano(let hint) = self { return hint }
        return nil
    }

    /// Match the base language, keeping Apple-only locales (including yue) intact.
    static func route(_ region: SpeechLanguage) -> Self {
        if region.nanoHint != .automatic { return .nano(region.nanoHint) }
        return .apple(region)
    }

    static let legacyEngineKey = "trialEngine"
    private static let selectionKey = "trialDictationLanguage"
    static let recentKey = "recentDictationLanguages"

    static func preferred(in defaults: UserDefaults = .standard) -> Self {
        if let code = defaults.string(forKey: selectionKey) {
            if let hint = NanoLanguage(rawValue: code) { return .nano(hint) }
            if let region = SpeechLanguage(rawValue: code) { return route(region) }
        }
        // Read build 7 preferences synchronously. The shortcut can be the first
        // entry point after an upgrade, before Home or the picker has appeared.
        if defaults.string(forKey: legacyEngineKey) == SpeechEngine.apple.rawValue,
           let code = defaults.string(forKey: SpeechLanguage.key),
           let region = SpeechLanguage(rawValue: code) { return route(region) }
        return .nano(.preferred(in: defaults))
    }

    func store(in defaults: UserDefaults) {
        defaults.set(id, forKey: Self.selectionKey)
    }

    func recents(in defaults: UserDefaults) -> [String] {
        let saved = defaults.stringArray(forKey: Self.recentKey)
            ?? (defaults.stringArray(forKey: NanoLanguage.recentKey) ?? []).compactMap { NanoLanguage(rawValue: $0)?.rawValue }
        return updatingRecents(saved)
    }

    func updatingRecents(_ codes: [String]) -> [String] {
        var result = [String]()
        for code in [id] + codes where code != NanoLanguage.automatic.rawValue && !result.contains(code) {
            result.append(code)
            if result.count == 3 { break }
        }
        return result
    }

    var displayName: String { self == .nano(.automatic) ? "Auto-detect" : name }

    var recordingBadge: String {
        if self == .nano(.automatic) { return "Auto" }
        return String(id.prefix(while: { $0 != "-" })).uppercased()
    }

    var homeCaption: String {
        self == .nano(.automatic)
            ? "\(NanoLanguage.allCases.count - 1) languages · Includes the Action Button"
            : "Fixed for the microphone and Action Button"
    }

    var practiceInstruction: String {
        let sentence = self == .nano(.automatic)
            ? "say a short sentence in any of the \(NanoLanguage.allCases.count - 1) supported languages"
            : "say a short sentence in \(name)"
        return "Allow the shortcut to run if asked. Wait for the waveform, then \(sentence)."
    }

    var id: String {
        switch self {
        case .nano(let language): language.rawValue
        case .apple(let language): language.rawValue
        }
    }
    var name: String {
        switch self {
        case .nano(let language): language.name
        case .apple(let language): language.name
        }
    }
}

struct LanguageChoice: Identifiable {
    let language: DictationLanguage
    let names: LanguageNames
    let needsDownload: Bool
    private let aliases: [LanguageNames]
    var id: String { language.id }

    init(_ language: DictationLanguage, needsDownload: Bool = false, aliases: [LanguageNames] = []) {
        self.language = language
        self.aliases = aliases
        names = LanguageNames(code: language.id, name: language.name)
        self.needsDownload = needsDownload
    }

    func matches(_ search: String) -> Bool {
        names.matches(search) || aliases.contains { $0.matches(search) }
    }

    static func catalog(apple: [Self]) -> [Self] {
        var others = [Self]()
        var aliases = [String: [LanguageNames]]()
        for choice in apple {
            guard case .apple(let region) = choice.language else { continue }
            if case .nano(let hint) = DictationLanguage.route(region) {
                aliases[hint.rawValue, default: []].append(choice.names)
            } else {
                others.append(choice)
            }
        }
        let fixed = NanoLanguage.allCases.filter { $0 != .automatic }.map {
            Self(.nano($0), aliases: aliases[$0.rawValue] ?? [])
        }
        return fixed + others
    }

    static func apple(supported: [Locale], installed: [Locale]) -> [Self] {
        let ready = Set(installed.map { $0.identifier(.bcp47) })
        let unique = Set(supported.compactMap { SpeechLanguage(rawValue: $0.identifier(.bcp47)) })
        return unique.map { Self(.apple($0), needsDownload: !ready.contains($0.rawValue)) }
            .sorted { $0.names.name.localizedStandardCompare($1.names.name) == .orderedAscending }
    }
}
