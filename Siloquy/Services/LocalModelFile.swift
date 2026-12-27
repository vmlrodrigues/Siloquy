import CryptoKit
import Foundation

/// A check only applies to the exact file we inspected, including when Dev
/// falls back to an installed copy. Opening Settings shouldn't hash it again.
struct LocalModelFile: Equatable, Sendable {
    let url: URL
    let bytes: Int64
    let modified: Date
    let fileNumber: UInt64
    let volume: UInt64

    /// Renaming the verified file preserves its prepared cache. A new file
    /// installed at the same path must not reuse the previous weights.
    var cacheIdentity: String {
        "\(url.lastPathComponent):\(volume):\(fileNumber):\(bytes):\(modified.timeIntervalSinceReferenceDate.bitPattern)"
    }

    init?(_ url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = attributes[.size] as? NSNumber,
              let date = attributes[.modificationDate] as? Date,
              let device = attributes[.systemNumber] as? NSNumber,
              let number = attributes[.systemFileNumber] as? NSNumber else { return nil }
        self.url = url
        bytes = size.int64Value
        modified = date
        fileNumber = number.uint64Value
        volume = device.uint64Value
    }

    /// Stream off the main actor so Cancel remains available without loading
    /// several gigabytes into memory.
    static func checksum(_ source: URL) async throws -> String {
        try streamChecksum(source, cancellable: true)
    }

    /// Synchronous readiness checks only need this after restoring a model
    /// whose recorded file identities no longer match the local volume.
    static func streamChecksum(_ source: URL, cancellable: Bool) throws -> String {
        let file = try FileHandle(forReadingFrom: source)
        defer { try? file.close() }
        var hash = SHA256()
        while true {
            if cancellable { try Task.checkCancellation() }
            let data = try autoreleasepool { try file.read(upToCount: 4 * 1024 * 1024) }
            guard let chunk = data, !chunk.isEmpty else { break }
            hash.update(data: chunk)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
