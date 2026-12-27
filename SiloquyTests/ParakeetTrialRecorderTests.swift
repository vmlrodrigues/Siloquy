#if LOCAL_BUILD && SILOQUY_REDESIGN
import AVFoundation
import Testing
@testable import Siloquy

struct ParakeetTrialRecorderTests {
    @Test(arguments: [8_000, 16_000, 44_100, 48_000, 96_000])
    func monoAndStereoProduceOneSecondAt16kHz(rate: Int) throws {
        let channels: AVAudioChannelCount = rate < 44_100 ? 1 : 2
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: channels))
        let take = try ParakeetTrialTake(format: format)
        let chunk = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate / 10)))
        chunk.frameLength = chunk.frameCapacity
        let data = try #require(chunk.floatChannelData)
        for frame in 0..<Int(chunk.frameLength) {
            let sample = Float(sin(440 * 2 * Double.pi * Double(frame) / Double(rate)))
            data[0][frame] = sample * 0.5
            if channels == 2 { data[1][frame] = sample * 0.1 }
        }
        for _ in 0..<10 { take.append(chunk) }
        let samples = try take.samples()
        #expect(samples.count == 16_000)
        #expect(take.seconds == 1)
        let peak = try #require(samples.max())
        #expect(abs(peak - (channels == 1 ? 0.5 : 0.3)) < 0.01)
        #expect(abs(take.power - (channels == 1 ? -9.03 : -13.47)) < 0.1)
    }

    @Test func thirtySecondLimitClipsTheFinalBufferAndRejectsExtraSamples() throws {
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let take = try ParakeetTrialTake(format: format)
        #expect(throws: (any Error).self) { try take.samples() }
        let input = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_001))
        input.frameLength = input.frameCapacity
        let data = try #require(input.floatChannelData)
        data[0].update(repeating: 0.25, count: Int(input.frameLength))
        for _ in 0..<30 { take.append(input) }
        data[0].update(repeating: 1, count: Int(input.frameLength))
        take.append(input)
        let samples = try take.samples()
        #expect(take.seconds == 30)
        #expect(samples.count == 480_000)
        #expect(samples.last == 0.25)
    }
}
#endif
