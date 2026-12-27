#if SILOQUY_REDESIGN
import FluidAudio
import Foundation
import Testing
@testable import Siloquy

@MainActor
struct ParakeetInstallationTests {
    typealias Fixture = ParakeetRevisionTests.Fixture

    // Tiny pinned files drive the real downloader, receipt and status paths.
    // Use the SDK's actual folder name so legacy readiness is also exercised.
    private func makeStore(_ f: Fixture) throws -> ParakeetRevisionStore {
        let component = ParakeetRevision.File(
            path: "parakeet_vocab.json", bytes: 3, sha256: f.store.original.files[0].sha256
        )
        let baseline = f.root.appendingPathComponent(Repo.parakeetV3.folderName, isDirectory: true)
        let legacyVocab = try Data(contentsOf: f.store.baseline.appendingPathComponent(component.path))
        return ParakeetRevisionStore(
            baseline: baseline, active: f.store.active, original: f.store.original, update: f.store.update,
            components: [component], download: { source, path, size, progress in
                #expect(size == 3)
                #expect(source.host == "huggingface.co")
                let vocabulary = source.path.hasSuffix("/resolve/pinned/parakeet_vocab.json")
                if !vocabulary {
                    #expect(source.path.hasSuffix("/resolve/pinned/Encoder_v2.mlmodelc/weights/weight.bin"))
                }
                progress(0.5)
                try Data((vocabulary ? "old" : "new").utf8).write(to: path)
                progress(1)
            }, validate: { directory, encoder in
                #expect(!FileManager.default.fileExists(atPath: baseline.appendingPathComponent("revision").path))
                let vocab = try Data(contentsOf: directory.appendingPathComponent(component.path))
                let weights = try Data(contentsOf: encoder.appendingPathComponent("weights/weight.bin"))
                // A patch reuses the installed vocabulary. A fresh install stages the tiny pinned file.
                #expect(vocab == (directory == baseline ? legacyVocab : Data("old".utf8)))
                #expect(weights == Data("new".utf8))
            }
        )
    }

    private func manager(_ f: Fixture, _ store: ParakeetRevisionStore) -> FluidAudioModelManager {
        let fluid = FluidAudioModelManager(
            defaults: f.defaults, modelsExist: { $0 == .v3 && store.hasV3 },
            resetModels: { _ in Issue.record("Unexpected reset") }
        ) { version, progress in
            #expect(version == .v3)
            try await store.install(version: .v3, progress: progress)
        }
        fluid.revisionStore = { _ in store }
        return fluid
    }

