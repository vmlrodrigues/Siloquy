#if LOCAL_BUILD && SILOQUY_REDESIGN
import AVFoundation

/// One short take in memory. No audio file, History entry or global shortcut.
@MainActor
final class ParakeetTrialRecorder {
    private var engine: AVAudioEngine?
    private var take: ParakeetTrialTake?
    private var timeout: Task<Void, Never>?

    var power: Float { take?.power ?? -160 }
    var seconds: TimeInterval { take?.seconds ?? 0 }
    var isRecording: Bool { engine?.isRunning == true && seconds < ParakeetTrialTake.limit }

    func start() throws {
        cancel()
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            throw TrialCaptureError.noInput
        }
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let hardware = input.inputFormat(forBus: 0)
        guard hardware.channelCount > 0, hardware.sampleRate > 0 else { throw TrialCaptureError.noInput }
        let take = try ParakeetTrialTake(format: input.outputFormat(forBus: 0))
        try take.attach(to: input)
        self.engine = engine
        self.take = take
        do {
            try engine.start()
        } catch {
            cancel()
            throw error
        }
        // Release the microphone even if no samples arrive or the UI stops polling.
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ParakeetTrialTake.limit))
            if !Task.isCancelled { self?.endCapture() }
        }
    }

    func stop() throws -> [Float] {
        endCapture()
        defer { take = nil }
        guard let take else { throw TrialCaptureError.noAudio }
        return try take.samples()
    }

    func cancel() {
        endCapture()
        take = nil
    }

    private func endCapture() {
        timeout?.cancel()
        timeout = nil
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
    }
}

private enum TrialCaptureError: LocalizedError {
    case noInput, noAudio

    var errorDescription: String? {
        switch self {
        case .noInput: "Check the microphone and input device in System Settings."
        case .noAudio: "No audio captured. Try another recording."
        }
    }
}

/// The audio tap writes to one bounded buffer. The UI only reads the meter
/// while recording. Resample the complete take once after removing the tap.
final class ParakeetTrialTake: @unchecked Sendable {
    static let limit: TimeInterval = 30
    private let lock = NSLock()
    private let audio: AVAudioPCMBuffer
    private var level: Float = -160

    var power: Float { lock.withLock { level } }
    var seconds: TimeInterval { lock.withLock { Double(audio.frameLength) / audio.format.sampleRate } }

    init(format: AVAudioFormat) throws {
        guard format.channelCount > 0, format.sampleRate > 0, format.commonFormat == .pcmFormatFloat32,
              let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1),
              let audio = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(Self.limit * format.sampleRate))
        else { throw TrialCaptureError.noInput }
        self.audio = audio
    }

    func attach(to input: AVAudioInputNode) throws {
        let frames = AVAudioFrameCount(audio.format.sampleRate / 10)
        #if compiler(>=6.4)
        if #available(macOS 27, *) {
            try input.installAudioTap(onBus: 0, bufferSize: frames, format: nil) { [self] buffer, _ in
                append(AVAudioPCMBuffer(copying: buffer))
            }
            return
        }
        #endif
        input.installTap(onBus: 0, bufferSize: frames, format: nil) { [self] buffer, _ in
            append(buffer)
        }
    }

    func append(_ input: AVAudioPCMBuffer) {
        lock.withLock {
            let frames = min(input.frameLength, audio.frameCapacity - audio.frameLength)
            guard frames > 0, input.format.sampleRate == audio.format.sampleRate,
                  let source = input.floatChannelData, let output = audio.floatChannelData?[0] else { return }
            let start = Int(audio.frameLength)
            let channels = Int(input.format.channelCount)
            let stride = input.stride
            var energy: Float = 0
            for i in 0..<Int(frames) {
                var value: Float = 0
                for c in 0..<channels { value += source[c][i * stride] }
                value /= Float(channels)
                output[start + i] = value
                energy += value * value
            }
            audio.frameLength += frames
            level = 10 * log10(max(1e-16, energy / Float(frames)))
        }
    }

    func samples() throws -> [Float] {
        try lock.withLock {
            guard audio.frameLength > 0,
                  let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
                  let converter = AVAudioConverter(from: audio.format, to: format),
                  let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Self.limit * format.sampleRate))
            else { throw TrialCaptureError.noAudio }
            var supplied = false
            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, state in
                if supplied {
                    state.pointee = .endOfStream
                    return nil
                }
                state.pointee = .haveData
                supplied = true
                return self.audio
            }
            guard status != .error, output.frameLength > 0, let data = output.floatChannelData?[0]
            else { throw TrialCaptureError.noAudio }
            return Array(UnsafeBufferPointer(start: data, count: Int(output.frameLength)))
        }
    }
}
#endif
