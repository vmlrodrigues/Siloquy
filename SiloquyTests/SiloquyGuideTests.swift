#if SILOQUY_REDESIGN
import Foundation
import Testing
@testable import Siloquy

struct SiloquyGuideTests {
    @Test func setupPointsToTheCurrentStep() {
        #expect(SetupProgress.allCases.map(\.guide) == [.install, .permissions, .languages, .practice])
    }

    #if LOCAL_BUILD || SILOQUY_PRIVATE_BETA
    @Test func offlineGuideCoversEveryTopicAndShipsWithItsAssets() throws {
        let page = try #require(Bundle.main.url(forResource: "guide", withExtension: "html"))
        let html = try String(contentsOf: page, encoding: .utf8)
        let shortcuts = try #require(html.components(separatedBy: "id=\"shortcuts\"").dropFirst().first?
            .components(separatedBy: "</section>").first)
        for key in ["⌘1", "⌘2", "⌘3", "⌘4", "⌘0", "More shortcuts", "Dictation language"] {
            #expect(shortcuts.contains(key))
        }
        #expect(html.contains("Start using Siloquy"))
        #expect(shortcuts.contains("either Option key"))
        #expect(shortcuts.contains("Left Option"))
        #expect(html.contains("Override System Protections"))
        #expect(html.contains("Choose Apps"))
        #expect(html.contains("automatic paste off"))
        #expect(html.contains("doesn’t log what you type"))
        #expect(html.contains("Dock icon"))
        #expect(!html.contains("Try refinement"))
        for topic in SiloquyGuide.allCases {
            #expect(topic.url.isFileURL)
            #expect(topic.url.path == page.path)
            #expect(topic.url.fragment == topic.rawValue)
            #expect(html.contains("id=\"\(topic.rawValue)\""))
        }
        for asset in ["index.html", "site.css", "site.js", "siloquy.svg"] {
            #expect(FileManager.default.fileExists(atPath: page.deletingLastPathComponent().appendingPathComponent(asset).path))
        }
    }
    #endif
}
#endif
