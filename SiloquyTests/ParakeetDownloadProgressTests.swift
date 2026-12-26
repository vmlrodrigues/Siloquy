import Foundation
import Testing
@testable import Siloquy

@MainActor
struct ParakeetDownloadProgressTests {
    @Test func elapsedTimeStartsBeforeTheFirstProgressCallback() {
        let start = Date.now.addingTimeInterval(-35)
        var status = FluidAudioDownloadStatus(startedAt: start)
        #expect(status.phase == .checking)
        #expect(status.transferFraction == nil)
        status.update(.init(fractionCompleted: 0, phase: .listing))
        #expect(status.startedAt == start)
        #expect(status.transferFraction == nil)
    }

    @Test func transferUsesTheFullBarWhileOneLargeFileIsInFlight() {
        var status = FluidAudioDownloadStatus()
        status.update(.init(fractionCompleted: 0.125, phase: .downloading(completedFiles: 6, totalFiles: 22)))
        #expect(status.transferFraction == 0.25)
        status.update(.init(fractionCompleted: 0.375, phase: .downloading(completedFiles: 6, totalFiles: 22)))
        #expect(status.phase == .downloading)
        #expect(status.message == "Downloading")
        #expect(status.transferFraction == 0.75)
        status.update(.init(fractionCompleted: 0.37, phase: .downloading(completedFiles: 6, totalFiles: 22)))
        #expect(status.transferFraction == 0.75)
    }

    @Test func aLargeFileCanAccountForAlmostAllBytesBeforeTheOtherFilesArrive() {
        var status = FluidAudioDownloadStatus()
        status.update(.init(fractionCompleted: 0.4945, phase: .downloading(completedFiles: 11, totalFiles: 22)))
        #expect(status.transferFraction == 0.989)
        #expect(status.message == "Downloading")

        // No second counter or stalled 99%. The SDK can skip the final file
        // callbacks entirely if those files are already on disk.
        for completed in [11, 12, 15] {
            status.update(.init(fractionCompleted: 0.495, phase: .downloading(completedFiles: completed, totalFiles: 22)))
            #expect(status.phase == .downloading)
            #expect(status.message == "Finishing download…")
            #expect(status.transferFraction == nil)
        }
        status.update(.init(fractionCompleted: 0.5, phase: .compiling(modelName: "Encoder")))
        #expect(status.message == "Preparing on this Mac…")
        #expect(status.transferFraction == nil)
    }

    @Test func aFullByteCountDoesNotClaimTheModelIsReady() {
        var status = FluidAudioDownloadStatus()
        status.update(.init(fractionCompleted: 0.5, phase: .downloading(completedFiles: 22, totalFiles: 22)))
        #expect(status.message == "Finishing download…")
        #expect(status.transferFraction == nil)
        status.update(.init(fractionCompleted: 0.35, phase: .downloading(completedFiles: 8, totalFiles: 22)))
        #expect(status.message == "Finishing download…")
        status.update(.init(fractionCompleted: 0.5, phase: .downloading(completedFiles: 0, totalFiles: 0)))
        #expect(status.phase == .preparing)
        #expect(status.transferFraction == nil)
    }

    @Test func eachComponentLoadKeepsTheSamePreparationStageUntilAnActualRetry() {
        var status = FluidAudioDownloadStatus()
        let start = status.startedAt
        status.update(.init(fractionCompleted: 0.5, phase: .compiling(modelName: "Encoder")))
        #expect(status.phase == .preparing)
        #expect(status.transferFraction == nil)
        status.update(.init(fractionCompleted: 1, phase: .compiling(modelName: "")))
        status.update(.init(fractionCompleted: 0.5, phase: .downloading(completedFiles: 0, totalFiles: 0)))
        #expect(status.phase == .preparing)
        #expect(status.transferFraction == nil)
        status.update(.init(fractionCompleted: 0, phase: .listing))
        #expect(status.phase == .checking)
        status.update(.init(fractionCompleted: 0.05, phase: .downloading(completedFiles: 1, totalFiles: 22)))
        #expect(status.transferFraction == 0.1)
        #expect(status.startedAt == start)
    }

    @Test func aFailedDownloadExplainsHowToRecoverAndClearsGuidanceOnSuccess() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = try #require(TranscriptionModelRegistry.models.first {
            $0.name == "parakeet-tdt-0.6b-v2"
        } as? FluidAudioModel)
        var installed = false
        var failure: Error? = URLError(.timedOut)
        let manager = FluidAudioModelManager(defaults: defaults, modelsExist: { _ in installed }, resetModels: { _ in }) { _, progress in
            progress?(.init(fractionCompleted: 0, phase: .listing))
            if let failure { throw failure }
            installed = true
        }
        await manager.downloadFluidAudioModel(model)
        #expect(manager.setupGuidance(for: model)?.contains("timed out") == true)
        #expect(manager.downloadError(for: model) == URLError(.timedOut).localizedDescription)
        failure = CocoaError(.fileWriteOutOfSpace)
        await manager.downloadFluidAudioModel(model)
        #expect(manager.setupGuidance(for: model)?.contains("space") == true)
        failure = CocoaError(.fileReadCorruptFile)
        await manager.downloadFluidAudioModel(model)
        #expect(manager.setupGuidance(for: model)?.contains("fresh copy") == true)
        failure = nil
        await manager.downloadFluidAudioModel(model)
        await Task.yield()
        #expect(manager.setupGuidance(for: model) == nil)
        #expect(manager.downloadStatus(for: model) == nil)
        #expect(manager.isFluidAudioModelDownloaded(model))
    }
}
