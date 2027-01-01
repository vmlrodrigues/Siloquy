import Foundation
import SwiftUI

@MainActor
class SoundManager: ObservableObject {
    static let shared = SoundManager()

    private let playbackEngine = SoundPlaybackEngine()
    @AppStorage("isSoundFeedbackEnabled") private var isSoundFeedbackEnabled = true

    private init() {
        setupSounds()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(reloadCustomSounds),
            name: NSNotification.Name("CustomSoundsChanged"),
            object: nil
        )
    }

    private func setupSounds() {
        let customSoundManager = CustomSoundManager.shared
        #if SILOQUY_REDESIGN
        let noWordsURL = CustomSoundManager.BuiltInSound.pebble.bundleURL
        #else
        let noWordsURL: URL? = nil
        #endif
        playbackEngine.setup(
            defaultStartURL: customSoundManager.builtInSoundURL(for: .start),
            defaultStopURL: customSoundManager.builtInSoundURL(for: .stop),
            noWordsURL: noWordsURL,
            errorURL: CustomSoundManager.BuiltInSound.sound7.bundleURL,
            customStartURL: customSoundManager.getCustomSoundURL(for: .start),
            customStopURL: customSoundManager.getCustomSoundURL(for: .stop)
        )
    }

    @objc private func reloadCustomSounds() {
        setupSounds()
    }

    func playStartSound(for cue: RecordingStartCue? = nil,
                        afterStart: (@MainActor @Sendable () -> Void)? = nil) {
        guard isSoundFeedbackEnabled else {
            afterStart?()
            return
        }
        playbackEngine.playStartSound(for: cue, afterStart: afterStart)
    }

    func playStopSound() {
        guard isSoundFeedbackEnabled else { return }
        playbackEngine.playStopSound()
    }

    #if SILOQUY_REDESIGN
    func playFinish(_ finish: DictationFinish) {
        guard isSoundFeedbackEnabled else { return }
        switch finish {
        case .wordsReady: playbackEngine.playStopSound()
        case .noWords: playbackEngine.playNoWordsSound()
        }
    }
    #endif
    
    func playErrorSound() {
        guard isSoundFeedbackEnabled else { return }
        playbackEngine.playErrorSound()
    }
    
    var isEnabled: Bool {
        get { isSoundFeedbackEnabled }
        set {
            objectWillChange.send()
            isSoundFeedbackEnabled = newValue
        }
    }
}

enum DictationFinish { case wordsReady, noWords }

#if SILOQUY_REDESIGN
/// One per take. Escape can arrive before the mic closes, while recognition
/// can finish before or after the user's audio resumption delay.
@MainActor
final class DictationFeedback {
    var play: (DictationFinish) -> Void = { SoundManager.shared.playFinish($0) }
    private var restored = false
    private var outcome: DictationFinish?

    func finish(_ result: DictationFinish) {
        guard outcome == nil else { return }
        outcome = result
        if restored { play(result) }
    }

    func audioRestored() {
        guard !restored else { return }
        restored = true
        if let outcome { play(outcome) }
    }
}
#endif
