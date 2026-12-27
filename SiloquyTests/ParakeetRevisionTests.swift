#if SILOQUY_REDESIGN
import FluidAudio
import Foundation
import Testing
import os
@testable import Siloquy

@MainActor
struct ParakeetRevisionTests {
    struct Fixture {
        let model: FluidAudioModel
        let defaults: UserDefaults
        let root: URL
        let store: ParakeetRevisionStore
        let original: URL

        init(english: Bool = false) throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            self.root = root
            let modelName = english ? "parakeet-tdt-0.6b-v2" : "parakeet-tdt-0.6b-v3"
            model = try #require(TranscriptionModelRegistry.appModels.first { $0.name == modelName } as? FluidAudioModel)
            defaults = try #require(UserDefaults(suiteName: root.lastPathComponent))
            let old = ParakeetRevision(
                commit: "pinned", encoder: "Encoder.mlmodelc",
                files: [.init(path: "weights/weight.bin", bytes: 3, sha256: "cba06b5736faf67e54b07b561eae94395e774c517a7d910a54369e1263ccfbd4")]
            )
            let new = ParakeetRevision(
                commit: "pinned", encoder: "Encoder_v2.mlmodelc",
                files: [.init(path: "weights/weight.bin", bytes: 3, sha256: "11507a0e2f5e69d5dfa40a62a1bd7b6ee57e6bcd85c67c9b8431b36fff21c437")]
            )
            let baseline = root.appendingPathComponent("shared")
            original = baseline.appendingPathComponent("Encoder.mlmodelc/weights/weight.bin")
            try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("old".utf8).write(to: original)
            if !english {
                let vocabulary = Dictionary(uniqueKeysWithValues: (0..<AsrModelVersion.v3.blankId).map { ($0, "token") })
                try JSONEncoder().encode(vocabulary).write(
                    to: baseline.appendingPathComponent(ModelNames.ASR.vocabularyFile)
                )
            }
            store = ParakeetRevisionStore(
                baseline: baseline, active: root.appendingPathComponent("Dev/active"),
                original: old, update: english ? nil : new,
                download: { url, destination, bytes, progress in
                    #expect(url.path.hasSuffix("/resolve/pinned/Encoder_v2.mlmodelc/weights/weight.bin"))
                    #expect(bytes == 3)
                    progress(0.5)
                    try Data("new".utf8).write(to: destination)
                },
                validate: { _, encoder in
                    let weights = try Data(contentsOf: encoder.appendingPathComponent("weights/weight.bin"))
                    #expect(weights == Data("new".utf8))
                }
            )
        }

        @MainActor
        func manager(using fixture: ParakeetRevisionStore? = nil) -> FluidAudioModelManager {
            let manager = FluidAudioModelManager(defaults: defaults, modelsExist: { _ in true })
            manager.revisionStore = { _ in fixture ?? store }
            return manager
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: root.lastPathComponent)
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test func pinnedEncoderMetadataDistinguishesModelsAndRevisions() {
        #expect(ParakeetRevision.english.files.last?.sha256 != ParakeetRevision.multilingual.files.last?.sha256)
        #expect(ParakeetRevision.multilingual.id != FluidAudioModelManager.multilingualRevisionID)
        #expect(ParakeetRevision.multilingualInt8.bytes == 595_214_702)
        #expect(ParakeetRevision.multilingualInt8.files.allSatisfy { $0.sha256.count == 64 })
    }

    @Test(arguments: [false, true])
    func installedRevisionOnlyIdentifiesVerifiedOriginalFiles(english: Bool) async throws {
        let f = try Fixture(english: english)
        defer { f.cleanUp() }
        let manager = f.manager()
        let key = try #require(manager.installedRevisionKey(for: f.model))
        let prior = manager.revisionStatus(for: f.model)
        async let first = manager.installedRevision(for: f.model)
        async let second = manager.installedRevision(for: f.model)
        let result = await (first, second)
        #expect(result.0?.id == f.store.original.id)
        #expect(result.1?.id == f.store.original.id)
        #expect(manager.revisionStatus(for: f.model) == prior)
        #expect(manager.startRevisionUpdate(f.model) == nil)

        // A completed update scan may remember the original's name even
        // after another app has replaced its weights at the same path.
        await manager.checkRevision(for: f.model)
        for contents in ["bad", "unknown export"] {
            try Data(contents.utf8).write(to: f.original, options: .atomic)
            let replaced = try #require(manager.installedRevisionKey(for: f.model))
            #expect(replaced != key)
            #expect(await manager.installedRevision(for: f.model) == nil)
            #expect(manager.downloadError(for: f.model) == nil)
        }
        manager.reportLoadFailure(CocoaError(.fileReadCorruptFile), for: english ? .v2 : .v3)
        #expect(manager.installedRevisionKey(for: f.model) == nil)
    }

