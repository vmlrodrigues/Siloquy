#if SILOQUY_REDESIGN
import Foundation

/// The preview builds use the same pages as the website, even on an offline
/// Mac. Public builds can point to updated instructions after publication.
enum SiloquyGuide: String, CaseIterable {
    case install, permissions, languages, shortcuts
    case practice = "try-it"
    case writingTools = "writing-tools"

    var url: URL {
        #if LOCAL_BUILD || SILOQUY_PRIVATE_BETA
        let page = Bundle.main.url(forResource: "guide", withExtension: "html")
            ?? URL(string: "https://siloquy.jeunj.com/")!
        #else
        let page = URL(string: "https://siloquy.jeunj.com/guide.html")!
        #endif
        var parts = URLComponents(url: page, resolvingAgainstBaseURL: false)
        parts?.fragment = rawValue
        return parts?.url ?? page
    }
}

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
