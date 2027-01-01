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
        var route = 0
        var stopping = false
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
        private(set) var lastSignal: ContinuousClock.Instant?

        mutating func observe(_ samples: UnsafeBufferPointer<Int16>) -> Bool {
            var offset = 0
            while offset < samples.count {
                let count = min(Self.framesPerWindow - frames, samples.count - offset)
                let end = offset + count
                if !hasSignal {
                    hasSignal = samples[offset..<end].contains { $0 != 0 }
                    if hasSignal { lastSignal = .now }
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

    // #157. Core Audio can report a successful start while macOS is still
    // acquiring the headset. Never interrupt a new route or incoming speech.
    func canRetryBluetoothStart(route: Int, at now: ContinuousClock.Instant = .now) -> Bool {
        state.withLockUnchecked { state in
            guard state.route == route, state.bluetooth, !state.ready, !state.stopping else { return false }
            guard let lastSignal = state.startup.lastSignal else { return true }
            return lastSignal.duration(to: now) >= .milliseconds(500)
        }
    }

    func requestStop() {
        state.withLockUnchecked { $0.stopping = true }
    }

    /// With the unit stopped, discard only the readiness streak. Two short
    /// bursts on opposite sides of a restart must never add up to a ready cue.
    func prepareToResumeInput() throws {
        try state.withLockUnchecked {
            guard !$0.stopping else { throw CancellationError() }
            // A callback may have completed the streak as the unit stopped.
            $0.ready = false
            $0.startup = BluetoothStartup()
        }
    }

    /// Start the deadline once the unit has opened. Poll only during startup,
    /// off the audio thread. A stopped or superseded take never announces ready.
    @MainActor
    func waitUntilReady(timeout: Duration = .seconds(3), retryAfter: Duration = .seconds(2),
                        clock: () -> ContinuousClock.Instant = { .now },
                        retryBluetooth: (@MainActor (Int) async throws -> Bool)? = nil,
                        isCurrent: () -> Bool) async throws {
        let start = clock()
        var deadline = start + timeout
        let route = state.withLockUnchecked { $0.route }
        var retry = retryBluetooth
        while true {
            try Task.checkCancellation()
            let (stopping, ready) = state.withLockUnchecked { ($0.stopping, $0.ready) }
            guard isCurrent(), !stopping else { throw CancellationError() }
            if ready { return }
            let now = clock()
            guard now < deadline else { throw Failure.timedOut }
            // A short burst near two seconds can defer the retry. Keep checking
            // until the input settles, recovers on its own or reaches the deadline.
            if let restart = retry, now >= start + retryAfter, canRetryBluetoothStart(route: route, at: now) {
                retry = nil
                if try await restart(route) {
                    // A deferred restart shares the original five-second budget.
                    deadline = start + retryAfter + timeout
                }
                continue
            }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    /// Set before starting the audio unit, including on a mid-start route change.
    func select(transport: UInt32?) {
        state.withLockUnchecked {
            $0.route += 1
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
