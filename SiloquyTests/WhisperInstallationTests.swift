#if SILOQUY_REDESIGN
import Foundation
import Testing
@testable import Siloquy

struct WhisperInstallationTests {
    // A ZIP containing just ggml-fixture-encoder.mlmodelc/model.mil ("graph").
    private static let archive = Data(base64Encoded:
        "UEsDBBQAAAAAAAAAIQDcBUUJBQAAAAUAAAAnAAAAZ2dtbC1maXh0dXJlLWVuY29kZXIubWxtb2RlbGMvbW9kZWwubWlsZ3JhcGhQSwEC" +
        "FAMUAAAAAAAAACEA3AVFCQUAAAAFAAAAJwAAAAAAAAAAAAAAgAEAAAAAZ2dtbC1maXh0dXJlLWVuY29kZXIubWxtb2RlbGMvbW9kZWwu" +
        "bWlsUEsFBgAAAAABAAEAVQAAAEoAAAAAAA==")!

    private struct Fixture: Sendable {
        let root: URL
        let binary: URL
        let encoder: URL
        let revision: WhisperRevision

        init(paired: Bool = true) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            binary = root.appendingPathComponent("ggml-fixture.bin")
            encoder = root.appendingPathComponent("ggml-fixture-encoder.mlmodelc")
            revision = WhisperRevision(
                name: "ggml-fixture",
                model: .init(bytes: 3, sha256: "11507a0e2f5e69d5dfa40a62a1bd7b6ee57e6bcd85c67c9b8431b36fff21c437"),
                encoder: paired ? .init(bytes: 181, sha256: "ad89c15dc9cb91f0ff22d6fdd88fa7a76642fd02753f0a825a259f7cad438676") : nil
            )
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data("old".utf8).write(to: binary)
            if paired {
                try FileManager.default.createDirectory(at: encoder, withIntermediateDirectories: true)
                try Data("original".utf8).write(to: encoder.appendingPathComponent("model.mil"))
            }
        }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }

        func checkOriginalEncoder() throws {
            #expect(try Data(contentsOf: encoder.appendingPathComponent("model.mil")) == Data("original".utf8))
        }

        func checkOriginalPair() throws {
            #expect(try Data(contentsOf: binary) == Data("old".utf8))
            try checkOriginalEncoder()
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
        }

        var download: WhisperRevision.Download {
            { url, path, bytes, progress in
                let zip = url == revision.encoderURL
                #expect(url == revision.modelURL || zip)
                #expect(url.lastPathComponent == path.lastPathComponent)
                let data = zip ? WhisperInstallationTests.archive : Data("new".utf8)
                #expect(bytes == data.count)
                try data.write(to: path)
                progress(1)
            }
        }
    }

    @Test(arguments: [false, true])
    func onlyPublishesAfterValidation(paired: Bool) async throws {
        let f = try Fixture(paired: paired)
        defer { f.cleanUp() }
        let installed = try await f.revision.install(in: f.root, download: f.download, validate: { staged in
            #expect(staged != f.binary)
            let weights = try Data(contentsOf: staged)
            let previous = try Data(contentsOf: f.binary)
            #expect(weights == Data("new".utf8) && previous == Data("old".utf8))
            if paired {
                try f.checkOriginalEncoder()
                let file = staged.deletingLastPathComponent().appendingPathComponent(f.encoder.lastPathComponent + "/model.mil")
                let graph = try Data(contentsOf: file)
                #expect(graph == Data("graph".utf8))
            }
        }, progress: { value in #expect((0...1).contains(value)) })
        #expect(installed.isCoreMLDownloaded == paired)
        #expect(try Data(contentsOf: f.binary) == Data("new".utf8))
        if paired {
            #expect(try Data(contentsOf: f.encoder.appendingPathComponent("model.mil")) == Data("graph".utf8))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path).count == (paired ? 2 : 1))
    }

    enum Damage: CaseIterable { case truncated, weights, archive, transport }

    @Test(arguments: Damage.allCases)
    func rejectsDamagedDownloadsBeforeLoading(damage: Damage) async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        await #expect(throws: (any Error).self) {
            _ = try await f.revision.install(in: f.root, download: { url, path, bytes, progress in
                if url == f.revision.encoderURL {
                    #expect(damage == .archive || damage == .transport)
                    if damage == .transport { throw URLError(.networkConnectionLost) }
                    var data = Self.archive
                    data[0] ^= 1
                    try data.write(to: path)
                } else if damage == .truncated || damage == .weights {
                    try Data((damage == .truncated ? "ne" : "bad").utf8).write(to: path)
                } else {
                    try await f.download(url, path, bytes, progress)
                }
            }, validate: { _ in Issue.record("Unverified download reached whisper.cpp") }, progress: { _ in })
        }
        try f.checkOriginalPair()
    }

    enum Failure: CaseIterable { case load, cancellation, changedDuringTrial }

    @Test(arguments: Failure.allCases)
    func failedTrialLeavesInstalledPairUntouched(failure: Failure) async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        let task = Task {
            try await f.revision.install(in: f.root, download: f.download, validate: { url in
                switch failure {
                case .load: throw VoiceInkEngineError.modelLoadFailed
                case .cancellation: withUnsafeCurrentTask { $0?.cancel() }
                case .changedDuringTrial: try Data("bad".utf8).write(to: url, options: .atomic)
                }
            }, progress: { _ in })
        }
        do {
            _ = try await task.value
            Issue.record("Invalid trial was committed")
        } catch {
            switch failure {
            case .load: #expect(error is VoiceInkEngineError)
            case .cancellation: #expect(error is CancellationError)
            case .changedDuringTrial: #expect((error as? CocoaError)?.code == .fileReadCorruptFile)
            }
        }
        try f.checkOriginalPair()
    }

    @Test func failedBinaryReplacementRestoresPreviousEncoder() async throws {
        let f = try Fixture()
        defer { f.cleanUp() }
        // A directory blocks the final rename, after the encoder has moved.
        try FileManager.default.removeItem(at: f.binary)
        try FileManager.default.createDirectory(at: f.binary, withIntermediateDirectories: true)
        await #expect(throws: POSIXError.self) {
            _ = try await f.revision.install(in: f.root, download: f.download, validate: { _ in }, progress: { _ in })
        }
        try f.checkOriginalEncoder()
    }

    @Test func replacingDevLinkDoesNotWriteThroughToSharedWeights() async throws {
        let f = try Fixture(paired: false)
        defer { f.cleanUp() }
        let shared = f.root.appendingPathComponent("shared")
        try FileManager.default.moveItem(at: f.binary, to: shared)
        try FileManager.default.createSymbolicLink(at: f.binary, withDestinationURL: shared)
        _ = try await f.revision.install(in: f.root, download: f.download, validate: { _ in }, progress: { _ in })
        #expect(try Data(contentsOf: shared) == Data("old".utf8))
        #expect(try Data(contentsOf: f.binary) == Data("new".utf8))
    }
}
#endif
