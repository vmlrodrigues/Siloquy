#if SILOQUY_REDESIGN
import Combine
import Foundation
import LiteRTLM
import Testing
@testable import Siloquy

@MainActor
struct GemmaUpdateTests {
    struct Fixture {
        let root: URL
        let local: URL
        let shared: URL
        let model: LocalModel
        let service: GemmaService

        let defaults: UserDefaults

        init(previousSize: Int64 = 3, load: @escaping @Sendable (String) async throws -> Engine = { path in
            Engine(engineConfig: try EngineConfig(modelPath: path))
        }, generate: @escaping @Sendable (Engine, String, String) async throws -> String = { _, text, _ in text }) throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let directory = root.appendingPathComponent("Dev", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            // The digest must distinguish "new" and "old" even at equal sizes.
            let model = LocalModel(
                id: GemmaService.e4b.id, displayName: "Test", detail: "", filename: GemmaService.e4b.filename,
                legacyFilename: GemmaService.e4b.legacyFilename,
                downloadURL: root.appendingPathComponent("unused"), fileSizeBytes: 3,
                downloadSHA256: "11507a0e2f5e69d5dfa40a62a1bd7b6ee57e6bcd85c67c9b8431b36fff21c437",
                downloadRevision: "new-revision",
                previousVersions: [.init(bytes: previousSize,
                    sha256: "cba06b5736faf67e54b07b561eae94395e774c517a7d910a54369e1263ccfbd4", revision: "old-revision")]
            )
            self.root = root
            let defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
            self.defaults = defaults
            self.model = model
            local = directory.appendingPathComponent(model.filename)
            shared = root.appendingPathComponent(model.filename)
            service = GemmaService(defaults: defaults, modelDirectory: directory, readOnlyModelDirectory: root,
                                   fixedModel: model, automaticallyInitialize: false,
                                   cacheRoot: root.appendingPathComponent("Cache"),
                                   loadEngine: load, generate: generate)
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }

        func reopen() -> GemmaService {
            GemmaService(defaults: defaults, modelDirectory: service.modelDirectory, readOnlyModelDirectory: root,
                         fixedModel: model, automaticallyInitialize: false,
                         cacheRoot: root.appendingPathComponent("Cache"),
                         loadEngine: { Engine(engineConfig: try EngineConfig(modelPath: $0)) })
        }
    }

    @Test func catalogueNamesBothPublishedRevisions() throws {
        let model = GemmaService.e4b
        let current = try #require(model.downloadRevision)
        #expect(model.downloadURL.pathComponents.contains(current))
        #expect(model.previousVersions.first?.revision == "f254b5ba6e36f7d89cc7892e268e9877bc20f0a0")
    }

    // 0.18.0 followed upstream main, so either revision can use the old filename.
    @Test(arguments: [true, false])
    func legacyFilenameDoesNotDetermineUpdateEligibility(current: Bool) async throws {
        let f = try Fixture(previousSize: current ? 4 : 3)
        defer { f.cleanUp() }
        let file = f.local.deletingLastPathComponent().appendingPathComponent(try #require(f.model.legacyFilename))
        let bytes = Data((current ? "new" : "old").utf8)
        try bytes.write(to: file)
        let fluid = FluidAudioModelManager(defaults: f.defaults, modelsExist: { _ in false })
        for service in [f.service, f.reopen()] {
            await service.initializeEngine()
            await service.checkForModelUpdate()
            await service.checkInstalledRevision()
            #expect(service.engineState == .ready)
            #expect(service.installedRevision == (current ? "new-revision" : "old-revision"))
            let offers = ModelUpdate.pending(gemma: service, fluid: fluid, speechInUse: false)
            #expect(offers == (current ? [] : [.gemma]))
            #expect(!service.isUpdatingModel && !service.updateCheckFailed)
            #expect(try Data(contentsOf: file) == bytes)
            #expect(!FileManager.default.fileExists(atPath: f.local.path))
        }
    }

    @Test func installedRevisionTracksTheActiveFileAndNeverLabelsUnknownImports() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        await f.service.checkInstalledRevision()
        #expect(f.service.installedRevision == nil)
        try Data("old".utf8).write(to: f.shared)
        await f.service.checkForModelUpdate()
        #expect(f.service.installedRevision == "old-revision")
        #expect(f.service.updateAvailable)
        try Data("new".utf8).write(to: f.local)
        #expect(f.service.installedRevision == nil)
        await f.service.checkInstalledRevision()
        #expect(f.service.installedRevision == "new-revision")
        #expect(!f.service.updateAvailable)
        try Data("xyz".utf8).write(to: f.local, options: .atomic)
        await f.service.checkInstalledRevision()
        #expect(f.service.installedRevision == nil)
        #expect(!f.service.updateAvailable)
        try FileManager.default.removeItem(at: f.local)
        await f.service.checkInstalledRevision()
        #expect(f.service.installedRevision == "old-revision")
        try FileManager.default.removeItem(at: f.shared)
        #expect(f.service.installedRevision == nil)
    }

