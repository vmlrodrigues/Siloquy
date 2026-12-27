#if SILOQUY_REDESIGN
import FluidAudio
import Foundation
import Testing
@testable import Siloquy

@MainActor
struct PinnedSpeechTests {
    typealias Fixture = ParakeetRevisionTests.Fixture

    @Test func englishManifestCoversEveryBundleAndBothJSONFiles() throws {
        let f = try Fixture(english: true)
        defer { f.cleanUp() }
        let store = FluidAudioModelManager(defaults: f.defaults).revisionStore(.v2)
        #expect(store.update == nil)
        #expect(store.original.commit == "ee09c569f73759e6d44c9bd16766f477b2b36d39")
        let files = store.original.manifest(including: store.components)
        let paths = ["Encoder", "Preprocessor", "Decoder", "JointDecision"].flatMap { bundle in
            ["coremldata.bin", "model.mil", "weights/weight.bin", "analytics/coremldata.bin", "metadata.json"]
                .map { bundle + ".mlmodelc/" + $0 }
        } + ["config.json", "parakeet_vocab.json"]
        #expect(files.map(\.path).sorted() == paths.sorted())
        #expect(files.reduce(0) { $0 + $1.bytes } == 464_413_250)
        #expect(files.allSatisfy { $0.bytes > 0 && $0.sha256.count == 64 && $0.sha256.allSatisfy(\.isHexDigit) })
    }

    private func englishStore(_ f: Fixture) -> ParakeetRevisionStore {
        var store = f.store
        store.components = [.init(path: "parakeet_vocab.json", bytes: 3, sha256: store.original.files[0].sha256)]
        store.download = { remote, destination, bytes, progress in
            let prefix = "https://huggingface.co/FluidInference/parakeet-tdt-0.6b-v2-coreml/resolve/pinned/"
            let path = destination.lastPathComponent == "parakeet_vocab.json"
                ? "parakeet_vocab.json" : "Encoder.mlmodelc/weights/weight.bin"
            #expect(remote.absoluteString == prefix + path)
            #expect(bytes == 3)
            try Data("old".utf8).write(to: destination)
            progress(1)
        }
        store.validate = { directory, encoder in
            #expect(encoder.lastPathComponent == "Encoder.mlmodelc")
            let vocabulary = try Data(contentsOf: directory.appendingPathComponent("parakeet_vocab.json"))
            let weights = try Data(contentsOf: encoder.appendingPathComponent("weights/weight.bin"))
            #expect(vocabulary == Data("old".utf8))
            #expect(weights == Data("old".utf8))
        }
        return store
    }

    @Test func explicitEnglishInstallAndRepairKeepTheLegacyLayout() async throws {
        let f = try Fixture(english: true)
        defer { f.cleanUp() }
        let store = englishStore(f)
        try FileManager.default.removeItem(at: store.baseline)
        try await store.install(version: .v2, progress: nil)
        #expect(!store.hasBundledReceipt)
        #expect(try Data(contentsOf: f.original) == Data("old".utf8))
        try Data("bad".utf8).write(to: f.original)
        try await store.install(version: .v2, progress: nil)
        #expect(try Data(contentsOf: f.original) == Data("old".utf8))
        #expect(!FileManager.default.fileExists(atPath: store.active.path))
    }

    @Test(arguments: ["weight.bin", "parakeet_vocab.json"])
    func englishRejectsSameSizeCorruptionBeforeTrial(filename: String) async throws {
        let f = try Fixture(english: true)
        defer { f.cleanUp() }
        var store = englishStore(f)
        store.download = { _, destination, _, _ in
            try Data((destination.lastPathComponent == filename ? "bad" : "old").utf8).write(to: destination)
        }
        store.validate = { _, _ in Issue.record("Corrupt files reached the loader") }
        let previous = LocalModelFile(f.original)
        await #expect(throws: CocoaError.self) { try await store.install(version: .v2, progress: nil) }
        #expect(LocalModelFile(f.original) == previous)
    }

    @Test func cancelledEnglishTrialKeepsExistingModel() async throws {
        let f = try Fixture(english: true)
        defer { f.cleanUp() }
        var store = englishStore(f)
        store.validate = { _, _ in withUnsafeCurrentTask { $0?.cancel() } }
        let previous = LocalModelFile(f.original)
        let task = Task { try await store.install(version: .v2, progress: nil) }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(LocalModelFile(f.original) == previous)
    }