    @Test(arguments: [false, true])
    func unknownOriginalIsReadOnceUntilRetryOrReplacement(english: Bool) async throws {
        let f = try Fixture(english: english)
        defer { f.cleanUp() }
        try Data("bad".utf8).write(to: f.original, options: .atomic)
        let manager = f.manager()
        let reads = OSAllocatedUnfairLock(initialState: 0)
        let verify = manager.matchesOriginal
        manager.matchesOriginal = { revision, files in
            reads.withLock { $0 += 1 }
            return try verify(revision, files)
        }

        async let first = manager.installedRevision(for: f.model)
        async let second = manager.installedRevision(for: f.model)
        let results = await (first, second)
        #expect(results.0 == nil && results.1 == nil)
        #expect(await manager.installedRevision(for: f.model) == nil)
        #expect(reads.withLock { $0 } == 1)

        if english {
            await manager.checkRevision(for: f.model)
        } else {
            let g = try GemmaUpdateTests.Fixture()
            defer { g.cleanUp() }
            await ModelUpdateNotice.check(gemma: g.service, fluid: manager)
            #expect(reads.withLock { $0 } == 1)
            #expect(ModelUpdate.parakeet.phase(gemma: g.service, fluid: manager) == .checkFailed)
            await ModelUpdate.parakeet.check(gemma: g.service, fluid: manager)
        }
        #expect(await manager.installedRevision(for: f.model) == nil)
        #expect(reads.withLock { $0 } == 2)
        #expect(!manager.revisionStatus(for: f.model).updateAvailable)

        // A replacement at the same path and size must invalidate the miss.
        try Data("old".utf8).write(to: f.original, options: .atomic)
        #expect(await manager.installedRevision(for: f.model)?.id == f.store.original.id)
        await manager.checkRevision(for: f.model)
        #expect(reads.withLock { $0 } == 3)
        #expect(manager.revisionStatus(for: f.model).updateAvailable == !english)
    }

