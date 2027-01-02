#if SILOQUY_REDESIGN
import Foundation
import SwiftData
import SwiftUI
import Testing
@testable import Siloquy

struct DevWorkspaceTests {
    @MainActor @Test func shortRevisionKeepsTheTwoV3EncodersDistinct() throws {
        let english = try #require(ModelUpdate.speechModels.first { $0.name == "parakeet-tdt-0.6b-v2" })
        let multilingual = try #require(ModelUpdate.multilingual)
        let v2 = InstalledModelRevision(.english, model: english)
        let original = InstalledModelRevision(.multilingual, model: multilingual)
        let revised = InstalledModelRevision(.multilingualInt8, model: multilingual)
        #expect(v2.caption == "Revision ee09c56")
        #expect(original.commit == revised.commit)
        #expect(original.caption == "Revision 7dd20fe · Original encoder")
        #expect(revised.caption == "Revision 7dd20fe · Updated encoder")
        let gemma = GemmaService.e4b
        let current = try #require(gemma.downloadRevision)
        let previous = try #require(gemma.previousVersions.first?.revision)
        #expect(InstalledModelRevision(commit: previous).caption == "Revision f254b5b")
        #expect(InstalledModelRevision(commit: current).caption == "Revision b36a480")
    }

    /// Keep the same off-screen window mounted through the retry. Compare
    /// against the rendered reference at the current font and display scale.
    @MainActor private func checkCaption<V: View>(
        _ caption: V, expected: InstalledModelRevision, retry: () async throws -> Void
    ) async throws {
        let host = NSHostingView(rootView: caption.fixedSize())
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 260, height: 48),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host

        func displays(_ revision: InstalledModelRevision?) async throws -> Bool {
            let reference = RevisionText(revision: revision, checking: false).fixedSize()
                .environment(\.displayScale, window.backingScaleFactor)
            let width = NSHostingView(rootView: reference).fittingSize.width
            let deadline = ContinuousClock.now.advanced(by: .seconds(4))
            repeat {
                host.layoutSubtreeIfNeeded()
                if abs(host.fittingSize.width - width) < 1 { return true }
                try await Task.sleep(for: .milliseconds(20))
            } while ContinuousClock.now < deadline
            return false
        }

