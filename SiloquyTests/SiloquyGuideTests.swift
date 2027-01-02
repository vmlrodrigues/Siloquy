#if SILOQUY_REDESIGN
import Foundation
import SwiftUI
import Testing
@testable import Siloquy

// Website fixtures belong to the test target only.
private final class GuideFixture {}

struct SiloquyGuideTests {
    private var pages: Bundle { Bundle(for: GuideFixture.self) }

    @Test(arguments: [SiloquyGuide.writingTools, .bluetoothMic])
    @MainActor func settingsGuideLinksOpenTheRelevantTopic(topic: SiloquyGuide) async throws {
        let f = try GemmaUpdateTests.Fixture()
        defer { f.cleanUp() }
        var requests: [SiloquyGuide] = []
        var frame: CGRect?
        let view = Form {
            if topic == .bluetoothMic {
                Section("Recording") {
                    MicrophoneSetting(openGuide: { requests.append($0) }) {
                        Picker("Microphone", selection: .constant(0)) {
                            Text("Follow macOS · MacBook Pro Microphone").tag(0)
                            Text("AirPods Pro").tag(1)
                        }
                        .disabled(true)
                    }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
                    Toggle("Play dictation sounds", isOn: .constant(false))
                }
            } else {
                Section("Offline writing") {
                    DevGemmaStatus(gemma: f.service)
                    WritingToolsGuideButton { requests.append($0) }
                        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
                }
            }
        }.formStyle(.grouped)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: topic == .bluetoothMic ? 550 : 900, height: 510),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: view)
        window.contentView = host
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        repeat {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        } while frame == nil && ContinuousClock.now < deadline
        let bounds = try #require(frame)
        // The link must have its own hit target even when the picker is locked.
        let control = try #require(stride(from: bounds.minX, to: bounds.maxX, by: 4).lazy.compactMap { x -> NSButton? in
            let point = host.convert(NSPoint(x: x, y: bounds.midY), to: host.superview)
            guard let button = host.hitTest(point) as? NSButton, !(button is NSPopUpButton) else { return nil }
            return button
        }.first)
        #expect(control.isEnabled)
        control.performClick(nil)
        #expect(requests == [topic])
    }

    @Test @MainActor func everyTopicOpensItsPublicSectionExactlyOnce() async throws {
        let expected: [SiloquyGuide: String] = [
            .use: "use", .setup: "setup", .install: "install", .permissions: "permissions",
            .languages: "languages", .shortcuts: "shortcuts", .help: "help", .practice: "try-it",
            .writingTools: "writing-tools", .bluetoothMic: "bluetooth-mic"
        ]
        #expect(Set(expected.keys) == Set(SiloquyGuide.allCases))
        for topic in SiloquyGuide.allCases {
            let section = try #require(expected[topic])
            var attempts: [String] = []
            await topic.open(using: { attempts.append($0.absoluteString) }, onFailure: { _ in
                Issue.record("A successful browser launch should not show an alert")
            })
            #expect(attempts == ["https://siloquy.jeunj.com/guide.html#\(section)"])
        }
    }

    @Test @MainActor func failedBrowserHandoffOffersTheSameWebAddressWithoutRetrying() async {
        for topic in SiloquyGuide.allCases {
            var attempts: [URL] = []
            var failures: [URL] = []
            await topic.open(using: { url in
                attempts.append(url)
                throw NSError(domain: NSOSStatusErrorDomain, code: -10814)
            }, onFailure: { failures.append($0) })
            #expect(attempts == [topic.url])
            #expect(failures == [topic.url])
        }
    }

    @Test @MainActor func cancellingGuideDoesNotOpenASecondPage() async {
        let topic = SiloquyGuide.writingTools
        for error: Error in [CancellationError(), CocoaError(.userCancelled),
                             NSError(domain: NSOSStatusErrorDomain, code: -128)] {
            var attempts: [URL] = []
            await topic.open(using: { url in
                attempts.append(url)
                throw error
            }, onFailure: { _ in Issue.record("Cancelling should be silent") })
            #expect(attempts == [topic.url])
        }
    }

    @Test func setupPointsToTheCurrentStep() {
        #expect(SetupProgress.allCases.map(\.guide) == [.install, .permissions, .languages, .practice])
    }

    @Test func guideCoversGeneralSettingsAndBothLoginControls() throws {
        let page = try #require(pages.url(forResource: "guide", withExtension: "html"))
        let html = try String(contentsOf: page, encoding: .utf8)
        let login = try #require(html.components(separatedBy: "<details>").dropFirst()
            .compactMap { $0.components(separatedBy: "</details>").first }
            .first { $0.contains("Launch at Login") })
        #expect(login.contains("Settings → General → Appearance and startup"))
        #expect(login.contains("menu bar"))
        #expect(login.contains("Approval required"))
        #expect(login.contains("Open Login Items"))
        #expect(html.contains("Settings → General → Pasting"))
        #expect(html.contains("Settings → General → Recording"))
        #expect(!html.contains("Settings → Recording and microphone"))
    }

    @Test @MainActor func websiteCoversEveryHelpTopic() throws {
        let page = try #require(pages.url(forResource: "guide", withExtension: "html"))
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
        let mic = try #require(html.components(separatedBy: "id=\"bluetooth-mic\"").dropFirst().first?
            .components(separatedBy: "<details>").first)
        #expect(mic.contains("Starting mic"))
        #expect(mic.contains("timer"))
        #expect(mic.contains(RecorderReadout().elapsed()))
        #expect(mic.contains("built-in microphone"))
        #expect(mic.contains("History</strong> button"))
        #expect(mic.contains("retry the transcription"))
        #expect(shortcuts.contains("href=\"#bluetooth-mic\""))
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
            #expect(html.components(separatedBy: "id=\"\(topic.rawValue)\"").count == 2)
        }
    }

    @Test func websiteFilesStayOutOfTheMacApp() throws {
        let resources = try #require(Bundle.main.resourceURL)
        for name in ["index.html", "guide.html", "dictate-to-ai.html", "site.css", "site.js", "siloquy.svg"] {
            #expect(!FileManager.default.fileExists(atPath: resources.appendingPathComponent(name).path))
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
            let page = try #require(pages.url(forResource: name, withExtension: "html"))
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
        let home = try #require(pages.url(forResource: "index", withExtension: "html"))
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
