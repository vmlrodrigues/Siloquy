import Darwin
import Foundation
import Zip

/// All GGML weights and optional Core ML archives come from one reviewed
/// snapshot of ggerganov/whisper.cpp. Imported files never enter this list.
struct WhisperRevision: Sendable {
    static let commit = "5359861c739e955e79d9a303bcbc70fb988958b1"

    struct File: Sendable {
        let bytes: Int64
        let sha256: String

        func verify(at url: URL) async throws -> LocalModelFile {
            guard let file = LocalModelFile(url), file.bytes == bytes,
                  try await LocalModelFile.checksum(url) == sha256,
                  LocalModelFile(url) == file else { throw CocoaError(.fileReadCorruptFile) }
            return file
        }
    }

    let name: String
    let model: File
    let encoder: File?
    var downloadBytes: Int64 { model.bytes + (encoder?.bytes ?? 0) }

    // Preserve the pre-pinning readiness thresholds for existing users.
    // Tiny's actual binary is smaller than even the old 99% threshold.
    // Only new transfers require an exact size and digest match.
    var minimumInstalledBytes: Int64 {
        let previousMiB: Int64 = switch name {
        case "ggml-large-v3-turbo-q5_0": 547
        case "ggml-large-v3-turbo": 1_500
        case "ggml-large-v2", "ggml-large-v3": 2_900
        case "ggml-base", "ggml-base.en": 142
        case "ggml-tiny", "ggml-tiny.en": 75
        default: model.bytes >> 20
        }
        return min(model.bytes, (previousMiB << 20) * 99 / 100)
    }