        try #require(try await displays(nil))
        try await retry()
        #expect(try await displays(expected))
    }

    @MainActor @Test(arguments: [true, false])
    func gemmaCaptionRecoversOnRetryOrActivation(legacy: Bool) async throws {
        let f = try GemmaUpdateTests.Fixture(previousSize: legacy ? 3 : 4)
        defer { f.cleanUp() }
        let file = legacy ? f.shared : f.local
        try Data((legacy ? "old" : "new").utf8).write(to: file)
        let identity = try #require(LocalModelFile(file))
        let files = FileManager.default
        try files.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        defer { try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }

        let center = NotificationCenter()
        let caption = GemmaRevisionCaption(gemma: f.service, activationCenter: center)
        let expected = InstalledModelRevision(commit: legacy ? "old-revision" : "new-revision")
        try await checkCaption(caption, expected: expected) {
            #expect(f.service.installedRevision == nil)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            #expect(LocalModelFile(file) == identity)
            if legacy {
                await f.service.checkForModelUpdate(retry: true)
            } else {
                center.post(name: NSApplication.didBecomeActiveNotification, object: nil)
            }
        }
        #expect(f.service.installedRevision == expected.commit)
        #expect(f.service.updateAvailable == legacy)
    }

    @MainActor @Test(arguments: [true, false])
    func parakeetCaptionRecoversOnRefreshOrCheckAgain(english: Bool) async throws {
        let f = try ParakeetRevisionTests.Fixture(english: english)
        defer { f.cleanUp() }
        let fluid = f.manager()
        let key = try #require(fluid.installedRevisionKey(for: f.model))
        let verify = fluid.matchesOriginal
        fluid.matchesOriginal = { _, _ in throw CocoaError(.fileReadNoPermission) }
        let expected = InstalledModelRevision(f.store.original, model: f.model)
        try await checkCaption(ParakeetRevisionCaption(fluid: fluid, model: f.model), expected: expected) {
            fluid.matchesOriginal = verify
            if english {
                fluid.refreshRevisionEntries()
            } else {
                let g = try GemmaUpdateTests.Fixture()
                defer { g.cleanUp() }
                await ModelUpdate.parakeet.check(gemma: g.service, fluid: fluid)
            }
        }
        #expect(fluid.installedRevisionKey(for: f.model) == key)
        #expect(await fluid.installedRevision(for: f.model)?.id == f.store.original.id)
        #expect(fluid.revisionStatus(for: f.model).updateAvailable == !english)
    }

    @MainActor @Test func retainedE2BDoesNotImplyAllModelsAreMissing() throws {
        let f = try ParakeetRevisionTests.Fixture()
        defer { f.cleanUp() }
        let e2b = try #require(GemmaService.catalog.first { $0.id == "gemma4-e2b" })
        try Data("retained".utf8).write(to: f.root.appendingPathComponent(e2b.filename))
        f.defaults.set(e2b.id, forKey: "localModelSelectedID")
        let ai = AIService(defaults: f.defaults, modelDirectory: f.root, automaticallyInitialize: false)
        let fluid = FluidAudioModelManager(defaults: f.defaults, modelsExist: { _ in false })
        fluid.revisionStore = { _ in f.store }
        let list = InstalledModelList(fluid: fluid, gemma: ai.gemmaService)
        let expected = Text("No Parakeet or Gemma 4 E4B revisions to show.")
        #expect(NSHostingView(rootView: list.fixedSize()).fittingSize ==
                NSHostingView(rootView: expected.fixedSize()).fittingSize)
        #expect(ai.gemmaService.isDownloaded(e2b))
        #expect(f.defaults.string(forKey: "localModelSelectedID") == e2b.id)
    }

    @Test(arguments: ["History", "Settings", "Transcribe Audio", "Enhancement", "Languages", "Home"])
    func destinationIsKnownBeforeActivation(_ destination: String) throws {
        let requests = WorkspaceRequests()
        let previous = requests.generation
        var navigation = WorkspaceNavigation()
        requests.request(destination) {
            #expect(requests.destination == destination)
            #expect(requests.generation != previous)
            if let target = requests.take() { navigation.open(target) }
        }
        #expect(requests.take() == nil)
        #expect(navigation.isHome == (destination == "Home"))
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(ModelUpdateNotice.shouldPresent([.parakeet], in: defaults, idle: true, onHome: navigation.isHome,
                                                presentingSheet: false) == (destination == "Home"))
        #expect(ModelUpdateNotice.unseen([.parakeet], in: defaults))
    }

    @Test func coldLaunchConsumesOnlyTheLatestDestinationOnce() {
        let requests = WorkspaceRequests()
        requests.request("Home") {}
        requests.request("History") {}
        #expect(requests.take() == "History")
        #expect(requests.take() == nil)
    }

    @MainActor @Test func fileRequestSurvivesWindowActivationAndSheetDismissal() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        try Data().write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let files = AudioTranscriptionManager()
        let requests = WorkspaceRequests()
        var navigation = WorkspaceNavigation()
        let origin = navigation
        requests.openFile(url, files: files) {}
        requests.openFile(url, files: files) {
            #expect(files.queue.map(\.url) == [url])
            #expect(files.queue.first?.status == .pending)
            #expect(!files.isProcessingQueue)
        }
        navigation.open(try #require(requests.take()))
        #expect(navigation.detail == .transcribeAudio)
        #expect(navigation != origin)
        #expect(!navigation.isHome)
    }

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
        #expect(DevAbout.versionLabel(marketing: "1.0.0", build: "1.0.0") == "1.0.0")
        #expect(DevAbout.versionLabel(marketing: "1.0.0", build: "1.0.0b1") == "1.0.0 Beta 1")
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

    @MainActor @Test func settingsAndMicrophoneMenuOpenGeneralWithoutChangingTheSettingsTab() {
        var navigation = WorkspaceNavigation()
        navigation.open("Settings")
        #expect(navigation.page == .settings && navigation.detail == nil)
        navigation.show(.settings)
        #expect(navigation.detail?.workspaceTitle == "General")

        navigation.navigate(to: .home)
        navigation.open("Audio Input")
        #expect(navigation.page == .settings && navigation.detail?.workspaceTitle == "General")
        navigation.back()
        #expect(navigation.page == .settings && navigation.detail == nil)
    }

    private struct ReadOnlyToggle: ToggleStyle {
        @Environment(\.isEnabled) private var enabled
        let report: (Bool, Bool) -> Void

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.onAppear { report(configuration.isOn, enabled) }
        }
    }

    @MainActor @Test(arguments: [false, true], [false, true])
    func appearanceAndStartupShowsTheLoginItemIndependentlyOfTheDock(recorderBusy: Bool, login: Bool) async throws {
        // Give the Dock the opposite value so a second binding to it cannot pass.
        // Inspect the real controls without changing this Mac’s login items.
        let item = LoginItemSettings(read: { login ? .enabled : .notRegistered },
                                     write: { _ in Issue.record("Unexpected login change") },
                                     openSettings: { Issue.record("Unexpected settings request") },
                                     center: NotificationCenter())
        var values: [Bool] = []
        let view = Form {
            AppearanceAndStartupSettings(recorderType: .constant("notch"), hideDockIcon: .constant(!login),
                                         recorderBusy: recorderBusy, login: item)
                .toggleStyle(ReadOnlyToggle { isOn, enabled in
                    #expect(enabled)
                    values.append(isOn)
                })
        }.formStyle(.grouped)
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 300),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: view)
        window.contentView = host
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        repeat {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        } while values.count < 2 && ContinuousClock.now < deadline
        #expect(values.count == 2)
        #expect(values.contains(login))
        #expect(values.contains(!login))
        #expect(item.enabled == login)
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

    private struct TabLabel: View {
        @Environment(\.isFocusEffectEnabled) var showsRing
        @Environment(\.isEnabled) var enabled
        let observe: (Bool, Bool) -> Void

        var body: some View {
            observe(showsRing, enabled)
            return Text("Tab")
        }
    }

    @MainActor @Test(arguments: WorkspaceTab.allCases)
    func tabsHideFocusRingsAndStillNavigate(tab: WorkspaceTab) throws {
        var navigation = WorkspaceNavigation()
        navigation.show(.history)
        let binding = Binding(get: { navigation }, set: { navigation = $0 })
        var showsRing: Bool?
        var enabled: Bool?
        let button = WorkspaceTabButton(item: tab, navigation: binding) { _ in
            TabLabel { showsRing = $0; enabled = $1 }
        }
        // Give the off-screen button a key equivalent without changing the user's key loop.
        let host = NSHostingView(rootView: button.keyboardShortcut(.defaultAction))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 160, height: 60),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        #expect(showsRing == false)
        #expect(enabled == true)
        let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil,
                                                characters: "\r", charactersIgnoringModifiers: "\r",
                                                isARepeat: false, keyCode: 36))
        #expect(window.performKeyEquivalent(with: key))
        #expect(navigation.page == tab)
        #expect(navigation.detail == nil)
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
