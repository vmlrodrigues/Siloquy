#if SILOQUY_REDESIGN
import Foundation
import Testing
@testable import Siloquy

@MainActor
struct DevEnhancementProviderTests {
    @Test(arguments: ["OpenAI", "Ollama", "Local CLI", "GROQ", "Local (On-device)"])
    func legacyChoicesStayOnDiskButNeverSelectAnotherEngine(_ provider: String) async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let e2b = try #require(GemmaService.catalog.first { $0.id == "gemma4-e2b" })
        defaults.set(provider, forKey: "selectedAIProvider")
        defaults.set(e2b.id, forKey: "localModelSelectedID")
        defaults.set("saved-model", forKey: "\(provider)SelectedModel")
        let saved = defaults.persistentDomain(forName: suite) as? [String: String]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let e2bFile = directory.appendingPathComponent(e2b.filename)
        try Data("old model".utf8).write(to: e2bFile)

        let service = AIService(defaults: defaults, modelDirectory: directory, automaticallyInitialize: false)
        let gemma = service.gemmaService
        gemma.refreshDownloadStates()
        #expect(service.selectedProvider == .gemmaLocal)
        #expect(service.currentModel == "Gemma 4 E4B")
        #expect(service.availableModels == ["Gemma 4 E4B"])
        #expect(GemmaService.currentSelectedModelID == "gemma4-e4b")
        #expect(gemma.selectedModelID == GemmaService.currentSelectedModelID)
        #expect(gemma.downloadStates == ["gemma4-e4b": .notDownloaded])
        #expect(!gemma.isModelDownloaded)
        #expect(!service.isAPIKeyValid)
        #expect(service.connectedProviders.isEmpty)

        // A stale selection or delete action must leave the old model untouched.
        await gemma.selectModel(e2b)
        gemma.deleteModel(e2b)
        #expect(gemma.selectedModelID == "gemma4-e4b")
        #expect(try Data(contentsOf: e2bFile) == Data("old model".utf8))
        do {
            _ = try await service.enhanceWithGemma(text: "Test", systemPrompt: "Clean up")
            Issue.record("Enhancement must require a locally installed E4B")
        } catch GemmaError.modelNotDownloaded {}

        try Data("new model".utf8).write(to: directory.appendingPathComponent(GemmaService.e4b.filename))
        gemma.refreshDownloadStates()
        #expect(gemma.isModelDownloaded)
        #expect(service.connectedProviders == [.gemmaLocal])
        #expect(gemma.downloadStates == ["gemma4-e4b": .downloaded])
        #expect(defaults.persistentDomain(forName: suite) as? [String: String] == saved)
    }
}
#endif
