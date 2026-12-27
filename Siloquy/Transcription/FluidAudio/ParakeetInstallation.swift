import CoreML
import FluidAudio
import Foundation
import os

/// The redesign and the rollback reader must agree on installed models.
/// Keep these manifests pinned even when the *download* target changes.
struct ParakeetInstallation: Sendable {
    let revision: ParakeetRevision
    let components: [ParakeetRevision.File]

    static let supported = [
        Self(revision: .multilingualInt8, components: ParakeetRevision.multilingualComponents)
    ]

    static func bundledRevision(in directory: URL, refreshReceipt: Bool = true,
                                supported: [Self] = supported) -> ParakeetRevision? {
        verifiedRevision(in: directory, complete: true, refreshReceipt: refreshReceipt, supported: supported)
    }

    static func receipt(_ revision: ParakeetRevision, files: [LocalModelFile]) -> Data {
        Data(([revision.id] + files.map(\.cacheIdentity)).joined(separator: "\n").utf8)
    }

    // Remember a failed digest or a read-only restore so SwiftUI queries
    // don't continually read 600 MB. Changed files always invalidate a hit.
    private struct Check {
        let expected: [ParakeetRevision.File]
        let files: [LocalModelFile]
        let valid: Bool
    }
    private static let checks = OSAllocatedUnfairLock(initialState: [URL: Check]())

    // Reading receipt metadata is cheap. A mismatch can require hashing a
    // restored model, which the revision caption must do off the main actor.
    static func readReceipt(in directory: URL, complete: Bool, supported: [Self])
        -> (record: LocalModelFile, data: Data, installation: Self, files: [LocalModelFile])? {
        let marker = directory.appendingPathComponent("revision")
        guard let record = LocalModelFile(marker), record.bytes <= 16_384,
              let data = try? Data(contentsOf: marker),
              let lines = String(data: data, encoding: .utf8)?.split(separator: "\n"),
              let id = lines.first,
              let installation = supported.first(where: { $0.revision.id == id }) else { return nil }

        let revision = installation.revision
        let components = complete ? installation.components : []
        guard let files = revision.snapshot(in: directory, including: components),
              lines.count == files.count + 1 else { return nil }
        return (record, data, installation, files)
    }

    static func verifiedRevision(in directory: URL, complete: Bool, refreshReceipt: Bool,
                                 supported: [Self]) -> ParakeetRevision? {
        guard let (record, data, installation, files) =
            readReceipt(in: directory, complete: complete, supported: supported) else { return nil }
        let marker = record.url
        let revision = installation.revision
        let components = complete ? installation.components : []
        let current = receipt(revision, files: files)
        if data == current { return revision }

        // A copy/restore changes file identities. Only the known manifest
        // can authorise the new files. Never trust hashes from the receipt.
        let expected = revision.manifest(including: components)
        let prior = checks.withLock { $0[directory] }
        let valid: Bool
        if let prior, prior.expected == expected, prior.files == files {
            valid = prior.valid
        } else {
            do {
                let verified = try revision.verifiedSnapshot(in: directory, including: components, cancellable: false)
                guard verified == files else { return nil }
                valid = true
            } catch CocoaError.fileReadCorruptFile {
                valid = false
            } catch {
                // Allow a later attempt after a transient filesystem failure.
                return nil
            }
            checks.withLock {
                if $0.count >= 4 { $0.removeAll() }
                $0[directory] = Check(expected: expected, files: files, valid: valid)
            }
        }
        guard valid else { return nil }
        // A simultaneous preload and settings check can both verify a copy.
        // Accept an identical refresh, never recreate a removed installation.
        if LocalModelFile(marker) != record {
            guard (try? Data(contentsOf: marker)) == current,
                  revision.snapshot(in: directory, including: components) == files else { return nil }
            return revision
        }
        if refreshReceipt { try? current.write(to: marker, options: .atomic) }
        return revision
    }

    /// Optional encoder updates reuse the installed vocabulary. Check the
    /// same token set before offering a download and before loading Core ML.
    static func vocabulary(in baseline: URL, version: AsrModelVersion) throws -> [Int: String] {
        let data = try Data(contentsOf: baseline.appendingPathComponent(ModelNames.ASR.vocabularyFile))
        guard let vocabulary = try? JSONDecoder().decode([Int: String].self, from: data) else {
            // Report the same repairable failure as an incomplete vocabulary.
            throw CocoaError(.fileReadCorruptFile)
        }
        // V2 also includes seven special tokens starting at its blank ID.
        guard (version == .v2 || (version == .v3 && vocabulary.count == version.blankId)),
              (0..<version.blankId).allSatisfy({ vocabulary[$0] != nil }) else { throw CocoaError(.fileReadCorruptFile) }
        return vocabulary
    }

    /// The SDK downloader unconditionally removes the model directory and
    /// retries against main on *any* load error. Use its public initializer
    /// with the existing components so this path stays read-only and local.
    static func load(baseline: URL, encoder: URL, version: AsrModelVersion = .v3) async throws -> AsrModels {
        let vocabulary = try vocabulary(in: baseline, version: version)
        let configuration = AsrModels.defaultConfiguration()
        let cpu = MLModelConfiguration()
        cpu.computeUnits = .cpuOnly
        let names = ModelNames.ASR.self
        let joint = version == .v2 ? names.jointFile : names.jointV3File
        return try await AsrModels(
            encoder: MLModel.load(contentsOf: encoder, configuration: configuration),
            preprocessor: MLModel.load(contentsOf: baseline.appendingPathComponent(names.preprocessorFile), configuration: cpu),
            decoder: MLModel.load(contentsOf: baseline.appendingPathComponent(names.decoderFile), configuration: configuration),
            joint: MLModel.load(contentsOf: baseline.appendingPathComponent(joint), configuration: configuration),
            configuration: configuration, vocabulary: vocabulary, version: version
        )
    }
}
