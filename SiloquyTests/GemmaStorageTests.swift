#if SILOQUY_REDESIGN
import Foundation
import Testing
@testable import Siloquy

struct GemmaStorageTests {
    @Test func freeSpaceCoversOneNewDownloadAndItsCompiledFiles() throws {
        let model = GemmaService.e4b
        let required = GemmaStorage.requiredBytes(for: model)
        #expect(required == model.fileSizeBytes + 2_300_000_000)
        #expect(model.formattedSize == "3.5 GB")
        #expect(GemmaStorage.requiredSize(for: model) == "5.8 GB")
        try GemmaStorage.checkSpace(for: model, available: required)
        try GemmaStorage.checkSpace(for: model, available: 5_800_000_000)
    }

    @Test func enoughRoomForTheFileAloneIsInsufficient() throws {
        let model = GemmaService.e4b
        for available in [0, model.fileSizeBytes, GemmaStorage.requiredBytes(for: model) - 1] {
            do {
                try GemmaStorage.checkSpace(for: model, available: available)
                Issue.record("Insufficient space was accepted")
            } catch GemmaError.downloadFailed(let message) {
                #expect(message.contains("5.8 GB free"))
            }
        }
    }

    @Test func unknownCapacityDoesNotBlockDownloads() throws {
        try GemmaStorage.checkSpace(for: GemmaService.e4b, available: nil)
        try GemmaStorage.checkSpace(for: GemmaService.e4b, available: -1)
    }

    @Test func e4bEstimateDoesNotApplyToOtherModels() throws {
        let other = try #require(GemmaService.catalog.first { $0.id != GemmaService.e4b.id })
        try GemmaStorage.checkSpace(for: other, available: other.fileSizeBytes)
        #expect(GemmaStorage.requiredBytes(for: other) == other.fileSizeBytes)
    }
}
#endif
