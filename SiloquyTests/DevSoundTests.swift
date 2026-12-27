#if SILOQUY_REDESIGN
import AVFoundation
import Testing
@testable import Siloquy

@MainActor
struct DevSoundTests {
    typealias Cue = CustomSoundManager.SoundType
    typealias Sound = CustomSoundManager.BuiltInSound

    @Test func defaultCuesAreBundledAndPlayable() throws {
        #expect(Cue.start.defaultBuiltInSound == .velvet)
        #expect(Cue.stop.defaultBuiltInSound == .felt)
        for (sound, name, duration) in [(Sound.velvet, "Velvet", 0.207), (.felt, "Felt", 0.334), (.pebble, "Pebble", 0.225)] {
            let url = try #require(sound.bundleURL)
            #expect(url.lastPathComponent == name + ".wav")
            #expect(sound.displayName == name)
            let player = try AVAudioPlayer(contentsOf: url)
            #expect(abs(player.duration - duration) < 0.001)
            #expect(player.format.sampleRate == 48_000)
            #expect(player.numberOfChannels == 1)
        }
    }

    @Test(arguments: [DictationFinish.noWords, .wordsReady], [true, false])
    func finishPlaysOnceAfterAudioReturns(result: DictationFinish, restoreFirst: Bool) {
        let feedback = DictationFeedback()
        var heard: [DictationFinish] = []
        feedback.play = { heard.append($0) }
        if restoreFirst { feedback.audioRestored() }
        else { feedback.finish(result) }
        #expect(heard.isEmpty)
        if restoreFirst { feedback.finish(result) }
        else { feedback.audioRestored() }
        #expect(heard == [result])
        feedback.finish(result == .noWords ? .wordsReady : .noWords)
        feedback.audioRestored()
        #expect(heard == [result])
    }

    @Test func delayedAudioRestorationCannotPlayOverTheNextTake() {
        let recorder = Recorder()
        recorder.beginDictation()
        let previous = recorder.feedback
        previous.play = { _ in Issue.record("Previous take played after restart") }
        previous.finish(.noWords)
        recorder.beginDictation()
        var heard: [DictationFinish] = []
        recorder.feedback.play = { heard.append($0) }
        recorder.audioRestored(for: previous)
        recorder.feedback.finish(.wordsReady)
        #expect(heard.isEmpty)
        recorder.audioRestored(for: recorder.feedback)
        #expect(heard == [.wordsReady])
    }

    @Test func upgradeHonoursEachSavedSoundIndependently() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(Cue.start.savedBuiltInSound(in: defaults) == .velvet)
        #expect(Cue.stop.savedBuiltInSound(in: defaults) == .felt)
        defaults.set("Lower Reversed", forKey: Cue.stop.builtInSoundKey)
        #expect(Cue.stop.savedBuiltInSound(in: defaults) == .lowerReversed)
        #expect(Sound.lowerReversed.bundleURL != nil)
        defaults.set("Lower", forKey: Cue.stop.builtInSoundKey)
        #expect(Cue.stop.savedBuiltInSound(in: defaults) == .lower)
        #expect(Cue.start.savedBuiltInSound(in: defaults) == .velvet)
        defaults.set("sound1", forKey: Cue.start.builtInSoundKey)
        defaults.set("removed", forKey: Cue.stop.builtInSoundKey)
        #expect(Cue.start.savedBuiltInSound(in: defaults) == .sound1)
        #expect(Cue.stop.savedBuiltInSound(in: defaults) == .felt)

        for index in 1...7 {
            let id = "sound\(index)"
            defaults.set(id, forKey: Cue.stop.builtInSoundKey)
            let sound = Cue.stop.savedBuiltInSound(in: defaults)
            #expect(sound.rawValue == id)
            #expect(sound.displayName == "Sound \(index)")
            #expect(sound.bundleURL != nil)
        }
    }
}
#endif
