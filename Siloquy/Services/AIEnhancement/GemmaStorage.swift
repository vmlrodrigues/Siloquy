import Foundation

/// Free space needed in addition to the model and compiled files already on disk.
enum GemmaStorage {
    // Preparing E4B on Metal produced 2.10 GiB of compiled files. Round up
    // to 2.3 decimal GB. The download moves into place on the same volume.
    private static let e4bPreparationBytes: Int64 = 2_300_000_000

    static func requiredBytes(for model: LocalModel) -> Int64 {
        model.fileSizeBytes + (model.id == GemmaService.e4b.id ? e4bPreparationBytes : 0)
    }

    static func checkSpace(for model: LocalModel, in directory: URL) throws {
        // A volume may not report its capacity. Let the download proceed in
        // that case and let the filesystem report any actual write failure.
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        try checkSpace(for: model, available: values?.volumeAvailableCapacityForImportantUsage)
    }

    static func checkSpace(for model: LocalModel, available: Int64?) throws {
        guard let available, available >= 0, available < requiredBytes(for: model) else { return }
        throw GemmaError.downloadFailed(
            "Gemma needs \(requiredSize(for: model)) free. Make space on this Mac and try again."
        )
    }

    static func requiredSize(for model: LocalModel) -> String {
        // Round up so freeing the displayed amount always meets the check.
        let tenths = (requiredBytes(for: model) + 99_999_999) / 100_000_000
        return LocalModel.formattedSize(tenths * 100_000_000)
    }
}
