import CoreAudio
import Foundation
import os

/// One per take. The audio thread can deliver samples before AudioOutputUnitStart
/// returns and while the transcription session is being prepared.
final class RecordingInput: Sendable {
    typealias Sink = (Data) -> Void

    private struct State {
        var bluetooth = false
        var startup = BluetoothStartup()
        var ready = false
        var pending: [Data]? = []
        var sink: Sink?
    }

    /// #153. A Bluetooth mic can send a short burst before a long stretch of
    /// digital silence. Check 12 consecutive 10 ms windows of the 16 kHz mono
    /// stream. Carry partial windows across callbacks of any size.
    private struct BluetoothStartup {
        private static let framesPerWindow = 160
        private var frames = 0
        private var hasSignal = false
        private var consecutiveWindows = 0

        mutating func observe(_ samples: UnsafeBufferPointer<Int16>) -> Bool {
            var offset = 0
            while offset < samples.count {
                let count = min(Self.framesPerWindow - frames, samples.count - offset)
                let end = offset + count
                if !hasSignal {
                    hasSignal = samples[offset..<end].contains { $0 != 0 }
                }
                offset = end
                frames += count
                if frames == Self.framesPerWindow {
                    consecutiveWindows = hasSignal ? consecutiveWindows + 1 : 0
                    frames = 0
                    hasSignal = false
                    if consecutiveWindows == 12 { return true }
                }
            }
            return false
        }
    }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let onRouteChange: (@Sendable (RecordingInput) -> Void)?

    init(onRouteChange: (@Sendable (RecordingInput) -> Void)? = nil) {
        self.onRouteChange = onRouteChange
    }

    var isReady: Bool { state.withLockUnchecked { $0.ready } }
    var isBluetooth: Bool { state.withLockUnchecked { $0.bluetooth } }

    /// Only inspect the prefix after stopping a start that never reached connect().
    /// Gaps can prevent the ready cue even when the file contains speech.
    var hasBufferedSignal: Bool {
        let buffers = state.withLockUnchecked { $0.pending ?? [] }
        return buffers.contains { $0.contains { $0 != 0 } }
    }

    enum Failure: Error { case timedOut }

    /// Start the deadline once the unit has opened. Poll only during startup,
    /// off the audio thread. A stopped or superseded take never announces ready.
    @MainActor
    func waitUntilReady(timeout: Duration = .seconds(3), isCurrent: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while true {
            try Task.checkCancellation()
            guard isCurrent() else { throw CancellationError() }
            if isReady { return }
            guard ContinuousClock.now < deadline else { throw Failure.timedOut }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Set before starting the audio unit, including on a mid-start route change.
    func select(transport: UInt32?) {
        state.withLockUnchecked {
            $0.bluetooth = transport == kAudioDeviceTransportTypeBluetooth ||
                transport == kAudioDeviceTransportTypeBluetoothLE
            $0.startup = BluetoothStartup()
            $0.ready = false
        }
        // Device setup queue only. Never schedule UI work from receive().
        onRouteChange?(self)
    }

    /// Gate only the ready cue. Keep every sample, including quiet early speech.
    func receive(_ samples: UnsafeBufferPointer<Int16>) {
        guard !samples.isEmpty else { return }
        let sink = state.withLockUnchecked { state -> Sink? in
            if !state.ready {
                state.ready = !state.bluetooth || state.startup.observe(samples)
            }
            if state.pending != nil {
                state.pending?.append(Data(buffer: samples))
                return nil
            }
            return state.sink
        }
        sink?(Data(buffer: samples))
    }

    /// Stay in buffering mode until the entire prefix has been sent. In particular
    /// a new callback must not overtake the first live buffer. File sessions pass nil.
    func connect(to sink: Sink?) {
        while true {
            let batch = state.withLockUnchecked { state -> [Data]? in
                guard let pending = state.pending else { return nil }
                if sink == nil || pending.isEmpty {
                    state.pending = nil
                    state.sink = sink
                    return nil
                }
                state.pending = []
                return pending
            }
            guard let batch, let sink else { return }
            batch.forEach(sink)
        }
    }
}
