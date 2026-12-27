import FluidAudio
import Foundation
import os

/// Agreement-based on-device streaming transcription using FluidAudio ASR.
final class FluidAudioStreamingProvider: StreamingTranscriptionProvider {

    private let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "FluidAudioStreaming")
    private let fluidAudioService: FluidAudioTranscriptionService
    private var eventsContinuation: AsyncStream<StreamingTranscriptionEvent>.Continuation?

    private(set) var transcriptionEvents: AsyncStream<StreamingTranscriptionEvent>

    private var audioBuffer: [Float] = []
    private let bufferLock = NSLock()
    private let sampleRate: Double = 16000.0
    // Samples trimmed from buffer front; subtract from absolute indices for buffer-relative access.
    private var trimmedSampleCount: Int = 0

    private var asrManager: AsrManager?
    private var decoderLayerCount: Int = 0
    private var languageHint: Language?
    private let agreementEngine: WordAgreementEngine
    private let config: AgreementConfig

    private var transcriptionTask: Task<Void, Never>?
    private var isTranscribing = false
    private var lastTranscribedSampleCount = 0
    private let minimumAudioSamples = ASRConstants.minimumRequiredSamples(forSampleRate: ASRConstants.sampleRate)
    private let minNewSamples = ASRConstants.minimumRequiredSamples(forSampleRate: ASRConstants.sampleRate)

    init(fluidAudioService: FluidAudioTranscriptionService, config: AgreementConfig = AgreementConfig()) {
        self.fluidAudioService = fluidAudioService
        self.config = config
        self.agreementEngine = WordAgreementEngine(config: config)

        var continuation: AsyncStream<StreamingTranscriptionEvent>.Continuation!
        transcriptionEvents = AsyncStream { continuation = $0 }
        eventsContinuation = continuation
    }

    deinit {
        transcriptionTask?.cancel()
        eventsContinuation?.finish()
    }

    func connect(model: any TranscriptionModel, language: String?) async throws {
        let version: AsrModelVersion = FluidAudioModelManager.asrVersion(for: model.name)
        let models = try await fluidAudioService.getOrLoadModels(for: version)

        let manager = AsrManager(config: .default)
        try await manager.loadModels(models)
        self.asrManager = manager
        self.decoderLayerCount = await manager.decoderLayerCount
        self.languageHint = FluidAudioTranscriptionService.languageHint(from: language, model: model)

        agreementEngine.reset()
        audioBuffer = []
        trimmedSampleCount = 0
        lastTranscribedSampleCount = 0

        startTranscriptionLoop()

        eventsContinuation?.yield(.sessionStarted)
        logger.notice("FluidAudio agreement streaming started for \(model.displayName, privacy: .public)")
    }

    func sendAudioChunk(_ data: Data) async throws {
        let samples = Self.convertToFloat32(data)
        bufferLock.withLock { audioBuffer.append(contentsOf: samples) }
    }

    func commit() async throws {
        transcriptionTask?.cancel()
        await transcriptionTask?.value
        transcriptionTask = nil

        // Run a clean final ASR pass on the unconfirmed audio portion.
        #if SILOQUY_REDESIGN
        let remainingText = try await transcribeRemainingAudio() ?? ""
        #else
        let remainingText = (try? await transcribeRemainingAudio()) ?? ""
        #endif
        eventsContinuation?.yield(.committed(text: remainingText))
    }

    func disconnect() async {
        transcriptionTask?.cancel()
        await transcriptionTask?.value
        transcriptionTask = nil

        await asrManager?.cleanup()
        asrManager = nil
        decoderLayerCount = 0
        languageHint = nil

        bufferLock.withLock {
            audioBuffer = []
            trimmedSampleCount = 0
        }
        agreementEngine.reset()

        eventsContinuation?.finish()
        logger.notice("FluidAudio agreement streaming disconnected")
    }

    // MARK: - Private

    private func startTranscriptionLoop() {
        let config = config
        transcriptionTask = Task { [weak self] in
            let clock = ContinuousClock()
            var lastWork = Duration.zero
            while !Task.isCancelled {
                let start = clock.now
                let deadline = start + .seconds(config.transcribeIntervalSeconds)
                var previewWork = Duration.zero
                do {
                    if let delay = config.previewDelay(after: lastWork) {
                        try await clock.sleep(until: start + delay)
                        let now = clock.now
                        if !Task.isCancelled, now + delay / 2 < deadline {
                            await self?.runTranscriptionPass(previewOnly: true)
                            previewWork = now.duration(to: clock.now)
                        }
                    }
                    // Preview time comes out of the existing sleep. Never queue
                    // multiple decodes, even if the machine wakes up late.
                    try await clock.sleep(until: deadline)
                } catch {
                    break
                }
                guard !Task.isCancelled, let self else { break }
                let now = clock.now
                await self.runTranscriptionPass(previewOnly: false)
                lastWork = max(previewWork, now.duration(to: clock.now))
            }
        }
    }

    private func runTranscriptionPass(previewOnly: Bool) async {
        guard !isTranscribing else { return }
        guard let asrManager else { return }

        // Seek to the start of the first unconfirmed word so it isn't clipped.
        let seekTime = agreementEngine.hypothesisStartTime > 0
            ? agreementEngine.hypothesisStartTime
            : agreementEngine.confirmedEndTime
        let seekSample = max(0, Int(seekTime * sampleRate))

        let maxSingleChunkSamples = 240_000
        // Count exactly the samples in this snapshot even if another packet
        // arrives during decoding. Never hold the microphone lock across ASR.
        let snapshot = bufferLock.withLock { () -> (Int, [Float])? in
            let count = trimmedSampleCount + audioBuffer.count
            let start = max(0, seekSample - trimmedSampleCount)
            guard count - lastTranscribedSampleCount >= minNewSamples, count >= minimumAudioSamples,
                  start < audioBuffer.count,
                  !previewOnly || audioBuffer.count - start <= maxSingleChunkSamples else { return nil }
            return (count, Array(audioBuffer[start...]))
        }
        guard let (absoluteSampleCount, samples) = snapshot else { return }
        var audioSlice = samples
        isTranscribing = true
        defer { isTranscribing = false }

        // Pad with 1s trailing silence for punctuation capture
        let trailingSilenceSamples = 16_000
        if audioSlice.count + trailingSilenceSamples <= maxSingleChunkSamples {
            audioSlice += [Float](repeating: 0, count: trailingSilenceSamples)
        }

        guard audioSlice.count >= minimumAudioSamples else { return }

        do {
            var state = TdtDecoderState.make(decoderLayers: decoderLayerCount)
            let result = try await asrManager.transcribe(
                audioSlice,
                decoderState: &state,
                language: languageHint
            )
            guard !Task.isCancelled else { return }
            // Only normal passes consume the new-audio budget.
            if !previewOnly { lastTranscribedSampleCount = absoluteSampleCount }

            guard let tokenTimings = result.tokenTimings, !tokenTimings.isEmpty else {
                if !result.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let prefix = agreementEngine.confirmedText
                    eventsContinuation?.yield(.partial(text: prefix.isEmpty ? result.text : prefix + " " + result.text))
                }
                return
            }

            let timeOffset = Double(seekSample) / sampleRate
            let words = WordAgreementEngine.mergeTokensToWords(tokenTimings, timeOffset: timeOffset)
            guard !words.isEmpty else { return }

            if previewOnly {
                eventsContinuation?.yield(.partial(text: agreementEngine.preview(words: words)))
                return
            }

            let agreementResult = agreementEngine.processTranscriptionResult(words: words, resultConfidence: result.confidence)

            if !agreementResult.newlyConfirmedText.isEmpty {
                let normalizedConfirmed = TextNormalizer.shared.normalizeSentence(agreementResult.newlyConfirmedText)
                #if SILOQUY_REDESIGN
                // A queued confirmation must never acknowledge the final pass.
                eventsContinuation?.yield(.confirmed(text: normalizedConfirmed))
                #else
                eventsContinuation?.yield(.committed(text: normalizedConfirmed))
                #endif
            }
            if !agreementResult.fullText.isEmpty {
                eventsContinuation?.yield(.partial(text: agreementResult.fullText))
            }

            // Trim audio up to the hypothesis start point, keeping unconfirmed audio intact.
            let newHypothesisStartTime = agreementEngine.hypothesisStartTime
            if newHypothesisStartTime > 0 {
                let safeTrimPoint = max(0, Int(newHypothesisStartTime * sampleRate))
                bufferLock.withLock {
                    let samplesToTrim = safeTrimPoint - trimmedSampleCount
                    guard samplesToTrim > 0 else { return }
                    let actualTrim = min(samplesToTrim, audioBuffer.count)
                    audioBuffer.removeFirst(actualTrim)
                    trimmedSampleCount += actualTrim
                }
            }

        } catch {
            guard !Task.isCancelled else { return }
            logger.error("Transcription pass failed: \(error.localizedDescription, privacy: .public)")
            eventsContinuation?.yield(.error(error))
        }
    }

    // Final transcription of audio after the last confirmed word.
    private func transcribeRemainingAudio() async throws -> String? {
        guard let asrManager else { throw StreamingTranscriptionError.notConnected }

        let seekTime = agreementEngine.hypothesisStartTime > 0
            ? agreementEngine.hypothesisStartTime
            : agreementEngine.confirmedEndTime
        let seekSample = max(0, Int(seekTime * sampleRate))

        var samples = bufferLock.withLock {
            let start = max(0, seekSample - trimmedSampleCount)
            return Array(audioBuffer.dropFirst(start))
        }

        guard samples.count >= minimumAudioSamples else { return nil }

        let trailingSilenceSamples = 16_000
        let maxSingleChunkSamples = 240_000
        if samples.count + trailingSilenceSamples <= maxSingleChunkSamples {
            samples += [Float](repeating: 0, count: trailingSilenceSamples)
        }

        do {
            var state = TdtDecoderState.make(decoderLayers: decoderLayerCount)
            let result = try await asrManager.transcribe(
                samples,
                decoderState: &state,
                language: languageHint
            )
            let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            let remaining = agreementEngine.finalText(
                text, timings: result.tokenTimings, timeOffset: Double(seekSample) / sampleRate
            )
            return TextNormalizer.shared.normalizeSentence(remaining)
        } catch {
            logger.error("Final transcription failed: \(error.localizedDescription, privacy: .public)")
            throw error
        }
    }

    // MARK: - Audio Conversion

    private static func convertToFloat32(_ data: Data) -> [Float] {
        let sampleCount = data.count / MemoryLayout<Int16>.size
        var samples = [Float](repeating: 0, count: sampleCount)
        data.withUnsafeBytes { rawPtr in
            let int16Ptr = rawPtr.bindMemory(to: Int16.self)
            for i in 0..<sampleCount {
                samples[i] = Float(int16Ptr[i]) / 32767.0
            }
        }
        return samples
    }
}
