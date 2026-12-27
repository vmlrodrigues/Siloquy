#if SILOQUY_REDESIGN
import Foundation
import Testing
@testable import Siloquy

struct SiloquyGuideTests {
    @Test func setupPointsToTheCurrentStep() {
        #expect(SetupProgress.allCases.map(\.guide) == [.install, .permissions, .languages, .practice])
    }

    @Test func offlineGuideCoversEveryTopicAndShipsWithItsAssets() throws {
        let page = try #require(Bundle.main.url(forResource: "guide", withExtension: "html"))
        let html = try String(contentsOf: page, encoding: .utf8)
        let shortcuts = try #require(html.components(separatedBy: "id=\"shortcuts\"").dropFirst().first?
            .components(separatedBy: "</section>").first)
        for key in ["⇧⌘R", "⇧⌘C", "⇧⌘H", "⌘1", "⌘2", "⌘3", "⌘4", "⌘0", "More shortcuts", "Dictation language"] {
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
        let writing = try #require(html.components(separatedBy: "id=\"writing-tools\"").dropFirst().first?
            .components(separatedBy: "</section>").first)
        #expect(writing.contains("Settings → About Siloquy → Parakeet and Gemma revisions"))
        #expect(writing.contains("Revision unavailable"))
        #expect(writing.contains("Needs repair"))
        #expect(writing.contains("If you see <strong>Check again</strong>"))
        #expect(writing.contains("without downloading anything"))
        #expect(writing.contains("<strong>Retry</strong> starts a new download"))
        #expect(!html.contains("Try refinement"))
        for topic in SiloquyGuide.allCases {
            #expect(topic.url.isFileURL)
            #expect(topic.url.path == page.path)
            #expect(topic.url.fragment == topic.rawValue)
            #expect(html.contains("id=\"\(topic.rawValue)\""))
        }
        for asset in ["index.html", "dictate-to-ai.html", "site.css", "site.js", "siloquy.svg"] {
            #expect(FileManager.default.fileExists(atPath: page.deletingLastPathComponent().appendingPathComponent(asset).path))
        }
    }

    @Test func missingOfflineGuideLinksDirectlyToTheSameWebTopics() {
        for topic in SiloquyGuide.allCases {
            let web = topic.destination(offlinePage: nil)
            #expect(web.absoluteString == "https://siloquy.jeunj.com/guide.html#\(topic.rawValue)")
        }
    }

    @Test func supportLinksMatchTheContactButton() throws {
        let mail = try #require(EmailSupport.generateSupportEmailURL())
        #expect(mail.scheme == "mailto")
        #expect(mail.path == "siloquy@jeunj.com")
        let query = try #require(URLComponents(url: mail, resolvingAgainstBaseURL: false)?.queryItems)
        let body = try #require(query.first { $0.name == "body" }?.value)
        #expect(query.first { $0.name == "subject" }?.value == "Siloquy Support Request")
        #expect(mail.fragment == nil)
        #expect(body == EmailSupport.generateSupportEmailBody())
        let version = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let build = try #require(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String)
        let app = build == version ? "Siloquy \(version)" : "Siloquy \(version) (build \(build))"
        // Keep diagnostics opt-in. A new field in the draft requires a deliberate review.
        #expect(body.split(whereSeparator: \.isNewline).map(String.init) == [
            app, "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Troubleshooting", "https://siloquy.jeunj.com/guide.html#help"
        ])
        for name in ["index", "guide"] {
            let page = try #require(Bundle.main.url(forResource: name, withExtension: "html"))
            let html = try String(contentsOf: page, encoding: .utf8)
            #expect(html.contains("href=\"mailto:\(mail.path)\""))
        }
    }

    @Test @MainActor func contactOpensOneDraftWithoutShowingRecovery() async {
        var attempts = [URL]()
        await EmailSupport.compose(using: { attempts.append($0) }, onFailure: { _ in
            Issue.record("A successful handoff should not show an alert")
        })
        #expect(attempts.count == 1)
        #expect(attempts.first == EmailSupport.generateSupportEmailURL())
    }

    @Test @MainActor func contactShowsTheSupportAddressIfMailCannotLaunch() async {
        var addresses = [String]()
        await EmailSupport.compose(using: { _ in
            throw NSError(domain: NSOSStatusErrorDomain, code: -10814) // kLSApplicationNotFoundErr
        }, onFailure: { addresses.append($0) })
        #expect(addresses == ["siloquy@jeunj.com"])
    }

    @Test @MainActor func cancellingContactDoesNotRetryOrShowAnError() async {
        for error: Error in [CancellationError(), CocoaError(.userCancelled),
                             NSError(domain: NSOSStatusErrorDomain, code: -128)] {
            var attempts = 0
            await EmailSupport.compose(using: { _ in attempts += 1; throw error }, onFailure: { _ in
                Issue.record("Cancellation should be silent")
            })
            #expect(attempts == 1)
        }
    }

    @Test func everydayGuideLeadsWithShortcutsAndExplainsDefaultPaste() throws {
        let home = try #require(Bundle.main.url(forResource: "index", withExtension: "html"))
        let landing = try String(contentsOf: home, encoding: .utf8)
        let guide = try String(contentsOf: home.deletingLastPathComponent().appendingPathComponent("guide.html"), encoding: .utf8)
        let shortcuts = try #require(guide.range(of: "id=\"shortcuts\""))
        let setup = try #require(guide.range(of: "id=\"setup\""))
        #expect(shortcuts.lowerBound < setup.lowerBound)
        for topic in ["setup", "paste-last", "shortcuts", "writing-tools"] {
            #expect(landing.contains("href=\"guide.html#\(topic)\""))
            #expect(guide.contains("id=\"\(topic)\""))
        }
        let paste = try #require(guide.components(separatedBy: "id=\"paste-last\"").dropFirst().first?
            .components(separatedBy: "</section>").first)
        #expect(paste.contains(ShortcutAction.pasteLastEnhancement.displayName))
        #expect(paste.contains(RecommendedSettings.pasteLastEnhancementShortcut.instructionLabel))
        #expect(DevelopmentShortcuts.bindings[.pasteLastEnhancement] == RecommendedSettings.pasteLastEnhancementShortcut)
        #expect(paste.contains("by default"))
        #expect(!landing.contains("Assign once"))
        #expect(!guide.contains("Assign this shortcut first"))
        #expect(guide.contains("href=\"dictate-to-ai.html\""))
    }
}
#endif