    @Test func currentSizedFilesAreIdentifiedOnlyOnDemandWithoutChangingUpdateEligibility() async throws {
        let f = try Fixture(previousSize: 4)
        defer { f.cleanUp() }
        for content in ["new", "xyz", "new"] {
            try Data(content.utf8).write(to: f.shared, options: .atomic)
            await f.service.checkForModelUpdate()
            #expect(f.service.installedRevision == nil)
            let first = Task { await f.service.checkInstalledRevision() }
            await f.service.checkInstalledRevision()
            await first.value
            #expect(f.service.installedRevision == (content == "new" ? "new-revision" : nil))
            #expect(!f.service.isUpdatingModel && !f.service.updateAvailable && !f.service.updateCheckFailed)
        }
    }

    @Test(arguments: [true, false])
    func warmupAndLocalChecksOnlyOfferAnUpdate(warmFirst: Bool) async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let observation = f.service.$downloadStates.sink { states in
            if case .downloading = states[f.model.id] { Issue.record("Download started without approval") }
        }
        defer { observation.cancel() }
        await f.service.checkForModelUpdate()
        #expect(!f.service.isUpdatingModel)

        if warmFirst {
            try Data("xyz".utf8).write(to: f.local)
            await f.service.initializeEngine()
            await f.service.checkForModelUpdate()
            #expect(!f.service.isUpdatingModel)
            try Data("old".utf8).write(to: f.local, options: .atomic)
            f.service.refreshDownloadStates()
            await f.service.initializeEngine()
            await f.service.checkForModelUpdate()
        } else {
            try Data("old".utf8).write(to: f.shared)
            await f.service.checkForModelUpdate()
            try #require(f.service.updateAvailable)
            #expect(!f.service.isUpdatingModel)
            await f.service.initializeEngine()
        }
        await f.service.checkForModelUpdate()
        #expect(f.service.updateAvailable)
        #expect(!f.service.isUpdatingModel)
        #expect(f.service.downloadStates[f.model.id] == .downloaded)
        #expect(f.service.engineState == .ready)
    }

    @Test func cancellationAndRelaunchRequireAnotherExplicitRequest() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        try Data("old".utf8).write(to: f.shared)
        await f.service.checkForModelUpdate()
        await f.service.initializeEngine()
        f.service.updateModel()
        #expect(f.service.isUpdatingModel)
        f.service.cancelDownload(for: f.model)
        await f.service.checkForModelUpdate()
        #expect(!f.service.isUpdatingModel && f.service.updateAvailable)
        let reopened = f.reopen()
        await reopened.initializeEngine()
        await reopened.checkForModelUpdate()
        #expect(!reopened.isUpdatingModel && reopened.updateAvailable)
        reopened.updateModel()
        #expect(reopened.isUpdatingModel)
        reopened.cancelDownload(for: f.model)
        #expect(try Data(contentsOf: f.shared) == Data("old".utf8))
        #expect(!FileManager.default.fileExists(atPath: f.local.path))
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func preparationWaitsIfRecordingStartsDuringVerification(cancel: Bool) async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        try Data("old".utf8).write(to: f.shared)
        let original = try #require(LocalModelFile(f.shared))
        let staged = f.root.appendingPathComponent("incoming")
        try Data("new".utf8).write(to: staged)
        await f.service.initializeEngine()
        let (verified, signal) = AsyncStream.makeStream(of: Void.self)
        var idle = true
        f.service.isIdle = { idle }
        let apply = Task {
            defer { signal.finish() }
            try await f.service.installDownload(staged, for: f.model, replacing: original) { _ in
                idle = false
                signal.finish()
                return true
            }
        }
        for await _ in verified {}
        #expect(f.service.waitingForIdle)
        #expect(FileManager.default.fileExists(atPath: staged.path))
        #expect(!FileManager.default.fileExists(atPath: f.local.path))
        #expect(try await f.service.enhance("Still usable", withSystemPrompt: "") == "Still usable")
        if cancel {
            apply.cancel()
            await #expect(throws: CancellationError.self) { try await apply.value }
            #expect(!FileManager.default.fileExists(atPath: f.local.path))
        } else {
            idle = true
            try await apply.value
            #expect(try Data(contentsOf: f.local) == Data("new".utf8))
        }
        #expect(!f.service.waitingForIdle)
        #expect(LocalModelFile(f.shared) == original)
    }

    @Test(arguments: [true, false])
    func upgradeAndRepairKeepTheRollbackCopy(update: Bool) async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        // The old binary looks for this exact name in the same directory.
        let legacy = f.service.modelDirectory.appendingPathComponent("gemma4-e4b-it.litertlm")
        try Data("old".utf8).write(to: legacy)
        let original = try #require(LocalModelFile(legacy))
        #expect(f.service.modelPath(for: f.model) == legacy)
        await f.service.checkForModelUpdate()
        try #require(f.service.updateAvailable)
        let staged = f.root.appendingPathComponent("incoming")
        try Data("new".utf8).write(to: staged)
        try await f.service.installDownload(staged, for: f.model, replacing: update ? original : nil,
                                            validate: { _ in true })
        #expect(f.service.installedRevision == "new-revision")
        let reopened = f.reopen()
        await reopened.checkForModelUpdate()
        #expect(!reopened.updateAvailable)
        #expect(reopened.modelPath(for: f.model) == f.local)
        #expect(try Data(contentsOf: f.local) == Data("new".utf8))
        #expect(LocalModelFile(legacy) == original)
        #expect(try Data(contentsOf: legacy) == Data("old".utf8))
        reopened.deleteModel(f.model)
        await reopened.checkForModelUpdate()
        #expect(reopened.updateAvailable)
        #expect(reopened.modelPath(for: f.model) == legacy)
        #expect(LocalModelFile(legacy) == original)
    }

    @Test func firstDownloadDoesNotLeaveIncompatibleWeightsForRollback() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let staged = f.root.appendingPathComponent("new")
        try Data("new".utf8).write(to: staged)
        try await f.service.installDownload(staged, for: f.model, validate: { _ in true })
        #expect(f.service.installedRevision == "new-revision")
        let legacy = f.service.modelDirectory.appendingPathComponent("gemma4-e4b-it.litertlm")
        #expect(!FileManager.default.fileExists(atPath: legacy.path))
        #expect(f.reopen().modelPath(for: f.model) == f.local)
        #expect(try Data(contentsOf: f.local) == Data("new".utf8))
    }

    @Test func devFindsBothGenerationsWithoutModifyingTheInstalledApp() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let legacy = f.root.appendingPathComponent("gemma4-e4b-it.litertlm")
        try Data("old".utf8).write(to: legacy)
        await f.service.checkForModelUpdate()
        #expect(f.service.updateAvailable)
        #expect(f.service.modelPath(for: f.model) == legacy)
        try Data("new".utf8).write(to: f.shared)
        await f.service.checkForModelUpdate()
        #expect(!f.service.updateAvailable)
        #expect(f.service.modelPath(for: f.model) == f.shared)
        f.service.deleteModel(f.model)
        #expect(try Data(contentsOf: f.shared) == Data("new".utf8))
        #expect(try Data(contentsOf: legacy) == Data("old".utf8))
    }

    @Test func disappearingUpdateInvalidatesTheWarmEngineEvenWhenLegacyRemains() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let legacy = f.service.modelDirectory.appendingPathComponent("gemma4-e4b-it.litertlm")
        try Data("old".utf8).write(to: legacy)
        try Data("new".utf8).write(to: f.local)
        await f.service.initializeEngine()
        try #require(f.service.engineState == .ready)
        try FileManager.default.removeItem(at: f.local)
        await f.service.checkForModelUpdate()
        #expect(f.service.engineState == .notReady)
        #expect(f.service.modelPath(for: f.model) == legacy)
        #expect(f.service.updateAvailable)
        await f.service.initializeEngine()
        #expect(f.service.engineState == .ready)
    }

    @Test func onlyKnownOlderFilesGetAnOffer() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        await f.service.checkForModelUpdate()
        #expect(!f.service.updateAvailable)
        #expect(f.service.needsSetup)
        try Data("old".utf8).write(to: f.shared)
        await f.service.checkForModelUpdate()
        #expect(f.service.updateAvailable)
        #expect(!f.service.needsSetup)

        for content in ["new", "xyz", "another import"] {
            try Data(content.utf8).write(to: f.local, options: .atomic)
            await f.service.checkForModelUpdate()
            #expect(!f.service.updateAvailable)
            #expect(!f.service.needsSetup)
            #expect(f.service.modelPath(for: f.model) == f.local)
        }
        try FileManager.default.removeItem(at: f.local)
        await f.service.checkForModelUpdate()
        #expect(f.service.updateAvailable)
        try FileManager.default.removeItem(at: f.shared)
        await f.service.checkForModelUpdate()
        #expect(!f.service.updateAvailable)
        #expect(f.service.needsSetup)
    }

    @Test func staleOfferCannotReplaceAnUnrecognisedFile() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        try Data("old".utf8).write(to: f.local)
        await f.service.checkForModelUpdate()
        try #require(f.service.updateAvailable)
        try Data("xyz".utf8).write(to: f.local, options: .atomic)
        f.service.updateModel()
        #expect(!f.service.isUpdatingModel)
        await f.service.checkForModelUpdate()
        #expect(!f.service.updateAvailable)
        #expect(try Data(contentsOf: f.local) == Data("xyz".utf8))
    }

    @Test func failedUpdateSurvivesActivationAndRetryCanBeCancelled() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        try Data("old".utf8).write(to: f.shared)
        await f.service.checkForModelUpdate()
        try #require(f.service.updateAvailable)
        let id = f.model.id
        f.service.downloadStates[id] = .error("Offline")
        f.service.refreshDownloadStates()
        #expect(f.service.downloadStates[id] == .error("Offline"))
        #expect(!f.service.needsSetup)

        f.service.engineState = .initializing
        f.service.updateModel()
        #expect(!f.service.isUpdatingModel)
        #expect(f.service.updateAvailable)
        f.service.engineState = .ready

        // No actor suspension before Cancel, so no network request can start.
        var starts = 0
        let observation = f.service.$downloadStates.sink { states in
            if states[id] == .downloading(0) { starts += 1 }
        }
        f.service.updateModel()
        f.service.updateModel()
        #expect(starts == 1)
        #expect(f.service.isUpdatingModel)
        #expect(!f.service.needsSetup)
        f.service.cancelDownload(for: f.model)
        observation.cancel()
        await f.service.checkForModelUpdate()
        #expect(f.service.downloadStates[id] == .downloaded)
        #expect(!f.service.isUpdatingModel)
        #expect(f.service.updateAvailable)
        #expect(!FileManager.default.fileExists(atPath: f.local.path))
        #expect(try Data(contentsOf: f.shared) == Data("old".utf8))
    }

    @Test(arguments: [true, false])
    func replacementFailurePreservesTheUsableEngine(cancel: Bool) async throws {
        let f = try Fixture(load: { path in
            if try Data(contentsOf: URL(fileURLWithPath: path)) == Data("new".utf8) {
                if cancel { throw CancellationError() }
                throw GemmaError.initializationFailed("Unsupported model")
            }
            return Engine(engineConfig: try EngineConfig(modelPath: path))
        })
        defer { f.cleanUp() }
        try Data("old".utf8).write(to: f.local)
        let older = try #require(LocalModelFile(f.local))
        await f.service.initializeEngine()
        await f.service.checkForModelUpdate()
        let staged = f.root.appendingPathComponent("next")
        try Data("new".utf8).write(to: staged)
        do {
            try await f.service.installDownload(staged, for: f.model, replacing: older, validate: { _ in true })
            Issue.record("Failed replacement installed")
        } catch {
            #expect(cancel ? error is CancellationError : error is GemmaError)
        }
        #expect(f.service.engineState == .ready && f.service.updateAvailable)
        #expect(try await f.service.enhance("Keep this", withSystemPrompt: "") == "Keep this")
        #expect(LocalModelFile(f.local) == older)
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.local.deletingLastPathComponent().path) == [f.model.filename])
    }

    @Test(.timeLimit(.minutes(1)), arguments: [false, true])
    func activationWaitsForDictationStartedDuringEngineLoad(shared: Bool) async throws {
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        let (release, finish) = AsyncStream.makeStream(of: Void.self)
        let (loading, ready) = AsyncStream.makeStream(of: Void.self)
        let (waiting, blocked) = AsyncStream.makeStream(of: Void.self)
        defer { finish.finish() }
        let f = try Fixture(load: { path in
            if try Data(contentsOf: URL(fileURLWithPath: path)) == Data("new".utf8) {
                ready.finish()
                for await _ in started {}
            }
            return Engine(engineConfig: try EngineConfig(modelPath: path))
        }, generate: { _, text, _ in
            signal.finish()
            for await _ in release {}
            return text
        })
        defer { f.cleanUp() }
        let existing = shared ? f.shared : f.local
        try Data("old".utf8).write(to: existing)
        let older = try #require(LocalModelFile(existing))
        await f.service.checkForModelUpdate()
        await f.service.initializeEngine()
        let observation = f.service.$waitingForIdle.sink { if $0 { blocked.finish() } }
        defer { observation.cancel() }
        let staged = f.root.appendingPathComponent("next")
        try Data("new".utf8).write(to: staged)
        let update = Task {
            defer { ready.finish(); blocked.finish() }
            try await f.service.installDownload(staged, for: f.model, replacing: older, validate: { _ in true })
        }
        for await _ in loading {}
        let dictation = Task {
            defer { signal.finish() }
            return try await f.service.enhance("Sentence", withSystemPrompt: "")
        }
        for await _ in waiting {}
        #expect(f.service.waitingForIdle)
        #expect(LocalModelFile(existing) == older)
        #expect(f.service.updateAvailable)
        finish.finish()
        #expect(try await dictation.value == "Sentence")
        try await update.value
        await f.service.checkForModelUpdate()
        #expect(!f.service.updateAvailable && f.service.engineState == .ready)
        #expect(f.service.didInstallUpdate)
        #expect(try Data(contentsOf: f.local) == Data("new".utf8))
        if shared { #expect(LocalModelFile(f.shared) == older) }
    }
}
#endif
