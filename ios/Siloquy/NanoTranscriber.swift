import AVFoundation
import NanoRuntime
import Foundation

extension NanoLanguage {
    /// nil is the decoder's explicit detection token. Never silently turn
    /// an unknown fixed choice into automatic detection or forced English.
    func decoderHint() throws -> CohereAsrConfig.Language? {
        if self == .automatic { return nil }
        guard let hint = CohereAsrConfig.Language(rawValue: rawValue) else { throw DictationError.unsupported }
        return hint
    }

    static var decoderCodes: Set<String> { Set(CohereAsrConfig.Language.allCases.map(\.rawValue)) }
}

/// Only the weights are prepared early. No session, audio or language is
/// captured by the task, so cancelling a take can safely leave the model warm.
actor NanoModelLoader<Model: Sendable> {
    private struct Loaded: Sendable {
        let model: Model
        let start: ContinuousClock.Instant
        let end: ContinuousClock.Instant
    }

    private let load: @Sendable () async throws -> Model
    private var pending: Task<Loaded, Error>?
    private var cached: Model?
    private var recordingStart: ContinuousClock.Instant?

    init(load: @escaping @Sendable () async throws -> Model) {
        self.load = load
    }

    private func begin() -> Task<Loaded, Error> {
        let task = Task.detached(priority: .userInitiated) { [load] in
            try Task.checkCancellation()
            let start = ContinuousClock.now
            let model = try await load()
            try Task.checkCancellation()
            return Loaded(model: model, start: start, end: .now)
        }
        pending = task
        return task
    }

    func prepare() {
        recordingStart = .now
        if cached == nil && pending == nil { _ = begin() }
    }

    func unload() {
        pending?.cancel()
        pending = nil
        cached = nil
        recordingStart = nil
    }

    /// A short take joins the existing task. If speculative loading failed,
    /// give the recording the same on-demand attempt it had before preloading.
    func model() async throws -> (value: Model, loadTime: Double?, waitTime: Double?) {
        if let cached { return (cached, nil, nil) }
        let needed = ContinuousClock.now
        let recording = recordingStart ?? needed
        let preloaded = pending != nil
        var task = pending ?? begin()
        do {
            let loaded: Loaded
            do {
                loaded = try await task.value
            } catch {
                guard preloaded, pending == task, !Task.isCancelled else { throw error }
                task = begin()
                loaded = try await task.value
            }
            // An engine change may have invalidated the task while suspended.
            guard pending == task else { throw CancellationError() }
            cached = loaded.model
            pending = nil
            if loaded.end <= recording { return (loaded.model, nil, nil) }
            return (loaded.model, (loaded.end - loaded.start).secondsValue,
                    max(0, (loaded.end - needed).secondsValue))
        } catch {
            if pending == task { pending = nil }
            throw error
        }
    }
}

actor NanoTranscriber {
    private enum RecognitionError: Error { case format, incomplete }
    let models = NanoModelLoader {
        AppLogger.mirrorsToConsole = false
        AppLogger.minimumLevel = .warning
        guard let dir = Bundle.main.url(forResource: "nano", withExtension: nil) else { throw RecognitionError.format }
        let q8 = dir.appendingPathComponent("q8")
        return try await CoherePipeline.loadModels(encoderDir: q8, decoderDir: q8, vocabDir: q8,
            model: .transcribe2Nano, computeUnits: .cpuOnly, wordTimestamps: false)
    }
    private let pipeline = CoherePipeline()

    struct Recognition {
        let text: String
        let loadTime: Double?
        let waitTime: Double?
        let recognitionTime: Double
    }

    struct Failure: Error {
        let point: DictationMetrics.FailurePoint
    }

    func transcribe(_ url: URL, language: NanoLanguage) async throws -> Recognition {
        var point = DictationMetrics.FailurePoint.audio
        do {
            return try await recognize(url, language: language, point: &point)
        } catch {
            // Native errors can include paths or audio content. Only the stage leaves the adapter.
            throw Failure(point: point)
        }
    }

    private func recognize(_ url: URL, language: NanoLanguage,
                           point: inout DictationMetrics.FailurePoint) async throws -> Recognition {
        let file = try AVAudioFile(forReading: url)
        guard file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1,
              file.length > 0, file.length <= NanoRecordingLimit.maximumFrames,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw RecognitionError.format }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength > 0 else { throw RecognitionError.format }
        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        // Omitting the argument forces English. Explicit nil asks Nano to detect.
        let hint = try language.decoderHint()
        let clock = ContinuousClock()
        point = .loading
        let nano = try await models.model()
        point = .transcription
        let start = clock.now
        let result = try await pipeline.transcribeLong(audio: samples, models: nano.value,
            language: hint, transcriptMode: .verbatim, skipSilentWindows: true)
        guard result.cappedWindows == 0 else { throw RecognitionError.incomplete }
        return Recognition(text: result.text, loadTime: nano.loadTime, waitTime: nano.waitTime,
                           recognitionTime: (clock.now - start).secondsValue)
    }
}
