import CoreAudio
import Foundation
import Testing
@testable import Siloquy

@MainActor
struct RecorderStartupTests {
    @Test(arguments: [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE],
          [73, 160, 256, 960, 4096])
    func residualAudioBeforeBluetoothSilenceCannotStartTheTimer(transport: UInt32, chunk: Int) {
        let input = RecordingInput()
        input.select(transport: transport)
        #expect(input.isBluetooth)
        // Synthetic 96 ms burst followed by 574 ms of zeros. The previous
        // first-sample-after-40-ms rule fired during the burst.
        let prefix = [Int16](repeating: 7, count: 1536) + [Int16](repeating: 0, count: 9184)
        let audio = prefix + [Int16](repeating: -1, count: 1919)
        for start in stride(from: 0, to: audio.count, by: chunk) {
            audio[start..<min(audio.count, start + chunk)].withUnsafeBufferPointer(input.receive)
            #expect(!input.isReady)
        }
        let tail = [Int16(-1), 0, 3]
        tail.withUnsafeBufferPointer(input.receive)
        #expect(input.isReady)
        var delivered = Data()
        input.connect { delivered.append($0) }
        #expect(delivered == (audio + tail).withUnsafeBufferPointer { Data(buffer: $0) })
    }

    @Test func changingBluetoothInputResetsPartialWindowAndPriorProgress() {
        let input = RecordingInput()
        input.select(transport: kAudioDeviceTransportTypeBluetooth)
        [Int16](repeating: 1, count: 1919).withUnsafeBufferPointer(input.receive)
        #expect(!input.isReady)
        input.select(transport: kAudioDeviceTransportTypeBluetoothLE)
        [Int16](repeating: 1, count: 1919).withUnsafeBufferPointer(input.receive)
        #expect(!input.isReady)
        [Int16(1)].withUnsafeBufferPointer(input.receive)
        #expect(input.isReady)
        input.select(transport: nil)
        #expect(!input.isBluetooth)
        #expect(!input.isReady)
        [Int16(0)].withUnsafeBufferPointer(input.receive)
        #expect(input.isReady)
    }

    @Test func oneSilentWindowResetsTheStreakEvenAcrossCallbackBoundaries() {
        let input = RecordingInput()
        input.select(transport: kAudioDeviceTransportTypeBluetooth)
        let almost = [Int16](repeating: 1, count: 1760)
        (almost + [Int16](repeating: 0, count: 79)).withUnsafeBufferPointer(input.receive)
        ([Int16](repeating: 0, count: 81) + almost).withUnsafeBufferPointer(input.receive)
        #expect(!input.isReady)
        [Int16](repeating: 1, count: 160).withUnsafeBufferPointer(input.receive)
        #expect(input.isReady)
    }

    @Test func warmBluetoothStartNeedsExactlyTwelveCompleteWindows() {
        let input = RecordingInput()
        input.select(transport: kAudioDeviceTransportTypeBluetooth)
        // A single quiet nonzero sample early in each window is sufficient.
        let quiet = [Int16(-1)] + [Int16](repeating: 0, count: 159)
        for _ in 0..<11 {
            quiet.withUnsafeBufferPointer(input.receive)
            #expect(!input.isReady)
        }
        quiet.dropLast().withUnsafeBufferPointer(input.receive)
        #expect(!input.isReady)
        [Int16(0)].withUnsafeBufferPointer(input.receive)
        #expect(input.isReady)
    }

