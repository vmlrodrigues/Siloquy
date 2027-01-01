#if SILOQUY_REDESIGN
import AVFoundation
import CoreAudio
import Foundation
import os
import SwiftData
import Testing
@testable import Siloquy

@MainActor
struct DevRetentionTests {
    @MainActor private final class Fixture {
        let name: String
        let defaults: UserDefaults
        let folder: URL
        let recordings: URL
        private var container: ModelContainer?
        var context: ModelContext { container!.mainContext }
        let cleanup: TranscriptionAutoCleanupService

        init(memoryOnly: Bool = false, saveChanges: @escaping (ModelContext) throws -> Void = { try $0.save() },
             warn: @escaping @MainActor (String) -> Void = { _ in }) throws {
            let suite = UUID().uuidString
            name = suite
            defaults = try #require(UserDefaults(suiteName: suite))
            folder = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
            recordings = folder.appendingPathComponent("Recordings", isDirectory: true)
            try FileManager.default.createDirectory(at: recordings, withIntermediateDirectories: true)
            let config = memoryOnly
                ? ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
                : ModelConfiguration(url: folder.appendingPathComponent("test.store"), cloudKitDatabase: .none)
            container = try ModelContainer(for: Transcription.self, SessionMetric.self, WordReplacement.self,
                                           configurations: config)
            cleanup = TranscriptionAutoCleanupService(defaults: defaults, recordingsDirectory: recordings,
                                                      saveChanges: saveChanges, warn: warn)
        }

        func close() {
            cleanup.stopMonitoring()
            if let container, container.hasPersistentStores {
                if #available(macOS 15.0, *) { try? container.erase() }
                else { container.deleteAllData() }
            }
            container = nil
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder)
        }

        func audio(_ name: String) throws -> URL {
            let url = recordings.appendingPathComponent(name)
            try Data([1]).write(to: url)
            return url
        }

