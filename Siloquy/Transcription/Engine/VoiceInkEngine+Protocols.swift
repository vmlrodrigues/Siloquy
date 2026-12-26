import Foundation

// MARK: - RecorderStateProvider

extension VoiceInkEngine: RecorderStateProvider {}

/// The model operations needed when switching dictation languages.
@MainActor
protocol DictationModelProvider: AnyObject {
    var currentTranscriptionModel: (any TranscriptionModel)? { get }
    func setDefaultTranscriptionModel(_ model: any TranscriptionModel)
    func cleanupModelResources() async
}

extension VoiceInkEngine: DictationModelProvider {
    var currentTranscriptionModel: (any TranscriptionModel)? {
        transcriptionModelManager.currentTranscriptionModel
    }

    func setDefaultTranscriptionModel(_ model: any TranscriptionModel) {
        transcriptionModelManager.setDefaultTranscriptionModel(model)
    }

    func cleanupModelResources() async {
        await cleanupResources()
    }
}