    @Test func isolatedNoiseCannotTimeOutAsAReadyMicrophone() async {
        let input = RecordingInput()
        input.select(transport: kAudioDeviceTransportTypeBluetoothLE)
        let intermittent = [Int16](repeating: 1, count: 1760) + [Int16](repeating: 0, count: 160)
        for _ in 0..<25 { intermittent.withUnsafeBufferPointer(input.receive) }
        await #expect(throws: RecordingInput.Failure.timedOut) {
            try await input.waitUntilReady(timeout: .zero) { true }
        }
        #expect(input.hasBufferedSignal)
        input.connect(to: nil)
        #expect(!input.hasBufferedSignal)
    }

    @Test(arguments: [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE])
    func bluetoothSilenceIsNotReadyAndQuietAudioIsEnough(transport: UInt32) async throws {
        let input = RecordingInput()
        input.select(transport: transport)
        let silence = [Int16](repeating: 0, count: 320)
        // 640 ms at 16 kHz.
        for _ in 0..<32 {
            silence.withUnsafeBufferPointer(input.receive)
            #expect(!input.isReady)
        }
        let quiet = [Int16](repeating: -1, count: 1920)
        quiet.withUnsafeBufferPointer(input.receive)
        try await input.waitUntilReady(timeout: .zero) { true }
        silence.withUnsafeBufferPointer(input.receive)
        #expect(input.isReady)
        var received = [Data]()
        input.connect { received.append($0) }
        #expect(received.count == 34)
        #expect(received[32] == quiet.withUnsafeBufferPointer { Data(buffer: $0) })
        #expect(received[33] == silence.withUnsafeBufferPointer { Data(buffer: $0) })
    }

    @Test(arguments: [kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB,
                      kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate])
    func otherInputsWaitForOneBufferEvenInAQuietRoom(transport: UInt32) {
        let input = RecordingInput()
        input.select(transport: transport)
        #expect(!input.isBluetooth)
        [Int16]().withUnsafeBufferPointer(input.receive)
        #expect(!input.isReady)
        [Int16(0)].withUnsafeBufferPointer(input.receive)
        #expect(input.isReady)
    }

    @Test func startupDeviceChangeRequiresAudioFromTheNewRoute() {
        let input = RecordingInput()
        input.select(transport: kAudioDeviceTransportTypeBuiltIn)
        [Int16(1)].withUnsafeBufferPointer(input.receive)
        #expect(input.isReady)
        input.select(transport: kAudioDeviceTransportTypeBluetooth)
        [Int16(0)].withUnsafeBufferPointer(input.receive)
        #expect(!input.isReady)
        input.select(transport: kAudioDeviceTransportTypeBuiltIn)
        #expect(!input.isReady)
        [Int16(0)].withUnsafeBufferPointer(input.receive)
        #expect(input.isReady)
    }

    @Test func streamCannotOvertakeOrDuplicateTheFirstWordsDuringHandoff() {
        let input = RecordingInput()
        func send(_ value: Int16) { [value].withUnsafeBufferPointer(input.receive) }
        send(1)
        send(2)
        var received: [Int16] = []
        input.connect { chunk in
            received.append(chunk.withUnsafeBytes { $0.loadUnaligned(as: Int16.self) })
            // The input callback can fire while the pending prefix is being sent.
            if received.count == 1 { send(3) }
        }
        send(4)
        input.connect { _ in Issue.record("Replaced the connected stream") }
        send(5)
        #expect(received == [1, 2, 3, 4, 5])
    }

    @Test func fileOnlyTakeNeverReplaysBufferedAudio() {
        let input = RecordingInput()
        [Int16(1)].withUnsafeBufferPointer(input.receive)
        input.connect(to: nil)
        [Int16(2)].withUnsafeBufferPointer(input.receive)
        input.connect { _ in Issue.record("A file-only take leaked into another stream") }
        [Int16(3)].withUnsafeBufferPointer(input.receive)
    }

    @Test func noCallbacksAndDigitalSilenceBothTimeOut() async {
        let input = RecordingInput()
        input.select(transport: kAudioDeviceTransportTypeBluetooth)
        for _ in 0..<2 {
            await #expect(throws: RecordingInput.Failure.timedOut) {
                try await input.waitUntilReady(timeout: .zero) { true }
            }
            [Int16(0)].withUnsafeBufferPointer(input.receive)
        }
    }

    @Test func staleTakeCannotAnnounceEvenIfSignalArrived() async {
        let input = RecordingInput()
        [Int16(1)].withUnsafeBufferPointer(input.receive)
        await #expect(throws: CancellationError.self) {
            try await input.waitUntilReady { false }
        }
    }

    @Test(arguments: [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE])
    func stalledHeadsetCanRecoverWithoutDiscardingThePrefix(transport: UInt32) async throws {
        let input = RecordingInput()
        input.select(transport: transport)
        let zeros = [Int16](repeating: 0, count: 32000)
        zeros.withUnsafeBufferPointer(input.receive)
        let signal = [Int16](repeating: 2, count: 1920)
        var retries = 0
        try await input.waitUntilReady(retryAfter: .zero, retryBluetooth: { route in
            retries += 1
            #expect(input.canRetryBluetoothStart(route: route))
            try input.prepareToResumeInput()
            signal.dropLast().withUnsafeBufferPointer(input.receive)
            #expect(!input.isReady)
            signal.suffix(1).withUnsafeBufferPointer(input.receive)
            return true
        }) { true }
        #expect(retries == 1)
        #expect(input.isReady)
        var delivered = Data()
        input.connect { delivered.append($0) }
        #expect(delivered == (zeros + signal).withUnsafeBufferPointer { Data(buffer: $0) })
    }

    @Test(arguments: [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE],
          [1700, 1970])
    func lateBurstDefersTheRetryWithoutSpendingIt(transport: UInt32, burstMS: Int) async throws {
        let input = RecordingInput()
        input.select(transport: transport)
        let burst = [Int16](repeating: 3, count: 160)
        let recovered = [Int16](repeating: 5, count: 1920)
        var attempts = 0
        // Advance only the readiness checks. Bracket the actual receipt of the
        // packet so test runner scheduling cannot move it across the cutoff.
        let before = ContinuousClock.now
        burst.withUnsafeBufferPointer(input.receive)
        let after = ContinuousClock.now
        let start = before - .milliseconds(burstMS)
        var checks = [start, start + .seconds(2), before + .milliseconds(499),
                      after + .milliseconds(500)].makeIterator()
        var now = start
        try await input.waitUntilReady(clock: {
            now = checks.next() ?? start + .seconds(3)
            return now
        }, retryBluetooth: { route in
            attempts += 1
            #expect(now == after + .milliseconds(500))
            #expect(input.canRetryBluetoothStart(route: route, at: now))
            try input.prepareToResumeInput()
            recovered.withUnsafeBufferPointer(input.receive)
            return true
        }) { true }
        #expect(attempts == 1)
        var delivered = Data()
        input.connect { delivered.append($0) }
        #expect(delivered == (burst + recovered).withUnsafeBufferPointer { Data(buffer: $0) })
    }

    @Test func bluetoothCanRecoverNaturallyWhileRetryIsDeferred() async throws {
        let input = RecordingInput()
        input.select(transport: kAudioDeviceTransportTypeBluetooth)
        [Int16](repeating: 1, count: 160).withUnsafeBufferPointer(input.receive)
        // Supply the remaining 110 ms as soon as the first readiness check yields.
        Task { @MainActor in
            [Int16](repeating: 2, count: 1760).withUnsafeBufferPointer(input.receive)
        }
        try await input.waitUntilReady(retryAfter: .zero, retryBluetooth: { _ in
            Issue.record("Restarted an input that recovered on its own")
            return false
        }) { true }
        #expect(input.isReady)
    }

    @Test(arguments: [true, false])
    func deferredRetryIsAbandonedOnStopOrRouteChange(stop: Bool) async {
        let input = RecordingInput()
        input.select(transport: kAudioDeviceTransportTypeBluetooth)
        [Int16](repeating: 1, count: 160).withUnsafeBufferPointer(input.receive)
        Task { @MainActor in
            if stop {
                input.requestStop()
            } else {
                // The new Bluetooth route has no signal, but must not inherit the retry.
                input.select(transport: kAudioDeviceTransportTypeBluetoothLE)
            }
        }
        do {
            try await input.waitUntilReady(timeout: .seconds(1), retryAfter: .zero, retryBluetooth: { _ in
                Issue.record("Restarted a stopped or replaced input")
                return false
            }) { true }
            Issue.record("Announced readiness without a live mic")
        } catch is CancellationError {
            #expect(stop)
        } catch RecordingInput.Failure.timedOut {
            #expect(!stop)
        } catch {
            Issue.record(error)
        }
    }

    @Test func deferredRetryCannotStartANewTimeoutBudget() async {
        let input = RecordingInput()
        input.select(transport: kAudioDeviceTransportTypeBluetooth)
        let start = ContinuousClock.now - .milliseconds(1970)
        [Int16](repeating: 2, count: 160).withUnsafeBufferPointer(input.receive)
        var attempts = 0
        // The delayed retry gets the remainder of five seconds from the initial
        // start. No signal arrives after the restart.
        var checks = [start, start + .seconds(2), ContinuousClock.now + .milliseconds(500),
                      start + .milliseconds(4999), start + .seconds(5)].makeIterator()
        var now = start
        await #expect(throws: RecordingInput.Failure.timedOut) {
            try await input.waitUntilReady(clock: {
                now = checks.next() ?? start + .seconds(6)
                return now
            }, retryBluetooth: { _ in
                attempts += 1
                try input.prepareToResumeInput()
                return true
            }) { true }
        }
        #expect(attempts == 1)
        #expect(now == start + .seconds(5))
    }

    @Test func separateBluetoothStartsCannotCombineTheirReadinessStreaks() throws {
        let input = RecordingInput()
        input.select(transport: kAudioDeviceTransportTypeBluetooth)
        let burst = [Int16](repeating: 2, count: 960)
        burst.withUnsafeBufferPointer(input.receive)
        try input.prepareToResumeInput()
        burst.withUnsafeBufferPointer(input.receive)
        #expect(!input.isReady)
        #expect(input.hasBufferedSignal)
        burst.withUnsafeBufferPointer(input.receive)
        #expect(input.isReady)
        // A final callback can arrive while AudioOutputUnitStop is running.
        try input.prepareToResumeInput()
        #expect(!input.isReady)
        #expect(input.hasBufferedSignal)
    }

    @Test(arguments: [true, false])
    func unresponsiveBluetoothInputRetriesOnlyOnce(sendsZeros: Bool) async {
        let input = RecordingInput()
        input.select(transport: kAudioDeviceTransportTypeBluetooth)
        if sendsZeros { [Int16(0)].withUnsafeBufferPointer(input.receive) }
        var retries = 0
        await #expect(throws: RecordingInput.Failure.timedOut) {
            try await input.waitUntilReady(timeout: .milliseconds(100), retryAfter: .zero, retryBluetooth: { _ in
                retries += 1
                return true
            }) { true }
        }
        #expect(retries == 1)
        #expect(!input.isReady && !input.hasBufferedSignal)
    }

    @Test(arguments: [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBuiltIn,
                      kAudioDeviceTransportTypeUSB])
    func neverRestartAnActiveSignalOrANonBluetoothMic(transport: UInt32) async {
        let input = RecordingInput()
        input.select(transport: transport)
        if input.isBluetooth {
            [Int16](repeating: 1, count: 1800).withUnsafeBufferPointer(input.receive)
        }
        await #expect(throws: RecordingInput.Failure.timedOut) {
            try await input.waitUntilReady(timeout: .milliseconds(80), retryAfter: .zero, retryBluetooth: { _ in
                Issue.record("Interrupted a live signal or non-Bluetooth microphone")
                return false
            }) { true }
        }
    }

    @Test func queuedRestartIsInvalidAfterRouteChangeOrStop() async {
        let input = RecordingInput()
        input.select(transport: kAudioDeviceTransportTypeBluetooth)
        var attempts = 0
        await #expect(throws: CancellationError.self) {
            try await input.waitUntilReady(retryAfter: .zero, retryBluetooth: { route in
                attempts += 1
                input.select(transport: kAudioDeviceTransportTypeBluetoothLE)
                #expect(!input.canRetryBluetoothStart(route: route))
                input.requestStop()
                try input.prepareToResumeInput()
                Issue.record("Reopened a cancelled recording")
                return true
            }) { true }
        }
        #expect(attempts == 1)
    }
}