    @Test func readOnlyEnglishLoadCannotFetchOrMutateBrokenFiles() async throws {
        let f = try Fixture(english: true)
        defer { f.cleanUp() }
        let fs = FileManager.default
        let directory = f.root.appendingPathComponent(Repo.parakeetV2.folderName)
        let store = ParakeetRevisionStore(
            baseline: directory, active: f.store.active, original: .english, update: nil,
            components: ParakeetRevision.englishComponents, canRefreshBaseline: false,
            download: { _, _, _, _ in Issue.record("Unexpected transfer") }
        )
        await #expect(throws: CocoaError.self) { _ = try await store.loadV2() }
        #expect(!fs.fileExists(atPath: directory.path))
        for bundle in ["Encoder", "Preprocessor", "Decoder", "JointDecision"] {
            try fs.createDirectory(at: directory.appendingPathComponent(bundle + ".mlmodelc"),
                                   withIntermediateDirectories: true)
        }
        let vocabulary = directory.appendingPathComponent("parakeet_vocab.json")
        try Data("{}".utf8).write(to: vocabulary)
        #expect(AsrModels.modelsExist(at: directory, version: .v2))
        do {
            _ = try await store.loadV2()
            Issue.record("An empty vocabulary must fail offline")
        } catch {
            #expect((error as? CocoaError)?.code == .fileReadCorruptFile)
            let manager = FluidAudioModelManager(defaults: f.defaults, modelsExist: { _ in true })
            manager.reportLoadFailure(error, for: .v2)
            #expect(manager.needsRepair(f.model))
        }
        await #expect(throws: CocoaError.self) { try await store.install(version: .v2, progress: nil) }
        #expect(try Data(contentsOf: vocabulary) == Data("{}".utf8))
    }

    @Test func installedEnglishIsReusedWithoutAnotherTransfer() async throws {
        let f = try Fixture(english: true)
        defer { f.cleanUp() }
        let manager = FluidAudioModelManager(defaults: f.defaults, modelsExist: { $0 == .v2 },
            downloadModels: { _, _ in Issue.record("An existing model was downloaded again") })
        await manager.downloadFluidAudioModel(f.model)
        #expect(manager.isFluidAudioModelDownloaded(f.model))
    }

    @Test func allWhisperDownloadsAndEncodersUseTheApprovedSnapshot() throws {
        let models = TranscriptionModelRegistry.appModels.compactMap { $0 as? WhisperModel }
        #expect(WhisperRevision.catalogue.map(\.name).sorted() == models.map(\.name).sorted())
        let prefix = "https://huggingface.co/ggerganov/whisper.cpp/resolve/5359861c739e955e79d9a303bcbc70fb988958b1/"
        for model in models {
            let revision = try #require(WhisperRevision.named(model.name))
            #expect(revision.modelURL.absoluteString == prefix + model.filename)
            if model.name == "ggml-large-v3-turbo-q5_0" {
                #expect(revision.encoder == nil)
                #expect(revision.encoderURL == nil)
                #expect(revision.model.bytes == 574_041_195)
                #expect(revision.model.sha256 == "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2")
            } else {
                #expect(revision.encoderURL?.absoluteString == prefix + model.name + "-encoder.mlmodelc.zip")
            }
            for file in [revision.model, revision.encoder].compactMap({ $0 }) {
                #expect(file.bytes > 0 && file.sha256.count == 64 && file.sha256.allSatisfy(\.isHexDigit))
            }
            let plan = DevSpeechPreparation(model: model, languages: [], requiresDownload: true)
            #expect(plan.downloadSize == model.size)
            #expect(plan.estimatedBytes == revision.downloadBytes)
        }
    }

    @Test func previousWhisperThresholdsAndExactTinySizesRemainUsable() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in ["ggml-tiny", "ggml-tiny.en", "ggml-large-v3-turbo"] {
            let revision = try #require(WhisperRevision.named(name))
            let url = root.appendingPathComponent(name + ".bin")
            try Data([0x6c, 0x6d, 0x67, 0x67]).write(to: url)
            let file = try FileHandle(forWritingTo: url)
            let length = name.hasPrefix("ggml-tiny") ? revision.model.bytes : 1_500 << 20
            try file.truncate(atOffset: UInt64(length))
            try file.close()
            let manager = WhisperModelManager(modelsDirectory: root)
            manager.loadAvailableModels()
            #expect(manager.isUsable(name))
        }
    }

    @Test func unknownParakeetCannotUseTheMultilingualDownload() async throws {
        let f = try Fixture(english: true)
        defer { f.cleanUp() }
        let model = FluidAudioModel(name: "unsupported", displayName: "Unknown", description: "", size: "",
                                    speed: 0, accuracy: 0, ramUsage: 0, supportedLanguages: [:])
        let manager = FluidAudioModelManager(defaults: f.defaults, modelsExist: { _ in true },
            resetModels: { _ in Issue.record("Unexpected reset") },
            downloadModels: { _, _ in Issue.record("Unexpected download") })
        #expect(!manager.isFluidAudioModelDownloaded(model))
        await manager.downloadFluidAudioModel(model)
        #expect(manager.downloadError(for: model) != nil)
        #expect(manager.isFluidAudioModelDownloaded(named: DictationLanguage.parakeetV3))
    }

    @Test func uncataloguedWhisperCannotStartADownload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = WhisperModelManager(modelsDirectory: root)
        let model = WhisperModel(name: "ggml-unreviewed", displayName: "Unknown", supportedLanguages: [:],
                                 description: "", speed: 0, accuracy: 0, ramUsage: 0)
        await manager.downloadModel(model)
        #expect(manager.availableModels.isEmpty && manager.downloadProgress.isEmpty)
        #expect(manager.downloadErrors[model.name] != nil)
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }
}
#endif