    @Test func manifestContainsOnlyTheRevisedEncoderAndItsDependencies() {
        let files = ParakeetRevision.multilingualInt8.manifest(including: ParakeetRevision.multilingualComponents)
        #expect(Set(files.map(\.path)).count == files.count)
        #expect(Set(files.compactMap { $0.path.split(separator: "/").first.map(String.init) }) ==
                ["Encoder_v2.mlmodelc", "Decoder.mlmodelc", "Preprocessor.mlmodelc",
                 "JointDecisionv3.mlmodelc", "parakeet_vocab.json"])
        #expect(files.allSatisfy { $0.sha256.count == 64 && $0.bytes > 0 })
        #expect(files.reduce(Int64(0)) { $0 + $1.bytes } == ParakeetRevision.multilingualDownloadBytes)
    }

    @Test(arguments: [false, true])
    func firstInstallAndRetryAreCurrentWithoutAnOriginal(emptyDirectory: Bool) async throws {
        let f = try Fixture()
        let g = try GemmaUpdateTests.Fixture()
        defer { f.cleanUp(); g.cleanUp() }
        let store = try makeStore(f)
        if emptyDirectory {
            try FileManager.default.createDirectory(at: store.baseline, withIntermediateDirectories: true)
        }
        let fluid = manager(f, store)
        #expect(!fluid.isFluidAudioModelDownloaded(f.model))
        #expect(fluid.revisionEntry(for: f.model) == nil)
        #expect(fluid.installedRevisionKey(for: f.model) == nil)
        await fluid.downloadFluidAudioModel(f.model)
        #expect(await fluid.installedRevision(for: f.model)?.id == store.update?.id)
        #expect(fluid.downloadError(for: f.model) == nil)
        #expect(fluid.isFluidAudioModelDownloaded(f.model))
        #expect(store.bundledRevision?.id == store.update?.id)
        #expect(!FileManager.default.fileExists(atPath: store.baseline.appendingPathComponent(store.original.encoder).path))
        #expect(!FileManager.default.fileExists(atPath: store.active.path))

        var offline = store
        offline.download = { _, _, _, _ in Issue.record("Current V3 must stay offline") }
        let reopened = manager(f, offline)
        await reopened.checkRevision(for: f.model)
        let status = reopened.revisionStatus(for: f.model)
        #expect(status.installedRevision == store.update?.id)
        #expect(!status.updateAvailable && !status.canRestore && status.error == nil)
        #expect(ModelUpdate.parakeet.phase(gemma: g.service, fluid: reopened) == .installed)
        #expect(ModelUpdate.pending(gemma: g.service, fluid: reopened).isEmpty)
        #expect(reopened.startRevisionUpdate(f.model) == nil)
        try reopened.restoreOriginalRevision(f.model)
        await reopened.downloadFluidAudioModel(f.model)
        #expect(reopened.isFluidAudioModelDownloaded(f.model))
    }

    @Test func originalOnlyChangesAfterExplicitApproval() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let store = try makeStore(f)
        let files = FileManager.default
        try files.copyItem(at: f.store.baseline, to: store.baseline)
        for name in ["Preprocessor.mlmodelc", "Decoder.mlmodelc", "JointDecisionv3.mlmodelc"] {
            try files.createDirectory(at: store.baseline.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        let prior = try await store.original.verify(in: store.baseline)
        let vocabulary = store.baseline.appendingPathComponent("parakeet_vocab.json")
        let priorVocabulary = try Data(contentsOf: vocabulary)
        let fluid = manager(f, store)
        #expect(store.hasV3)
        await fluid.downloadFluidAudioModel(f.model)
        try await store.install(version: .v3, progress: nil)
        await fluid.checkRevision(for: f.model)
        #expect(fluid.revisionStatus(for: f.model).updateAvailable)
        #expect(store.bundledRevision == nil && store.activeRevision == nil)
        #expect(ModelUpdateNotice.unseen([.parakeet], in: f.defaults))
        ModelUpdateNotice.acknowledge([.parakeet], in: f.defaults)
        #expect(!ModelUpdateNotice.unseen([.parakeet], in: f.defaults))
        #expect(fluid.revisionStatus(for: f.model).updateAvailable)
        let task = try #require(fluid.startRevisionUpdate(f.model))
        await task.value
        #expect(store.activeRevision?.id == store.update?.id)
        #expect(fluid.revisionStatus(for: f.model).canRestore)
        #expect(store.original.snapshot(in: store.baseline) == prior)
        #expect(try Data(contentsOf: vocabulary) == priorVocabulary)
        #expect(!files.fileExists(atPath: store.active.appendingPathComponent("parakeet_vocab.json").path))
    }

    @Test(arguments: ["revision", "parakeet_vocab.json", "Encoder_v2.mlmodelc/weights/weight.bin"])
    func replacedFilesInvalidateFreshInstall(path: String) async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let store = try makeStore(f)
        try await store.install(version: .v3, progress: nil)
        try Data("bad".utf8).write(to: store.baseline.appendingPathComponent(path), options: .atomic)
        #expect(!store.hasV3)
        #expect(store.bundledRevision == nil)
        let fluid = manager(f, store)
        #expect(!fluid.revisionStatus(for: f.model).updateAvailable)
        #expect(!fluid.isFluidAudioModelDownloaded(f.model))
        #expect(fluid.needsRepair(f.model))
        if path == "revision" {
            #expect(fluid.revisionEntry(for: f.model) == .needsRepair)
        } else {
            // Same-size damage must be detected off the main actor, even
            // though the file layout still matches the installation record.
            let key = try #require(fluid.installedRevisionKey(for: f.model))
            #expect(key.complete)
            #expect(await fluid.installedRevision(for: f.model) == nil)
        }
    }

    @Test(arguments: [true, false])
    func failedLoadStaysVisibleUntilFilesAreRemoved(english: Bool) throws {
        let f = try Fixture(english: english)
        defer { f.cleanUp() }
        let version: AsrModelVersion = english ? .v2 : .v3
        func reopen() -> FluidAudioModelManager {
            let manager = FluidAudioModelManager(defaults: f.defaults, modelsExist: {
                $0 == version && FileManager.default.fileExists(atPath: f.original.path)
            })
            manager.revisionStore = { _ in f.store }
            return manager
        }
        let fluid = reopen()
        #expect(fluid.installedRevisionKey(for: f.model) != nil)
        fluid.reportLoadFailure(CocoaError(.fileReadCorruptFile), for: version)
        #expect(fluid.revisionEntry(for: f.model) == .needsRepair)
        let restarted = reopen()
        #expect(restarted.revisionEntry(for: f.model) == .needsRepair)
        #expect(!restarted.isFluidAudioModelDownloaded(f.model))
        try FileManager.default.removeItem(at: f.original)
        #expect(restarted.revisionEntry(for: f.model) == nil)
    }

    @Test func damagedFullInstallIsListedWithoutCheckingOrRewritingOnTheMainActor() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let store = try makeStore(f)
        try await store.install(version: .v3, progress: nil)
        let marker = store.baseline.appendingPathComponent("revision")
        let before = try Data(contentsOf: marker)
        let manager = FluidAudioModelManager(defaults: f.defaults, modelsExist: { _ in
            Issue.record("Full V3 lookup must not run synchronous readiness checks")
            return false
        })
        manager.revisionStore = { _ in store }
        try FileManager.default.removeItem(at: store.baseline.appendingPathComponent("parakeet_vocab.json"))
        #expect(manager.revisionEntry(for: f.model) == .needsRepair)
        #expect(try Data(contentsOf: marker) == before)
    }

    @Test(arguments: [false, true])
    func copiedInstallRevalidatesOfflineAndRespectsReadOnlyCache(readOnly: Bool) async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let store = try makeStore(f)
        try await store.install(version: .v3, progress: nil)
        let marker = store.baseline.appendingPathComponent("revision")
        let prior = try Data(contentsOf: marker)
        let destination = f.root.appendingPathComponent("copy")
        try FileManager.default.copyItem(at: store.baseline, to: destination)
        let restored = ParakeetRevisionStore(
            baseline: destination, active: store.active, original: store.original, update: store.update,
            components: store.components, canRefreshBaseline: !readOnly,
            download: { _, _, _, _ in Issue.record("Restored files must stay offline") }
        )
        let fluid = manager(f, restored)
        #expect(await fluid.installedRevision(for: f.model)?.id == store.update?.id)
        #expect(try Data(contentsOf: destination.appendingPathComponent("revision")) == prior)
        #expect(fluid.isFluidAudioModelDownloaded(f.model))
        await fluid.downloadFluidAudioModel(f.model)
        let refreshed = try Data(contentsOf: destination.appendingPathComponent("revision"))
        #expect((prior == refreshed) == readOnly)
        #expect(try Data(contentsOf: marker) == prior)
        #expect(fluid.revisionStatus(for: f.model).installedRevision == store.update?.id)
        #expect(!fluid.needsRepair(f.model))
        try Data("bad".utf8).write(to: destination.appendingPathComponent("parakeet_vocab.json"), options: .atomic)
        #expect(await fluid.installedRevision(for: f.model) == nil)
        #expect(!restored.hasV3)
        #expect(fluid.needsRepair(f.model))
    }

    @Test func nextCatalogueDoesNotInvalidateAnOlderFullInstallation() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let store = try makeStore(f)
        let installed = try #require(store.update)
        try await store.install(version: .v3, progress: nil)
        let approved = ParakeetInstallation(revision: installed, components: store.components)
        let next = ParakeetRevision(commit: "future", encoder: installed.encoder, files: installed.files)
        let future = ParakeetRevisionStore(
            baseline: store.baseline, active: store.active, original: store.original, update: next,
            previousInstallations: [approved],
            download: { _, _, _, _ in Issue.record("Existing V3 must not be replaced") }
        )
        // A catalogue change and a file copy can happen at the same time.
        try Data("old".utf8).write(to: store.baseline.appendingPathComponent("parakeet_vocab.json"), options: .atomic)
        #expect(ParakeetInstallation.bundledRevision(in: store.baseline, supported: [approved])?.id == installed.id)
        let fluid = manager(f, future)
        #expect(await fluid.installedRevision(for: f.model)?.id == installed.id)
        await fluid.checkRevision(for: f.model)
        #expect(fluid.isFluidAudioModelDownloaded(f.model))
        #expect(fluid.revisionStatus(for: f.model).installedRevision == installed.id)
        #expect(!fluid.revisionStatus(for: f.model).updateAvailable)
        #expect(fluid.startRevisionUpdate(f.model) == nil)
        try await future.install(version: .v3, progress: nil)
    }

    @Test func concurrentReadinessChecksAgreeWhenRefreshingTheReceipt() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let store = try makeStore(f)
        try await store.install(version: .v3, progress: nil)
        let marker = store.baseline.appendingPathComponent("revision")
        let previous = try Data(contentsOf: marker)
        try Data("old".utf8).write(to: store.baseline.appendingPathComponent("parakeet_vocab.json"), options: .atomic)
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 { group.addTask { store.hasV3 } }
            for await ready in group { #expect(ready) }
        }
        #expect(try Data(contentsOf: marker) != previous)
    }

    @Test func badReceiptCannotFallThroughToLeftoverLegacyPaths() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let store = try makeStore(f)
        try await store.install(version: .v3, progress: nil)
        for name in ["Encoder.mlmodelc", "Preprocessor.mlmodelc", "Decoder.mlmodelc", "JointDecisionv3.mlmodelc"] {
            try FileManager.default.createDirectory(at: store.baseline.appendingPathComponent(name),
                                                    withIntermediateDirectories: true)
        }
        try Data("unknown".utf8).write(to: store.baseline.appendingPathComponent("revision"))
        #expect(AsrModels.modelsExist(at: store.baseline, version: .v3))
        #expect(!store.hasV3)
        #expect(manager(f, store).installedRevisionKey(for: f.model) == nil)
        #expect(manager(f, store).needsRepair(f.model))
    }

    @Test(arguments: ["{\"0\":", "{}", "{\"0\":2}"])
    func malformedVocabularyOffersV3RepairAndKeepsEnglishAvailable(contents: String) async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let store = try makeStore(f)
        try FileManager.default.createDirectory(at: store.baseline, withIntermediateDirectories: true)
        let vocabulary = store.baseline.appendingPathComponent("parakeet_vocab.json")
        try Data(contents.utf8).write(to: vocabulary)
        let fluid = FluidAudioModelManager(defaults: f.defaults, modelsExist: { _ in true })
        fluid.revisionStore = { _ in store }
        do {
            _ = try await ParakeetRevisionStore.load(
                baseline: store.baseline, encoder: store.baseline.appendingPathComponent(store.original.encoder)
            )
            Issue.record("Malformed vocabulary should fail before loading Core ML")
        } catch {
            #expect((error as? CocoaError)?.code == .fileReadCorruptFile)
            fluid.reportLoadFailure(error, for: .v3)
        }
        #expect(fluid.needsRepair(f.model))
        #expect(!fluid.isFluidAudioModelDownloaded(f.model))
        #expect(fluid.isFluidAudioModelDownloaded(named: "parakeet-tdt-0.6b-v2"))
        let repaired = FluidAudioModelManager(
            defaults: f.defaults, modelsExist: { _ in true },
            resetModels: { version in
                #expect(version == .v3)
                try FileManager.default.removeItem(at: store.baseline)
            }, downloadModels: { version, progress in
                #expect(version == .v3)
                try await store.install(version: .v3, progress: progress)
            }
        )
        repaired.revisionStore = { _ in store }
        await repaired.downloadFluidAudioModel(f.model)
        #expect(!repaired.needsRepair(f.model))
        #expect(manager(f, store).isFluidAudioModelDownloaded(f.model))
    }

    @Test func corruptCompanionNeverReachesCoreML() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        var store = try makeStore(f)
        store.download = { _, path, _, _ in try Data("new".utf8).write(to: path) }
        store.validate = { _, _ in Issue.record("Invalid vocabulary must fail before Core ML") }
        await #expect(throws: CocoaError.self) { try await store.install(version: .v3, progress: nil) }
        #expect(!FileManager.default.fileExists(atPath: store.baseline.path))
    }

    @Test func cancellationDuringValidationLeavesNoPartialInstall() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        var store = try makeStore(f)
        store.validate = { _, _ in withUnsafeCurrentTask { $0?.cancel() } }
        let task = Task { try await store.install(version: .v3, progress: nil) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(!store.hasV3)
        #expect(!FileManager.default.fileExists(atPath: store.baseline.path))
    }
}
#endif