        func insert(_ status: TranscriptionStatus, audio: URL, age: TimeInterval = 0) throws -> Transcription {
            let row = Transcription(text: "synthetic", duration: 1, audioFileURL: audio.absoluteString, transcriptionStatus: status)
            row.timestamp = Date().addingTimeInterval(-age)
            context.insert(row)
            try context.save()
            return row
        }
    }

    private final class SlowRecorder: Recorder {
        var duringStart: (() async -> Void)?
        var startupAudio: [Int16]?
        var duringStop: (() async -> Void)?
        var stops = 0
        var started: [URL] = []
        var finishes: [DictationFinish] = []
        var input: RecordingInput?
        var sendFirstBuffer = true
        var readyCues = 0
        var retries = 0
        var duringRetry: (() async -> Void)?

        override func beginDictation() {
            super.beginDictation()
            feedback.play = { [weak self] in self?.finishes.append($0) }
        }

        override func scheduleSystemMute(afterDelayNanoseconds delay: UInt64) {}

        override func signalReady() { readyCues += 1 }

        override func startRecording(toOutputFile url: URL, input: RecordingInput) async throws {
            if let startupAudio {
                let format = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000,
                                                       channels: 1, interleaved: false))
                let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(startupAudio.count)))
                buffer.frameLength = buffer.frameCapacity
                let channel = try #require(buffer.int16ChannelData)
                channel[0].update(from: startupAudio, count: startupAudio.count)
                let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                           commonFormat: .pcmFormatInt16, interleaved: false)
                try file.write(from: buffer)
                input.select(transport: kAudioDeviceTransportTypeBluetooth)
                startupAudio.withUnsafeBufferPointer(input.receive)
            } else {
                try Data([1, 2]).write(to: url)
            }
            started.append(url)
            self.input = input
            if sendFirstBuffer { [Int16(1)].withUnsafeBufferPointer(input.receive) }
            let callback = duringStart
            duringStart = nil
            await callback?()
        }

        override func retryBluetoothStart(_ input: RecordingInput, route: Int) async throws -> Bool {
            guard self.input === input, input.canRetryBluetoothStart(route: route) else { return false }
            retries += 1
            guard let duringRetry else { return false }
            await duringRetry()
            return true
        }

        override func stopRecording() async {
            stops += 1
            let callback = duringStop
            duringStop = nil
            await callback?()
            feedback.audioRestored()
        }
    }

    private final class Models: TranscriptionModelManager {
        override var currentTranscriptionModel: (any TranscriptionModel)? {
            // A file session with an empty model directory starts no background recognition.
            TranscriptionModelRegistry.appModels.first { $0.provider == .whisper }
        }
    }

    private final class HeadlessPanel: RecorderUIManager {
        init(engine: VoiceInkEngine) {
            super.init()
            configure(engine: engine, recorder: engine.recorder)
            engine.recorderUIManager = self
        }

        override func showRecorderPanel() {}
        override func hideRecorderPanel() {}
        var timeouts = 0
        var recoverableTimeout = false
        override func reportInputTimeout(recoverable: Bool) {
            timeouts += 1
            recoverableTimeout = recoverable
        }
    }

    private final class SlowCleanup: WhisperModelManager {
        var duringCleanup: (() async -> Void)?

        override func cleanupResources() async {
            let callback = duringCleanup
            duringCleanup = nil
            await callback?()
        }
    }

    private final class Take: TranscriptionSession {
        var files: [URL] = []
        var cancelled = false
        var text = "Second recording"
        var fails = false
        var duringRecognition: (() async -> Void)?
        func prepare(model: any TranscriptionModel) async throws -> ((Data) -> Void)? { nil }
        func transcribe(audioURL: URL) async throws -> TranscriptionResult {
            files.append(audioURL)
            await duringRecognition?()
            if fails { throw CocoaError(.fileReadUnknown) }
            return TranscriptionResult(text: text, languageCode: "en")
        }
        func cancel() { cancelled = true }
    }

    @Test(arguments: [0, 60], [true, false])
    func cancelKeepsEachRecordingWithItsOwner(minutes: Int, duringStop: Bool) async throws {
        let f = try Fixture()
        defer { f.close() }
        let policy = DevRetentionPolicy.history(minutes: minutes)
        policy.save(to: f.defaults)
        f.cleanup.startMonitoring(modelContext: f.context)
        let recorder = SlowRecorder()
        let whisper = WhisperModelManager(modelsDirectory: f.folder)
        let fluid = FluidAudioModelManager(defaults: f.defaults, modelsExist: { _ in false })
        let models = Models(whisperModelManager: whisper, fluidAudioModelManager: fluid)
        let engine = VoiceInkEngine(modelContext: f.context, whisperModelManager: whisper,
                                    transcriptionModelManager: models, recorder: recorder, recordingCleanup: f.cleanup)
        var deliveries = 0
        engine.pipeline.deliver = { _, _ in deliveries += 1; return .commandPosted }

        let panel = HeadlessPanel(engine: engine)

        let first = Take()
        let original = try await begin(first, on: engine, panel: panel)
        // #109. Re-enter the engine while the device still owns the file.
        recorder.duringStop = {
            await panel.cancelRecording(.cancelShortcut)
            #expect(engine.recordingState == .busy)
            await engine.toggleRecord()
            #expect(engine.recordingState == .busy)
            #expect(engine.recordedFile == original)
            #expect(FileManager.default.fileExists(atPath: original.path))
        }
        if duringStop { await engine.toggleRecord() }
        else { await panel.cancelRecording(.cancelShortcut) }
        #expect(recorder.finishes == [.noWords])
        #expect(recorder.stops == 1)
        #expect(recorder.started == [original])
        #expect(first.cancelled && first.files.isEmpty)
        #expect(deliveries == 0)
        #expect(engine.recordedFile == nil)
        #expect(!panel.isMiniRecorderVisible)
        #expect(engine.recordingState == .idle)
        #expect(!FileManager.default.fileExists(atPath: original.path))

        let second = Take()
        let next = try await begin(second, on: engine, panel: panel)
        await engine.toggleRecord()
        #expect(recorder.started == [original, next])
        #expect(second.files == [next])
        #expect(!second.cancelled)
        #expect(deliveries == 1)
        #expect(recorder.finishes == [.noWords, .wordsReady])
        #expect(engine.recordingState == .idle)
        let entries = try f.context.fetch(FetchDescriptor<Transcription>())
        if minutes == 0 {
            #expect(entries.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: next.path))
        } else {
            #expect(entries.count == 1)
            #expect(entries.first { $0.audioFileURL == next.absoluteString }?.historyStatus == .completed)
            f.cleanup.applyPolicy(now: Date().addingTimeInterval(7200))
            #expect(!FileManager.default.fileExists(atPath: original.path))
            #expect(!FileManager.default.fileExists(atPath: next.path))
        }
    }

    private func begin(_ take: Take, on engine: VoiceInkEngine, panel: RecorderUIManager) async throws -> URL {
        panel.isMiniRecorderVisible = true
        await engine.toggleRecord()
        for _ in 0..<100 where engine.recordingState == .starting {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(engine.recordingState == .recording)
        engine.currentSession = take
        return try #require(engine.recordedFile)
    }

    private func makeRecorder(in f: Fixture) -> (VoiceInkEngine, HeadlessPanel, SlowRecorder) {
        let recorder = SlowRecorder()
        let whisper = WhisperModelManager(modelsDirectory: f.folder)
        let fluid = FluidAudioModelManager(defaults: f.defaults, modelsExist: { _ in false })
        let models = Models(whisperModelManager: whisper, fluidAudioModelManager: fluid)
        let engine = VoiceInkEngine(modelContext: f.context, whisperModelManager: whisper,
                                    transcriptionModelManager: models, recorder: recorder, recordingCleanup: f.cleanup)
        return (engine, HeadlessPanel(engine: engine), recorder)
    }

    @Test func cancelledAndSilentTakesKeepThreeRecentDictationsButBlockPasteLast() async throws {
        let f = try Fixture()
        defer { f.close() }
        DevRetentionPolicy.keep.save(to: f.defaults)
        f.cleanup.startMonitoring(modelContext: f.context)
        let (engine, panel, recorder) = makeRecorder(in: f)
        var deliveries = 0
        var silences = 0
        engine.pipeline.deliver = { _, _ in deliveries += 1; return .commandPosted }
        engine.pipeline.reportSilence = { silences += 1 }
        func record(_ words: String) async throws -> URL {
            let take = Take()
            take.text = words
            let url = try await begin(take, on: engine, panel: panel)
            await engine.toggleRecord()
            return url
        }
        let first = try await record("First")
        _ = try await record("Second")
        _ = try await record("Third")
        let recent = try DevRecentHistory.recentDictations(in: f.context)
        #expect(recent.compactMap(\.historyText) == ["Third", "Second", "First"])
        let latest = try #require(recent.first)
        #expect(f.cleanup.allowsLast(latest, in: f.context))
        for attempt in 1...3 {
            let file: URL
            if attempt == 3 {
                file = try await record(" \n ")
            } else {
                file = try await begin(Take(), on: engine, panel: panel)
                await panel.cancelRecording(.cancelShortcut)
            }
            #expect(!FileManager.default.fileExists(atPath: file.path))
            let marker = f.recordings.appendingPathComponent(".pending/" + file.lastPathComponent + ".pending")
            #expect(!FileManager.default.fileExists(atPath: marker.path))
            #expect(try DevRecentHistory.recentDictations(in: f.context).map(\.id) == recent.map(\.id))
            #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 3)
            #expect(try f.context.fetchCount(FetchDescriptor<SessionMetric>()) == 3)
            #expect(!f.cleanup.allowsLast(latest, in: f.context))
            f.cleanup.startMonitoring(modelContext: f.context)
            #expect(!f.cleanup.allowsLast(latest, in: f.context))
        }
        #expect(deliveries == 3 && silences == 1)
        #expect(recorder.finishes == [.wordsReady, .wordsReady, .wordsReady, .noWords, .noWords, .noWords])
        _ = try await record("Fourth")
        let next = try DevRecentHistory.recentDictations(in: f.context)
        #expect(next.compactMap(\.historyText) == ["Fourth", "Third", "Second"])
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 4)
        #expect(FileManager.default.fileExists(atPath: first.path))
        let fourth = try #require(next.first)
        #expect(f.cleanup.allowsLast(fourth, in: f.context))
    }

    @Test(arguments: [true, false])
    func cancellationDuringRecognitionLeavesANewerSuccessAlone(keep: Bool) async throws {
        let f = try Fixture()
        defer { f.close() }
        let policy: DevRetentionPolicy = keep ? .keep : .history(minutes: 0)
        policy.save(to: f.defaults)
        f.cleanup.startMonitoring(modelContext: f.context)
        let (engine, panel, _) = makeRecorder(in: f)
        var deliveries = 0
        engine.pipeline.deliver = { _, _ in deliveries += 1; return .commandPosted }
        let take = Take()
        let file = try await begin(take, on: engine, panel: panel)
        take.duringRecognition = {
            await panel.cancelRecording(.cancelShortcut)
            do {
                _ = try await self.begin(Take(), on: engine, panel: panel)
                await engine.toggleRecord()
            } catch { Issue.record(error) }
        }
        await engine.toggleRecord()
        #expect(deliveries == 1)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let entries = try f.context.fetch(FetchDescriptor<Transcription>())
        #expect(entries.count == (keep ? 1 : 0))
        if keep {
            let saved = try #require(entries.first)
            #expect(f.cleanup.allowsLast(saved, in: f.context))
            #expect(saved.historyText == "Second recording")
            #expect(saved.audioFileURL.flatMap(f.cleanup.playableRecording) != nil)
        }
        engine.pipeline.reportSilence = {}
        let silent = Take()
        silent.text = ""
        let emptyFile = try await begin(silent, on: engine, panel: panel)
        await engine.toggleRecord()
        #expect(!FileManager.default.fileExists(atPath: emptyFile.path))
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == entries.count)
        #expect(try f.context.fetchCount(FetchDescriptor<SessionMetric>()) == 1)
        if let saved = entries.first {
            #expect(!f.cleanup.allowsLast(saved, in: f.context))
        }
    }

    @Test func cancellingDuringDeliveryDiscardsOnlyTheUnpastedTake() async throws {
        let f = try Fixture()
        defer { f.close() }
        DevRetentionPolicy.keep.save(to: f.defaults)
        f.cleanup.startMonitoring(modelContext: f.context)
        let (engine, panel, recorder) = makeRecorder(in: f)
        engine.pipeline.reportDelivery = { _ in Issue.record("Offered to copy a cancelled take") }
        engine.pipeline.deliver = { _, shouldCancel in
            await panel.cancelRecording(.cancelShortcut)
            #expect(shouldCancel())
            return .commandNotPosted
        }
        let file = try await begin(Take(), on: engine, panel: panel)
        await engine.toggleRecord()
        #expect(recorder.finishes == [.noWords])
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 0)
        #expect(try f.context.fetchCount(FetchDescriptor<SessionMetric>()) == 0)
    }

    @Test(arguments: [true, false], [true, false])
    func failedRecordingsRespectRetentionAndSurviveCancelledRetry(keep: Bool, inputFailure: Bool) async throws {
        let f = try Fixture()
        defer { f.close() }
        let policy: DevRetentionPolicy = keep ? .keep : .history(minutes: 0)
        policy.save(to: f.defaults)
        f.cleanup.startMonitoring(modelContext: f.context)
        let (engine, panel, _) = makeRecorder(in: f)
        engine.pipeline.reportRecognitionFailure = { _, _ in }
        engine.pipeline.reportSilence = { Issue.record("A failure was reported as silence") }
        let take = Take()
        take.fails = true
        let file = try await begin(take, on: engine, panel: panel)
        if inputFailure { await panel.cancelRecording(.inputFailure) }
        else { await engine.toggleRecord() }
        #expect(try DevRecentHistory.recentDictations(in: f.context).isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path) == keep)
        let entries = try f.context.fetch(FetchDescriptor<Transcription>())
        #expect(entries.count == (keep ? 1 : 0))
        guard keep else { return }
        let saved = try #require(entries.first)
        #expect(saved.historyStatus == .failed)
        #expect(f.cleanup.canSelect(saved))
        let request = AudioTranscriptionService.RetryRequest(original: saved, current: .english, choices: [], fallback: nil)
        let retry = Transcription(text: "Attempt", duration: 1)
        let accepted = try await request.applyOutput(to: retry, text: retry.text, languageCode: "en",
                                                     choice: .cancel, using: nil, onFailure: { _ in .cancel })
        #expect(!accepted)
        // Even a late discard request cannot delete a completed History job.
        f.cleanup.discardAttempt(saved, id: saved.id, at: file)
        #expect(try f.context.fetch(FetchDescriptor<Transcription>()).map(\.id) == [saved.id])
        #expect(saved.audioFileURL == file.absoluteString)
        #expect(saved.audioFileURL.flatMap(f.cleanup.playableRecording) != nil)
    }

    @Test(arguments: [true, false], [true, false])
    func interruptedShortcutDiscardsOnlyTheSpeculativeTake(keep: Bool, duringStart: Bool) async throws {
        let f = try Fixture()
        defer { f.close() }
        let policy: DevRetentionPolicy = keep ? .keep : .history(minutes: 0)
        policy.save(to: f.defaults)
        let previous = keep ? try f.insert(.completed, audio: f.audio("previous.wav"), age: 30) : nil
        f.cleanup.startMonitoring(modelContext: f.context)
        let recorder = SlowRecorder()
        let whisper = WhisperModelManager(modelsDirectory: f.folder)
        let fluid = FluidAudioModelManager(defaults: f.defaults, modelsExist: { _ in false })
        let models = Models(whisperModelManager: whisper, fluidAudioModelManager: fluid)
        let engine = VoiceInkEngine(modelContext: f.context, whisperModelManager: whisper,
                                    transcriptionModelManager: models, recorder: recorder, recordingCleanup: f.cleanup)
        let panel = HeadlessPanel(engine: engine)
        engine.pipeline.deliver = { _, _ in
            Issue.record("An interrupted shortcut attempted to paste")
            return .commandNotPosted
        }
        let handler = RecordingShortcutModeHandler(
            logger: Logger(), canHandleShortcutAction: { true },
            isRecorderVisible: { panel.isMiniRecorderVisible }, recordingState: { engine.recordingState },
            toggleMiniRecorder: {
                panel.isMiniRecorderVisible = true
                await engine.toggleRecord()
            },
            cancelRecording: { reason in
                #expect(reason == .interruptedShortcut)
                await panel.cancelRecording(reason)
            }
        )
        if duringStart {
            recorder.duringStart = { await handler.handleInterruption(action: .primaryRecording) }
        }
        await handler.handleKeyDown(action: .primaryRecording, eventTime: 1, mode: .hybrid)
        for _ in 0..<100 where engine.recordingState == .starting || engine.recordingState == .busy {
            try await Task.sleep(for: .milliseconds(5))
        }
        let file = try #require(recorder.started.first)
        if !duringStart {
            try #require(engine.recordingState == .recording)
            await handler.handleInterruption(action: .primaryRecording)
        }
        await handler.handleKeyUp(action: .primaryRecording, eventTime: 2.4, mode: .hybrid)
        #expect(recorder.finishes.isEmpty)
        #expect(recorder.stops == 1)
        #expect(engine.recordingState == .idle)
        #expect(!panel.isMiniRecorderVisible)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let marker = f.recordings.appendingPathComponent(".pending/" + file.lastPathComponent + ".pending")
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        let entries = try f.context.fetch(FetchDescriptor<Transcription>())
        #expect(entries.count == (keep ? 1 : 0))
        #expect(f.defaults.string(forKey: "LatestHistoryEntryID") == previous?.id.uuidString)
        if let previous {
            #expect(f.cleanup.allowsLast(previous, in: f.context))
            #expect(entries.first?.historyText == "synthetic")
            #expect(FileManager.default.fileExists(atPath: f.recordings.appendingPathComponent("previous.wav").path))
        }
    }

    @Test(arguments: [false, true])
    func bluetoothStartupWaitsForAudioAndNeverSignalsACancelledTake(cancel: Bool) async throws {
        let f = try Fixture()
        defer { f.close() }
        DevRetentionPolicy.history(minutes: 0).save(to: f.defaults)
        let recorder = SlowRecorder()
        recorder.sendFirstBuffer = false
        let whisper = WhisperModelManager(modelsDirectory: f.folder)
        let fluid = FluidAudioModelManager(defaults: f.defaults, modelsExist: { _ in false })
        let models = Models(whisperModelManager: whisper, fluidAudioModelManager: fluid)
        let engine = VoiceInkEngine(modelContext: f.context, whisperModelManager: whisper,
                                    transcriptionModelManager: models, recorder: recorder, recordingCleanup: f.cleanup)
        let panel = HeadlessPanel(engine: engine)
        engine.pipeline.deliver = { _, _ in
            Issue.record("A cancelled startup tried to paste")
            return .commandNotPosted
        }
        panel.isMiniRecorderVisible = true
        await engine.toggleRecord()
        for _ in 0..<100 where recorder.input == nil { try await Task.sleep(for: .milliseconds(5)) }
        let input = try #require(recorder.input)
        input.select(transport: kAudioDeviceTransportTypeBluetooth)
        // A cold start may send a brief signal, then a full second of
        // zeros. Neither the timer nor the sound may fire during this gap.
        [Int16](repeating: 2, count: 1280).withUnsafeBufferPointer(input.receive)
        [Int16](repeating: 0, count: 16000).withUnsafeBufferPointer(input.receive)
        [Int16](repeating: 1, count: 1919).withUnsafeBufferPointer(input.receive)
        for _ in 0..<100 where !engine.recorderReadout.waitingForMic {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(engine.recorderReadout.waitingForMic)
        #expect(engine.recordingState == .starting)
        #expect(engine.recorderReadout.startedAt == nil)
        #expect(engine.currentSession == nil)
        #expect(recorder.readyCues == 0)
        if cancel {
            await panel.cancelRecording()
            #expect(engine.recordingState == .idle)
            #expect(!engine.recorderReadout.waitingForMic)
            #expect(recorder.stops == 1)
            recorder.sendFirstBuffer = true
            _ = try await begin(Take(), on: engine, panel: panel)
        }
        [Int16(1)].withUnsafeBufferPointer(input.receive)
        #expect(input.isReady)
        if cancel {
            // A late route callback from the cancelled take must not put
            // the next recording back into its waiting state.
            input.select(transport: kAudioDeviceTransportTypeBluetoothLE)
            await Task.yield()
        }
        for _ in 0..<100 where engine.recordingState == .starting { try await Task.sleep(for: .milliseconds(5)) }
        #expect(engine.recordingState == .recording)
        #expect(engine.recorderReadout.startedAt != nil)
        #expect(!engine.recorderReadout.waitingForMic)
        #expect(recorder.readyCues == 1)
        #expect(panel.timeouts == 0)
        await panel.cancelRecording()
        #expect(engine.recordingState == .idle)
        #expect(try f.context.fetch(FetchDescriptor<Transcription>()).isEmpty)
    }

    @Test(arguments: [true, false])
    func firstAirPodsStartRetriesInsideTheSameTake(cancelDuringRetry: Bool) async throws {
        let f = try Fixture()
        defer { f.close() }
        DevRetentionPolicy.keep.save(to: f.defaults)
        let (engine, panel, recorder) = makeRecorder(in: f)
        recorder.sendFirstBuffer = false
        recorder.startupAudio = [Int16](repeating: 0, count: 32000)
        recorder.duringRetry = { [weak recorder, weak panel, weak engine] in
            guard let recorder, let engine, let panel, let input = recorder.input else { return }
            #expect(engine.recordingState == .starting)
            #expect(engine.recorderReadout.waitingForMic)
            #expect(engine.recorderReadout.startedAt == nil)
            #expect(recorder.readyCues == 0)
            if cancelDuringRetry { await panel.cancelRecording() }
            [Int16](repeating: 1, count: 1920).withUnsafeBufferPointer(input.receive)
        }
        panel.isMiniRecorderVisible = true
        await engine.toggleRecord()
        for _ in 0..<500 where recorder.retries == 0 || engine.recordingState == .starting || engine.recordingState == .busy {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(recorder.retries == 1)
        #expect(recorder.started.count == 1)
        #expect(panel.timeouts == 0)
        #expect(engine.recordingState == (cancelDuringRetry ? .idle : .recording))
        #expect(recorder.readyCues == (cancelDuringRetry ? 0 : 1))
        #expect(!engine.recorderReadout.waitingForMic)
        if !cancelDuringRetry { await panel.cancelRecording() }
        #expect(recorder.stops == 1)
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 0)
    }

    @Test(arguments: [true, false])
    func silentStartupTimeoutClosesMicAndDiscardsOnlyTheEmptyTake(sendsZeros: Bool) async throws {
        let f = try Fixture()
        defer { f.close() }
        DevRetentionPolicy.keep.save(to: f.defaults)
        let previous = try f.insert(.completed, audio: f.audio("previous.wav"))
        f.cleanup.startMonitoring(modelContext: f.context)
        #expect(f.cleanup.allowsLast(previous, in: f.context))
        let (engine, panel, recorder) = makeRecorder(in: f)
        recorder.sendFirstBuffer = false
        if sendsZeros { recorder.startupAudio = [Int16](repeating: 0, count: 48000) }
        panel.isMiniRecorderVisible = true
        await engine.toggleRecord()
        for _ in 0..<500 where panel.timeouts == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(panel.timeouts == 1)
        #expect(!panel.recoverableTimeout)
        #expect(recorder.retries == (sendsZeros ? 1 : 0))
        #expect(recorder.stops == 1)
        #expect(recorder.readyCues == 0)
        #expect(recorder.finishes.isEmpty)
        #expect(engine.recordingState == .idle)
        #expect(!panel.isMiniRecorderVisible)
        let file = try #require(recorder.started.first)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let marker = f.recordings.appendingPathComponent(".pending/" + file.lastPathComponent + ".pending")
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(try f.context.fetch(FetchDescriptor<Transcription>()).map(\.id) == [previous.id])
        #expect(!f.cleanup.allowsLast(previous, in: f.context))
        f.cleanup.startMonitoring(modelContext: f.context)
        #expect(!f.cleanup.allowsLast(previous, in: f.context))
        engine.pipeline.deliver = { _, _ in .commandPosted }
        recorder.startupAudio = nil
        recorder.sendFirstBuffer = true
        _ = try await begin(Take(), on: engine, panel: panel)
        await engine.toggleRecord()
        let latest = try #require(DevRecentHistory.recentDictations(in: f.context).first)
        #expect(latest.id != previous.id)
        #expect(f.cleanup.allowsLast(latest, in: f.context))
    }

    enum StartupEnd: CaseIterable { case timeout, toggle, release, cancel, escape, chord }

    @Test(arguments: StartupEnd.allCases, [true, false])
    func interruptedBluetoothStartup(end: StartupEnd, keep: Bool) async throws {
        let f = try Fixture()
        defer { f.close() }
        let policy: DevRetentionPolicy = keep ? .keep : .history(minutes: 0)
        policy.save(to: f.defaults)
        let previous = keep ? try f.insert(.completed, audio: f.audio("previous.wav"), age: 60) : nil
        f.cleanup.startMonitoring(modelContext: f.context)
        let (engine, panel, recorder) = makeRecorder(in: f)
        engine.pipeline.deliver = { _, _ in Issue.record("Delivered a partial take"); return .commandPosted }
        recorder.sendFirstBuffer = false
        // Three seconds of signal with a 10 ms gap every 100 ms.
        let cycle = [Int16](repeating: 1250, count: 1440) + [Int16](repeating: 0, count: 160)
        recorder.startupAudio = Array(repeating: cycle, count: 30).flatMap { $0 }
        panel.isMiniRecorderVisible = true
        await engine.toggleRecord()
        for _ in 0..<100 where recorder.started.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try #require(engine.recordingState == .starting)
        let input = try #require(recorder.input)
        #expect(!input.isReady)
        #expect(input.hasBufferedSignal)
        switch end {
        case .timeout: break
        case .toggle: await panel.toggleMiniRecorder()
        case .release: await panel.cancelRecording(.stopDuringStartup)
        case .cancel: await panel.cancelRecording()
        case .escape: await panel.cancelRecording(.cancelShortcut)
        case .chord: await panel.cancelRecording(.interruptedShortcut)
        }
        for _ in 0..<500 where engine.recordingState != .idle { try await Task.sleep(for: .milliseconds(10)) }
        let stopped = end == .timeout || end == .toggle || end == .release
        let recover = stopped && keep
        #expect(engine.recordingState == .idle)
        #expect(!panel.isMiniRecorderVisible)
        #expect(recorder.stops == 1 && recorder.readyCues == 0)
        #expect(panel.timeouts == (stopped ? 1 : 0))
        #expect(panel.recoverableTimeout == recover)
        let file = try #require(recorder.started.first)
        #expect(FileManager.default.fileExists(atPath: file.path) == recover)
        #expect(try f.context.fetchCount(FetchDescriptor<SessionMetric>()) == 0)
        f.cleanup.startMonitoring(modelContext: f.context)
        let entries = try f.context.fetch(FetchDescriptor<Transcription>())
        #expect(entries.count == (recover ? 2 : keep ? 1 : 0))
        if let previous {
            #expect(f.cleanup.allowsLast(previous, in: f.context) == (end == .chord))
            #expect(try DevRecentHistory.recentDictations(in: f.context).map(\.id) == [previous.id])
        }
        if recover {
            let saved = try #require(entries.first { $0.audioFileURL == file.absoluteString })
            #expect(saved.historyStatus == .failed)
            #expect(saved.duration == 3)
            let audio = try AVAudioFile(forReading: file, commonFormat: .pcmFormatInt16, interleaved: false)
            let samples = try #require(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 4096))
            let expected = try #require(recorder.startupAudio)
            try #require(audio.length == expected.count)
            // A read may return fewer samples than requested. Check every frame,
            // including the partial final buffer, without logging the samples.
            var offset = 0
            while offset < expected.count {
                try audio.read(into: samples)
                let count = Int(samples.frameLength)
                try #require(count > 0 && offset + count <= expected.count)
                let data = try #require(samples.int16ChannelData)
                let chunk = UnsafeBufferPointer(start: data[0], count: count)
                let matches = chunk.elementsEqual(expected[offset..<(offset + count)])
                #expect(matches)
                offset += count
            }
            #expect(f.cleanup.canSelect(saved))
            #expect(saved.audioFileURL.flatMap(f.cleanup.playableRecording) == file)
        }
    }

    @Test(arguments: [true, false])
    func filteredWordsAreRecoverableOnlyWhenHistoryIsEnabled(keep: Bool) async throws {
        let f = try Fixture()
        defer { f.close() }
        let policy: DevRetentionPolicy = keep ? .keep : .history(minutes: 0)
        policy.save(to: f.defaults)
        f.cleanup.startMonitoring(modelContext: f.context)
        let (engine, panel, _) = makeRecorder(in: f)
        engine.pipeline.deliver = { _, _ in Issue.record("Pasted unfiltered output"); return .commandPosted }
        engine.pipeline.reportSilence = { Issue.record("Discarded words as silence") }
        var reports: [UUID?] = []
        engine.pipeline.reportFilteredSpeech = { reports.append($0?.id) }
        let take = Take()
        take.text = "(Can we move the meeting?)"
        let file = try await begin(take, on: engine, panel: panel)
        await engine.toggleRecord()
        let entries = try f.context.fetch(FetchDescriptor<Transcription>())
        #expect(reports == [entries.first?.id])
        #expect(FileManager.default.fileExists(atPath: file.path) == keep)
        #expect(entries.count == (keep ? 1 : 0))
        #expect(try f.context.fetchCount(FetchDescriptor<SessionMetric>()) == 0)
        #expect(try DevRecentHistory.recentDictations(in: f.context).isEmpty)
        if keep {
            let saved = try #require(entries.first)
            #expect(saved.historyStatus == .failed)
            #expect(saved.audioFileURL.flatMap(f.cleanup.playableRecording) == file)
            #expect(f.cleanup.canSelect(saved))
        }
    }

    @Test func recogniserAnnotationsRemainDistinctFromWrappedSpeech() {
        for marker in ["", "\n", "[BLANK_AUDIO]", "(music) [no speech]", "[Noise] …", "{silence}", "[applause]"] {
            #expect(!TranscriptionOutputFilter.hasPotentialSpeech(marker))
        }
        for words in ["(I agree)", "[noise] [Bom dia]", "（こんにちは）", "(1)", "music"] {
            #expect(TranscriptionOutputFilter.hasPotentialSpeech(words))
        }
    }

    @Test func annotationsAloneLeaveNoRecordingOrRetry() async throws {
        let f = try Fixture()
        defer { f.close() }
        DevRetentionPolicy.keep.save(to: f.defaults)
        f.cleanup.startMonitoring(modelContext: f.context)
        let (engine, panel, _) = makeRecorder(in: f)
        var silences = 0
        engine.pipeline.reportSilence = { silences += 1 }
        engine.pipeline.deliver = { _, _ in Issue.record("Pasted an annotation"); return .commandPosted }
        engine.pipeline.reportFilteredSpeech = { _ in Issue.record("Offered an empty take") }
        let take = Take()
        take.text = "[BLANK_AUDIO] (music)"
        let file = try await begin(take, on: engine, panel: panel)
        await engine.toggleRecord()
        #expect(silences == 1)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 0)
    }

    @Test(arguments: ["$1", #"$0\folder"#, "Total $15"])
    func dictionaryReplacementsAreLiteral(replacement: String) throws {
        let f = try Fixture()
        defer { f.close() }
        #expect(DictionaryService.addWordReplacement(original: "invoice", replacement: replacement,
                                                     existing: [], context: f.context) == nil)
        #expect(WordReplacementService.shared.applyReplacements(to: "invoice", using: f.context) == replacement)
    }

    @Test func earlyOutputToggleIsScopedToOneSuccessfulStart() async throws {
        final class Languages: PromptLanguages {
            let current = DictationLanguage.english
            var enabled: [DictationLanguage] { DictationLanguage.available }
        }
        let f = try Fixture()
        defer { f.close() }
        DevRetentionPolicy.history(minutes: 0).save(to: f.defaults)
        let recorder = SlowRecorder()
        let whisper = WhisperModelManager(modelsDirectory: f.folder)
        let fluid = FluidAudioModelManager(defaults: f.defaults, modelsExist: { _ in false })
        let models = Models(whisperModelManager: whisper, fluidAudioModelManager: fluid)
        let ai = AIService(defaults: f.defaults, modelDirectory: f.folder, automaticallyInitialize: false)
        let output = AIEnhancementService(aiService: ai, modelContext: f.context, defaults: f.defaults,
                                          languages: Languages())
        let engine = VoiceInkEngine(modelContext: f.context, whisperModelManager: whisper,
                                    transcriptionModelManager: models, enhancementService: output,
                                    recorder: recorder, recordingCleanup: f.cleanup)
        let panel = HeadlessPanel(engine: engine)
        let aborted = engine.beginLocaleCheck()
        engine.toggleRecordingOutput(for: aborted)
        engine.endLocaleCheck(aborted)
        recorder.duringStart = {
            guard let id = engine.activeRecordingStartID else { Issue.record("No active take"); return }
            engine.toggleRecordingOutput(for: id)
            #expect(!output.isEnhancementEnabled)
            await panel.cancelRecording(.interruptedShortcut)
        }
        panel.isMiniRecorderVisible = true
        await engine.toggleRecord()
        for _ in 0..<100 where engine.recordingState != .idle {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!output.isEnhancementEnabled)
        _ = try await begin(Take(), on: engine, panel: panel)
        engine.toggleRecordingOutput(for: aborted)
        #expect(!output.isEnhancementEnabled)
        await panel.cancelRecording()
        recorder.duringStart = {
            guard let id = engine.activeRecordingStartID else { Issue.record("No active take"); return }
            engine.toggleRecordingOutput(for: id)
            #expect(!output.isEnhancementEnabled)
        }
        _ = try await begin(Take(), on: engine, panel: panel)
        #expect(output.isEnhancementEnabled)
        #expect(!output.startsEnhanced)
        await panel.cancelRecording()
        _ = try await begin(Take(), on: engine, panel: panel)
        #expect(!output.isEnhancementEnabled)
        await panel.cancelRecording()

        let translation = CustomPrompt.translation(to: try #require(DictationLanguage.named("pt-PT")))
        output.selectOutput(translation, for: .idle)
        recorder.duringStart = {
            guard let id = engine.activeRecordingStartID else { Issue.record("No active take"); return }
            engine.toggleRecordingOutput(for: id)
            engine.toggleRecordingOutput(for: id)
            #expect(output.output(for: .starting) == translation)
        }
        _ = try await begin(Take(), on: engine, panel: panel)
        #expect(output.output(for: .recording)?.id == PredefinedPrompts.defaultPromptId)
        #expect(output.output(for: .idle) == translation)
        await panel.cancelRecording()
        _ = try await begin(Take(), on: engine, panel: panel)
        #expect(output.output(for: .recording) == translation)
        let id = try #require(engine.activeRecordingStartID)
        engine.toggleRecordingOutput(for: id)
        #expect(output.output(for: .recording) == nil)
        engine.toggleRecordingOutput(for: id)
        #expect(output.output(for: .recording)?.id == PredefinedPrompts.defaultPromptId)
        await panel.cancelRecording()
    }

    @Test func latePipelineCleanupCannotClearTheNextTake() async throws {
        let f = try Fixture()
        defer { f.close() }
        DevRetentionPolicy.history(minutes: 0).save(to: f.defaults)
        let recorder = SlowRecorder()
        let whisper = SlowCleanup(modelsDirectory: f.folder)
        let fluid = FluidAudioModelManager(defaults: f.defaults, modelsExist: { _ in false })
        let models = Models(whisperModelManager: whisper, fluidAudioModelManager: fluid)
        let engine = VoiceInkEngine(modelContext: f.context, whisperModelManager: whisper,
                                    transcriptionModelManager: models, recorder: recorder, recordingCleanup: f.cleanup)
        let panel = HeadlessPanel(engine: engine)
        engine.pipeline.deliver = { _, _ in .commandPosted }
        let original = try await begin(Take(), on: engine, panel: panel)
        let next = Take()
        whisper.duringCleanup = {
            #expect(!panel.isMiniRecorderVisible)
            await panel.cancelRecording()
            #expect(engine.recordingState == .idle)
            do { _ = try await self.begin(next, on: engine, panel: panel) }
            catch { Issue.record(error) }
        }
        await engine.toggleRecord()
        #expect(!FileManager.default.fileExists(atPath: original.path))
        #expect(engine.recordingState == .recording)
        #expect(engine.currentSession === next)
        let file = try #require(engine.recordedFile)
        #expect(file != original)
        #expect(panel.isMiniRecorderVisible)
        await engine.toggleRecord()
        #expect(next.files == [file])
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func cancelledRestartCannotClaimThePreviousPipelinesFile() async throws {
        let f = try Fixture()
        defer { f.close() }
        DevRetentionPolicy.keep.save(to: f.defaults)
        f.cleanup.startMonitoring(modelContext: f.context)
        let recorder = SlowRecorder()
        let whisper = WhisperModelManager(modelsDirectory: f.folder)
        let fluid = FluidAudioModelManager(defaults: f.defaults, modelsExist: { _ in false })
        let models = Models(whisperModelManager: whisper, fluidAudioModelManager: fluid)
        let engine = VoiceInkEngine(modelContext: f.context, whisperModelManager: whisper,
                                    transcriptionModelManager: models, recorder: recorder, recordingCleanup: f.cleanup)
        let panel = HeadlessPanel(engine: engine)
        engine.pipeline.deliver = { _, _ in
            Issue.record("A cancelled take attempted to paste")
            return .commandNotPosted
        }
        let first = Take()
        let file = try await begin(first, on: engine, panel: panel)
        first.duringRecognition = {
            await panel.cancelRecording(.cancelShortcut)
            #expect(recorder.finishes == [.noWords])
            #expect(engine.recordedFile == nil)
            #expect(engine.recordingState == .idle)
            #expect(FileManager.default.fileExists(atPath: file.path))
            panel.isMiniRecorderVisible = true
            await engine.toggleRecord()
            #expect(engine.recordingState == .starting)
            await panel.cancelRecording()
        }
        await engine.toggleRecord()
        #expect(engine.recordingState == .idle)
        #expect(recorder.started == [file])
        #expect(recorder.finishes == [.noWords])
        let entries = try f.context.fetch(FetchDescriptor<Transcription>())
        #expect(entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func fallbackStoreCannotDeleteFilesOrCompleteMigration() throws {
        let f = try Fixture(memoryOnly: true)
        defer { f.close() }
        let audio = try f.audio("original.wav")
        let unlisted = try f.audio("other.wav")
        _ = try f.insert(.completed, audio: audio)
        DevRetentionPolicy.history(minutes: 0).save(to: f.defaults)
        #expect(!f.context.container.hasPersistentStores)
        #expect(SessionMetricMigrationService.shared.runIfNeeded(modelContainer: f.context.container) == nil)
        f.cleanup.startMonitoring(modelContext: f.context)
        f.cleanup.applyPolicy()
        #expect(FileManager.default.fileExists(atPath: audio.path))
        #expect(FileManager.default.fileExists(atPath: unlisted.path))
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 1)
    }

    @Test func immediateDeletionSweepsExistingAndAllTerminalStatesWithoutTouchingUnlistedFiles() throws {
        let f = try Fixture()
        defer { f.close() }
        let unlisted = try f.audio("unlisted.wav")
        let oldAudio = try f.audio("old.wav")
        let old = try f.insert(.completed, audio: oldAudio, age: 60)
        f.cleanup.startMonitoring(modelContext: f.context)
        #expect(f.cleanup.allowsLast(old, in: f.context))
        let futureAudio = try f.audio("future.wav")
        _ = try f.insert(.completed, audio: futureAudio, age: -3_600)
        DevRetentionPolicy.history(minutes: 0).save(to: f.defaults)
        #expect(!f.cleanup.allowsLast(old, in: f.context))
        f.cleanup.applyPolicy()
        #expect(!FileManager.default.fileExists(atPath: oldAudio.path))
        #expect(!FileManager.default.fileExists(atPath: futureAudio.path))
        for status in [TranscriptionStatus.canceled, .failed, .completed] {
            let audio = try f.audio(status.rawValue + ".wav")
            let row = try f.insert(.pending, audio: audio)
            NotificationCenter.default.post(name: .transcriptionCreated, object: row)
            f.cleanup.applyPolicy()
            #expect(FileManager.default.fileExists(atPath: audio.path))
            row.transcriptionStatus = status.rawValue
            try f.context.save()
            NotificationCenter.default.post(name: .transcriptionCompleted, object: row)
            #expect(!FileManager.default.fileExists(atPath: audio.path))
        }
        let cancelledAudio = try f.audio("cancelled.wav")
        let cancelled = try f.insert(.canceled, audio: cancelledAudio)
        NotificationCenter.default.post(name: .transcriptionCreated, object: cancelled)
        #expect(!FileManager.default.fileExists(atPath: cancelledAudio.path))
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 0)
        #expect(FileManager.default.fileExists(atPath: unlisted.path))
    }

    @Test func deletingNewestEntryNeverEnablesPasteOfAnOlderEntryEvenAfterRestart() throws {
        let f = try Fixture()
        defer { f.close() }
        let older = try f.insert(.completed, audio: f.audio("older.wav"), age: 10)
        f.cleanup.startMonitoring(modelContext: f.context)
        let newer = try f.insert(.completed, audio: f.audio("newer.wav"))
        NotificationCenter.default.post(name: .transcriptionCreated, object: newer)
        #expect(f.cleanup.allowsLast(newer, in: f.context))
        f.context.delete(newer)
        try f.context.save()
        #expect(!f.cleanup.allowsLast(older, in: f.context))
        f.cleanup.startMonitoring(modelContext: f.context)
        #expect(!f.cleanup.allowsLast(older, in: f.context))
    }

    @Test func audioOnlyKeepsTextAndTimedDeletionExpiresWhileIdle() async throws {
        let f = try Fixture()
        defer { f.close() }
        let audio = try f.audio("expired.wav")
        let older = try f.insert(.completed, audio: audio, age: 90_000)
        DevRetentionPolicy.audio(days: 1).save(to: f.defaults)
        f.cleanup.startMonitoring(modelContext: f.context)
        #expect(older.audioFileURL == nil)
        #expect(older.historyText == "synthetic")
        #expect(!FileManager.default.fileExists(atPath: audio.path))

        let next = try f.audio("upcoming.wav")
        _ = try f.insert(.completed, audio: next, age: 59.7)
        DevRetentionPolicy.history(minutes: 1).save(to: f.defaults)
        f.cleanup.applyPolicy()
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 1)
        for _ in 0..<40 where FileManager.default.fileExists(atPath: next.path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 0)
        #expect(!FileManager.default.fileExists(atPath: next.path))
    }

    @Test func detachedSessionRetainsOnlyMetricsAndRemovesItsOwnAudio() throws {
        let f = try Fixture()
        defer { f.close() }
        let audio = try f.audio("session.wav")
        let outside = f.folder.appendingPathComponent("external.wav")
        try Data([1]).write(to: outside)
        let transient = Transcription(text: "temporary", duration: 2, audioFileURL: audio.absoluteString,
                                      transcriptionStatus: .completed)
        try SessionMetricRecorder.recordRecorderSession(transcription: transient, model: nil, in: f.context)
        try f.context.save()
        f.cleanup.discardRecording(at: audio)
        f.cleanup.discardRecording(at: outside)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 0)
        #expect(try f.context.fetchCount(FetchDescriptor<SessionMetric>()) == 1)
    }

    @Test func interruptedPrivateJobsAreRemovedOnLaunchWithoutTouchingOtherFiles() throws {
        var warnings = [String]()
        let f = try Fixture(warn: { warnings.append($0) })
        defer { f.close() }
        f.cleanup.startMonitoring(modelContext: f.context)
        let voice = try f.cleanup.recordingURL(for: .history(minutes: 0))
        let imported = try f.cleanup.recordingURL(for: .history(minutes: 0), isImport: true)
        let regular = try f.cleanup.recordingURL(for: .keep, isImport: true)
        let unknown = voice.deletingLastPathComponent().appendingPathComponent("unlisted.wav")
        let old = try f.audio(UUID().uuidString + ".wav")
        #expect(f.cleanup.isTemporaryRecording(voice))
        #expect(f.cleanup.isTemporaryRecording(imported))
        #expect(!f.cleanup.isTemporaryRecording(regular))
        #expect(regular.lastPathComponent.hasPrefix("transcribed_"))
        for file in [voice, imported, regular, unknown] { try Data([1]).write(to: file) }
        // The user may change their preference before the next launch.
        DevRetentionPolicy.keep.save(to: f.defaults)
        f.cleanup.startMonitoring(modelContext: f.context)
        for file in [voice, imported] { #expect(!FileManager.default.fileExists(atPath: file.path)) }
        for file in [unknown, old, regular] { #expect(FileManager.default.fileExists(atPath: file.path)) }
        #expect(warnings.isEmpty)
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 0)
    }

    @Test func interruptedRecordingAndImportExpireOnlyAfterRestartAndDeadline() throws {
        let f = try Fixture()
        defer { f.close() }
        let rule = DevRetentionPolicy.history(minutes: 60)
        rule.save(to: f.defaults)
        f.cleanup.startMonitoring(modelContext: f.context)
        let voice = try f.cleanup.recordingURL(for: rule)
        let copied = try f.cleanup.recordingURL(for: rule, isImport: true)
        let legacy = try f.audio(UUID().uuidString + ".wav")
        for url in [voice, copied] { try Data([1]).write(to: url) }
        let later = Date().addingTimeInterval(7200)
        f.cleanup.applyPolicy(now: later)
        for url in [voice, copied] { #expect(FileManager.default.fileExists(atPath: url.path)) }

        // The first app never got to insert a row. A fresh instance must
        // discover both jobs even with no in-memory state left.
        f.cleanup.stopMonitoring()
        let relaunched = TranscriptionAutoCleanupService(defaults: f.defaults, recordingsDirectory: f.recordings)
        defer { relaunched.stopMonitoring() }
        relaunched.startMonitoring(modelContext: f.context)
        for url in [voice, copied] { #expect(FileManager.default.fileExists(atPath: url.path)) }
        relaunched.applyPolicy(now: later)
        for url in [voice, copied] { #expect(!FileManager.default.fileExists(atPath: url.path)) }
        #expect(FileManager.default.fileExists(atPath: legacy.path))
    }

    @Test func audioOnlyReconcilesInterruptedJobsAgainstTheirSavedOwner() throws {
        let f = try Fixture()
        defer { f.close() }
        let rule = DevRetentionPolicy.audio(days: 1)
        rule.save(to: f.defaults)
        let interrupted = try f.cleanup.recordingURL(for: rule)
        let saved = try f.cleanup.recordingURL(for: rule, isImport: true)
        for url in [interrupted, saved] { try Data([1]).write(to: url) }
        // Crash just after the save, with no completion notification.
        let owner = try f.insert(.completed, audio: saved)
        owner.timestamp = Date().addingTimeInterval(3600)
        try f.context.save()
        f.cleanup.startMonitoring(modelContext: f.context)
        f.cleanup.applyPolicy(now: Date().addingTimeInterval(86_500))
        #expect(!FileManager.default.fileExists(atPath: interrupted.path))
        #expect(FileManager.default.fileExists(atPath: saved.path))
        f.cleanup.applyPolicy(now: Date().addingTimeInterval(91_000))
        #expect(!FileManager.default.fileExists(atPath: saved.path))
        #expect(owner.historyText == "synthetic")
        #expect(owner.audioFileURL == nil)
    }

    @Test func failedSaveReleasesTheRecordingForExpiryWithoutRelaunch() throws {
        let f = try Fixture()
        defer { f.close() }
        f.cleanup.startMonitoring(modelContext: f.context)
        let audio = try f.cleanup.recordingURL(for: .keep)
        try Data([1]).write(to: audio)
        f.cleanup.finishedRecording(at: audio)
        #expect(FileManager.default.fileExists(atPath: audio.path))
        DevRetentionPolicy.history(minutes: 0).save(to: f.defaults)
        f.cleanup.applyPolicy()
        #expect(!FileManager.default.fileExists(atPath: audio.path))
    }

    @Test func markerDirectoryCannotRedirectTrackingOrDeletion() throws {
        var warnings = [String]()
        let f = try Fixture(warn: { warnings.append($0) })
        defer { f.close() }
        let rule = DevRetentionPolicy.history(minutes: 60)
        rule.save(to: f.defaults)
        let audio = try f.audio(UUID().uuidString + ".wav")
        let marker = f.folder.appendingPathComponent(audio.lastPathComponent + ".pending")
        try Data().write(to: marker)
        try FileManager.default.createSymbolicLink(at: f.recordings.appendingPathComponent(".pending"),
                                                   withDestinationURL: f.folder)
        f.cleanup.startMonitoring(modelContext: f.context)
        f.cleanup.applyPolicy(now: Date().addingTimeInterval(7200))
        #expect(throws: (any Error).self) { try f.cleanup.recordingURL(for: rule) }
        #expect(FileManager.default.fileExists(atPath: audio.path))
        #expect(FileManager.default.fileExists(atPath: marker.path))
        #expect(!warnings.isEmpty)
    }

    @Test func absentRecordingDirectoriesAndMissingAudioDoNotTriggerRetryWarnings() throws {
        var warnings = [String]()
        let f = try Fixture(warn: { warnings.append($0) })
        defer { f.close() }
        let rule = DevRetentionPolicy.history(minutes: 60)
        rule.save(to: f.defaults)
        try FileManager.default.removeItem(at: f.recordings)
        f.cleanup.startMonitoring(modelContext: f.context)
        let audio = try f.cleanup.recordingURL(for: rule)
        // Startup can fail after reserving the name but before writing a WAV.
        f.cleanup.finishedRecording(at: audio)
        f.cleanup.applyPolicy(now: Date().addingTimeInterval(7200))
        let markers = f.recordings.appendingPathComponent(".pending")
        #expect(try FileManager.default.contentsOfDirectory(atPath: markers.path).isEmpty)
        try FileManager.default.removeItem(at: markers)
        f.cleanup.applyPolicy()
        #expect(warnings.isEmpty)
    }

    @Test func temporaryDirectoryCannotRedirectCleanupOrNewRecordings() throws {
        var warnings = [String]()
        let f = try Fixture(warn: { warnings.append($0) })
        defer { f.close() }
        let job = try f.cleanup.recordingURL(for: .history(minutes: 0))
        let directory = job.deletingLastPathComponent()
        let saved = try f.audio(job.lastPathComponent)
        try FileManager.default.removeItem(at: directory)
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: f.recordings)
        f.cleanup.startMonitoring(modelContext: f.context)
        #expect(!warnings.isEmpty)
        #expect(throws: (any Error).self) { try f.cleanup.recordingURL(for: .history(minutes: 0)) }
        #expect(FileManager.default.fileExists(atPath: saved.path))
    }

    @Test func recoverInterruptedTextAndDoNotExposeActiveJobs() throws {
        let f = try Fixture()
        defer { f.close() }
        let old = try f.insert(.pending, audio: f.audio(UUID().uuidString + ".wav"))
        old.transcriptionDuration = 0.7
        let blank = try f.insert(.pending, audio: f.audio("empty.wav"))
        blank.text = ""
        try f.context.save()
        #expect(old.historyText == nil)
        f.cleanup.startMonitoring(modelContext: f.context)
        #expect(old.historyText == "synthetic")
        #expect(VoiceInkCSVExportService().generateCSV(for: [old]).contains("synthetic"))
        #expect(blank.historyStatus == .failed)
        #expect(blank.historyText == nil)
        #expect(f.cleanup.canSelect(blank))

        let audio = try f.audio("live.wav")
        let active = try f.insert(.pending, audio: audio)
        NotificationCenter.default.post(name: .transcriptionCreated, object: active)
        #expect(!f.cleanup.canSelect(active))
        #expect(f.cleanup.deleteSelected([active]) == [active.id])
        // The result is ready but may still be posting its paste.
        active.transcriptionStatus = TranscriptionStatus.completed.rawValue
        let page = [active, old, blank]
        #expect(page.filter(f.cleanup.canSelect).count == 2)
        #expect(f.cleanup.deleteSelected(page) == [active.id])
        #expect(FileManager.default.fileExists(atPath: audio.path))
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 1)
        NotificationCenter.default.post(name: .transcriptionCompleted, object: active)
        #expect(f.cleanup.canSelect(active))
        #expect(f.cleanup.deleteSelected([active]).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: audio.path))
    }

    @Test func manualDeleteRejectsUnsafePathsAndKeepsFailedRowsForRetry() throws {
        let f = try Fixture()
        defer { f.close() }
        let outside = f.folder.appendingPathComponent("outside.wav")
        try Data([1]).write(to: outside)
        let blocked = f.recordings.appendingPathComponent("folder.wav")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        let link = f.recordings.appendingPathComponent("link.wav")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let bad = try [outside, blocked, link].map { try f.insert(.completed, audio: $0) }
        let regular = try f.insert(.completed, audio: f.audio("real.wav"))
        f.cleanup.startMonitoring(modelContext: f.context)
        #expect(f.cleanup.deleteSelected(bad + [regular]) == Set(bad.map(\.id)))
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 3)
        for file in [outside, blocked, link] { #expect(FileManager.default.fileExists(atPath: file.path)) }
        try FileManager.default.removeItem(at: blocked)
        #expect(f.cleanup.deleteSelected([bad[1]]).isEmpty)
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 2)
    }

    @Test func movedHomeResolvesOnlyAppGeneratedRecordingsInTheCurrentFolder() throws {
        var warnings = [String]()
        let f = try Fixture(warn: { warnings.append($0) })
        defer { f.close() }
        let oldDirectory = f.folder.appendingPathComponent(
            "PreviousHome/Library/Application Support/com.victorrodrigues.siloquy/Recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: oldDirectory, withIntermediateDirectories: true)
        let missing = oldDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        _ = try f.insert(.completed, audio: missing, age: 7200)
        DevRetentionPolicy.history(minutes: 60).save(to: f.defaults)
        f.cleanup.startMonitoring(modelContext: f.context)
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 0)
        #expect(!warnings.isEmpty)
        for prefix in ["", "transcribed_", "retranscribed_"] {
            let copy = try f.audio(prefix + UUID().uuidString + ".wav")
            let previous = oldDirectory.appendingPathComponent(copy.lastPathComponent)
            try Data([2]).write(to: previous)
            let row = try f.insert(.completed, audio: previous)
            #expect(f.cleanup.playableRecording(previous.absoluteString) == copy)
            #expect(f.cleanup.deleteSelected([row]).isEmpty)
            #expect(!FileManager.default.fileExists(atPath: copy.path))
            #expect(try Data(contentsOf: previous) == Data([2]))
            #expect(f.cleanup.playableRecording(previous.absoluteString) == nil)
        }
        let unrelated = try f.audio("personal.wav")
        let row = try f.insert(.completed, audio: oldDirectory.appendingPathComponent("personal.wav"))
        #expect(f.cleanup.deleteSelected([row]) == [row.id])
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
    }

    @Test func deletingOnlyTextLeavesUnverifiedAudioAndActiveWorkAlone() throws {
        let f = try Fixture()
        defer { f.close() }
        f.cleanup.startMonitoring(modelContext: f.context)
        let outside = f.folder.appendingPathComponent(UUID().uuidString + ".wav")
        try Data([1]).write(to: outside)
        let link = f.recordings.appendingPathComponent("redirect.wav")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: outside)
        let invalid = try f.insert(.completed, audio: link)
        let active = try f.insert(.pending, audio: f.audio("live.wav"))
        NotificationCenter.default.post(name: .transcriptionCreated, object: active)
        active.transcriptionStatus = TranscriptionStatus.completed.rawValue
        #expect(f.cleanup.playableRecording(link.absoluteString) == nil)
        #expect(f.cleanup.playableRecording(outside.absoluteString) == nil)
        #expect(f.cleanup.deleteSelected([invalid]) == [invalid.id])
        #expect(f.cleanup.deleteSelected([invalid, active], textOnly: true) == [active.id])
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 1)
        #expect(FileManager.default.fileExists(atPath: link.path))
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }

    @Test func failedHistorySaveIsRolledBackAndRetriable() throws {
        var simulateFailure = true
        let f = try Fixture(saveChanges: { context in
            if simulateFailure { throw CocoaError(.fileWriteOutOfSpace) }
            try context.save()
        })
        defer { f.close() }
        let item = try f.insert(.completed, audio: f.audio("retry.wav"))
        let id = item.id
        f.cleanup.startMonitoring(modelContext: f.context)
        #expect(f.cleanup.deleteSelected([item]) == [id])
        let remaining = try #require(f.context.fetch(FetchDescriptor<Transcription>()).first)
        #expect(remaining.id == id)
        #expect(remaining.historyText == "synthetic")
        simulateFailure = false
        #expect(f.cleanup.deleteSelected([remaining]).isEmpty)
        #expect(try f.context.fetchCount(FetchDescriptor<Transcription>()) == 0)
    }

    @Test func undoSurvivesClosingDetailButNeverOutlivesHistory() throws {
        let f = try Fixture()
        defer { f.close() }
        let entry = try f.insert(.completed, audio: f.audio("edit.wav"))
        f.cleanup.startMonitoring(modelContext: f.context)
        let previous = entry.historyVersion
        entry.enhancedText = "updated"
        try f.context.save()
        f.cleanup.rememberEdit(of: entry, previous: previous)
        let reopened = try #require(f.context.fetch(FetchDescriptor<Transcription>()).first)
        #expect(f.cleanup.previousVersion(of: reopened) == previous)
        entry.enhancedText = "newer"
        #expect(f.cleanup.previousVersion(of: entry) == nil)
        entry.enhancedText = "updated"
        let id = entry.id
        #expect(f.cleanup.deleteSelected([entry]).isEmpty)
        // Check that even an exact replacement cannot retrieve the old text.
        let replacement = try f.insert(.completed, audio: f.audio("replacement.wav"))
        replacement.id = id
        replacement.enhancedText = "updated"
        try f.context.save()
        #expect(f.cleanup.previousVersion(of: replacement) == nil)
    }
}
#endif
