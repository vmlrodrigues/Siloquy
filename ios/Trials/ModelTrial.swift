import AVFoundation
import FluidAudio

struct Segment: Decodable { let text: String }
enum TrialError: Error { case load(String), format, incomplete }

final class TinyModel {
    let handle: OpaquePointer
    deinit { tinyasr_free(handle) }

    init(_ dir: URL) throws {
        var error = [CChar](repeating: 0, count: 512)
        guard let model = tinyasr_load_file(dir.appendingPathComponent("english.tzf").path,
                                            dir.appendingPathComponent("vad.onnx").path, &error, 512)
        else { throw TrialError.load(String(cString: error)) }
        tinyasr_set_threads(model, 4)
        handle = model
    }

    func transcribe(_ samples: [Float], _ lang: String) throws -> String {
        var error = [CChar](repeating: 0, count: 512)
        guard let file = tinyasr_file_new(handle, lang, 4, &error, 512)
        else { throw TrialError.load(String(cString: error)) }
        defer { tinyasr_file_free(file) }
        var text = [String]()
        func drain() throws {
            while let ptr = tinyasr_file_next(file) {
                let segments = try JSONDecoder().decode([Segment].self, from: Data(String(cString: ptr).utf8))
                text.append(contentsOf: segments.map(\.text))
            }
        }
        samples.withUnsafeBufferPointer { tinyasr_file_push(file, $0.baseAddress, $0.count) }
        try drain()
        tinyasr_file_finish(file)
        try drain()
        return text.joined(separator: " ")
    }
}

struct ModelTrial {
    static func run(at dir: URL) async throws {
        let clock = ContinuousClock()
        var start = clock.now
        let tiny = try TinyModel(dir)
        print("TinyASR load", clock.now - start)
        let q8 = dir.appendingPathComponent("nano/q8")
        start = clock.now
        let nano = try await CoherePipeline.loadModels(encoderDir: q8, decoderDir: q8, vocabDir: q8,
            model: .transcribe2Nano, computeUnits: .cpuOnly, wordTimestamps: false)
        let pipeline = CoherePipeline()
        print("Nano load", clock.now - start)
        for name in ["en-colour", "en-tech", "en-repeat", "pt-simple", "pt-tech"] {
            let file = try AVAudioFile(forReading: dir.appendingPathComponent(name + ".wav"))
            guard file.processingFormat.sampleRate == 16000, file.processingFormat.channelCount == 1,
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
            else { throw TrialError.format }
            try file.read(into: buffer)
            guard let channel = buffer.floatChannelData?[0] else { throw TrialError.format }
            let floats = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            let lang = String(name.prefix(2))
            print(name, Double(floats.count)/16000)
            start = clock.now
            let text = try tiny.transcribe(floats, lang)
            print("TinyASR", clock.now - start, text)
            start = clock.now
            let output = try await pipeline.transcribeLong(audio: floats, models: nano,
                language: lang == "pt" ? .portuguese : .english, transcriptMode: .verbatim)
            print("Nano", clock.now - start, output.text)
            guard output.cappedWindows == 0 else { throw TrialError.incomplete }
        }
    }
}

#if os(macOS)
@main
struct TrialCommand {
    static func main() async throws {
        try await ModelTrial.run(at: URL(fileURLWithPath: FileManager.default.currentDirectoryPath))
    }
}
#endif