    @Test func cancelledOrUnreadableOriginalIsRetriedWithoutAFileChange() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let manager = f.manager()
        let verify = manager.matchesOriginal
        manager.matchesOriginal = { _, _ in throw CancellationError() }
        #expect(await manager.installedRevision(for: f.model) == nil)
        manager.matchesOriginal = { _, _ in throw CocoaError(.fileReadNoPermission) }
        #expect(await manager.installedRevision(for: f.model) == nil)
        manager.matchesOriginal = verify
        #expect(await manager.installedRevision(for: f.model)?.id == f.store.original.id)
    }

    @Test func englishAndUnknownWeightsAreNeverReplaced() async throws {
        let f = try Fixture(english: true)
        defer { f.cleanUp() }
        let manager = f.manager()
        await manager.checkRevision(for: f.model)
        let status = manager.revisionStatus(for: f.model)
        #expect(status.installedRevision == f.store.original.id)
        #expect(!status.updateAvailable)
        #expect(manager.startRevisionUpdate(f.model) == nil)

        let v3 = try Fixture()
        defer { v3.cleanUp() }
        try Data("xyz".utf8).write(to: v3.original, options: .atomic)
        let unknown = v3.manager()
        await unknown.checkRevision(for: v3.model)
        #expect(unknown.revisionStatus(for: v3.model).installedRevision == nil)
        #expect(unknown.startRevisionUpdate(v3.model) == nil)
        #expect(unknown.isFluidAudioModelDownloaded(v3.model))
    }

    @Test func explicitUpdateSurvivesRelaunchAndRestoresWithoutChangingSharedFiles() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let manager = f.manager()
        await manager.checkRevision(for: f.model)
        let initial = try #require(manager.installedRevisionKey(for: f.model))
        #expect(await manager.installedRevision(for: f.model)?.id == f.store.original.id)
        #expect(manager.revisionStatus(for: f.model).updateAvailable)
        #expect(f.store.activeRevision == nil)
        let task = try #require(manager.startRevisionUpdate(f.model))
        #expect(manager.startRevisionUpdate(f.model) == nil)
        #expect(manager.isFluidAudioModelDownloaded(f.model))
        await task.value
        #expect(manager.installedRevisionKey(for: f.model) != initial)
        #expect(await manager.installedRevision(for: f.model)?.id == f.store.update?.id)
        #expect(manager.revisionStatus(for: f.model).installedRevision == f.store.update?.id)
        #expect(!manager.revisionStatus(for: f.model).updateAvailable)
        #expect(try Data(contentsOf: f.original) == Data("old".utf8))

        let restarted = f.manager()
        await restarted.checkRevision(for: f.model)
        #expect(restarted.revisionStatus(for: f.model).canRestore)
        try restarted.restoreOriginalRevision(f.model)
        #expect(manager.installedRevisionKey(for: f.model) == initial)
        #expect(await manager.installedRevision(for: f.model)?.id == f.store.original.id)
        #expect(restarted.revisionStatus(for: f.model).updateAvailable)
        #expect(f.store.activeRevision == nil)
        #expect(try Data(contentsOf: f.original) == Data("old".utf8))
    }

    @Test(arguments: [false, true])
    func malformedVocabularyBlocksInitialAndCachedUpdateOffers(afterCheck: Bool) async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        var store = f.store
        store.download = { _, _, _, _ in Issue.record("An encoder cannot repair vocabulary") }
        let manager = f.manager(using: store)
        if afterCheck {
            await manager.checkRevision(for: f.model)
            #expect(manager.revisionStatus(for: f.model).updateAvailable)
        }
        let vocab = store.baseline.appendingPathComponent(ModelNames.ASR.vocabularyFile)
        try Data("{\"0\":".utf8).write(to: vocab, options: .atomic)
        if !afterCheck { await manager.checkRevision(for: f.model) }
        #expect(manager.startRevisionUpdate(f.model) == nil)
        #expect(!manager.revisionStatus(for: f.model).updateAvailable)
        #expect(manager.needsRepair(f.model))
        #expect(!manager.isFluidAudioModelDownloaded(f.model))
        #expect(manager.isFluidAudioModelDownloaded(named: "parakeet-tdt-0.6b-v2"))
        #expect(store.activeRevision == nil)
    }

    @Test func sharedVocabularyFailureDuringTrialRequiresRepairInsteadOfRetry() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        var store = f.store
        store.validate = { baseline, _ in
            let vocab = baseline.appendingPathComponent(ModelNames.ASR.vocabularyFile)
            try Data("{}".utf8).write(to: vocab, options: .atomic)
            _ = try ParakeetInstallation.vocabulary(in: baseline, version: .v3)
        }
        let manager = f.manager(using: store)
        await manager.checkRevision(for: f.model)
        let task = try #require(manager.startRevisionUpdate(f.model))
        await task.value
        #expect(manager.needsRepair(f.model))
        #expect(!manager.revisionStatus(for: f.model).updateAvailable)
        #expect(manager.startRevisionUpdate(f.model) == nil)
        #expect(store.activeRevision == nil)
    }

    @Test(arguments: [URLError.Code.networkConnectionLost, .timedOut, .notConnectedToInternet])
    func interruptedConnectionRequiresManualRetry(_ code: URLError.Code) async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        var store = f.store
        store.download = { _, _, _, _ in throw URLError(code) }
        let manager = f.manager(using: store)
        await manager.checkRevision(for: f.model)
        let task = try #require(manager.startRevisionUpdate(f.model))
        await task.value
        await manager.checkRevision(for: f.model)
        let status = manager.revisionStatus(for: f.model)
        #expect(!status.isUpdating)
        #expect(status.error?.contains("network") == true)
        #expect(status.updateAvailable)
        #expect(f.store.activeRevision == nil)
        manager.revisionStore = { _ in f.store }
        let retry = try #require(manager.startRevisionUpdate(f.model))
        await retry.value
        #expect(manager.revisionStatus(for: f.model).canRestore)
        #expect(manager.revisionStatus(for: f.model).error == nil)
    }

    @Test(arguments: [true, false])
    func badDigestOrFailedTrialPreservesOriginal(badDigest: Bool) async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        var store = f.store
        if badDigest {
            store.download = { _, destination, _, _ in try Data("bad".utf8).write(to: destination) }
        }
        store.validate = { _, _ in
            #expect(!badDigest, "An unknown digest must never reach Core ML")
            throw CocoaError(.fileReadCorruptFile)
        }
        let manager = f.manager(using: store)
        await manager.checkRevision(for: f.model)
        let task = try #require(manager.startRevisionUpdate(f.model))
        await task.value
        #expect(manager.revisionStatus(for: f.model).error != nil)
        #expect(manager.revisionStatus(for: f.model).updateAvailable)
        #expect(manager.downloadError(for: f.model) == nil)
        #expect(manager.isFluidAudioModelDownloaded(f.model))
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.active.deletingLastPathComponent().path).isEmpty)
        #expect(try Data(contentsOf: f.original) == Data("old".utf8))
    }

    @Test(.timeLimit(.minutes(1))) func cancellingTrialLeavesOriginalUsable() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        var store = f.store
        let (ready, signal) = AsyncStream.makeStream(of: Void.self)
        store.validate = { _, _ in
            signal.finish()
            try await Task.sleep(for: .seconds(30))
        }
        let manager = f.manager(using: store)
        await manager.checkRevision(for: f.model)
        let task = try #require(manager.startRevisionUpdate(f.model))
        for await _ in ready {}
        #expect(manager.isFluidAudioModelDownloaded(f.model))
        #expect(manager.revisionStatus(for: f.model).isUpdating)
        #expect(await manager.installedRevision(for: f.model)?.id == f.store.original.id)
        #expect(store.activeRevision == nil)
        manager.cancelRevisionUpdate(f.model)
        await task.value
        #expect(manager.revisionStatus(for: f.model).error == nil)
        #expect(manager.revisionStatus(for: f.model).updateAvailable)
        #expect(store.activeRevision == nil)
        #expect(try Data(contentsOf: f.original) == Data("old".utf8))
    }

    @Test func aReplacedFileInvalidatesTheReceipt() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let manager = f.manager()
        await manager.checkRevision(for: f.model)
        let task = try #require(manager.startRevisionUpdate(f.model))
        await task.value
        try #require(f.store.activeRevision != nil)
        #expect(await manager.installedRevision(for: f.model)?.id == f.store.update?.id)
        let weights = f.store.active.appendingPathComponent("Encoder_v2.mlmodelc/weights/weight.bin")
        try Data("bad".utf8).write(to: weights, options: .atomic)
        #expect(await manager.installedRevision(for: f.model)?.id == f.store.original.id)
        #expect(f.store.activeRevision == nil)
        #expect(manager.revisionStatus(for: f.model).updateAvailable)
        #expect(manager.revisionStatus(for: f.model).error != nil)
        #expect(manager.isFluidAudioModelDownloaded(f.model))
    }

    @Test(arguments: [false, true])
    func copyingAnOptInUpdateKeepsItActiveAcrossCatalogueChanges(newCatalogue: Bool) async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let manager = f.manager()
        let installed = try #require(f.store.update)
        await manager.checkRevision(for: f.model)
        let task = try #require(manager.startRevisionUpdate(f.model))
        await task.value
        let copied = f.root.appendingPathComponent("migrated")
        try FileManager.default.copyItem(at: f.store.active, to: copied)
        let next = ParakeetRevision(commit: "future", encoder: installed.encoder, files: installed.files)
        let migrated = ParakeetRevisionStore(
            baseline: f.store.baseline, active: copied, original: f.store.original,
            update: newCatalogue ? next : installed,
            previousInstallations: [.init(revision: installed, components: [])],
            download: { _, _, _, _ in Issue.record("A local restore should never download") }
        )
        let before = try Data(contentsOf: copied.appendingPathComponent("revision"))
        let reopened = f.manager(using: migrated)
        #expect(await reopened.installedRevision(for: f.model)?.id == installed.id)
        #expect(try Data(contentsOf: copied.appendingPathComponent("revision")) == before)
        await reopened.checkRevision(for: f.model)
        let status = reopened.revisionStatus(for: f.model)
        #expect(status.installedRevision == installed.id)
        #expect(!status.updateAvailable && status.error == nil)
        #expect(status.canRestore)
        #expect(reopened.startRevisionUpdate(f.model) == nil)
        #expect(try Data(contentsOf: copied.appendingPathComponent("revision")) != before)
        try reopened.restoreOriginalRevision(f.model)
        #expect(reopened.revisionStatus(for: f.model).installedRevision == f.store.original.id)
        #expect(try Data(contentsOf: f.original) == Data("old".utf8))
    }

    @Test func firstDictationCanSeedDevCacheAfterRevisionCheck() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let manager = f.manager()
        await manager.checkRevision(for: f.model)
        let privateDirectory = f.root.appendingPathComponent("Dev/original")
        try FileManager.default.createDirectory(at: privateDirectory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: f.store.baseline, to: privateDirectory)
        let local = ParakeetRevisionStore(
            baseline: privateDirectory, active: f.store.active, original: f.store.original,
            update: f.store.update, download: f.store.download, validate: f.store.validate
        )
        manager.revisionStore = { _ in local }
        let task = try #require(manager.startRevisionUpdate(f.model))
        await task.value
        #expect(manager.revisionStatus(for: f.model).canRestore)
        try manager.restoreOriginalRevision(f.model)
        #expect(try Data(contentsOf: f.original) == Data("old".utf8))
    }

    @Test func changingTheOriginalDuringTrialPreventsActivation() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        var store = f.store
        store.validate = { [file = f.original] _, _ in
            try Data("xyz".utf8).write(to: file, options: .atomic)
        }
        let manager = f.manager(using: store)
        await manager.checkRevision(for: f.model)
        let task = try #require(manager.startRevisionUpdate(f.model))
        await task.value
        #expect(store.activeRevision == nil)
        #expect(manager.revisionStatus(for: f.model).error != nil)
        #expect(try Data(contentsOf: f.original) == Data("xyz".utf8))
    }

    @Test(.timeLimit(.minutes(1))) func canCancelWhileWaitingForRecordingToFinish() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        var store = f.store
        store.validate = { _, _ in Issue.record("A trial must wait while recording") }
        let manager = f.manager(using: store)
        manager.isIdle = { false }
        await manager.checkRevision(for: f.model)
        let task = try #require(manager.startRevisionUpdate(f.model))
        while manager.revisionStatus(for: f.model).isUpdating,
              !manager.revisionStatus(for: f.model).isWaitingForIdle { await Task.yield() }
        #expect(manager.revisionStatus(for: f.model).isWaitingForIdle)
        manager.cancelRevisionUpdate(f.model)
        await task.value
        #expect(!manager.revisionStatus(for: f.model).isWaitingForIdle)
        #expect(manager.revisionStatus(for: f.model).updateAvailable)
        #expect(store.activeRevision == nil)
    }

    @Test(.timeLimit(.minutes(1))) func recordingDuringTrialDefersActivationAndPreventsRollback() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let manager = f.manager()
        var checks = 0
        manager.isIdle = { checks += 1; return checks == 1 }
        await manager.checkRevision(for: f.model)
        let task = try #require(manager.startRevisionUpdate(f.model))
        while manager.revisionStatus(for: f.model).isUpdating,
              !manager.revisionStatus(for: f.model).isWaitingForIdle { await Task.yield() }
        #expect(manager.revisionStatus(for: f.model).isWaitingForIdle)
        #expect(f.store.activeRevision == nil)
        manager.isIdle = { true }
        await task.value
        #expect(manager.revisionStatus(for: f.model).canRestore)
        manager.isIdle = { false }
        #expect(throws: (any Error).self) { try manager.restoreOriginalRevision(f.model) }
        #expect(f.store.activeRevision != nil)
    }

    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func supersededLoadCannotReturnOrInvalidateAnOlderRevision(failing: Bool) async throws {
        let cache = ParakeetModelCache<String>()
        let (started, begin) = AsyncStream.makeStream(of: Void.self)
        let (hold, release) = AsyncStream.makeStream(of: Void.self)
        var selected: String?
        let first = Task {
            try await cache.models(for: .v3, revision: { selected }) {
                begin.finish()
                for await _ in hold {}
                if failing { throw CocoaError(.fileReadCorruptFile) }
                return "original"
            }
        }
        for await _ in started {}
        selected = "updated"
        let updated = try await cache.models(for: .v3, revision: { selected }) { "updated" }
        #expect(updated == "updated")
        release.finish()
        let staleResult = try await first.value
        #expect(staleResult == "updated")
        let cached = try await cache.models(for: .v3, revision: { selected }) { "unexpected" }
        #expect(cached == "updated")
        selected = nil
        let restored = try await cache.models(for: .v3, revision: { selected }) { "restored" }
        #expect(restored == "restored")
    }
}
#endif
