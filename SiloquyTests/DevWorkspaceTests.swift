#if SILOQUY_REDESIGN
import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Siloquy

struct DevWorkspaceTests {
    @Test(arguments: ["pt-PT", "sv-SE"])
    func unfinishedLanguageResumesIndependentlyOfTheActiveRecorder(_ id: String) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("en-US", forKey: "dictationLanguageCurrent")
        let language = try #require(DictationLanguage.named(id))
        PendingSetupLanguage.remember(language, in: defaults)
        let reopened = try #require(UserDefaults(suiteName: suite))
        #expect(reopened.string(forKey: "dictationLanguageCurrent") == "en-US")
        #expect(PendingSetupLanguage.resume(in: reopened, current: .english, supported: { _ in true }) == language)
        #expect(PendingSetupLanguage.resume(in: reopened, current: .english, supported: { _ in false }) == .english)
        PendingSetupLanguage.resolve(.english, in: reopened)
        #expect(reopened.string(forKey: PendingSetupLanguage.key) == id)
        PendingSetupLanguage.resolve(language, in: reopened)
        #expect(PendingSetupLanguage.resume(in: reopened, current: .english, supported: { _ in true }) == .english)
        #expect(reopened.string(forKey: PendingSetupLanguage.key) == nil)
    }

    @Test func aboutIdentifiesOnlyMatchingPrivateBuildNumbers() {
        #expect(DevAbout.versionLabel(marketing: "0.19.0", build: "0.19.0b1") == "0.19.0 Beta 1")
        #expect(DevAbout.versionLabel(marketing: "0.19.0", build: "0.19.0b12") == "0.19.0 Beta 12")
        for build in [nil, "0.19.0", "0.19.0b", "0.18.0b1", "0.19.0b0", "102"] {
            #expect(DevAbout.versionLabel(marketing: "0.19.0", build: build) == "0.19.0")
        }
    }

    @MainActor @Test func homeShortcutKeepsBothLinesAtMinimumWindowWidth() {
        for mode in RecordingShortcutManager.Mode.allCases {
            let root = HomeShortcutInstruction(key: "Right Command ⌘", mode: mode)
            let host = NSHostingController(rootView: root)
            let available = NSSize(width: 900 - 100 - 280, height: 185)
            let required = host.sizeThatFits(in: available)
            #expect(required.height >= 40 && required.height <= available.height)
            #expect(required.width <= available.width)
        }
    }

    @MainActor @Test func secondaryTextIsLegibleOnPaperInBothAppearances() throws {
        func luminance(_ colour: Color) -> Double {
            guard let rgb = NSColor(colour).usingColorSpace(.sRGB) else {
                Issue.record("Couldn’t resolve the workspace colour")
                return 0
            }
            func linear(_ value: CGFloat) -> Double {
                let channel = Double(value)
                return channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
            }
            return linear(rgb.redComponent) * 0.2126 + linear(rgb.greenComponent) * 0.7152
                + linear(rgb.blueComponent) * 0.0722
        }
        for name in [NSAppearance.Name.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua] {
            let appearance = try #require(NSAppearance(named: name))
            appearance.performAsCurrentDrawingAppearance {
                let caption = luminance(.siloquySecondaryInk)
                let paper = luminance(.siloquyPaper)
                let contrast = (max(caption, paper) + 0.05) / (min(caption, paper) + 0.05)
                #expect(contrast >= 4.5)
            }
        }
    }

    @MainActor @Test func settingsFitTheDefaultAndEarlierWindowSizes() {
        let host = NSHostingController(rootView: DevSettings { _ in }.content)
        for (width, height) in [(1000, 850), (950, 730), (900, 640)] {
            // Allow for the title bar, workspace navigation and page margins.
            let available = NSSize(width: width - 100, height: height - 109)
            let required = host.sizeThatFits(in: available)
            #expect(required.height <= available.height)
            #expect(required.width <= available.width)
        }
    }

    @Test func actionsReturnToThePageThatOpenedThem() {
        var navigation = WorkspaceNavigation()
        for origin in [WorkspaceTab.home, .languages] {
            navigation.navigate(to: origin)
            navigation.show(.enhancement)
            #expect(navigation.page == origin)
            navigation.back()
            #expect(navigation.detail == nil)
            #expect(navigation.page == origin)
        }
        navigation.open("Transcribe Audio")
        navigation.show(.enhancement)
        #expect(navigation.previousDetail == .transcribeAudio)
        navigation.back()
        #expect(navigation.detail == .transcribeAudio)
        navigation.open("History")
        #expect(navigation.previousDetail == nil)
        #expect(navigation.page == .home)
        #expect(navigation.detail == .history)
        navigation.open("Settings")
        #expect(navigation.page == .settings)
        #expect(navigation.detail == nil)
        navigation.open("Dashboard")
        #expect(navigation.page == .statistics)
        #expect(navigation.detail == nil)
        navigation.open("AI Models")
        #expect(navigation.page == .settings)
        #expect(navigation.detail == .models)
        navigation.open("Enhancement")
        #expect(navigation.page == .settings && navigation.detail == .enhancement)
        navigation.open("Keyboard shortcuts")
        #expect(navigation.page == .settings && navigation.detail == .shortcuts)
        navigation.open("Languages")
        #expect(navigation.page == .languages && navigation.detail == nil)
    }

    @Test func retentionChangesRequireSavingAndNeverEnableBothServices() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(DevRetentionPolicy.read(from: defaults) == .keep)
        let pending = DevRetentionPolicy.history(minutes: 0)
        #expect(pending.warning.contains("existing"))
        #expect(DevRetentionPolicy.read(from: defaults) == .keep)
        for rule in [pending, .history(minutes: 60), .audio(days: 7), .keep] {
            rule.save(to: defaults)
            #expect(DevRetentionPolicy.read(from: defaults) == rule)
            #expect(!defaults.bool(forKey: "IsTranscriptionCleanupEnabled") || !defaults.bool(forKey: "IsAudioCleanupEnabled"))
        }
    }

    @Test func olderRetentionSettingsAreReadWithoutWritingThem() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "IsTranscriptionCleanupEnabled")
        defaults.set(true, forKey: "IsAudioCleanupEnabled")
        defaults.set(180, forKey: "TranscriptionRetentionMinutes")
        #expect(DevRetentionPolicy.read(from: defaults) == .history(minutes: 180))
        #expect(DevRetentionPolicy.read(from: defaults).summary.contains("3 hours"))
        #expect(defaults.bool(forKey: "IsAudioCleanupEnabled"))
    }

    @MainActor
    @Test func immediateDeletionDoesNotWriteFileResultsToHistory() throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        let container = try ModelContainer(for: Transcription.self, configurations: configuration)
        let context = container.mainContext
        let input = Transcription(text: "hello", duration: 3, enhancedText: "Olá")
        let item = AudioFileQueueItem(url: URL(filePath: "/synthetic.wav"))
        item.transcription = try AudioTranscriptionManager.finishFile(input, policy: .history(minutes: 0), in: context)
        #expect(item.isTemporary)
        #expect(item.transcription?.text == "hello")
        #expect(item.transcription?.historyText == "Olá")
        #expect(input.modelContext == nil)
        #expect(try context.fetchCount(FetchDescriptor<Transcription>()) == 0)
    }

    @MainActor
    @Test func fileListRemovesOnlyDeletedHistoryResults() throws {
        let item = AudioFileQueueItem(url: URL(filePath: "/synthetic.wav"))
        let input = Transcription(text: "hello", duration: 3, transcriptionStatus: .completed)
        item.transcription = .init(input, saved: true)
        let temp = AudioFileQueueItem(url: URL(filePath: "/temporary.wav"))
        temp.transcription = .init(input, saved: false)
        let manager = AudioTranscriptionManager()
        manager.queue = [item, temp]
        manager.forgetHistory([UUID()])
        #expect(manager.queue.count == 2)
        manager.forgetHistory([input.id])
        #expect(manager.queue.map(\.id) == [temp.id])
        #expect(manager.hasTemporaryResults)
    }

    @Test func fileActionsHaveTheirOwnDefaultsAndResolveByID() throws {
        let builtIns = PredefinedPrompts.createDefaultPrompts()
        let translation = CustomPrompt.translation(to: try #require(DictationLanguage.named("pt-PT")))
        var batch = FileOutput(enhance: true, promptID: translation.id)
        let snapshot = batch
        batch.enhance = false
        #expect(batch.action(from: builtIns + [translation]) == nil)
        #expect(snapshot.action(from: builtIns + [translation])?.id == translation.id)
        #expect(snapshot.action(from: builtIns) == nil)
        #expect(snapshot.action(from: []) == nil)
    }

    @MainActor
    @Test func retiredPromptsCannotReappearInMenusFilesOrRetries() {
        let custom = CustomPrompt(title: "Refine wording", promptText: "Make a list.", triggerWords: ["list"])
        let disguised = CustomPrompt(title: "Translate", promptText: "Custom", targetLanguage: "en-US")
        let invalid = CustomPrompt(id: DictationLanguage.english.translationPromptID,
                                   title: "Translate", promptText: "Custom", targetLanguage: "sv-SE")
        let translation = CustomPrompt.translation(to: .english)
        let standard = PredefinedPrompts.refinePrompt()
        let actions = [custom, standard, disguised, invalid, translation]
        #expect(DevOutputChoices(actions).ordered == [standard, translation])
        #expect(FileOutput(enhance: true, promptID: custom.id).action(from: actions) == nil)
        let original = Transcription(text: "list item", duration: 2)
        original.dictationLanguageID = "sv-SE"
        original.recordedOutput = "voice." + custom.id.uuidString
        let retry = AudioTranscriptionService.RetryRequest(
            original: original, current: .english, choices: actions, fallback: custom
        )
        #expect(retry.needsConfirmation)
        #expect(retry.action == nil)
    }
}
#endif
