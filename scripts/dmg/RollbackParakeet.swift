import FluidAudio
import Foundation

/// Only staged into 0.18.1. A fresh redesigned installation has the revised
/// encoder in the baseline directory. An optional update leaves the original
/// there and keeps its replacement separately for the next upgrade.
enum RollbackParakeet {
    static func modelsExist(for version: AsrModelVersion) -> Bool {
        let directory = AsrModels.defaultCacheDirectory(for: version)
        if version == .v3 { return encoder(in: directory) != nil }
        return AsrModels.modelsExist(at: directory, version: version)
    }

    static func load(for version: AsrModelVersion) async throws -> AsrModels {
        guard version == .v3 else { return try await AsrModels.downloadAndLoad(version: version) }
        return try await loadV3(in: AsrModels.defaultCacheDirectory(for: version))
    }

    /// On an explicit Download, ask the classic repair path to reset an
    /// invalid full install. A stale receipt would otherwise hide the SDK's
    /// replacement encoder on the next launch.
    static func needsRepair(for version: AsrModelVersion) -> Bool {
        guard version == .v3 else { return false }
        let directory = AsrModels.defaultCacheDirectory(for: version)
        return hasReceipt(in: directory) && ParakeetInstallation.bundledRevision(in: directory) == nil
    }

    private static func hasReceipt(in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent("revision").path)
    }

    static func encoder(in directory: URL) -> URL? {
        if let revision = ParakeetInstallation.bundledRevision(in: directory) {
            return directory.appendingPathComponent(revision.encoder)
        }
        // A failed revision check must never take the SDK's path-only shortcut.
        guard !hasReceipt(in: directory),
              AsrModels.modelsExist(at: directory, version: .v3) else { return nil }
        return directory.appendingPathComponent(ParakeetRevision.multilingual.encoder)
    }

    static func loadV3(in directory: URL) async throws -> AsrModels {
        // FluidAudio's downloadAndLoad can replace a revised-only installation
        // with the original on a cache miss. Only the user's Download may do so.
        guard let file = encoder(in: directory) else { throw CocoaError(.fileReadNoSuchFile) }
        return try await ParakeetInstallation.load(baseline: directory, encoder: file)
    }
}