    static let catalogue: [Self] = [
        Self(name: "ggml-tiny",
             model: File(bytes: 77_691_713, sha256: "be07e048e1e599ad46341c8d2a135645097a538221678b7acdd1b1919c6e1b21"),
             encoder: File(bytes: 15_037_446, sha256: "c88cbd2648e1f5415092bcf5256add463a0f19943e6938f46e8d4ffdebd47739")),
        Self(name: "ggml-tiny.en",
             model: File(bytes: 77_704_715, sha256: "921e4cf8686fdd993dcd081a5da5b6c365bfde1162e72b08d75ac75289920b1f"),
             encoder: File(bytes: 15_034_655, sha256: "82b32eef73c94bb0c432a776a047b757d9525c26d84038a15d8798d7c8d1ee58")),
        Self(name: "ggml-base",
             model: File(bytes: 147_951_465, sha256: "60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe"),
             encoder: File(bytes: 37_922_638, sha256: "7e6ab77041942572f239b5b602f8aaa1c3ed29d73e3d8f20abea03a773541089")),
        Self(name: "ggml-base.en",
             model: File(bytes: 147_964_211, sha256: "a03779c86df3323075f5e796cb2ce5029f00ec8869eee3fdfb897afe36c6d002"),
             encoder: File(bytes: 37_950_917, sha256: "8cf860309e2449e2bdc8be834cf838ab2565747ecc8c0ef914ef5975115e192b")),
        Self(name: "ggml-large-v2",
             model: File(bytes: 3_094_623_691, sha256: "9a423fe4d40c82774b6af34115b8b935f34152246eb19e80e376071d3f999487"),
             encoder: File(bytes: 1_174_643_458, sha256: "c65d28737f51d09dff3b9da9d26c2ab6f5d82857c9b049ce383d64c2502a5541")),
        Self(name: "ggml-large-v3",
             model: File(bytes: 3_095_033_483, sha256: "64d182b440b98d5203c4f9bd541544d84c605196c4f7b845dfa11fb23594d1e2"),
             encoder: File(bytes: 1_175_711_232, sha256: "47837be7594a29429ec08620043390c4d6d467f8bd362df09e9390ace76a55a4")),
        Self(name: "ggml-large-v3-turbo",
             model: File(bytes: 1_624_555_275, sha256: "1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69"),
             encoder: File(bytes: 1_173_393_014, sha256: "84bedfe895bd7b5de6e8e89a0803dfc5addf8c0c5bc4c937451716bf7cf7988a")),
        Self(name: "ggml-large-v3-turbo-q5_0",
             model: File(bytes: 574_041_195, sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"),
             encoder: nil)
    ]

    static func named(_ name: String) -> Self? {
        catalogue.first { $0.name == name }
    }

    private static let repository = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve")!
        .appendingPathComponent(commit)
    var modelURL: URL { Self.repository.appendingPathComponent(name + ".bin") }
    var encoderURL: URL? { encoder.map { _ in Self.repository.appendingPathComponent(name + "-encoder.mlmodelc.zip") } }

    typealias Download = @Sendable (URL, URL, Int64, @escaping @Sendable (Double) -> Void) async throws -> Void

    private static func validateModel(at file: URL) async throws {
        let context = try await WhisperContext.createContext(path: file.path)
        await context.releaseResources()
    }

    /// Work on the target volume. Keep the canonical filenames together so
    /// whisper.cpp can find the matching encoder during the trial load.
    func install(in directory: URL,
                 download: Download = { try await PinnedModelTransfer.download(from: $0, to: $1, bytes: $2, progress: $3) },
                 validate: @Sendable (URL) async throws -> Void = { try await validateModel(at: $0) },
                 progress: @escaping @Sendable (Double) -> Void) async throws -> WhisperModelFile {
        try Task.checkCancellation()
        let fs = FileManager.default
        try fs.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(modelURL.lastPathComponent)
        let staging = try fs.url(for: .itemReplacementDirectory, in: .userDomainMask,
                                 appropriateFor: destination, create: true)
        defer { try? fs.removeItem(at: staging) }
        let binary = staging.appendingPathComponent(modelURL.lastPathComponent)
        let fraction = Double(model.bytes) / Double(downloadBytes)
        try await download(modelURL, binary, model.bytes) { progress($0 * fraction) }
        let verified = try await model.verify(at: binary)
        try Task.checkCancellation()

        var stagedEncoder: URL?
        if let encoder, let encoderURL {
            let archive = staging.appendingPathComponent(encoderURL.lastPathComponent)
            try await download(encoderURL, archive, encoder.bytes) { progress(fraction + $0 * (1 - fraction)) }
            _ = try await encoder.verify(at: archive)
            try Task.checkCancellation()
            try Zip.unzipFile(archive, destination: staging, overwrite: false, password: nil)
            let folder = archive.deletingPathExtension()
            guard try folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw VoiceInkEngineError.unzipFailed
            }
            stagedEncoder = folder
        }
        try Task.checkCancellation()
        guard LocalModelFile(binary) == verified else { throw CocoaError(.fileReadCorruptFile) }
        try await validate(binary)
        try Task.checkCancellation()
        guard LocalModelFile(binary) == verified else { throw CocoaError(.fileReadCorruptFile) }
        let installedEncoder = try commitFiles(binary: binary, encoder: stagedEncoder, destination: destination)
        return WhisperModelFile(name: name, url: destination, coreMLEncoderURL: installedEncoder)
    }

    /// Publish the weights last. If that atomic rename fails, restore the
    /// previous encoder before discarding the staging directory.
    private func commitFiles(binary: URL, encoder: URL?, destination: URL) throws -> URL? {
        let fs = FileManager.default
        let target = encoder.map { destination.deletingLastPathComponent().appendingPathComponent($0.lastPathComponent) }
        let backup = binary.deletingLastPathComponent().appendingPathComponent("previous-encoder")
        if let target, fs.fileExists(atPath: target.path) { try fs.moveItem(at: target, to: backup) }
        var moved = false
        do {
            if let encoder, let target {
                try fs.moveItem(at: encoder, to: target)
                moved = true
            }
            guard rename(binary.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            return target
        } catch {
            if let target {
                if moved { try fs.removeItem(at: target) }
                if fs.fileExists(atPath: backup.path) { try fs.moveItem(at: backup, to: target) }
            }
            throw error
        }
    }
}
