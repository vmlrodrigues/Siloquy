import Foundation
@preconcurrency import AVFoundation
import os

/// Playback runs on its own queue. Invalidate a queued cue as soon as the take ends.
final class RecordingStartCue: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    var isCancelled: Bool { cancelled.withLock { $0 } }
    func cancel() { cancelled.withLock { $0 = true } }
}

final class SoundPlaybackEngine: @unchecked Sendable {
    private enum Sound {
        case start
        case stop
        case noWords
        case error
    }

    private let queue = DispatchQueue(label: "com.victorrodrigues.siloquy.soundPlayback", qos: .userInitiated)
    private let logger = Logger(subsystem: "com.victorrodrigues.siloquy", category: "SoundPlaybackEngine")

    private var startSound: AVAudioPlayer?
    private var stopSound: AVAudioPlayer?
    private var noWordsSound: AVAudioPlayer?
    private var errorSound: AVAudioPlayer?
    private var customStartSound: AVAudioPlayer?
    private var customStopSound: AVAudioPlayer?

    func setup(
        defaultStartURL: URL?,
        defaultStopURL: URL?,
        noWordsURL: URL?,
        errorURL: URL?,
        customStartURL: URL?,
        customStopURL: URL?
    ) {
        queue.async { [weak self] in
            guard let self else { return }

            self.startSound = self.makePlayer(from: defaultStartURL, volume: 0.4)
            self.stopSound = self.makePlayer(from: defaultStopURL, volume: 0.4)
            self.noWordsSound = self.makePlayer(from: noWordsURL, volume: 0.4)
            self.errorSound = self.makePlayer(from: errorURL, volume: 0.3)
            self.reloadCustomSoundsOnQueue(startURL: customStartURL, stopURL: customStopURL)
        }
    }

    func reloadCustomSounds(startURL: URL?, stopURL: URL?) {
        queue.async { [weak self] in
            self?.reloadCustomSoundsOnQueue(startURL: startURL, stopURL: stopURL)
        }
    }

    func playStartSound(for cue: RecordingStartCue? = nil,
                        afterStart: (@MainActor @Sendable () -> Void)? = nil) {
        play(.start, cue: cue, afterStart: afterStart)
    }

    func playStopSound() {
        play(.stop)
    }

    func playNoWordsSound() {
        play(.noWords)
    }

    func playErrorSound() {
        play(.error)
    }

    private func reloadCustomSoundsOnQueue(startURL: URL?, stopURL: URL?) {
        if customStartSound?.isPlaying == true {
            customStartSound?.stop()
        }
        if customStopSound?.isPlaying == true {
            customStopSound?.stop()
        }

        customStartSound = makePlayer(from: startURL, volume: 0.4)
        customStopSound = makePlayer(from: stopURL, volume: 0.4)
    }

    private func play(_ sound: Sound, cue: RecordingStartCue? = nil,
                      afterStart: (@MainActor @Sendable () -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self, cue?.isCancelled != true else { return }

            let player: AVAudioPlayer?
            switch sound {
            case .start:
                player = self.customStartSound ?? self.startSound
            case .stop:
                player = self.customStopSound ?? self.stopSound
            case .noWords:
                player = self.noWordsSound
            case .error:
                player = self.errorSound
            }

            #if SILOQUY_REDESIGN
            // A quick restart shouldn't record the tail of the previous cue.
            if sound == .start {
                let finishes = [self.noWordsSound, self.stopSound, self.customStopSound]
                for case let previous? in finishes where previous.isPlaying {
                    previous.stop()
                    previous.currentTime = 0
                }
            }
            #endif
            if sound == .start {
                guard cue?.isCancelled != true else { return }
                #if LOCAL_BUILD
                self.logger.notice("Dev start sound playback requested")
                #endif
                let accepted = player?.play() == true
                #if LOCAL_BUILD
                self.logger.notice("Dev start sound playback accepted=\(accepted, privacy: .public)")
                #endif
                if cue?.isCancelled == true {
                    if accepted {
                        player?.stop()
                        player?.currentTime = 0
                    }
                    return
                }
                if let afterStart {
                    Task { @MainActor in
                        guard cue?.isCancelled != true else { return }
                        afterStart()
                    }
                }
                return
            }
            player?.play()
        }
    }

    private func makePlayer(from url: URL?, volume: Float) -> AVAudioPlayer? {
        guard let url else { return nil }

        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.volume = volume
            player.prepareToPlay()
            return player
        } catch {
            logger.error("Failed to load sound: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
