#if SILOQUY_REDESIGN
import AppKit
import SwiftUI
import Testing
@testable import Siloquy

@MainActor
struct ModelUpdateNoticeTests {
    private typealias Notice = ModelUpdateNotice

    @Test func cleanInstallAndInterruptedSetupDoNotGetAnUpgradePrompt() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        Notice.registerInstall(in: defaults, returning: false)
        Notice.registerInstall(in: defaults, returning: false)
        Notice.registerInstall(in: defaults, returning: true)
        #expect(!Notice.unseen(ModelUpdate.allCases, in: defaults))
        #expect(!Notice.unseen([], in: defaults))
    }

    @Test func deferSurvivesRestartAndUnrelatedUpdatesButDoesNotHideNewRevisions() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        Notice.registerInstall(in: defaults, returning: true)
        #expect(Notice.unseen([.gemma], in: defaults))
        Notice.acknowledge([.gemma], in: defaults)
        let reopened = try #require(UserDefaults(suiteName: suite))
        Notice.registerInstall(in: reopened, returning: true)
        #expect(!Notice.unseen([.gemma], in: reopened))
        #expect(Notice.unseen([.parakeet], in: reopened))
        #expect(Notice.unseen([.gemma, .parakeet], in: reopened))
        Notice.acknowledge([.parakeet], in: reopened)
        #expect(!Notice.unseen(ModelUpdate.allCases, in: reopened))
        reopened.set(["gemma": "old", "parakeet": ModelUpdate.parakeet.revision], forKey: "ModelUpdateNotice.seen")
        #expect(Notice.unseen([.gemma], in: reopened))
        #expect(!Notice.unseen([.parakeet], in: reopened))
    }

    @Test func scanningDoesNotAcknowledgeOrInterruptOtherWork() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for idle in [true, false] {
            for home in [true, false] {
                for sheet in [true, false] {
                    #expect(Notice.shouldPresent([.gemma], in: defaults, idle: idle, onHome: home,
                                                 presentingSheet: sheet) == (idle && home && !sheet))
                }
            }
        }
        #expect(!Notice.shouldPresent([], in: defaults, idle: true, onHome: true, presentingSheet: false))
        #expect(Notice.unseen([.gemma], in: defaults))
    }

    @Test(arguments: [true, false], [true, false])
    func installedCombinationsOnlyOfferKnownOlderModels(writing: Bool, speech: Bool) async throws {
        let g = try GemmaUpdateTests.Fixture()
        let p = try ParakeetRevisionTests.Fixture()
        defer { g.cleanUp(); p.cleanUp() }
        if writing { try Data("old".utf8).write(to: g.shared) }
        let fluid = FluidAudioModelManager(defaults: p.defaults, modelsExist: { speech && $0 == .v3 })
        fluid.revisionStore = { _ in p.store }
        let expected: [ModelUpdate] = (writing ? [.gemma] : []) + (speech ? [.parakeet] : [])
        await Notice.check(gemma: g.service, fluid: fluid)
        #expect(ModelUpdate.pending(gemma: g.service, fluid: fluid) == expected)
        #expect(!g.service.isUpdatingModel)
        #expect(!fluid.revisionStatus(for: p.model).isUpdating)
        #expect(p.store.activeRevision == nil)
        Notice.acknowledge(expected, in: p.defaults)
        await Notice.check(gemma: g.service, fluid: fluid)
        #expect(ModelUpdate.pending(gemma: g.service, fluid: fluid) == expected)
        #expect(!Notice.unseen(expected, in: p.defaults))
        if speech {
            let task = try #require(fluid.startRevisionUpdate(p.model))
            #expect(ModelUpdate.parakeet.phase(gemma: g.service, fluid: fluid).inProgress)
            await task.value
            #expect(ModelUpdate.parakeet.phase(gemma: g.service, fluid: fluid) == .installed)
            #expect(ModelUpdate.pending(gemma: g.service, fluid: fluid) == (writing ? [.gemma] : []))
            try fluid.restoreOriginalRevision(p.model)
            #expect(ModelUpdate.pending(gemma: g.service, fluid: fluid) == expected)
        }
        if writing {
            g.service.engineState = .initializing
            #expect(ModelUpdate.gemma.phase(gemma: g.service, fluid: fluid) == .warmingUp)
            g.service.engineState = .ready
            g.service.downloadStates[g.model.id] = .error("Test error")
            #expect(ModelUpdate.gemma.phase(gemma: g.service, fluid: fluid) == .failed("Test error"))
        }
        #expect(!g.service.isUpdatingModel)
    }

    @Test func absentOrUnrecognisedModelsAreNeverReplaced() async throws {
        let g = try GemmaUpdateTests.Fixture()
        let p = try ParakeetRevisionTests.Fixture()
        defer { g.cleanUp(); p.cleanUp() }
        try Data("xyz".utf8).write(to: g.shared)
        try Data("xyz".utf8).write(to: p.original)
        let fluid = p.manager()
        await Notice.check(gemma: g.service, fluid: fluid)
        #expect(ModelUpdate.pending(gemma: g.service, fluid: fluid).isEmpty)
        #expect(ModelUpdate.gemma.phase(gemma: g.service, fluid: fluid) == .checkFailed)
        #expect(ModelUpdate.parakeet.phase(gemma: g.service, fluid: fluid) == .checkFailed)
        #expect(ModelUpdate.manualResults(gemma: g.service, fluid: fluid) == [.gemma, .parakeet])
        #expect(!g.service.isUpdatingModel)
        #expect(fluid.startRevisionUpdate(p.model) == nil)

        try Data("old".utf8).write(to: g.shared, options: .atomic)
        await ModelUpdate.gemma.check(gemma: g.service, fluid: fluid)
        #expect(ModelUpdate.gemma.phase(gemma: g.service, fluid: fluid) == .available)
        #expect(ModelUpdate.pending(gemma: g.service, fluid: fluid) == [.gemma])
        #expect(!g.service.isUpdatingModel)
    }

    @Test(arguments: [true, false])
    func failedCheckCanBeRetriedLocallyWithoutOfferingADownload(writing: Bool) async throws {
        let g = try GemmaUpdateTests.Fixture()
        let p = try ParakeetRevisionTests.Fixture()
        defer { g.cleanUp(); p.cleanUp() }
        if writing { try Data("old".utf8).write(to: g.shared) }
        try Data("bad".utf8).write(to: p.original, options: .atomic)
        let fluid = p.manager()
        await Notice.check(gemma: g.service, fluid: fluid)
        let expected: [ModelUpdate] = writing ? [.gemma] : []
        #expect(ModelUpdate.pending(gemma: g.service, fluid: fluid) == expected)
        #expect(ModelUpdate.manualResults(gemma: g.service, fluid: fluid) == expected + [.parakeet])
        #expect(ModelUpdate.parakeet.phase(gemma: g.service, fluid: fluid) == .checkFailed)
        #expect(!ModelUpdate.Phase.checkFailed.canStart)
        await ModelUpdate.parakeet.check(gemma: g.service, fluid: fluid)
        #expect(ModelUpdate.parakeet.phase(gemma: g.service, fluid: fluid) == .checkFailed)
        #expect(fluid.startRevisionUpdate(p.model) == nil)
        #expect(try Data(contentsOf: p.original) == Data("bad".utf8))
        try Data("old".utf8).write(to: p.original, options: .atomic)
        await ModelUpdate.parakeet.check(gemma: g.service, fluid: fluid)
        #expect(ModelUpdate.pending(gemma: g.service, fluid: fluid) == expected + [.parakeet])
        #expect(p.store.activeRevision == nil)
        #expect(!fluid.revisionStatus(for: p.model).isUpdating)
    }

    @Test func unusedV3StaysInManualReviewAndApprovedTransfersStayVisible() async throws {
        let g = try GemmaUpdateTests.Fixture()
        let p = try ParakeetRevisionTests.Fixture()
        defer { g.cleanUp(); p.cleanUp() }
        let fluid = p.manager()
        await Notice.check(gemma: g.service, fluid: fluid)
        #expect(ModelUpdate.pending(gemma: g.service, fluid: fluid, speechInUse: false).isEmpty)
        #expect(ModelUpdate.manualResults(gemma: g.service, fluid: fluid) == [.parakeet])
        let transfer = try #require(fluid.startRevisionUpdate(p.model))
        #expect(ModelUpdate.pending(gemma: g.service, fluid: fluid, speechInUse: false) == [.parakeet])
        await transfer.value
        #expect(ModelUpdate.manualResults(gemma: g.service, fluid: fluid).isEmpty)
    }

    @Test func manualReviewRoutesRepairsWithoutOfferingTransfers() async throws {
        let g = try GemmaUpdateTests.Fixture()
        let p = try ParakeetRevisionTests.Fixture()
        defer { g.cleanUp(); p.cleanUp() }
        let fluid = p.manager()
        try Data("old".utf8).write(to: g.shared)
        await Notice.check(gemma: g.service, fluid: fluid)
        g.service.engineState = .error("Missing files")
        fluid.reportLoadFailure(CocoaError(.fileReadCorruptFile), for: .v3)
        #expect(ModelUpdate.pending(gemma: g.service, fluid: fluid).isEmpty)
        #expect(ModelUpdate.manualResults(gemma: g.service, fluid: fluid) == [.gemma, .parakeet])
        for model in ModelUpdate.allCases {
            #expect(model.phase(gemma: g.service, fluid: fluid) == .needsRepair)
            #expect(!model.phase(gemma: g.service, fluid: fluid).canStart)
        }
        #expect(ModelUpdate.gemma.settingsName == "Writing tools")
        #expect(ModelUpdate.parakeet.settingsName == "Languages")
    }

    @Test func noticeSkipsV2WhileNoUpdateExistsForEnglish() async throws {
        let g = try GemmaUpdateTests.Fixture()
        let p = try ParakeetRevisionTests.Fixture(english: true)
        defer { g.cleanUp(); p.cleanUp() }
        let fluid = FluidAudioModelManager(defaults: p.defaults, modelsExist: { $0 == .v2 })
        fluid.revisionStore = { _ in p.store }
        await Notice.check(gemma: g.service, fluid: fluid)
        #expect(fluid.revisionStatus(for: p.model).installedRevision == nil)
        #expect(ModelUpdate.manualResults(gemma: g.service, fluid: fluid).isEmpty)
        await fluid.checkRevision(for: p.model)
        #expect(fluid.revisionStatus(for: p.model).installedRevision == p.store.original.id)
    }

    @Test func languageSummaryUsesTheCurrentAssignmentIncludingLegacyEnglish() throws {
        let enabled = DictationLanguage.available.filter { ["en-US", "pt-PT", "sv-SE"].contains($0.id) }
        let usage = ModelUpdate.SpeechUsage(enabled: enabled) { $0.requiredModelName }
        #expect(usage.languages == ["Portuguese (Portugal)", "Swedish"])
        #expect(usage.detail.contains("English uses V2"))
        let legacy = ModelUpdate.SpeechUsage(enabled: enabled) {
            $0.id == "pt-PT" ? DictationLanguage.appleNative : DictationLanguage.parakeetV3
        }
        #expect(legacy.languages == ["English", "Swedish"])
        #expect(!legacy.detail.contains("V2"))
        #expect(!legacy.detail.contains("Portuguese"))
        let unused = ModelUpdate.SpeechUsage(enabled: [.english]) { $0.requiredModelName }
        #expect(unused.languages.isEmpty)
        #expect(unused.detail.contains("None"))
    }

    @Test func homeShowsProgressAndWaitsWithSafePercentages() {
        let v3 = ModelUpdate.parakeet
        #expect(v3.homeStatus(.downloading(0.42)) == "Parakeet V3 42%")
        #expect(v3.homeStatus(.downloading(.nan)) == "Parakeet V3 0%")
        #expect(v3.homeStatus(.downloading(-1)) == "Parakeet V3 0%")
        #expect(v3.homeStatus(.downloading(3)) == "Parakeet V3 100%")
        #expect(v3.homeStatus(.waiting).contains("waiting"))
        #expect(ModelUpdate.gemma.homeStatus(.verifying).contains("Checking"))
        #expect(ModelUpdate.gemma.homeStatus(.failed("Lost")).contains("failed"))
    }

    @Test func reviewOnlyShowsRemainingUpdatesAndCanRestoreParakeet() {
        let pending = ModelUpdate.allCases.filter { model in
            (model == .parakeet ? ModelUpdate.Phase.installed : .available).isPending
        }
        let review = ModelUpdateSelection(models: pending)
        #expect(review.includingRestoredParakeet(false) == [.gemma])
        #expect(review.includingRestoredParakeet(true) == [.gemma, .parakeet])
        #expect(ModelUpdateSelection(models: []).includingRestoredParakeet(true) == [.parakeet])
        #expect(ModelUpdateSelection(models: [.parakeet]).includingRestoredParakeet(true) == [.parakeet])
        #expect(!ModelUpdate.Phase.unavailable.isPending)
        #expect(ModelUpdate.Phase.failed("Connection lost").isPending)
        #expect(ModelUpdate.Phase.downloading(0.5).isPending)
    }

    @Test func approvalActionsAreOnlyAvailableBeforeTransferOrAfterAnError() {
        for phase in [ModelUpdate.Phase.warmingUp, .waiting, .verifying, .installed, .unavailable, .downloading(0.5),
                      .checking, .checkFailed, .needsRepair] {
            #expect(!phase.canStart)
        }
        #expect(ModelUpdate.Phase.available.canStart)
        #expect(ModelUpdate.Phase.failed("Connection lost").canStart)
        #expect(ModelUpdate.gemma.size == "3.5 GB")
        #expect(ModelUpdate.parakeet.size == "595 MB")
    }

    private struct FocusProbe: View {
        @Environment(\.isFocusEffectEnabled) var showsFocus
        @Environment(\.isEnabled) var enabled
        let report: (Bool, Bool) -> Void

        var body: some View {
            report(showsFocus, enabled)
            return Button("Test action") { Issue.record("Unexpected action") }
        }
    }

    @Test func updateSheetHidesFocusRingsAndKeepsEscapeWorking() throws {
        var showsFocus: Bool?
        var enabled: Bool?
        var closed = false
        let panel = ModelUpdatePanel(models: [.gemma], phase: { _ in .available },
                                     start: { _ in Issue.record("Unexpected download") },
                                     cancel: { _ in }, close: { closed = true },
                                     speech: .init(enabled: []) { _ in nil },
                                     check: { _ in }, manage: { _ in }) {
            FocusProbe { showsFocus = $0; enabled = $1 }
        }
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 620, height: 380),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: panel)
        window.contentView = host
        window.setContentSize(host.fittingSize)
        host.layoutSubtreeIfNeeded()
        #expect(showsFocus == false)
        #expect(enabled == true)
        let escape = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                                   windowNumber: window.windowNumber, context: nil,
                                                   characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                                   isARepeat: false, keyCode: 53))
        #expect(window.performKeyEquivalent(with: escape))
        #expect(closed)
    }

    #if LOCAL_BUILD
    @Test(arguments: ModelUpdateScenario.allCases)
    func previewFitsASmallWindowInEitherAppearance(_ scenario: ModelUpdateScenario) throws {
        for scheme: ColorScheme in [.light, .dark] {
            let panel = ModelUpdatePanel(models: scenario.models, phase: scenario.initial, start: { _ in
                Issue.record("Unexpected download")
            }, cancel: { _ in }, close: {}, speech: scenario.speech,
               check: { _ in }, manage: { _ in }) { EmptyView() }.environment(\.colorScheme, scheme)
            let host = NSHostingView(rootView: panel)
            let size = host.fittingSize
            #expect(size.width == 620)
            #expect(size.height < 510)
            #expect(size.height > 150)
        }
    }
    #endif
}
#endif
