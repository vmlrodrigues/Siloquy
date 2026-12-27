#if LOCAL_BUILD && SILOQUY_REDESIGN
import FluidAudio
import Foundation
import Testing
@testable import Siloquy

struct ParakeetTrialTests {
    private actor Probe {
        struct Call: Sendable {
            let variant: ParakeetTrial.Variant
            let samples: [Float]
            let hint: Language?
        }
        private(set) var loads: [ParakeetTrial.Variant] = []
        private(set) var calls: [Call] = []

        func load(_ variant: ParakeetTrial.Variant, failFirst: Bool = false) throws -> ParakeetTrial.Decode {
            loads.append(variant)
            if failFirst && loads.count == 1 { throw CocoaError(.fileReadNoSuchFile) }
            return { samples, hint in
                await self.record(Call(variant: variant, samples: samples, hint: hint))
                return variant.rawValue
            }
        }

        private func record(_ call: Call) { calls.append(call) }
    }

    @Test func sameAudioUsesIndependentWarmEnginesAndProductionHints() async throws {
        let probe = Probe()
        let trial = ParakeetTrial { try await probe.load($0) }
        let samples: [Float] = [0.25, -0.5, 0.125]
        for variant in ParakeetTrial.Variant.allCases {
            try await trial.prepare(variant)
            try await trial.prepare(variant)
            let result = try await trial.transcribe(samples, variant: variant, language: "en")
            #expect(result.text == variant.rawValue)
            #expect(result.milliseconds >= 0 && result.milliseconds.isFinite)
        }
        _ = try await trial.transcribe(samples, variant: .original, language: "pt")
        _ = try await trial.transcribe(samples, variant: .revised, language: "pt")
        let loads = await probe.loads
        #expect(loads == [.english, .original, .revised])
        let calls = await probe.calls
        let warmups = calls.filter { $0.samples.count == 16_000 }
        #expect(warmups.map(\.variant) == [.english, .original, .revised])
        #expect(warmups.allSatisfy { $0.samples.allSatisfy { $0 == 0 } })
        let takes = calls.filter { $0.samples.count != 16_000 }
        #expect(takes.map(\.hint) == [nil, .english, .english, .portuguese, .portuguese])
        let padded = samples + [Float](repeating: 0, count: 16_000)
        #expect(takes.allSatisfy { $0.samples == padded })
    }

    @Test func paddingNeverCreatesAnotherInferenceWindow() async throws {
        let probe = Probe()
        let trial = ParakeetTrial { try await probe.load($0) }
        for count in [224_000, 224_001, 240_000, 320_000] {
            let audio = [Float](repeating: 0.25, count: count)
            _ = try await trial.transcribe(audio, variant: .original, language: "pt")
        }
        let calls = await probe.calls
        #expect(calls.map { $0.samples.count } == [16_000, 240_000, 224_001, 240_000, 320_000])
    }

    @Test func failedPreparationCanBeRetriedAndConcurrentCallsShareWarmup() async throws {
        let probe = Probe()
        let trial = ParakeetTrial { try await probe.load($0, failFirst: true) }
        await #expect(throws: CocoaError.self) { try await trial.prepare(.english) }
        async let first: Void = trial.prepare(.english)
        async let second: Void = trial.prepare(.english)
        _ = try await (first, second)
        let loads = await probe.loads
        let calls = await probe.calls
        #expect(loads == [.english, .english])
        #expect(calls.count == 1)
    }

    @Test func verificationRejectsUnknownWeightsAndReadsFallbackWithoutReplacingFiles() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let dev = root.appendingPathComponent("Dev")
        let installed = root.appendingPathComponent("installed")
        let files = ParakeetTrial.Files(testDirectory: root, dev: dev, installed: installed)
        let revision = ParakeetRevision(commit: "test", encoder: "Encoder.mlmodelc", files: [
            .init(path: "weight.bin", bytes: 3, sha256: "11507a0e2f5e69d5dfa40a62a1bd7b6ee57e6bcd85c67c9b8431b36fff21c437")
        ])
        for location in [dev, installed] {
            let directory = location.appendingPathComponent(revision.encoder)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data((location == dev ? "bad" : "new").utf8).write(to: directory.appendingPathComponent("weight.bin"))
        }
        let selected = try await files.verified(revision, in: [dev, installed])
        #expect(selected == installed)
        await #expect(throws: CocoaError.self) { try await files.verified(revision, in: [dev]) }
        #expect(try Data(contentsOf: dev.appendingPathComponent("Encoder.mlmodelc/weight.bin")) == Data("bad".utf8))
        #expect(try Data(contentsOf: installed.appendingPathComponent("Encoder.mlmodelc/weight.bin")) == Data("new".utf8))
        #expect(files.candidates.isEmpty)
    }

    @Test func absentFilesNeverCreateAReplacementCache() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = ParakeetTrial.Files(testDirectory: nil, dev: root, installed: root)
        #expect(files.candidates.isEmpty)
        for variant in ParakeetTrial.Variant.allCases {
            await #expect(throws: CocoaError.self) { try await files.models(for: variant) }
        }
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }
}
#endif
