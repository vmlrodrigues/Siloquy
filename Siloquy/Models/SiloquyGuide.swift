import Foundation

/// Keep instructions in sync with the installed version, including offline.
enum SiloquyGuide: String, CaseIterable {
    case use, setup, install, permissions, languages, shortcuts, help
    case practice = "try-it"
    case writingTools = "writing-tools"

    var url: URL {
        destination(offlinePage: Bundle.main.url(forResource: "guide", withExtension: "html"))
    }

    func destination(offlinePage: URL?) -> URL {
        let page = offlinePage ?? URL(string: "https://siloquy.jeunj.com/guide.html")!
        var parts = URLComponents(url: page, resolvingAgainstBaseURL: false)
        parts?.fragment = rawValue
        return parts?.url ?? page
    }
}

#if SILOQUY_REDESIGN
extension SetupProgress {
    var guide: SiloquyGuide {
        switch self {
        case .welcome: .install
        case .access: .permissions
        case .language: .languages
        case .practice: .practice
        }
    }
}
#endif
